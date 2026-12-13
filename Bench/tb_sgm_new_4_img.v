// ============================================================================
// Testbench : tb_sgm_new_4_img
// Purpose   : Run sgm_new_4 (the DUT) on a real stereo image pair.
//
//   Stimulus  : Verification_model/img_l_census.hex / img_r_census.hex
//               (5x5 census streams generated from the resized gray pair)
//   Reference : Verification_model/img_exp_disp.hex
//               (MATLAB bit-exact reference of the same algorithm)
//   Output    : Verification_model/img_got_disp.hex
//
// FIFO timing model is identical to the production usage:
//   rd_en sampled at posedge -> census data presented at next negedge.
// ============================================================================
`timescale 1ns / 1ps

module tb_sgm_new_4_img #(
    parameter IMG_WIDTH            = 640,     // DUT default frame width
    parameter IMG_HEIGHT           = 480,     // DUT default frame height
    parameter MAX_MATCH_DEPTH_W    = 5        // DUT default: 2^5 = 32 disparity levels
)();

    localparam  MAX_MATCH_DEPTH     = (1 << MAX_MATCH_DEPTH_W);
    localparam  CENSUS_WIDTH        = 24;
    localparam  DISPARITY_WIDTH     = 16;
    localparam  PIX_NUM             = IMG_WIDTH * IMG_HEIGHT;
    localparam  CLK_PERIOD          = 10;

    reg                             sgm_clk;
    reg                             rst_n;
    reg                             cmr_vsync_fifo_empty;
    reg                             cmr1_line_fifo_empty;
    reg     [CENSUS_WIDTH-1:0]      cmr1_census;
    reg                             cmr2_line_fifo_empty;
    reg     [CENSUS_WIDTH-1:0]      cmr2_census;

    wire                            cmr_vsync_fifo_rd_en;
    wire                            cmr_census_fifo_rd_en;
    wire                            disparity_vsync;
    wire                            disparity_hsync;
    wire                            disparity_href;
    wire    [DISPARITY_WIDTH-1:0]   disparity;

    sgm_new_4 #(
        .IMG_WIDTH              (IMG_WIDTH          ),
        .IMG_HEIGHT             (IMG_HEIGHT         ),
        .MAX_MATCH_DEPTH_WIDTH  (MAX_MATCH_DEPTH_W  )
    ) u_dut (
        .sgm_clk                (sgm_clk                ),
        .rst_n                  (rst_n                  ),
        .cmr_vsync_fifo_empty   (cmr_vsync_fifo_empty   ),
        .cmr1_line_fifo_empty   (cmr1_line_fifo_empty   ),
        .cmr1_census            (cmr1_census            ),
        .cmr2_line_fifo_empty   (cmr2_line_fifo_empty   ),
        .cmr2_census            (cmr2_census            ),
        .cmr_vsync_fifo_rd_en   (cmr_vsync_fifo_rd_en   ),
        .cmr_census_fifo_rd_en  (cmr_census_fifo_rd_en  ),
        .disparity_vsync        (disparity_vsync        ),
        .disparity_hsync        (disparity_hsync        ),
        .disparity_href         (disparity_href         ),
        .disparity              (disparity              )
    );

    // ------------------------- stimulus memories ---------------------------
    reg [CENSUS_WIDTH-1:0]      left_mem [0:PIX_NUM-1];
    reg [CENSUS_WIDTH-1:0]      right_mem[0:PIX_NUM-1];
    reg [DISPARITY_WIDTH-1:0]   exp_mem  [0:PIX_NUM-1];
    reg [DISPARITY_WIDTH-1:0]   got_mem  [0:PIX_NUM-1];

    // ------------------------- clock / reset -------------------------------
    initial begin
        sgm_clk = 1'b0;
        forever #(CLK_PERIOD/2) sgm_clk = ~sgm_clk;
    end

`ifdef SGM_VCD_DUMP
    initial begin
        $dumpfile("tb_sgm_new_4_img.vcd");
        $dumpvars(0, tb_sgm_new_4_img);
    end
`endif

    // ------------------------- FIFO read model -----------------------------
    reg census_rd_strobe;
    integer rd_index;

    always @(posedge sgm_clk) begin
        if (!rst_n)
            census_rd_strobe <= 1'b0;
        else
            census_rd_strobe <= cmr_census_fifo_rd_en;
    end

    always @(negedge sgm_clk) begin
        if (!rst_n) begin
            cmr1_census <= {CENSUS_WIDTH{1'b0}};
            cmr2_census <= {CENSUS_WIDTH{1'b0}};
            rd_index    <= 0;
        end
        else begin
            if (census_rd_strobe) begin
                if (rd_index < PIX_NUM) begin
                    cmr1_census <= left_mem[rd_index];
                    cmr2_census <= right_mem[rd_index];
                    rd_index    <= rd_index + 1;
                end
                else begin
                    cmr1_census <= {CENSUS_WIDTH{1'b0}};
                    cmr2_census <= {CENSUS_WIDTH{1'b0}};
                end
            end
        end
    end

    // ------------------------- output monitor ------------------------------
    integer out_index;
    integer hsync_cnt;
    integer vsync_cnt;

    always @(negedge sgm_clk) begin
        if (!rst_n) begin
            out_index <= 0;
            hsync_cnt <= 0;
            vsync_cnt <= 0;
        end
        else begin
            if (disparity_href && out_index < PIX_NUM) begin
                got_mem[out_index] = disparity;
                out_index = out_index + 1;
            end
            if (disparity_hsync) hsync_cnt = hsync_cnt + 1;
            if (disparity_vsync) vsync_cnt = vsync_cnt + 1;
        end
    end

    // ------------------------- main flow -----------------------------------
    integer k;
    integer mismatch_cnt;
    integer abs_err_sum;
    integer max_abs_err;
    integer timeout_cnt;

    initial begin
        // simulation is started from the Simulation directory
        $readmemh("../Verification_model/img_l_census.hex", left_mem);
        $readmemh("../Verification_model/img_r_census.hex", right_mem);
        $readmemh("../Verification_model/img_exp_disp.hex", exp_mem);

        cmr_vsync_fifo_empty = 1'b1;
        cmr1_line_fifo_empty = 1'b1;
        cmr2_line_fifo_empty = 1'b1;
        cmr1_census          = {CENSUS_WIDTH{1'b0}};
        cmr2_census          = {CENSUS_WIDTH{1'b0}};

        rst_n = 1'b0;
        repeat(10) @(negedge sgm_clk);
        rst_n = 1'b1;
        repeat(5)  @(negedge sgm_clk);

        // both line FIFOs have data
        cmr1_line_fifo_empty = 1'b0;
        cmr2_line_fifo_empty = 1'b0;

        // trigger one frame: one-entry vsync FIFO becomes non-empty
        cmr_vsync_fifo_empty = 1'b0;
        @(negedge sgm_clk);
        @(negedge sgm_clk);
        cmr_vsync_fifo_empty = 1'b1;

        // wait until all pixels have been captured
        timeout_cnt = 0;
        while (out_index < PIX_NUM && timeout_cnt < 4*PIX_NUM + 200000) begin
            @(negedge sgm_clk);
            timeout_cnt = timeout_cnt + 1;
        end

        // let the pipeline flush out and the FSM settle back to IDLE
        timeout_cnt = 0;
        while (timeout_cnt < 50000) begin
            @(negedge sgm_clk);
            timeout_cnt = timeout_cnt + 1;
        end

        // ------------------------ compare ----------------------------------
        mismatch_cnt = 0;
        abs_err_sum  = 0;
        max_abs_err  = 0;
        for (k = 0; k < PIX_NUM; k = k + 1) begin
            if (got_mem[k] !== exp_mem[k]) begin
                mismatch_cnt = mismatch_cnt + 1;
                if (mismatch_cnt <= 8)
                    $display("[CMP] pixel %0d (r=%0d c=%0d): got=%0d exp=%0d",
                             k, k/IMG_WIDTH, k%IMG_WIDTH, got_mem[k], exp_mem[k]);
            end
            abs_err_sum = abs_err_sum +
                          ((got_mem[k] > exp_mem[k]) ? (got_mem[k]-exp_mem[k]) :
                                                       (exp_mem[k]-got_mem[k]));
            if (((got_mem[k] > exp_mem[k]) ? (got_mem[k]-exp_mem[k]) :
                                            (exp_mem[k]-got_mem[k])) > max_abs_err)
                max_abs_err = (got_mem[k] > exp_mem[k]) ? (got_mem[k]-exp_mem[k]) :
                                                          (exp_mem[k]-got_mem[k]);
        end

        // Portable hex dump: one 4-digit value per line. Deliberately avoids
        // ModelSim's $writememh so the same testbench runs in Icarus Verilog,
        // Verilator and ModelSim unchanged.
        begin : write_got_hex
            integer fd_wr;
            fd_wr = $fopen("../Verification_model/img_got_disp.hex", "w");
            if (fd_wr == 0) begin
                $display("[ERROR] cannot open img_got_disp.hex for writing");
            end
            else begin
                for (k = 0; k < PIX_NUM; k = k + 1)
                    $fwrite(fd_wr, "%04X\n", got_mem[k]);
                $fclose(fd_wr);
            end
        end

        $display("============================================================");
        $display("  sgm_new_4 real-image check : W=%0d H=%0d D=%0d",
                 IMG_WIDTH, IMG_HEIGHT, MAX_MATCH_DEPTH);
        $display("  pixels captured           : %0d", out_index);
        $display("  disparity_hsync pulses    : %0d (expect %0d)", hsync_cnt, IMG_HEIGHT);
        $display("  disparity_vsync pulses    : %0d (expect 1)", vsync_cnt);
        $display("  mismatching pixels        : %0d / %0d", mismatch_cnt, PIX_NUM);
        $display("  mismatch rate             : %0.3f %%", 100.0*mismatch_cnt/PIX_NUM);
        $display("  MAE                       : %0.4f", 1.0*abs_err_sum/PIX_NUM);
        $display("  max abs error             : %0d", max_abs_err);
        if (mismatch_cnt == 0 && out_index == PIX_NUM && hsync_cnt == IMG_HEIGHT &&
            vsync_cnt == 1) begin
            $display("  RESULT: PASS (bit-exact)");
        end
        else if (100.0*mismatch_cnt/PIX_NUM <= 1.0 && out_index == PIX_NUM &&
                 hsync_cnt == IMG_HEIGHT && vsync_cnt == 1) begin
            $display("  RESULT: PASS (error <= 1%%)");
        end
        else begin
            $display("  RESULT: FAIL");
        end
        $display("============================================================");

        $finish;
    end

    // safety timeout (simulation-time based, wall-clock handled by job)
    initial begin
        #(CLK_PERIOD * (4*PIX_NUM + 500000));
        $display("[ERROR] tb_sgm_new_4_img global timeout at %0t", $time);
        $finish;
    end

endmodule
