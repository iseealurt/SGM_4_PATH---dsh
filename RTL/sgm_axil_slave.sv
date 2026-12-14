// ============================================================================
// sgm_axil_slave.sv
// AXI4-Lite 32-bit CSR slave for the SGM accelerator.
//
// CSR map (byte offsets, 4-byte aligned, see docs/SPEC_backend_axi_sv.md 3.5):
//   0x00 CTRL            W1S  [0] START, [1] SOFT_RESET, [2] ABORT (self-clearing)
//   0x04 STATUS          R/W1C [0] BUSY (RO), [1] DONE, [2] ERR_PROTOCOL,
//                             [3] ERR_OVERFLOW, [4] ERR_UNDERFLOW, [5] ERR_FRAME_ABORT
//   0x08 CONF_THRESH     RW   [7:0], default CONF_THRESH_DEFAULT
//   0x0C BACKEND_CFG     RW   [3:0], default 0x3
//   0x10 FILL_MAX_DIST   RW   [11:0], default 0
//   0x14 FRAME_COUNT     RO   count of completed frames (32-bit wrap)
//   0x18 CAP0            RO   [15:0] IMG_WIDTH, [31:16] IMG_HEIGHT
//   0x1C CAP1            RO   [7:0] MAX_MATCH_DEPTH_WIDTH, [15:8] SUB_FRAC_BITS,
//                             [23:16] 0, [31:24] VERSION (0x01)
//   0x20 CAP2            RO   [7:0] AXI_DATA_WIDTH/8, [15:8] AXI_ID_WIDTH
//   0x24 ERR_INFO        RO   most recent AXI error info (registered in top)
//
// Rules:
//   - WSTRB is honored per byte for RW registers; CTRL/STATUS live in byte 0.
//   - AW and W may arrive in either order (independent capture registers) and
//     are committed together once both are present.
//   - Unaligned addresses and offsets outside 0x00..0x24 return SLVERR
//     (read data = 0, writes ignored).
//   - Writes to RO registers are ignored and return OKAY.
//   - Hardware set of STATUS bits dominates a simultaneous software W1C.
// ============================================================================
module sgm_axil_slave #(
  parameter int IMG_WIDTH             = 640,
  parameter int IMG_HEIGHT            = 480,
  parameter int MAX_MATCH_DEPTH_WIDTH = 5,
  parameter int SUB_FRAC_BITS         = 4,
  parameter int AXI_DATA_WIDTH        = 64,
  parameter int AXI_ID_WIDTH          = 4,
  parameter int AXIL_ADDR_WIDTH       = 8,
  parameter int CONF_THRESH_DEFAULT   = 8
) (
  input  logic                       aclk,
  input  logic                       aresetn,
  // AXI4-Lite slave interface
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
  input  logic                       s_axil_rready,
  // 1-cycle control pulses to the frame controller (top)
  output logic                       ctrl_start,
  output logic                       ctrl_soft_reset,
  output logic                       ctrl_abort,
  // configuration registers (stable during a frame; sampled at START)
  output logic [7:0]                 conf_thresh,
  output logic [3:0]                 backend_cfg,
  output logic [11:0]                fill_max_dist,
  // status inputs from the frame controller / AXI frontend (top)
  input  logic                       status_busy,
  input  logic                       done_set,
  input  logic                       err_protocol_set,
  input  logic                       err_overflow_set,
  input  logic                       err_underflow_set,
  input  logic                       err_frame_abort_set,
  input  logic                       soft_reset_clear,
  input  logic [31:0]                err_info
);
  // ---- CSR byte offsets ----------------------------------------------------
  localparam logic [7:0] CSR_CTRL          = 8'h00;
  localparam logic [7:0] CSR_STATUS        = 8'h04;
  localparam logic [7:0] CSR_CONF_THRESH   = 8'h08;
  localparam logic [7:0] CSR_BACKEND_CFG   = 8'h0C;
  localparam logic [7:0] CSR_FILL_MAX_DIST = 8'h10;
  localparam logic [7:0] CSR_FRAME_COUNT   = 8'h14;
  localparam logic [7:0] CSR_CAP0          = 8'h18;
  localparam logic [7:0] CSR_CAP1          = 8'h1C;
  localparam logic [7:0] CSR_CAP2          = 8'h20;
  localparam logic [7:0] CSR_ERR_INFO      = 8'h24;
  localparam logic [7:0] CSR_LAST_MAPPED   = 8'h24;

  localparam logic [1:0] RESP_OKAY   = 2'b00;
  localparam logic [1:0] RESP_SLVERR = 2'b10;

  localparam logic [15:0] CAP_WIDTH  = 16'(IMG_WIDTH);
  localparam logic [15:0] CAP_HEIGHT = 16'(IMG_HEIGHT);
  localparam logic [7:0]  CAP_DEPTH  = 8'(MAX_MATCH_DEPTH_WIDTH);
  localparam logic [7:0]  CAP_FRAC   = 8'(SUB_FRAC_BITS);
  localparam logic [7:0]  CAP_BYTES  = 8'(AXI_DATA_WIDTH / 8);
  localparam logic [7:0]  CAP_IDW    = 8'(AXI_ID_WIDTH);
  localparam logic [7:0]  VERSION    = 8'h01;

  // ---- internal state ------------------------------------------------------
  logic                       aw_held;
  logic                       w_held;
  logic [AXIL_ADDR_WIDTH-1:0] awaddr_q;
  logic [31:0]                wdata_q;
  logic [3:0]                 wstrb_q;
  logic [4:0]                 st;        // [0]DONE [1]PROTO [2]OVER [3]UNDER [4]ABORT
  logic [31:0]                frame_count;

  // ---- write channel -------------------------------------------------------
  logic                       aw_hs;
  logic                       w_hs;
  logic                       commit;
  logic [AXIL_ADDR_WIDTH-1:0] wr_addr;
  logic [31:0]                wr_data;
  logic [3:0]                 wr_strb;
  logic                       wr_addr_ok;
  logic [4:0]                 st_set;
  logic [4:0]                 st_w1c;
  logic [4:0]                 st_clr;

  assign s_axil_awready = !aw_held && !s_axil_bvalid;
  assign s_axil_wready  = !w_held && !s_axil_bvalid;
  assign aw_hs          = s_axil_awvalid && s_axil_awready;
  assign w_hs           = s_axil_wvalid && s_axil_wready;

  // select the incoming beat when the corresponding channel was not captured
  assign wr_addr = aw_held ? awaddr_q : s_axil_awaddr;
  assign wr_data = w_held  ? wdata_q  : s_axil_wdata;
  assign wr_strb = w_held  ? wstrb_q  : s_axil_wstrb;

  assign commit     = !s_axil_bvalid && (aw_held || aw_hs) && (w_held || w_hs);
  assign wr_addr_ok = (wr_addr[1:0] == 2'b00) &&
                      (wr_addr <= AXIL_ADDR_WIDTH'(CSR_LAST_MAPPED));

  assign st_set = {err_frame_abort_set, err_underflow_set, err_overflow_set,
                   err_protocol_set, done_set};
  assign st_w1c = (commit && wr_addr_ok && (wr_addr[7:0] == CSR_STATUS) && wr_strb[0])
                  ? wr_data[5:1] : 5'h00;
  assign st_clr = soft_reset_clear ? 5'h1F : st_w1c;

  // Unused AXI4-Lite protection bits / upper write data bits (ignored).
  /* verilator lint_off UNUSEDSIGNAL */
  logic unused_prot;
  assign unused_prot = ^{s_axil_awprot, s_axil_arprot, wr_data[31:12], wr_strb[3:2]};
  /* verilator lint_on UNUSEDSIGNAL */

  always_ff @(posedge aclk or negedge aresetn) begin
    if (!aresetn) begin
      aw_held        <= 1'b0;
      w_held         <= 1'b0;
      awaddr_q       <= '0;
      wdata_q        <= 32'h0;
      wstrb_q        <= 4'h0;
      s_axil_bvalid  <= 1'b0;
      s_axil_bresp   <= RESP_OKAY;
      ctrl_start     <= 1'b0;
      ctrl_soft_reset <= 1'b0;
      ctrl_abort     <= 1'b0;
      conf_thresh    <= 8'(CONF_THRESH_DEFAULT);
      backend_cfg    <= 4'h3;
      fill_max_dist  <= 12'h000;
      frame_count    <= 32'h0;
      st             <= 5'h00;
    end else begin
      // self-clearing control pulses
      ctrl_start      <= 1'b0;
      ctrl_soft_reset <= 1'b0;
      ctrl_abort      <= 1'b0;

      // B channel completion
      if (s_axil_bvalid && s_axil_bready) begin
        s_axil_bvalid <= 1'b0;
      end

      if (commit) begin
        aw_held       <= 1'b0;
        w_held        <= 1'b0;
        s_axil_bvalid <= 1'b1;
        s_axil_bresp  <= wr_addr_ok ? RESP_OKAY : RESP_SLVERR;
        if (wr_addr_ok) begin
          case (wr_addr[7:0])
            CSR_CTRL: begin
              if (wr_strb[0]) begin
                // W1S, priority: SOFT_RESET > ABORT > START
                if (wr_data[1])      ctrl_soft_reset <= 1'b1;
                else if (wr_data[2]) ctrl_abort      <= 1'b1;
                else if (wr_data[0]) ctrl_start      <= 1'b1;
              end
            end
            CSR_STATUS: begin
              // W1C handled through st_w1c below
            end
            CSR_CONF_THRESH: begin
              if (wr_strb[0]) conf_thresh <= wr_data[7:0];
            end
            CSR_BACKEND_CFG: begin
              if (wr_strb[0]) backend_cfg <= wr_data[3:0];
            end
            CSR_FILL_MAX_DIST: begin
              if (wr_strb[0]) fill_max_dist[7:0]  <= wr_data[7:0];
              if (wr_strb[1]) fill_max_dist[11:8] <= wr_data[11:8];
            end
            default: begin
              // RO registers (FRAME_COUNT/CAP0/CAP1/CAP2/ERR_INFO): ignore
            end
          endcase
        end
      end else begin
        if (aw_hs) begin
          aw_held  <= 1'b1;
          awaddr_q <= s_axil_awaddr;
        end
        if (w_hs) begin
          w_held  <= 1'b1;
          wdata_q <= s_axil_wdata;
          wstrb_q <= s_axil_wstrb;
        end
      end

      // STATUS sticky bits: hardware set dominates W1C / soft-reset clear
      st <= (st & ~st_clr) | st_set;

      // FRAME_COUNT increments on every completed frame (done pulse)
      if (done_set) begin
        frame_count <= frame_count + 32'd1;
      end
    end
  end

  // ---- read channel --------------------------------------------------------
  logic        ar_hs;
  logic        ar_addr_ok;

  assign s_axil_arready = !s_axil_rvalid;
  assign ar_hs          = s_axil_arvalid && s_axil_arready;
  assign ar_addr_ok     = (s_axil_araddr[1:0] == 2'b00) &&
                          (s_axil_araddr <= AXIL_ADDR_WIDTH'(CSR_LAST_MAPPED));

  always_ff @(posedge aclk or negedge aresetn) begin
    if (!aresetn) begin
      s_axil_rvalid <= 1'b0;
      s_axil_rdata  <= 32'h0;
      s_axil_rresp  <= RESP_OKAY;
    end else begin
      if (s_axil_rvalid && s_axil_rready) begin
        s_axil_rvalid <= 1'b0;
      end
      if (ar_hs) begin
        s_axil_rvalid <= 1'b1;
        if (!ar_addr_ok) begin
          s_axil_rdata <= 32'h0;
          s_axil_rresp <= RESP_SLVERR;
        end else begin
          s_axil_rresp <= RESP_OKAY;
          case (s_axil_araddr[7:0])
            CSR_CTRL:          s_axil_rdata <= 32'h0;
            CSR_STATUS:        s_axil_rdata <= {26'b0, st[4], st[3], st[2], st[1],
                                                st[0], status_busy};
            CSR_CONF_THRESH:   s_axil_rdata <= {24'b0, conf_thresh};
            CSR_BACKEND_CFG:   s_axil_rdata <= {28'b0, backend_cfg};
            CSR_FILL_MAX_DIST: s_axil_rdata <= {20'b0, fill_max_dist};
            CSR_FRAME_COUNT:   s_axil_rdata <= frame_count;
            CSR_CAP0:          s_axil_rdata <= {CAP_HEIGHT, CAP_WIDTH};
            CSR_CAP1:          s_axil_rdata <= {VERSION, 8'h00, CAP_FRAC, CAP_DEPTH};
            CSR_CAP2:          s_axil_rdata <= {16'h0000, CAP_IDW, CAP_BYTES};
            CSR_ERR_INFO:      s_axil_rdata <= err_info;
            default:           s_axil_rdata <= 32'h0;
          endcase
        end
      end
    end
  end
endmodule
