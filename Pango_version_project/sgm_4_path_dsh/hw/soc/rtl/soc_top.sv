// PG2L200H (盘古200K MINI) SoC platform top — first integrated version.
//
// Integrated and build-verified in this stage:
//   * HMIC_S v1.16a Standard AXI4 DDR3 (256-bit user data, 30-bit byte addr,
//     125 MHz core_clk) with the board DDR3 pins;
//   * generated PLLs: 125 -> 100 MHz (SGM AXI-Lite aclk) / 62.5 MHz (sgm_clk)
//     and 27 -> 148.5 MHz / 742.5 MHz (display pixel/serial, reserved for the
//     display subsystem which is added in a later stage);
//   * frozen D=64 four-path sgm_axil_top deployment core (AXI-Lite stream);
//   * verilog-axi axi_interconnect as a real two-master AXI4 fabric:
//       master 0 = DDR zero-fill/bring-up init master (CORR_L/R gray + masks)
//       master 1 = SGM input DMA (reads CORR_L/R gray from DDR, packs pixels);
//   * SGM AXI-Lite stream bridge + input/output async FIFOs + output sink.
//
// Camera (DVP/SCCB), rectification engine, pseudo-colour DDR writer, HDMI
// TMDS display, UART command shell and Flash loader are NOT yet in this top;
// this top is the minimum static SoC platform, not the finished product.
module soc_top (
    input  wire        ref_clk_p,
    input  wire        ref_clk_n,
    input  wire        free_clk,
    input  wire        rst_board,
    input  wire        uart_rxd,
    output wire        uart_txd,
    output wire [3:0]  led,

    // HDMI 1080p60 direct TMDS output (GTP_OSERDES + GTP_OUTBUFDS, pins per PG2L200H reference FDC)
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_data_p,
    output wire [2:0]  tmds_data_n,

    // J26 dual camera interface (DVP 8-bit + SCCB + sensor reset)
    // pin/electric constraints: constraints/camera_j26_pg2l200h.fdc (2nd FDC in the project)
    input  wire [7:0]  cmr_1_din,
    input  wire        cmr_1_href,
    input  wire        cmr_1_vref,
    input  wire        cmr_1_pclk,
    output wire        cmr_1_rst,
    output wire        cmr_1_i2c_scl,
    inout  wire        cmr_1_i2c_sda,
    input  wire [7:0]  cmr_2_din,
    input  wire        cmr_2_href,
    input  wire        cmr_2_vref,
    input  wire        cmr_2_pclk,
    output wire        cmr_2_rst,
    output wire        cmr_2_i2c_scl,
    inout  wire        cmr_2_i2c_sda,

    output wire        mem_cs_n,
    output wire        mem_rst_n,
    output wire        mem_ck,
    output wire        mem_ck_n,
    output wire        mem_cke,
    output wire        mem_ras_n,
    output wire        mem_cas_n,
    output wire        mem_we_n,
    output wire        mem_odt,
    output wire [14:0] mem_a,
    output wire [2:0]  mem_ba,
    inout  wire [3:0]  mem_dqs,
    inout  wire [3:0]  mem_dqs_n,
    inout  wire [31:0] mem_dq,
    output wire [3:0]  mem_dm
);
    // ------------------------------------------------------------------
    // Clocks
    // ------------------------------------------------------------------
    wire ref_clk125;
    GTP_INBUFDS u_ref_clk_ibuf (
        .O  (ref_clk125),
        .I  (ref_clk_p),
        .IB (ref_clk_n)
    );

    wire aclk125;          // DDR IP core_clk (user AXI4 clock)
    wire ddr_init_done;
    wire ddr_pll_lock, ddrphy_cpd_lock;

    // 125 MHz -> 100 MHz (SGM aclk) and 62.5 MHz (sgm_clk)
    wire aclk100, sgm_clk62m5, pll_sys_lock;
    soc_pll_sys u_pll_sys (
        .clkin1  (ref_clk125),
        .clkout0 (aclk100),
        .clkout1 (sgm_clk62m5),
        .lock    (pll_sys_lock)
    );

    // 27 MHz -> 148.5 MHz (pixel) and 742.5 MHz (TMDS serial, future display)
    wire pix_clk148m5, tmds_clk742m5, pll_disp_lock;
    soc_pll_disp u_pll_disp (
        .clkin1  (free_clk),
        .clkout0 (pix_clk148m5),
        .clkout1 (tmds_clk742m5),
        .lock    (pll_disp_lock)
    );

    // ------------------------------------------------------------------
    // Domain resets: asynchronous assert, synchronous release
    // ------------------------------------------------------------------
    logic rst125_n, rst100_n;
    soc_reset_sync u_rst125 (
        .clk    (aclk125),
        .arst_n (rst_board & ddr_init_done),
        .rst_n  (rst125_n)
    );
    soc_reset_sync u_rst100 (
        .clk    (aclk100),
        .arst_n (rst_board & ddr_init_done & pll_sys_lock),
        .rst_n  (rst100_n)
    );

    // UART command shell / stats signals (instances are near the end of file)
    wire [15:0] cmd_window_ms;
    wire        cmd_compute_enabled, cmd_mon_en;
    wire        cmd_clrstat_pulse, cmd_start_pulse, cmd_stop_pulse, cmd_abort_pulse;

    // ------------------------------------------------------------------
    // DDR3 HMIC_S v1.16a Standard AXI4 (generated IP, untouched)
    // ------------------------------------------------------------------
    wire [29:0]  ddr_awaddr;
    wire [7:0]   ddr_awid;
    wire [7:0]   ddr_awlen;
    wire [2:0]   ddr_awsize;
    wire [1:0]   ddr_awburst;
    wire         ddr_awvalid, ddr_awready;
    wire [255:0] ddr_wdata;
    wire [31:0]  ddr_wstrb;
    wire         ddr_wlast, ddr_wvalid, ddr_wready;
    wire         ddr_bready;
    wire [7:0]   ddr_bid;
    wire [1:0]   ddr_bresp;
    wire         ddr_bvalid;
    wire [29:0]  ddr_araddr;
    wire [7:0]   ddr_arid;
    wire [7:0]   ddr_arlen;
    wire [2:0]   ddr_arsize;
    wire [1:0]   ddr_arburst;
    wire         ddr_arvalid, ddr_arready;
    wire         ddr_rready;
    wire [255:0] ddr_rdata;
    wire [7:0]   ddr_rid;
    wire [1:0]   ddr_rresp;
    wire         ddr_rlast, ddr_rvalid;

    ddr3_std #(
        .MEM_ROW_WIDTH    (15),
        .MEM_COLUMN_WIDTH (10),
        .MEM_BANK_WIDTH   (3),
        .MEM_DQ_WIDTH     (32),
        .MEM_DM_WIDTH     (4),
        .MEM_DQS_WIDTH    (4),
        .CTRL_ADDR_WIDTH  (28),
        .AXI_ADDR_SHIFT   (2),
        .AXI_ADDR_WIDTH   (30),
        .AXI_DATA_WIDTH   (256),
        .DEVICE_ID        (0)
    ) I_ips_ddr_top (
        .ref_clk                   (ref_clk125),
        .resetn                    (rst_board),
        .core_clk                  (aclk125),
        .pll_lock                  (ddr_pll_lock),
        .phy_pll_lock               (),
        .gpll_lock                 (),
        .rst_gpll_lock             (),
        .ddrphy_cpd_lock           (ddrphy_cpd_lock),
        .ddr_init_done             (ddr_init_done),
        .axi_awaddr                (ddr_awaddr),
        .axi_awid                  (ddr_awid),
        .axi_awlen                 (ddr_awlen),
        .axi_awsize                (ddr_awsize),
        .axi_awburst               (ddr_awburst),
        .axi_awready               (ddr_awready),
        .axi_awvalid               (ddr_awvalid),
        .axi_wdata                 (ddr_wdata),
        .axi_wstrb                 (ddr_wstrb),
        .axi_wlast                 (ddr_wlast),
        .axi_wvalid                (ddr_wvalid),
        .axi_wready                (ddr_wready),
        .axi_bready                (ddr_bready),
        .axi_bid                   (ddr_bid),
        .axi_bresp                 (ddr_bresp),
        .axi_bvalid                (ddr_bvalid),
        .axi_araddr                (ddr_araddr),
        .axi_arid                  (ddr_arid),
        .axi_arlen                 (ddr_arlen),
        .axi_arsize                (ddr_arsize),
        .axi_arburst               (ddr_arburst),
        .axi_arvalid               (ddr_arvalid),
        .axi_arready               (ddr_arready),
        .axi_rready                (ddr_rready),
        .axi_rdata                 (ddr_rdata),
        .axi_rvalid                (ddr_rvalid),
        .axi_rlast                 (ddr_rlast),
        .axi_rid                   (ddr_rid),
        .axi_rresp                 (ddr_rresp),
        .apb_clk                   (1'b0),
        .apb_rst_n                 (1'b0),
        .apb_sel                   (1'b0),
        .apb_enable                (1'b0),
        .apb_addr                  (8'd0),
        .apb_write                 (1'b0),
        .apb_ready                 (),
        .apb_wdata                 (16'd0),
        .apb_rdata                 (),
        .mem_cs_n                  (mem_cs_n),
        .mem_rst_n                 (mem_rst_n),
        .mem_ck                    (mem_ck),
        .mem_ck_n                  (mem_ck_n),
        .mem_cke                   (mem_cke),
        .mem_ras_n                 (mem_ras_n),
        .mem_cas_n                 (mem_cas_n),
        .mem_we_n                  (mem_we_n),
        .mem_odt                   (mem_odt),
        .mem_a                     (mem_a),
        .mem_ba                    (mem_ba),
        .mem_dqs                   (mem_dqs),
        .mem_dqs_n                 (mem_dqs_n),
        .mem_dq                    (mem_dq),
        .mem_dm                    (mem_dm),
        // debug inputs: same idle defaults as the passing official BIST
        .dbg_gate_start            (1'b0),
        .dbg_cpd_start             (1'b0),
        .dbg_ddrphy_rst_n          (1'b1),
        .dbg_gpll_scan_rst         (1'b0),
        .samp_position_dyn_adj     (1'b0),
        .init_samp_position_even   (32'd0),
        .wrcal_position_dyn_adj    (1'b0),
        .init_wrcal_position       (32'd0),
        .force_read_clk_ctrl       (1'b0),
        .init_slip_step            (16'd0),
        .init_read_clk_ctrl        (12'd0),
        .debug_calib_ctrl          (),
        .dbg_slice_status          (),
        .dbg_slice_state           (),
        .debug_data                (),
        .dbg_dll_upd_state         (),
        .debug_gpll_dps_phase      (),
        .dbg_rst_dps_state         (),
        .dbg_tran_err_rst_cnt      (),
        .dbg_ddrphy_init_fail      (),
        .debug_cpd_offset_adj      (1'b0),
        .debug_cpd_offset_dir      (1'b0),
        .debug_cpd_offset          (10'd0),
        .debug_dps_cnt_dir0        (),
        .debug_dps_cnt_dir1        (),
        .ck_dly_en                 (1'b1),
        .init_ck_dly_step          (8'd0),
        .ck_dly_set_bin            (),
        .dq_idly_bin               (),
        .dq_odly_bin               (),
        .align_error               (),
        .debug_rst_state           (),
        .debug_cpd_state           ()
    );

    // ------------------------------------------------------------------
    // AXI4 master 0: DDR init / zero-fill master (125 MHz)
    // ------------------------------------------------------------------
    wire [7:0]   m0_awid;
    wire [29:0]  m0_awaddr;
    wire [7:0]   m0_awlen;
    wire [2:0]   m0_awsize;
    wire [1:0]   m0_awburst;
    wire         m0_awvalid, m0_awready;
    wire [255:0] m0_wdata;
    wire [31:0]  m0_wstrb;
    wire         m0_wlast, m0_wvalid, m0_wready;
    wire [7:0]   m0_bid;
    wire [1:0]   m0_bresp;
    wire         m0_bvalid, m0_bready;
    wire         fill_busy, fill_done, fill_err;

    logic fill_start, fill_started;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin
            fill_started <= 1'b0;
            fill_start   <= 1'b0;
        end else begin
            fill_start <= 1'b0;
            if (!fill_started) begin
                fill_started <= 1'b1;
                fill_start   <= 1'b1;
            end
        end
    end

    soc_ddr_fill_master u_corr_fill (
        .clk           (aclk125),
        .rst_n         (rst125_n),
        .start         (fill_start),
        .busy          (fill_busy),
        .done          (fill_done),
        .err           (fill_err),
        .m_axi_awid    (m0_awid),
        .m_axi_awaddr  (m0_awaddr),
        .m_axi_awlen   (m0_awlen),
        .m_axi_awsize  (m0_awsize),
        .m_axi_awburst (m0_awburst),
        .m_axi_awvalid (m0_awvalid),
        .m_axi_awready (m0_awready),
        .m_axi_wdata   (m0_wdata),
        .m_axi_wstrb   (m0_wstrb),
        .m_axi_wlast   (m0_wlast),
        .m_axi_wvalid  (m0_wvalid),
        .m_axi_wready  (m0_wready),
        .m_axi_bid     (m0_bid),
        .m_axi_bresp   (m0_bresp),
        .m_axi_bvalid  (m0_bvalid),
        .m_axi_bready  (m0_bready)
    );

    logic fill_done_q;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n)      fill_done_q <= 1'b0;
        else if (fill_done) fill_done_q <= 1'b1;
    end

    // ------------------------------------------------------------------
    // AXI4 master 2: rectification engine (reads RAW + LUT, writes CORR)
    // Runs left eye then right eye after the CORR zero-fill completes.
    // ------------------------------------------------------------------
    wire [7:0]   m2_awid, m2_arid;
    wire [29:0]  m2_awaddr, m2_araddr;
    wire [7:0]   m2_awlen, m2_arlen;
    wire [2:0]   m2_awsize, m2_arsize;
    wire [1:0]   m2_awburst, m2_arburst;
    wire         m2_awvalid, m2_awready, m2_arvalid, m2_arready;
    wire [255:0] m2_wdata, m2_rdata;
    wire [31:0]  m2_wstrb;
    wire         m2_wlast, m2_wvalid, m2_wready;
    wire [7:0]   m2_bid, m2_rid;
    wire [1:0]   m2_bresp, m2_rresp;
    wire         m2_bvalid, m2_bready, m2_rlast, m2_rvalid, m2_rready;
    wire         rect_busy, rect_done, rect_err;

    logic rect_done_q;          // sticky: rectification finished at least once (LED / legacy)
    logic rect_start_r;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin
            rect_done_q  <= 1'b0;
            rect_start_r <= 1'b0;
        end else begin
            rect_start_r <= q_rect_start;      // from the compute sequencer
            if (rect_done) rect_done_q <= 1'b1;
        end
    end

    // ------------------------------------------------------------------
    // Compute sequencer (125 MHz): one frame pair at a time.
    //   Q_IDLE --start_pair--> Q_RECT (rect engine on the pair's raw slots)
    //   --rect_done--> Q_SGM (SGM input DMA + bridge START + pseudo writer)
    //   --sink_done--> Q_IDLE (pair_done releases the raw slot references)
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {Q_IDLE, Q_RECT, Q_SGM} qstate_t;
    qstate_t qst;
    logic q_rect_start, q_sgm_start, q_pair_done;
    logic sgm_start_t;                    // toggle to the 100 MHz bridge-start pulse
    logic [29:0] pair_raw_l_base, pair_raw_r_base;
    logic [29:0] cur_pseudo_base;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin
            qst <= Q_IDLE; q_rect_start <= 1'b0; q_sgm_start <= 1'b0; q_pair_done <= 1'b0;
            sgm_start_t <= 1'b0;
            pair_raw_l_base <= 30'h0000_0000; pair_raw_r_base <= 30'h0040_0000;
            cur_pseudo_base <= 30'h00B0_0000;
        end else begin
            q_rect_start <= 1'b0; q_sgm_start <= 1'b0; q_pair_done <= 1'b0;
            case (qst)
                Q_IDLE: if (start_pair) begin
                    pair_raw_l_base <= 30'h0000_0000 + {28'd0, pair_slot_l, 20'd0};
                    pair_raw_r_base <= 30'h0040_0000 + {28'd0, pair_slot_r, 20'd0};
                    cur_pseudo_base <= 30'h00B0_0000 + {28'd0, pair_pseudo_slot, 20'd0};
                    q_rect_start <= 1'b1;
                    qst <= Q_RECT;
                end
                Q_RECT: if (abort_125) begin
                    qst <= Q_IDLE;           // frame manager discards the pair & frees the pseudo slot
                end else if (rect_done) begin
                    q_sgm_start <= 1'b1;
                    sgm_start_t <= ~sgm_start_t;
                    qst <= Q_SGM;
                end
                Q_SGM: if (abort_125) begin
                    qst <= Q_IDLE;           // engines are drained (busy gating) but their output is not published
                end else if (sink_done) begin
                    q_pair_done <= 1'b1;
                    qst <= Q_IDLE;
                end
                default: qst <= Q_IDLE;
            endcase
        end
    end
    // engine-busy levels also block a new pair until the engines are really idle
    logic brbusy_1, brbusy_2;
    logic sgmr_1, sgmr_2;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin brbusy_1 <= 1'b0; brbusy_2 <= 1'b0; sgmr_1 <= 1'b0; sgmr_2 <= 1'b0; end
        else begin
            brbusy_1 <= br_busy; brbusy_2 <= brbusy_1;
            sgmr_1   <= sgm_ready; sgmr_2 <= sgmr_1;
        end
    end
    wire seq_busy = (qst != Q_IDLE) | ~fill_done_q | ~lut_valid | ~sgmr_2 |
                    rect_busy | in_dma_busy | sink_busy | brbusy_2;   // LUT CRC-OK & SGM configured before compute

    // command ABORT (1-cycle pulse in the 100 MHz command domain) -> 125 MHz pulse
    logic abort_t;
    always_ff @(posedge aclk100 or negedge rst_ctrl_n) begin
        if (!rst_ctrl_n) abort_t <= 1'b0;
        else if (cmd_abort_pulse) abort_t <= ~abort_t;
    end
    logic ab1, ab2, ab3;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin ab1 <= 1'b0; ab2 <= 1'b0; ab3 <= 1'b0; end
        else begin ab1 <= abort_t; ab2 <= ab1; ab3 <= ab2; end
    end
    wire abort_125 = ab2 ^ ab3;
    wire pair_done_w = q_pair_done;

    soc_rect_engine u_rect (
        .clk           (aclk125),
        .rst_n         (rst125_n),
        .start         (rect_start_r),
        .busy          (rect_busy),
        .done          (rect_done),
        .err           (rect_err),
        .raw_l_base    (pair_raw_l_base),
        .raw_r_base    (pair_raw_r_base),
        .lut_l_base    (30'h0090_0000),
        .lut_r_base    (30'h00A0_0000),
        .m_axi_arid    (m2_arid),
        .m_axi_araddr  (m2_araddr),
        .m_axi_arlen   (m2_arlen),
        .m_axi_arsize  (m2_arsize),
        .m_axi_arburst (m2_arburst),
        .m_axi_arvalid (m2_arvalid),
        .m_axi_arready (m2_arready),
        .m_axi_rdata   (m2_rdata),
        .m_axi_rid     (m2_rid),
        .m_axi_rresp   (m2_rresp),
        .m_axi_rlast   (m2_rlast),
        .m_axi_rvalid  (m2_rvalid),
        .m_axi_rready  (m2_rready),
        .m_axi_awid    (m2_awid),
        .m_axi_awaddr  (m2_awaddr),
        .m_axi_awlen   (m2_awlen),
        .m_axi_awsize  (m2_awsize),
        .m_axi_awburst (m2_awburst),
        .m_axi_awvalid (m2_awvalid),
        .m_axi_awready (m2_awready),
        .m_axi_wdata   (m2_wdata),
        .m_axi_wstrb   (m2_wstrb),
        .m_axi_wlast   (m2_wlast),
        .m_axi_wvalid  (m2_wvalid),
        .m_axi_wready  (m2_wready),
        .m_axi_bid     (m2_bid),
        .m_axi_bresp   (m2_bresp),
        .m_axi_bvalid  (m2_bvalid),
        .m_axi_bready  (m2_bready)
    );

    // ------------------------------------------------------------------
    // AXI4 master 1: SGM input DMA (reads CORR_L/R gray from DDR)
    // ------------------------------------------------------------------
    wire [7:0]   m1_arid;
    wire [29:0]  m1_araddr;
    wire [7:0]   m1_arlen;
    wire [2:0]   m1_arsize;
    wire [1:0]   m1_arburst;
    wire         m1_arvalid, m1_arready;
    wire [255:0] m1_rdata;
    wire [7:0]   m1_rid;
    wire [1:0]   m1_rresp;
    wire         m1_rlast, m1_rvalid, m1_rready;
    wire         in_dma_busy, in_dma_done, in_dma_err;

    // input pixel-pair FIFO (125 MHz write, 100 MHz read)
    wire         in_fifo_wpush;
    wire [15:0]  in_fifo_wdata;
    wire         in_fifo_wfull;
    wire         in_fifo_rpop;
    wire [15:0]  in_fifo_rdata;
    wire         in_fifo_rempty;

    // SGM start: the sequencer's q_sgm_start pulse (125 MHz) starts the SGM input
    // DMA and the pseudo writer; the bridge start pulse is generated in the 100 MHz
    // domain from the sgm_start_t toggle (see below).
    wire in_dma_start = q_sgm_start;
    wire sink_start   = q_sgm_start;
    logic sgm_start_pulse;

    soc_sgm_in_dma u_sgm_in_dma (
        .clk            (aclk125),
        .rst_n          (rst125_n),
        .start          (in_dma_start),
        .busy           (in_dma_busy),
        .done           (in_dma_done),
        .err            (in_dma_err),
        .m_axi_arid     (m1_arid),
        .m_axi_araddr   (m1_araddr),
        .m_axi_arlen    (m1_arlen),
        .m_axi_arsize   (m1_arsize),
        .m_axi_arburst  (m1_arburst),
        .m_axi_arvalid  (m1_arvalid),
        .m_axi_arready  (m1_arready),
        .m_axi_rdata    (m1_rdata),
        .m_axi_rid      (m1_rid),
        .m_axi_rresp    (m1_rresp),
        .m_axi_rlast    (m1_rlast),
        .m_axi_rvalid   (m1_rvalid),
        .m_axi_rready   (m1_rready),
        .fifo_push      (in_fifo_wpush),
        .fifo_data      (in_fifo_wdata),
        .fifo_full      (in_fifo_wfull)
    );

    soc_async_fifo #(.WIDTH(16), .ADDR_BITS(10)) u_in_fifo (
        .wclk   (aclk125),
        .wrst_n (rst125_n),
        .wpush  (in_fifo_wpush),
        .wdata  (in_fifo_wdata),
        .wfull  (in_fifo_wfull),
        .rclk   (aclk100),
        .rrst_n (rst100_n),
        .rpop   (in_fifo_rpop),
        .rdata  (in_fifo_rdata),
        .rempty (in_fifo_rempty)
    );

    // ------------------------------------------------------------------
    // SGM core + AXI-Lite bridge (100 MHz aclk / 62.5 MHz sgm_clk)
    // ------------------------------------------------------------------
    wire [7:0]   br_awaddr;
    wire [2:0]   br_awprot;
    wire         br_awvalid, br_awready;
    wire [31:0]  br_wdata;
    wire [3:0]   br_wstrb;
    wire         br_wvalid, br_wready;
    wire [1:0]   br_bresp;
    wire         br_bvalid, br_bready;
    wire [7:0]   br_araddr;
    wire [2:0]   br_arprot;
    wire         br_arvalid, br_arready;
    wire [31:0]  br_rdata;
    wire [1:0]   br_rresp;
    wire         br_rvalid, br_rready;

    wire         br_busy, br_frame_done, sgm_ready;
    wire [7:0]   br_err_flags;
    wire         out_fifo_wpush;
    wire [63:0]  out_fifo_wdata;
    wire         out_fifo_wfull;
    wire         out_fifo_rpop;
    wire [63:0]  out_fifo_rdata;
    wire         out_fifo_rempty;
    wire         sink_busy, sink_done, sink_err;

    soc_sgm_bridge u_sgm_bridge (
        .clk            (aclk100),
        .rst_n          (rst100_n),
        .start          (sgm_start_pulse),
        .busy           (br_busy),
        .frame_done     (br_frame_done),
        .sgm_ready      (sgm_ready),
        .err_flags      (br_err_flags),
        .in_valid       (!in_fifo_rempty),
        .in_data        (in_fifo_rdata),
        .in_pop         (in_fifo_rpop),
        .out_push       (out_fifo_wpush),
        .out_data       (out_fifo_wdata),
        .out_full       (out_fifo_wfull),
        .m_axil_awaddr  (br_awaddr),
        .m_axil_awprot  (br_awprot),
        .m_axil_awvalid (br_awvalid),
        .m_axil_awready (br_awready),
        .m_axil_wdata   (br_wdata),
        .m_axil_wstrb   (br_wstrb),
        .m_axil_wvalid  (br_wvalid),
        .m_axil_wready  (br_wready),
        .m_axil_bresp   (br_bresp),
        .m_axil_bvalid  (br_bvalid),
        .m_axil_bready  (br_bready),
        .m_axil_araddr  (br_araddr),
        .m_axil_arprot  (br_arprot),
        .m_axil_arvalid (br_arvalid),
        .m_axil_arready (br_arready),
        .m_axil_rdata   (br_rdata),
        .m_axil_rresp   (br_rresp),
        .m_axil_rvalid  (br_rvalid),
        .m_axil_rready  (br_rready)
    );

    sgm_axil_top #(
        .IMG_WIDTH             (640),
        .IMG_HEIGHT            (480),
        .MAX_MATCH_DEPTH_WIDTH (6),
        .SGM_P1                (3),
        .SGM_P2                (24),
        .SGM_INVALID_COST      (48),
        .CONF_THRESH_DEFAULT   (8),
        .USE_FPGA_BACKEND      (1)
    ) u_sgm (
        .aclk            (aclk100),
        .aresetn         (rst100_n),
        .sgm_clk         (sgm_clk62m5),
        .s_axil_awaddr   (br_awaddr),
        .s_axil_awprot   (br_awprot),
        .s_axil_awvalid  (br_awvalid),
        .s_axil_awready  (br_awready),
        .s_axil_wdata    (br_wdata),
        .s_axil_wstrb    (br_wstrb),
        .s_axil_wvalid   (br_wvalid),
        .s_axil_wready   (br_wready),
        .s_axil_bresp    (br_bresp),
        .s_axil_bvalid   (br_bvalid),
        .s_axil_bready   (br_bready),
        .s_axil_araddr   (br_araddr),
        .s_axil_arprot   (br_arprot),
        .s_axil_arvalid  (br_arvalid),
        .s_axil_arready  (br_arready),
        .s_axil_rdata    (br_rdata),
        .s_axil_rresp    (br_rresp),
        .s_axil_rvalid   (br_rvalid),
        .s_axil_rready   (br_rready)
    );

    soc_async_fifo #(.WIDTH(64), .ADDR_BITS(10)) u_out_fifo (
        .wclk   (aclk100),
        .wrst_n (rst100_n),
        .wpush  (out_fifo_wpush),
        .wdata  (out_fifo_wdata),
        .wfull  (out_fifo_wfull),
        .rclk   (aclk125),
        .rrst_n (rst125_n),
        .rpop   (out_fifo_rpop),
        .rdata  (out_fifo_rdata),
        .rempty (out_fifo_rempty)
    );

    // ------------------------------------------------------------------
    // AXI4 master 3: pseudo-colour writer (reads CORR masks, writes PSEUDO)
    //   the former soc_sgm_out_sink (count-only) is replaced by the real
    //   JET32 pseudo-colour + rect_valid mask consumer.
    // ------------------------------------------------------------------
    wire [7:0]   m3_awid, m3_arid;
    wire [29:0]  m3_awaddr, m3_araddr;
    wire [7:0]   m3_awlen, m3_arlen;
    wire [2:0]   m3_awsize, m3_arsize;
    wire [1:0]   m3_awburst, m3_arburst;
    wire         m3_awvalid, m3_awready, m3_arvalid, m3_arready;
    wire [255:0] m3_wdata, m3_rdata;
    wire [31:0]  m3_wstrb;
    wire         m3_wlast, m3_wvalid, m3_wready;
    wire [7:0]   m3_bid, m3_rid;
    wire [1:0]   m3_bresp, m3_rresp;
    wire         m3_bvalid, m3_bready, m3_rlast, m3_rvalid, m3_rready;

    soc_pseudo_writer u_pseudo (
        .clk           (aclk125),
        .rst_n         (rst125_n),
        .start         (sink_start),
        .pseudo_base   (cur_pseudo_base),
        .busy          (sink_busy),
        .done          (sink_done),
        .err           (sink_err),
        .r_valid       (!out_fifo_rempty),
        .r_data        (out_fifo_rdata),
        .r_pop         (out_fifo_rpop),
        .m_axi_arid    (m3_arid),
        .m_axi_araddr  (m3_araddr),
        .m_axi_arlen   (m3_arlen),
        .m_axi_arsize  (m3_arsize),
        .m_axi_arburst (m3_arburst),
        .m_axi_arvalid (m3_arvalid),
        .m_axi_arready (m3_arready),
        .m_axi_rdata   (m3_rdata),
        .m_axi_rid     (m3_rid),
        .m_axi_rresp   (m3_rresp),
        .m_axi_rlast   (m3_rlast),
        .m_axi_rvalid  (m3_rvalid),
        .m_axi_rready  (m3_rready),
        .m_axi_awid    (m3_awid),
        .m_axi_awaddr  (m3_awaddr),
        .m_axi_awlen   (m3_awlen),
        .m_axi_awsize  (m3_awsize),
        .m_axi_awburst (m3_awburst),
        .m_axi_awvalid (m3_awvalid),
        .m_axi_awready (m3_awready),
        .m_axi_wdata   (m3_wdata),
        .m_axi_wstrb   (m3_wstrb),
        .m_axi_wlast   (m3_wlast),
        .m_axi_wvalid  (m3_wvalid),
        .m_axi_wready  (m3_wready),
        .m_axi_bid     (m3_bid),
        .m_axi_bresp   (m3_bresp),
        .m_axi_bvalid  (m3_bvalid),
        .m_axi_bready  (m3_bready)
    );

    // SGM bridge start: 125 MHz sequencer toggle -> 1-cycle pulse in the 100 MHz domain.
    logic sgm_st1, sgm_st2, sgm_st3;
    always_ff @(posedge aclk100 or negedge rst100_n) begin
        if (!rst100_n) begin
            sgm_st1 <= 1'b0; sgm_st2 <= 1'b0; sgm_st3 <= 1'b0; sgm_start_pulse <= 1'b0;
        end else begin
            sgm_st1 <= sgm_start_t; sgm_st2 <= sgm_st1; sgm_st3 <= sgm_st2;
            sgm_start_pulse <= sgm_st2 ^ sgm_st3;
        end
    end

    // ------------------------------------------------------------------
    // HDMI 1080p60 display subsystem (pixel 148.5 MHz + TMDS serial 742.5 MHz)
    // ------------------------------------------------------------------
    logic rst_pix_n;
    soc_reset_sync u_rst_pix (
        .clk    (pix_clk148m5),
        .arst_n (rst_board & pll_disp_lock),
        .rst_n  (rst_pix_n)
    );

    // Dedicated 148.5 MHz clock branch for the OSERDES OCLKDIV inputs only (fanout 8).
    // v0.15-CLK clock-tree deskew: OCLKDIV used to arrive 0.554 ns (slow) / 0.361 ns (fast)
    // earlier than SERCLK at the OSERDES pins (PDS skew check required <=0.280/0.163 ns).
    // Three GTP_CLKBUFG stages in series add ~0.5 ns (slow) / ~0.3 ns (fast) of balanced
    // clock-buffer delay to the OCLKDIV branch.  With two stages (CLK3) the residual was
    // only -0.021 ns slow / -0.048 ns fast, so a third stage is added here; see M1 report §6.
    wire        disp_oclk148m5_pre;
    wire        disp_oclk148m5_pre2;
    wire        disp_oclk148m5;
    GTP_CLKBUFG u_disp_oclk_buf (
        .CLKIN  (pix_clk148m5),
        .CLKOUT (disp_oclk148m5_pre)
    );
    GTP_CLKBUFG u_disp_oclk_buf_dly (
        .CLKIN  (disp_oclk148m5_pre),
        .CLKOUT (disp_oclk148m5_pre2)
    );
    GTP_CLKBUFG u_disp_oclk_buf_dly2 (
        .CLKIN  (disp_oclk148m5_pre2),
        .CLKOUT (disp_oclk148m5)
    );

    wire [5:0]  disp_ready_tog;
    wire        disp_we_l, disp_we_r, disp_we_p, disp_wbank;
    wire [7:0]  disp_wa, disp_ra;
    wire [63:0] disp_wd;
    wire [63:0] q_l0, q_l1, q_r0, q_r1, q_p0, q_p1;
    wire [10:0] disp_line_gray;
    wire [10:0] disp_dbg_x, disp_dbg_y;
    wire        disp_dbg_de, disp_dbg_hsync, disp_dbg_vsync;
    wire        disp_err;

    // AXI4 master 4 signals (display line fetch, read only)
    wire [7:0]   m4_arid;
    wire [29:0]  m4_araddr;
    wire [7:0]   m4_arlen;
    wire [2:0]   m4_arsize;
    wire [1:0]   m4_arburst;
    wire         m4_arvalid, m4_arready;
    wire [255:0] m4_rdata;
    wire [7:0]   m4_rid;
    wire [1:0]   m4_rresp;
    wire         m4_rlast, m4_rvalid, m4_rready;

    // display-held slot selection (frame manager, aclk125) and per-frame bases
    logic [1:0] hold_slot_l, hold_slot_r, hold_slot_p;
    logic       hold_valid_l, hold_valid_r, hold_valid_p;
    logic       disp_frame_tog;
    wire [29:0] disp_raw_l_base, disp_raw_r_base, disp_pseudo_base;
    wire        disp_en_l, disp_en_r, disp_en_p;

    soc_display_fetch u_disp_fetch (
        .clk            (aclk125),
        .rst_n          (rst125_n),
        .disp_line_gray (disp_line_gray),
        .raw_l_base     (disp_raw_l_base),
        .raw_r_base     (disp_raw_r_base),
        .pseudo_base    (disp_pseudo_base),
        .en_l           (disp_en_l),
        .en_r           (disp_en_r),
        .en_p           (disp_en_p),
        .ready_tog      (disp_ready_tog),
        .we_l           (disp_we_l),
        .we_r           (disp_we_r),
        .we_p           (disp_we_p),
        .wbank          (disp_wbank),
        .wa             (disp_wa),
        .wd             (disp_wd),
        .dbg_line       (),
        .m_axi_arid     (m4_arid),
        .m_axi_araddr   (m4_araddr),
        .m_axi_arlen    (m4_arlen),
        .m_axi_arsize   (m4_arsize),
        .m_axi_arburst  (m4_arburst),
        .m_axi_arvalid  (m4_arvalid),
        .m_axi_arready  (m4_arready),
        .m_axi_rdata    (m4_rdata),
        .m_axi_rid      (m4_rid),
        .m_axi_rresp    (m4_rresp),
        .m_axi_rlast    (m4_rlast),
        .m_axi_rvalid   (m4_rvalid),
        .m_axi_rready   (m4_rready),
        .err            (disp_err)
    );

    soc_display_linebuf u_disp_lb (
        .wclk  (aclk125),
        .we_l  (disp_we_l), .we_r (disp_we_r), .we_p (disp_we_p),
        .wbank (disp_wbank), .wa (disp_wa), .wd (disp_wd),
        .rclk  (pix_clk148m5),
        .ra    (disp_ra),
        .q_l0  (q_l0), .q_l1 (q_l1),
        .q_r0  (q_r0), .q_r1 (q_r1),
        .q_p0  (q_p0), .q_p1 (q_p1)
    );

    soc_display_out u_disp_out (
        .pix_clk        (pix_clk148m5),
        .rst_n          (rst_pix_n),
        .tmds_clk       (tmds_clk742m5),
        .oclkdiv        (disp_oclk148m5),
        .ready_tog      (disp_ready_tog),
        .q_l0 (q_l0), .q_l1 (q_l1), .q_r0 (q_r0), .q_r1 (q_r1), .q_p0 (q_p0), .q_p1 (q_p1),
        .hold_slot_l    (hold_slot_l),
        .hold_slot_r    (hold_slot_r),
        .hold_slot_p    (hold_slot_p),
        .hold_valid_l   (hold_valid_l),
        .hold_valid_r   (hold_valid_r),
        .hold_valid_p   (hold_valid_p),
        .frame_tog      (disp_frame_tog),
        .disp_raw_l_base  (disp_raw_l_base),
        .disp_raw_r_base  (disp_raw_r_base),
        .disp_pseudo_base (disp_pseudo_base),
        .disp_en_l      (disp_en_l),
        .disp_en_r      (disp_en_r),
        .disp_en_p      (disp_en_p),
        .ra             (disp_ra),
        .disp_line_gray (disp_line_gray),
        .tmds_clk_p     (tmds_clk_p),
        .tmds_clk_n     (tmds_clk_n),
        .tmds_data_p    (tmds_data_p),
        .tmds_data_n    (tmds_data_n),
        .dbg_x          (disp_dbg_x),
        .dbg_y          (disp_dbg_y),
        .dbg_de         (disp_dbg_de),
        .dbg_hsync      (disp_dbg_hsync),
        .dbg_vsync      (disp_dbg_vsync)
    );

    // ------------------------------------------------------------------
    // J26 dual camera: OV5640 SCCB init (aclk100), DVP capture (per-camera
    // pclk domains), 32-deep 264-bit async FIFOs, raw-frame DDR writers
    // (AXI4 write masters 5 = cam1, 6 = cam2; 4 slots cyclic, slot = seq[1:0]).
    // ------------------------------------------------------------------
    logic cam1_init_done, cam2_init_done, cam1_init_err, cam2_init_err;
    logic cam1_scl_oe, cam1_sda_oe, cam2_scl_oe, cam2_sda_oe;
    logic cam1_rst_n, cam2_rst_n;
    wire  cam1_sda_in = cmr_1_i2c_sda;
    wire  cam2_sda_in = cmr_2_i2c_sda;
    assign cmr_1_i2c_scl = cam1_scl_oe ? 1'b0 : 1'b1;   // FDC: SCL is an OUTPUT pin
    assign cmr_1_i2c_sda = cam1_sda_oe ? 1'b0 : 1'bz;   // FDC: SDA is INOUT
    assign cmr_1_rst     = cam1_rst_n;
    assign cmr_2_i2c_scl = cam2_scl_oe ? 1'b0 : 1'b1;
    assign cmr_2_i2c_sda = cam2_sda_oe ? 1'b0 : 1'bz;
    assign cmr_2_rst     = cam2_rst_n;

    soc_ov5640_init u_cam1_init (
        .clk (aclk100), .rst_n (rst_ctrl_n), .start (1'b1),
        .done (cam1_init_done), .busy (), .error (cam1_init_err),
        .scl_oe (cam1_scl_oe), .sda_oe (cam1_sda_oe), .sda_in (cam1_sda_in),
        .cam_rst_n (cam1_rst_n)
    );
    soc_ov5640_init u_cam2_init (
        .clk (aclk100), .rst_n (rst_ctrl_n), .start (1'b1),
        .done (cam2_init_done), .busy (), .error (cam2_init_err),
        .scl_oe (cam2_scl_oe), .sda_oe (cam2_sda_oe), .sda_in (cam2_sda_in),
        .cam_rst_n (cam2_rst_n)
    );

    logic rst_cam1_pclk_n, rst_cam2_pclk_n;
    soc_reset_sync u_rst_cam1_pclk (.clk (cmr_1_pclk), .arst_n (rst_board & pll_sys_lock), .rst_n (rst_cam1_pclk_n));
    soc_reset_sync u_rst_cam2_pclk (.clk (cmr_2_pclk), .arst_n (rst_board & pll_sys_lock), .rst_n (rst_cam2_pclk_n));

    wire [263:0] cam1_fifo_wdata, cam1_fifo_rdata, cam2_fifo_wdata, cam2_fifo_rdata;
    wire cam1_wpush, cam1_wfull, cam1_rpop, cam1_rempty;
    wire cam2_wpush, cam2_wfull, cam2_rpop, cam2_rempty;

    soc_dvp_capture u_cam1_dvp (
        .pclk (cmr_1_pclk), .rst_n (rst_cam1_pclk_n), .enable (cam1_init_done),
        .din (cmr_1_din), .href (cmr_1_href), .vref (cmr_1_vref),
        .wdata (cam1_fifo_wdata), .wpush (cam1_wpush), .wfull (cam1_wfull)
    );
    soc_dvp_capture u_cam2_dvp (
        .pclk (cmr_2_pclk), .rst_n (rst_cam2_pclk_n), .enable (cam2_init_done),
        .din (cmr_2_din), .href (cmr_2_href), .vref (cmr_2_vref),
        .wdata (cam2_fifo_wdata), .wpush (cam2_wpush), .wfull (cam2_wfull)
    );
    soc_async_fifo #(.WIDTH(264), .ADDR_BITS(5)) u_cam1_fifo (
        .wclk (cmr_1_pclk), .wrst_n (rst_cam1_pclk_n), .wpush (cam1_wpush), .wdata (cam1_fifo_wdata),
        .wfull (cam1_wfull),
        .rclk (aclk125), .rrst_n (rst125_n), .rpop (cam1_rpop), .rdata (cam1_fifo_rdata), .rempty (cam1_rempty)
    );
    soc_async_fifo #(.WIDTH(264), .ADDR_BITS(5)) u_cam2_fifo (
        .wclk (cmr_2_pclk), .wrst_n (rst_cam2_pclk_n), .wpush (cam2_wpush), .wdata (cam2_fifo_wdata),
        .wfull (cam2_wfull),
        .rclk (aclk125), .rrst_n (rst125_n), .rpop (cam2_rpop), .rdata (cam2_fifo_rdata), .rempty (cam2_rempty)
    );

    // AXI4 write masters 5 (cam1) / 6 (cam2): AW/W/B channels only
    wire [7:0]   m5_awid, m5_awlen, m5_bid;
    wire [29:0]  m5_awaddr;
    wire [2:0]   m5_awsize;
    wire [1:0]   m5_awburst, m5_bresp;
    wire         m5_awvalid, m5_awready, m5_wlast, m5_wvalid, m5_wready, m5_bvalid, m5_bready;
    wire [255:0] m5_wdata;
    wire [31:0]  m5_wstrb;
    wire [7:0]   m6_awid, m6_awlen, m6_bid;
    wire [29:0]  m6_awaddr;
    wire [2:0]   m6_awsize;
    wire [1:0]   m6_awburst, m6_bresp;
    wire         m6_awvalid, m6_awready, m6_wlast, m6_wvalid, m6_wready, m6_bvalid, m6_bready;
    wire [255:0] m6_wdata;
    wire [31:0]  m6_wstrb;
    wire [15:0]  cam1_frame_seq, cam2_frame_seq;
    wire [1:0]   cam1_slot, cam2_slot;
    wire         cam1_ev_good, cam1_ev_bad, cam2_ev_good, cam2_ev_bad;
    wire         cam1_dma_err, cam2_dma_err;
    wire         cam1_alloc_req, cam1_alloc_ok, cam2_alloc_req, cam2_alloc_ok;
    wire         cam1_ev_starve, cam2_ev_starve;
    wire [15:0]  cam1_cur_seq, cam2_cur_seq;
    wire [1:0]   cam1_cur_slot, cam2_cur_slot;

    soc_cam_dma #(.CAM_BASE(30'h0000_0000), .AXI_ID(8'h61)) u_cam1_dma (
        .clk (aclk125), .rst_n (rst125_n),
        .rdata (cam1_fifo_rdata), .rempty (cam1_rempty), .rpop (cam1_rpop),
        .m_axi_awid (m5_awid), .m_axi_awaddr (m5_awaddr), .m_axi_awlen (m5_awlen),
        .m_axi_awsize (m5_awsize), .m_axi_awburst (m5_awburst),
        .m_axi_awvalid (m5_awvalid), .m_axi_awready (m5_awready),
        .m_axi_wdata (m5_wdata), .m_axi_wstrb (m5_wstrb), .m_axi_wlast (m5_wlast),
        .m_axi_wvalid (m5_wvalid), .m_axi_wready (m5_wready),
        .m_axi_bid (m5_bid), .m_axi_bresp (m5_bresp), .m_axi_bvalid (m5_bvalid), .m_axi_bready (m5_bready),
        .frame_seq (cam1_frame_seq), .slot (cam1_slot),
        .ev_good (cam1_ev_good), .ev_bad (cam1_ev_bad), .err (cam1_dma_err),
        .alloc_req (cam1_alloc_req), .alloc_ok (cam1_alloc_ok),
        .cur_seq (cam1_cur_seq), .cur_slot (cam1_cur_slot), .ev_starve (cam1_ev_starve)
    );
    soc_cam_dma #(.CAM_BASE(30'h0040_0000), .AXI_ID(8'h62)) u_cam2_dma (
        .clk (aclk125), .rst_n (rst125_n),
        .rdata (cam2_fifo_rdata), .rempty (cam2_rempty), .rpop (cam2_rpop),
        .m_axi_awid (m6_awid), .m_axi_awaddr (m6_awaddr), .m_axi_awlen (m6_awlen),
        .m_axi_awsize (m6_awsize), .m_axi_awburst (m6_awburst),
        .m_axi_awvalid (m6_awvalid), .m_axi_awready (m6_awready),
        .m_axi_wdata (m6_wdata), .m_axi_wstrb (m6_wstrb), .m_axi_wlast (m6_wlast),
        .m_axi_wvalid (m6_wvalid), .m_axi_wready (m6_wready),
        .m_axi_bid (m6_bid), .m_axi_bresp (m6_bresp), .m_axi_bvalid (m6_bvalid), .m_axi_bready (m6_bready),
        .frame_seq (cam2_frame_seq), .slot (cam2_slot),
        .ev_good (cam2_ev_good), .ev_bad (cam2_ev_bad), .err (cam2_dma_err),
        .alloc_req (cam2_alloc_req), .alloc_ok (cam2_alloc_ok),
        .cur_seq (cam2_cur_seq), .cur_slot (cam2_cur_slot), .ev_starve (cam2_ev_starve)
    );

    // camera statistics events: 125 MHz single-cycle pulses -> toggles -> aclk100
    logic rxL_t, rxR_t, ovfL_t, ovfR_t;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin rxL_t <= 1'b0; rxR_t <= 1'b0; ovfL_t <= 1'b0; ovfR_t <= 1'b0; end
        else begin
            if (cam1_ev_good) rxL_t <= ~rxL_t;
            if (cam2_ev_good) rxR_t <= ~rxR_t;
            if (cam1_ev_bad)  ovfL_t <= ~ovfL_t;
            if (cam2_ev_bad)  ovfR_t <= ~ovfR_t;
        end
    end
    logic rxL_t1, rxL_t2, rxL_t3, rxR_t1, rxR_t2, rxR_t3;
    logic ovfL_t1, ovfL_t2, ovfL_t3, ovfR_t1, ovfR_t2, ovfR_t3;
    always_ff @(posedge aclk100 or negedge rst_ctrl_n) begin
        if (!rst_ctrl_n) begin
            rxL_t1 <= 1'b0; rxL_t2 <= 1'b0; rxL_t3 <= 1'b0;
            rxR_t1 <= 1'b0; rxR_t2 <= 1'b0; rxR_t3 <= 1'b0;
            ovfL_t1 <= 1'b0; ovfL_t2 <= 1'b0; ovfL_t3 <= 1'b0;
            ovfR_t1 <= 1'b0; ovfR_t2 <= 1'b0; ovfR_t3 <= 1'b0;
        end else begin
            rxL_t1 <= rxL_t; rxL_t2 <= rxL_t1; rxL_t3 <= rxL_t2;
            rxR_t1 <= rxR_t; rxR_t2 <= rxR_t1; rxR_t3 <= rxR_t2;
            ovfL_t1 <= ovfL_t; ovfL_t2 <= ovfL_t1; ovfL_t3 <= ovfL_t2;
            ovfR_t1 <= ovfR_t; ovfR_t2 <= ovfR_t1; ovfR_t3 <= ovfR_t2;
        end
    end
    wire ev_rxL      = rxL_t2  ^ rxL_t3;
    wire ev_rxR      = rxR_t2  ^ rxR_t3;
    wire ev_cam_ovfL = ovfL_t2 ^ ovfL_t3;
    wire ev_cam_ovfR = ovfR_t2 ^ ovfR_t3;

    // ------------------------------------------------------------------
    // Millisecond time base, raw-slot ownership / pair window controller
    // ------------------------------------------------------------------
    logic [31:0] timestamp_ms;
    soc_ms_tick #(.CLK_HZ(125_000_000)) u_ms_tick (
        .clk (aclk125), .rst_n (rst125_n), .tick (),
        .timestamp_ms (timestamp_ms)
    );

    // 100 MHz command state -> 125 MHz (threshold is quasi-static, enable level)
    logic [15:0] thr_s1, thr_s2;
    logic en_s1, en_s2;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin thr_s1 <= 16'd0; thr_s2 <= 16'd0; en_s1 <= 1'b0; en_s2 <= 1'b0; end
        else begin
            thr_s1 <= cmd_window_ms; thr_s2 <= thr_s1;
            en_s1  <= cmd_compute_enabled; en_s2 <= en_s1;
        end
    end

    logic start_pair, ev_paired_w, ev_rej_window_w, ev_drop_busy_w, ev_drop_superseded_w, ev_raw_starve_w;
    logic [1:0]  pair_slot_l, pair_slot_r;
    logic [15:0] pair_seq_l, pair_seq_r;
    logic [1:0]  pair_pseudo_slot;
    logic        mgr_cand_valid;
    logic [31:0] last_dt_ms_w;

    soc_frame_mgr u_frame_mgr (
        .clk (aclk125), .rst_n (rst125_n),
        .c1_alloc_req (cam1_alloc_req), .c1_alloc_slot (cam1_cur_slot), .c1_alloc_ok (cam1_alloc_ok),
        .c1_ev_good (cam1_ev_good), .c1_ev_bad (cam1_ev_bad),
        .c1_cur_seq (cam1_cur_seq), .c1_cur_slot (cam1_cur_slot), .c1_ev_starve (cam1_ev_starve),
        .c2_alloc_req (cam2_alloc_req), .c2_alloc_slot (cam2_cur_slot), .c2_alloc_ok (cam2_alloc_ok),
        .c2_ev_good (cam2_ev_good), .c2_ev_bad (cam2_ev_bad),
        .c2_cur_seq (cam2_cur_seq), .c2_cur_slot (cam2_cur_slot), .c2_ev_starve (cam2_ev_starve),
        .timestamp_ms (timestamp_ms), .threshold_ms (thr_s2),
        .compute_enabled (en_s2), .compute_busy (seq_busy),
        .start_pair (start_pair),
        .pair_slot_l (pair_slot_l), .pair_slot_r (pair_slot_r),
        .pair_seq_l (pair_seq_l), .pair_seq_r (pair_seq_r),
        .pair_done (pair_done_w),
        .ev_paired (ev_paired_w), .ev_rej_window (ev_rej_window_w),
        .ev_drop_busy (ev_drop_busy_w), .ev_drop_superseded (ev_drop_superseded_w),
        .ev_raw_starve (ev_raw_starve_w), .last_dt_ms (last_dt_ms_w),
        .abort_pulse (abort_125),
        .disp_acq (disp_acq_w),
        .hold_slot_l (hold_slot_l), .hold_slot_r (hold_slot_r), .hold_slot_p (hold_slot_p),
        .hold_valid_l (hold_valid_l), .hold_valid_r (hold_valid_r), .hold_valid_p (hold_valid_p),
        .pair_pseudo_slot (pair_pseudo_slot),
        .cand_valid_o (mgr_cand_valid)
    );

    // display frame start (pixel-domain toggle) -> 1-cycle disp_acq pulse in aclk125
    logic da1, da2, da3;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) begin da1 <= 1'b0; da2 <= 1'b0; da3 <= 1'b0; end
        else begin da1 <= disp_frame_tog; da2 <= da1; da3 <= da2; end
    end
    wire disp_acq_w = da2 ^ da3;

    // statistics event pulses 125 MHz -> 100 MHz (toggle synchroniser)
    //   [7] rect_done  [6] sgm_started  [5] sgm_done  [4] paired
    //   [3] rej_window [2] drop_busy    [1] drop_superseded  [0] raw_starve
    wire [7:0] stat_evt_src = {rect_done, q_sgm_start, sink_done, ev_paired_w,
                               ev_rej_window_w, ev_drop_busy_w, ev_drop_superseded_w,
                               ev_raw_starve_w};
    wire [7:0] stat_evt_dst;
    soc_event_sync #(.N(8)) u_stat_evt_sync (
        .clk_src (aclk125), .rst_src_n (rst125_n), .src_pulse (stat_evt_src),
        .clk_dst (aclk100), .rst_dst_n (rst_ctrl_n), .dst_pulse (stat_evt_dst)
    );
    logic [31:0] lastdt_c1, lastdt_c2;
    always_ff @(posedge aclk100 or negedge rst_ctrl_n) begin
        if (!rst_ctrl_n) begin lastdt_c1 <= 32'd0; lastdt_c2 <= 32'd0; end
        else begin lastdt_c1 <= last_dt_ms_w; lastdt_c2 <= lastdt_c1; end
    end

    // ------------------------------------------------------------------
    // LUT / parameter loader (AXI4 write master 7): header + both LUT images from
    // the byte-stream flash port (currently the preloaded/simulated identity-LUT
    // image soc_lut_preload_src), CRC32 checked, streamed into LUT_L/LUT_R.
    // ------------------------------------------------------------------
    logic lut_busy, lut_done, lut_valid, lut_err_hdr, lut_err_crc;
    wire  [31:0] lut_fl_addr;
    wire  [7:0]  lut_fl_data;
    wire [7:0]   m7_awid;
    wire [29:0]  m7_awaddr;
    wire [7:0]   m7_awlen;
    wire [2:0]   m7_awsize;
    wire [1:0]   m7_awburst, m7_bresp;
    wire         m7_awvalid, m7_awready, m7_wlast, m7_wvalid, m7_wready, m7_bvalid, m7_bready;
    wire [255:0] m7_wdata;
    wire [31:0]  m7_wstrb;
    wire [7:0]   m7_bid;

    soc_lut_preload_src u_lut_src (
        .fl_addr (lut_fl_addr),
        .fl_data (lut_fl_data)
    );

    soc_lut_loader u_lut_loader (
        .clk (aclk125), .rst_n (rst125_n), .start (1'b1),
        .busy (lut_busy), .done (lut_done), .lut_valid (lut_valid),
        .lut_err_hdr (lut_err_hdr), .lut_err_crc (lut_err_crc),
        .fl_req (), .fl_addr (lut_fl_addr), .fl_valid (1'b1), .fl_data (lut_fl_data),
        .m_axi_awid (m7_awid), .m_axi_awaddr (m7_awaddr), .m_axi_awlen (m7_awlen),
        .m_axi_awsize (m7_awsize), .m_axi_awburst (m7_awburst),
        .m_axi_awvalid (m7_awvalid), .m_axi_awready (m7_awready),
        .m_axi_wdata (m7_wdata), .m_axi_wstrb (m7_wstrb), .m_axi_wlast (m7_wlast),
        .m_axi_wvalid (m7_wvalid), .m_axi_wready (m7_wready),
        .m_axi_bid (m7_bid), .m_axi_bresp (m7_bresp), .m_axi_bvalid (m7_bvalid),
        .m_axi_bready (m7_bready)
    );

    // ------------------------------------------------------------------
    // AXI4 interconnect: 8 masters -> DDR (single slave), 256-bit, ID8
    //   master 0 = DDR zero-fill init, master 1 = SGM input DMA,
    //   master 2 = rectification engine (read RAW/LUT, write CORR),
    //   master 3 = pseudo-colour writer (read CORR masks, write PSEUDO),
    //   master 4 = display line fetch (read RAW_L/RAW_R/PSEUDO rows),
    //   master 5 = camera 1 raw frame writer (RAW_CAM0 slots), master 6 = camera 2 (RAW_CAM1)
    // ------------------------------------------------------------------
    wire [8*8-1:0]   ic_awid;
    wire [8*30-1:0]  ic_awaddr;
    wire [8*8-1:0]   ic_awlen;
    wire [8*3-1:0]   ic_awsize;
    wire [8*2-1:0]   ic_awburst;
    wire [8-1:0]     ic_awvalid;
    wire [8-1:0]     ic_awready;
    wire [8*256-1:0] ic_wdata;
    wire [8*32-1:0]  ic_wstrb;
    wire [8-1:0]     ic_wlast;
    wire [8-1:0]     ic_wvalid;
    wire [8-1:0]     ic_wready;
    wire [8*8-1:0]   ic_bid;
    wire [8*2-1:0]   ic_bresp;
    wire [8-1:0]     ic_bvalid;
    wire [8-1:0]     ic_bready;
    wire [8*8-1:0]   ic_arid;
    wire [8*30-1:0]  ic_araddr;
    wire [8*8-1:0]   ic_arlen;
    wire [8*3-1:0]   ic_arsize;
    wire [8*2-1:0]   ic_arburst;
    wire [8-1:0]     ic_arvalid;
    wire [8-1:0]     ic_arready;
    wire [8*8-1:0]   ic_rid;
    wire [8*256-1:0] ic_rdata;
    wire [8*2-1:0]   ic_rresp;
    wire [8-1:0]     ic_rlast;
    wire [8-1:0]     ic_rvalid;
    wire [8-1:0]     ic_rready;

    // slave-side packing: {master7, master6, master5, master4, master3, master2, master1, master0}
    assign ic_awid    = {m7_awid,   m6_awid,      m5_awid,     8'd0,      m3_awid,     m2_awid,     8'd0,        m0_awid};
    assign ic_awaddr  = {m7_awaddr, m6_awaddr,    m5_awaddr,   30'd0,     m3_awaddr,   m2_awaddr,   30'd0,       m0_awaddr};
    assign ic_awlen   = {m7_awlen,  m6_awlen,     m5_awlen,    8'd0,      m3_awlen,    m2_awlen,    8'd0,        m0_awlen};
    assign ic_awsize  = {m7_awsize, m6_awsize,    m5_awsize,   3'd0,      m3_awsize,   m2_awsize,   3'd0,        m0_awsize};
    assign ic_awburst = {m7_awburst,m6_awburst,   m5_awburst,  2'd0,      m3_awburst,  m2_awburst,  2'd0,        m0_awburst};
    assign ic_awvalid = {m7_awvalid,m6_awvalid,   m5_awvalid,  1'b0,      m3_awvalid,  m2_awvalid,  1'b0,        m0_awvalid};
    assign ic_wdata   = {m7_wdata,  m6_wdata,     m5_wdata,    256'd0,    m3_wdata,    m2_wdata,    256'd0,      m0_wdata};
    assign ic_wstrb   = {m7_wstrb,  m6_wstrb,     m5_wstrb,    32'd0,     m3_wstrb,    m2_wstrb,    32'd0,       m0_wstrb};
    assign ic_wlast   = {m7_wlast,  m6_wlast,     m5_wlast,    1'b0,      m3_wlast,    m2_wlast,    1'b0,        m0_wlast};
    assign ic_wvalid  = {m7_wvalid, m6_wvalid,    m5_wvalid,   1'b0,      m3_wvalid,   m2_wvalid,   1'b0,        m0_wvalid};
    assign ic_bready  = {m7_bready, m6_bready, m5_bready,   1'b0,        m3_bready, m2_bready,   1'b0,        m0_bready};
    assign ic_arid    = {8'd0,      8'd0,        8'd0,        m4_arid,   m3_arid,     m2_arid,     m1_arid,     8'd0};
    assign ic_araddr  = {30'd0,     30'd0,       30'd0,       m4_araddr, m3_araddr,   m2_araddr,   m1_araddr,   30'd0};
    assign ic_arlen   = {8'd0,      8'd0,        8'd0,        m4_arlen,  m3_arlen,    m2_arlen,    m1_arlen,    8'd0};
    assign ic_arsize  = {3'd0,      3'd0,        3'd0,        m4_arsize, m3_arsize,   m2_arsize,   m1_arsize,   3'd0};
    assign ic_arburst = {2'd0,      2'd0,        2'd0,        m4_arburst,m3_arburst,  m2_arburst,  m1_arburst,  2'd0};
    assign ic_arvalid = {1'b0,      1'b0,        1'b0,        m4_arvalid,m3_arvalid,  m2_arvalid,  m1_arvalid,  1'b0};
    assign ic_rready  = {1'b0,      1'b0,        1'b0,        m4_rready, m3_rready,   m2_rready,   m1_rready,   1'b0};

    // master-side (slave -> master) de-packing
    assign m0_awready = ic_awready[0];
    assign m0_wready  = ic_wready[0];
    assign m0_bid     = ic_bid[7:0];
    assign m0_bresp   = ic_bresp[1:0];
    assign m0_bvalid  = ic_bvalid[0];
    assign m1_arready = ic_arready[1];
    assign m1_rdata   = ic_rdata[511:256];
    assign m1_rid     = ic_rid[15:8];
    assign m1_rresp   = ic_rresp[3:2];
    assign m1_rlast   = ic_rlast[1];
    assign m1_rvalid  = ic_rvalid[1];
    assign m2_awready = ic_awready[2];
    assign m2_wready  = ic_wready[2];
    assign m2_bid     = ic_bid[23:16];
    assign m2_bresp   = ic_bresp[5:4];
    assign m2_bvalid  = ic_bvalid[2];
    assign m2_arready = ic_arready[2];
    assign m2_rdata   = ic_rdata[767:512];
    assign m2_rid     = ic_rid[23:16];
    assign m2_rresp   = ic_rresp[5:4];
    assign m2_rlast   = ic_rlast[2];
    assign m2_rvalid  = ic_rvalid[2];
    assign m3_awready = ic_awready[3];
    assign m3_wready  = ic_wready[3];
    assign m3_bid     = ic_bid[31:24];
    assign m3_bresp   = ic_bresp[7:6];
    assign m3_bvalid  = ic_bvalid[3];
    assign m3_arready = ic_arready[3];
    assign m3_rdata   = ic_rdata[1023:768];
    assign m3_rid     = ic_rid[31:24];
    assign m3_rresp   = ic_rresp[7:6];
    assign m3_rlast   = ic_rlast[3];
    assign m3_rvalid  = ic_rvalid[3];
    assign m4_arready = ic_arready[4];
    assign m4_rdata   = ic_rdata[1279:1024];
    assign m4_rid     = ic_rid[39:32];
    assign m4_rresp   = ic_rresp[9:8];
    assign m4_rlast   = ic_rlast[4];
    assign m4_rvalid  = ic_rvalid[4];

    // masters 5/6 (camera raw writers): write channels only
    assign m5_awready = ic_awready[5];
    assign m5_wready  = ic_wready[5];
    assign m5_bid     = ic_bid[47:40];
    assign m5_bresp   = ic_bresp[11:10];
    assign m5_bvalid  = ic_bvalid[5];
    assign m6_awready = ic_awready[6];
    assign m6_wready  = ic_wready[6];
    assign m6_bid     = ic_bid[55:48];
    assign m6_bresp   = ic_bresp[13:12];
    assign m6_bvalid  = ic_bvalid[6];
    assign m7_awready = ic_awready[7];
    assign m7_wready  = ic_wready[7];
    assign m7_bid     = ic_bid[63:56];
    assign m7_bresp   = ic_bresp[15:14];
    assign m7_bvalid  = ic_bvalid[7];

    // Interconnect sideband outputs are intentionally left unconnected
    // (named port connections below use `()`).

    axi_interconnect #(
        .S_COUNT          (8),
        .M_COUNT          (1),
        .DATA_WIDTH       (256),
        .ADDR_WIDTH       (30),
        .STRB_WIDTH       (32),
        .ID_WIDTH         (8),
        .M_REGIONS        (1),
        .M_BASE_ADDR      (0),
        .M_ADDR_WIDTH     (32'd30),
        .M_CONNECT_READ   (8'b11111111),
        .M_CONNECT_WRITE  (8'b11111111),
        .M_SECURE         (1'b0)
    ) u_axi_ic (
        .clk            (aclk125),
        .rst            (!rst125_n),
        .s_axi_awid     (ic_awid),
        .s_axi_awaddr   (ic_awaddr),
        .s_axi_awlen    (ic_awlen),
        .s_axi_awsize   (ic_awsize),
        .s_axi_awburst  (ic_awburst),
        .s_axi_awlock   (8'b00000000),
        .s_axi_awcache  (32'b0),
        .s_axi_awprot   (24'b0),
        .s_axi_awqos    (32'b0),
        .s_axi_awuser   (8'b00000000),
        .s_axi_awvalid  (ic_awvalid),
        .s_axi_awready  (ic_awready),
        .s_axi_wdata    (ic_wdata),
        .s_axi_wstrb    (ic_wstrb),
        .s_axi_wlast    (ic_wlast),
        .s_axi_wuser    (8'b00000000),
        .s_axi_wvalid   (ic_wvalid),
        .s_axi_wready   (ic_wready),
        .s_axi_bid      (ic_bid),
        .s_axi_bresp    (ic_bresp),
        .s_axi_buser    (),
        .s_axi_bvalid   (ic_bvalid),
        .s_axi_bready   (ic_bready),
        .s_axi_arid     (ic_arid),
        .s_axi_araddr   (ic_araddr),
        .s_axi_arlen    (ic_arlen),
        .s_axi_arsize   (ic_arsize),
        .s_axi_arburst  (ic_arburst),
        .s_axi_arlock   (8'b00000000),
        .s_axi_arcache  (32'b0),
        .s_axi_arprot   (24'b0),
        .s_axi_arqos    (32'b0),
        .s_axi_aruser   (8'b00000000),
        .s_axi_arvalid  (ic_arvalid),
        .s_axi_arready  (ic_arready),
        .s_axi_rid      (ic_rid),
        .s_axi_rdata    (ic_rdata),
        .s_axi_rresp    (ic_rresp),
        .s_axi_rlast    (ic_rlast),
        .s_axi_ruser    (),
        .s_axi_rvalid   (ic_rvalid),
        .s_axi_rready   (ic_rready),
        .m_axi_awid     (ddr_awid),
        .m_axi_awaddr   (ddr_awaddr),
        .m_axi_awlen    (ddr_awlen),
        .m_axi_awsize   (ddr_awsize),
        .m_axi_awburst  (ddr_awburst),
        .m_axi_awlock   (),
        .m_axi_awcache  (),
        .m_axi_awprot   (),
        .m_axi_awqos    (),
        .m_axi_awregion (),
        .m_axi_awuser   (),
        .m_axi_awvalid  (ddr_awvalid),
        .m_axi_awready  (ddr_awready),
        .m_axi_wdata    (ddr_wdata),
        .m_axi_wstrb    (ddr_wstrb),
        .m_axi_wlast    (ddr_wlast),
        .m_axi_wuser    (),
        .m_axi_wvalid   (ddr_wvalid),
        .m_axi_wready   (ddr_wready),
        .m_axi_bid      (ddr_bid),
        .m_axi_bresp    (ddr_bresp),
        .m_axi_buser    (),
        .m_axi_bvalid   (ddr_bvalid),
        .m_axi_bready   (ddr_bready),
        .m_axi_arid     (ddr_arid),
        .m_axi_araddr   (ddr_araddr),
        .m_axi_arlen    (ddr_arlen),
        .m_axi_arsize   (ddr_arsize),
        .m_axi_arburst  (ddr_arburst),
        .m_axi_arlock   (),
        .m_axi_arcache  (),
        .m_axi_arprot   (),
        .m_axi_arqos    (),
        .m_axi_arregion (),
        .m_axi_aruser   (),
        .m_axi_arvalid  (ddr_arvalid),
        .m_axi_arready  (ddr_arready),
        .m_axi_rid      (ddr_rid),
        .m_axi_rdata    (ddr_rdata),
        .m_axi_rresp    (ddr_rresp),
        .m_axi_rlast    (ddr_rlast),
        .m_axi_ruser    (),
        .m_axi_rvalid   (ddr_rvalid),
        .m_axi_rready   (ddr_rready)
    );

    // ------------------------------------------------------------------
    // UART v1 command shell + statistics counters (100 MHz control domain)
    // ------------------------------------------------------------------
    // Control-domain reset is independent of DDR init so that the UART shell
    // is usable early (SOC_SPEC 13.1); PLL lock is still required for aclk100.
    logic rst_ctrl_n;
    soc_reset_sync u_rst_ctrl (
        .clk    (aclk100),
        .arst_n (rst_board & pll_sys_lock),
        .rst_n  (rst_ctrl_n)
    );

    // quasi-static status signals from the 125 MHz domain
    logic ddr_init_done_c, fill_busy_c, in_dma_busy_c, rect_busy_c;
    logic rect_done_c1, rect_done_c2, rect_done_c3;
    logic disp_lock_c;
    logic lut_valid_c;
    logic cand_c1, cand_c2;
    always_ff @(posedge aclk100 or negedge rst_ctrl_n) begin
        if (!rst_ctrl_n) begin
            ddr_init_done_c <= 1'b0;
            fill_busy_c     <= 1'b0;
            in_dma_busy_c   <= 1'b0;
            rect_busy_c     <= 1'b0;
            rect_done_c1    <= 1'b0;
            rect_done_c2    <= 1'b0;
            rect_done_c3    <= 1'b0;
            disp_lock_c     <= 1'b0;
            lut_valid_c     <= 1'b0;
            cand_c1         <= 1'b0;
            cand_c2         <= 1'b0;
        end else begin
            ddr_init_done_c <= ddr_init_done;
            fill_busy_c     <= fill_busy;
            in_dma_busy_c   <= in_dma_busy;
            rect_busy_c     <= rect_busy;
            rect_done_c1    <= rect_done_q;
            rect_done_c2    <= rect_done_c1;
            rect_done_c3    <= rect_done_c2;
            disp_lock_c     <= pll_disp_lock;
            lut_valid_c     <= lut_valid;
            cand_c1         <= mgr_cand_valid;
            cand_c2         <= cand_c1;
        end
    end

    wire bus_err_level = fill_err | in_dma_err | sink_err | rect_err | disp_err | br_err_flags[0] | cam1_dma_err | cam2_dma_err;
    wire sgm_err_level = br_err_flags[1] | br_err_flags[2] | br_err_flags[4];
    logic bus_err_q, sgm_err_q, br_busy_q;
    always_ff @(posedge aclk100 or negedge rst_ctrl_n) begin
        if (!rst_ctrl_n) begin
            bus_err_q <= 1'b0;
            sgm_err_q <= 1'b0;
            br_busy_q <= 1'b0;
        end else begin
            bus_err_q <= bus_err_level;
            sgm_err_q <= sgm_err_level;
            br_busy_q <= br_busy;
        end
    end
    wire ev_bus_err     = bus_err_level & ~bus_err_q;
    wire ev_sgm_err     = sgm_err_level & ~sgm_err_q;
    // sgm_done = complete pseudo-colour frame committed to DDR
    logic sink_done_q, sink_done_c1, sink_done_c2, sink_done_c3;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) sink_done_q <= 1'b0;
        else if (sink_done) sink_done_q <= 1'b1;
    end
    always_ff @(posedge aclk100 or negedge rst_ctrl_n) begin
        if (!rst_ctrl_n) begin
            sink_done_c1 <= 1'b0; sink_done_c2 <= 1'b0; sink_done_c3 <= 1'b0;
        end else begin
            sink_done_c1 <= sink_done_q; sink_done_c2 <= sink_done_c1; sink_done_c3 <= sink_done_c2;
        end
    end

    wire [10:0] cmd_status_bits;
    wire [15:0] cmd_err_flags;
    wire [31:0] st_rxL, st_rxR, st_paired, st_rej_window, st_drop_busy, st_drop_superseded;
    wire [31:0] st_rect_done, st_sgm_started, st_sgm_done, st_aborts;
    wire [31:0] st_cam_ovfL, st_cam_ovfR, st_raw_starve, st_bus_err;

    // [10]candidate [9]rect_busy [8]busy [7]sgm_ready [6]lut [5]hdmi [4]camR
    // [3]camL [2]ddr [1]init [0]run
    assign cmd_status_bits = {
        cand_c2,                                   // candidate
        rect_busy_c,                               // rect_busy
        (br_busy | fill_busy_c | in_dma_busy_c | rect_busy_c),   // busy
        sgm_ready,                                 // sgm_ready
        lut_valid_c,                               // lut (header + both LUT CRC32 OK)
        disp_lock_c,                               // hdmi (display PLL lock / TMDS ready)
        cam2_init_done,                            // camR (SCCB init done)
        cam1_init_done,                            // camL (SCCB init done)
        ddr_init_done_c,                           // ddr
        (ddr_init_done_c & sgm_ready & lut_valid_c), // init (DDR + SGM + LUT ready)
        cmd_compute_enabled                        // run
    };

    // SOC_SPEC 13.3 sticky error bits
    wire [15:0] err_set_w;
    assign err_set_w[0]     = 1'b0;                                  // ERR_DDR_INIT (not implemented)
    assign err_set_w[1]     = cam1_init_err | cam2_init_err;         // ERR_CAM_INIT
    assign err_set_w[2]     = ev_cam_ovfL | ev_cam_ovfR;             // ERR_CAM_OVF
    assign err_set_w[3]     = stat_evt_dst[0];                       // ERR_RAW_STARVE
    assign err_set_w[4]     = lut_err_hdr;                           // ERR_LUT_HDR
    assign err_set_w[5]     = lut_err_crc;                           // ERR_LUT_CRC
    assign err_set_w[6]     = bus_err_level;                         // ERR_BUS
    assign err_set_w[7]     = sgm_err_level;                         // ERR_SGM
    assign err_set_w[8]     = rect_err;                              // ERR_RECT
    assign err_set_w[9]     = sink_err;                              // ERR_DISP_BUF
    assign err_set_w[15:10] = 6'd0;

    soc_stats u_stats (
        .clk                (aclk100),
        .rst_n              (rst_ctrl_n),
        .clrstat            (cmd_clrstat_pulse),
        .err_set            (err_set_w),
        .ev_rxL             (ev_rxL),
        .ev_rxR             (ev_rxR),
        .ev_paired          (stat_evt_dst[4]),
        .ev_rej_window      (stat_evt_dst[3]),
        .ev_drop_busy       (stat_evt_dst[2]),
        .ev_drop_superseded (stat_evt_dst[1]),
        .ev_rect_done       (stat_evt_dst[7]),
        .ev_sgm_started     (stat_evt_dst[6]),
        .ev_sgm_done        (stat_evt_dst[5]),
        .ev_abort           (cmd_abort_pulse),
        .ev_cam_ovfL        (ev_cam_ovfL),
        .ev_cam_ovfR        (ev_cam_ovfR),
        .ev_raw_starve      (stat_evt_dst[0]),
        .ev_bus_err         (ev_bus_err),
        .st_rxL             (st_rxL),
        .st_rxR             (st_rxR),
        .st_paired          (st_paired),
        .st_rej_window      (st_rej_window),
        .st_drop_busy       (st_drop_busy),
        .st_drop_superseded (st_drop_superseded),
        .st_rect_done       (st_rect_done),
        .st_sgm_started     (st_sgm_started),
        .st_sgm_done        (st_sgm_done),
        .st_aborts          (st_aborts),
        .st_cam_ovfL        (st_cam_ovfL),
        .st_cam_ovfR        (st_cam_ovfR),
        .st_raw_starve      (st_raw_starve),
        .st_bus_err         (st_bus_err),
        .err_flags          (cmd_err_flags)
    );

    soc_cmd_shell #(.CLK_HZ(100_000_000), .BAUD(115_200)) u_cmd_shell (
        .clk             (aclk100),
        .rst_n           (rst_ctrl_n),
        .uart_rxd        (uart_rxd),
        .uart_txd        (uart_txd),
        .status_bits     (cmd_status_bits),
        .err_flags       (cmd_err_flags),
        .st_rxL          (st_rxL),
        .st_rxR          (st_rxR),
        .st_paired       (st_paired),
        .st_rej_window   (st_rej_window),
        .st_drop_busy    (st_drop_busy),
        .st_drop_superseded (st_drop_superseded),
        .st_rect_done    (st_rect_done),
        .st_sgm_started  (st_sgm_started),
        .st_sgm_done     (st_sgm_done),
        .st_aborts       (st_aborts),
        .st_cam_ovfL     (st_cam_ovfL),
        .st_cam_ovfR     (st_cam_ovfR),
        .st_raw_starve   (st_raw_starve),
        .st_bus_err      (st_bus_err),
        .last_dt_ms      (lastdt_c2),
        .window_ms       (cmd_window_ms),
        .compute_enabled (cmd_compute_enabled),
        .mon_en          (cmd_mon_en),
        .clrstat_pulse   (cmd_clrstat_pulse),
        .start_pulse     (cmd_start_pulse),
        .stop_pulse      (cmd_stop_pulse),
        .abort_pulse     (cmd_abort_pulse)
    );

    // ------------------------------------------------------------------
    // Board I/O
    // ------------------------------------------------------------------
    assign led[0]   = ddr_init_done;
    assign led[1]   = pll_sys_lock;
    assign led[2]   = pll_disp_lock;
    logic led3_q;
    always_ff @(posedge aclk125 or negedge rst125_n) begin
        if (!rst125_n) led3_q <= 1'b0;
        else           led3_q <= sink_done_q | sgm_ready;
    end
    assign led[3]   = led3_q;

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, ddr_pll_lock, ddrphy_cpd_lock, pix_clk148m5,
                       tmds_clk742m5, fill_busy, fill_err, in_dma_busy, in_dma_done,
                       in_dma_err, br_busy, br_frame_done, br_err_flags[7:5], br_err_flags[3],
                       sink_busy, sink_err, fill_done_q,
                       cmd_window_ms, cmd_mon_en, cmd_start_pulse, cmd_stop_pulse,
                       ev_sgm_err};
    /* verilator lint_on UNUSED */
endmodule
