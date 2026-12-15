//============================================================================
// sgm_datapath.sv
// Algorithm data path: census_5x5_stream -> sgm_core -> sgm_backend.
// Frozen port / behaviour contract: docs/INTERFACES.md section 2.
//
//   * input  : raw gray pair per beat, in_data = {right_gray, left_gray}
//   * output : 64-bit packed result word (SPEC 2.7), raster order
//   * exactly IMG_WIDTH*IMG_HEIGHT input beats accepted and output words
//     produced per frame
//   * start accepted only while idle; configuration sampled at start
//   * abort flushes the pipeline immediately (no done pulse)
//   * done is a 1-cycle pulse in the cycle after the last output handshake;
//     busy is cleared at the same time
//   * arbitrary in_valid bubbles / out_ready backpressure are lossless
//   * steady-state throughput: 1 pixel / 4 clock cycles (core schedule)
//
// Internal organisation: census (valid/ready) -> core (valid/ready, 4-cycle
// schedule per pixel) -> backend (valid/ready, row buffered fill/median) ->
// 32-entry output FIFO.  All external ports are synchronous to clk; no
// generated/gated clocks are used (pure synchronous enables).
//============================================================================
module sgm_datapath #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 5,
    parameter int SGM_P1                = 3,
    parameter int SGM_P2                = 24,
    parameter int SGM_INVALID_COST      = 48,
    parameter int SUB_FRAC_BITS         = 4,
    parameter int USE_FPGA_BACKEND      = 0,
    parameter int USE_FPGA_CENSUS       = 0,
    localparam int D                    = (1 << MAX_MATCH_DEPTH_WIDTH),
    localparam int LR_MAX_VAL           = SGM_P2 * 2,
    localparam int LR_WIDTH             = $clog2(LR_MAX_VAL) + 1,
    localparam int SUM_WIDTH            = LR_WIDTH + $clog2(4)
)(
    input  logic        clk,
    input  logic        rst_n,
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

    localparam int TOTAL      = IMG_WIDTH * IMG_HEIGHT;
    localparam int FIFO_DEPTH = 32;
    localparam int FIFO_AW    = 5;
    localparam int SS_W       = D * SUM_WIDTH;

    // ------------------------------------------------------------------
    // Frame state / configuration
    // ------------------------------------------------------------------
    logic        busy_r;
    logic        active;        // frame running (input side armed)
    logic        done_r;
    int unsigned in_count;
    int unsigned out_count;
    logic [7:0]  conf_thresh_r;
    logic [3:0]  cfg_r;
    logic [11:0] fmd_r;

    logic frame_start_pulse;
    assign frame_start_pulse = start && !busy_r && !abort;

    assign busy      = busy_r && !abort;
    assign done      = done_r;
    assign err_flags = 8'd0;

    // ------------------------------------------------------------------
    // Census front-end
    // ------------------------------------------------------------------
    logic        census_in_valid, census_in_ready;
    logic        census_out_valid, census_out_ready;
    logic [23:0] census_l, census_r;

    always_comb begin
        census_in_valid = in_valid && active && (in_count < TOTAL) && !abort;
        in_ready        = active && (in_count < TOTAL) && census_in_ready && !abort;
    end

    generate
        if (USE_FPGA_CENSUS) begin : g_fpga_census
            census_5x5_stream_fpga #(
                .IMG_WIDTH  (IMG_WIDTH ),
                .IMG_HEIGHT (IMG_HEIGHT)
            ) u_census (
                .clk          (clk),
                .rst_n        (rst_n),
                .frame_start  (frame_start_pulse),
                .abort        (abort),
                .in_valid     (census_in_valid),
                .in_ready     (census_in_ready),
                .in_data      (in_data),
                .out_valid    (census_out_valid),
                .out_ready    (census_out_ready),
                .out_l_census (census_l),
                .out_r_census (census_r)
            );
        end else begin : g_be_census
            census_5x5_stream #(
                .IMG_WIDTH  (IMG_WIDTH ),
                .IMG_HEIGHT (IMG_HEIGHT)
            ) u_census (
                .clk          (clk),
                .rst_n        (rst_n),
                .frame_start  (frame_start_pulse),
                .abort        (abort),
                .in_valid     (census_in_valid),
                .in_ready     (census_in_ready),
                .in_data      (in_data),
                .out_valid    (census_out_valid),
                .out_ready    (census_out_ready),
                .out_l_census (census_l),
                .out_r_census (census_r)
            );
        end
    endgenerate

    // ------------------------------------------------------------------
    // SGM core
    // ------------------------------------------------------------------
    logic            core_out_valid, core_in_ready;
    logic            core_out_ready;
    logic [15:0]     core_disp;
    logic [SS_W-1:0] core_ssum;
    logic            core_out_last;

    assign census_out_ready = core_in_ready;

    sgm_core #(
        .IMG_WIDTH             (IMG_WIDTH            ),
        .IMG_HEIGHT            (IMG_HEIGHT           ),
        .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
        .SGM_P1                (SGM_P1               ),
        .SGM_P2                (SGM_P2               ),
        .SGM_INVALID_COST      (SGM_INVALID_COST     )
    ) u_core (
        .clk           (clk),
        .rst_n         (rst_n),
        .ce            (1'b1),
        .frame_start   (frame_start_pulse),
        .abort         (abort),
        .in_valid      (census_out_valid),
        .in_ready      (core_in_ready),
        .in_l_census   (census_l),
        .in_r_census   (census_r),
        .out_valid     (core_out_valid),
        .out_ready     (core_out_ready),
        .out_disp      (core_disp),
        .out_ssum      (core_ssum),
        .out_last      (core_out_last)
    );

    // ------------------------------------------------------------------
    // Backend
    // ------------------------------------------------------------------
    logic        be_in_ready;
    logic        be_out_valid, be_out_ready;
    logic [63:0] be_out_data;

    assign core_out_ready = be_in_ready;

    generate
        if (USE_FPGA_BACKEND) begin : g_fpga_backend
            sgm_backend_fpga #(
                .IMG_WIDTH             (IMG_WIDTH            ),
                .IMG_HEIGHT            (IMG_HEIGHT           ),
                .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
                .SGM_P2                (SGM_P2               ),
                .SUB_FRAC_BITS         (SUB_FRAC_BITS        )
            ) u_backend (
                .clk           (clk),
                .rst_n         (rst_n),
                .frame_start   (frame_start_pulse),
                .abort         (abort),
                .conf_thresh   (conf_thresh_r),
                .backend_cfg   (cfg_r),
                .fill_max_dist (fmd_r),
                .in_valid      (core_out_valid),
                .in_ready      (be_in_ready),
                .in_disp       (core_disp),
                .in_ssum       (core_ssum),
                .out_valid     (be_out_valid),
                .out_ready     (be_out_ready),
                .out_data      (be_out_data)
            );
        end else begin : g_be_backend
            sgm_backend #(
                .IMG_WIDTH             (IMG_WIDTH            ),
                .IMG_HEIGHT            (IMG_HEIGHT           ),
                .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
                .SGM_P2                (SGM_P2               ),
                .SUB_FRAC_BITS         (SUB_FRAC_BITS        )
            ) u_backend (
                .clk           (clk),
                .rst_n         (rst_n),
                .frame_start   (frame_start_pulse),
                .abort         (abort),
                .conf_thresh   (conf_thresh_r),
                .backend_cfg   (cfg_r),
                .fill_max_dist (fmd_r),
                .in_valid      (core_out_valid),
                .in_ready      (be_in_ready),
                .in_disp       (core_disp),
                .in_ssum       (core_ssum),
                .out_valid     (be_out_valid),
                .out_ready     (be_out_ready),
                .out_data      (be_out_data)
            );
        end
    endgenerate

    // ------------------------------------------------------------------
    // Output FIFO (32 x 64-bit)
    // ------------------------------------------------------------------
    logic [63:0]        fifo_mem [0:FIFO_DEPTH-1];
    logic [FIFO_AW-1:0] fifo_wr_ptr, fifo_rd_ptr;
    logic [FIFO_AW:0]   fifo_count;
    logic               fifo_push, fifo_pop;

    assign be_out_ready = active && !abort && (fifo_count < FIFO_DEPTH[FIFO_AW:0]);
    assign out_valid    = (fifo_count != 0) && !abort;
    assign out_data     = fifo_mem[fifo_rd_ptr];
    assign fifo_push    = be_out_valid && be_out_ready;
    assign fifo_pop     = out_valid && out_ready;

    // ------------------------------------------------------------------
    // Control / counters / FIFO
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy_r        <= 1'b0;
            active        <= 1'b0;
            done_r        <= 1'b0;
            in_count      <= 0;
            out_count     <= 0;
            conf_thresh_r <= 8'd8;
            cfg_r         <= 4'b0011;
            fmd_r         <= 12'd0;
            fifo_wr_ptr   <= {FIFO_AW{1'b0}};
            fifo_rd_ptr   <= {FIFO_AW{1'b0}};
            fifo_count    <= {(FIFO_AW+1){1'b0}};
        end else if (abort) begin
            busy_r        <= 1'b0;
            active        <= 1'b0;
            done_r        <= 1'b0;
            in_count      <= 0;
            out_count     <= 0;
            fifo_wr_ptr   <= {FIFO_AW{1'b0}};
            fifo_rd_ptr   <= {FIFO_AW{1'b0}};
            fifo_count    <= {(FIFO_AW+1){1'b0}};
        end else begin
            done_r <= 1'b0;

            if (frame_start_pulse) begin
                busy_r        <= 1'b1;
                active        <= 1'b1;
                in_count      <= 0;
                out_count     <= 0;
                conf_thresh_r <= conf_thresh;
                cfg_r         <= backend_cfg;
                fmd_r         <= fill_max_dist;
                fifo_wr_ptr   <= {FIFO_AW{1'b0}};
                fifo_rd_ptr   <= {FIFO_AW{1'b0}};
                fifo_count    <= {(FIFO_AW+1){1'b0}};
            end else if (active) begin
                if (in_valid && in_ready)
                    in_count <= in_count + 1;

                case ({fifo_push, fifo_pop})
                    2'b10: begin
                        fifo_mem[fifo_wr_ptr] <= be_out_data;
                        fifo_wr_ptr           <= fifo_wr_ptr + 1'b1;
                        fifo_count            <= fifo_count + 1'b1;
                    end
                    2'b01: begin
                        fifo_rd_ptr <= fifo_rd_ptr + 1'b1;
                        fifo_count  <= fifo_count - 1'b1;
                    end
                    2'b11: begin
                        fifo_mem[fifo_wr_ptr] <= be_out_data;
                        fifo_wr_ptr           <= fifo_wr_ptr + 1'b1;
                        fifo_rd_ptr           <= fifo_rd_ptr + 1'b1;
                    end
                    default: begin
                    end
                endcase

                if (fifo_pop) begin
                    out_count <= out_count + 1;
                    if (out_count == TOTAL - 1) begin
                        done_r <= 1'b1;
                        busy_r <= 1'b0;
                        active <= 1'b0;
                    end
                end
            end
        end
    end

endmodule
