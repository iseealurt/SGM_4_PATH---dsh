// ============================================================================
// sgm_axi_slave.sv
// AXI4-Full 64-bit data slave for the SGM accelerator.
//
// Address windows (docs/SPEC_backend_axi_sv.md 3.2):
//   INPUT  (write only) 0x0100_0000 .. 0x01FF_FFFF
//   OUTPUT (read only)  0x0200_0000 .. 0x02FF_FFFF
// The offsets inside a window are ignored: every legal beat of a burst is
// streamed in order (one 64-bit beat = one pixel, only [15:0] is used on the
// input side; outputs are passed through unchanged).
//
// Legality: INCR, SIZE=3 (8 bytes), 8-byte aligned address, LEN 0..255,
// LOCK=0, WSTRB all ones, and the whole burst must stay inside its window.
// Violations return SLVERR for the burst (one B response per write burst,
// ARLEN+1 R beats for reads; RLAST on the last beat, BID/RID echo the ID).
//
// Buffering / backpressure:
//   - W frontend FIFO  : 256 x {wlast, wstrb[7:0], wdata[15:0]}  (W-before-AW)
//   - input pixel FIFO : 256 x 16-bit  {right,left} to the datapath
//   - output FIFO      : 128 x 64-bit  from the datapath
//   - Only one write burst and one read burst are in flight at a time;
//     AWREADY/ARREADY apply backpressure until the previous one finishes.
//
// Error handling:
//   - The write engine always consumes W beats up to WLAST (even for illegal
//     AWs or error bursts) before returning B, so the W stream stays aligned.
//   - Once a beat of a burst is illegal the rest of that burst is discarded
//     (beats accepted before the error remain in the input FIFO).
//   - Frame-level checks (started? input budget? output budget?) come from the
//     frame controller in sgm_top via frame_open/in_budget_ok/out_budget_left.
//
// Flush (abort / soft reset):
//   top pulses flush_req. Any in-flight write burst is finished with SLVERR
//   (remaining W beats drained to WLAST), any in-flight read burst finishes
//   with RLAST (remaining beats become SLVERR), then input/output FIFOs are
//   cleared and flush_done pulses. The W frontend FIFO is intentionally kept
//   so W-before-AW bursts that straddle a reset never lose beats/deadlock.
// ============================================================================
module sgm_axi_slave #(
  parameter int AXI_ADDR_WIDTH  = 32,
  parameter int AXI_DATA_WIDTH  = 64,
  parameter int AXI_ID_WIDTH    = 4,
  parameter int W_FIFO_DEPTH    = 256,
  parameter int IN_FIFO_DEPTH   = 256,
  parameter int OUT_FIFO_DEPTH  = 128
) (
  input  logic                      aclk,
  input  logic                      aresetn,
  // AXI4-Full AW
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
  // AXI4-Full W
  input  logic [AXI_DATA_WIDTH-1:0] s_axi_wdata,
  input  logic [7:0]                s_axi_wstrb,
  input  logic                      s_axi_wlast,
  input  logic                      s_axi_wvalid,
  output logic                      s_axi_wready,
  // AXI4-Full B
  output logic [AXI_ID_WIDTH-1:0]   s_axi_bid,
  output logic [1:0]                s_axi_bresp,
  output logic                      s_axi_bvalid,
  input  logic                      s_axi_bready,
  // AXI4-Full AR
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
  // AXI4-Full R
  output logic [AXI_ID_WIDTH-1:0]   s_axi_rid,
  output logic [AXI_DATA_WIDTH-1:0] s_axi_rdata,
  output logic [1:0]                s_axi_rresp,
  output logic                      s_axi_rlast,
  output logic                      s_axi_rvalid,
  input  logic                      s_axi_rready,
  // datapath stream
  output logic        in_valid,
  input  logic        in_ready,
  output logic [15:0] in_data,
  input  logic        dp_out_valid,
  output logic        dp_out_ready,
  input  logic [63:0] dp_out_data,
  // frame controller interface from top
  input  logic        frame_open,       // armed/busy: INPUT writes allowed
  input  logic        in_budget_ok,     // accepted inputs < W*H
  input  logic [19:0] out_budget_left,  // readable output beats left (0 = none)
  // events to top
  output logic        in_beat_take,     // input pixel pushed into input FIFO
  output logic        out_beat_take,    // OKAY output beat accepted on R
  output logic        err_protocol,
  output logic        err_overflow,
  output logic        err_underflow,
  output logic        erri_valid,
  output logic [3:0]  erri_code,
  output logic        erri_wr,
  output logic [31:0] erri_addr,
  // flush handshake between top and this frontend
  input  logic        flush_req,        // 1-cycle pulse from top
  output logic        flush_done        // 1-cycle pulse to top
);
  // ---- constants -----------------------------------------------------------
  localparam logic [31:0] INPUT_BASE  = 32'h0100_0000;
  localparam logic [31:0] INPUT_END   = 32'h0200_0000;  // exclusive
  localparam logic [31:0] OUTPUT_BASE = 32'h0200_0000;
  localparam logic [31:0] OUTPUT_END  = 32'h0300_0000;  // exclusive

  localparam logic [1:0] RESP_OKAY   = 2'b00;
  localparam logic [1:0] RESP_SLVERR = 2'b10;
  localparam logic [1:0] BURST_INCR  = 2'b01;

  localparam logic [1:0] WR_IDLE  = 2'd0;
  localparam logic [1:0] WR_DATA  = 2'd1;
  localparam logic [1:0] WR_DRAIN = 2'd2;

  // ERR_INFO error codes (also read back through CSR 0x24)
  localparam logic [3:0] EC_UNMAPPED  = 4'h1;
  localparam logic [3:0] EC_DIRECTION = 4'h2;
  localparam logic [3:0] EC_CTRL      = 4'h3;  // size / burst / lock / alignment
  localparam logic [3:0] EC_SPAN      = 4'h4;  // crosses window boundary
  localparam logic [3:0] EC_WSTRB     = 4'h5;
  localparam logic [3:0] EC_WLAST     = 4'h6;  // WLAST/WLEN mismatch
  localparam logic [3:0] EC_NOT_ARMED = 4'h7;  // write before START
  localparam logic [3:0] EC_OVERFLOW  = 4'h8;
  localparam logic [3:0] EC_UNDERFLOW = 4'h9;

  // ---- flush control -------------------------------------------------------
  logic flush_active;
  logic flush_block;
  logic flush_exec;
  logic wr_clean;
  logic rd_clean;

  assign flush_block = flush_active || flush_req;

  // unused AXI attribute / upper WDATA bits
  /* verilator lint_off UNUSEDSIGNAL */
  logic unused_axi;
  assign unused_axi = &{1'b0, s_axi_awcache, s_axi_awprot, s_axi_awqos, s_axi_awregion,
                        s_axi_arcache, s_axi_arprot, s_axi_arqos, s_axi_arregion,
                        s_axi_wdata[AXI_DATA_WIDTH-1:16],
                        w_fifo_count, in_fifo_count, out_fifo_count};
  /* verilator lint_on UNUSEDSIGNAL */

  // ==========================================================================
  // Write frontend: W FIFO + write burst engine
  // ==========================================================================
  localparam int W_FIFO_W = 25;  // {wlast, wstrb[7:0], wdata[15:0]}
  logic                   w_full;
  logic                   w_empty;
  logic [W_FIFO_W-1:0]    w_dout;
  logic [$clog2(W_FIFO_DEPTH):0] w_fifo_count;
  logic                   w_pop;
  logic                   w_wlast;
  logic [7:0]             w_wstrb;
  logic [15:0]            w_wdata;

  assign s_axi_wready = !w_full;
  assign w_wlast      = w_dout[24];
  assign w_wstrb      = w_dout[23:16];
  assign w_wdata      = w_dout[15:0];

  sgm_fifo_axi #(
    .WIDTH (W_FIFO_W),
    .DEPTH (W_FIFO_DEPTH)
  ) u_w_fifo (
    .clk   (aclk),
    .rst_n (aresetn),
    .clear (1'b0),
    .push  (s_axi_wvalid && s_axi_wready),
    .din   ({s_axi_wlast, s_axi_wstrb, s_axi_wdata[15:0]}),
    .full  (w_full),
    .pop   (w_pop),
    .dout  (w_dout),
    .empty (w_empty),
    .count (w_fifo_count)
  );

  // ---- AW decode -----------------------------------------------------------
  logic [31:0] aw_addr;
  logic [32:0] aw_len_p1;
  logic [32:0] aw_bytes;
  logic [32:0] aw_end;
  logic        aw_in_input;
  logic        aw_in_output;
  logic        aw_align_ok;
  logic        aw_ctl_ok;
  logic        aw_span_ok;
  logic        aw_legal;
  logic [3:0]  aw_err_code;
  logic        aw_take;

  assign aw_addr     = 32'(s_axi_awaddr);
  assign aw_len_p1   = {25'b0, s_axi_awlen} + 33'd1;
  assign aw_bytes    = aw_len_p1 << 3;
  assign aw_end      = {1'b0, aw_addr} + aw_bytes;
  assign aw_in_input = (aw_addr >= INPUT_BASE) && (aw_addr < INPUT_END);
  assign aw_in_output = (aw_addr >= OUTPUT_BASE) && (aw_addr < OUTPUT_END);
  assign aw_align_ok = (aw_addr[2:0] == 3'b000);
  assign aw_ctl_ok   = (s_axi_awsize == 3'd3) && (s_axi_awburst == BURST_INCR) &&
                       !s_axi_awlock;
  assign aw_span_ok  = (aw_end <= {1'b0, INPUT_END});
  assign aw_legal    = aw_in_input && aw_align_ok && aw_ctl_ok && aw_span_ok;

  always_comb begin
    if (aw_in_input) begin
      if (!aw_align_ok || !aw_ctl_ok) aw_err_code = EC_CTRL;
      else if (!aw_span_ok)           aw_err_code = EC_SPAN;
      else                            aw_err_code = 4'h0;
    end else if (aw_in_output) begin
      aw_err_code = EC_DIRECTION;
    end else begin
      aw_err_code = EC_UNMAPPED;
    end
  end

  // ---- write engine state --------------------------------------------------
  logic [1:0]  wr_state_q, wr_state_d;
  logic [AXI_ID_WIDTH-1:0] wr_id_q, wr_id_d;
  logic [7:0]  wr_len_q, wr_len_d;
  logic [7:0]  wr_beat_q, wr_beat_d;
  logic        wr_err_q, wr_err_d;
  logic [31:0] wr_addr_q, wr_addr_d;
  logic        bvalid_d;
  logic [AXI_ID_WIDTH-1:0] bid_d;
  logic [1:0]  bresp_d;
  logic        in_push;
  logic        in_full;
  logic        in_empty;
  logic [15:0] in_dout;
  logic [$clog2(IN_FIFO_DEPTH):0] in_fifo_count;

  logic        wr_ev_protocol_c, wr_ev_overflow_c, wr_ev_valid_c;
  logic [3:0]  wr_ev_code_c;
  logic [31:0] wr_ev_addr_c;

  assign s_axi_awready = !flush_block && (wr_state_q == WR_IDLE) && !s_axi_bvalid;
  assign aw_take       = s_axi_awvalid && s_axi_awready;

  always_comb begin
    wr_state_d       = wr_state_q;
    wr_id_d          = wr_id_q;
    wr_len_d         = wr_len_q;
    wr_beat_d        = wr_beat_q;
    wr_err_d         = wr_err_q;
    wr_addr_d        = wr_addr_q;
    bvalid_d         = s_axi_bvalid;
    bid_d            = s_axi_bid;
    bresp_d          = s_axi_bresp;
    w_pop            = 1'b0;
    in_push          = 1'b0;
    wr_ev_protocol_c = 1'b0;
    wr_ev_overflow_c = 1'b0;
    wr_ev_valid_c    = 1'b0;
    wr_ev_code_c     = 4'h0;
    wr_ev_addr_c     = 32'h0;

    // B channel completion
    if (s_axi_bvalid && s_axi_bready) begin
      bvalid_d = 1'b0;
    end

    // AW acceptance
    if (aw_take) begin
      wr_id_d   = s_axi_awid;
      wr_len_d  = s_axi_awlen;
      wr_beat_d = 8'd0;
      wr_err_d  = 1'b0;
      wr_addr_d = aw_addr;
      if (aw_legal) begin
        wr_state_d = WR_DATA;
      end else begin
        wr_state_d       = WR_DRAIN;
        wr_ev_valid_c    = 1'b1;
        wr_ev_protocol_c = 1'b1;
        wr_ev_code_c     = aw_err_code;
        wr_ev_addr_c     = aw_addr;
      end
    end

    // Data beat processing
    if (wr_state_q == WR_DATA) begin
      if (!w_empty) begin
        if (wr_err_q || flush_block) begin
          // Burst already failed or is being terminated by abort/soft-reset:
          // discard remaining beats up to and including WLAST, then SLVERR.
          w_pop    = 1'b1;
          wr_err_d = 1'b1;
          if (w_wlast) begin
            bvalid_d   = 1'b1;
            bid_d      = wr_id_q;
            bresp_d    = RESP_SLVERR;
            wr_state_d = WR_IDLE;
          end
        end else if (!frame_open) begin
          w_pop            = 1'b1;
          wr_err_d         = 1'b1;
          wr_ev_valid_c    = 1'b1;
          wr_ev_protocol_c = 1'b1;
          wr_ev_code_c     = EC_NOT_ARMED;
          wr_ev_addr_c     = wr_addr_q;
          if (w_wlast) begin
            bvalid_d   = 1'b1;
            bid_d      = wr_id_q;
            bresp_d    = RESP_SLVERR;
            wr_state_d = WR_IDLE;
          end else begin
            wr_beat_d = wr_beat_q + 8'd1;
          end
        end else if (!in_budget_ok) begin
          w_pop            = 1'b1;
          wr_err_d         = 1'b1;
          wr_ev_valid_c    = 1'b1;
          wr_ev_overflow_c = 1'b1;
          wr_ev_code_c     = EC_OVERFLOW;
          wr_ev_addr_c     = wr_addr_q;
          if (w_wlast) begin
            bvalid_d   = 1'b1;
            bid_d      = wr_id_q;
            bresp_d    = RESP_SLVERR;
            wr_state_d = WR_IDLE;
          end else begin
            wr_beat_d = wr_beat_q + 8'd1;
          end
        end else if (w_wstrb != 8'hFF) begin
          w_pop            = 1'b1;
          wr_err_d         = 1'b1;
          wr_ev_valid_c    = 1'b1;
          wr_ev_protocol_c = 1'b1;
          wr_ev_code_c     = EC_WSTRB;
          wr_ev_addr_c     = wr_addr_q;
          if (w_wlast) begin
            bvalid_d   = 1'b1;
            bid_d      = wr_id_q;
            bresp_d    = RESP_SLVERR;
            wr_state_d = WR_IDLE;
          end else begin
            wr_beat_d = wr_beat_q + 8'd1;
          end
        end else if (w_wlast != (wr_beat_q == wr_len_q)) begin
          w_pop            = 1'b1;
          wr_err_d         = 1'b1;
          wr_ev_valid_c    = 1'b1;
          wr_ev_protocol_c = 1'b1;
          wr_ev_code_c     = EC_WLAST;
          wr_ev_addr_c     = wr_addr_q;
          if (w_wlast) begin
            bvalid_d   = 1'b1;
            bid_d      = wr_id_q;
            bresp_d    = RESP_SLVERR;
            wr_state_d = WR_IDLE;
          end else begin
            // WLAST missing at the expected final beat: drain the rest of
            // the burst until WLAST, then respond SLVERR.
            wr_beat_d = wr_beat_q + 8'd1;
          end
        end else if (!in_full) begin
          // Legal beat: stream the pixel into the input FIFO.
          w_pop   = 1'b1;
          in_push = 1'b1;
          if (w_wlast) begin
            bvalid_d   = 1'b1;
            bid_d      = wr_id_q;
            bresp_d    = RESP_OKAY;
            wr_state_d = WR_IDLE;
          end else begin
            wr_beat_d = wr_beat_q + 8'd1;
          end
        end
        // else: input FIFO full -> stall (no W pop, WREADY will drop when
        // the W FIFO fills, backpressuring the master).
      end
    end else if (wr_state_q == WR_DRAIN) begin
      // Illegal AW: consume the burst's W beats until WLAST, then SLVERR.
      if (!w_empty) begin
        w_pop = 1'b1;
        if (w_wlast) begin
          bvalid_d   = 1'b1;
          bid_d      = wr_id_q;
          bresp_d    = RESP_SLVERR;
          wr_state_d = WR_IDLE;
        end
      end
    end
  end

  logic                 wr_ev_protocol_q, wr_ev_overflow_q, wr_ev_valid_q;
  logic [3:0]           wr_ev_code_q;
  logic [31:0]          wr_ev_addr_q;

  always_ff @(posedge aclk or negedge aresetn) begin
    if (!aresetn) begin
      wr_state_q        <= WR_IDLE;
      wr_id_q           <= '0;
      wr_len_q          <= 8'h00;
      wr_beat_q         <= 8'h00;
      wr_err_q          <= 1'b0;
      wr_addr_q         <= 32'h0;
      s_axi_bvalid      <= 1'b0;
      s_axi_bid         <= '0;
      s_axi_bresp       <= RESP_OKAY;
      wr_ev_protocol_q  <= 1'b0;
      wr_ev_overflow_q  <= 1'b0;
      wr_ev_valid_q     <= 1'b0;
      wr_ev_code_q      <= 4'h0;
      wr_ev_addr_q      <= 32'h0;
    end else begin
      wr_state_q <= wr_state_d;
      wr_id_q    <= wr_id_d;
      wr_len_q   <= wr_len_d;
      wr_beat_q  <= wr_beat_d;
      wr_err_q   <= wr_err_d;
      wr_addr_q  <= wr_addr_d;
      s_axi_bvalid <= bvalid_d;
      s_axi_bid    <= bid_d;
      s_axi_bresp  <= bresp_d;
      wr_ev_protocol_q <= wr_ev_protocol_c;
      wr_ev_overflow_q <= wr_ev_overflow_c;
      wr_ev_valid_q    <= wr_ev_valid_c;
      wr_ev_code_q     <= wr_ev_code_c;
      wr_ev_addr_q     <= wr_ev_addr_c;
    end
  end

  // ==========================================================================
  // Input pixel FIFO (to datapath)
  // ==========================================================================
  logic in_pop;

  assign in_valid     = !in_empty && !flush_block;
  assign in_data      = in_dout;
  assign in_pop       = in_ready && in_valid;
  assign in_beat_take = in_push;

  sgm_fifo_axi #(
    .WIDTH (16),
    .DEPTH (IN_FIFO_DEPTH)
  ) u_in_fifo (
    .clk   (aclk),
    .rst_n (aresetn),
    .clear (flush_exec),
    .push  (in_push),
    .din   (w_wdata),
    .full  (in_full),
    .pop   (in_pop),
    .dout  (in_dout),
    .empty (in_empty),
    .count (in_fifo_count)
  );

  // ==========================================================================
  // Output FIFO (from datapath)
  // ==========================================================================
  logic        out_full;
  logic        out_empty;
  logic [63:0] out_dout;
  logic        out_push;
  logic        out_pop;
  logic [$clog2(OUT_FIFO_DEPTH):0] out_fifo_count;

  assign dp_out_ready = !out_full && !flush_block;
  assign out_push     = dp_out_valid && dp_out_ready;

  sgm_fifo_axi #(
    .WIDTH (64),
    .DEPTH (OUT_FIFO_DEPTH)
  ) u_out_fifo (
    .clk   (aclk),
    .rst_n (aresetn),
    .clear (flush_exec),
    .push  (out_push),
    .din   (dp_out_data),
    .full  (out_full),
    .pop   (out_pop),
    .dout  (out_dout),
    .empty (out_empty),
    .count (out_fifo_count)
  );

  // ==========================================================================
  // Read frontend: AR decode + R beat generation
  // ==========================================================================
  logic [31:0] ar_addr;
  logic [32:0] ar_len_p1;
  logic [32:0] ar_bytes;
  logic [32:0] ar_end;
  logic        ar_in_input;
  logic        ar_in_output;
  logic        ar_align_ok;
  logic        ar_ctl_ok;
  logic        ar_span_ok;
  logic        ar_legal;
  logic [3:0]  ar_err_code;
  logic [7:0]  ar_total_8;
  logic [8:0]  ar_total;
  logic [19:0] ar_total_20;
  logic [8:0]  ar_legal_beats;
  logic [8:0]  ar_data_beats;
  logic        ar_underflow_evt;
  logic        ar_protocol_evt;
  logic        ar_take;

  assign ar_addr      = 32'(s_axi_araddr);
  assign ar_len_p1    = {25'b0, s_axi_arlen} + 33'd1;
  assign ar_bytes     = ar_len_p1 << 3;
  assign ar_end       = {1'b0, ar_addr} + ar_bytes;
  assign ar_in_input  = (ar_addr >= INPUT_BASE) && (ar_addr < INPUT_END);
  assign ar_in_output = (ar_addr >= OUTPUT_BASE) && (ar_addr < OUTPUT_END);
  assign ar_align_ok  = (ar_addr[2:0] == 3'b000);
  assign ar_ctl_ok    = (s_axi_arsize == 3'd3) && (s_axi_arburst == BURST_INCR) &&
                        !s_axi_arlock;
  assign ar_span_ok   = (ar_end <= {1'b0, OUTPUT_END});
  assign ar_legal     = ar_in_output && ar_align_ok && ar_ctl_ok && ar_span_ok;

  always_comb begin
    if (ar_in_output) begin
      if (!ar_align_ok || !ar_ctl_ok) ar_err_code = EC_CTRL;
      else if (!ar_span_ok)           ar_err_code = EC_SPAN;
      else                            ar_err_code = 4'h0;
    end else if (ar_in_input) begin
      ar_err_code = EC_DIRECTION;
    end else begin
      ar_err_code = EC_UNMAPPED;
    end
  end

  assign ar_total_8   = s_axi_arlen;
  assign ar_total     = {1'b0, ar_total_8} + 9'd1;   // 1..256 beats
  assign ar_total_20  = {11'b0, ar_total};
  assign ar_legal_beats = (out_budget_left >= ar_total_20) ? ar_total
                                                           : out_budget_left[8:0];
  assign ar_data_beats  = ar_legal ? ar_legal_beats : 9'd0;
  assign ar_underflow_evt = ar_legal && (ar_legal_beats != ar_total);
  assign ar_protocol_evt  = !ar_legal;

  // read engine state
  logic [8:0]  rd_pending_q;
  logic [8:0]  rd_data_q;
  logic [AXI_ID_WIDTH-1:0] rd_id_q;
  logic        rd_busy;
  logic        r_accept;
  logic        r_can_load;
  logic        load_window;
  logic        r_load_err;
  logic        r_load_data;

  assign rd_busy        = (rd_pending_q != 9'd0) || s_axi_rvalid;
  assign s_axi_arready  = !rd_busy && !flush_block;
  assign ar_take        = s_axi_arvalid && s_axi_arready;
  assign r_accept       = s_axi_rvalid && s_axi_rready;
  assign r_can_load     = !s_axi_rvalid || r_accept;
  assign load_window    = r_can_load && !ar_take && (rd_pending_q != 9'd0);
  assign r_load_err     = load_window && (flush_block || (rd_data_q == 9'd0));
  assign r_load_data    = load_window && !flush_block && (rd_data_q != 9'd0) &&
                          !out_empty;
  assign out_pop        = r_load_data;
  assign out_beat_take  = r_accept && (s_axi_rresp == RESP_OKAY);

  logic        rd_ev_protocol_q, rd_ev_underflow_q, rd_ev_valid_q;
  logic [3:0]  rd_ev_code_q;
  logic [31:0] rd_ev_addr_q;

  always_ff @(posedge aclk or negedge aresetn) begin
    if (!aresetn) begin
      rd_pending_q     <= 9'd0;
      rd_data_q        <= 9'd0;
      rd_id_q          <= '0;
      s_axi_rvalid     <= 1'b0;
      s_axi_rdata      <= '0;
      s_axi_rresp      <= RESP_OKAY;
      s_axi_rlast      <= 1'b0;
      s_axi_rid        <= '0;
      rd_ev_protocol_q <= 1'b0;
      rd_ev_underflow_q <= 1'b0;
      rd_ev_valid_q    <= 1'b0;
      rd_ev_code_q     <= 4'h0;
      rd_ev_addr_q     <= 32'h0;
    end else begin
      rd_ev_protocol_q  <= 1'b0;
      rd_ev_underflow_q <= 1'b0;
      rd_ev_valid_q     <= 1'b0;

      if (r_accept) begin
        s_axi_rvalid <= 1'b0;
      end

      if (ar_take) begin
        rd_id_q      <= s_axi_arid;
        rd_pending_q <= ar_total;
        rd_data_q    <= ar_data_beats;
        if (ar_protocol_evt) begin
          rd_ev_protocol_q <= 1'b1;
          rd_ev_valid_q    <= 1'b1;
          rd_ev_code_q     <= ar_err_code;
          rd_ev_addr_q     <= ar_addr;
        end
        if (ar_underflow_evt) begin
          rd_ev_underflow_q <= 1'b1;
          rd_ev_valid_q     <= 1'b1;
          rd_ev_code_q      <= EC_UNDERFLOW;
          rd_ev_addr_q      <= ar_addr;
        end
      end else if (r_load_data) begin
        s_axi_rvalid <= 1'b1;
        s_axi_rdata  <= out_dout;
        s_axi_rresp  <= RESP_OKAY;
        s_axi_rlast  <= (rd_pending_q == 9'd1);
        s_axi_rid    <= rd_id_q;
        rd_pending_q <= rd_pending_q - 9'd1;
        rd_data_q    <= rd_data_q - 9'd1;
      end else if (r_load_err) begin
        s_axi_rvalid <= 1'b1;
        s_axi_rdata  <= 64'h0;
        s_axi_rresp  <= RESP_SLVERR;
        s_axi_rlast  <= (rd_pending_q == 9'd1);
        s_axi_rid    <= rd_id_q;
        rd_pending_q <= rd_pending_q - 9'd1;
        rd_data_q    <= 9'd0;
      end
    end
  end

  // ==========================================================================
  // Flush handshake (abort / soft reset)
  // ==========================================================================
  assign wr_clean   = (wr_state_q == WR_IDLE) && !s_axi_bvalid;
  assign rd_clean   = !rd_busy;
  assign flush_exec = flush_active && wr_clean && rd_clean;

  always_ff @(posedge aclk or negedge aresetn) begin
    if (!aresetn) begin
      flush_active <= 1'b0;
      flush_done   <= 1'b0;
    end else begin
      flush_done <= 1'b0;
      if (flush_req && !flush_active) begin
        flush_active <= 1'b1;
      end
      if (flush_exec) begin
        flush_active <= 1'b0;
        flush_done   <= 1'b1;
      end
    end
  end

  // ==========================================================================
  // Event outputs
  // ==========================================================================
  assign err_protocol  = wr_ev_protocol_q | rd_ev_protocol_q;
  assign err_overflow  = wr_ev_overflow_q;
  assign err_underflow = rd_ev_underflow_q;
  assign erri_valid    = wr_ev_valid_q | rd_ev_valid_q;
  assign erri_code     = rd_ev_valid_q ? rd_ev_code_q : wr_ev_code_q;
  assign erri_wr       = rd_ev_valid_q ? 1'b0 : 1'b1;
  assign erri_addr     = rd_ev_valid_q ? rd_ev_addr_q : wr_ev_addr_q;
endmodule
