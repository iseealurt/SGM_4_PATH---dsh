// Stereo rectification engine (SOC_SPEC.md section 8), single shared engine
// processing left eye then right eye for one frame pair.
//
// Algorithm implemented (per output pixel (x,y) and eye):
//   read signed Q4.3 dx,dy from the LUT row;
//   sx8 = x*8 + dx, sy8 = y*8 + dy;  ix = floor(sx8/8), fx = sx8 mod 8  (two's
//   complement arithmetic shift keeps floor semantics for negative values);
//   four taps (ix,iy),(ix+1,iy),(ix,iy+1),(ix+1,iy+1); any out-of-image tap
//   makes the pixel invalid (gray=0, rect_valid=0);
//   gray_out = (w00*g00 + w10*g10 + w01*g01 + w11*g11 + 32) >> 6.
//
// Architecture: sequential LUT row fetch (40 x 256-bit, stored in a 40-word
// row buffer), iy-range scan, rolling 64-row source gray ring buffer held in
// two inferred dual-port block RAM banks (2 read ports: rows iy and iy+1 at
// columns ix and ix+1), RGB565 -> gray conversion on source row load, and
// single-beat 256-bit AXI4 writes of gray beats (32 px) and rect_valid mask
// beats (256 px).  This avoids per-pixel random DDR access.
//
// Fixed frame geometry 640x480, one frame pair per start pulse.  Uses fixed
// base addresses (RAW_L/RAW_R, CORR_L/CORR_R, LUT_L/LUT_R) for the first
// integration; slot selection by the pair controller is a later step.
module soc_rect_engine #(
    parameter logic [29:0] RAW_L_BASE  = 30'h0000_0000,
    parameter logic [29:0] RAW_R_BASE  = 30'h0040_0000,
    parameter logic [29:0] CORR_L_BASE = 30'h0080_0000,
    parameter logic [29:0] CORR_R_BASE = 30'h0088_0000,
    parameter logic [29:0] LUT_L_BASE  = 30'h0090_0000,
    parameter logic [29:0] LUT_R_BASE  = 30'h00A0_0000,
    parameter logic [29:0] MASK_OFFSET = 30'h0004_B000,
    parameter logic [7:0]  AXI_ID      = 8'h31
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    output logic         busy,
    output logic         done,
    output logic         err,
    // frame-pair source bases (from the frame manager's slot selection)
    input  logic [29:0]  raw_l_base,
    input  logic [29:0]  raw_r_base,
    input  logic [29:0]  lut_l_base,
    input  logic [29:0]  lut_r_base,
    // AXI4 master
    output logic [7:0]   m_axi_arid,
    output logic [29:0]  m_axi_araddr,
    output logic [7:0]   m_axi_arlen,
    output logic [2:0]   m_axi_arsize,
    output logic [1:0]   m_axi_arburst,
    output logic         m_axi_arvalid,
    input  logic         m_axi_arready,
    input  logic [255:0] m_axi_rdata,
    input  logic [7:0]   m_axi_rid,
    input  logic [1:0]   m_axi_rresp,
    input  logic         m_axi_rlast,
    input  logic         m_axi_rvalid,
    output logic         m_axi_rready,
    output logic [7:0]   m_axi_awid,
    output logic [29:0]  m_axi_awaddr,
    output logic [7:0]   m_axi_awlen,
    output logic [2:0]   m_axi_awsize,
    output logic [1:0]   m_axi_awburst,
    output logic         m_axi_awvalid,
    input  logic         m_axi_awready,
    output logic [255:0] m_axi_wdata,
    output logic [31:0]  m_axi_wstrb,
    output logic         m_axi_wlast,
    output logic         m_axi_wvalid,
    input  logic         m_axi_wready,
    input  logic [7:0]   m_axi_bid,
    input  logic [1:0]   m_axi_bresp,
    input  logic         m_axi_bvalid,
    output logic         m_axi_bready
);
    // ------------------------------------------------------------------
    // AXI4 read/write transaction engine
    // Writes stay single-beat (AWLEN=0). Reads support an optional burst:
    // t_len=7 is used for the 5 x 256 B row bursts (8 beats each) of LUT and
    // source rows. All burst addresses are 256-byte aligned, so a 256-byte
    // burst can never cross a 4 KB AXI4 boundary.
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {E_IDLE, E_AW, E_W, E_B, E_AR, E_R} e_t;
    e_t es;
    logic         t_start, t_write;
    logic [29:0]  t_addr;
    logic [7:0]   t_len;
    logic [255:0] t_wdata;
    logic         t_done, t_err;
    logic [255:0] t_rdata;
    logic [29:0]  eng_addr;
    logic [255:0] eng_wdata;
    logic [7:0]   eng_len;
    logic [2:0]   rbeat;
    logic [255:0] burst_data [0:7];

    assign m_axi_awid    = AXI_ID;
    assign m_axi_awlen   = 8'd0;
    assign m_axi_awsize  = 3'd5;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awvalid = (es == E_AW);
    assign m_axi_awaddr  = eng_addr;
    assign m_axi_wdata   = eng_wdata;
    assign m_axi_wstrb   = 32'hFFFF_FFFF;
    assign m_axi_wlast   = (es == E_W);
    assign m_axi_wvalid  = (es == E_W);
    assign m_axi_bready  = (es == E_B);
    assign m_axi_arid    = AXI_ID;
    assign m_axi_arlen   = eng_len;
    assign m_axi_arsize  = 3'd5;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arvalid = (es == E_AR);
    assign m_axi_araddr  = eng_addr;
    assign m_axi_rready  = (es == E_R);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            es <= E_IDLE; eng_addr <= 30'd0; eng_wdata <= 256'd0; eng_len <= 8'd0;
            t_done <= 1'b0; t_err <= 1'b0; t_rdata <= 256'd0; rbeat <= 3'd0;
        end else begin
            t_done <= 1'b0;
            case (es)
                E_IDLE: if (t_start) begin
                    eng_addr  <= t_addr;
                    eng_wdata <= t_wdata;
                    eng_len   <= t_len;
                    t_err     <= 1'b0;
                    es        <= t_write ? E_AW : E_AR;
                end
                E_AW: if (m_axi_awready) es <= E_W;
                E_W:  if (m_axi_wready)  es <= E_B;
                E_B: if (m_axi_bvalid) begin
                    t_done <= 1'b1;
                    t_err  <= (m_axi_bresp != 2'b00);
                    es     <= E_IDLE;
                end
                E_AR: if (m_axi_arready) begin rbeat <= 3'd0; es <= E_R; end
                E_R: if (m_axi_rvalid) begin
                    burst_data[rbeat] <= m_axi_rdata;
                    if (m_axi_rlast) begin
                        t_rdata <= m_axi_rdata;
                        t_done  <= 1'b1;
                        t_err   <= (m_axi_rresp != 2'b00) || (rbeat != eng_len[2:0]);
                        es      <= E_IDLE;
                    end else if (rbeat == eng_len[2:0]) begin
                        // missing RLAST on the expected last beat
                        t_done  <= 1'b1;
                        t_err   <= 1'b1;
                        es      <= E_IDLE;
                    end else begin
                        rbeat <= rbeat + 3'd1;
                    end
                end
                default: es <= E_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Row buffers / storage
    // ------------------------------------------------------------------
    logic [255:0] lutrow [0:39];        // one LUT row: 640 x {dx,dy}
    logic [7:0]   line_a [0:65535];     // gray ring buffer bank A (64 rows x 1024)
    logic [7:0]   line_b [0:65535];     // gray ring buffer bank B
    logic [7:0]   rda_q, rdb_q;
    logic         mem_we;
    logic [15:0]  mem_wa, ra_addr, rb_addr;
    logic [7:0]   mem_wd;

    always_ff @(posedge clk) begin
        if (mem_we) begin
            line_a[mem_wa] <= mem_wd;
            line_b[mem_wa] <= mem_wd;
        end
        rda_q <= line_a[ra_addr];
        rdb_q <= line_b[rb_addr];
    end

    // ------------------------------------------------------------------
    // Main controller
    // ------------------------------------------------------------------
    typedef enum logic [5:0] {
        R_IDLE, R_LUT_REQ, R_LUT_WAIT, R_SCAN_INIT, R_SCAN, R_RANGE_DONE,
        R_LOAD_CHK, R_LOAD_REQ, R_LOAD_WAIT, R_LOAD_CONV,
        R_PROC_INIT, R_PIX, R_RD1, R_RD2, R_RD3, R_CALC1, R_CALC2, R_CALC3, R_ADV, R_WR_GRAY, R_WR_MASK,
        R_ROW_END, R_EYE_END, R_DONE, R_ERR
    } rstate_t;
    rstate_t state;
    logic        eye;          // 0 = left, 1 = right
    logic [8:0]  y_q;          // output row 0..479
    logic [9:0]  x_q;          // output column 0..639
    logic [5:0]  lutbeat;      // 0..39
    logic [2:0]  lutburst;     // 0..4 (8 beats each, 256 B per burst)
    logic [255:0] srcbuf [0:7];
    integer      bi;
    logic [9:0]  scan_i;       // 0..639 range scan
    logic signed [13:0] miniy, maxiy;
    logic [9:0]  next_load;    // next source row to load into ring
    logic [9:0]  load_tgt;
    logic [5:0]  srcbeat;      // 0..39 within raw row
    logic [3:0]  conv_i;       // 0..15 within raw beat
    logic [255:0] rawcur;
    logic [255:0] gray_acc, mask_acc;
    logic        gray_pend, mask_pend;
    logic [255:0] gray_wdata;
    logic [255:0] mask_wdata;
    logic [29:0]  gray_waddr, mask_waddr;
    logic [7:0]   mask_cnt;    // bit position 0..255 within mask word
    logic [10:0]  mask_word;   // 0..1199
    logic         req_sent;

    // ----------------------------------------------------------------
    // Pixel coordinate arithmetic (current output pixel x_q,y_q)
    // ----------------------------------------------------------------
    logic [15:0] pair_c;
    logic signed [13:0] sx8_c, sy8_c, ix_c, iy_c;
    logic [2:0]  fx_c, fy_c;
    logic        valid_c;
    always_comb begin
        pair_c = lutrow[x_q[9:4]][x_q[3:0]*16 +: 16];
        sx8_c  = $signed({1'b0, x_q, 3'b000}) + $signed(pair_c[7:0]);
        sy8_c  = $signed({1'b0, y_q, 3'b000}) + $signed(pair_c[15:8]);
        ix_c   = sx8_c >>> 3;
        iy_c   = sy8_c >>> 3;
        fx_c   = sx8_c[2:0];
        fy_c   = sy8_c[2:0];
        valid_c = (ix_c >= 14'sd0) && (ix_c < 14'sd639) &&
                  (iy_c >= 14'sd0) && (iy_c < 14'sd479);
    end
    // registered pixel coordinates (R_PIX stage breaks the lutrow mux -> address path)
    logic signed [13:0] ix_r, iy_r;
    logic [2:0]  fx_r, fy_r;
    logic        valid_r;
    logic [9:0]  ix1_r;
    assign ix1_r = ix_r[9:0] + 10'd1;

    // range-scan arithmetic on scan_i
    logic [15:0] scan_pair;
    logic signed [13:0] scan_sy8, scan_iy;
    always_comb begin
        scan_pair = lutrow[scan_i[9:4]][scan_i[3:0]*16 +: 16];
        scan_sy8  = $signed({1'b0, y_q, 3'b000}) + $signed(scan_pair[15:8]);
        scan_iy   = scan_sy8 >>> 3;
    end

    // range clamp
    logic signed [13:0] lo_s, hi_s;
    always_comb begin
        if (miniy < 14'sd0)       lo_s = 14'sd0;
        else if (miniy > 14'sd478) lo_s = 14'sd478;
        else                      lo_s = miniy;
        if (maxiy < 14'sd0)       hi_s = 14'sd0;
        else if (maxiy > 14'sd478) hi_s = 14'sd478;
        else                      hi_s = maxiy;
        load_tgt = (hi_s[9:0] == 10'd478) ? 10'd479 : (hi_s[9:0] + 10'd1);
    end

    // RGB565 -> gray8 for the loaded source pixel
    logic [15:0] rgb565_c;
    logic [31:0] gray_calc;
    logic [7:0]  gray_src;
    always_comb begin
        rgb565_c  = srcbuf[srcbeat[2:0]][conv_i*16 +: 16];
        gray_calc = (32'd0 + {5'd0, rgb565_c[15:11], 3'b000} * 32'd19595)
                  + ({5'd0, rgb565_c[10:5], 2'b00} * 32'd38470)
                  + ({5'd0, rgb565_c[4:0], 3'b000} * 32'd7471);
        gray_src  = gray_calc[23:16];
    end

    // bilinear weights -> products -> sum, pipelined over three clock stages.
    // The DRM outputs (rda_q/rdb_q) are captured into fabric registers first so
    // the APM path starts at fabric registers; this is required for 125 MHz.
    logic [7:0] g00_q, g10_q, g01_q, g11_q;
    logic [7:0] w00_c, w10_c, w01_c, w11_c;
    logic [7:0] w00_q, w10_q, w01_q, w11_q;
    logic [15:0] p00_q, p10_q, p01_q, p11_q;
    logic [16:0] slo_q, shi_q;
    logic [17:0] sum_c;
    logic [7:0] gray_out_c;
    always_comb begin
        w00_c = (8 - {5'd0, fx_r}) * (8 - {5'd0, fy_r});
        w10_c = {5'd0, fx_r} * (8 - {5'd0, fy_r});
        w01_c = (8 - {5'd0, fx_r}) * {5'd0, fy_r};
        w11_c = {5'd0, fx_r} * {5'd0, fy_r};
        sum_c = {1'b0, slo_q} + {1'b0, shi_q} + 18'd32;
        gray_out_c = valid_r ? sum_c[13:6] : 8'd0;   // (sum + 32) >> 6  (SOC_SPEC 8.3; was sum_c[15:8] = /4 error)
    end

    // RAM read addresses (from registered pixel coordinates, by FSM state)
    always_comb begin
        ra_addr = 16'd0;
        rb_addr = 16'd0;
        case (state)
            R_RD1: begin
                ra_addr = {iy_r[5:0], ix_r[9:0]};
                rb_addr = {iy_r[5:0], ix1_r};
            end
            R_RD2: begin
                ra_addr = {iy_r[5:0] + 6'd1, ix_r[9:0]};
                rb_addr = {iy_r[5:0] + 6'd1, ix1_r};
            end
            default: ;
        endcase
    end

    // ----------------------------------------------------------------
    // FSMs
    // ----------------------------------------------------------------
    localparam logic [29:0] LUT_ROW_BYTES = 30'd1280;   // 640 * 2
    localparam logic [29:0] RAW_ROW_BYTES = 30'd1280;   // 640 * 2

    logic [29:0] lut_base_c, raw_base_c, corr_base_c;
    always_comb begin
        lut_base_c  = eye ? lut_r_base  : lut_l_base;
        raw_base_c  = eye ? raw_r_base  : raw_l_base;
        corr_base_c = eye ? CORR_R_BASE : CORR_L_BASE;
    end

    // next-pixel x advance helper inside R_ADV
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= R_IDLE; busy <= 1'b0; done <= 1'b0; err <= 1'b0;
            eye <= 1'b0; y_q <= 9'd0; x_q <= 10'd0; lutbeat <= 6'd0; lutburst <= 3'd0;
            scan_i <= 10'd0; miniy <= 14'sd8191; maxiy <= -14'sd8192;
            next_load <= 10'd0; srcbeat <= 6'd0; conv_i <= 4'd0;
            rawcur <= 256'd0; gray_acc <= 256'd0; mask_acc <= 256'd0;
            gray_pend <= 1'b0; mask_pend <= 1'b0;
            gray_wdata <= 256'd0; mask_wdata <= 256'd0;
            gray_waddr <= 30'd0; mask_waddr <= 30'd0;
            mask_cnt <= 8'd0; mask_word <= 11'd0;
            req_sent <= 1'b0; mem_we <= 1'b0; mem_wa <= 16'd0; mem_wd <= 8'd0;
            t_start <= 1'b0; t_write <= 1'b0; t_addr <= 30'd0; t_len <= 8'd0; t_wdata <= 256'd0;
            g00_q <= 8'd0; g10_q <= 8'd0; g01_q <= 8'd0; g11_q <= 8'd0;
            ix_r <= 14'sd0; iy_r <= 14'sd0; fx_r <= 3'd0; fy_r <= 3'd0; valid_r <= 1'b0;
            w00_q <= 8'd0; w10_q <= 8'd0; w01_q <= 8'd0; w11_q <= 8'd0;
            p00_q <= 16'd0; p10_q <= 16'd0; p01_q <= 16'd0; p11_q <= 16'd0;
            slo_q <= 17'd0; shi_q <= 17'd0;
        end else begin
            done    <= 1'b0;
            t_start <= 1'b0;
            mem_we  <= 1'b0;

            case (state)
                R_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        busy <= 1'b1; err <= 1'b0;
                        eye <= 1'b0; y_q <= 9'd0; x_q <= 10'd0;
                        lutbeat <= 6'd0; lutburst <= 3'd0; next_load <= 10'd0;
                        mask_cnt <= 8'd0; mask_word <= 11'd0;
                        gray_pend <= 1'b0; mask_pend <= 1'b0;
                        req_sent <= 1'b0;
                        state <= R_LUT_REQ;
                    end
                end
                R_LUT_REQ: begin
                    if (!req_sent) begin
                        if (es == E_IDLE) begin
                            t_start <= 1'b1; t_write <= 1'b0; t_len <= 8'd7;
                            t_addr  <= lut_base_c + y_q * LUT_ROW_BYTES + {lutburst, 8'b00000000};
                            req_sent <= 1'b1;
                        end
                    end else if (t_done) begin
                        req_sent <= 1'b0;
                        if (t_err) begin err <= 1'b1; state <= R_ERR; end
                        else begin
                            for (bi = 0; bi < 8; bi = bi + 1)
                                lutrow[lutburst*8 + bi] <= burst_data[bi];
                            if (lutburst == 3'd4) state <= R_SCAN_INIT;
                            else begin lutburst <= lutburst + 3'd1; state <= R_LUT_REQ; end
                        end
                    end
                end
                R_SCAN_INIT: begin
                    scan_i <= 10'd0;
                    miniy  <= 14'sd8191;
                    maxiy  <= -14'sd8192;
                    state  <= R_SCAN;
                end
                R_SCAN: begin
                    if (scan_iy < miniy) miniy <= scan_iy;
                    if (scan_iy > maxiy) maxiy <= scan_iy;
                    if (scan_i == 10'd639) state <= R_RANGE_DONE;
                    else scan_i <= scan_i + 10'd1;
                end
                R_RANGE_DONE: state <= R_LOAD_CHK;
                R_LOAD_CHK: begin
                    if (next_load <= load_tgt) begin
                        srcbeat <= 6'd0;
                        state   <= R_LOAD_REQ;
                    end else begin
                        x_q   <= 10'd0;
                        state <= R_PROC_INIT;
                    end
                end
                R_LOAD_REQ: begin
                    if (!req_sent) begin
                        if (es == E_IDLE) begin
                            t_start <= 1'b1; t_write <= 1'b0; t_len <= 8'd7;
                            t_addr  <= raw_base_c + next_load * RAW_ROW_BYTES + {srcbeat[5:3], 8'b00000000};
                            req_sent <= 1'b1;
                        end
                    end else if (t_done) begin
                        req_sent <= 1'b0;
                        if (t_err) begin err <= 1'b1; state <= R_ERR; end
                        else begin
                            for (bi = 0; bi < 8; bi = bi + 1)
                                srcbuf[bi] <= burst_data[bi];
                            conv_i <= 4'd0;
                            state  <= R_LOAD_CONV;
                        end
                    end
                end
                R_LOAD_CONV: begin
                    mem_we <= 1'b1;
                    mem_wa <= {next_load[5:0], srcbeat[5:0], conv_i};
                    mem_wd <= gray_src;
                    if (conv_i == 4'd15) begin
                        if (srcbeat == 6'd39) begin
                            next_load <= next_load + 10'd1;
                            state     <= R_LOAD_CHK;
                        end else if (srcbeat[2:0] == 3'd7) begin
                            srcbeat <= srcbeat + 6'd1;
                            conv_i  <= 4'd0;
                            state   <= R_LOAD_REQ;
                        end else begin
                            srcbeat <= srcbeat + 6'd1;
                            conv_i  <= 4'd0;
                            state   <= R_LOAD_CONV;
                        end
                    end else conv_i <= conv_i + 4'd1;
                end
                R_PROC_INIT: state <= R_PIX;
                R_PIX: begin
                    ix_r <= ix_c; iy_r <= iy_c;
                    fx_r <= fx_c; fy_r <= fy_c;
                    valid_r <= valid_c;
                    state <= R_RD1;
                end
                R_RD1: state <= R_RD2;
                R_RD2: begin
                    g00_q <= rda_q;
                    g10_q <= rdb_q;
                    state <= R_RD3;
                end
                R_RD3: begin
                    // capture second RAM row (iy+1) and the bilinear weights
                    g01_q <= rda_q;
                    g11_q <= rdb_q;
                    w00_q <= w00_c; w10_q <= w10_c; w01_q <= w01_c; w11_q <= w11_c;
                    state <= R_CALC1;
                end
                R_CALC1: begin
                    p00_q <= {8'd0, w00_q} * {8'd0, g00_q};
                    p10_q <= {8'd0, w10_q} * {8'd0, g10_q};
                    p01_q <= {8'd0, w01_q} * {8'd0, g01_q};
                    p11_q <= {8'd0, w11_q} * {8'd0, g11_q};
                    state <= R_CALC2;
                end
                R_CALC2: begin
                    // first adder stage (registered so PDS does not cascade the
                    // four APM products into one long combinational chain)
                    slo_q <= {1'b0, p00_q} + {1'b0, p10_q};
                    shi_q <= {1'b0, p01_q} + {1'b0, p11_q};
                    state <= R_CALC3;
                end
                R_CALC3: begin
                    // gray beat shift-accumulator: first pixel ends at the LSB
                    gray_acc <= {gray_out_c, gray_acc[255:8]};
                    mask_acc <= {valid_r, mask_acc[255:1]};
                    if (x_q[4:0] == 5'd31) begin
                        gray_wdata <= {gray_out_c, gray_acc[255:8]};
                        gray_waddr <= corr_base_c +
                                      (({21'd0, y_q} * 30'd20 + {25'd0, x_q[9:5]}) << 5);
                        gray_pend  <= 1'b1;
                    end
                    if (mask_cnt == 8'd255) begin
                        mask_wdata <= {valid_r, mask_acc[255:1]};
                        mask_waddr <= corr_base_c + MASK_OFFSET + {mask_word, 5'b00000};
                        mask_cnt   <= 8'd0;
                        mask_word  <= mask_word + 11'd1;
                        mask_pend  <= 1'b1;
                    end else begin
                        mask_cnt <= mask_cnt + 8'd1;
                    end
                    state <= R_ADV;
                end
                R_ADV: begin
                    if (gray_pend) begin
                        if (!req_sent) begin
                            if (es == E_IDLE) begin
                                t_start <= 1'b1; t_write <= 1'b1; t_len <= 8'd0;
                                t_addr  <= gray_waddr; t_wdata <= gray_wdata;
                                req_sent <= 1'b1;
                            end
                        end else if (t_done) begin
                            req_sent <= 1'b0;
                            gray_pend <= 1'b0;
                            if (t_err) begin err <= 1'b1; state <= R_ERR; end
                        end
                    end else if (mask_pend) begin
                        if (!req_sent) begin
                            if (es == E_IDLE) begin
                                t_start <= 1'b1; t_write <= 1'b1; t_len <= 8'd0;
                                t_addr  <= mask_waddr; t_wdata <= mask_wdata;
                                req_sent <= 1'b1;
                            end
                        end else if (t_done) begin
                            req_sent <= 1'b0;
                            mask_pend <= 1'b0;
                            if (t_err) begin err <= 1'b1; state <= R_ERR; end
                        end
                    end else if (x_q == 10'd639) begin
                        x_q   <= 10'd0;
                        state <= R_ROW_END;
                    end else begin
                        x_q   <= x_q + 10'd1;
                        state <= R_PIX;
                    end
                end
                R_WR_GRAY, R_WR_MASK: state <= R_ADV; // not used (handled in R_ADV)
                R_ROW_END: begin
                    if (y_q == 9'd479) begin
                        state <= R_EYE_END;
                    end else begin
                        y_q     <= y_q + 9'd1;
                        lutbeat <= 6'd0; lutburst <= 3'd0;
                        req_sent <= 1'b0;
                        state   <= R_LUT_REQ;
                    end
                end
                R_EYE_END: begin
                    if (!eye) begin
                        eye <= 1'b1;
                        y_q <= 9'd0;
                        lutbeat <= 6'd0;
                        lutburst <= 3'd0;
                        next_load <= 10'd0;
                        mask_cnt <= 8'd0;
                        mask_word <= 11'd0;
                        gray_pend <= 1'b0;
                        mask_pend <= 1'b0;
                        req_sent <= 1'b0;
                        state <= R_LUT_REQ;
                    end else begin
                        state <= R_DONE;
                    end
                end
                R_DONE: begin
                    busy  <= 1'b0;
                    done  <= 1'b1;
                    state <= R_IDLE;
                end
                R_ERR: begin
                    busy  <= 1'b0;
                    err   <= 1'b1;
                    state <= R_IDLE;
                end
                default: state <= R_IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, m_axi_rid, m_axi_bid, lo_s[13:10]};
    /* verilator lint_on UNUSED */
endmodule
