//============================================================================
// sgm_core.sv
// 4-path SGM aggregation + WTA, SystemVerilog migration of RTL/sgm_new_4.v.
//
// Algorithm (bit-exact with MATLAB sgm_4path_ref / sgm_4path_prototype):
//   * matching cost : 24-bit census Hamming distance; left mask (col < d)
//                     replaced by SGM_INVALID_COST (48)
//   * 4 paths       : Lr0=(r,c-1), Lr1=(r-1,c-1), Lr2=(r-1,c),
//                     Lr3=(r-1,c+1); boundary previous vector = all zeros
//   * transition    : Lr = C + min(prev[d], prev[d-1]+P1, prev[d+1]+P1, P2)
//                     - min_k prev[k]  (P1=3, P2=24)
//   * aggregate     : Ssum = Lr0 + Lr1 + Lr2 + Lr3
//   * WTA           : d* = argmin Ssum[d], smallest d wins ties
//
// Interface:
//   * in_valid/in_ready : one census pair (left/right) per pixel, raster
//     order, exactly IMG_WIDTH*IMG_HEIGHT pixels per frame.
//   * out_valid/out_ready : one result per pixel: out_disp = d* and
//     out_ssum = full Ssum vector (D words of SUM_WIDTH bits, d=0 at LSB).
//     The connection between core and backend is internal to the datapath
//     and uses this wide vector so the backend can compute confidence,
//     second-best and the sub-pixel neighbours.
//   * frame_start : 1-cycle pulse to start a frame (clears pointers/state);
//     abort : 1-cycle pulse to flush (no output, waits for next frame_start).
//   * ce : global clock enable for external freezing (datapath ties it high;
//     the state machine additionally freezes itself on input/output stalls).
//
// Backpressure: the core holds at most one result.  in_ready is high only in
// the accept state, so a stalled output stalls the whole 4-cycle-per-pixel
// pipeline without losing or duplicating pixels.
//
// Frame-end fix: the FSM stays in the pixel state machine until the final
// WTA result has been registered and consumed (out_last marker).  Row/column
// coordinates are tracked from the input handshake, so the last pixel
// (IMG_HEIGHT-1, IMG_WIDTH-1) receives all four path slots and its full
// aggregate cost is used for the WTA - the defect of the old RTL that left
// the last pixel at a stale value is eliminated.
//
// Implementation notes:
//   * Three independent simple dual-port row-buffer RAMs (Lr1/Lr2/Lr3), two
//     ping-pong banks each (previous row / current row), depth 2*IMG_WIDTH.
//     The old RTL time-multiplexed one shared RAM over 4 slots; separate
//     RAMs let this implementation finish all four paths of a pixel in a
//     single 4-cycle schedule while keeping the exact same recurrence.
//   * One pixel takes 4 clock cycles (WAIT_IN -> READ -> AGG -> WTA), i.e.
//     the same 1 pixel / 4 cycles sustained throughput as the old core.
//   * Row-buffer RAM write in AGG of row r; read in READ of row r from the
//     opposite bank.  Row 0 never reads (prev = 0), so RAM contents from an
//     earlier frame are never observed.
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
    localparam int SUM_WIDTH            = LR_WIDTH + $clog2(4),
    localparam int COST_WIDTH           = $clog2(SGM_INVALID_COST) + 1,
    localparam int PATH_DW              = D * LR_WIDTH,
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
    localparam logic [LR_WIDTH-1:0]   INVALID_LR   = LR_WIDTH'(SGM_INVALID_COST);
    localparam logic [LR_WIDTH-1:0]   P1_LR        = LR_WIDTH'(SGM_P1);
    localparam logic [LR_WIDTH-1:0]   P2_LR        = LR_WIDTH'(SGM_P2);
    localparam logic [COST_WIDTH-1:0] INVALID_COST = COST_WIDTH'(SGM_INVALID_COST);

    localparam logic [1:0] S_WAIT = 2'd0;
    localparam logic [1:0] S_READ = 2'd1;
    localparam logic [1:0] S_AGG  = 2'd2;
    localparam logic [1:0] S_WTA  = 2'd3;

    // ------------------------------------------------------------------
    // Helper functions
    // ------------------------------------------------------------------
    function automatic logic [4:0] popcount24(input logic [23:0] v);
        integer k;
        logic [4:0] c;
        begin
            c = 5'd0;
            for (k = 0; k < 24; k = k + 1) begin
                c = c + {4'b0, v[k]};
            end
            popcount24 = c;
        end
    endfunction

    // SGM transition vector for one path:
    //   T[d] = min(prev[d] - pmin,
    //              prev[d-1] - pmin + P1 (or INVALID at d=0),
    //              prev[d+1] - pmin + P1 (or INVALID at d=D-1),
    //              P2)
    function automatic logic [PATH_DW-1:0] trans_vec(input logic [PATH_DW-1:0] prev);
        logic [LR_WIDTH-1:0] pmin;
        logic [LR_WIDTH-1:0] pv;
        logic [LR_WIDTH-1:0] cur;
        logic [LR_WIDTH-1:0] cand;
        integer k;
        begin
            pmin = prev[0 +: LR_WIDTH];
            for (k = 1; k < D; k = k + 1) begin
                if (prev[k*LR_WIDTH +: LR_WIDTH] < pmin)
                    pmin = prev[k*LR_WIDTH +: LR_WIDTH];
            end
            for (k = 0; k < D; k = k + 1) begin
                pv  = prev[k*LR_WIDTH +: LR_WIDTH];
                cur = pv - pmin;
                if (k == 0)
                    cand = INVALID_LR;
                else
                    cand = prev[(k-1)*LR_WIDTH +: LR_WIDTH] - pmin + P1_LR;
                if (cand < cur) cur = cand;
                if (k == D - 1)
                    cand = INVALID_LR;
                else
                    cand = prev[(k+1)*LR_WIDTH +: LR_WIDTH] - pmin + P1_LR;
                if (cand < cur) cur = cand;
                cand = P2_LR;
                if (cand < cur) cur = cand;
                trans_vec[k*LR_WIDTH +: LR_WIDTH] = cur;
            end
        end
    endfunction

    // ------------------------------------------------------------------
    // State / pixel registers
    // ------------------------------------------------------------------
    logic [1:0]                  state;
    logic                        frame_active;
    int unsigned                 pix_cnt;     // accepted pixels of this frame
    int unsigned                 cur_row, cur_col; // next pixel to accept
    int unsigned                 p_row, p_col;     // pixel in processing
    logic                        p_last;

    logic [D*COST_WIDTH-1:0]     cost_r;
    // Right-census history: 24-bit entry k (bits [k*24 +: 24]) is the right
    // census of the pixel k+1 positions earlier.  Kept as a packed shift
    // register (not an unpacked array) so Verilator accepts D=64/128 and it
    // maps cleanly to registers.
    logic [D*24-1:0]             r_hist;
    logic [D*LR_WIDTH-1:0]       lr0_prev;
    logic [D*SUM_WIDTH-1:0]      ssum_r;

    logic                        out_valid_r;
    logic [15:0]                 out_disp_r;
    logic [D*SUM_WIDTH-1:0]      out_ssum_r;
    logic                        out_last_r;

    // ------------------------------------------------------------------
    // Matching cost for the incoming pixel.  r_hist[k] holds the right
    // census of pixel (k+1) positions earlier; d=0 uses the current right
    // census.  Left mask col < d forces SGM_INVALID_COST.
    // ------------------------------------------------------------------
    logic [D*COST_WIDTH-1:0] cost_comb;
    integer                  ci;
    logic [23:0]             r_ref;

    always_comb begin
        r_ref = 24'd0;
        for (ci = 0; ci < D; ci = ci + 1) begin
            if (ci == 0)
                r_ref = in_r_census;
            else
                r_ref = r_hist[(ci-1)*24 +: 24];
            if (cur_col >= ci)
                cost_comb[ci*COST_WIDTH +: COST_WIDTH] =
                    {{(COST_WIDTH-5){1'b0}}, popcount24(in_l_census ^ r_ref)};
            else
                cost_comb[ci*COST_WIDTH +: COST_WIDTH] = INVALID_COST;
        end
    end

    // ------------------------------------------------------------------
    // Row-buffer RAMs: Lr1 (up-left), Lr2 (up), Lr3 (up-right)
    // address = bank*IMG_WIDTH + col, bank = row parity
    // ------------------------------------------------------------------
    logic [PATH_DW-1:0]    lr1_wr_data, lr2_wr_data, lr3_wr_data;
    logic [PATH_DW-1:0]    ram1_rd_data, ram2_rd_data, ram3_rd_data;
    logic [ADDR_WIDTH-1:0] ram1_rd_addr, ram2_rd_addr, ram3_rd_addr;
    logic [ADDR_WIDTH-1:0] ram_wr_addr;
    logic                  ram1_rd_en, ram2_rd_en, ram3_rd_en, ram_wr_en;

    integer rd_off_int, wr_off_int;
    integer rd_addr1_int, rd_addr2_int, rd_addr3_int, wr_addr_int;

    always_comb begin
        // write bank = current row parity; read bank = previous row parity
        rd_off_int = ((p_row % 2) != 0) ? 0 : IMG_WIDTH;
        wr_off_int = ((p_row % 2) != 0) ? IMG_WIDTH : 0;

        if (p_col > 0)
            rd_addr1_int = rd_off_int + p_col - 1;
        else
            rd_addr1_int = 0;
        rd_addr2_int = rd_off_int + p_col;
        if (p_col < IMG_WIDTH - 1)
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
        ram3_rd_en = (state == S_READ) && ce && (p_row != 0) && (p_col != IMG_WIDTH - 1);
        ram_wr_en  = (state == S_AGG) && ce;
    end

    // ------------------------------------------------------------------
    // Aggregation combinationally: previous vectors -> transition -> Lr ->
    // Ssum, computed in the AGG state from the registered cost and RAM data.
    // ------------------------------------------------------------------
    logic [PATH_DW-1:0]      prev0, prev1, prev2, prev3;
    logic [PATH_DW-1:0]      trans0, trans1, trans2, trans3;
    logic [PATH_DW-1:0]      lr0_curr, lr1_curr, lr2_curr, lr3_curr;
    logic [D*SUM_WIDTH-1:0]  ssum_comb;
    integer                  di;

    always_comb begin
        for (di = 0; di < D; di = di + 1) begin
            if (p_col == 0)
                prev0[di*LR_WIDTH +: LR_WIDTH] = {LR_WIDTH{1'b0}};
            else
                prev0[di*LR_WIDTH +: LR_WIDTH] = lr0_prev[di*LR_WIDTH +: LR_WIDTH];

            if ((p_row == 0) || (p_col == 0))
                prev1[di*LR_WIDTH +: LR_WIDTH] = {LR_WIDTH{1'b0}};
            else
                prev1[di*LR_WIDTH +: LR_WIDTH] = ram1_rd_data[di*LR_WIDTH +: LR_WIDTH];

            if (p_row == 0)
                prev2[di*LR_WIDTH +: LR_WIDTH] = {LR_WIDTH{1'b0}};
            else
                prev2[di*LR_WIDTH +: LR_WIDTH] = ram2_rd_data[di*LR_WIDTH +: LR_WIDTH];

            if ((p_row == 0) || (p_col == IMG_WIDTH - 1))
                prev3[di*LR_WIDTH +: LR_WIDTH] = {LR_WIDTH{1'b0}};
            else
                prev3[di*LR_WIDTH +: LR_WIDTH] = ram3_rd_data[di*LR_WIDTH +: LR_WIDTH];
        end

        trans0 = trans_vec(prev0);
        trans1 = trans_vec(prev1);
        trans2 = trans_vec(prev2);
        trans3 = trans_vec(prev3);

        for (di = 0; di < D; di = di + 1) begin
            lr0_curr[di*LR_WIDTH +: LR_WIDTH] =
                cost_r[di*COST_WIDTH +: COST_WIDTH] + trans0[di*LR_WIDTH +: LR_WIDTH];
            lr1_curr[di*LR_WIDTH +: LR_WIDTH] =
                cost_r[di*COST_WIDTH +: COST_WIDTH] + trans1[di*LR_WIDTH +: LR_WIDTH];
            lr2_curr[di*LR_WIDTH +: LR_WIDTH] =
                cost_r[di*COST_WIDTH +: COST_WIDTH] + trans2[di*LR_WIDTH +: LR_WIDTH];
            lr3_curr[di*LR_WIDTH +: LR_WIDTH] =
                cost_r[di*COST_WIDTH +: COST_WIDTH] + trans3[di*LR_WIDTH +: LR_WIDTH];

            ssum_comb[di*SUM_WIDTH +: SUM_WIDTH] =
                {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr0_curr[di*LR_WIDTH +: LR_WIDTH]} +
                {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr1_curr[di*LR_WIDTH +: LR_WIDTH]} +
                {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr2_curr[di*LR_WIDTH +: LR_WIDTH]} +
                {{(SUM_WIDTH-LR_WIDTH){1'b0}}, lr3_curr[di*LR_WIDTH +: LR_WIDTH]};
        end
    end

    assign lr1_wr_data = lr1_curr;
    assign lr2_wr_data = lr2_curr;
    assign lr3_wr_data = lr3_curr;

    sdp_ram #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (PATH_DW   ),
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
        .DATA_WIDTH (PATH_DW   ),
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
        .DATA_WIDTH (PATH_DW   ),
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
    // WTA: minimum Ssum, smallest d wins ties (strict '<' update)
    // ------------------------------------------------------------------
    logic [SUM_WIDTH-1:0]               best_cost;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0]   best_idx;
    integer                             wi;

    always_comb begin
        best_cost = ssum_r[0 +: SUM_WIDTH];
        best_idx  = {MAX_MATCH_DEPTH_WIDTH{1'b0}};
        for (wi = 1; wi < D; wi = wi + 1) begin
            if (ssum_r[wi*SUM_WIDTH +: SUM_WIDTH] < best_cost) begin
                best_cost = ssum_r[wi*SUM_WIDTH +: SUM_WIDTH];
                best_idx  = wi[MAX_MATCH_DEPTH_WIDTH-1:0];
            end
        end
    end

    // ------------------------------------------------------------------
    // Outputs
    // ------------------------------------------------------------------
    assign in_ready  = frame_active && (state == S_WAIT) && (pix_cnt < TOTAL) && !abort;
    assign out_valid = out_valid_r;
    assign out_disp  = out_disp_r;
    assign out_ssum  = out_ssum_r;
    assign out_last  = out_last_r;

    // ------------------------------------------------------------------
    // Main FSM (4 cycles per pixel) with external ce freeze
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_WAIT;
            frame_active <= 1'b0;
            pix_cnt     <= 0;
            cur_row     <= 0;
            cur_col     <= 0;
            p_row       <= 0;
            p_col       <= 0;
            p_last      <= 1'b0;
            cost_r      <= '0;
            r_hist      <= '0;
            lr0_prev    <= '0;
            ssum_r      <= '0;
            out_valid_r <= 1'b0;
            out_disp_r  <= 16'd0;
            out_ssum_r  <= '0;
            out_last_r  <= 1'b0;
        end else if (abort) begin
            state       <= S_WAIT;
            frame_active <= 1'b0;
            pix_cnt     <= 0;
            cur_row     <= 0;
            cur_col     <= 0;
            p_row       <= 0;
            p_col       <= 0;
            p_last      <= 1'b0;
            cost_r      <= '0;
            r_hist      <= '0;
            lr0_prev    <= '0;
            ssum_r      <= '0;
            out_valid_r <= 1'b0;
            out_disp_r  <= 16'd0;
            out_ssum_r  <= '0;
            out_last_r  <= 1'b0;
        end else if (frame_start) begin
            state       <= S_WAIT;
            frame_active <= 1'b1;
            pix_cnt     <= 0;
            cur_row     <= 0;
            cur_col     <= 0;
            p_row       <= 0;
            p_col       <= 0;
            p_last      <= 1'b0;
            cost_r      <= '0;
            r_hist      <= '0;
            lr0_prev    <= '0;
            ssum_r      <= '0;
            out_valid_r <= 1'b0;
            out_disp_r  <= 16'd0;
            out_ssum_r  <= '0;
            out_last_r  <= 1'b0;
        end else if (ce) begin
            if (out_valid_r && out_ready)
                out_valid_r <= 1'b0;

            case (state)
                S_WAIT: begin
                    if (in_valid && in_ready) begin
                        p_row  <= cur_row;
                        p_col  <= cur_col;
                        p_last <= (pix_cnt == TOTAL - 1);
                        cost_r <= cost_comb;
                        r_hist <= {r_hist[(D-1)*24-1:0], in_r_census};
                        pix_cnt   <= pix_cnt + 1;
                        if (cur_col == IMG_WIDTH - 1) begin
                            cur_col <= 0;
                            cur_row <= cur_row + 1;
                        end else begin
                            cur_col <= cur_col + 1;
                        end
                        state <= S_READ;
                    end
                end
                S_READ: begin
                    state <= S_AGG;
                end
                S_AGG: begin
                    lr0_prev <= lr0_curr;
                    ssum_r   <= ssum_comb;
                    state    <= S_WTA;
                end
                S_WTA: begin
                    if (!out_valid_r || out_ready) begin
                        out_valid_r <= 1'b1;
                        out_disp_r  <= {{(16-MAX_MATCH_DEPTH_WIDTH){1'b0}}, best_idx};
                        out_ssum_r  <= ssum_r;
                        out_last_r  <= p_last;
                        state       <= S_WAIT;
                    end
                end
                default: state <= S_WAIT;
            endcase
        end
    end

endmodule
