//============================================================================
// sgm_backend.sv
// Backend for the SGM 4-path pipeline:
//   * winner-margin confidence (second = min_{d != d*} Ssum[d])
//   * sub-pixel parabola fit, Q12.4, exact integer rounding (SPEC 2.4)
//   * in-row bidirectional nearest-valid hole filling (nearest / linear,
//     FILL_MAX_DIST, tie -> left) (SPEC 2.5)
//   * optional 3x3 median of valid_filled neighbours (SPEC 2.6)
//
// Input  : from sgm_core, one pixel per accepted beat: d* (in_disp) and the
//          full Ssum vector (D x SUM_WIDTH, d=0 at the LSB).
// Output : 64-bit packed word (SPEC 2.7):
//          {disp_final[15:0], 6'b0, valid_filled, valid_raw,
//           confidence[7:0], disp_sub[15:0], disp_int[15:0]}
//
// Architecture (row-streaming, behavioural line buffers, no vendor IP):
//   1. Input writer computes confidence / valid_raw / disp_sub and stores the
//      41-bit pre-field vector into a 2-bank line buffer (pre_buf).
//   2. Fill engine (per row): forward scan records left nearest valid value
//      and distance; backward scan computes right nearest and the filled
//      result into out_buf; emit phase outputs (or writes into the median
//      ring buffer).  Three passes per row (~3W cycles) keep up with the
//      4-cycle-per-pixel core input.
//   3. Optional median engine: 4-slot ring of filled rows, 3x3 median of
//      valid_filled neighbours, 1 pixel/cycle, adds ~2 rows latency.
//
// Backpressure: output is a valid/ready stream.  If out_ready is low the
// emitting engine freezes; flow control on the line buffers then stalls the
// input writer (in_ready low), so no pixel is lost or duplicated.  A slot is
// never overwritten while still needed by the median engine.
//============================================================================
module sgm_backend #(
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
    input  logic [3:0]                  backend_cfg,      // [0]subpix [1]fill [2]median [3]linear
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

    logic cfg_subpix, cfg_fill, cfg_median, cfg_linear;
    assign cfg_subpix = backend_cfg[0];
    assign cfg_fill   = backend_cfg[1];
    assign cfg_median = backend_cfg[2];
    assign cfg_linear = backend_cfg[3];

    // ------------------------------------------------------------------
    // Declarations (state first, then combinational)
    // ------------------------------------------------------------------
    logic                    backend_active;
    int                      wr_row, wr_col, rows_written;

    logic [PRE_W-1:0]        pre_buf [0:1][0:IMG_WIDTH-1];

    // fill engine
    localparam logic [1:0] E_IDLE = 2'd0;
    localparam logic [1:0] E_FWD  = 2'd1;
    localparam logic [1:0] E_BWD  = 2'd2;
    localparam logic [1:0] E_EMIT = 2'd3;
    logic [1:0]              e_state;
    int                      eng_row, fwd_col, bwd_col, emit_col;
    logic                    has_left, has_right;
    logic [15:0]             left_val, right_val;
    logic [11:0]             left_dist_prev, right_dist_prev;
    logic [27:0]             left_buf [0:IMG_WIDTH-1];
    logic [OUT_BUF_W-1:0]    out_buf  [0:IMG_WIDTH-1];

    // median engine
    logic                    med_run;
    int                      med_row, med_col, med_rows_written;
    logic [OUT_BUF_W-1:0]    med_buf [0:3][0:IMG_WIDTH-1];

    // input pre-computation
    logic [PRE_W-1:0]        in_pre;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0] din;
    logic [15:0]             disp_sub_c;
    logic [7:0]              conf_c;
    logic                    raw_valid_c;
    logic [SUM_WIDTH-1:0]    best_q, second_q;
    int                      sd, d_int_i;
    int                      c0i, cmi, cpi, den_i, num_i, abs_i, t_i, q_i;
    int                      delta_i, base_i, sub_i, diff_i, bitq;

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

        // second = min_{d != d*} Ssum[d] (ties with the winner count)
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

        // sub-pixel parabola (SPEC 2.4)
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
    // Input writer: accept core pixels into the 2-bank line buffer.
    // Row k may be written while the fill engine still processes row k-1;
    // row k uses the bank of row k%2, so the engine must have finished
    // row k-2 (eng_row >= k-1), i.e. wr_row <= eng_row + 1.
    // ------------------------------------------------------------------
    assign in_ready = backend_active && (wr_row < IMG_HEIGHT) &&
                      (wr_row <= (eng_row + 1)) && !abort;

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
            pre_buf[wr_row % 2][wr_col] <= in_pre;
            if (wr_col == IMG_WIDTH - 1) begin
                wr_col       <= 0;
                wr_row       <= wr_row + 1;
                rows_written <= rows_written + 1;
            end else begin
                wr_col <= wr_col + 1;
            end
        end
    end

    // ------------------------------------------------------------------
    // Fill engine combinational helpers
    // ------------------------------------------------------------------
    logic [PRE_W-1:0]     fwd_pre, bwd_pre;
    logic                 fwd_valid_cur, bwd_valid_cur;
    logic [15:0]          fwd_sub_cur, bwd_sub_cur;
    logic [11:0]          fwd_dL, bwd_dL, bwd_dR;
    logic [27:0]          fwd_left_entry, bwd_left_entry;
    logic [15:0]          bwd_left_val, bwd_right_val;
    logic                 bwd_left_avail, bwd_right_avail;
    logic [15:0]          bwd_df;
    logic                 bwd_vf;
    int                   lv_i, rv_i, dl_i, dr_i, lin_num_i, lin_den_i, lin_q_i;

    always_comb begin
        fwd_pre = pre_buf[eng_row % 2][fwd_col];
        fwd_valid_cur = fwd_pre[40];
        fwd_sub_cur   = fwd_pre[31:16];
        if (has_left)
            fwd_dL = left_dist_prev + 12'd1;
        else
            fwd_dL = 12'hFFF;
        fwd_left_entry = {left_val, fwd_dL};
    end

    always_comb begin
        bwd_pre = pre_buf[eng_row % 2][bwd_col];
        bwd_left_entry = left_buf[bwd_col];
        bwd_valid_cur  = bwd_pre[40];
        bwd_sub_cur    = bwd_pre[31:16];
        bwd_dL         = bwd_left_entry[11:0];
        bwd_left_val   = bwd_left_entry[27:12];
        bwd_right_val  = right_val;
        if (has_right)
            bwd_dR = right_dist_prev + 12'd1;
        else
            bwd_dR = 12'hFFF;

        bwd_left_avail  = (bwd_dL != 12'hFFF) &&
                          ((fill_max_dist == 12'd0) || (bwd_dL <= fill_max_dist));
        bwd_right_avail = has_right &&
                          ((fill_max_dist == 12'd0) || (bwd_dR <= fill_max_dist));

        bwd_vf = 1'b0;
        bwd_df = 16'd0;
        lin_num_i = 0;
        lin_den_i = 0;
        lin_q_i   = 0;
        lv_i = bwd_left_val;
        rv_i = bwd_right_val;
        dl_i = bwd_dL;
        dr_i = bwd_dR;

        if (bwd_valid_cur) begin
            bwd_vf = 1'b1;
            bwd_df = bwd_sub_cur;
        end else if (!cfg_fill) begin
            bwd_vf = 1'b0;
            bwd_df = 16'd0;
        end else if (!bwd_left_avail && !bwd_right_avail) begin
            bwd_vf = 1'b0;
            bwd_df = 16'd0;
        end else if (bwd_left_avail && !bwd_right_avail) begin
            bwd_vf = 1'b1;
            bwd_df = bwd_left_val;
        end else if (!bwd_left_avail && bwd_right_avail) begin
            bwd_vf = 1'b1;
            bwd_df = bwd_right_val;
        end else if (!cfg_linear) begin
            // nearest neighbour, tie goes to the left side
            bwd_vf = 1'b1;
            if (bwd_dL <= bwd_dR)
                bwd_df = bwd_left_val;
            else
                bwd_df = bwd_right_val;
        end else begin
            // linear interpolation (Q12.4, integer rounding)
            lin_num_i = lv_i * dr_i + rv_i * dl_i + ((dl_i + dr_i) >> 1);
            lin_den_i = dl_i + dr_i;
            lin_q_i   = lin_num_i / lin_den_i;
            bwd_vf = 1'b1;
            bwd_df = lin_q_i[15:0];
        end
    end

    // median slot safety: slot for row eng_row is (eng_row % 4); the row it
    // overwrites (eng_row-4) is no longer used once the median engine has
    // completed output rows through eng_row-3, i.e. med_row >= eng_row-2.
    logic med_slot_ok;
    always_comb begin
        med_slot_ok = (eng_row < 4) || (med_row >= (eng_row - 2));
    end

    // ------------------------------------------------------------------
    // Fill engine sequential
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            e_state         <= E_IDLE;
            eng_row         <= 0;
            fwd_col         <= 0;
            bwd_col         <= 0;
            emit_col        <= 0;
            has_left        <= 1'b0;
            has_right       <= 1'b0;
            left_val        <= 16'd0;
            right_val       <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
            med_rows_written <= 0;
        end else if (abort) begin
            e_state         <= E_IDLE;
            eng_row         <= 0;
            fwd_col         <= 0;
            bwd_col         <= 0;
            emit_col        <= 0;
            has_left        <= 1'b0;
            has_right       <= 1'b0;
            left_val        <= 16'd0;
            right_val       <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
            med_rows_written <= 0;
        end else if (frame_start) begin
            e_state         <= E_IDLE;
            eng_row         <= 0;
            fwd_col         <= 0;
            bwd_col         <= 0;
            emit_col        <= 0;
            has_left        <= 1'b0;
            has_right       <= 1'b0;
            left_val        <= 16'd0;
            right_val       <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
            med_rows_written <= 0;
        end else begin
            case (e_state)
                E_IDLE: begin
                    if ((eng_row < rows_written) && (eng_row < IMG_HEIGHT)) begin
                        e_state        <= E_FWD;
                        fwd_col        <= 0;
                        has_left       <= 1'b0;
                        left_val       <= 16'd0;
                        left_dist_prev <= 12'd0;
                    end
                end
                E_FWD: begin
                    left_buf[fwd_col] <= fwd_left_entry;
                    if (fwd_valid_cur) begin
                        has_left       <= 1'b1;
                        left_val       <= fwd_sub_cur;
                        left_dist_prev <= 12'd0;
                    end else if (has_left) begin
                        left_dist_prev <= left_dist_prev + 12'd1;
                    end
                    if (fwd_col == IMG_WIDTH - 1) begin
                        e_state         <= E_BWD;
                        bwd_col         <= IMG_WIDTH - 1;
                        has_right       <= 1'b0;
                        right_val       <= 16'd0;
                        right_dist_prev <= 12'd0;
                    end else begin
                        fwd_col <= fwd_col + 1;
                    end
                end
                E_BWD: begin
                    out_buf[bwd_col] <= {bwd_df, bwd_vf, bwd_pre};
                    if (bwd_valid_cur) begin
                        has_right       <= 1'b1;
                        right_val       <= bwd_sub_cur;
                        right_dist_prev <= 12'd0;
                    end else if (has_right) begin
                        right_dist_prev <= right_dist_prev + 12'd1;
                    end
                    if (bwd_col == 0) begin
                        e_state  <= E_EMIT;
                        emit_col <= 0;
                    end else begin
                        bwd_col <= bwd_col - 1;
                    end
                end
                E_EMIT: begin
                    if (cfg_median) begin
                        if (med_slot_ok) begin
                            med_buf[eng_row % 4][emit_col] <= out_buf[emit_col];
                            if (emit_col == IMG_WIDTH - 1) begin
                                e_state          <= E_IDLE;
                                eng_row          <= eng_row + 1;
                                med_rows_written <= med_rows_written + 1;
                                emit_col         <= 0;
                            end else begin
                                emit_col <= emit_col + 1;
                            end
                        end
                    end else begin
                        if (out_valid && out_ready) begin
                            if (emit_col == IMG_WIDTH - 1) begin
                                e_state          <= E_IDLE;
                                eng_row          <= eng_row + 1;
                                med_rows_written <= med_rows_written + 1;
                                emit_col         <= 0;
                            end else begin
                                emit_col <= emit_col + 1;
                            end
                        end
                    end
                end
                default: e_state <= E_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Median engine
    // ------------------------------------------------------------------
    int     need_row_i;
    logic   med_start_ok;
    always_comb begin
        if ((med_row + 1) < IMG_HEIGHT)
            need_row_i = med_row + 1;
        else
            need_row_i = IMG_HEIGHT - 1;
        med_start_ok = cfg_median && (med_row < IMG_HEIGHT) &&
                       (med_rows_written > need_row_i);
    end

    logic [63:0] med_word;
    logic [15:0] med_df;
    logic        med_vf;
    logic [15:0] mvals  [0:8];
    logic [15:0] msorted [0:8];
    logic [OUT_BUF_W-1:0] mentry;
    logic [16:0] med_avg;
    integer mdr, mdc, mi, mj, mrr, mcc, mn;
    logic [15:0] mtmp;

    always_comb begin
        med_vf   = 1'b0;
        med_df   = 16'd0;
        med_avg  = 17'd0;
        med_word = 64'd0;
        mtmp     = 16'd0;
        for (mi = 0; mi < 9; mi = mi + 1)
            mvals[mi] = 16'hFFFF;
        mn = 0;
        for (mdr = -1; mdr <= 1; mdr = mdr + 1) begin
            mrr = med_row + mdr;
            for (mdc = -1; mdc <= 1; mdc = mdc + 1) begin
                mcc = med_col + mdc;
                if ((mrr >= 0) && (mrr < IMG_HEIGHT) &&
                    (mcc >= 0) && (mcc < IMG_WIDTH)) begin
                    mentry = med_buf[mrr % 4][mcc];
                    if (mentry[41]) begin
                        mvals[mn] = mentry[57:42];
                        mn = mn + 1;
                    end
                end
            end
        end
        for (mi = 0; mi < 9; mi = mi + 1)
            msorted[mi] = mvals[mi];
        // ascending bubble sort of the 9 candidates (fixed loop bounds)
        for (mi = 0; mi < 9; mi = mi + 1) begin
            for (mj = 0; mj < 8; mj = mj + 1) begin
                if (msorted[mj] > msorted[mj+1]) begin
                    mtmp = msorted[mj];
                    msorted[mj] = msorted[mj+1];
                    msorted[mj+1] = mtmp;
                end
            end
        end
        if (mn == 0) begin
            med_vf = 1'b0;
            med_df = 16'd0;
        end else if ((mn % 2) == 1) begin
            med_vf = 1'b1;
            med_df = msorted[mn / 2];
        end else begin
            med_vf = 1'b1;
            med_avg = {1'b0, msorted[(mn/2)-1]} + {1'b0, msorted[mn/2]} + 17'd1;
            med_df = med_avg[16:1];
        end
        mentry = med_buf[med_row % 4][med_col];
        med_word = {med_df, 6'b0, med_vf, mentry[40:0]};
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            med_run <= 1'b0;
            med_row <= 0;
            med_col <= 0;
        end else if (abort) begin
            med_run <= 1'b0;
            med_row <= 0;
            med_col <= 0;
        end else if (frame_start) begin
            med_run <= 1'b0;
            med_row <= 0;
            med_col <= 0;
        end else begin
            if (!med_run) begin
                if (med_start_ok) begin
                    med_run <= 1'b1;
                    med_col <= 0;
                end
            end else begin
                if (out_valid && out_ready) begin
                    if (med_col == IMG_WIDTH - 1) begin
                        med_run <= 1'b0;
                        med_row <= med_row + 1;
                        med_col <= 0;
                    end else begin
                        med_col <= med_col + 1;
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Output multiplexer
    // ------------------------------------------------------------------
    always_comb begin
        if (cfg_median) begin
            out_valid = med_run;
            out_data  = med_word;
        end else begin
            out_valid = (e_state == E_EMIT);
            out_data  = {out_buf[emit_col][57:42], 6'b0, out_buf[emit_col][41:0]};
        end
    end

endmodule
