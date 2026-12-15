//============================================================================
// sgm_backend_fpga.sv
// BRAM-friendly backend for the PG2L50H deployment.
//
// Function (default configuration, backend_cfg=4'b0011):
//   * winner-margin confidence, Q12.4 sub-pixel parabola (same as sgm_backend)
//   * two synchronous 3x3 distance-weighted interpolation passes
//   * in-row nearest fallback for residual holes (LINEAR fallback supported)
//   * direct 64-bit packed output in raster order
//   cfg_median is not implemented in this FPGA backend (default 0).
//
// Memory organisation (all in Pango official DRM simple-dual-port IPs):
//   raw ring   : 4 x 1024 x 41   (rows j-1,j,j+1 are read in parallel)
//   r1 ring    : 3 x 1024 x 17   (valid+value only)
//   r2 row     : 1 x 1024 x 17   (valid+value of pass 2)
//   left row   : 1 x 1024 x 28   (left nearest value + distance)
//   out row    : 1 x 1024 x 58   (final fill entry)
// A 3x3 window is generated with a 1-pixel-per-cycle streaming read and
// three-column shift registers.  The engine processes one row at a time,
// so only one read port per memory is ever needed.
//============================================================================
module sgm_backend_fpga #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 5,
    parameter int SGM_P2                = 24,
    parameter int SUB_FRAC_BITS         = 4,
    localparam int D                    = (1 << MAX_MATCH_DEPTH_WIDTH),
    localparam int LR_MAX_VAL           = SGM_P2 * 2,
    localparam int LR_WIDTH             = $clog2(LR_MAX_VAL) + 1,
    localparam int SUM_WIDTH            = LR_WIDTH + $clog2(4),
    localparam int PRE_W                = 41,
    localparam int OUT_BUF_W            = 58
)(
    input  logic                        clk,
    input  logic                        rst_n,
    input  logic                        frame_start,
    input  logic                        abort,
    input  logic [7:0]                  conf_thresh,
    input  logic [3:0]                  backend_cfg,
    input  logic [11:0]                 fill_max_dist,
    input  logic                        in_valid,
    output logic                        in_ready,
    input  logic [15:0]                 in_disp,
    input  logic [D*SUM_WIDTH-1:0]      in_ssum,
    output logic                        out_valid,
    input  logic                        out_ready,
    output logic [63:0]                 out_data
);
    localparam int CLAMP_Q = (1 << (SUB_FRAC_BITS - 1));
    localparam int RAW_DEPTH = 4;
    localparam int R1_DEPTH  = 3;

    // FSM states
    localparam logic [2:0] S_IDLE   = 3'd0;
    localparam logic [2:0] S_DECIDE = 3'd1;
    localparam logic [2:0] S_P1     = 3'd2;
    localparam logic [2:0] S_P2     = 3'd3;
    localparam logic [2:0] S_FW     = 3'd4;
    localparam logic [2:0] S_BW     = 3'd5;
    localparam logic [2:0] S_EMIT   = 3'd6;

    logic cfg_subpix, cfg_fill, cfg_linear;
    assign cfg_subpix = backend_cfg[0];
    assign cfg_fill   = backend_cfg[1];
    assign cfg_linear = backend_cfg[3];

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------
    function automatic [1:0] m3_inc;
        input [1:0] x;
        begin
            m3_inc = (x == 2'd2) ? 2'd0 : (x + 2'd1);
        end
    endfunction
    function automatic [1:0] m3_dec;
        input [1:0] x;
        begin
            m3_dec = (x == 2'd0) ? 2'd2 : (x - 2'd1);
        end
    endfunction
    function automatic [23:0] div_u24;
        input [23:0] num;
        input [11:0] den;
        reg [24:0] rem;
        reg [23:0] q;
        integer k;
        begin
            rem = 25'd0;
            q = 24'd0;
            for (k = 23; k >= 0; k = k - 1) begin
                rem = {rem[23:0], num[k]};
                if (rem >= {13'd0, den}) begin
                    rem = rem - {13'd0, den};
                    q[k] = 1'b1;
                end
            end
            div_u24 = q;
        end
    endfunction

    // ------------------------------------------------------------------
    // Input pre-computation (same as sgm_backend)
    // ------------------------------------------------------------------
    logic [PRE_W-1:0] in_pre;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0] din;
    logic [15:0] disp_sub_c;
    logic [7:0] conf_c;
    logic raw_valid_c;
    logic [SUM_WIDTH-1:0] best_q, second_q;
    int sd, d_int_i;
    int c0i, cmi, cpi, den_i, num_i, abs_i, t_i, q_i;
    int delta_i, base_i, sub_i, diff_i, bitq;

    always_comb begin
        din = in_disp[MAX_MATCH_DEPTH_WIDTH-1:0];
        d_int_i = din;
        den_i = 0;
        num_i = 0;
        abs_i = 0;
        t_i = 0;
        q_i = 0;
        base_i = 0;
        sub_i = 0;
        best_q = in_ssum[din*SUM_WIDTH +: SUM_WIDTH];
        second_q = {SUM_WIDTH{1'b1}};
        for (sd = 0; sd < D; sd = sd + 1) begin
            if (sd != d_int_i) begin
                if (in_ssum[sd*SUM_WIDTH +: SUM_WIDTH] < second_q)
                    second_q = in_ssum[sd*SUM_WIDTH +: SUM_WIDTH];
            end
        end
        if (second_q >= best_q)
            diff_i = second_q - best_q;
        else
            diff_i = 0;
        if (diff_i > 255)
            conf_c = 8'd255;
        else
            conf_c = diff_i[7:0];
        if (D <= 1)
            conf_c = 8'd0;

        c0i = best_q;
        cmi = c0i;
        cpi = c0i;
        if (d_int_i > 0)
            cmi = in_ssum[(d_int_i-1)*SUM_WIDTH +: SUM_WIDTH];
        if (d_int_i < D - 1)
            cpi = in_ssum[(d_int_i+1)*SUM_WIDTH +: SUM_WIDTH];

        delta_i = 0;
        if (cfg_subpix && (d_int_i != 0) && (d_int_i != D - 1)) begin
            den_i = 2 * (cmi + cpi - 2*c0i);
            num_i = (cmi - cpi) * (1 << SUB_FRAC_BITS);
            if (den_i <= 0) begin
                delta_i = 0;
            end else begin
                abs_i = (num_i < 0) ? -num_i : num_i;
                t_i   = abs_i + (den_i >> 1);
                if (t_i >= (CLAMP_Q * den_i)) begin
                    q_i = CLAMP_Q;
                end else begin
                    q_i = 0;
                    for (bitq = SUB_FRAC_BITS - 2; bitq >= 0; bitq = bitq - 1) begin
                        if (t_i >= (den_i << bitq)) begin
                            t_i = t_i - (den_i << bitq);
                            q_i = q_i + (1 << bitq);
                        end
                    end
                end
                delta_i = (num_i < 0) ? -q_i : q_i;
            end
        end
        base_i = d_int_i << SUB_FRAC_BITS;
        sub_i  = base_i + delta_i;
        if (sub_i < 0)
            sub_i = 0;
        if (sub_i > ((D - 1) << SUB_FRAC_BITS))
            sub_i = (D - 1) << SUB_FRAC_BITS;
        disp_sub_c = sub_i[15:0];
        raw_valid_c = (conf_c >= conf_thresh) ? 1'b1 : 1'b0;
        in_pre = {raw_valid_c, conf_c, disp_sub_c, in_disp};
    end

    // ------------------------------------------------------------------
    // Engine state declarations (needed by input ready gating)
    // ------------------------------------------------------------------
    logic [2:0] state;
    int eng_row, eng_ecol;
    logic [1:0] eng_slot3;
    int p1_row;
    logic [1:0] p1_slot3;
    int p1_issue_a, issue_a;
    logic issue_vld_r, issue_go;
    logic arr_vld;
    int arr_a;
    logic [2:0] arr_state;
    logic p1_started;
    int rows_written;
    int emit_col, emit_wait;
    logic out_v_r;
    logic [63:0] out_d_r;

    // ------------------------------------------------------------------
    // Input writer + raw ring
    // ------------------------------------------------------------------
    logic backend_active;
    int wr_row, wr_col;
    assign in_ready = backend_active && (wr_row < IMG_HEIGHT) &&
                      (wr_row <= (eng_row + 3)) && !abort;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            backend_active <= 1'b0;
            wr_row         <= 0;
            wr_col         <= 0;
            rows_written   <= 0;
        end else if (abort) begin
            backend_active <= 1'b0;
            wr_row         <= 0;
            wr_col         <= 0;
            rows_written   <= 0;
        end else if (frame_start) begin
            backend_active <= 1'b1;
            wr_row         <= 0;
            wr_col         <= 0;
            rows_written   <= 0;
        end else if (in_valid && in_ready) begin
            if (wr_col == IMG_WIDTH - 1) begin
                wr_col       <= 0;
                wr_row       <= wr_row + 1;
                rows_written <= rows_written + 1;
            end else begin
                wr_col <= wr_col + 1;
            end
        end
    end

    logic [3:0] raw_we;
    logic [9:0] raw_wa;
    logic [40:0] raw_wd;
    logic [9:0] raw_ra;
    logic [40:0] raw_rd [0:3];

    always_comb begin
        raw_wa = wr_col[9:0];
        raw_wd = in_pre;
        raw_we = 4'd0;
        if (in_valid && in_ready)
            raw_we[wr_row[1:0]] = 1'b1;
        if ((state == S_P1) || (state == S_BW))
            raw_ra = issue_a[9:0];
        else
            raw_ra = 10'd0;
    end

    sgm_pango_ram #(.WIDTH(41), .AW(10)) u_raw0 (
        .clk(clk), .rst_n(rst_n), .we(raw_we[0]), .wa(raw_wa), .wd(raw_wd),
        .ra(raw_ra), .rd(raw_rd[0]));
    sgm_pango_ram #(.WIDTH(41), .AW(10)) u_raw1 (
        .clk(clk), .rst_n(rst_n), .we(raw_we[1]), .wa(raw_wa), .wd(raw_wd),
        .ra(raw_ra), .rd(raw_rd[1]));
    sgm_pango_ram #(.WIDTH(41), .AW(10)) u_raw2 (
        .clk(clk), .rst_n(rst_n), .we(raw_we[2]), .wa(raw_wa), .wd(raw_wd),
        .ra(raw_ra), .rd(raw_rd[2]));
    sgm_pango_ram #(.WIDTH(41), .AW(10)) u_raw3 (
        .clk(clk), .rst_n(rst_n), .we(raw_we[3]), .wa(raw_wa), .wd(raw_wd),
        .ra(raw_ra), .rd(raw_rd[3]));

    // ------------------------------------------------------------------
    // r1 ring (3 rows, 17 bits)
    // ------------------------------------------------------------------
    logic        r1_we_r;
    logic [9:0]  r1_wa_r;
    logic [16:0] r1_wd_r;
    logic [1:0]  r1_wb_r;
    logic [9:0]  r1_ra;
    logic [16:0] r1_rd [0:2];
    assign r1_ra = (state == S_P2) ? issue_a[9:0] : 10'd0;

    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r1_0 (
        .clk(clk), .rst_n(rst_n), .we(r1_we_r && (r1_wb_r == 2'd0)),
        .wa(r1_wa_r), .wd(r1_wd_r), .ra(r1_ra), .rd(r1_rd[0]));
    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r1_1 (
        .clk(clk), .rst_n(rst_n), .we(r1_we_r && (r1_wb_r == 2'd1)),
        .wa(r1_wa_r), .wd(r1_wd_r), .ra(r1_ra), .rd(r1_rd[1]));
    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r1_2 (
        .clk(clk), .rst_n(rst_n), .we(r1_we_r && (r1_wb_r == 2'd2)),
        .wa(r1_wa_r), .wd(r1_wd_r), .ra(r1_ra), .rd(r1_rd[2]));

    // ------------------------------------------------------------------
    // r2 row, left row, out row
    // ------------------------------------------------------------------
    logic        r2_we_r;
    logic [9:0]  r2_wa_r;
    logic [16:0] r2_wd_r;
    logic [9:0]  r2_ra;
    logic [16:0] r2_rd;
    assign r2_ra = ((state == S_FW) || (state == S_BW)) ? issue_a[9:0] : 10'd0;
    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r2 (
        .clk(clk), .rst_n(rst_n), .we(r2_we_r), .wa(r2_wa_r), .wd(r2_wd_r),
        .ra(r2_ra), .rd(r2_rd));

    logic        left_we_r;
    logic [9:0]  left_wa_r;
    logic [27:0] left_wd_r;
    logic [9:0]  left_ra;
    logic [27:0] left_rd;
    assign left_ra = (state == S_BW) ? issue_a[9:0] : 10'd0;
    sgm_pango_ram #(.WIDTH(28), .AW(10)) u_left (
        .clk(clk), .rst_n(rst_n), .we(left_we_r), .wa(left_wa_r), .wd(left_wd_r),
        .ra(left_ra), .rd(left_rd));

    logic        out_we_r;
    logic [9:0]  out_wa_r;
    logic [57:0] out_wd_r;
    logic [9:0]  out_ra;
    logic [57:0] out_rd;
    always_comb begin
        if (state == S_EMIT)
            out_ra = emit_col[9:0];
        else
            out_ra = 10'd0;
    end
    sgm_pango_ram #(.WIDTH(58), .AW(10)) u_out (
        .clk(clk), .rst_n(rst_n), .we(out_we_r), .wa(out_wa_r), .wd(out_wd_r),
        .ra(out_ra), .rd(out_rd));

    // ------------------------------------------------------------------
    // Pass 1 streaming window (raw ring -> r1 ring)
    // ------------------------------------------------------------------
    logic [1:0] p1_bank_m1, p1_bank_0, p1_bank_p1;
    always_comb begin
        p1_bank_0  = p1_row[1:0];
        p1_bank_m1 = p1_row[1:0] - 2'd1;
        p1_bank_p1 = p1_row[1:0] + 2'd1;
    end

    logic [40:0] p1_in [0:2];
    logic [40:0] p1_win [0:8];
    logic [40:0] p1_win_next [0:8];
    int pr, pc, p1_num, p1_den, p1_w;
    logic p1_v_c;
    logic [15:0] p1_val_c;
    logic [16:0] r1_entry_c;

    always_comb begin
        p1_in[0] = 41'd0;
        p1_in[1] = 41'd0;
        p1_in[2] = 41'd0;
        if ((state == S_P1) && (arr_a < IMG_WIDTH)) begin
            if (p1_row > 0)
                p1_in[0] = raw_rd[p1_bank_m1];
            p1_in[1] = raw_rd[p1_bank_0];
            if ((p1_row + 1) < IMG_HEIGHT)
                p1_in[2] = raw_rd[p1_bank_p1];
        end
        for (pr = 0; pr < 3; pr = pr + 1) begin
            p1_win_next[pr*3 + 0] = p1_win[pr*3 + 1];
            p1_win_next[pr*3 + 1] = p1_win[pr*3 + 2];
            p1_win_next[pr*3 + 2] = p1_in[pr];
        end
        p1_num = 0;
        p1_den = 0;
        p1_w   = 0;
        for (pr = 0; pr < 3; pr = pr + 1) begin
            for (pc = 0; pc < 3; pc = pc + 1) begin
                if (!((pr == 1) && (pc == 1))) begin
                    if (p1_win_next[pr*3 + pc][40]) begin
                        p1_w = ((pr == 1) || (pc == 1)) ? 2 : 1;
                        p1_num = p1_num + p1_w * p1_win_next[pr*3 + pc][31:16];
                        p1_den = p1_den + p1_w;
                    end
                end
            end
        end
        p1_v_c = 1'b0;
        p1_val_c = 16'd0;
        if (p1_win_next[4][40]) begin
            p1_v_c = 1'b1;
            p1_val_c = p1_win_next[4][31:16];
        end else if (p1_den > 0) begin
            p1_v_c = 1'b1;
            p1_val_c = div_u24((2*p1_num + p1_den), (2*p1_den));
        end
        r1_entry_c = {p1_v_c, p1_val_c};
    end

    // ------------------------------------------------------------------
    // Pass 2 streaming window (r1 ring -> r2 row)
    // ------------------------------------------------------------------
    logic [16:0] r1_in [0:2];
    logic [16:0] r1_win [0:8];
    logic [16:0] r1_win_next [0:8];
    int pr2, pc2, p2_num, p2_den, p2_w;
    logic r2_v_c;
    logic [15:0] r2_val_c;

    always_comb begin
        r1_in[0] = 17'd0;
        r1_in[1] = 17'd0;
        r1_in[2] = 17'd0;
        if ((state == S_P2) && (arr_a < IMG_WIDTH)) begin
            if (eng_row > 0)
                r1_in[0] = r1_rd[m3_dec(eng_slot3)];
            r1_in[1] = r1_rd[eng_slot3];
            if ((eng_row + 1) < IMG_HEIGHT)
                r1_in[2] = r1_rd[m3_inc(eng_slot3)];
        end
        for (pr2 = 0; pr2 < 3; pr2 = pr2 + 1) begin
            r1_win_next[pr2*3 + 0] = r1_win[pr2*3 + 1];
            r1_win_next[pr2*3 + 1] = r1_win[pr2*3 + 2];
            r1_win_next[pr2*3 + 2] = r1_in[pr2];
        end
        p2_num = 0;
        p2_den = 0;
        p2_w   = 0;
        for (pr2 = 0; pr2 < 3; pr2 = pr2 + 1) begin
            for (pc2 = 0; pc2 < 3; pc2 = pc2 + 1) begin
                if (!((pr2 == 1) && (pc2 == 1))) begin
                    if (r1_win_next[pr2*3 + pc2][16]) begin
                        p2_w = ((pr2 == 1) || (pc2 == 1)) ? 2 : 1;
                        p2_num = p2_num + p2_w * r1_win_next[pr2*3 + pc2][15:0];
                        p2_den = p2_den + p2_w;
                    end
                end
            end
        end
        r2_v_c = 1'b0;
        r2_val_c = 16'd0;
        if (r1_win_next[4][16]) begin
            r2_v_c = 1'b1;
            r2_val_c = r1_win_next[4][15:0];
        end else if (p2_den > 0) begin
            r2_v_c = 1'b1;
            r2_val_c = div_u24((2*p2_num + p2_den), (2*p2_den));
        end
    end

    // ------------------------------------------------------------------
    // Forward left scan state
    // ------------------------------------------------------------------
    logic has_left, has_right;
    logic [15:0] left_val, right_val;
    logic [11:0] left_dist_prev, right_dist_prev;
    logic [11:0] fwd_dL;
    logic [27:0] left_entry_c;
    always_comb begin
        if (has_left)
            fwd_dL = left_dist_prev + 12'd1;
        else
            fwd_dL = 12'hFFF;
        left_entry_c = {left_val, fwd_dL};
    end

    // ------------------------------------------------------------------
    // Backward right scan + fallback combinational
    // ------------------------------------------------------------------
    logic [15:0] bwd_lval, bwd_rval, bwd_df;
    logic [11:0] bwd_dL, bwd_dR;
    logic bwd_lavail, bwd_ravail, bwd_vf, bwd_r2v;
    logic [15:0] bwd_r2val;
    int bwd_lv_i, bwd_rv_i, bwd_dl_i, bwd_dr_i;
    int bwd_num_i, bwd_den_i;
    logic [23:0] bwd_q_u;
    logic [40:0] bwd_pre;
    logic [57:0] bwd_entry_c;

    always_comb begin
        bwd_r2v   = r2_rd[16];
        bwd_r2val = r2_rd[15:0];
        bwd_lval  = left_rd[27:12];
        bwd_dL    = left_rd[11:0];
        bwd_rval  = right_val;
        if (has_right)
            bwd_dR = right_dist_prev + 12'd1;
        else
            bwd_dR = 12'hFFF;
        bwd_pre   = raw_rd[eng_row[1:0]];
        bwd_lavail = (bwd_dL != 12'hFFF) &&
                     ((fill_max_dist == 12'd0) || (bwd_dL <= fill_max_dist));
        bwd_ravail = has_right &&
                     ((fill_max_dist == 12'd0) || (bwd_dR <= fill_max_dist));
        bwd_vf    = 1'b0;
        bwd_df    = 16'd0;
        bwd_lv_i  = bwd_lval;
        bwd_rv_i  = bwd_rval;
        bwd_dl_i  = bwd_dL;
        bwd_dr_i  = bwd_dR;
        bwd_num_i = 0;
        bwd_den_i = 0;
        bwd_q_u   = 24'd0;

        if (!cfg_fill) begin
            bwd_vf = bwd_pre[40];
            bwd_df = bwd_pre[40] ? bwd_pre[31:16] : 16'd0;
        end else if (bwd_r2v) begin
            bwd_vf = 1'b1;
            bwd_df = bwd_r2val;
        end else if (!bwd_lavail && !bwd_ravail) begin
            bwd_vf = 1'b0;
            bwd_df = 16'd0;
        end else if (bwd_lavail && !bwd_ravail) begin
            bwd_vf = 1'b1;
            bwd_df = bwd_lval;
        end else if (!bwd_lavail && bwd_ravail) begin
            bwd_vf = 1'b1;
            bwd_df = bwd_rval;
        end else if (!cfg_linear) begin
            bwd_vf = 1'b1;
            if (bwd_dL <= bwd_dR)
                bwd_df = bwd_lval;
            else
                bwd_df = bwd_rval;
        end else begin
            bwd_num_i = bwd_lv_i * bwd_dr_i + bwd_rv_i * bwd_dl_i +
                        ((bwd_dl_i + bwd_dr_i) >> 1);
            bwd_den_i = bwd_dl_i + bwd_dr_i;
            bwd_q_u   = div_u24(bwd_num_i, bwd_den_i);
            bwd_vf    = 1'b1;
            bwd_df    = bwd_q_u[15:0];
        end
        bwd_entry_c = {bwd_df, bwd_vf, bwd_pre};
    end

    // ------------------------------------------------------------------
    // Main fill engine
    // ------------------------------------------------------------------
    int p1_target_cur, raw_need;
    always_comb begin
        if ((eng_row + 1) < IMG_HEIGHT)
            p1_target_cur = eng_row + 1;
        else
            p1_target_cur = IMG_HEIGHT - 1;
        if ((p1_row + 1) < IMG_HEIGHT)
            raw_need = p1_row + 1;
        else
            raw_need = IMG_HEIGHT - 1;
    end

    logic [63:0] out_word_c;
    assign out_word_c = {out_rd[57:42], 6'b0, out_rd[41:0]};
    assign out_valid = out_v_r;
    assign out_data  = out_d_r;

    integer wi;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            eng_row      <= 0;
            eng_slot3    <= 2'd0;
            p1_row       <= 0;
            p1_slot3     <= 2'd0;
            p1_issue_a   <= 0;
            issue_a      <= 0;
            issue_vld_r  <= 1'b0;
            issue_go     <= 1'b0;
            arr_vld      <= 1'b0;
            arr_a        <= 0;
            arr_state    <= S_IDLE;
            p1_started   <= 1'b0;
            r1_we_r      <= 1'b0;
            r1_wa_r      <= 10'd0;
            r1_wd_r      <= 17'd0;
            r1_wb_r      <= 2'd0;
            r2_we_r      <= 1'b0;
            r2_wa_r      <= 10'd0;
            r2_wd_r      <= 17'd0;
            left_we_r    <= 1'b0;
            left_wa_r    <= 10'd0;
            left_wd_r    <= 28'd0;
            out_we_r     <= 1'b0;
            out_wa_r     <= 10'd0;
            out_wd_r     <= 58'd0;
            has_left     <= 1'b0;
            has_right    <= 1'b0;
            left_val     <= 16'd0;
            right_val    <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
            emit_col     <= 0;
            emit_wait    <= 0;
            out_v_r      <= 1'b0;
            out_d_r      <= 64'd0;
            for (wi = 0; wi < 9; wi = wi + 1) begin
                p1_win[wi] <= 41'd0;
                r1_win[wi] <= 17'd0;
            end
        end else if (abort) begin
            state        <= S_IDLE;
            issue_vld_r  <= 1'b0;
            issue_go     <= 1'b0;
            arr_vld      <= 1'b0;
            p1_started   <= 1'b0;
            r1_we_r      <= 1'b0;
            r2_we_r      <= 1'b0;
            left_we_r    <= 1'b0;
            out_we_r     <= 1'b0;
            out_v_r      <= 1'b0;
            out_d_r      <= 64'd0;
            emit_col     <= 0;
            emit_wait    <= 0;
            eng_row      <= 0;
            eng_slot3    <= 2'd0;
            p1_row       <= 0;
            p1_slot3     <= 2'd0;
            for (wi = 0; wi < 9; wi = wi + 1) begin
                p1_win[wi] <= 41'd0;
                r1_win[wi] <= 17'd0;
            end
        end else if (frame_start) begin
            state        <= S_DECIDE;
            eng_row      <= 0;
            eng_slot3    <= 2'd0;
            p1_row       <= 0;
            p1_slot3     <= 2'd0;
            issue_vld_r  <= 1'b0;
            issue_go     <= 1'b0;
            issue_a      <= 0;
            arr_vld      <= 1'b0;
            p1_started   <= 1'b0;
            r1_we_r      <= 1'b0;
            r2_we_r      <= 1'b0;
            left_we_r    <= 1'b0;
            out_we_r     <= 1'b0;
            has_left     <= 1'b0;
            has_right    <= 1'b0;
            left_val     <= 16'd0;
            right_val    <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
            emit_col     <= 0;
            emit_wait    <= 0;
            out_v_r      <= 1'b0;
            out_d_r      <= 64'd0;
            for (wi = 0; wi < 9; wi = wi + 1) begin
                p1_win[wi] <= 41'd0;
                r1_win[wi] <= 17'd0;
            end
        end else begin
            // Default: clear one-cycle RAM write strobes.
            r1_we_r   <= 1'b0;
            r2_we_r   <= 1'b0;
            left_we_r <= 1'b0;
            out_we_r  <= 1'b0;

            // Read-request pipeline and arrival tag pipeline.
            arr_vld   <= issue_vld_r;
            arr_a     <= issue_a;
            arr_state <= state;
            if (issue_go) begin
                issue_vld_r <= 1'b1;
                issue_go    <= 1'b0;
            end else if (issue_vld_r) begin
                if ((state == S_P1) || (state == S_P2)) begin
                    if (issue_a == IMG_WIDTH)
                        issue_vld_r <= 1'b0;
                    else
                        issue_a <= issue_a + 1;
                end else if (state == S_FW) begin
                    if (issue_a == (IMG_WIDTH - 1))
                        issue_vld_r <= 1'b0;
                    else
                        issue_a <= issue_a + 1;
                end else if (state == S_BW) begin
                    if (issue_a == 0)
                        issue_vld_r <= 1'b0;
                    else
                        issue_a <= issue_a - 1;
                end else begin
                    issue_vld_r <= 1'b0;
                end
            end

            case (state)
                S_IDLE: begin
                    issue_vld_r <= 1'b0;
                    out_v_r <= 1'b0;
                end
                S_DECIDE: begin
                    issue_vld_r <= 1'b0;
                    issue_a <= 0;
                    if (p1_row <= p1_target_cur) begin
                        state <= S_P1;
                        p1_started <= 1'b0;
                        issue_go <= 1'b0;
                        for (wi = 0; wi < 9; wi = wi + 1)
                            p1_win[wi] <= 41'd0;
                    end else begin
                        state <= S_P2;
                        issue_go <= 1'b1;
                        for (wi = 0; wi < 9; wi = wi + 1)
                            r1_win[wi] <= 17'd0;
                    end
                end
                S_P1: begin
                    if (!p1_started) begin
                        issue_vld_r <= 1'b0;
                        if (rows_written > raw_need) begin
                            issue_go <= 1'b1;
                            issue_a <= 0;
                            p1_started <= 1'b1;
                        end
                    end
                    if (arr_vld && (arr_state == S_P1)) begin
                        for (wi = 0; wi < 9; wi = wi + 1)
                            p1_win[wi] <= p1_win_next[wi];
                        if ((arr_a >= 1) && (arr_a <= IMG_WIDTH)) begin
                            r1_we_r <= 1'b1;
                            r1_wa_r <= arr_a[9:0] - 10'd1;
                            r1_wd_r <= r1_entry_c;
                            r1_wb_r <= p1_slot3;
                        end
                        if (arr_a == IMG_WIDTH) begin
                            p1_row   <= p1_row + 1;
                            p1_slot3 <= m3_inc(p1_slot3);
                            issue_vld_r <= 1'b0;
                            if ((p1_row + 1) <= p1_target_cur) begin
                                state <= S_P1;
                                p1_started <= 1'b0;
                                issue_go <= 1'b0;
                                for (wi = 0; wi < 9; wi = wi + 1)
                                    p1_win[wi] <= 41'd0;
                            end else begin
                                state <= S_P2;
                                issue_go <= 1'b1;
                                issue_a <= 0;
                                for (wi = 0; wi < 9; wi = wi + 1)
                                    r1_win[wi] <= 17'd0;
                            end
                        end
                    end
                end
                S_P2: begin
                    if (arr_vld && (arr_state == S_P2)) begin
                        for (wi = 0; wi < 9; wi = wi + 1)
                            r1_win[wi] <= r1_win_next[wi];
                        if ((arr_a >= 1) && (arr_a <= IMG_WIDTH)) begin
                            r2_we_r <= 1'b1;
                            r2_wa_r <= arr_a[9:0] - 10'd1;
                            r2_wd_r <= {r2_v_c, r2_val_c};
                        end
                        if (arr_a == IMG_WIDTH) begin
                            state <= S_FW;
                            issue_vld_r <= 1'b0;
                            issue_go <= 1'b1;
                            issue_a <= 0;
                            has_left <= 1'b0;
                            left_val <= 16'd0;
                            left_dist_prev <= 12'd0;
                        end
                    end
                end
                S_FW: begin
                    if (arr_vld && (arr_state == S_FW)) begin
                        left_we_r <= 1'b1;
                        left_wa_r <= arr_a[9:0];
                        left_wd_r <= left_entry_c;
                        if (r2_rd[16]) begin
                            has_left <= 1'b1;
                            left_val <= r2_rd[15:0];
                            left_dist_prev <= 12'd0;
                        end else if (has_left) begin
                            left_dist_prev <= left_dist_prev + 12'd1;
                        end
                        if (arr_a == (IMG_WIDTH - 1)) begin
                            state <= S_BW;
                            issue_vld_r <= 1'b0;
                            issue_go <= 1'b1;
                            issue_a <= IMG_WIDTH - 1;
                            has_right <= 1'b0;
                            right_val <= 16'd0;
                            right_dist_prev <= 12'd0;
                        end
                    end
                end
                S_BW: begin
                    if (arr_vld && (arr_state == S_BW)) begin
                        out_we_r <= 1'b1;
                        out_wa_r <= arr_a[9:0];
                        out_wd_r <= bwd_entry_c;
                        if (r2_rd[16]) begin
                            has_right <= 1'b1;
                            right_val <= r2_rd[15:0];
                            right_dist_prev <= 12'd0;
                        end else if (has_right) begin
                            right_dist_prev <= right_dist_prev + 12'd1;
                        end
                        if (arr_a == 0) begin
                            state <= S_EMIT;
                            issue_vld_r <= 1'b0;
                            issue_go <= 1'b0;
                            emit_col <= 0;
                            emit_wait <= 2;
                            out_v_r <= 1'b0;
                        end
                    end
                end
                S_EMIT: begin
                    if (emit_wait != 0) begin
                        emit_wait <= emit_wait - 1;
                    end else if (!out_v_r) begin
                        out_v_r <= 1'b1;
                        out_d_r <= out_word_c;
                    end
                    if (out_v_r && out_ready) begin
                        out_v_r <= 1'b0;
                        if (emit_col == (IMG_WIDTH - 1)) begin
                            if (eng_row == (IMG_HEIGHT - 1)) begin
                                state <= S_IDLE;
                                eng_row <= IMG_HEIGHT;
                            end else begin
                                eng_row   <= eng_row + 1;
                                eng_slot3 <= m3_inc(eng_slot3);
                                state     <= S_DECIDE;
                            end
                        end else begin
                            emit_col  <= emit_col + 1;
                            emit_wait <= 1;
                        end
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused;
    assign _unused = &{1'b0, backend_cfg[2], eng_ecol, p1_issue_a};
    /* verilator lint_on UNUSEDSIGNAL */

endmodule
