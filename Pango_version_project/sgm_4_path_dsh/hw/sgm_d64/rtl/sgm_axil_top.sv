//============================================================================
// sgm_axil_top.sv  (dual-clock PG2L50H-FBG484 deployment top)
//
// Clock domains:
//   aclk    : AXI4-Lite slave, sgm_axil_ctrl, input-FIFO write side,
//             output-FIFO read side.  This is the SoC bus clock.
//   sgm_clk : sgm_datapath (census -> core -> backend), input-FIFO read side,
//             output-FIFO write side.  This is the SGM pixel/core clock.
//
// The only crossings are:
//   * input  async FIFO (16-bit pixel beats)   aclk -> sgm_clk
//   * output async FIFO (64-bit result words)  sgm_clk -> aclk
//   * start/abort toggle synchronizers         aclk -> sgm_clk
//   * configuration 2-FF synchronizers         aclk -> sgm_clk
//   * busy/done/error 2-FF synchronizers       sgm_clk -> aclk
//
// The AXI bus is therefore not timed against the SGM core clock.  It only
// experiences normal FIFO-full back-pressure.  The top exposes a single
// 32-bit AXI4-Lite slave (register map in sgm_axil_ctrl.sv).
//============================================================================
module sgm_axil_top #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    // Deployment build: D=64 (covers the ~53.9 px foreground range).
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
    localparam int SUB_FRAC_BITS = 4;

    // ------------------------------------------------------------------
    // Core-domain reset: asynchronous assertion, synchronous release
    // ------------------------------------------------------------------
    logic [1:0] sgm_rst_sync;
    logic       sgm_rstn;
    always_ff @(posedge sgm_clk or negedge aresetn) begin
        if (!aresetn)
            sgm_rst_sync <= 2'b00;
        else
            sgm_rst_sync <= {sgm_rst_sync[0], 1'b1};
    end
    assign sgm_rstn = sgm_rst_sync[1];

    // FIFO flush on ABORT: stretched AXI flush resets both async-FIFO sides.
    logic        ctrl_abort_pulse;
    logic [5:0] flush_cnt_axi;
    logic       fifo_flush_axi, fifo_flush_core;
    logic       flush_s1, flush_s2;
    logic       in_fifo_wr_rst_n, in_fifo_rd_rst_n;
    logic       out_fifo_wr_rst_n, out_fifo_rd_rst_n;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn)
            flush_cnt_axi <= 6'd0;
        else if (ctrl_abort_pulse)
            flush_cnt_axi <= 6'd32;
        else if (flush_cnt_axi != 6'd0)
            flush_cnt_axi <= flush_cnt_axi - 6'd1;
    end
    assign fifo_flush_axi = (flush_cnt_axi != 6'd0);
    always_ff @(posedge sgm_clk or negedge sgm_rstn) begin
        if (!sgm_rstn) begin
            flush_s1 <= 1'b0;
            flush_s2 <= 1'b0;
        end else begin
            flush_s1 <= fifo_flush_axi;
            flush_s2 <= flush_s1;
        end
    end
    assign fifo_flush_core = flush_s2;
    assign in_fifo_wr_rst_n  = aresetn  && !fifo_flush_axi;
    assign out_fifo_rd_rst_n = aresetn  && !fifo_flush_axi;
    assign in_fifo_rd_rst_n  = sgm_rstn && !fifo_flush_core;
    assign out_fifo_wr_rst_n = sgm_rstn && !fifo_flush_core;

    // ------------------------------------------------------------------
    // AXI-domain controller and its local stream/control nets
    // ------------------------------------------------------------------
    logic        ctrl_start_pulse;
    logic [7:0]  ctrl_conf_thresh;
    logic [3:0]  ctrl_backend_cfg;
    logic [11:0] ctrl_fill_max_dist;
    logic        ctrl_in_valid, ctrl_in_ready;
    logic [15:0] ctrl_in_data;
    logic        ctrl_out_valid, ctrl_out_ready;
    logic [63:0] ctrl_out_data;
    logic        ctrl_busy_axi;
    logic        ctrl_done_axi;
    logic [7:0]  ctrl_err_axi;

    logic        in_fifo_wr_en;
    logic        in_fifo_full;
    assign in_fifo_wr_en = ctrl_in_valid && ctrl_in_ready;
    assign ctrl_in_ready = !in_fifo_full && !fifo_flush_axi;

    logic        out_fifo_valid_axi;
    logic [63:0] out_fifo_data_axi;
    assign ctrl_out_valid = out_fifo_valid_axi;
    assign ctrl_out_data  = out_fifo_data_axi;

    sgm_axil_ctrl #(
        .IMG_WIDTH             (IMG_WIDTH),
        .IMG_HEIGHT            (IMG_HEIGHT),
        .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
        .CONF_THRESH_DEFAULT   (CONF_THRESH_DEFAULT)
    ) u_ctrl (
        .aclk            (aclk),
        .aresetn         (aresetn),
        .s_axil_awaddr   (s_axil_awaddr),
        .s_axil_awprot   (s_axil_awprot),
        .s_axil_awvalid  (s_axil_awvalid),
        .s_axil_awready  (s_axil_awready),
        .s_axil_wdata    (s_axil_wdata),
        .s_axil_wstrb    (s_axil_wstrb),
        .s_axil_wvalid   (s_axil_wvalid),
        .s_axil_wready   (s_axil_wready),
        .s_axil_bresp    (s_axil_bresp),
        .s_axil_bvalid   (s_axil_bvalid),
        .s_axil_bready   (s_axil_bready),
        .s_axil_araddr   (s_axil_araddr),
        .s_axil_arprot   (s_axil_arprot),
        .s_axil_arvalid  (s_axil_arvalid),
        .s_axil_arready  (s_axil_arready),
        .s_axil_rdata    (s_axil_rdata),
        .s_axil_rresp    (s_axil_rresp),
        .s_axil_rvalid   (s_axil_rvalid),
        .s_axil_rready   (s_axil_rready),
        .dp_start        (ctrl_start_pulse),
        .dp_abort        (ctrl_abort_pulse),
        .conf_thresh     (ctrl_conf_thresh),
        .backend_cfg     (ctrl_backend_cfg),
        .fill_max_dist   (ctrl_fill_max_dist),
        .dp_busy         (ctrl_busy_axi),
        .dp_done         (ctrl_done_axi),
        .dp_err_flags    (ctrl_err_axi),
        .dp_in_valid     (ctrl_in_valid),
        .dp_in_ready     (ctrl_in_ready),
        .dp_in_data      (ctrl_in_data),
        .dp_out_valid    (ctrl_out_valid),
        .dp_out_ready    (ctrl_out_ready),
        .dp_out_data     (ctrl_out_data)
    );

    // ------------------------------------------------------------------
    // Input async FIFO: AXI aclk -> SGM sgm_clk (16-bit pixel beats)
    // ------------------------------------------------------------------
    logic        in_fifo_valid_core;
    logic [15:0] in_fifo_data_core;
    logic        dp_in_ready_core;
    logic        in_fifo_pop_core;
    assign in_fifo_pop_core = in_fifo_valid_core && dp_in_ready_core;

    sgm_async_fifo_fwft #(.DW(16), .AW(9)) u_in_fifo (
        .wr_clk   (aclk),
        .wr_rst_n (in_fifo_wr_rst_n),
        .wr_en    (in_fifo_wr_en),
        .wr_data  (ctrl_in_data),
        .wr_full  (in_fifo_full),
        .rd_clk   (sgm_clk),
        .rd_rst_n (in_fifo_rd_rst_n),
        .rd_valid (in_fifo_valid_core),
        .rd_data  (in_fifo_data_core),
        .rd_pop   (in_fifo_pop_core)
    );

    // ------------------------------------------------------------------
    // Output async FIFO: SGM sgm_clk -> AXI aclk (64-bit result words)
    // ------------------------------------------------------------------
    logic        dp_out_valid_core, dp_out_ready_core;
    logic [63:0] dp_out_data_core;
    logic        out_fifo_full;
    logic        out_fifo_wr_en;
    assign out_fifo_wr_en  = dp_out_valid_core && !out_fifo_full;
    assign dp_out_ready_core = !out_fifo_full;

    sgm_async_fifo_fwft #(.DW(64), .AW(9)) u_out_fifo (
        .wr_clk   (sgm_clk),
        .wr_rst_n (out_fifo_wr_rst_n),
        .wr_en    (out_fifo_wr_en),
        .wr_data  (dp_out_data_core),
        .wr_full  (out_fifo_full),
        .rd_clk   (aclk),
        .rd_rst_n (out_fifo_rd_rst_n),
        .rd_valid (out_fifo_valid_axi),
        .rd_data  (out_fifo_data_axi),
        .rd_pop   (ctrl_out_ready)
    );

    // ------------------------------------------------------------------
    // Control CDC: start/abort toggle aclk -> sgm_clk
    // ------------------------------------------------------------------
    logic start_tgl_axi, abort_tgl_axi;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            start_tgl_axi <= 1'b0;
            abort_tgl_axi <= 1'b0;
        end else begin
            if (ctrl_start_pulse)
                start_tgl_axi <= ~start_tgl_axi;
            if (ctrl_abort_pulse)
                abort_tgl_axi <= ~abort_tgl_axi;
        end
    end

    logic start_s1, start_s2, start_s3;
    logic abort_s1, abort_s2, abort_s3;
    always_ff @(posedge sgm_clk or negedge sgm_rstn) begin
        if (!sgm_rstn) begin
            start_s1 <= 1'b0; start_s2 <= 1'b0; start_s3 <= 1'b0;
            abort_s1 <= 1'b0; abort_s2 <= 1'b0; abort_s3 <= 1'b0;
        end else begin
            start_s1 <= start_tgl_axi; start_s2 <= start_s1; start_s3 <= start_s2;
            abort_s1 <= abort_tgl_axi; abort_s2 <= abort_s1; abort_s3 <= abort_s2;
        end
    end
    logic start_edge_core, abort_edge_core;
    assign start_edge_core = start_s2 ^ start_s3;
    assign abort_edge_core = abort_s2 ^ abort_s3;

    // Sample configuration on START in the AXI domain so CSR writes during
    // BUSY cannot change the frame that is already running.
    logic [7:0]  conf_hold_axi;
    logic [3:0]  cfg_hold_axi;
    logic [11:0] fmd_hold_axi;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            conf_hold_axi <= CONF_THRESH_DEFAULT;
            cfg_hold_axi  <= 4'b0011;
            fmd_hold_axi  <= 12'd0;
        end else if (ctrl_start_pulse) begin
            conf_hold_axi <= ctrl_conf_thresh;
            cfg_hold_axi  <= ctrl_backend_cfg;
            fmd_hold_axi  <= ctrl_fill_max_dist;
        end
    end

    // Configuration 2-FF synchronizers; captured on the synchronized start edge.
    logic [7:0]  conf_s1, conf_s2;
    logic [3:0]  cfg_s1, cfg_s2;
    logic [11:0] fmd_s1, fmd_s2;
    always_ff @(posedge sgm_clk or negedge sgm_rstn) begin
        if (!sgm_rstn) begin
            conf_s1 <= CONF_THRESH_DEFAULT; conf_s2 <= CONF_THRESH_DEFAULT;
            cfg_s1  <= 4'b0011;             cfg_s2  <= 4'b0011;
            fmd_s1  <= 12'd0;               fmd_s2  <= 12'd0;
        end else begin
            conf_s1 <= conf_hold_axi; conf_s2 <= conf_s1;
            cfg_s1  <= cfg_hold_axi; cfg_s2  <= cfg_s1;
            fmd_s1  <= fmd_hold_axi; fmd_s2 <= fmd_s1;
        end
    end

    logic [7:0]  core_conf_thresh;
    logic [3:0]  core_backend_cfg;
    logic [11:0] core_fill_max_dist;
    logic        core_start_pulse, core_abort_pulse;
    always_ff @(posedge sgm_clk or negedge sgm_rstn) begin
        if (!sgm_rstn) begin
            core_start_pulse <= 1'b0;
            core_abort_pulse <= 1'b0;
            core_conf_thresh <= CONF_THRESH_DEFAULT;
            core_backend_cfg <= 4'b0011;
            core_fill_max_dist <= 12'd0;
        end else begin
            core_start_pulse <= 1'b0;
            core_abort_pulse <= 1'b0;
            if (start_edge_core) begin
                core_start_pulse  <= 1'b1;
                core_conf_thresh  <= conf_s2;
                core_backend_cfg  <= cfg_s2;
                core_fill_max_dist<= fmd_s2;
            end
            if (abort_edge_core) begin
                core_abort_pulse <= 1'b1;
            end
        end
    end

    // Core done sticky level, then edge-detect in the AXI domain.
    logic dp_busy_core, dp_done_core;
    logic [7:0] dp_err_core;
    logic core_done_sticky;
    always_ff @(posedge sgm_clk or negedge sgm_rstn) begin
        if (!sgm_rstn)
            core_done_sticky <= 1'b0;
        else if (core_start_pulse || core_abort_pulse)
            core_done_sticky <= 1'b0;
        else if (dp_done_core)
            core_done_sticky <= 1'b1;
    end

    // Status synchronizers sgm_clk -> aclk.
    logic busy_s1, busy_s2;
    logic done_s1, done_s2, done_s3;
    logic [7:0] err_s1, err_s2;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            busy_s1 <= 1'b0; busy_s2 <= 1'b0;
            done_s1 <= 1'b0; done_s2 <= 1'b0; done_s3 <= 1'b0;
            err_s1 <= 8'd0; err_s2 <= 8'd0;
        end else begin
            busy_s1 <= dp_busy_core; busy_s2 <= busy_s1;
            done_s1 <= core_done_sticky; done_s2 <= done_s1; done_s3 <= done_s2;
            err_s1 <= dp_err_core; err_s2 <= err_s1;
        end
    end
    assign ctrl_busy_axi = busy_s2;
    assign ctrl_err_axi  = err_s2;
    assign ctrl_done_axi = done_s2 && !done_s3;

    // ------------------------------------------------------------------
    // Core-domain datapath
    // ------------------------------------------------------------------
    sgm_datapath #(
        .IMG_WIDTH             (IMG_WIDTH),
        .IMG_HEIGHT            (IMG_HEIGHT),
        .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
        .SGM_P1                (SGM_P1),
        .SGM_P2                (SGM_P2),
        .SGM_INVALID_COST      (SGM_INVALID_COST),
        .SUB_FRAC_BITS         (SUB_FRAC_BITS),
        .USE_FPGA_BACKEND      (USE_FPGA_BACKEND),
        .USE_FPGA_CENSUS       (USE_FPGA_BACKEND)
    ) u_datapath (
        .clk           (sgm_clk),
        .rst_n         (sgm_rstn),
        .start         (core_start_pulse),
        .abort         (core_abort_pulse),
        .conf_thresh   (core_conf_thresh),
        .backend_cfg   (core_backend_cfg),
        .fill_max_dist (core_fill_max_dist),
        .busy          (dp_busy_core),
        .in_valid      (in_fifo_valid_core),
        .in_ready      (dp_in_ready_core),
        .in_data       (in_fifo_data_core),
        .out_valid     (dp_out_valid_core),
        .out_ready     (dp_out_ready_core),
        .out_data      (dp_out_data_core),
        .done          (dp_done_core),
        .err_flags     (dp_err_core)
    );

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused;
    assign _unused = &{1'b0, s_axil_awprot, s_axil_arprot, sgm_rst_sync[0]};
    /* verilator lint_on UNUSEDSIGNAL */

endmodule
