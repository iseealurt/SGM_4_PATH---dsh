//============================================================================
// sgm_datapath_dualclk.sv
// Clock-domain-decoupled wrapper around sgm_datapath.
//
// External interface is synchronous to the AXI/bus clock `aclk` and has the
// same stream/control meaning as sgm_datapath.  The SGM algorithm itself runs
// on `sgm_clk`.  Crossings:
//   * 16-bit pixel stream : aclk -> sgm_clk async FIFO (512 entries)
//   * 64-bit result stream: sgm_clk -> aclk async FIFO (512 entries)
//   * start/abort toggles, configuration 2-FF synchronizers
//   * busy/done/error status synchronizers
// `aresetn` asynchronously resets both domains; the sgm_clk reset is released
// synchronously by a two-flop reset synchronizer.
//============================================================================
module sgm_datapath_dualclk #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 5,
    parameter int SGM_P1                = 3,
    parameter int SGM_P2                = 24,
    parameter int SGM_INVALID_COST      = 48,
    parameter int SUB_FRAC_BITS         = 4,
    parameter int CONF_THRESH_DEFAULT   = 8
)(
    input  logic        aclk,
    input  logic        aresetn,
    input  logic        sgm_clk,

    input  logic        start,
    input  logic        abort,
    input  logic [7:0]  conf_thresh,
    input  logic [3:0]  backend_cfg,
    input  logic [11:0] fill_max_dist,
    output logic        busy,

    input  logic        in_valid,
    output logic        in_ready,
    input  logic [15:0] in_data,

    output logic        out_valid,
    input  logic        out_ready,
    output logic [63:0] out_data,

    output logic        done,
    output logic [7:0]  err_flags
);
    // Core-domain reset: async assert, synchronous release.
    logic [1:0] sgm_rst_sync;
    logic       sgm_rstn;
    always_ff @(posedge sgm_clk or negedge aresetn) begin
        if (!aresetn)
            sgm_rst_sync <= 2'b00;
        else
            sgm_rst_sync <= {sgm_rst_sync[0], 1'b1};
    end
    assign sgm_rstn = sgm_rst_sync[1];

    // ------------------------------------------------------------------
    // FIFO flush on abort / soft reset.  A stretched AXI-domain flush
    // asynchronously resets both sides of both async FIFOs; the core-side
    // copy is synchronized to sgm_clk so slow core clocks also observe it.
    // ------------------------------------------------------------------
    logic [5:0] flush_cnt_axi;
    logic       fifo_flush_axi, fifo_flush_core;
    logic       flush_s1, flush_s2;
    logic       in_fifo_wr_rst_n, in_fifo_rd_rst_n;
    logic       out_fifo_wr_rst_n, out_fifo_rd_rst_n;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn)
            flush_cnt_axi <= 6'd0;
        else if (abort)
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
    // Input async FIFO: aclk -> sgm_clk
    // ------------------------------------------------------------------
    logic in_fifo_wr_en, in_fifo_full;
    logic in_fifo_valid_core, in_fifo_pop_core;
    logic [15:0] in_fifo_data_core;
    logic dp_in_valid_core, dp_in_ready_core;
    logic [15:0] dp_in_data_core;

    assign in_ready       = !in_fifo_full && !fifo_flush_axi;
    assign in_fifo_wr_en  = in_valid && in_ready;
    assign in_fifo_pop_core = in_fifo_valid_core && dp_in_ready_core;

    sgm_async_fifo_fwft #(.DW(16), .AW(9)) u_in_fifo (
        .wr_clk   (aclk),
        .wr_rst_n (in_fifo_wr_rst_n),
        .wr_en    (in_fifo_wr_en),
        .wr_data  (in_data),
        .wr_full  (in_fifo_full),
        .rd_clk   (sgm_clk),
        .rd_rst_n (in_fifo_rd_rst_n),
        .rd_valid (in_fifo_valid_core),
        .rd_data  (in_fifo_data_core),
        .rd_pop   (in_fifo_pop_core)
    );

    // ------------------------------------------------------------------
    // Output async FIFO: sgm_clk -> aclk
    // ------------------------------------------------------------------
    logic dp_out_valid_core, dp_out_ready_core;
    logic [63:0] dp_out_data_core;
    logic out_fifo_full, out_fifo_wr_en;
    logic out_fifo_valid_axi;
    logic [63:0] out_fifo_data_axi;
    logic out_fifo_pop_axi;

    assign out_fifo_wr_en   = dp_out_valid_core && !out_fifo_full;
    assign dp_out_ready_core = !out_fifo_full;
    assign out_valid        = out_fifo_valid_axi;
    assign out_data         = out_fifo_data_axi;
    assign out_fifo_pop_axi = out_fifo_valid_axi && out_ready;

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
        .rd_pop   (out_fifo_pop_axi)
    );

    // ------------------------------------------------------------------
    // Start / abort toggle CDC: aclk -> sgm_clk
    // ------------------------------------------------------------------
    logic start_tgl_axi, abort_tgl_axi;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            start_tgl_axi <= 1'b0;
            abort_tgl_axi <= 1'b0;
        end else begin
            if (start)
                start_tgl_axi <= ~start_tgl_axi;
            if (abort)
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

    // Sample configuration on START in the AXI domain.  Software may rewrite
    // the CSR registers while BUSY; this frame must keep its start values.
    logic [7:0]  conf_hold_axi;
    logic [3:0]  cfg_hold_axi;
    logic [11:0] fmd_hold_axi;
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            conf_hold_axi <= CONF_THRESH_DEFAULT;
            cfg_hold_axi  <= 4'b0011;
            fmd_hold_axi  <= 12'd0;
        end else if (start) begin
            conf_hold_axi <= conf_thresh;
            cfg_hold_axi  <= backend_cfg;
            fmd_hold_axi  <= fill_max_dist;
        end
    end

    // Configuration 2-FF synchronizers; held values captured on core start.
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
                core_start_pulse   <= 1'b1;
                core_conf_thresh   <= conf_s2;
                core_backend_cfg   <= cfg_s2;
                core_fill_max_dist <= fmd_s2;
            end
            if (abort_edge_core)
                core_abort_pulse <= 1'b1;
        end
    end

    // Status CDC: sgm_clk -> aclk.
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

    logic busy_s1, busy_s2;
    logic done_s1, done_s2, done_s3;
    logic [7:0] err_s1, err_s2;
    logic [6:0] busy_mask_cnt;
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
    // After an abort, hide busy for an adequate CDC settling window (96 AXI
    // cycles; the core clock may be much slower).  This keeps an idle ABORT
    // from seeing a stale or just-arriving core busy pulse.
    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn)
            busy_mask_cnt <= 7'd0;
        else if (abort)
            busy_mask_cnt <= 7'd96;
        else if (busy_mask_cnt != 7'd0)
            busy_mask_cnt <= busy_mask_cnt - 7'd1;
    end
    assign busy      = busy_s2 && (busy_mask_cnt == 7'd0);
    assign err_flags = err_s2;
    assign done      = done_s2 && !done_s3;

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
        .SUB_FRAC_BITS         (SUB_FRAC_BITS)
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
    assign _unused = &{1'b0, sgm_rst_sync[0]};
    /* verilator lint_on UNUSEDSIGNAL */

endmodule
