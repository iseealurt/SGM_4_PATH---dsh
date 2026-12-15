//============================================================================
// sgm_axil_ctrl.sv
// Compact AXI4-Lite controller for the Pango deployment top.
//
// The original sgm_top exposes a 64-bit AXI4-Full slave and a 32-bit
// AXI4-Lite slave (396 top-level pins).  PG2L50H-FBG484 has only 250 user
// I/O, so this controller replaces both interfaces with a single AXI4-Lite
// port plus a small register window for loading input pixels and reading
// 64-bit output words in two 32-bit halves.
//
// Register map (32-bit, byte addresses):
//   0x00 CTRL      WO: [0] START (pulse), [1] ABORT (pulse)
//   0x04 CONF      RW: [7:0] CONF_THRESH, [11:8] BACKEND_CFG,
//                     [23:12] FILL_MAX_DIST
//   0x08 STATUS    RO: [0] BUSY, [1] DONE(sticky), [2] OUT_WORD_VALID,
//                     [15:8] ERR_FLAGS
//   0x0C DATA_IN   WO: [15:0] = {right_gray[7:0], left_gray[7:0]}
//                     One accepted write = one pixel beat into sgm_datapath.
//                     Stalls until datapath in_ready; SLVERR if not busy or
//                     the frame input budget is exhausted.
//   0x10 DATA_OUT_LO RO: low 32 bits of current 64-bit output word
//   0x14 DATA_OUT_HI RO: high 32 bits of current word (releases the word)
//                     Reading DATA_OUT_LO/HI before a word is available
//                     simply waits (AXI4-Lite RVALID backpressure).
//   0x18 CAP0      RO: {IMG_HEIGHT[15:0], IMG_WIDTH[15:0]}
//   0x1C CAP1      RO: {8'h0, D[15:0], 8'h0, 8'h01}
//   0x20 VERSION   RO: 32'h0001_0000
//============================================================================
module sgm_axil_ctrl #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 5,
    parameter int CONF_THRESH_DEFAULT   = 8
)(
    input  logic        aclk,
    input  logic        aresetn,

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
    input  logic        s_axil_rready,

    output logic        dp_start,
    output logic        dp_abort,
    output logic [7:0]  conf_thresh,
    output logic [3:0]  backend_cfg,
    output logic [11:0] fill_max_dist,
    input  logic        dp_busy,
    input  logic        dp_done,
    input  logic [7:0]  dp_err_flags,
    output logic        dp_in_valid,
    input  logic        dp_in_ready,
    output logic [15:0] dp_in_data,
    input  logic        dp_out_valid,
    output logic        dp_out_ready,
    input  logic [63:0] dp_out_data
);
    localparam int TOTAL_PIX = IMG_WIDTH * IMG_HEIGHT;
    localparam int D         = (1 << MAX_MATCH_DEPTH_WIDTH);
    localparam logic [15:0] W16 = IMG_WIDTH;
    localparam logic [15:0] H16 = IMG_HEIGHT;
    localparam logic [15:0] D16 = D;

    localparam logic [7:0] A_CTRL    = 8'h00;
    localparam logic [7:0] A_CONF    = 8'h04;
    localparam logic [7:0] A_STATUS  = 8'h08;
    localparam logic [7:0] A_DIN     = 8'h0C;
    localparam logic [7:0] A_DOUT_LO = 8'h10;
    localparam logic [7:0] A_DOUT_HI = 8'h14;
    localparam logic [7:0] A_CAP0    = 8'h18;
    localparam logic [7:0] A_CAP1    = 8'h1C;
    localparam logic [7:0] A_VERSION = 8'h20;

    localparam logic [1:0] RESP_OKAY   = 2'b00;
    localparam logic [1:0] RESP_SLVERR = 2'b10;

    // ------------------------------------------------------------------
    // Write channel
    // ------------------------------------------------------------------
    logic        aw_have, w_have;
    logic [7:0]  awaddr_q;
    logic [31:0] wdata_q;
    logic [3:0]  wstrb_q;
    logic        exec_busy;       // waiting for datapath to accept DATA_IN
    logic        frame_active_axi; // START accepted, DONE/ABORT not yet seen
    logic        bvalid_r;
    logic [1:0]  bresp_r;
    logic [19:0] in_written;

    assign s_axil_awready = !bvalid_r && !aw_have && !exec_busy;
    assign s_axil_wready  = !bvalid_r && !w_have  && !exec_busy;
    assign s_axil_bvalid  = bvalid_r;
    assign s_axil_bresp   = bresp_r;
    assign dp_in_valid    = exec_busy;
    assign dp_in_data     = wdata_q[15:0];

    logic done_sticky;
    logic aw_fire, w_fire, wr_commit;
    assign aw_fire = s_axil_awvalid && s_axil_awready;
    assign w_fire  = s_axil_wvalid  && s_axil_wready;
    assign wr_commit = !exec_busy && aw_have && w_have;

    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            aw_have      <= 1'b0;
            w_have       <= 1'b0;
            awaddr_q     <= 8'd0;
            wdata_q      <= 32'd0;
            wstrb_q      <= 4'd0;
            exec_busy    <= 1'b0;
            frame_active_axi <= 1'b0;
            bvalid_r     <= 1'b0;
            bresp_r      <= RESP_OKAY;
            in_written   <= 20'd0;
            done_sticky  <= 1'b0;
            dp_start     <= 1'b0;
            dp_abort     <= 1'b0;
            conf_thresh  <= CONF_THRESH_DEFAULT;
            backend_cfg  <= 4'b0011;
            fill_max_dist<= 12'd0;
        end else begin
            dp_start <= 1'b0;
            dp_abort <= 1'b0;

            if (aw_fire) begin
                aw_have  <= 1'b1;
                awaddr_q <= s_axil_awaddr;
            end
            if (w_fire) begin
                w_have  <= 1'b1;
                wdata_q <= s_axil_wdata;
                wstrb_q <= s_axil_wstrb;
            end
            if (bvalid_r && s_axil_bready) begin
                bvalid_r <= 1'b0;
                bresp_r  <= RESP_OKAY;
            end

            // Accept one pixel beat from the AXI-Lite DATA_IN transaction.
            if (exec_busy) begin
                if (dp_in_ready && frame_active_axi && (in_written < TOTAL_PIX)) begin
                    exec_busy  <= 1'b0;
                    in_written <= in_written + 20'd1;
                    bvalid_r   <= 1'b1;
                    bresp_r    <= RESP_OKAY;
                    aw_have    <= 1'b0;
                    w_have     <= 1'b0;
                end else if (!frame_active_axi) begin
                    exec_busy <= 1'b0;
                    bvalid_r  <= 1'b1;
                    bresp_r   <= RESP_SLVERR;
                    aw_have   <= 1'b0;
                    w_have    <= 1'b0;
                end
            end else if (wr_commit) begin
                if (awaddr_q == A_DIN) begin
                    if (frame_active_axi && (in_written < TOTAL_PIX)) begin
                        exec_busy <= 1'b1;
                    end else begin
                        bvalid_r <= 1'b1;
                        bresp_r  <= RESP_SLVERR;
                        aw_have  <= 1'b0;
                        w_have   <= 1'b0;
                    end
                end else begin
                    // Register write side effects.
                    if (awaddr_q == A_CTRL) begin
                        if (wstrb_q[0]) begin
                            if (wdata_q[0] && !dp_busy) begin
                                dp_start    <= 1'b1;
                                done_sticky <= 1'b0;
                                in_written  <= 20'd0;
                                frame_active_axi <= 1'b1;
                            end
                            if (wdata_q[1]) begin
                                dp_abort    <= 1'b1;
                                done_sticky <= 1'b0;
                                in_written  <= 20'd0;
                                frame_active_axi <= 1'b0;
                            end
                            if (wdata_q[2]) begin
                                done_sticky <= 1'b0;
                            end
                        end
                        bvalid_r <= 1'b1;
                        bresp_r  <= (wdata_q[0] && wstrb_q[0] && dp_busy) ?
                                    RESP_SLVERR : RESP_OKAY;
                    end else if (awaddr_q == A_CONF) begin
                        if (wstrb_q[0]) conf_thresh <= wdata_q[7:0];
                        if (wstrb_q[1]) begin
                            backend_cfg <= wdata_q[11:8];
                            fill_max_dist[3:0] <= wdata_q[15:12];
                        end
                        if (wstrb_q[2]) fill_max_dist[11:4] <= wdata_q[23:16];
                        bvalid_r <= 1'b1;
                        bresp_r  <= RESP_OKAY;
                    end else begin
                        bvalid_r <= 1'b1;
                        bresp_r  <= RESP_OKAY;
                    end
                    aw_have <= 1'b0;
                    w_have  <= 1'b0;
                end
            end

            if (dp_done) begin
                done_sticky <= 1'b1;
                frame_active_axi <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // Output word prefetch latch (one 64-bit word at a time)
    // ------------------------------------------------------------------
    logic        word_valid;
    logic [63:0] word_data;
    logic        rvalid_r;
    logic [31:0] rdata_r;
    logic [1:0]  rresp_r;
    logic        rd_wait_word;    // AR accepted, waiting for output word
    logic        rd_wait_hi;      // waiting word was a HI request
    logic        rd_release_word; // pulse: release current word
    logic        rd_lo_seen;      // LO already returned for current word
    assign dp_out_ready = !word_valid && dp_out_valid;

    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            word_valid <= 1'b0;
            word_data  <= 64'd0;
        end else begin
            if (dp_out_valid && dp_out_ready) begin
                word_valid <= 1'b1;
                word_data  <= dp_out_data;
            end
            if (rd_release_word)
                word_valid <= 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // Read channel
    // ------------------------------------------------------------------
    assign s_axil_arready = !rvalid_r && !rd_wait_word;
    assign s_axil_rvalid  = rvalid_r;
    assign s_axil_rdata   = rdata_r;
    assign s_axil_rresp   = rresp_r;

    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            rvalid_r       <= 1'b0;
            rdata_r        <= 32'd0;
            rresp_r        <= RESP_OKAY;
            rd_wait_word   <= 1'b0;
            rd_wait_hi     <= 1'b0;
            rd_release_word<= 1'b0;
            rd_lo_seen     <= 1'b0;
        end else begin
            rd_release_word <= 1'b0;
            if (rvalid_r && s_axil_rready) begin
                rvalid_r <= 1'b0;
                rresp_r  <= RESP_OKAY;
            end

            if (rd_wait_word) begin
                if (word_valid) begin
                    rd_wait_word <= 1'b0;
                    rvalid_r     <= 1'b1;
                    rresp_r      <= RESP_OKAY;
                    if (rd_wait_hi) begin
                        rdata_r <= word_data[63:32];
                        rd_release_word <= 1'b1;
                        rd_lo_seen <= 1'b0;
                    end else begin
                        rdata_r <= word_data[31:0];
                        rd_lo_seen <= 1'b1;
                    end
                end
            end else if (s_axil_arvalid && s_axil_arready) begin
                case (s_axil_araddr)
                    A_STATUS: begin
                        rvalid_r <= 1'b1;
                        rdata_r  <= {16'd0, dp_err_flags, 5'd0, word_valid, done_sticky, dp_busy};
                        rresp_r  <= RESP_OKAY;
                    end
                    A_DOUT_LO: begin
                        if (word_valid) begin
                            rvalid_r <= 1'b1;
                            rdata_r  <= word_data[31:0];
                            rresp_r  <= RESP_OKAY;
                            rd_lo_seen <= 1'b1;
                        end else begin
                            rd_wait_word <= 1'b1;
                            rd_wait_hi   <= 1'b0;
                        end
                    end
                    A_DOUT_HI: begin
                        if (word_valid) begin
                            rvalid_r <= 1'b1;
                            rdata_r  <= word_data[63:32];
                            rresp_r  <= RESP_OKAY;
                            rd_release_word <= 1'b1;
                            rd_lo_seen <= 1'b0;
                        end else begin
                            rd_wait_word <= 1'b1;
                            rd_wait_hi   <= 1'b1;
                        end
                    end
                    A_CONF: begin
                        rvalid_r <= 1'b1;
                        rdata_r  <= {8'd0, fill_max_dist, backend_cfg, conf_thresh};
                        rresp_r  <= RESP_OKAY;
                    end
                    A_CAP0: begin
                        rvalid_r <= 1'b1;
                        rdata_r  <= {H16, W16};
                        rresp_r  <= RESP_OKAY;
                    end
                    A_CAP1: begin
                        rvalid_r <= 1'b1;
                        rdata_r  <= {8'd0, D16, 8'd0, 8'h01};
                        rresp_r  <= RESP_OKAY;
                    end
                    A_VERSION: begin
                        rvalid_r <= 1'b1;
                        rdata_r  <= 32'h0001_0000;
                        rresp_r  <= RESP_OKAY;
                    end
                    default: begin
                        rvalid_r <= 1'b1;
                        rdata_r  <= 32'd0;
                        rresp_r  <= RESP_OKAY;
                    end
                endcase
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused;
    assign _unused = &{1'b0, s_axil_awprot, s_axil_arprot, rd_lo_seen, wstrb_q[3]};
    /* verilator lint_on UNUSEDSIGNAL */

endmodule
