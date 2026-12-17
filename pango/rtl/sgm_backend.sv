//============================================================================
// sgm_backend.sv
// Backend for the SGM 4-path pipeline (SPEC v0.3, section 2):
//   * winner-margin confidence over feasible candidates only
//     (second = min_{d != d*, d <= col} Ssum[d]); border pixels where the
//     left-mask/census support is incomplete are marked valid_raw=0
//   * sub-pixel parabola fit, Q12.4, exact integer rounding (SPEC 2.4)
//   * hole filling (SPEC 2.5):
//       - 2 synchronous 3x3 distance-weighted interpolation passes
//         (orthogonal weight 2, diagonal weight 1, centre excluded, only
//          previous-pass valid values, round half up:
//          floor((2*num+den)/(2*den)))
//       - in-row bidirectional nearest/linear fallback for the residual
//         holes still invalid after the 2 passes (FILL_MODE, FILL_MAX_DIST,
//         tie -> left)
//   * optional 3x3 median of valid_filled neighbours (SPEC 2.6)
//
// Input  : from sgm_core, one pixel per accepted beat: d* (in_disp) and the
//          full Ssum vector (D x SUM_WIDTH, d=0 at the LSB).
// Output : 64-bit packed word (SPEC 2.7):
//          {disp_final[15:0], 6'b0, valid_filled, valid_raw,
//           confidence[7:0], disp_sub[15:0], disp_int[15:0]}
//
// Architecture (row-streaming, behavioural line buffers, no vendor IP, no
// frame buffer):
//   1. Input writer computes confidence / valid_raw / disp_sub and stores the
//      41-bit pre-field vector into a 4-row raw ring (pre_buf).
//   2. Fill engine, one row k per iteration (~3W cycles when raw data is
//      available, well within the 4-cycle/pixel core rate):
//        S_INIT : 3x3 weighted pass 1 for row 0          -> r1_buf[0]
//        S_R1   : 3x3 weighted pass 1 for row k+1        -> r1_buf[(k+1)%3]
//        S_R2   : 3x3 weighted pass 2 for row k          -> r2_buf, and the
//                 forward left-nearest scan for row k   -> left_buf
//        S_BWD  : backward right-nearest scan + fallback -> fill_ring[k%4]
//      A pass only reads the previous pass' buffers, so each pass is
//      globally synchronous: a pixel filled in pass 1 is never used by
//      another pixel of pass 1 (it is only visible to pass 2 through
//      r1_buf).  FALLBACK uses the pass-2 valid/value (r2_buf) as its
//      definition; FILL_MODE only affects this residual fallback.
//   3. Output engine (per row, in raster order):
//        - MEDIAN_EN=0: direct read of fill_ring[emit_row%4][emit_col].
//        - MEDIAN_EN=1: 3x3 median of valid_filled neighbours reading
//          fill_ring rows (4-slot ring), ~2 rows latency.
//      The fill engine may overwrite a fill_ring slot only after the output
//      engine has finished the row that was in that slot (ring safety
//      condition), otherwise it stalls.
//
// Backpressure: output is a valid/ready stream.  If out_ready is low the
// emitter freezes; the fill engine then stalls when fill_ring is full, and
// the raw writer stalls via in_ready, so no pixel is lost or duplicated and
// out_data/out_valid stay stable during a stall.  abort / frame_start clear
// all pointers and state.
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
    // Left margin containing the zero-census / left-support artifacts
    // (diagnosed on Adirondack: cols 0..23; error rate converges beyond 24).
    // Cap at D-1 so D=32 still exposes the full 0..31 difference range.
    // Narrow test frames keep the outer 2-column border only.
    localparam int LEFT_GUARD =
        (IMG_WIDTH >= (2 * D)) ? (((D - 1) < 24) ? (D - 1) : 24) : 2;

    // raw ring: 4 rows (row k-1..k+2 accessible while row k is processed)
    // r1 ring : 3 rows (rows k-1,k,k+1 for pass 2)
    // fill ring: 4 rows for the optional median / direct emitter
    localparam int RAW_DEPTH = 4;
    localparam int R1_DEPTH  = 3;
    localparam int FILL_DEPTH = 4;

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

    // raw pre-field ring buffer: {valid_raw, conf, disp_sub, disp_int}
    logic [PRE_W-1:0]        pre_buf [0:RAW_DEPTH-1][0:IMG_WIDTH-1];

    // fill engine state
    localparam logic [2:0] E_IDLE = 3'd0;
    localparam logic [2:0] E_INIT = 3'd1;
    localparam logic [2:0] E_R1   = 3'd2;
    localparam logic [2:0] E_R2   = 3'd3;
    localparam logic [2:0] E_BWD  = 3'd4;
    logic [2:0]              e_state;
    int                      eng_row, ecol, filled_rows;
    logic [1:0]              eng_slot3;   // eng_row mod 3 (r1_buf ring slot)

    // pass-1 ring: {valid, val[15:0], pre[40:0]}
    logic [OUT_BUF_W-1:0]    r1_buf [0:R1_DEPTH-1][0:IMG_WIDTH-1];
    // pass-2 row (same layout) and forward left-nearest entries
    logic [OUT_BUF_W-1:0]    r2_buf [0:IMG_WIDTH-1];
    logic [27:0]             left_buf [0:IMG_WIDTH-1];
    // filled rows ring: {disp_final[15:0], valid_filled, pre[40:0]}
    logic [OUT_BUF_W-1:0]    fill_ring [0:FILL_DEPTH-1][0:IMG_WIDTH-1];

    // fill engine scan state
    logic                    has_left, has_right;
    logic [15:0]             left_val, right_val;
    logic [11:0]             left_dist_prev, right_dist_prev;

    // direct emitter (MEDIAN_EN=0)
    int                      emit_row, emit_col;
    // median engine (MEDIAN_EN=1)
    logic                    med_run;
    int                      med_row, med_col;

    // input pre-computation
    logic [PRE_W-1:0]        in_pre;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0] din;
    logic [15:0]             disp_sub_c;
    logic [7:0]              conf_c;
    logic                    raw_valid_c;
    logic [SUM_WIDTH-1:0]    best_q, second_q;
    logic                    border_i;
    int                      sd, d_int_i;
    int                      c0i, cmi, cpi, den_i, num_i, abs_i, t_i, q_i;
    int                      delta_i, base_i, sub_i, diff_i, bitq;

    // ------------------------------------------------------------------
    // Synthesizable helpers (no '/' or '%' operators: ADS cannot map them)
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
    // Unsigned restoring divider: floor(num / den), 24-bit / 12-bit.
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

        // second = min_{d != d*, d <= col} Ssum[d] (ties with the winner
        // count).  Candidates rejected by the left mask must not inflate the
        // margin, especially at the left border.
        second_q = {SUM_WIDTH{1'b1}};
        for (sd = 0; sd < D; sd = sd + 1) begin
            if ((sd != d_int_i) && (sd <= wr_col)) begin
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
        if ((D <= 1) || (second_q == {SUM_WIDTH{1'b1}}))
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

        // Outer 2 rows/cols have zero census; the first D-1 columns cannot
        // observe the full disparity range because the right reference lies
        // outside the frame.  Do not report those pixels as raw-confident.
        border_i = (wr_row < 2) || (wr_row >= (IMG_HEIGHT - 2)) ||
                   (wr_col < LEFT_GUARD) || (wr_col >= (IMG_WIDTH - 2));
        raw_valid_c = (conf_c >= conf_thresh) && !border_i;
        in_pre = {raw_valid_c, conf_c, disp_sub_c, in_disp};
    end

    // ------------------------------------------------------------------
    // Input writer: accept core pixels into the 4-row raw ring.
    // The fill engine (iteration k) needs raw rows k, k+1, k+2 for pass 1
    // of row k+1; row k+3 (next slot) may be written concurrently.  Writing
    // row k+4 would overwrite raw row k, so wr_row <= eng_row + 3.
    // ------------------------------------------------------------------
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
            pre_buf[wr_row[1:0]][wr_col] <= in_pre;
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
    // Pass 1 (3x3 distance-weighted interpolation) combinational.
    // Row j = 0 during E_INIT, j = eng_row+1 during E_R1.  Reads only the
    // raw ring (original disp_sub / valid_raw), so each pass is synchronous.
    // ------------------------------------------------------------------
    int   r1_j, r1_need, r1_dri, r1_dci, r1_rri, r1_cci;
    int   r1_num_i, r1_den_i, r1_w_i;
    logic r1_rows_ok;
    logic [PRE_W-1:0] r1_center_pre, r1_nb_pre;
    logic [15:0] r1_val_out;
    logic        r1_v_out;
    logic [OUT_BUF_W-1:0] r1_entry;

    always_comb begin
        if (e_state == E_INIT)
            r1_j = 0;
        else
            r1_j = eng_row + 1;

        // need raw rows 0..min(j+1, H-1) complete
        if ((r1_j + 2) < IMG_HEIGHT)
            r1_need = r1_j + 2;
        else
            r1_need = IMG_HEIGHT;
        r1_rows_ok = (rows_written >= r1_need);

        r1_center_pre = pre_buf[r1_j[1:0]][ecol];
        r1_num_i = 0;
        r1_den_i = 0;
        r1_w_i = 0;
        r1_v_out = 1'b0;
        r1_val_out = 16'd0;
        r1_entry = '0;
        r1_nb_pre = '0;
        r1_rri = 0;
        r1_cci = 0;
        for (r1_dri = -1; r1_dri <= 1; r1_dri = r1_dri + 1) begin
            for (r1_dci = -1; r1_dci <= 1; r1_dci = r1_dci + 1) begin
                if (!((r1_dri == 0) && (r1_dci == 0))) begin
                    r1_rri = r1_j + r1_dri;
                    r1_cci = ecol + r1_dci;
                    if ((r1_rri >= 0) && (r1_rri < IMG_HEIGHT) &&
                        (r1_cci >= 0) && (r1_cci < IMG_WIDTH)) begin
                        r1_nb_pre = pre_buf[r1_rri[1:0]][r1_cci];
                        if (r1_nb_pre[40]) begin
                            r1_w_i = ((r1_dri == 0) || (r1_dci == 0)) ? 2 : 1;
                            r1_num_i = r1_num_i + r1_w_i * r1_nb_pre[31:16];
                            r1_den_i = r1_den_i + r1_w_i;
                        end
                    end
                end
            end
        end

        if (r1_center_pre[40]) begin
            r1_v_out   = 1'b1;
            r1_val_out = r1_center_pre[31:16];
        end else if (r1_den_i > 0) begin
            r1_v_out   = 1'b1;
            r1_val_out = div_u24((2*r1_num_i + r1_den_i), (2*r1_den_i));
        end else begin
            r1_v_out   = 1'b0;
            r1_val_out = 16'd0;
        end
        r1_entry = {r1_v_out, r1_val_out, r1_center_pre};
    end

    // ------------------------------------------------------------------
    // Pass 2 (3x3 distance-weighted interpolation) + forward left scan.
    // Reads r1_buf rows k-1,k,k+1 only.  Produces r2_buf[ecol] and the
    // left-nearest entry of the pass-2 valid mask for the residual fallback.
    // ------------------------------------------------------------------
    int   r2_dri, r2_dci, r2_rri, r2_cci;
    int   r2_num_i, r2_den_i, r2_w_i;
    logic [OUT_BUF_W-1:0] r2_center, r2_nb;
    logic [15:0] r2_val_out;
    logic        r2_v_out;
    logic [OUT_BUF_W-1:0] r2_entry;
    logic [11:0] r2_left_dL;
    logic [27:0] r2_left_entry;

    always_comb begin
        r2_center = r1_buf[eng_slot3][ecol];
        r2_num_i = 0;
        r2_den_i = 0;
        r2_w_i = 0;
        r2_v_out = 1'b0;
        r2_val_out = 16'd0;
        r2_entry = '0;
        r2_left_dL = 12'hFFF;
        r2_left_entry = '0;
        r2_nb = '0;
        r2_rri = 0;
        r2_cci = 0;
        for (r2_dri = -1; r2_dri <= 1; r2_dri = r2_dri + 1) begin
            for (r2_dci = -1; r2_dci <= 1; r2_dci = r2_dci + 1) begin
                if (!((r2_dri == 0) && (r2_dci == 0))) begin
                    r2_rri = eng_row + r2_dri;
                    r2_cci = ecol + r2_dci;
                    if ((r2_rri >= 0) && (r2_rri < IMG_HEIGHT) &&
                        (r2_cci >= 0) && (r2_cci < IMG_WIDTH)) begin
                        if (r2_dri == -1)
                            r2_nb = r1_buf[m3_dec(eng_slot3)][r2_cci];
                        else if (r2_dri == 0)
                            r2_nb = r1_buf[eng_slot3][r2_cci];
                        else
                            r2_nb = r1_buf[m3_inc(eng_slot3)][r2_cci];
                        if (r2_nb[57]) begin
                            r2_w_i = ((r2_dri == 0) || (r2_dci == 0)) ? 2 : 1;
                            r2_num_i = r2_num_i + r2_w_i * r2_nb[56:41];
                            r2_den_i = r2_den_i + r2_w_i;
                        end
                    end
                end
            end
        end

        if (r2_center[57]) begin
            r2_v_out   = 1'b1;
            r2_val_out = r2_center[56:41];
        end else if (r2_den_i > 0) begin
            r2_v_out   = 1'b1;
            r2_val_out = div_u24((2*r2_num_i + r2_den_i), (2*r2_den_i));
        end else begin
            r2_v_out   = 1'b0;
            r2_val_out = 16'd0;
        end
        r2_entry = {r2_v_out, r2_val_out, r2_center[40:0]};

        if (has_left)
            r2_left_dL = left_dist_prev + 12'd1;
        else
            r2_left_dL = 12'hFFF;
        r2_left_entry = {left_val, r2_left_dL};
    end

    // ------------------------------------------------------------------
    // Backward right scan + residual in-row fallback (SPEC 2.5 step 3).
    // Operates on the pass-2 valid/value (r2_buf).  HOLE_FILL_EN=0 keeps
    // valid_filled=valid_raw, disp_final=valid_raw?disp_sub:0.
    // ------------------------------------------------------------------
    logic [OUT_BUF_W-1:0] bwd_entry;
    logic [27:0]          bwd_left;
    logic [PRE_W-1:0]     bwd_pre;
    logic                 bwd_r2v;
    logic [15:0]          bwd_r2val, bwd_lval, bwd_rval;
    logic [11:0]          bwd_dL, bwd_dR;
    logic                 bwd_lavail, bwd_ravail;
    logic [15:0]          bwd_df;
    logic                 bwd_vf;
    logic [OUT_BUF_W-1:0] bwd_fill_entry;
    int                   bwd_lv_i, bwd_rv_i, bwd_dl_i, bwd_dr_i;
    int                   bwd_num_i, bwd_den_i, bwd_q_i;

    always_comb begin
        bwd_entry = r2_buf[ecol];
        bwd_pre   = bwd_entry[40:0];
        bwd_r2v   = bwd_entry[57];
        bwd_r2val = bwd_entry[56:41];
        bwd_left  = left_buf[ecol];
        bwd_lval  = bwd_left[27:12];
        bwd_dL    = bwd_left[11:0];
        bwd_rval  = right_val;
        if (has_right)
            bwd_dR = right_dist_prev + 12'd1;
        else
            bwd_dR = 12'hFFF;

        bwd_lavail = (bwd_dL != 12'hFFF) &&
                     ((fill_max_dist == 12'd0) || (bwd_dL <= fill_max_dist));
        bwd_ravail = has_right &&
                     ((fill_max_dist == 12'd0) || (bwd_dR <= fill_max_dist));

        bwd_vf    = 1'b0;
        bwd_df    = 16'd0;
        bwd_num_i = 0;
        bwd_den_i = 0;
        bwd_q_i   = 0;
        bwd_lv_i  = bwd_lval;
        bwd_rv_i  = bwd_rval;
        bwd_dl_i  = bwd_dL;
        bwd_dr_i  = bwd_dR;

        if (!cfg_fill) begin
            // HOLE_FILL_EN=0: skip all filling (SPEC 2.5)
            bwd_vf = bwd_pre[40];
            bwd_df = bwd_pre[40] ? bwd_pre[31:16] : 16'd0;
        end else if (bwd_r2v) begin
            // pass-2 valid pixels keep their pass-2 value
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
            // nearest neighbour, tie goes to the left side
            bwd_vf = 1'b1;
            if (bwd_dL <= bwd_dR)
                bwd_df = bwd_lval;
            else
                bwd_df = bwd_rval;
        end else begin
            // linear interpolation (Q12.4, integer rounding, SPEC 2.5)
            bwd_num_i = bwd_lv_i * bwd_dr_i + bwd_rv_i * bwd_dl_i +
                        ((bwd_dl_i + bwd_dr_i) >> 1);
            bwd_den_i = bwd_dl_i + bwd_dr_i;
            bwd_q_i   = div_u24(bwd_num_i, bwd_den_i);
            bwd_vf    = 1'b1;
            bwd_df    = bwd_q_i[15:0];
        end
        bwd_fill_entry = {bwd_df, bwd_vf, bwd_pre};
    end

    // fill_ring slot safety: the slot of row eng_row previously held row
    // eng_row-4.  The consumer (median row or direct emit row) needs rows
    // cons_row-1 .. cons_row+1, so row eng_row-4 is free once
    // cons_row >= eng_row-2 (leaves one row of slack).
    int   cons_row;
    logic fill_slot_ok;
    always_comb begin
        if (cfg_median)
            cons_row = med_row;
        else
            cons_row = emit_row;
        fill_slot_ok = (eng_row < FILL_DEPTH) || (cons_row >= (eng_row - 2));
    end

    // ------------------------------------------------------------------
    // Fill engine sequential
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            e_state         <= E_IDLE;
            eng_row         <= 0;
            eng_slot3       <= 2'd0;
            ecol            <= 0;
            filled_rows     <= 0;
            has_left        <= 1'b0;
            has_right       <= 1'b0;
            left_val        <= 16'd0;
            right_val       <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
        end else if (abort) begin
            e_state         <= E_IDLE;
            eng_row         <= 0;
            eng_slot3       <= 2'd0;
            ecol            <= 0;
            filled_rows     <= 0;
            has_left        <= 1'b0;
            has_right       <= 1'b0;
            left_val        <= 16'd0;
            right_val       <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
        end else if (frame_start) begin
            e_state         <= E_INIT;
            eng_row         <= 0;
            eng_slot3       <= 2'd0;
            ecol            <= 0;
            filled_rows     <= 0;
            has_left        <= 1'b0;
            has_right       <= 1'b0;
            left_val        <= 16'd0;
            right_val       <= 16'd0;
            left_dist_prev  <= 12'd0;
            right_dist_prev <= 12'd0;
        end else begin
            case (e_state)
                E_IDLE: begin
                    // frame finished; emitters drain remaining rows
                end
                E_INIT: begin
                    // pass 1 for row 0 -> r1_buf[0]
                    if (r1_rows_ok) begin
                        r1_buf[0][ecol] <= r1_entry;
                        if (ecol == IMG_WIDTH - 1) begin
                            eng_row <= 0;
                            ecol    <= 0;
                            if (IMG_HEIGHT > 1) begin
                                e_state <= E_R1;
                            end else begin
                                e_state        <= E_R2;
                                has_left       <= 1'b0;
                                left_val       <= 16'd0;
                                left_dist_prev <= 12'd0;
                            end
                        end else begin
                            ecol <= ecol + 1;
                        end
                    end
                end
                E_R1: begin
                    // pass 1 for row eng_row+1 -> r1_buf[(eng_row+1)%3]
                    if (r1_rows_ok) begin
                        r1_buf[m3_inc(eng_slot3)][ecol] <= r1_entry;
                        if (ecol == IMG_WIDTH - 1) begin
                            e_state        <= E_R2;
                            ecol           <= 0;
                            has_left       <= 1'b0;
                            left_val       <= 16'd0;
                            left_dist_prev <= 12'd0;
                        end else begin
                            ecol <= ecol + 1;
                        end
                    end
                end
                E_R2: begin
                    // pass 2 for row eng_row -> r2_buf + forward left scan
                    r2_buf[ecol]   <= r2_entry;
                    left_buf[ecol] <= r2_left_entry;
                    if (r2_v_out) begin
                        has_left       <= 1'b1;
                        left_val       <= r2_val_out;
                        left_dist_prev <= 12'd0;
                    end else if (has_left) begin
                        left_dist_prev <= left_dist_prev + 12'd1;
                    end
                    if (ecol == IMG_WIDTH - 1) begin
                        e_state         <= E_BWD;
                        ecol            <= IMG_WIDTH - 1;
                        has_right       <= 1'b0;
                        right_val       <= 16'd0;
                        right_dist_prev <= 12'd0;
                    end else begin
                        ecol <= ecol + 1;
                    end
                end
                E_BWD: begin
                    // backward right scan + fallback for row eng_row
                    if (fill_slot_ok) begin
                        fill_ring[eng_row[1:0]][ecol] <= bwd_fill_entry;
                        if (bwd_r2v) begin
                            has_right       <= 1'b1;
                            right_val       <= bwd_r2val;
                            right_dist_prev <= 12'd0;
                        end else if (has_right) begin
                            right_dist_prev <= right_dist_prev + 12'd1;
                        end
                        if (ecol == 0) begin
                            filled_rows <= eng_row + 1;
                            if ((eng_row + 1) >= IMG_HEIGHT) begin
                                e_state <= E_IDLE;
                                eng_row <= IMG_HEIGHT;
                                ecol    <= 0;
                            end else begin
                                eng_row <= eng_row + 1;
                                eng_slot3 <= m3_inc(eng_slot3);
                                if ((eng_row + 2) < IMG_HEIGHT) begin
                                    e_state <= E_R1;
                                    ecol    <= 0;
                                end else begin
                                    e_state        <= E_R2;
                                    ecol           <= 0;
                                    has_left       <= 1'b0;
                                    left_val       <= 16'd0;
                                    left_dist_prev <= 12'd0;
                                end
                            end
                        end else begin
                            ecol <= ecol - 1;
                        end
                    end
                end
                default: e_state <= E_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Direct output emitter (MEDIAN_EN=0): reads fill_ring in raster order.
    // ------------------------------------------------------------------
    logic direct_valid;
    logic [OUT_BUF_W-1:0] direct_entry;
    always_comb begin
        direct_valid = (emit_row < IMG_HEIGHT) && (filled_rows > emit_row);
        direct_entry = fill_ring[emit_row[1:0]][emit_col];
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            emit_row <= 0;
            emit_col <= 0;
        end else if (abort) begin
            emit_row <= 0;
            emit_col <= 0;
        end else if (frame_start) begin
            emit_row <= 0;
            emit_col <= 0;
        end else if (!cfg_median) begin
            if (direct_valid && out_ready) begin
                if (emit_col == IMG_WIDTH - 1) begin
                    emit_col <= 0;
                    emit_row <= emit_row + 1;
                end else begin
                    emit_col <= emit_col + 1;
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Median engine (MEDIAN_EN=1): 3x3 median of valid_filled neighbours
    // read from the fill_ring rows (4-slot ring), ~2 rows latency.
    // ------------------------------------------------------------------
    int   need_row_i;
    logic med_start_ok;
    always_comb begin
        if ((med_row + 1) < IMG_HEIGHT)
            need_row_i = med_row + 1;
        else
            need_row_i = IMG_HEIGHT - 1;
        med_start_ok = cfg_median && (med_row < IMG_HEIGHT) &&
                       (filled_rows > need_row_i);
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
                    mentry = fill_ring[mrr[1:0]][mcc];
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
        end else if (mn[0] == 1'b1) begin
            med_vf = 1'b1;
            med_df = msorted[mn >> 1];
        end else begin
            med_vf = 1'b1;
            med_avg = {1'b0, msorted[(mn >> 1) - 1]} + {1'b0, msorted[mn >> 1]} + 17'd1;
            med_df = med_avg[16:1];
        end
        mentry = fill_ring[med_row[1:0]][med_col];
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
            out_valid = direct_valid;
            out_data  = {direct_entry[57:42], 6'b0, direct_entry[41:0]};
        end
    end

endmodule
