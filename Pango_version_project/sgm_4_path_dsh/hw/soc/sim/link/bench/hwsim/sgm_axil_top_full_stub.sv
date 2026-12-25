// SoC Link Bench — hwsim: COMPLIANT deterministic SGM stub (full_stub profile).
// Same module name, parameters and port list as hw/sgm_d64/rtl/sgm_axil_top.sv.
// Replaces ONLY the SGM computation core; every other block of the full chain
// (rect engine, SGM input DMA, bridge, pseudo-colour writer, frame manager,
// display, LUT loader) is the real RTL.
//
// Protocol (same register map as sgm_axil_ctrl.sv, 32-bit AXI-Lite slave):
//   0x00 CTRL      WO: [0] START, [1] ABORT, [2] clear DONE
//   0x04 CONF      RW: readback of the written value (bytes gated by WSTRB);
//                      reset value = {CONF_THRESH_DEFAULT, 4'b0011, 12'd0} = 0x308
//   0x08 STATUS    RO: [0] BUSY, [1] DONE (sticky), [2] OUT_WORD_VALID, [15:8] ERR (always 0)
//   0x0C DATA_IN   WO: [15:0] = {right_gray[7:0], left_gray[7:0]}; accepted only while a
//                      frame is active and fewer than 307200 pixels were written
//   0x10 DATA_OUT_LO RO: result word[31:0] (does not release the word)
//   0x14 DATA_OUT_HI RO: result word[63:32] and releases the word
//   0x18 CAP0      RO: {IMG_HEIGHT[15:0], IMG_WIDTH[15:0]}  = 0x01E0_0280
//   0x1C CAP1      RO: {8'h0, D[15:0], 8'h0, 8'h01}         = 0x0040_0001 (D = 1<<MAX_MATCH_DEPTH_WIDTH)
//   0x20 VERSION   RO: 0x0001_0000
//
// Stream behaviour: CTRL.START (when idle) clears DONE, sets BUSY and accepts one
// DATA_IN pixel per AXI-Lite write.  Each accepted pixel produces exactly one
// 64-bit result word, available in a single output register (word_valid) until
// DATA_OUT_HI is read — the bridge consumes every word before writing the next
// pixel, so one output register is sufficient and overflow is impossible.
// DONE is set when the 307200th pixel has been accepted (BUSY falls); the bridge
// drains the last word and then clears DONE through CTRL[2].
//
// Deterministic result formula (mirrored exactly in Python, imageproc.full_golden):
//   for pixel index k = y*IMG_WIDTH + x (raster order, x fastest):
//     d     = (left_gray + right_gray + x + y) mod 32          (5-bit)
//     word  = { disp_final = d*16, 6'b0, valid_filled = 1'b1, 41'b0 }
//   i.e. word[63:48] = d*16, word[41] = 1, all other bits 0.
//   d is NOT clamped (>31 never happens) and every pixel is filled.
// Because d depends on both gray inputs and the position, the SGM input path
// (CORR gray -> input DMA -> bridge DATA_IN -> result -> output FIFO -> pseudo
// writer) is actually exercised end to end.
`timescale 1ns/1ps

module sgm_axil_top #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 6,
    parameter int SGM_P1                = 3,
    parameter int SGM_P2                = 24,
    parameter int SGM_INVALID_COST      = 48,
    parameter int CONF_THRESH_DEFAULT   = 8,
    parameter int USE_FPGA_BACKEND      = 1
)(
    input  logic        aclk,
    input  logic        aresetn,
    input  logic        sgm_clk,
    input  logic [7:0]  s_axil_awaddr,
    input  logic [2:0]  s_axil_awprot,
    input  logic        s_axil_awvalid,
    output logic        s_axil_awready,
    input  logic [31:0] s_axil_wdata,
    input  logic [3:0]  s_axil_wstrb,
    input  logic        s_axil_wvalid,
    output logic        s_axil_wready,
    output logic [1:0]  s_axil_bresp,
    output logic        s_axil_bvalid,
    input  logic        s_axil_bready,
    input  logic [7:0]  s_axil_araddr,
    input  logic [2:0]  s_axil_arprot,
    input  logic        s_axil_arvalid,
    output logic        s_axil_arready,
    output logic [31:0] s_axil_rdata,
    output logic [1:0]  s_axil_rresp,
    output logic        s_axil_rvalid,
    input  logic        s_axil_rready
);
    localparam int TOTAL_PIX = IMG_WIDTH * IMG_HEIGHT;
    localparam int D         = (1 << MAX_MATCH_DEPTH_WIDTH);

    localparam logic [7:0] A_CTRL    = 8'h00;
    localparam logic [7:0] A_CONF    = 8'h04;
    localparam logic [7:0] A_STATUS  = 8'h08;
    localparam logic [7:0] A_DIN     = 8'h0C;
    localparam logic [7:0] A_DOUT_LO = 8'h10;
    localparam logic [7:0] A_DOUT_HI = 8'h14;
    localparam logic [7:0] A_CAP0    = 8'h18;
    localparam logic [7:0] A_CAP1    = 8'h1C;
    localparam logic [7:0] A_VERSION = 8'h20;

    localparam logic [31:0] R_CAP0    = (IMG_HEIGHT << 16) | IMG_WIDTH;
    localparam logic [31:0] R_CAP1    = (D << 16) | 32'h0000_0001;
    localparam logic [31:0] R_VERSION = 32'h0001_0000;
    localparam logic [31:0] R_CONF_RST = {8'd0, 12'd0, 4'b0011, CONF_THRESH_DEFAULT[7:0]};

    // ------------------------------------------------------------------
    // AXI-Lite handshake registers
    // ------------------------------------------------------------------
    logic        aw_have, w_have;
    logic [7:0]  awaddr_q;
    logic [31:0] wdata_q;
    logic [3:0]  wstrb_q;
    logic        bvalid_r, rvalid_r;
    logic [1:0]  bresp_r, rresp_r;
    logic [31:0] rdata_r;

    assign s_axil_awready = ~aw_have & ~bvalid_r;
    assign s_axil_wready  = ~w_have  & ~bvalid_r;
    assign s_axil_bvalid  = bvalid_r;
    assign s_axil_bresp   = bresp_r;
    assign s_axil_arready = ~rvalid_r;
    assign s_axil_rvalid  = rvalid_r;
    assign s_axil_rdata   = rdata_r;
    assign s_axil_rresp   = rresp_r;

    // ------------------------------------------------------------------
    // CSR / stream state
    // ------------------------------------------------------------------
    logic [23:0] conf_r;
    logic        busy_r, done_sticky, frame_active;
    logic        word_valid;
    logic [63:0] word_data;
    logic [19:0] in_cnt;
    logic [9:0]  x_cnt;
    logic [8:0]  y_cnt;

    wire        aw_fire = s_axil_awvalid && s_axil_awready;
    wire        w_fire  = s_axil_wvalid  && s_axil_wready;
    wire        wr_fire = !bvalid_r && (aw_have || aw_fire) && (w_have || w_fire);
    wire [7:0]  wr_addr = aw_have ? awaddr_q : s_axil_awaddr;
    wire [31:0] wr_data = w_have  ? wdata_q  : s_axil_wdata;
    wire [3:0]  wr_strb = w_have  ? wstrb_q  : s_axil_wstrb;

    // Pixel being written now: data = {right_gray, left_gray}, position (x_cnt,y_cnt).
    wire [4:0]  dsel_c   = wr_data[7:0] + wr_data[15:8] + x_cnt[4:0] + y_cnt[4:0]; // truncated to 5 bits = mod 32
    wire [15:0] disp_c   = {7'd0, dsel_c, 4'd0};                                    // d * 16
    wire [63:0] rst_word = {disp_c, 6'd0, 1'b1, 41'd0};                             // [63:48] disp, [41] valid_filled

    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            aw_have      <= 1'b0;
            w_have       <= 1'b0;
            awaddr_q     <= 8'd0;
            wdata_q      <= 32'd0;
            wstrb_q      <= 4'd0;
            bvalid_r     <= 1'b0;
            bresp_r      <= 2'b00;
            rvalid_r     <= 1'b0;
            rresp_r      <= 2'b00;
            rdata_r      <= 32'd0;
            conf_r       <= R_CONF_RST[23:0];
            busy_r       <= 1'b0;
            done_sticky  <= 1'b0;
            frame_active <= 1'b0;
            word_valid   <= 1'b0;
            word_data    <= 64'd0;
            in_cnt       <= 20'd0;
            x_cnt        <= 10'd0;
            y_cnt        <= 9'd0;
        end else begin
            // ---------------- write channel ----------------
            if (!bvalid_r) begin
                if (aw_fire) begin aw_have <= 1'b1; awaddr_q <= s_axil_awaddr; end
                if (w_fire)  begin w_have  <= 1'b1; wdata_q  <= s_axil_wdata; wstrb_q <= s_axil_wstrb; end
                if (wr_fire) begin
                    aw_have  <= 1'b0;
                    w_have   <= 1'b0;
                    bvalid_r <= 1'b1;
                    bresp_r  <= 2'b00;
                    case (wr_addr)
                        A_CTRL: begin
                            if (wr_strb[0]) begin
                                if (wr_data[0]) begin
                                    if (!busy_r) begin
                                        busy_r       <= 1'b1;
                                        frame_active <= 1'b1;
                                        done_sticky  <= 1'b0;
                                        word_valid   <= 1'b0;
                                        in_cnt       <= 20'd0;
                                        x_cnt        <= 10'd0;
                                        y_cnt        <= 9'd0;
                                    end else begin
                                        bresp_r <= 2'b10;   // SLVERR: start while busy
                                    end
                                end
                                if (wr_data[1]) begin        // ABORT
                                    busy_r       <= 1'b0;
                                    frame_active <= 1'b0;
                                    done_sticky  <= 1'b0;
                                    word_valid   <= 1'b0;
                                    in_cnt       <= 20'd0;
                                end
                                if (wr_data[2]) begin        // clear DONE
                                    done_sticky <= 1'b0;
                                end
                            end
                        end
                        A_CONF: begin
                            if (wr_strb[0]) conf_r[7:0]   <= wr_data[7:0];
                            if (wr_strb[1]) conf_r[15:8]  <= wr_data[15:8];
                            if (wr_strb[2]) conf_r[23:16] <= wr_data[23:16];
                        end
                        A_DIN: begin
                            if (frame_active && (in_cnt < 20'(TOTAL_PIX))) begin
                                word_valid <= 1'b1;
                                word_data  <= rst_word;
                                in_cnt     <= in_cnt + 20'd1;
                                if (x_cnt == 10'(IMG_WIDTH - 1)) begin
                                    x_cnt <= 10'd0;
                                    y_cnt <= y_cnt + 9'd1;
                                end else begin
                                    x_cnt <= x_cnt + 10'd1;
                                end
                                if (in_cnt == 20'(TOTAL_PIX - 1)) begin
                                    frame_active <= 1'b0;
                                    busy_r       <= 1'b0;
                                    done_sticky  <= 1'b1;
                                    y_cnt        <= 9'd0;
                                end
                            end else begin
                                bresp_r <= 2'b10;        // SLVERR: DATA_IN outside an active frame
                            end
                        end
                        default: ;                       // RO / unknown: write ignored, OKAY
                    endcase
                end
            end else if (s_axil_bready) begin
                bvalid_r <= 1'b0;
            end

            // ---------------- read channel ----------------
            if (!rvalid_r) begin
                if (s_axil_arvalid) begin
                    rvalid_r <= 1'b1;
                    rresp_r  <= 2'b00;
                    case (s_axil_araddr)
                        A_STATUS:  rdata_r <= {16'd0, 8'd0, 5'd0, word_valid, done_sticky, busy_r};
                        A_CONF:    rdata_r <= {8'd0, conf_r};
                        A_DOUT_LO: rdata_r <= word_valid ? word_data[31:0]  : 32'd0;
                        A_DOUT_HI: begin
                            rdata_r    <= word_valid ? word_data[63:32] : 32'd0;
                            word_valid <= 1'b0;              // HI read releases the word
                        end
                        A_CAP0:    rdata_r <= R_CAP0;
                        A_CAP1:    rdata_r <= R_CAP1;
                        A_VERSION: rdata_r <= R_VERSION;
                        default:   rdata_r <= 32'd0;
                    endcase
                end
            end else if (s_axil_rready) begin
                rvalid_r <= 1'b0;
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused_ok;
    assign _unused_ok = &{1'b0, sgm_clk, s_axil_awprot, s_axil_arprot, wstrb_q[3], wr_strb[3]};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
