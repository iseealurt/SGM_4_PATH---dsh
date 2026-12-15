`timescale 1ns/1ps
// Standalone comparison of the original sgm_backend against the BRAM-friendly
// sgm_backend_fpga on pseudo-random input frames.  Run with Verilator
// --binary --timing; no Pango IP simulation libraries are needed because
// sgm_pango_ram_sim.sv provides a behavioural 1-cycle-read SDPRAM.
module tb_backend_compare;
    localparam int W = 16;
    localparam int H = 8;
    localparam int DW = 5;
    localparam int D = (1 << DW);
    localparam int SUM_WIDTH = 9;
    localparam int TOTAL = W * H;
    localparam int SS_W = D * SUM_WIDTH;

    logic clk;
    logic rst_n;
    logic frame_start;
    logic [15:0] disp_mem [0:TOTAL-1];
    logic [SS_W-1:0] ssum_mem [0:TOTAL-1];

    logic in_valid_ref, in_ready_ref;
    logic [15:0] in_disp_ref;
    logic [SS_W-1:0] in_ssum_ref;
    logic out_valid_ref, out_ready_ref;
    logic [63:0] out_data_ref;

    logic in_valid_f, in_ready_f;
    logic [15:0] in_disp_f;
    logic [SS_W-1:0] in_ssum_f;
    logic out_valid_f, out_ready_f;
    logic [63:0] out_data_f;

    int idx_ref, idx_f, cnt_ref, cnt_f;
    logic [63:0] got_ref [0:TOTAL-1];
    logic [63:0] got_f   [0:TOTAL-1];

    initial clk = 1'b0;
    always #5 clk = ~clk;

    always_comb begin
        in_valid_ref = rst_n && (idx_ref < TOTAL);
        in_disp_ref  = (idx_ref < TOTAL) ? disp_mem[idx_ref] : 16'd0;
        in_ssum_ref  = (idx_ref < TOTAL) ? ssum_mem[idx_ref] : {SS_W{1'b0}};
        in_valid_f   = rst_n && (idx_f < TOTAL);
        in_disp_f    = (idx_f < TOTAL) ? disp_mem[idx_f] : 16'd0;
        in_ssum_f    = (idx_f < TOTAL) ? ssum_mem[idx_f] : {SS_W{1'b0}};
        out_ready_ref = 1'b1;
        out_ready_f   = 1'b1;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) idx_ref <= 0;
        else if (frame_start) idx_ref <= 0;
        else if (in_valid_ref && in_ready_ref) idx_ref <= idx_ref + 1;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) idx_f <= 0;
        else if (frame_start) idx_f <= 0;
        else if (in_valid_f && in_ready_f) idx_f <= idx_f + 1;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) cnt_ref <= 0;
        else if (frame_start) cnt_ref <= 0;
        else if (out_valid_ref && out_ready_ref) begin
            got_ref[cnt_ref] <= out_data_ref;
            cnt_ref <= cnt_ref + 1;
        end
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) cnt_f <= 0;
        else if (frame_start) cnt_f <= 0;
        else if (out_valid_f && out_ready_f) begin
            got_f[cnt_f] <= out_data_f;
            cnt_f <= cnt_f + 1;
        end
    end

    sgm_backend #(
        .IMG_WIDTH(W), .IMG_HEIGHT(H), .MAX_MATCH_DEPTH_WIDTH(DW),
        .SGM_P2(24), .SUB_FRAC_BITS(4)
    ) u_ref (
        .clk(clk), .rst_n(rst_n), .frame_start(frame_start), .abort(1'b0),
        .conf_thresh(8'd8), .backend_cfg(4'b0011), .fill_max_dist(12'd0),
        .in_valid(in_valid_ref), .in_ready(in_ready_ref),
        .in_disp(in_disp_ref), .in_ssum(in_ssum_ref),
        .out_valid(out_valid_ref), .out_ready(out_ready_ref), .out_data(out_data_ref)
    );

    sgm_backend_fpga #(
        .IMG_WIDTH(W), .IMG_HEIGHT(H), .MAX_MATCH_DEPTH_WIDTH(DW),
        .SGM_P2(24), .SUB_FRAC_BITS(4)
    ) u_dut (
        .clk(clk), .rst_n(rst_n), .frame_start(frame_start), .abort(1'b0),
        .conf_thresh(8'd8), .backend_cfg(4'b0011), .fill_max_dist(12'd0),
        .in_valid(in_valid_f), .in_ready(in_ready_f),
        .in_disp(in_disp_f), .in_ssum(in_ssum_f),
        .out_valid(out_valid_f), .out_ready(out_ready_f), .out_data(out_data_f)
    );

    int seed = 32'h1234_5678;
    int i, d, r, seed2;
    int unsigned rv;
    int mismatches, tmo;
    initial begin
        seed2 = 32'h0bad_f00d;
        for (i = 0; i < TOTAL; i = i + 1) begin
            disp_mem[i] = $urandom(seed2) % D;
            for (d = 0; d < D; d = d + 1) begin
                rv = $urandom(seed2);
                ssum_mem[i][d*SUM_WIDTH +: SUM_WIDTH] = rv[7:0] % 48;
            end
        end
        rst_n = 1'b0;
        frame_start = 1'b0;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(negedge clk);
        frame_start = 1'b1;
        @(negedge clk);
        frame_start = 1'b0;
        tmo = 0;
        while (((cnt_ref < TOTAL) || (cnt_f < TOTAL)) && (tmo < 2000000)) begin
            @(posedge clk);
            tmo = tmo + 1;
        end
        if ((cnt_ref != TOTAL) || (cnt_f != TOTAL)) begin
            $display("TIMEOUT cnt_ref=%0d cnt_f=%0d idx_ref=%0d idx_f=%0d",
                     cnt_ref, cnt_f, idx_ref, idx_f);
            $finish;
        end
        mismatches = 0;
        for (i = 0; i < TOTAL; i = i + 1) begin
            if (got_ref[i] !== got_f[i]) begin
                mismatches = mismatches + 1;
                if (mismatches <= 8)
                    $display("MISMATCH %0d ref=%h f=%h", i, got_ref[i], got_f[i]);
            end
        end
        $display("RESULT mismatches=%0d of %0d", mismatches, TOTAL);
        if (mismatches == 0)
            $display("PASS");
        else
            $display("FAIL");
        $finish;
    end
endmodule
