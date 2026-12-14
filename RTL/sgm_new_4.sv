//============================================================================
// sgm_new_4.sv
// Legacy-port compatibility wrapper around the new SystemVerilog sgm_core.
//
// Keeps the original module name, parameter names/defaults, port list and
// handshake semantics so the old test benches (tb_sgm_new_4_algo,
// tb_sgm_new_4_img, tb_sgm_new_4) keep working:
//   * input  : left/right 24-bit census streams through the old FIFO
//              handshake (cmr_vsync_fifo_rd_en / cmr_census_fifo_rd_en,
//              line FIFO empty flags), FIFO data presented one cycle after
//              rd_en as modelled by the test benches
//   * output : 16-bit integer WTA disparity with
//              disparity_vsync / disparity_hsync / disparity_href
//   * internal names curr_state / row_cnt / col_cnt / FSM encoding are kept
//     because tb_sgm_new_4.v inspects them hierarchically
//
// The whole 4-path SGM + WTA algorithm is the new sgm_core (bit-exact);
// the wrapper only adapts the FIFO-style census interface and generates
// the raster sync signals.  The old frame-end defect (last pixel dropped
// its last three path slots) is fixed by the core, so the last pixel
// (IMG_HEIGHT-1, IMG_WIDTH-1) is correct.
//============================================================================
module sgm_new_4 #(
    parameter int CONFIDENCE_THRE       = 1,
    parameter int SGM_P1                = 3,
    parameter int SGM_P2                = 24,
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 5,
    localparam int MAX_MATCH_DEPTH      = (1 << MAX_MATCH_DEPTH_WIDTH),
    localparam int CENSUS_WIDTH         = 24,
    localparam int DISPARITY_WIDTH      = 16,
    localparam int CONFIDENCE_WIDTH     = 8,
    localparam int SGM_LR_WIDTH         = 6,
    localparam int SGM_INVALID_COST     = 48
)(
    input  logic                            sgm_clk,
    input  logic                            rst_n,

    input  logic                            cmr_vsync_fifo_empty,
    input  logic                            cmr1_line_fifo_empty,
    input  logic [CENSUS_WIDTH-1:0]         cmr1_census,

    input  logic                            cmr2_line_fifo_empty,
    input  logic [CENSUS_WIDTH-1:0]         cmr2_census,

    output logic                            cmr_vsync_fifo_rd_en,
    output logic                            cmr_census_fifo_rd_en,

    output logic                            disparity_vsync,
    output logic                            disparity_hsync,
    output logic                            disparity_href,
    output logic [DISPARITY_WIDTH-1:0]      disparity
);

    localparam int PIX_NUM       = IMG_WIDTH * IMG_HEIGHT;
    localparam int ROW_CNT_WIDTH = (IMG_HEIGHT > 1) ? $clog2(IMG_HEIGHT) : 1;
    localparam int COL_CNT_WIDTH = (IMG_WIDTH  > 1) ? $clog2(IMG_WIDTH)  : 1;
    localparam int SUM_WIDTH     = ($clog2(SGM_P2 * 2) + 1) + $clog2(4);
    localparam int SS_W          = MAX_MATCH_DEPTH * SUM_WIDTH;

    localparam logic [3:0] IDLE        = 4'b0001;
    localparam logic [3:0] FRAME_START = 4'b0010;
    localparam logic [3:0] FRAME_BUSY  = 4'b0100;
    localparam logic [3:0] FRAME_END   = 4'b1000;

    logic [3:0] curr_state, next_state;
    logic [ROW_CNT_WIDTH-1:0] row_cnt;
    logic [COL_CNT_WIDTH-1:0] col_cnt;
    logic [7:0] fe_cnt;

    // core interface
    logic            core_frame_start;
    logic            core_out_valid;
    logic            core_out_ready;
    logic [15:0]     core_disp;
    logic [SS_W-1:0] core_ssum_unused;
    logic            core_out_last_unused;

    // feed buffer / FIFO read adapter
    logic [CENSUS_WIDTH-1:0] feed_l_mem [0:1];
    logic [CENSUS_WIDTH-1:0] feed_r_mem [0:1];
    logic                    feed_wr_ptr, feed_rd_ptr;
    logic [1:0]              feed_count;
    logic                    rd_en_reg, rd_d1;
    int unsigned             reads_issued;
    logic                    launch;
    logic                    feed_valid, feed_ready, feed_fire;
    logic [CENSUS_WIDTH-1:0] feed_l, feed_r;
    logic                    feed_push, feed_pop;
    logic                    core_out_fire, out_last_fire;
    int unsigned             out_pix_cnt;
    logic [COL_CNT_WIDTH-1:0] out_col;
    logic [ROW_CNT_WIDTH-1:0] out_row;

    // ------------------------------------------------------------------
    // Core instance (ce tied high: the wrapper is a free-running stream)
    // ------------------------------------------------------------------
    sgm_core #(
        .IMG_WIDTH             (IMG_WIDTH            ),
        .IMG_HEIGHT            (IMG_HEIGHT           ),
        .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH),
        .SGM_P1                (SGM_P1               ),
        .SGM_P2                (SGM_P2               ),
        .SGM_INVALID_COST      (SGM_INVALID_COST     )
    ) u_core (
        .clk         (sgm_clk),
        .rst_n       (rst_n),
        .ce          (1'b1),
        .frame_start (core_frame_start),
        .abort       (1'b0),
        .in_valid    (feed_valid),
        .in_ready    (feed_ready),
        .in_l_census (feed_l),
        .in_r_census (feed_r),
        .out_valid   (core_out_valid),
        .out_ready   (core_out_ready),
        .out_disp    (core_disp),
        .out_ssum    (core_ssum_unused),
        .out_last    (core_out_last_unused)
    );

    assign core_out_ready = 1'b1;

    // ------------------------------------------------------------------
    // Legacy FIFO read adapter: prefetch up to 2 census pairs.
    // cmr_census_fifo_rd_en is a registered 1-cycle pulse; the test bench
    // model presents the FIFO word at the following negedge, so the data is
    // captured one clock after the pulse (rd_d1) and stored in the 2-entry
    // feed buffer.
    // ------------------------------------------------------------------
    assign cmr_census_fifo_rd_en = rd_en_reg;
    assign cmr_vsync_fifo_rd_en  = (curr_state == FRAME_START);
    assign core_frame_start      = (curr_state == FRAME_START);

    assign feed_valid = (feed_count != 2'd0);
    assign feed_l     = feed_l_mem[feed_rd_ptr];
    assign feed_r     = feed_r_mem[feed_rd_ptr];

    // Launch a FIFO read when there is room in the 2-entry buffer.  The
    // in-flight reads (rd_en_reg, rd_d1) are counted so the buffer never
    // overflows even with back-to-back rd_en pulses.
    always_comb begin
        launch = (curr_state == FRAME_BUSY) &&
                 (reads_issued < PIX_NUM) &&
                 !cmr1_line_fifo_empty && !cmr2_line_fifo_empty &&
                 (({1'b0, feed_count} + {2'b0, rd_en_reg} + {2'b0, rd_d1}) < 3'd2);
    end

    assign feed_fire = feed_valid && feed_ready;
    assign feed_push = rd_d1;
    assign feed_pop  = feed_fire;

    always_ff @(posedge sgm_clk or negedge rst_n) begin
        if (!rst_n) begin
            curr_state   <= IDLE;
            fe_cnt       <= 8'd0;
            row_cnt      <= {ROW_CNT_WIDTH{1'b0}};
            col_cnt      <= {COL_CNT_WIDTH{1'b0}};
            rd_en_reg    <= 1'b0;
            rd_d1        <= 1'b0;
            reads_issued <= 0;
            feed_wr_ptr  <= 1'b0;
            feed_rd_ptr  <= 1'b0;
            feed_count   <= 2'd0;
        end else begin
            // FSM
            curr_state <= next_state;

            // feed pipeline / counters reset on the FRAME_START cycle
            if (curr_state == FRAME_START) begin
                rd_en_reg    <= 1'b0;
                rd_d1        <= 1'b0;
                reads_issued <= 0;
                feed_wr_ptr  <= 1'b0;
                feed_rd_ptr  <= 1'b0;
                feed_count   <= 2'd0;
                row_cnt      <= {ROW_CNT_WIDTH{1'b0}};
                col_cnt      <= {COL_CNT_WIDTH{1'b0}};
            end else begin
                rd_en_reg <= launch;
                rd_d1     <= rd_en_reg;
                if (launch)
                    reads_issued <= reads_issued + 1;

                case ({feed_push, feed_pop})
                    2'b10: begin
                        feed_l_mem[feed_wr_ptr] <= cmr1_census;
                        feed_r_mem[feed_wr_ptr] <= cmr2_census;
                        feed_wr_ptr <= ~feed_wr_ptr;
                        feed_count  <= feed_count + 2'd1;
                    end
                    2'b01: begin
                        feed_rd_ptr <= ~feed_rd_ptr;
                        feed_count  <= feed_count - 2'd1;
                    end
                    2'b11: begin
                        feed_l_mem[feed_wr_ptr] <= cmr1_census;
                        feed_r_mem[feed_wr_ptr] <= cmr2_census;
                        feed_wr_ptr <= ~feed_wr_ptr;
                        feed_rd_ptr <= ~feed_rd_ptr;
                    end
                    default: begin
                    end
                endcase

                // input-side pixel counters (legacy names, exposed to tb)
                if (feed_fire) begin
                    if ((row_cnt == IMG_HEIGHT - 1) && (col_cnt == IMG_WIDTH - 1)) begin
                        // hold at the last pixel (legacy tb expects row_cnt=H-1)
                    end else if (col_cnt == IMG_WIDTH - 1) begin
                        col_cnt <= {COL_CNT_WIDTH{1'b0}};
                        row_cnt <= row_cnt + 1'b1;
                    end else begin
                        col_cnt <= col_cnt + 1'b1;
                    end
                end
            end

            // FRAME_END settle counter
            if (curr_state == FRAME_END)
                fe_cnt <= fe_cnt + 8'd1;
            else
                fe_cnt <= 8'd0;
        end
    end

    // ------------------------------------------------------------------
    // FSM next state
    // ------------------------------------------------------------------
    assign core_out_fire = core_out_valid && core_out_ready;
    assign out_last_fire = core_out_fire && (out_pix_cnt == PIX_NUM - 1);

    always_comb begin
        next_state = curr_state;
        case (curr_state)
            IDLE: begin
                if (!cmr_vsync_fifo_empty)
                    next_state = FRAME_START;
            end
            FRAME_START: begin
                if (cmr_vsync_fifo_rd_en)
                    next_state = FRAME_BUSY;
            end
            FRAME_BUSY: begin
                if (out_last_fire)
                    next_state = FRAME_END;
            end
            FRAME_END: begin
                if (fe_cnt == 8'd15)
                    next_state = IDLE;
            end
            default: next_state = IDLE;
        endcase
    end

    // ------------------------------------------------------------------
    // Output raster / sync generation
    // ------------------------------------------------------------------
    always_ff @(posedge sgm_clk or negedge rst_n) begin
        if (!rst_n) begin
            disparity       <= {DISPARITY_WIDTH{1'b0}};
            disparity_vsync <= 1'b0;
            disparity_hsync <= 1'b0;
            disparity_href  <= 1'b0;
            out_pix_cnt     <= 0;
            out_col         <= {COL_CNT_WIDTH{1'b0}};
            out_row         <= {ROW_CNT_WIDTH{1'b0}};
        end else if (curr_state == FRAME_START) begin
            disparity_href  <= 1'b0;
            disparity_hsync <= 1'b0;
            disparity_vsync <= 1'b0;
            out_pix_cnt     <= 0;
            out_col         <= {COL_CNT_WIDTH{1'b0}};
            out_row         <= {ROW_CNT_WIDTH{1'b0}};
        end else begin
            if ((curr_state == FRAME_BUSY) && core_out_fire) begin
                disparity       <= core_disp;
                disparity_href  <= 1'b1;
                disparity_hsync <= (out_col == IMG_WIDTH - 1);
                disparity_vsync <= (out_row == 0) && (out_col == 0);
                out_pix_cnt     <= out_pix_cnt + 1;
                if (out_col == IMG_WIDTH - 1) begin
                    out_col <= {COL_CNT_WIDTH{1'b0}};
                    if (out_row < IMG_HEIGHT - 1)
                        out_row <= out_row + 1'b1;
                end else begin
                    out_col <= out_col + 1'b1;
                end
            end else begin
                disparity_href  <= 1'b0;
                disparity_hsync <= 1'b0;
                disparity_vsync <= 1'b0;
            end
        end
    end

endmodule
