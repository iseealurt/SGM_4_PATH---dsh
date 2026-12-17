//============================================================================
// sgm_backend_fpga.sv
// BRAM-friendly, throughput-optimised backend for the PG2L50H deployment.
//
// Function (default configuration, backend_cfg=4'b0011):
//   * winner-margin confidence, Q12.4 sub-pixel parabola (same as sgm_backend)
//   * two synchronous 3x3 distance-weighted interpolation passes
//   * in-row nearest/linear fallback for residual holes
//   * direct 64-bit packed output in raster order
//   cfg_median is not implemented in this FPGA backend (default 0).
//
// Memory organisation (all in Pango official DRM simple-dual-port IPs):
//   raw ring   : 4 x 1024 x 41   (rows j-1,j,j+1 are read in parallel)
//   r1 ring    : 3 x 1024 x 17   (valid+value only)
//   r2 row     : 1 x 1024 x 17   (valid+value of pass 2)
//   left row   : 1 x 1024 x 28   (left nearest value + distance)
//   out ring   : 2 x 1024 x 58   (ping-pong final fill rows, bank=row[0])
//
// Throughput architecture:
//   * Fill engine runs three row sweeps per output row:
//       P1 (raw -> r1 ring, row k+1), P2+forward-left (r1 -> r2,left, row k),
//       BW (r2,left,raw -> out ring, row k).  The old separate S_FW sweep is
//       merged into the P2 dequeue stream.  Target = ~3 cycles/pixel.
//   * Independent output emitter drains the two-row out ring one pixel per
//     cycle into a 4-entry register FIFO.  The fill engine may start BW of
//     row k only after the emitter has fully issued row k-2 reads (bank
//     freed), otherwise the fill engine stalls at S_BWW.  out_valid/out_data
//     are held stable while out_ready is low.
//   * All divisions use an exact pipelined restoring divider:
//       24-bit numerator / 12-bit denominator is replaced by a quotient
//       width QW = SUB_FRAC_BITS + MAX_MATCH_DEPTH_WIDTH (9 default) bit
//       restoring array, one quotient bit per pipeline stage.  All operands
//       are guaranteed < 2^QW * den, so the low QW bits are exact.
//     P1/P2 interpolation and linear fallback flow through the same divider.
//   * Input pre-computation is fully registered/pipelined (6 cycles from
//     accept to raw RAM write, 1 pixel/cycle sustained throughput):
//       A accept -> B balanced second-min tree + neighbour selects ->
//       C1 confidence + parabola den/num -> C2 abs + round bias ->
//       D small restoring quotient -> E signed delta/clamp/pre-field ->
//       raw RAM write (commit).
//     rows_written counts COMMITTED raw rows, and raw ring gating uses the
//     accepted write pointer, so pipeline in-flight pixels cannot be
//     overwritten or read before they are written.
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
    // Left margin containing the zero-census / left-support artifacts
    // (24 columns on 640-wide deployment; capped at D-1 for D=32).  Narrow
    // test frames keep the outer-2 border only.
    localparam int LEFT_GUARD =
        (IMG_WIDTH >= (2 * D)) ? (((D - 1) < 24) ? (D - 1) : 24) : 2;
    // Exact restoring divider: quotient fits in QW bits for every path.
    //   P1/P2: value <= (D-1)<<SUB_FRAC_BITS < 2^QW
    //   linear: weighted average of two such values + rounding < 2^QW
    localparam int DIV_QW = SUB_FRAC_BITS + MAX_MATCH_DEPTH_WIDTH;
    localparam int DIV_W  = DIV_QW + 12;   // 21 bits default (den <= 12 bits)
    localparam int PW     = SUM_WIDTH + SUB_FRAC_BITS + 3; // parabola width
    localparam int FIFO_DEPTH = 4;

    // Fill engine states
    localparam logic [2:0] S_IDLE   = 3'd0;
    localparam logic [2:0] S_DECIDE = 3'd1;
    localparam logic [2:0] S_P1     = 3'd2;
    localparam logic [2:0] S_P2     = 3'd3;
    localparam logic [2:0] S_BWW    = 3'd4;
    localparam logic [2:0] S_BW     = 3'd5;
    // Pipeline token kinds
    localparam logic [1:0] K_P1 = 2'd1;
    localparam logic [1:0] K_P2 = 2'd2;
    localparam logic [1:0] K_BW = 2'd3;

    logic cfg_subpix, cfg_fill, cfg_linear;
    assign cfg_subpix = backend_cfg[0];
    assign cfg_fill   = backend_cfg[1];
    assign cfg_linear = backend_cfg[3];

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

    // ------------------------------------------------------------------
    // Engine / writer state declarations
    // ------------------------------------------------------------------
    logic [2:0] state;
    int eng_row, p1_row, rows_written;
    logic [1:0] eng_slot3, p1_slot3;
    logic issue_vld_r;
    logic [10:0] issue_a;
    logic arr_vld;
    logic [10:0] arr_a;
    int emit_row;
    logic [9:0] emit_col;
    int out_rows_done;

    // ------------------------------------------------------------------
    // Input writer pointer + raw ring
    // ------------------------------------------------------------------
    logic backend_active;
    int wr_row, wr_col;
    assign in_ready = backend_active && (wr_row < IMG_HEIGHT) &&
                      (wr_row <= (eng_row + 3)) && !abort;

    // ------------------------------------------------------------------
    // Input pre-computation pipeline (registered, 4-cycle write latency)
    // ------------------------------------------------------------------
    logic ip_vld;
    logic [15:0] ip_disp;
    logic [D*SUM_WIDTH-1:0] ip_ssum;
    logic [1:0] ip_bank;
    logic [9:0] ip_col;
    logic ip_cfg_sub;
    logic [7:0] ip_conf_thr;
    logic ip_border;

    logic pb_vld;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0] pb_din;
    logic [15:0] pb_disp_raw;
    logic [SUM_WIDTH-1:0] pb_best, pb_second, pb_cmi, pb_cpi;
    logic [1:0] pb_bank;
    logic [9:0] pb_col;
    logic pb_cfg_sub;
    logic [7:0] pb_conf_thr;
    logic pb_border;

    logic pc_vld;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0] pc_din;
    logic signed [PW-1:0] pc_den, pc_num;
    logic pc_sub_en;
    logic [7:0] pc_conf;
    logic [15:0] pc_disp_raw;
    logic [1:0] pc_bank;
    logic [9:0] pc_col;
    logic [7:0] pc_conf_thr;
    logic pc_border;

    logic pd_vld;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0] pd_din;
    logic signed [PW-1:0] pd_den, pd_t;
    logic pd_sign, pd_sub_ok;
    logic [7:0] pd_conf;
    logic [15:0] pd_disp_raw;
    logic [1:0] pd_bank;
    logic [9:0] pd_col;
    logic [7:0] pd_conf_thr;
    logic pd_border;

    logic pe_vld;
    logic [MAX_MATCH_DEPTH_WIDTH-1:0] pe_din;
    logic signed [PW-1:0] pe_q;
    logic pe_sign, pe_sub_ok;
    logic [7:0] pe_conf;
    logic [15:0] pe_disp_raw;
    logic [1:0] pe_bank;
    logic [9:0] pe_col;
    logic [7:0] pe_conf_thr;
    logic pe_border;

    logic pw_vld;
    logic [40:0] pw_pre;
    logic [1:0] pw_bank;
    logic [9:0] pw_col;
    logic pw_last;

    // Stage B combinational (balanced min tree over D-1 non-winner entries)
    logic [SUM_WIDTH-1:0] min_tree [0:2*D-1];
    logic [SUM_WIDTH-1:0] bbest_c, bsecond_c, bcmi_c, bcpi_c;
    int ti;

    always_comb begin
        for (ti = 0; ti < D; ti = ti + 1) begin
            if ((ti == ip_disp[MAX_MATCH_DEPTH_WIDTH-1:0]) || (ti > ip_col))
                min_tree[D + ti] = {SUM_WIDTH{1'b1}};
            else
                min_tree[D + ti] = ip_ssum[ti*SUM_WIDTH +: SUM_WIDTH];
        end
        for (ti = D - 1; ti >= 1; ti = ti - 1) begin
            if (min_tree[2*ti] <= min_tree[2*ti+1])
                min_tree[ti] = min_tree[2*ti];
            else
                min_tree[ti] = min_tree[2*ti+1];
        end
        bsecond_c = min_tree[1];
        bbest_c = ip_ssum[ip_disp[MAX_MATCH_DEPTH_WIDTH-1:0]*SUM_WIDTH +: SUM_WIDTH];
        bcmi_c = bbest_c;
        bcpi_c = bbest_c;
        if (ip_disp[MAX_MATCH_DEPTH_WIDTH-1:0] > 0)
            bcmi_c = ip_ssum[(ip_disp[MAX_MATCH_DEPTH_WIDTH-1:0]-1)*SUM_WIDTH +: SUM_WIDTH];
        if (ip_disp[MAX_MATCH_DEPTH_WIDTH-1:0] < D - 1)
            bcpi_c = ip_ssum[(ip_disp[MAX_MATCH_DEPTH_WIDTH-1:0]+1)*SUM_WIDTH +: SUM_WIDTH];
    end

    // Stage C1 combinational: confidence + parabola den/num
    logic [SUM_WIDTH-1:0] pb_diff_c;
    logic [7:0] pb_conf_c;
    logic signed [PW-1:0] pb_best_s, pb_cmi_s, pb_cpi_s;
    logic signed [PW-1:0] pb_den_c, pb_num_c;

    always_comb begin
        if (pb_second >= pb_best)
            pb_diff_c = pb_second - pb_best;
        else
            pb_diff_c = {SUM_WIDTH{1'b0}};
        if ((D <= 1) || (pb_second == {SUM_WIDTH{1'b1}}))
            pb_conf_c = 8'd0;
        else if (pb_diff_c > 255)
            pb_conf_c = 8'd255;
        else
            pb_conf_c = pb_diff_c[7:0];

        pb_best_s = $signed({{(PW-SUM_WIDTH){1'b0}}, pb_best});
        pb_cmi_s  = $signed({{(PW-SUM_WIDTH){1'b0}}, pb_cmi});
        pb_cpi_s  = $signed({{(PW-SUM_WIDTH){1'b0}}, pb_cpi});
        pb_den_c  = (pb_cmi_s + pb_cpi_s - (pb_best_s <<< 1)) <<< 1;
        pb_num_c  = (pb_cmi_s - pb_cpi_s) <<< SUB_FRAC_BITS;
    end

    // Stage C2 combinational: absolutes + round bias
    logic signed [PW-1:0] pd_abs_c, pd_t_c;
    logic pd_sign_c, pd_sub_ok_c;

    always_comb begin
        pd_sign_c = (pc_num < 0);
        pd_abs_c  = pd_sign_c ? -pc_num : pc_num;
        pd_t_c    = pd_abs_c + (pc_den >>> 1);
        pd_sub_ok_c = pc_sub_en && (pc_den > 0);
    end

    // Stage D combinational: exact small parabola quotient
    logic signed [PW-1:0] q_c, t_c, trial_c;
    int bi;

    always_comb begin
        q_c = {PW{1'b0}};
        t_c = pd_t;
        trial_c = {PW{1'b0}};
        if (pd_sub_ok) begin
            if (pd_t >= (pd_den <<< (SUB_FRAC_BITS - 1))) begin
                q_c = CLAMP_Q;
            end else begin
                for (bi = SUB_FRAC_BITS - 2; bi >= 0; bi = bi - 1) begin
                    trial_c = pd_den <<< bi;
                    if (t_c >= trial_c) begin
                        t_c = t_c - trial_c;
                        q_c = q_c + (1 << bi);
                    end
                end
            end
        end
    end

    // Stage E combinational: signed delta, clamp, final pre-field
    logic signed [PW-1:0] delta_c, base_c, sub_c;
    logic [15:0] disp_sub_c;
    logic raw_valid_c;

    always_comb begin
        delta_c = {PW{1'b0}};
        base_c = {PW{1'b0}};
        sub_c = {PW{1'b0}};
        disp_sub_c = 16'd0;
        raw_valid_c = 1'b0;
        if (pe_sub_ok)
            delta_c = pe_sign ? -pe_q : pe_q;
        else
            delta_c = {PW{1'b0}};
        base_c = $signed({{(PW-MAX_MATCH_DEPTH_WIDTH){1'b0}}, pe_din}) <<< SUB_FRAC_BITS;
        sub_c  = base_c + delta_c;
        if (sub_c < 0)
            sub_c = {PW{1'b0}};
        if (sub_c > ((D - 1) << SUB_FRAC_BITS))
            sub_c = ((D - 1) << SUB_FRAC_BITS);
        disp_sub_c = sub_c[15:0];
        raw_valid_c = (pe_conf >= pe_conf_thr) && !pe_border;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ip_vld <= 1'b0;
            pb_vld <= 1'b0;
            pc_vld <= 1'b0;
            pd_vld <= 1'b0;
            pe_vld <= 1'b0;
            pw_vld <= 1'b0;
            ip_disp <= 16'd0;
            ip_ssum <= {D*SUM_WIDTH{1'b0}};
            ip_bank <= 2'd0;
            ip_col  <= 10'd0;
            ip_cfg_sub <= 1'b0;
            ip_conf_thr <= 8'd0;
            ip_border <= 1'b0;
            pb_din  <= '0;
            pb_disp_raw <= 16'd0;
            pb_best <= '0;
            pb_second <= '0;
            pb_cmi <= '0;
            pb_cpi <= '0;
            pb_bank <= 2'd0;
            pb_col <= 10'd0;
            pb_cfg_sub <= 1'b0;
            pb_conf_thr <= 8'd0;
            pb_border <= 1'b0;
            pc_din <= '0;
            pc_den <= '0;
            pc_num <= '0;
            pc_sub_en <= 1'b0;
            pc_conf <= 8'd0;
            pc_disp_raw <= 16'd0;
            pc_bank <= 2'd0;
            pc_col <= 10'd0;
            pc_conf_thr <= 8'd0;
            pc_border <= 1'b0;
            pd_din <= '0;
            pd_den <= '0;
            pd_t <= '0;
            pd_sign <= 1'b0;
            pd_sub_ok <= 1'b0;
            pd_conf <= 8'd0;
            pd_disp_raw <= 16'd0;
            pd_bank <= 2'd0;
            pd_col <= 10'd0;
            pd_conf_thr <= 8'd0;
            pd_border <= 1'b0;
            pe_din <= '0;
            pe_q <= '0;
            pe_sign <= 1'b0;
            pe_sub_ok <= 1'b0;
            pe_conf <= 8'd0;
            pe_disp_raw <= 16'd0;
            pe_bank <= 2'd0;
            pe_col <= 10'd0;
            pe_conf_thr <= 8'd0;
            pe_border <= 1'b0;
            pw_pre <= 41'd0;
            pw_bank <= 2'd0;
            pw_col <= 10'd0;
            pw_last <= 1'b0;
        end else if (abort || frame_start) begin
            ip_vld <= 1'b0;
            pb_vld <= 1'b0;
            pc_vld <= 1'b0;
            pd_vld <= 1'b0;
            pe_vld <= 1'b0;
            pw_vld <= 1'b0;
        end else begin
            // Stage A: accept pixel
            if (in_valid && in_ready) begin
                ip_vld  <= 1'b1;
                ip_disp <= in_disp;
                ip_ssum <= in_ssum;
                ip_bank <= wr_row[1:0];
                ip_col  <= wr_col[9:0];
                ip_cfg_sub <= cfg_subpix;
                ip_conf_thr <= conf_thresh;
                ip_border <= (wr_row < 2) || (wr_row >= (IMG_HEIGHT - 2)) ||
                             (wr_col < LEFT_GUARD) || (wr_col >= (IMG_WIDTH - 2));
            end else begin
                ip_vld <= 1'b0;
            end
            // Stage B
            pb_vld <= ip_vld;
            if (ip_vld) begin
                pb_din <= ip_disp[MAX_MATCH_DEPTH_WIDTH-1:0];
                pb_disp_raw <= ip_disp;
                pb_best <= bbest_c;
                pb_second <= bsecond_c;
                pb_cmi <= bcmi_c;
                pb_cpi <= bcpi_c;
                pb_bank <= ip_bank;
                pb_col <= ip_col;
                pb_cfg_sub <= ip_cfg_sub;
                pb_conf_thr <= ip_conf_thr;
                pb_border <= ip_border;
            end
            // Stage C1
            pc_vld <= pb_vld;
            if (pb_vld) begin
                pc_din <= pb_din;
                pc_den <= pb_den_c;
                pc_num <= pb_num_c;
                pc_sub_en <= pb_cfg_sub && (pb_din != 0) && (pb_din != D - 1);
                pc_conf <= pb_conf_c;
                pc_disp_raw <= pb_disp_raw;
                pc_bank <= pb_bank;
                pc_col <= pb_col;
                pc_conf_thr <= pb_conf_thr;
                pc_border <= pb_border;
            end
            // Stage C2
            pd_vld <= pc_vld;
            if (pc_vld) begin
                pd_din <= pc_din;
                pd_den <= pc_den;
                pd_t <= pd_t_c;
                pd_sign <= pd_sign_c;
                pd_sub_ok <= pd_sub_ok_c;
                pd_conf <= pc_conf;
                pd_disp_raw <= pc_disp_raw;
                pd_bank <= pc_bank;
                pd_col <= pc_col;
                pd_conf_thr <= pc_conf_thr;
                pd_border <= pc_border;
            end
            // Stage D
            pe_vld <= pd_vld;
            if (pd_vld) begin
                pe_din <= pd_din;
                pe_q <= q_c;
                pe_sign <= pd_sign;
                pe_sub_ok <= pd_sub_ok;
                pe_conf <= pd_conf;
                pe_disp_raw <= pd_disp_raw;
                pe_bank <= pd_bank;
                pe_col <= pd_col;
                pe_conf_thr <= pd_conf_thr;
                pe_border <= pd_border;
            end
            // Stage E: final pre-field register (raw RAM write next cycle)
            pw_vld <= pe_vld;
            if (pe_vld) begin
                pw_pre <= {raw_valid_c, pe_conf, disp_sub_c, pe_disp_raw};
                pw_bank <= pe_bank;
                pw_col <= pe_col;
                pw_last <= (pe_col == IMG_WIDTH - 1);
            end
        end
    end

    // Writer pointer / committed row count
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
        end else begin
            if (in_valid && in_ready) begin
                if (wr_col == IMG_WIDTH - 1) begin
                    wr_col <= 0;
                    wr_row <= wr_row + 1;
                end else begin
                    wr_col <= wr_col + 1;
                end
            end
            if (pw_vld && pw_last)
                rows_written <= rows_written + 1;
        end
    end

    // ------------------------------------------------------------------
    // Raw ring + RAM read addresses
    // ------------------------------------------------------------------
    logic [3:0] raw_we;
    logic [9:0] raw_wa;
    logic [40:0] raw_wd;
    logic [9:0] raw_ra;
    logic [40:0] raw_rd [0:3];

    always_comb begin
        raw_we = 4'd0;
        if (pw_vld && !abort)
            raw_we[pw_bank] = 1'b1;
        raw_wa = pw_col;
        raw_wd = pw_pre;
        raw_ra = issue_a[9:0];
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
    // r1 ring (3 rows, 17 bits) -- written by P1, read by P2
    // ------------------------------------------------------------------
    logic [9:0] r1_ra;
    logic [16:0] r1_rd [0:2];
    logic r1_we_c;
    logic [9:0] r1_wa_c;
    logic [16:0] r1_wd_c;
    logic [1:0] r1_wb_c;

    assign r1_ra = (state == S_P2) ? issue_a[9:0] : 10'd0;

    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r1_0 (
        .clk(clk), .rst_n(rst_n), .we(r1_we_c && (r1_wb_c == 2'd0)),
        .wa(r1_wa_c), .wd(r1_wd_c), .ra(r1_ra), .rd(r1_rd[0]));
    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r1_1 (
        .clk(clk), .rst_n(rst_n), .we(r1_we_c && (r1_wb_c == 2'd1)),
        .wa(r1_wa_c), .wd(r1_wd_c), .ra(r1_ra), .rd(r1_rd[1]));
    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r1_2 (
        .clk(clk), .rst_n(rst_n), .we(r1_we_c && (r1_wb_c == 2'd2)),
        .wa(r1_wa_c), .wd(r1_wd_c), .ra(r1_ra), .rd(r1_rd[2]));

    // ------------------------------------------------------------------
    // r2 row, left row (written by P2, read by BW)
    // ------------------------------------------------------------------
    logic [9:0] r2_ra, left_ra;
    logic [16:0] r2_rd;
    logic [27:0] left_rd;
    logic r2_we_c, left_we_c;
    logic [9:0] r2_wa_c, left_wa_c;
    logic [16:0] r2_wd_c;
    logic [27:0] left_wd_c;

    assign r2_ra   = (state == S_BW) ? issue_a[9:0] : 10'd0;
    assign left_ra = (state == S_BW) ? issue_a[9:0] : 10'd0;

    sgm_pango_ram #(.WIDTH(17), .AW(10)) u_r2 (
        .clk(clk), .rst_n(rst_n), .we(r2_we_c), .wa(r2_wa_c), .wd(r2_wd_c),
        .ra(r2_ra), .rd(r2_rd));
    sgm_pango_ram #(.WIDTH(28), .AW(10)) u_left (
        .clk(clk), .rst_n(rst_n), .we(left_we_c), .wa(left_wa_c), .wd(left_wd_c),
        .ra(left_ra), .rd(left_rd));

    // ------------------------------------------------------------------
    // Output ping-pong ring (2 rows, bank = row[0])
    // ------------------------------------------------------------------
    logic out0_we_c, out1_we_c;
    logic [9:0] out_wa_c, out_ra_c;
    logic [57:0] out_wd_c;
    logic [57:0] out_rd0, out_rd1;

    assign out_ra_c = emit_col;
    sgm_pango_ram #(.WIDTH(58), .AW(10)) u_out0 (
        .clk(clk), .rst_n(rst_n), .we(out0_we_c), .wa(out_wa_c), .wd(out_wd_c),
        .ra(out_ra_c), .rd(out_rd0));
    sgm_pango_ram #(.WIDTH(58), .AW(10)) u_out1 (
        .clk(clk), .rst_n(rst_n), .we(out1_we_c), .wa(out_wa_c), .wd(out_wd_c),
        .ra(out_ra_c), .rd(out_rd1));

    // ------------------------------------------------------------------
    // Streaming window shared by P1 and P2 (normalised {valid,value})
    // ------------------------------------------------------------------
    logic [1:0] p1_bank_m1, p1_bank_0, p1_bank_p1;
    always_comb begin
        p1_bank_0  = p1_row[1:0];
        p1_bank_m1 = p1_row[1:0] - 2'd1;
        p1_bank_p1 = p1_row[1:0] + 2'd1;
    end

    logic [16:0] sw_in [0:2];
    logic [16:0] win [0:8];
    logic [16:0] win_next [0:8];

    always_comb begin
        sw_in[0] = 17'd0;
        sw_in[1] = 17'd0;
        sw_in[2] = 17'd0;
        if ((state == S_P1) && arr_vld && (arr_a < IMG_WIDTH)) begin
            if (p1_row > 0)
                sw_in[0] = {raw_rd[p1_bank_m1][40], raw_rd[p1_bank_m1][31:16]};
            sw_in[1] = {raw_rd[p1_bank_0][40], raw_rd[p1_bank_0][31:16]};
            if ((p1_row + 1) < IMG_HEIGHT)
                sw_in[2] = {raw_rd[p1_bank_p1][40], raw_rd[p1_bank_p1][31:16]};
        end else if ((state == S_P2) && arr_vld && (arr_a < IMG_WIDTH)) begin
            if (eng_row > 0)
                sw_in[0] = r1_rd[m3_dec(eng_slot3)];
            sw_in[1] = r1_rd[eng_slot3];
            if ((eng_row + 1) < IMG_HEIGHT)
                sw_in[2] = r1_rd[m3_inc(eng_slot3)];
        end
        win_next[0] = win[1]; win_next[1] = win[2]; win_next[2] = sw_in[0];
        win_next[3] = win[4]; win_next[4] = win[5]; win_next[5] = sw_in[1];
        win_next[6] = win[7]; win_next[7] = win[8]; win_next[8] = sw_in[2];
    end

    // Stage S1: weighted neighbour sum (excluding centre) -> divider operands
    logic s1_vld;
    logic [9:0] s1_col;
    logic s1_last;
    logic [1:0] s1_kind;
    logic [16:0] t0, t1, t2, t3, t4, t5, t6, t7;
    logic [16:0] sum01, sum23, sum45, sum67, sum03, sum47, s1_sum;
    logic [4:0] s1_den;
    logic [DIV_W-1:0] s1_op_num;
    logic [11:0] s1_op_den;
    logic s1_op_v;

    always_comb begin
        t0 = win[0][16] ? {1'b0, win[0][15:0]} : 17'd0;
        t1 = win[1][16] ? {win[1][15:0], 1'b0} : 17'd0;
        t2 = win[2][16] ? {1'b0, win[2][15:0]} : 17'd0;
        t3 = win[3][16] ? {win[3][15:0], 1'b0} : 17'd0;
        t4 = win[5][16] ? {win[5][15:0], 1'b0} : 17'd0;
        t5 = win[6][16] ? {1'b0, win[6][15:0]} : 17'd0;
        t6 = win[7][16] ? {win[7][15:0], 1'b0} : 17'd0;
        t7 = win[8][16] ? {1'b0, win[8][15:0]} : 17'd0;
        sum01 = t0 + t1;
        sum23 = t2 + t3;
        sum45 = t4 + t5;
        sum67 = t6 + t7;
        sum03 = sum01 + sum23;
        sum47 = sum45 + sum67;
        s1_sum = sum03 + sum47;
        s1_den = (win[0][16] ? 5'd1 : 5'd0) +
                 (win[1][16] ? 5'd2 : 5'd0) +
                 (win[2][16] ? 5'd1 : 5'd0) +
                 (win[3][16] ? 5'd2 : 5'd0) +
                 (win[5][16] ? 5'd2 : 5'd0) +
                 (win[6][16] ? 5'd1 : 5'd0) +
                 (win[7][16] ? 5'd2 : 5'd0) +
                 (win[8][16] ? 5'd1 : 5'd0);

        if (win[4][16]) begin
            s1_op_num = win[4][15:0];
            s1_op_den = 12'd1;
            s1_op_v = 1'b1;
        end else if (s1_den != 5'd0) begin
            // floor((2*sum + den)/(2*den)) : round half up
            s1_op_num = (s1_sum << 1) + s1_den;
            s1_op_den = s1_den << 1;
            s1_op_v = 1'b1;
        end else begin
            s1_op_num = {DIV_W{1'b0}};
            s1_op_den = 12'd1;
            s1_op_v = 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // Forward-left scan state (merged into P2 token stream)
    // ------------------------------------------------------------------
    logic has_left, has_right;
    logic [15:0] left_val, right_val;
    logic [11:0] left_dist_prev, right_dist_prev;
    logic [11:0] left_d_c;

    // ------------------------------------------------------------------
    // Backward right scan + fallback operands (BW arr cycle -> BW0)
    // ------------------------------------------------------------------
    logic [15:0] bwd_lval, bwd_rval, bwd_df_nl;
    logic [11:0] bwd_dL, bwd_dR;
    logic bwd_lavail, bwd_ravail, bwd_vf_nl, bwd_need_lin;
    logic [40:0] bwd_pre_c;
    logic bwd_r2v;
    logic [15:0] bwd_r2val;

    always_comb begin
        bwd_pre_c = raw_rd[eng_row[1:0]];
        bwd_r2v   = r2_rd[16];
        bwd_r2val = r2_rd[15:0];
        bwd_lval  = left_rd[27:12];
        bwd_dL    = left_rd[11:0];
        bwd_rval  = right_val;
        if (has_right)
            bwd_dR = right_dist_prev + 12'd1;
        else
            bwd_dR = 12'hFFF;
        bwd_lavail = (bwd_dL != 12'hFFF) &&
                     ((fill_max_dist == 12'd0) || (bwd_dL <= fill_max_dist));
        bwd_ravail = has_right &&
                     ((fill_max_dist == 12'd0) || (bwd_dR <= fill_max_dist));
        bwd_vf_nl = 1'b0;
        bwd_df_nl = 16'd0;
        bwd_need_lin = 1'b0;
        if (!cfg_fill) begin
            bwd_vf_nl = bwd_pre_c[40];
            bwd_df_nl = bwd_pre_c[40] ? bwd_pre_c[31:16] : 16'd0;
        end else if (bwd_r2v) begin
            bwd_vf_nl = 1'b1;
            bwd_df_nl = bwd_r2val;
        end else if (!bwd_lavail && !bwd_ravail) begin
            bwd_vf_nl = 1'b0;
            bwd_df_nl = 16'd0;
        end else if (bwd_lavail && !bwd_ravail) begin
            bwd_vf_nl = 1'b1;
            bwd_df_nl = bwd_lval;
        end else if (!bwd_lavail && bwd_ravail) begin
            bwd_vf_nl = 1'b1;
            bwd_df_nl = bwd_rval;
        end else if (!cfg_linear) begin
            bwd_vf_nl = 1'b1;
            if (bwd_dL <= bwd_dR)
                bwd_df_nl = bwd_lval;
            else
                bwd_df_nl = bwd_rval;
        end else begin
            bwd_vf_nl = 1'b1;
            bwd_df_nl = 16'd0;
            bwd_need_lin = 1'b1;
        end
    end

    // BW pipeline registers
    logic bw0_vld;
    logic [9:0] bw0_col;
    logic bw0_last;
    logic [40:0] bw0_pre;
    logic bw0_vf;
    logic bw0_lin;
    logic [15:0] bw0_lval, bw0_rval, bw0_df;
    logic [11:0] bw0_dl, bw0_dr;

    logic bw1_vld;
    logic [9:0] bw1_col;
    logic bw1_last;
    logic [40:0] bw1_pre;
    logic bw1_vf;
    logic bw1_lin;
    logic [15:0] bw1_df;
    logic [27:0] bw1_lprod, bw1_rprod;
    logic [12:0] bw1_sd;

    logic [28:0] bw_lin_num_c;
    logic [DIV_W-1:0] bw_op_num_c;
    logic [11:0] bw_op_den_c;

    always_comb begin
        bw_lin_num_c = {1'b0, bw1_lprod} + {1'b0, bw1_rprod} +
                       {{16{1'b0}}, (bw1_sd >> 1)};
        if (bw1_lin) begin
            bw_op_num_c = bw_lin_num_c[DIV_W-1:0];
            bw_op_den_c = bw1_sd[11:0];
        end else begin
            bw_op_num_c = bw1_df;
            bw_op_den_c = 12'd1;
        end
    end

    // ------------------------------------------------------------------
    // Exact pipelined restoring divider (quotient = QW bits)
    // ------------------------------------------------------------------
    logic dv_vld [0:DIV_QW];
    logic [1:0] dv_kind [0:DIV_QW];
    logic [9:0] dv_col [0:DIV_QW];
    logic dv_last [0:DIV_QW];
    logic dv_ovld [0:DIV_QW];
    logic [DIV_QW-1:0] dv_q [0:DIV_QW];
    logic [DIV_W-1:0] dv_rem [0:DIV_QW];
    logic [11:0] dv_den [0:DIV_QW];
    logic [40:0] dv_pre [0:DIV_QW];
    logic dv_vf [0:DIV_QW];

    logic [DIV_W-1:0] dv_trial [0:DIV_QW-1];
    logic dv_ge [0:DIV_QW-1];

    genvar gi;
    generate
        for (gi = 0; gi < DIV_QW; gi = gi + 1) begin : g_div_trial
            assign dv_trial[gi] = {{(DIV_W-12){1'b0}}, dv_den[gi]} << (DIV_QW - 1 - gi);
            assign dv_ge[gi] = (dv_rem[gi] >= dv_trial[gi]);
        end
    endgenerate

    // ------------------------------------------------------------------
    // Token output decode + RAM write ports
    // ------------------------------------------------------------------
    logic tok_vld;
    logic [1:0] tok_kind;
    logic [9:0] tok_col;
    logic tok_last, tok_ovld, tok_vf;
    logic [15:0] tok_val;
    logic [40:0] tok_pre;

    assign tok_vld  = dv_vld[DIV_QW];
    assign tok_kind = dv_kind[DIV_QW];
    assign tok_col  = dv_col[DIV_QW];
    assign tok_last = dv_last[DIV_QW];
    assign tok_ovld = dv_ovld[DIV_QW];
    assign tok_val  = dv_q[DIV_QW];
    assign tok_pre  = dv_pre[DIV_QW];
    assign tok_vf   = dv_vf[DIV_QW];

    always_comb begin
        r1_we_c   = tok_vld && (tok_kind == K_P1);
        r1_wa_c   = tok_col;
        r1_wd_c   = {tok_ovld, tok_val};
        r1_wb_c   = p1_slot3;

        r2_we_c   = tok_vld && (tok_kind == K_P2);
        r2_wa_c   = tok_col;
        r2_wd_c   = {tok_ovld, tok_val};
        left_we_c = tok_vld && (tok_kind == K_P2);
        left_wa_c = tok_col;
        left_d_c  = has_left ? (left_dist_prev + 12'd1) : 12'hFFF;
        left_wd_c = {left_val, left_d_c};

        out0_we_c = tok_vld && (tok_kind == K_BW) && (eng_row[0] == 1'b0);
        out1_we_c = tok_vld && (tok_kind == K_BW) && (eng_row[0] == 1'b1);
        out_wa_c  = tok_col;
        out_wd_c  = {tok_val, tok_vf, tok_pre};
    end

    // ------------------------------------------------------------------
    // Output emitter + 4-entry register FIFO
    // ------------------------------------------------------------------
    logic [63:0] fifo_mem [0:FIFO_DEPTH-1];
    logic [1:0] fifo_wr_ptr, fifo_rd_ptr;
    logic [2:0] fifo_cnt;
    logic rd_vld, rd_bank;
    logic [57:0] rd_entry;
    logic [63:0] rd_word;
    logic fifo_push, fifo_pop, emit_issue;
    int emit_credit;

    always_comb begin
        fifo_push = rd_vld;
        fifo_pop  = (fifo_cnt != 3'd0) && out_ready;
        rd_entry  = rd_bank ? out_rd1 : out_rd0;
        rd_word   = {rd_entry[57:42], 6'b0, rd_entry[41:0]};
        emit_credit = fifo_cnt + (rd_vld ? 1 : 0) - (fifo_pop ? 1 : 0);
        emit_issue = (emit_row < IMG_HEIGHT) && (out_rows_done > emit_row) &&
                     (emit_credit < FIFO_DEPTH);
    end

    assign out_valid = (fifo_cnt != 3'd0);
    assign out_data  = fifo_mem[fifo_rd_ptr];

    integer fi;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            emit_row <= 0;
            emit_col <= 10'd0;
            fifo_wr_ptr <= 2'd0;
            fifo_rd_ptr <= 2'd0;
            fifo_cnt <= 3'd0;
            rd_vld <= 1'b0;
            rd_bank <= 1'b0;
            for (fi = 0; fi < FIFO_DEPTH; fi = fi + 1)
                fifo_mem[fi] <= 64'd0;
        end else if (abort || frame_start) begin
            emit_row <= 0;
            emit_col <= 10'd0;
            fifo_wr_ptr <= 2'd0;
            fifo_rd_ptr <= 2'd0;
            fifo_cnt <= 3'd0;
            rd_vld <= 1'b0;
            rd_bank <= 1'b0;
        end else begin
            if (fifo_push) begin
                fifo_mem[fifo_wr_ptr] <= rd_word;
                fifo_wr_ptr <= fifo_wr_ptr + 2'd1;
            end
            if (fifo_pop)
                fifo_rd_ptr <= fifo_rd_ptr + 2'd1;
            fifo_cnt <= fifo_cnt + (fifo_push ? 3'd1 : 3'd0) -
                        (fifo_pop ? 3'd1 : 3'd0);
            if (emit_issue) begin
                rd_vld <= 1'b1;
                rd_bank <= emit_row[0];
                if (emit_col == IMG_WIDTH - 1) begin
                    emit_col <= 10'd0;
                    emit_row <= emit_row + 1;
                end else begin
                    emit_col <= emit_col + 10'd1;
                end
            end else begin
                rd_vld <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // Fill engine sequential logic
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

    integer wi, di;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            eng_row <= 0;
            p1_row <= 0;
            eng_slot3 <= 2'd0;
            p1_slot3 <= 2'd0;
            issue_vld_r <= 1'b0;
            issue_a <= 11'd0;
            arr_vld <= 1'b0;
            arr_a <= 11'd0;
            s1_vld <= 1'b0;
            s1_col <= 10'd0;
            s1_last <= 1'b0;
            s1_kind <= 2'd0;
            bw0_vld <= 1'b0;
            bw0_col <= 10'd0;
            bw0_last <= 1'b0;
            bw0_pre <= 41'd0;
            bw0_vf <= 1'b0;
            bw0_lin <= 1'b0;
            bw0_lval <= 16'd0;
            bw0_rval <= 16'd0;
            bw0_df <= 16'd0;
            bw0_dl <= 12'd0;
            bw0_dr <= 12'd0;
            bw1_vld <= 1'b0;
            bw1_col <= 10'd0;
            bw1_last <= 1'b0;
            bw1_pre <= 41'd0;
            bw1_vf <= 1'b0;
            bw1_lin <= 1'b0;
            bw1_df <= 16'd0;
            bw1_lprod <= 28'd0;
            bw1_rprod <= 28'd0;
            bw1_sd <= 13'd0;
            has_left <= 1'b0;
            left_val <= 16'd0;
            left_dist_prev <= 12'd0;
            has_right <= 1'b0;
            right_val <= 16'd0;
            right_dist_prev <= 12'd0;
            out_rows_done <= 0;
            for (wi = 0; wi < 9; wi = wi + 1)
                win[wi] <= 17'd0;
            for (di = 0; di <= DIV_QW; di = di + 1) begin
                dv_vld[di] <= 1'b0;
                dv_kind[di] <= 2'd0;
                dv_col[di] <= 10'd0;
                dv_last[di] <= 1'b0;
                dv_ovld[di] <= 1'b0;
                dv_q[di] <= {DIV_QW{1'b0}};
                dv_rem[di] <= {DIV_W{1'b0}};
                dv_den[di] <= 12'd0;
                dv_pre[di] <= 41'd0;
                dv_vf[di] <= 1'b0;
            end
        end else if (abort || frame_start) begin
            state <= (frame_start && !abort) ? S_DECIDE : S_IDLE;
            eng_row <= 0;
            p1_row <= 0;
            eng_slot3 <= 2'd0;
            p1_slot3 <= 2'd0;
            issue_vld_r <= 1'b0;
            issue_a <= 11'd0;
            arr_vld <= 1'b0;
            arr_a <= 11'd0;
            s1_vld <= 1'b0;
            s1_col <= 10'd0;
            s1_last <= 1'b0;
            s1_kind <= 2'd0;
            bw0_vld <= 1'b0;
            bw0_col <= 10'd0;
            bw0_last <= 1'b0;
            bw0_pre <= 41'd0;
            bw0_vf <= 1'b0;
            bw0_lin <= 1'b0;
            bw0_lval <= 16'd0;
            bw0_rval <= 16'd0;
            bw0_df <= 16'd0;
            bw0_dl <= 12'd0;
            bw0_dr <= 12'd0;
            bw1_vld <= 1'b0;
            bw1_col <= 10'd0;
            bw1_last <= 1'b0;
            bw1_pre <= 41'd0;
            bw1_vf <= 1'b0;
            bw1_lin <= 1'b0;
            bw1_df <= 16'd0;
            bw1_lprod <= 28'd0;
            bw1_rprod <= 28'd0;
            bw1_sd <= 13'd0;
            has_left <= 1'b0;
            left_val <= 16'd0;
            left_dist_prev <= 12'd0;
            has_right <= 1'b0;
            right_val <= 16'd0;
            right_dist_prev <= 12'd0;
            out_rows_done <= 0;
            for (wi = 0; wi < 9; wi = wi + 1)
                win[wi] <= 17'd0;
            for (di = 0; di <= DIV_QW; di = di + 1) begin
                dv_vld[di] <= 1'b0;
                dv_kind[di] <= 2'd0;
                dv_col[di] <= 10'd0;
                dv_last[di] <= 1'b0;
                dv_ovld[di] <= 1'b0;
                dv_q[di] <= {DIV_QW{1'b0}};
                dv_rem[di] <= {DIV_W{1'b0}};
                dv_den[di] <= 12'd0;
                dv_pre[di] <= 41'd0;
                dv_vf[di] <= 1'b0;
            end
        end else begin
            // ---------------- sweep read pipeline ----------------
            arr_vld <= issue_vld_r;
            arr_a   <= issue_a;
            if (issue_vld_r) begin
                if ((state == S_P1) || (state == S_P2)) begin
                    if (issue_a == IMG_WIDTH)
                        issue_vld_r <= 1'b0;
                    else
                        issue_a <= issue_a + 11'd1;
                end else if (state == S_BW) begin
                    if (issue_a == 11'd0)
                        issue_vld_r <= 1'b0;
                    else
                        issue_a <= issue_a - 11'd1;
                end else begin
                    issue_vld_r <= 1'b0;
                end
            end

            // ---------------- window stage (P1/P2) ----------------
            if (arr_vld && ((state == S_P1) || (state == S_P2))) begin
                for (wi = 0; wi < 9; wi = wi + 1)
                    win[wi] <= win_next[wi];
                s1_vld <= (arr_a >= 11'd1);
                if (arr_a >= 11'd1) begin
                    s1_col  <= arr_a[9:0] - 10'd1;
                    s1_last <= (arr_a == IMG_WIDTH);
                    s1_kind <= (state == S_P1) ? K_P1 : K_P2;
                end
            end else begin
                s1_vld <= 1'b0;
            end

            // ---------------- BW input capture + right scan ----------
            if ((state == S_BW) && arr_vld) begin
                bw0_vld  <= 1'b1;
                bw0_col  <= arr_a[9:0];
                bw0_last <= (arr_a == 11'd0);
                bw0_pre  <= bwd_pre_c;
                bw0_vf   <= bwd_vf_nl;
                bw0_lin  <= bwd_need_lin;
                bw0_lval <= bwd_lval;
                bw0_rval <= bwd_rval;
                bw0_df   <= bwd_df_nl;
                bw0_dl   <= bwd_dL;
                bw0_dr   <= bwd_dR;
                if (bwd_r2v) begin
                    has_right <= 1'b1;
                    right_val <= bwd_r2val;
                    right_dist_prev <= 12'd0;
                end else if (has_right) begin
                    right_dist_prev <= right_dist_prev + 12'd1;
                end
            end else begin
                bw0_vld <= 1'b0;
            end

            // ---------------- BW multiply stage ----------------------
            bw1_vld <= bw0_vld;
            if (bw0_vld) begin
                bw1_col   <= bw0_col;
                bw1_last  <= bw0_last;
                bw1_pre   <= bw0_pre;
                bw1_vf    <= bw0_vf;
                bw1_lin   <= bw0_lin;
                bw1_df    <= bw0_df;
                bw1_lprod <= bw0_lval * bw0_dr;
                bw1_rprod <= bw0_rval * bw0_dl;
                bw1_sd    <= {1'b0, bw0_dl} + {1'b0, bw0_dr};
            end

            // ---------------- divider input stage --------------------
            if (s1_vld) begin
                dv_vld[0]  <= 1'b1;
                dv_kind[0] <= s1_kind;
                dv_col[0]  <= s1_col;
                dv_last[0] <= s1_last;
                dv_ovld[0] <= s1_op_v;
                dv_q[0]    <= {DIV_QW{1'b0}};
                dv_rem[0]  <= s1_op_num;
                dv_den[0]  <= s1_op_den;
                dv_pre[0]  <= 41'd0;
                dv_vf[0]   <= 1'b0;
            end else if (bw1_vld) begin
                dv_vld[0]  <= 1'b1;
                dv_kind[0] <= K_BW;
                dv_col[0]  <= bw1_col;
                dv_last[0] <= bw1_last;
                dv_ovld[0] <= 1'b0;
                dv_q[0]    <= {DIV_QW{1'b0}};
                dv_rem[0]  <= bw_op_num_c;
                dv_den[0]  <= bw_op_den_c;
                dv_pre[0]  <= bw1_pre;
                dv_vf[0]   <= bw1_vf;
            end else begin
                dv_vld[0]  <= 1'b0;
            end

            // ---------------- divider stages --------------------------
            for (di = 0; di < DIV_QW; di = di + 1) begin
                dv_vld[di+1]  <= dv_vld[di];
                dv_kind[di+1] <= dv_kind[di];
                dv_col[di+1]  <= dv_col[di];
                dv_last[di+1] <= dv_last[di];
                dv_ovld[di+1] <= dv_ovld[di];
                dv_den[di+1]  <= dv_den[di];
                dv_pre[di+1]  <= dv_pre[di];
                dv_vf[di+1]   <= dv_vf[di];
                if (dv_ge[di]) begin
                    dv_rem[di+1] <= dv_rem[di] - dv_trial[di];
                    dv_q[di+1]   <= (dv_q[di] << 1) | {{(DIV_QW-1){1'b0}}, 1'b1};
                end else begin
                    dv_rem[di+1] <= dv_rem[di];
                    dv_q[di+1]   <= (dv_q[di] << 1);
                end
            end

            // ---------------- token handshake / state updates ---------
            if (tok_vld) begin
                if (tok_kind == K_P1) begin
                    if (tok_last) begin
                        p1_row   <= p1_row + 1;
                        p1_slot3 <= m3_inc(p1_slot3);
                        state    <= S_DECIDE;
                    end
                end else if (tok_kind == K_P2) begin
                    if (tok_ovld) begin
                        has_left <= 1'b1;
                        left_val <= tok_val;
                        left_dist_prev <= 12'd0;
                    end else if (has_left) begin
                        left_dist_prev <= left_dist_prev + 12'd1;
                    end
                    if (tok_last) begin
                        has_right <= 1'b0;
                        right_val <= 16'd0;
                        right_dist_prev <= 12'd0;
                        state <= S_BWW;
                    end
                end else if (tok_kind == K_BW) begin
                    if (tok_last) begin
                        out_rows_done <= eng_row + 1;
                        if (eng_row == IMG_HEIGHT - 1) begin
                            eng_row <= IMG_HEIGHT;
                            state <= S_IDLE;
                        end else begin
                            eng_row   <= eng_row + 1;
                            eng_slot3 <= m3_inc(eng_slot3);
                            state     <= S_DECIDE;
                        end
                    end
                end
            end

            // ---------------- state actions ---------------------------
            case (state)
                S_IDLE: begin
                end
                S_DECIDE: begin
                    if (p1_row <= p1_target_cur) begin
                        if (rows_written > raw_need) begin
                            state       <= S_P1;
                            issue_vld_r <= 1'b1;
                            issue_a     <= 11'd0;
                            for (wi = 0; wi < 9; wi = wi + 1)
                                win[wi] <= 17'd0;
                            s1_vld <= 1'b0;
                        end
                    end else begin
                        state       <= S_P2;
                        issue_vld_r <= 1'b1;
                        issue_a     <= 11'd0;
                        for (wi = 0; wi < 9; wi = wi + 1)
                            win[wi] <= 17'd0;
                        s1_vld <= 1'b0;
                        has_left <= 1'b0;
                        left_val <= 16'd0;
                        left_dist_prev <= 12'd0;
                    end
                end
                S_P1, S_P2: begin
                end
                S_BWW: begin
                    if ((eng_row < 2) || (emit_row >= (eng_row - 1))) begin
                        state       <= S_BW;
                        issue_vld_r <= 1'b1;
                        issue_a     <= IMG_WIDTH - 1;
                    end
                end
                S_BW: begin
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused;
    assign _unused = &{1'b0, backend_cfg[2]};
    /* verilator lint_on UNUSEDSIGNAL */

endmodule
