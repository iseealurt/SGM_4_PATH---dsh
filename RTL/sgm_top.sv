// ============================================================================
// sgm_top.sv
// Integration top of the SGM accelerator:
//   AXI4-Full slave (64-bit pixels)  -> sgm_axi_slave -> sgm_datapath
//   AXI4-Lite slave (32-bit CSRs)    -> sgm_axil_slave
// Frame controller (this module):
//   - Top-owned frame state `frame_inflight_q` is set when START is accepted
//     and stays 1 until the frame's last output beat (the W*H-th beat) is
//     accepted on the AXI R channel.  STATUS.BUSY mirrors this state, so BUSY
//     is 1 from START through the final R handshake.
//   - START (CTRL[0]) is accepted only when no frame is in flight and no
//     flush is pending; otherwise the write is rejected with ERR_PROTOCOL.
//   - DONE (W1C) is set and FRAME_COUNT increments in sgm_axil_slave at the
//     exact clock edge where the last output beat is accepted on R
//     (out_beat_take && out_count+1 == W*H), i.e. the same edge that clears
//     BUSY.  datapath.done is only an internal early notification and does
//     NOT drive DONE/BUSY.
//   - Input beats per frame: exactly W*H. Beats beyond the budget (or any
//     beat of a burst that runs past it) are dropped and answered SLVERR with
//     ERR_OVERFLOW. Input writes before START are answered SLVERR with
//     ERR_PROTOCOL.
//   - Output reads per frame: at most W*H. Reads with no frame / beyond the
//     budget return SLVERR and set ERR_UNDERFLOW.
//   - ABORT / SOFT_RESET: frame state and datapath are reset immediately; the
//     AXI frontend terminates any in-flight burst (B with SLVERR / R beats up
//     to RLAST), then flushes its pixel FIFOs (flush_req -> flush_done) before
//     a new START is accepted. ABORT of an active frame sets
//     ERR_FRAME_ABORT. SOFT_RESET clears DONE/error status and keeps the
//     configuration registers and FRAME_COUNT.
//   - Configuration registers are sampled by sgm_datapath at START, so writes
//     during BUSY do not affect the current frame.
//
// Port list / parameters are frozen by docs/INTERFACES.md section 3.
// ============================================================================
module sgm_top #(
  parameter int IMG_WIDTH             = 640,
  parameter int IMG_HEIGHT            = 480,
  parameter int MAX_MATCH_DEPTH_WIDTH = 5,
  parameter int SGM_P1                = 3,
  parameter int SGM_P2                = 24,
  parameter int SGM_INVALID_COST      = 48,
  parameter int AXI_ADDR_WIDTH        = 32,
  parameter int AXI_DATA_WIDTH        = 64,
  parameter int AXI_ID_WIDTH          = 4,
  parameter int AXIL_ADDR_WIDTH       = 8,
  parameter int CONF_THRESH_DEFAULT   = 8
) (
  input  logic                      aclk,
  input  logic                      aresetn,
  input  logic                      sgm_clk,
  // --------------------------------------------------------------------
  // AXI4-Full slave (s_axi_*)
  // --------------------------------------------------------------------
  input  logic [AXI_ID_WIDTH-1:0]   s_axi_awid,
  input  logic [AXI_ADDR_WIDTH-1:0] s_axi_awaddr,
  input  logic [7:0]                s_axi_awlen,
  input  logic [2:0]                s_axi_awsize,
  input  logic [1:0]                s_axi_awburst,
  input  logic                      s_axi_awlock,
  input  logic [3:0]                s_axi_awcache,
  input  logic [2:0]                s_axi_awprot,
  input  logic [3:0]                s_axi_awqos,
  input  logic [3:0]                s_axi_awregion,
  input  logic                      s_axi_awvalid,
  output logic                      s_axi_awready,
  input  logic [AXI_DATA_WIDTH-1:0] s_axi_wdata,
  input  logic [7:0]                s_axi_wstrb,
  input  logic                      s_axi_wlast,
  input  logic                      s_axi_wvalid,
  output logic                      s_axi_wready,
  output logic [AXI_ID_WIDTH-1:0]   s_axi_bid,
  output logic [1:0]                s_axi_bresp,
  output logic                      s_axi_bvalid,
  input  logic                      s_axi_bready,
  input  logic [AXI_ID_WIDTH-1:0]   s_axi_arid,
  input  logic [AXI_ADDR_WIDTH-1:0] s_axi_araddr,
  input  logic [7:0]                s_axi_arlen,
  input  logic [2:0]                s_axi_arsize,
  input  logic [1:0]                s_axi_arburst,
  input  logic                      s_axi_arlock,
  input  logic [3:0]                s_axi_arcache,
  input  logic [2:0]                s_axi_arprot,
  input  logic [3:0]                s_axi_arqos,
  input  logic [3:0]                s_axi_arregion,
  input  logic                      s_axi_arvalid,
  output logic                      s_axi_arready,
  output logic [AXI_ID_WIDTH-1:0]   s_axi_rid,
  output logic [AXI_DATA_WIDTH-1:0] s_axi_rdata,
  output logic [1:0]                s_axi_rresp,
  output logic                      s_axi_rlast,
  output logic                      s_axi_rvalid,
  input  logic                      s_axi_rready,
  // --------------------------------------------------------------------
  // AXI4-Lite slave (s_axil_*)
  // --------------------------------------------------------------------
  input  logic [AXIL_ADDR_WIDTH-1:0] s_axil_awaddr,
  input  logic [2:0]                 s_axil_awprot,
  input  logic                       s_axil_awvalid,
  output logic                       s_axil_awready,
  input  logic [31:0]                s_axil_wdata,
  input  logic [3:0]                 s_axil_wstrb,
  input  logic                       s_axil_wvalid,
  output logic                       s_axil_wready,
  output logic [1:0]                 s_axil_bresp,
  output logic                       s_axil_bvalid,
  input  logic                       s_axil_bready,
  input  logic [AXIL_ADDR_WIDTH-1:0] s_axil_araddr,
  input  logic [2:0]                 s_axil_arprot,
  input  logic                       s_axil_arvalid,
  output logic                       s_axil_arready,
  output logic [31:0]                s_axil_rdata,
  output logic [1:0]                 s_axil_rresp,
  output logic                       s_axil_rvalid,
  input  logic                       s_axil_rready
);
  // ---- constants -----------------------------------------------------------
  localparam int TOTAL_PIX = IMG_WIDTH * IMG_HEIGHT;
    localparam logic [19:0] TOTAL_PIX_20 = TOTAL_PIX;
  localparam int SUB_FRAC_BITS = 4;

  // AXI error code for START-while-busy (ERR_INFO[31:28])
  localparam logic [3:0] EC_START_BUSY = 4'hA;

  // ---- CSR <-> frame controller signals ------------------------------------
  logic        ctrl_start_req;
  logic        ctrl_soft_reset_req;
  logic        ctrl_abort_req;
  logic [7:0]  conf_thresh;
  logic [3:0]  backend_cfg;
  logic [11:0] fill_max_dist;

  // ---- datapath stream -----------------------------------------------------
  logic        dp_start;
  logic        dp_abort;
  logic        dp_busy;
  logic        dp_done;
  logic        dp_in_valid;
  logic        dp_in_ready;
  logic [15:0] dp_in_data;
  logic        dp_out_valid;
  logic        dp_out_ready;
  logic [63:0] dp_out_data;
  logic [7:0]  dp_err_flags;

  // ---- AXI frontend events -------------------------------------------------
  logic        in_beat_take;
  logic        out_beat_take;
  logic        axi_err_protocol;
  logic        axi_err_overflow;
  logic        axi_err_underflow;
  logic        axi_erri_valid;
  logic [3:0]  axi_erri_code;
  logic        axi_erri_wr;
  logic [31:0] axi_erri_addr;
  logic        flush_req_r;
  logic        flush_done_w;

  // ---- frame controller state ----------------------------------------------
  logic        frame_inflight_q;   // set at START, cleared when last R beat accepted
  logic        flush_pending_q;
  logic [19:0] in_count_q;
  logic [19:0] out_count_q;
  logic [31:0] err_info_q;

  // ---- frame controller combinational --------------------------------------
  logic        start_accept;
  logic        start_reject;
  logic        abort_active;
  logic        frame_active_any;
  logic        in_budget_ok;
  logic [19:0] out_budget_left;
  logic        axil_err_protocol_set;
  logic        axil_err_frame_abort_set;
  logic        axil_done_set;
  logic        axil_soft_reset_clear;
  logic        frame_complete_evt;

  assign start_accept = ctrl_start_req && !frame_inflight_q && !flush_pending_q;
  assign start_reject = ctrl_start_req && !start_accept;
  assign frame_active_any = frame_inflight_q || dp_busy;
  assign abort_active = ctrl_abort_req && frame_active_any && !flush_pending_q &&
                        !ctrl_soft_reset_req;
  assign in_budget_ok = (in_count_q < TOTAL_PIX_20);
  assign out_budget_left = frame_inflight_q ? (TOTAL_PIX_20 - out_count_q) : 20'd0;
  // Frame completion: the W*H-th (last) output beat is accepted on R.
  assign frame_complete_evt = frame_inflight_q && out_beat_take &&
                              ((out_count_q + 20'd1) >= TOTAL_PIX_20);

  assign axil_err_protocol_set    = axi_err_protocol | start_reject;
  assign axil_err_frame_abort_set = abort_active;
  assign axil_done_set            = frame_complete_evt && !ctrl_soft_reset_req &&
                                    !ctrl_abort_req && !flush_pending_q;
  assign axil_soft_reset_clear    = ctrl_soft_reset_req && !flush_pending_q;

  // --------------------------------------------------------------------------
  // Frame controller
  // --------------------------------------------------------------------------
  always_ff @(posedge aclk or negedge aresetn) begin
    if (!aresetn) begin
      frame_inflight_q  <= 1'b0;
      flush_pending_q   <= 1'b0;
      in_count_q        <= 20'd0;
      out_count_q       <= 20'd0;
      flush_req_r       <= 1'b0;
      dp_start          <= 1'b0;
      dp_abort          <= 1'b0;
      err_info_q        <= 32'h0;
    end else begin
      // pulses default low
      flush_req_r <= 1'b0;
      dp_start    <= 1'b0;
      dp_abort    <= 1'b0;

      if (flush_done_w) begin
        flush_pending_q <= 1'b0;
      end

      if ((ctrl_soft_reset_req || ctrl_abort_req) && !flush_pending_q) begin
        // Reset frame state and datapath immediately; the AXI frontend
        // finishes/terminates its in-flight burst and flushes its FIFOs.
        flush_pending_q  <= 1'b1;
        flush_req_r      <= 1'b1;
        dp_abort         <= 1'b1;
        frame_inflight_q <= 1'b0;
        in_count_q       <= 20'd0;
        out_count_q      <= 20'd0;
      end else begin
        if (start_accept) begin
          frame_inflight_q <= 1'b1;
          in_count_q       <= 20'd0;
          out_count_q      <= 20'd0;
          dp_start         <= 1'b1;
        end
        if (in_beat_take && frame_inflight_q) begin
          in_count_q <= in_count_q + 20'd1;
        end
        if (out_beat_take && frame_inflight_q) begin
          if ((out_count_q + 20'd1) >= TOTAL_PIX_20) begin
            out_count_q      <= TOTAL_PIX_20;
            frame_inflight_q <= 1'b0;
          end else begin
            out_count_q <= out_count_q + 20'd1;
          end
        end
      end

      // Most recent error info: {code[3:0], is_write, 3'b0, addr[23:0]}
      if (axi_erri_valid) begin
        err_info_q <= {axi_erri_code, axi_erri_wr, 3'b000, axi_erri_addr[23:0]};
      end else if (start_reject) begin
        err_info_q <= {EC_START_BUSY, 1'b1, 3'b000, 24'h00_0000};
      end
    end
  end

  // datapath error flags and the early datapath.done pulse are internal only:
  // DONE/BUSY of the CSR map are derived from the top frame state and the
  // final R-channel handshake (see frame_complete_evt above).
  /* verilator lint_off UNUSEDSIGNAL */
  logic unused_dp_err;
  assign unused_dp_err = &{1'b0, dp_err_flags, dp_done, axi_erri_addr[31:24]};
  /* verilator lint_on UNUSEDSIGNAL */

  // --------------------------------------------------------------------------
  // AXI4-Lite CSR slave
  // --------------------------------------------------------------------------
  sgm_axil_slave #(
    .IMG_WIDTH             (IMG_WIDTH),
    .IMG_HEIGHT            (IMG_HEIGHT),
    .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
    .SUB_FRAC_BITS         (SUB_FRAC_BITS),
    .AXI_DATA_WIDTH        (AXI_DATA_WIDTH),
    .AXI_ID_WIDTH          (AXI_ID_WIDTH),
    .AXIL_ADDR_WIDTH       (AXIL_ADDR_WIDTH),
    .CONF_THRESH_DEFAULT   (CONF_THRESH_DEFAULT)
  ) u_axil (
    .aclk                 (aclk),
    .aresetn              (aresetn),
    .s_axil_awaddr        (s_axil_awaddr),
    .s_axil_awprot        (s_axil_awprot),
    .s_axil_awvalid       (s_axil_awvalid),
    .s_axil_awready       (s_axil_awready),
    .s_axil_wdata         (s_axil_wdata),
    .s_axil_wstrb         (s_axil_wstrb),
    .s_axil_wvalid        (s_axil_wvalid),
    .s_axil_wready        (s_axil_wready),
    .s_axil_bresp         (s_axil_bresp),
    .s_axil_bvalid        (s_axil_bvalid),
    .s_axil_bready        (s_axil_bready),
    .s_axil_araddr        (s_axil_araddr),
    .s_axil_arprot        (s_axil_arprot),
    .s_axil_arvalid       (s_axil_arvalid),
    .s_axil_arready       (s_axil_arready),
    .s_axil_rdata         (s_axil_rdata),
    .s_axil_rresp         (s_axil_rresp),
    .s_axil_rvalid        (s_axil_rvalid),
    .s_axil_rready        (s_axil_rready),
    .ctrl_start           (ctrl_start_req),
    .ctrl_soft_reset      (ctrl_soft_reset_req),
    .ctrl_abort           (ctrl_abort_req),
    .conf_thresh          (conf_thresh),
    .backend_cfg          (backend_cfg),
    .fill_max_dist        (fill_max_dist),
    .status_busy          (frame_inflight_q),
    .done_set             (axil_done_set),
    .err_protocol_set     (axil_err_protocol_set),
    .err_overflow_set     (axi_err_overflow),
    .err_underflow_set    (axi_err_underflow),
    .err_frame_abort_set  (axil_err_frame_abort_set),
    .soft_reset_clear     (axil_soft_reset_clear),
    .err_info             (err_info_q)
  );

  // --------------------------------------------------------------------------
  // AXI4-Full data slave / frontend
  // --------------------------------------------------------------------------
  sgm_axi_slave #(
    .AXI_ADDR_WIDTH (AXI_ADDR_WIDTH),
    .AXI_DATA_WIDTH (AXI_DATA_WIDTH),
    .AXI_ID_WIDTH   (AXI_ID_WIDTH)
  ) u_axi (
    .aclk             (aclk),
    .aresetn          (aresetn),
    .s_axi_awid       (s_axi_awid),
    .s_axi_awaddr     (s_axi_awaddr),
    .s_axi_awlen      (s_axi_awlen),
    .s_axi_awsize     (s_axi_awsize),
    .s_axi_awburst    (s_axi_awburst),
    .s_axi_awlock     (s_axi_awlock),
    .s_axi_awcache    (s_axi_awcache),
    .s_axi_awprot     (s_axi_awprot),
    .s_axi_awqos      (s_axi_awqos),
    .s_axi_awregion   (s_axi_awregion),
    .s_axi_awvalid    (s_axi_awvalid),
    .s_axi_awready    (s_axi_awready),
    .s_axi_wdata      (s_axi_wdata),
    .s_axi_wstrb      (s_axi_wstrb),
    .s_axi_wlast      (s_axi_wlast),
    .s_axi_wvalid     (s_axi_wvalid),
    .s_axi_wready     (s_axi_wready),
    .s_axi_bid        (s_axi_bid),
    .s_axi_bresp      (s_axi_bresp),
    .s_axi_bvalid     (s_axi_bvalid),
    .s_axi_bready     (s_axi_bready),
    .s_axi_arid       (s_axi_arid),
    .s_axi_araddr     (s_axi_araddr),
    .s_axi_arlen      (s_axi_arlen),
    .s_axi_arsize     (s_axi_arsize),
    .s_axi_arburst    (s_axi_arburst),
    .s_axi_arlock     (s_axi_arlock),
    .s_axi_arcache    (s_axi_arcache),
    .s_axi_arprot     (s_axi_arprot),
    .s_axi_arqos      (s_axi_arqos),
    .s_axi_arregion   (s_axi_arregion),
    .s_axi_arvalid    (s_axi_arvalid),
    .s_axi_arready    (s_axi_arready),
    .s_axi_rid        (s_axi_rid),
    .s_axi_rdata      (s_axi_rdata),
    .s_axi_rresp      (s_axi_rresp),
    .s_axi_rlast      (s_axi_rlast),
    .s_axi_rvalid     (s_axi_rvalid),
    .s_axi_rready     (s_axi_rready),
    .in_valid         (dp_in_valid),
    .in_ready         (dp_in_ready),
    .in_data          (dp_in_data),
    .dp_out_valid     (dp_out_valid),
    .dp_out_ready     (dp_out_ready),
    .dp_out_data      (dp_out_data),
    .frame_open       (frame_inflight_q),
    .in_budget_ok     (in_budget_ok),
    .out_budget_left  (out_budget_left),
    .in_beat_take     (in_beat_take),
    .out_beat_take    (out_beat_take),
    .err_protocol     (axi_err_protocol),
    .err_overflow     (axi_err_overflow),
    .err_underflow    (axi_err_underflow),
    .erri_valid       (axi_erri_valid),
    .erri_code        (axi_erri_code),
    .erri_wr          (axi_erri_wr),
    .erri_addr        (axi_erri_addr),
    .flush_req        (flush_req_r),
    .flush_done       (flush_done_w)
  );

  // --------------------------------------------------------------------------
  // Algorithm datapath (valid/ready stream; see docs/INTERFACES.md section 2)
  // --------------------------------------------------------------------------
  sgm_datapath_dualclk #(
    .IMG_WIDTH             (IMG_WIDTH),
    .IMG_HEIGHT            (IMG_HEIGHT),
    .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
    .SGM_P1                (SGM_P1),
    .SGM_P2                (SGM_P2),
    .SGM_INVALID_COST      (SGM_INVALID_COST),
    .SUB_FRAC_BITS         (SUB_FRAC_BITS),
    .CONF_THRESH_DEFAULT   (CONF_THRESH_DEFAULT)
  ) u_datapath (
    .aclk           (aclk),
    .aresetn        (aresetn),
    .sgm_clk        (sgm_clk),
    .start          (dp_start),
    .abort          (dp_abort),
    .conf_thresh    (conf_thresh),
    .backend_cfg    (backend_cfg),
    .fill_max_dist  (fill_max_dist),
    .busy           (dp_busy),
    .in_valid       (dp_in_valid),
    .in_ready       (dp_in_ready),
    .in_data        (dp_in_data),
    .out_valid      (dp_out_valid),
    .out_ready      (dp_out_ready),
    .out_data       (dp_out_data),
    .done           (dp_done),
    .err_flags      (dp_err_flags)
  );
endmodule
