//============================================================================
// sgm_core.sv
// 4-path SGM aggregation + WTA for the Pango PG2L50H target.
//
// Bit-exact algorithm (matches MATLAB sgm_4path_ref / sgm_4path_prototype):
//   * matching cost : 24-bit census Hamming distance; left mask (col < d)
//                     replaced by SGM_INVALID_COST (48)
//   * 4 paths       : Lr0=(r,c-1), Lr1=(r-1,c-1), Lr2=(r-1,c),
//                     Lr3=(r-1,c+1); boundary previous vector = all zeros
//   * transition    : Lr = C + min(prev[d], prev[d-1]+P1, prev[d+1]+P1, P2)
//                     - min_k prev[k]  (P1=3, P2=24)
//   * aggregate     : Ssum = Lr0 + Lr1 + Lr2 + Lr3
//   * WTA           : d* = argmin Ssum[d], smallest d wins ties
//
// Interface (unchanged):
//   * in_valid/in_ready : one census pair per pixel, raster order, exactly
//     IMG_WIDTH*IMG_HEIGHT pixels per frame.
//   * out_valid/out_ready : one result per pixel: out_disp = d*, out_ssum =
//     full Ssum vector (D words of SUM_WIDTH bits, d=0 at LSB), out_last on
//     the final pixel of the frame.
//   * frame_start : 1-cycle pulse to start a frame; abort : 1-cycle pulse to
//     flush (no output, waits for next frame_start).
//   * ce : global clock enable (the FSM and the row-buffer RAM enables freeze
//     when ce is low; an already valid output is held until ce is high).
//
// Performance (default D=32): one pixel takes 6 clock cycles:
//   WAIT -> READ -> TR -> LR -> SUM -> WTA
// Each stage is a short registered stage.  All 32-entry reductions are
// explicit balanced binary trees (log2 depth) instead of serial loops:
//
//   WAIT : capture census/position, update the left-mask shift register.
//   READ : 32 x balanced popcount24 + mask mux -> cost_r; issue three RAM
//          reads of the previous row (normalised, P2-saturated q vector).
//   TR   : select prev q vectors (zeros at path boundaries) -> q*_r.
//   LR   : per d, 4-way candidate min (2 comparator levels) + cost add ->
//          lr*_r.
//   SUM  : Ssum = (Lr0+Lr1)+(Lr2+Lr3) (2 adder levels), first three levels of
//          the four pmin min-trees (64 -> 8), and first two levels of the
//          WTA tree (32 -> 8 group winners, smallest-index tie-break).
//   WTA  : finish pmin trees (8 -> 1, 3 levels for D=64) and WTA tree, register
//          output and the normalised horizontal q vector,
//          and write the normalised q[1/2/3] into the row-buffer RAMs.
//
// Each stored q[d] = min(Lr[d] - pmin, P2) needs only Q_WIDTH =
// ceil(log2(P2+1)) bits (5 for P2=24).  Saturating q at P2 is exact: the next
// recurrence only uses min(q[k], q[k-1]+P1, q[k+1]+P1, P2), and any q > P2
// cannot win that minimum.  This removes both the pmin field and the unused
// high bits from the row buffer: 160 bits/path (D=32) instead of 231 bits.
// It also removes the pmin subtraction from the RAM-read path and from the
// horizontal feedback path.
//
// Backpressure: the core still holds at most one result in out_*_r.  in_ready
// is high only in WAIT while the frame is active; a stalled output simply
// holds the FSM in WTA until the output register can be replaced.
//
// Row-buffer RAMs: three independent simple dual-port RAMs (Lr1/Lr2/Lr3),
// two ping-pong banks each, depth 2*IMG_WIDTH.  Write in WTA of row r; read
// in READ of row r+1 from the opposite bank.  Row 0 never reads (prev=0), so
// stale RAM contents from an earlier frame are never observed.  The final
// pixel's write still takes place in its WTA cycle, before the FSM parks in
// WAIT with pix_cnt == TOTAL.
//============================================================================
module sgm_core #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 5,
    parameter int SGM_P1                = 3,
    parameter int SGM_P2                = 24,
    parameter int SGM_INVALID_COST      = 48,
    localparam int D                    = (1 << MAX_MATCH_DEPTH_WIDTH),
    localparam int LR_MAX_VAL           = SGM_P2 * 2,
    localparam int LR_WIDTH             = $clog2(LR_MAX_VAL) + 1,
    // Normalised q = min(Lr - pmin, P2) fits in ceil(log2(P2+1)) bits.
    localparam int Q_WIDTH              = $clog2(SGM_P2 + 1),
    localparam int SUM_WIDTH            = LR_WIDTH + $clog2(4),
    localparam int COST_WIDTH           = $clog2(SGM_INVALID_COST) + 1,
    localparam int PATH_DW              = D * LR_WIDTH,
    localparam int QPATH_DW             = D * Q_WIDTH,
    localparam int ADDR_WIDTH           = $clog2(2 * IMG_WIDTH),
    localparam int MEM_DEPTH            = 2 * IMG_WIDTH
)(
    input  logic                            clk,
    input  logic                            rst_n,
    input  logic                            ce,
    input  logic                            frame_start,
    input  logic                            abort,

    input  logic                            in_valid,
    output logic                            in_ready,
    input  logic [23:0]                     in_l_census,
    input  logic [23:0]                     in_r_census,

    output logic                            out_valid,
    input  logic                            out_ready,
    output logic [15:0]                     out_disp,
    output logic [D*SUM_WIDTH-1:0]          out_ssum,
    output logic                            out_last
);

    localparam int TOTAL = IMG_WIDTH * IMG_HEIGHT;
    localparam int CNT_W = $clog2(TOTAL + 1);
    localparam int COL_W = (IMG_WIDTH > 1) ? $clog2(IMG_WIDTH) : 1;
    localparam int ROW_W = (IMG_HEIGHT > 1) ? $clog2(IMG_HEIGHT) : 1;
    localparam int IDXW  = MAX_MATCH_DEPTH_WIDTH;

    // Reduction tree geometry (D is a power of two, D >= 4).
    localparam int NG  = D / 4;                    // groups of 4 Ssum values
    localparam int NP  = D / 2;                    // pairs per Lr vector
    localparam int WLV = MAX_MATCH_DEPTH_WIDTH - 2; // levels for NG -> 1
    // Retimed pmin tree: SUM now performs three levels (D -> D/8 per path)
    // and registers NPG = max(NG/2,1) group minima per path; WTA performs
    // the remaining WLVG = WLV-1 levels.  This shortens the WTA -> norm_q
    // -> row-RAM write path that limited D=64 at 62.5 MHz.
    localparam int NPG  = (NG >= 2) ? (NG / 2) : 1;
    localparam int WLVG = (WLV >= 1) ? (WLV - 1) : 0;
    localparam int RAM_DW = QPATH_DW;              // P2-saturated q[0..D-1]

    localparam logic [LR_WIDTH-1:0]   INVALID_LR   = SGM_INVALID_COST;
    localparam logic [LR_WIDTH-1:0]   P1_LR        = SGM_P1;
    localparam logic [LR_WIDTH-1:0]   P2_LR        = SGM_P2;
    localparam logic [LR_WIDTH-1:0]   P2_MINUS_P1  = SGM_P2 - SGM_P1;
    localparam logic [Q_WIDTH-1:0]    P2_Q         = SGM_P2;
    localparam logic [COST_WIDTH-1:0] INVALID_COST = SGM_INVALID_COST;
    localparam logic [CNT_W-1:0]      LAST_PIX     = TOTAL - 1;
    localparam logic [COL_W-1:0]      LAST_COL     = IMG_WIDTH - 1;
    localparam logic [ROW_W-1:0]      LAST_ROW     = IMG_HEIGHT - 1;

    localparam logic [2:0] S_WAIT = 3'd0;
    localparam logic [2:0] S_READ = 3'd1;
    localparam logic [2:0] S_TR   = 3'd2;
    localparam logic [2:0] S_LR   = 3'd3;
    localparam logic [2:0] S_SUM  = 3'd4;
    localparam logic [2:0] S_WTA  = 3'd5;

    // ------------------------------------------------------------------
    // Helper functions
    // ------------------------------------------------------------------
    // Balanced 24-input popcount: 4-bit groups summed in a tree
    // (2-bit adds -> 3-bit -> 4-bit -> 5-bit), 5 adder levels total,
    // replacing the original 24-iteration serial accumulator.
    function automatic logic [4:0] popcount24(input logic [23:0] v);
        logic [1:0] a0, a1, a2, a3, a4, a5;
        logic [2:0] c0, c1, c2, c3, c4, c5;
        logic [3:0] s0, s1, s2;
        logic [4:0] t0;
        begin
            a0 = {1'b0, v[0]}  + {1'b0, v[1]};
            a1 = {1'b0, v[2]}  + {1'b0, v[3]};
            a2 = {1'b0, v[4]}  + {1'b0, v[5]};
            a3 = {1'b0, v[6]}  + {1'b0, v[7]};
            a4 = {1'b0, v[8]}  + {1'b0, v[9]};
            a5 = {1'b0, v[10]} + {1'b0, v[11]};
            c0 = {1'b0, a0} + {1'b0, a1};
            c1 = {1'b0, a2} + {1'b0, a3};
            c2 = {1'b0, a4} + {1'b0, a5};
            a0 = {1'b0, v[12]} + {1'b0, v[13]};
            a1 = {1'b0, v[14]} + {1'b0, v[15]};
            a2 = {1'b0, v[16]} + {1'b0, v[17]};
            a3 = {1'b0, v[18]} + {1'b0, v[19]};
            a4 = {1'b0, v[20]} + {1'b0, v[21]};
            a5 = {1'b0, v[22]} + {1'b0, v[23]};
            c3 = {1'b0, a0} + {1'b0, a1};
            c4 = {1'b0, a2} + {1'b0, a3};
            c5 = {1'b0, a4} + {1'b0, a5};
            s0 = {1'b0, c0} + {1'b0, c1};
            s1 = {1'b0, c2} + {1'b0, c3};
            s2 = {1'b0, c4} + {1'b0, c5};
            t0 = {1'b0, s0} + {1'b0, s1};
            popcount24 = t0 + {1'b0, s2};
        end
    endfunction

    // Lr vector from normalized q = prev - pmin and matching cost.
    //   min(q[k], q[k-1]+P1, q[k+1]+P1, P2)
    // is built as two independent comparator levels plus one final compare
    // (balanced 4-way min), never a serial chain over d.
    function automatic logic [PATH_DW-1:0] make_lr(
        input logic [PATH_DW-1:0] qv,
        input logic [D*COST_WIDTH-1:0] cv
    );
        logic [LR_WIDTH-1:0] qcur, qn, cl, cr, m0, m1, tm, cc;
        integer k;
        begin
            for (k = 0; k < D; k = k + 1) begin
                qcur = qv[k*LR_WIDTH +: LR_WIDTH];

                if (k == 0) begin
                    cl = INVALID_LR;
                end else begin
                    qn = qv[(k-1)*LR_WIDTH +: LR_WIDTH];
                    if (qn >= P2_MINUS_P1)
                        cl = P2_LR;
                    else
                        cl = qn + P1_LR;
                end

                if (k == D - 1) begin
                    cr = INVALID_LR;
                end else begin
                    qn = qv[(k+1)*LR_WIDTH +: LR_WIDTH];
                    if (qn >= P2_MINUS_P1)
                        cr = P2_LR;
                    else
                        cr = qn + P1_LR;
                end

                m0 = (cl < qcur) ? cl : qcur;     // min(q[k], left)
                m1 = (cr < P2_LR) ? cr : P2_LR;   // min(right, P2)
                tm = (m1 < m0) ? m1 : m0;         // balanced tree root
                cc = cv[k*COST_WIDTH +: COST_WIDTH];
                make_lr[k*LR_WIDTH +: LR_WIDTH] = cc + tm;
            end
        end
    endfunction

    // ------------------------------------------------------------------
    // State / pixel registers
    // ------------------------------------------------------------------
    logic [2:0]                  state;
    logic                        frame_active;
    logic [CNT_W-1:0]            pix_cnt;
    logic [COL_W-1:0]            cur_col, p_col;
    logic [ROW_W-1:0]            cur_row, p_row;
    logic                        p_last;

    logic [23:0]                 l_census_r, r_census_r;
    logic [D-1:0]                mask_r;
    logic [D*COST_WIDTH-1:0]     cost_r;
    // Right-census history: entry k (bits [k*24 +: 24]) is the right census
    // of pixel k+1 positions earlier.
    logic [D*24-1:0]             r_hist;

    logic [QPATH_DW-1:0]         q0_prev;
    logic [PATH_DW-1:0]          q0_r, q1_r, q2_r, q3_r;
    logic [PATH_DW-1:0]          lr0_r, lr1_r, lr2_r, lr3_r;
    logic [4*NPG*LR_WIDTH-1:0]   pmin_part_r;   // (path*NPG + group)*LR_WIDTH
    logic [NG*SUM_WIDTH-1:0]     grp_cost_r;
    logic [NG*IDXW-1:0]          grp_idx_r;
    logic [D*SUM_WIDTH-1:0]      ssum_r;

    logic                        out_valid_r;
    logic [15:0]                 out_disp_r;
    logic [D*SUM_WIDTH-1:0]      out_ssum_r;
    logic                        out_last_r;

    // ------------------------------------------------------------------
    // Matching cost (READ stage).  mask_r[d] == 1 iff col >= d for the
    // pixel being processed; r_hist[k-1] is the right census k positions
    // earlier.  The left mask is kept in a shift register so no 32-way
    // column comparators sit in front of the popcount tree.
    // ------------------------------------------------------------------
    logic [D*COST_WIDTH-1:0] cost_comb;
    logic [23:0]             r_ref;
    integer                  ci;

    always_comb begin
        r_ref = 24'd0;
        for (ci = 0; ci < D; ci = ci + 1) begin
            if (ci == 0)
                r_ref = r_census_r;
            else
                r_ref = r_hist[(ci-1)*24 +: 24];
            if (mask_r[ci])
                cost_comb[ci*COST_WIDTH +: COST_WIDTH] =
                    {{(COST_WIDTH-5){1'b0}}, popcount24(l_census_r ^ r_ref)};
            else
                cost_comb[ci*COST_WIDTH +: COST_WIDTH] = INVALID_COST;
        end
    end

    // ------------------------------------------------------------------
    // Normalised transition-cost compression:
    //   q[d] = min(Lr[d] - pmin, P2), Q_WIDTH bits per entry.
    // Saturating at P2 is bit-exact because the next recurrence only uses
    // min(q[k], q[k-1]+P1, q[k+1]+P1, P2).
    // ------------------------------------------------------------------
    function automatic logic [Q_WIDTH-1:0] norm_q(
        input logic [LR_WIDTH-1:0] lr_v,
        input logic [LR_WIDTH-1:0] pmin_v
    );
        logic [LR_WIDTH:0] diff;
        begin
            diff = {1'b0, lr_v} - {1'b0, pmin_v};
            if (diff > SGM_P2)
                norm_q = P2_Q;
            else
                norm_q = diff[Q_WIDTH-1:0];
        end
    endfunction

    // ------------------------------------------------------------------
    // Row-buffer RAMs: Lr1 (up-left), Lr2 (up), Lr3 (up-right).
    // address = bank*IMG_WIDTH + col, bank = row parity.
    // Data layout: [D*Q_WIDTH-1:0] = P2-saturated normalised q vector.
    // ------------------------------------------------------------------
    logic [RAM_DW-1:0]     lr1_wr_data, lr2_wr_data, lr3_wr_data;
    logic [RAM_DW-1:0]     ram1_rd_data, ram2_rd_data, ram3_rd_data;
    logic [ADDR_WIDTH-1:0] ram1_rd_addr, ram2_rd_addr, ram3_rd_addr;
    logic [ADDR_WIDTH-1:0] ram_wr_addr;
    logic                  ram1_rd_en, ram2_rd_en, ram3_rd_en, ram_wr_en;

    integer rd_off_int, wr_off_int;
    integer rd_addr1_int, rd_addr2_int, rd_addr3_int, wr_addr_int;

    always_comb begin
        rd_off_int = (p_row[0] != 1'b0) ? 0 : IMG_WIDTH;
        wr_off_int = (p_row[0] != 1'b0) ? IMG_WIDTH : 0;

        if (p_col != 0)
            rd_addr1_int = rd_off_int + p_col - 1;
        else
            rd_addr1_int = 0;
        rd_addr2_int = rd_off_int + p_col;
        if (p_col != LAST_COL)
            rd_addr3_int = rd_off_int + p_col + 1;
        else
            rd_addr3_int = rd_off_int + p_col;
        wr_addr_int = wr_off_int + p_col;

        ram1_rd_addr = rd_addr1_int[ADDR_WIDTH-1:0];
        ram2_rd_addr = rd_addr2_int[ADDR_WIDTH-1:0];
        ram3_rd_addr = rd_addr3_int[ADDR_WIDTH-1:0];
        ram_wr_addr  = wr_addr_int[ADDR_WIDTH-1:0];

        ram1_rd_en = (state == S_READ) && ce && (p_row != 0) && (p_col != 0);
        ram2_rd_en = (state == S_READ) && ce && (p_row != 0);
        ram3_rd_en = (state == S_READ) && ce && (p_row != 0) && (p_col != LAST_COL);
        ram_wr_en  = (state == S_WTA) && ce;
    end

    // ------------------------------------------------------------------
    // TR stage: select previous normalised q vectors (zeros at path
    // boundaries), widening each Q_WIDTH entry to LR_WIDTH for make_lr.
    // ------------------------------------------------------------------
    logic [PATH_DW-1:0]  q0_comb, q1_comb, q2_comb, q3_comb;
    integer              qi;

    always_comb begin
        q0_comb = {PATH_DW{1'b0}};
        q1_comb = {PATH_DW{1'b0}};
        q2_comb = {PATH_DW{1'b0}};
        q3_comb = {PATH_DW{1'b0}};
        for (qi = 0; qi < D; qi = qi + 1) begin
            if (p_col != 0)
                q0_comb[qi*LR_WIDTH +: LR_WIDTH] =
                    {{(LR_WIDTH-Q_WIDTH){1'b0}}, q0_prev[qi*Q_WIDTH +: Q_WIDTH]};
            if ((p_row != 0) && (p_col != 0))
                q1_comb[qi*LR_WIDTH +: LR_WIDTH] =
                    {{(LR_WIDTH-Q_WIDTH){1'b0}}, ram1_rd_data[qi*Q_WIDTH +: Q_WIDTH]};
            if (p_row != 0)
                q2_comb[qi*LR_WIDTH +: LR_WIDTH] =
                    {{(LR_WIDTH-Q_WIDTH){1'b0}}, ram2_rd_data[qi*Q_WIDTH +: Q_WIDTH]};
            if ((p_row != 0) && (p_col != LAST_COL))
                q3_comb[qi*LR_WIDTH +: LR_WIDTH] =
                    {{(LR_WIDTH-Q_WIDTH){1'b0}}, ram3_rd_data[qi*Q_WIDTH +: Q_WIDTH]};
        end
    end

    // ------------------------------------------------------------------
    // LR stage: q -> transition -> add matching cost -> Lr vectors
    // ------------------------------------------------------------------
    logic [PATH_DW-1:0] lr0_comb, lr1_comb, lr2_comb, lr3_comb;
    wire  [LR_WIDTH-1:0] pmin_final [0:3];

    always_comb begin
        lr0_comb = make_lr(q0_r, cost_r);
        lr1_comb = make_lr(q1_r, cost_r);
        lr2_comb = make_lr(q2_r, cost_r);
        lr3_comb = make_lr(q3_r, cost_r);
    end

    logic [QPATH_DW-1:0] q0_next, q1_wr_data, q2_wr_data, q3_wr_data;
    integer wi;

    always_comb begin
        q0_next = {QPATH_DW{1'b0}};
        q1_wr_data = {QPATH_DW{1'b0}};
        q2_wr_data = {QPATH_DW{1'b0}};
        q3_wr_data = {QPATH_DW{1'b0}};
        for (wi = 0; wi < D; wi = wi + 1) begin
            q0_next[wi*Q_WIDTH +: Q_WIDTH] =
                norm_q(lr0_r[wi*LR_WIDTH +: LR_WIDTH], pmin_final[0]);
            q1_wr_data[wi*Q_WIDTH +: Q_WIDTH] =
                norm_q(lr1_r[wi*LR_WIDTH +: LR_WIDTH], pmin_final[1]);
            q2_wr_data[wi*Q_WIDTH +: Q_WIDTH] =
                norm_q(lr2_r[wi*LR_WIDTH +: LR_WIDTH], pmin_final[2]);
            q3_wr_data[wi*Q_WIDTH +: Q_WIDTH] =
                norm_q(lr3_r[wi*LR_WIDTH +: LR_WIDTH], pmin_final[3]);
        end
    end

    assign lr1_wr_data = q1_wr_data;
    assign lr2_wr_data = q2_wr_data;
    assign lr3_wr_data = q3_wr_data;

    sdp_ram #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (RAM_DW    ),
        .MEM_DEPTH  (MEM_DEPTH )
    ) u_lr1_ram (
        .clk     (clk),
        .rst_n   (rst_n),
        .wr_addr (ram_wr_addr),
        .wr_data (lr1_wr_data),
        .wr_en   (ram_wr_en),
        .rd_addr (ram1_rd_addr),
        .rd_en   (ram1_rd_en),
        .rd_data (ram1_rd_data)
    );

    sdp_ram #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (RAM_DW    ),
        .MEM_DEPTH  (MEM_DEPTH )
    ) u_lr2_ram (
        .clk     (clk),
        .rst_n   (rst_n),
        .wr_addr (ram_wr_addr),
        .wr_data (lr2_wr_data),
        .wr_en   (ram_wr_en),
        .rd_addr (ram2_rd_addr),
        .rd_en   (ram2_rd_en),
        .rd_data (ram2_rd_data)
    );

    sdp_ram #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (RAM_DW    ),
        .MEM_DEPTH  (MEM_DEPTH )
    ) u_lr3_ram (
        .clk     (clk),
        .rst_n   (rst_n),
        .wr_addr (ram_wr_addr),
        .wr_data (lr3_wr_data),
        .wr_en   (ram_wr_en),
        .rd_addr (ram3_rd_addr),
        .rd_en   (ram3_rd_en),
        .rd_data (ram3_rd_data)
    );

    // ------------------------------------------------------------------
    // SUM stage combinational: Ssum vector and partial pmin trees.
    // ------------------------------------------------------------------
    logic [D*SUM_WIDTH-1:0]  ssum_comb;
    logic [4*NP*LR_WIDTH-1:0] pmin_pair;
    logic [D*LR_WIDTH-1:0]   pmin_part_comb;
    logic [4*NPG*LR_WIDTH-1:0] pmin_grp_comb;

    genvar gi, gp, gj, gg;
    generate
        for (gi = 0; gi < D; gi = gi + 1) begin : g_ssum
            wire [SUM_WIDTH-1:0] e0, e1, e2, e3;
            wire [SUM_WIDTH-1:0] s01, s23;
            assign e0 = {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr0_r[gi*LR_WIDTH +: LR_WIDTH]};
            assign e1 = {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr1_r[gi*LR_WIDTH +: LR_WIDTH]};
            assign e2 = {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr2_r[gi*LR_WIDTH +: LR_WIDTH]};
            assign e3 = {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr3_r[gi*LR_WIDTH +: LR_WIDTH]};
            assign s01 = e0 + e1;
            assign s23 = e2 + e3;
            assign ssum_comb[gi*SUM_WIDTH +: SUM_WIDTH] = s01 + s23;
        end
    endgenerate

    // Third pmin tree level (SUM stage): NG group minima -> NPG per path.
    // D=4 has NG=1 and bypasses this level.
    generate
        if (NG >= 2) begin : g_pmin_extra
            for (gp = 0; gp < 4; gp = gp + 1) begin : g_pmin_extra_path
                for (gg = 0; gg < NPG; gg = gg + 1) begin : g_pmin_extra_grp
                    wire [LR_WIDTH-1:0] a, b;
                    assign a = pmin_part_comb[(gp*NG + 2*gg)*LR_WIDTH +: LR_WIDTH];
                    assign b = pmin_part_comb[(gp*NG + 2*gg + 1)*LR_WIDTH +: LR_WIDTH];
                    assign pmin_grp_comb[(gp*NPG + gg)*LR_WIDTH +: LR_WIDTH] =
                        (a <= b) ? a : b;
                end
            end
        end else begin : g_pmin_noextra
            for (gp = 0; gp < 4; gp = gp + 1) begin : g_pmin_noextra_path
                assign pmin_grp_comb[gp*LR_WIDTH +: LR_WIDTH] =
                    pmin_part_comb[gp*NG*LR_WIDTH +: LR_WIDTH];
            end
        end
    endgenerate

    // pmin partial trees (SUM stage): 32 -> 16 -> 8 per path, for all four
    // Lr vectors.  Level 1 = pair minima, level 2 = group-of-four minima.
    generate
        for (gp = 0; gp < 4; gp = gp + 1) begin : g_pmin_path
            wire [PATH_DW-1:0] lr_vec;
            if (gp == 0) begin : g_p0
                assign lr_vec = lr0_r;
            end else if (gp == 1) begin : g_p1
                assign lr_vec = lr1_r;
            end else if (gp == 2) begin : g_p2
                assign lr_vec = lr2_r;
            end else begin : g_p3
                assign lr_vec = lr3_r;
            end
            for (gj = 0; gj < NP; gj = gj + 1) begin : g_pair
                wire [LR_WIDTH-1:0] a, b;
                assign a = lr_vec[(2*gj)*LR_WIDTH +: LR_WIDTH];
                assign b = lr_vec[(2*gj+1)*LR_WIDTH +: LR_WIDTH];
                assign pmin_pair[(gp*NP+gj)*LR_WIDTH +: LR_WIDTH] =
                    (a <= b) ? a : b;
            end
            for (gg = 0; gg < NG; gg = gg + 1) begin : g_grp
                wire [LR_WIDTH-1:0] a, b;
                assign a = pmin_pair[(gp*NP+2*gg)*LR_WIDTH +: LR_WIDTH];
                assign b = pmin_pair[(gp*NP+2*gg+1)*LR_WIDTH +: LR_WIDTH];
                assign pmin_part_comb[(gp*NG+gg)*LR_WIDTH +: LR_WIDTH] =
                    (a <= b) ? a : b;
            end
        end
    endgenerate

    // ------------------------------------------------------------------
    // SUM stage combinational: WTA first two levels (groups of four),
    // smallest d wins ties: left candidate is always the lower index range
    // and is kept whenever its cost is <= the right cost.
    // ------------------------------------------------------------------
    logic [NG*SUM_WIDTH-1:0] grp_cost_comb;
    logic [NG*IDXW-1:0]      grp_idx_comb;

    generate
        for (gg = 0; gg < NG; gg = gg + 1) begin : g_wta4
            localparam int B = 4 * gg;
            localparam logic [IDXW-1:0] I0 = B;
            localparam logic [IDXW-1:0] I1 = B + 1;
            localparam logic [IDXW-1:0] I2 = B + 2;
            localparam logic [IDXW-1:0] I3 = B + 3;
            wire [SUM_WIDTH-1:0] c0, c1, c2, c3, ca, cb;
            wire [IDXW-1:0]      ia, ib;
            wire sel01, sel23, selab;
            assign c0 = ssum_comb[(B+0)*SUM_WIDTH +: SUM_WIDTH];
            assign c1 = ssum_comb[(B+1)*SUM_WIDTH +: SUM_WIDTH];
            assign c2 = ssum_comb[(B+2)*SUM_WIDTH +: SUM_WIDTH];
            assign c3 = ssum_comb[(B+3)*SUM_WIDTH +: SUM_WIDTH];
            assign sel01 = (c0 <= c1);
            assign ca = sel01 ? c0 : c1;
            assign ia = sel01 ? I0 : I1;
            assign sel23 = (c2 <= c3);
            assign cb = sel23 ? c2 : c3;
            assign ib = sel23 ? I2 : I3;
            assign selab = (ca <= cb);
            assign grp_cost_comb[gg*SUM_WIDTH +: SUM_WIDTH] = selab ? ca : cb;
            assign grp_idx_comb[gg*IDXW +: IDXW] = selab ? ia : ib;
        end
    endgenerate

    // ------------------------------------------------------------------
    // WTA stage combinational: finish pmin trees (WLVG = WLV-1 remaining
    // levels, starting from NPG registered minima per path) and WTA tree.
    // ------------------------------------------------------------------
    logic [NG*SUM_WIDTH-1:0] grp_cost_r_w;
    logic [NG*IDXW-1:0]      grp_idx_r_w;
    assign grp_cost_r_w = grp_cost_r;
    assign grp_idx_r_w  = grp_idx_r;

    logic [SUM_WIDTH-1:0] wcost_lvl [0:(WLV+1)*NG-1];
    logic [IDXW-1:0]      widx_lvl  [0:(WLV+1)*NG-1];
    logic [LR_WIDTH-1:0]  pmin_lvl  [0:4*(WLVG+1)*NPG-1];
    genvar gl, gn;

    generate
        for (gg = 0; gg < NG; gg = gg + 1) begin : g_wta_init
            assign wcost_lvl[gg] = grp_cost_r_w[gg*SUM_WIDTH +: SUM_WIDTH];
            assign widx_lvl[gg]  = grp_idx_r_w[gg*IDXW +: IDXW];
        end
        for (gl = 0; gl < WLV; gl = gl + 1) begin : g_wta_lvl
            localparam int NN = NG >> (gl + 1);
            for (gn = 0; gn < NN; gn = gn + 1) begin : g_wta_node
                wire [SUM_WIDTH-1:0] cl, cr, cm;
                wire [IDXW-1:0]      il, ir, im;
                wire sel;
                assign cl = wcost_lvl[gl*NG + 2*gn];
                assign cr = wcost_lvl[gl*NG + 2*gn + 1];
                assign il = widx_lvl[gl*NG + 2*gn];
                assign ir = widx_lvl[gl*NG + 2*gn + 1];
                assign sel = (cl <= cr);
                assign cm = sel ? cl : cr;
                assign im = sel ? il : ir;
                assign wcost_lvl[(gl+1)*NG + gn] = cm;
                assign widx_lvl[(gl+1)*NG + gn]  = im;
            end
        end
    endgenerate

    generate
        for (gp = 0; gp < 4; gp = gp + 1) begin : g_pmin_final_path
            for (gg = 0; gg < NPG; gg = gg + 1) begin : g_pmin_init
                assign pmin_lvl[gp*(WLVG+1)*NPG + gg] =
                    pmin_part_r[(gp*NPG+gg)*LR_WIDTH +: LR_WIDTH];
            end
            for (gl = 0; gl < WLVG; gl = gl + 1) begin : g_pmin_lvl
                localparam int NN = NPG >> (gl + 1);
                for (gn = 0; gn < NN; gn = gn + 1) begin : g_pmin_node
                    wire [LR_WIDTH-1:0] al, ar, am;
                    assign al = pmin_lvl[gp*(WLVG+1)*NPG + gl*NPG + 2*gn];
                    assign ar = pmin_lvl[gp*(WLVG+1)*NPG + gl*NPG + 2*gn + 1];
                    assign am = (al <= ar) ? al : ar;
                    assign pmin_lvl[gp*(WLVG+1)*NPG + (gl+1)*NPG + gn] = am;
                end
            end
            assign pmin_final[gp] = pmin_lvl[gp*(WLVG+1)*NPG + WLVG*NPG];
        end
    endgenerate

    wire [SUM_WIDTH-1:0] best_cost;
    wire [IDXW-1:0]      best_idx;
    assign best_cost = wcost_lvl[WLV*NG];
    assign best_idx  = widx_lvl[WLV*NG];

    // ------------------------------------------------------------------
    // Outputs
    // ------------------------------------------------------------------
    assign in_ready  = frame_active && (state == S_WAIT) && (pix_cnt < TOTAL) && !abort;
    assign out_valid = out_valid_r;
    assign out_disp  = out_disp_r;
    assign out_ssum  = out_ssum_r;
    assign out_last  = out_last_r;

    // ------------------------------------------------------------------
    // Main FSM: 6 clock cycles per pixel (WAIT READ TR LR SUM WTA)
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= S_WAIT;
            frame_active   <= 1'b0;
            pix_cnt        <= '0;
            cur_row        <= '0;
            cur_col        <= '0;
            p_row          <= '0;
            p_col          <= '0;
            p_last         <= 1'b0;
            l_census_r     <= 24'd0;
            r_census_r     <= 24'd0;
            mask_r         <= '0;
            cost_r         <= '0;
            r_hist         <= '0;
            q0_prev        <= '0;
            q0_r           <= '0;
            q1_r           <= '0;
            q2_r           <= '0;
            q3_r           <= '0;
            lr0_r          <= '0;
            lr1_r          <= '0;
            lr2_r          <= '0;
            lr3_r          <= '0;
            pmin_part_r    <= '0;
            grp_cost_r     <= '0;
            grp_idx_r      <= '0;
            ssum_r         <= '0;
            out_valid_r    <= 1'b0;
            out_disp_r     <= 16'd0;
            out_ssum_r     <= '0;
            out_last_r     <= 1'b0;
        end else if (abort) begin
            state          <= S_WAIT;
            frame_active   <= 1'b0;
            pix_cnt        <= '0;
            cur_row        <= '0;
            cur_col        <= '0;
            p_row          <= '0;
            p_col          <= '0;
            p_last         <= 1'b0;
            l_census_r     <= 24'd0;
            r_census_r     <= 24'd0;
            mask_r         <= '0;
            cost_r         <= '0;
            r_hist         <= '0;
            q0_prev        <= '0;
            q0_r           <= '0;
            q1_r           <= '0;
            q2_r           <= '0;
            q3_r           <= '0;
            lr0_r          <= '0;
            lr1_r          <= '0;
            lr2_r          <= '0;
            lr3_r          <= '0;
            pmin_part_r    <= '0;
            grp_cost_r     <= '0;
            grp_idx_r      <= '0;
            ssum_r         <= '0;
            out_valid_r    <= 1'b0;
            out_disp_r     <= 16'd0;
            out_ssum_r     <= '0;
            out_last_r     <= 1'b0;
        end else if (frame_start) begin
            state          <= S_WAIT;
            frame_active   <= 1'b1;
            pix_cnt        <= '0;
            cur_row        <= '0;
            cur_col        <= '0;
            p_row          <= '0;
            p_col          <= '0;
            p_last         <= 1'b0;
            l_census_r     <= 24'd0;
            r_census_r     <= 24'd0;
            mask_r         <= '0;
            cost_r         <= '0;
            r_hist         <= '0;
            q0_prev        <= '0;
            q0_r           <= '0;
            q1_r           <= '0;
            q2_r           <= '0;
            q3_r           <= '0;
            lr0_r          <= '0;
            lr1_r          <= '0;
            lr2_r          <= '0;
            lr3_r          <= '0;
            pmin_part_r    <= '0;
            grp_cost_r     <= '0;
            grp_idx_r      <= '0;
            ssum_r         <= '0;
            out_valid_r    <= 1'b0;
            out_disp_r     <= 16'd0;
            out_ssum_r     <= '0;
            out_last_r     <= 1'b0;
        end else if (ce) begin
            if (out_valid_r && out_ready)
                out_valid_r <= 1'b0;

            case (state)
                S_WAIT: begin
                    if (in_valid && in_ready) begin
                        p_row          <= cur_row;
                        p_col          <= cur_col;
                        p_last         <= (pix_cnt == LAST_PIX);
                        l_census_r     <= in_l_census;
                        r_census_r     <= in_r_census;
                        if (cur_col == 0)
                            mask_r <= {{(D-1){1'b0}}, 1'b1};
                        else
                            mask_r <= {mask_r[D-2:0], 1'b1};
                        pix_cnt <= pix_cnt + 1'b1;
                        if (cur_col == LAST_COL) begin
                            cur_col <= '0;
                            if (cur_row != LAST_ROW)
                                cur_row <= cur_row + 1'b1;
                        end else begin
                            cur_col <= cur_col + 1'b1;
                        end
                        state <= S_READ;
                    end
                end
                S_READ: begin
                    cost_r <= cost_comb;
                    r_hist <= {r_hist[(D-1)*24-1:0], r_census_r};
                    state  <= S_TR;
                end
                S_TR: begin
                    q0_r  <= q0_comb;
                    q1_r  <= q1_comb;
                    q2_r  <= q2_comb;
                    q3_r  <= q3_comb;
                    state <= S_LR;
                end
                S_LR: begin
                    lr0_r <= lr0_comb;
                    lr1_r <= lr1_comb;
                    lr2_r <= lr2_comb;
                    lr3_r <= lr3_comb;
                    state <= S_SUM;
                end
                S_SUM: begin
                    ssum_r      <= ssum_comb;
                    pmin_part_r <= pmin_grp_comb;
                    grp_cost_r  <= grp_cost_comb;
                    grp_idx_r   <= grp_idx_comb;
                    state       <= S_WTA;
                end
                S_WTA: begin
                    if (!out_valid_r || out_ready) begin
                        out_valid_r <= 1'b1;
                        out_disp_r  <= {{(16-IDXW){1'b0}}, best_idx};
                        out_ssum_r  <= ssum_r;
                        out_last_r  <= p_last;
                        q0_prev     <= q0_next;
                        state       <= S_WAIT;
                    end
                end
                default: state <= S_WAIT;
            endcase
        end
    end

endmodule
