`timescale 1ns/1ps
module tb_backend_full #(
    parameter int W = 16,
    parameter int H = 8,
    parameter int DW = 5,
    parameter int SUB = 4,
    parameter int SGM_P2 = 24
);
    localparam int D = (1 << DW);
    localparam int SUM_WIDTH = $clog2(2*SGM_P2) + 1 + $clog2(4);
    localparam int TOTAL = W * H;
    localparam int SS_W = D * SUM_WIDTH;

    logic clk, rst_n, frame_start;
    logic [15:0] disp_mem [0:TOTAL-1];
    logic [SS_W-1:0] ssum_mem [0:TOTAL-1];

    logic [3:0] cfg;
    logic [11:0] fmd;
    logic [7:0] cthr;
    logic bp_en;
    logic [63:0] got_ref [0:TOTAL-1];
    logic [63:0] got_f   [0:TOTAL-1];
    int idx_ref, idx_f, cnt_ref, cnt_f;
    int cyc;
    int first_acc_cyc, last_out_cyc;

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

    initial clk = 1'b0;
    always #5 clk = ~clk;

    int bp_hold, bp_mod;
    int lfsr;
    always_comb begin
        in_valid_ref = rst_n && (idx_ref < TOTAL);
        in_disp_ref  = (idx_ref < TOTAL) ? disp_mem[idx_ref] : 16'd0;
        in_ssum_ref  = (idx_ref < TOTAL) ? ssum_mem[idx_ref] : {SS_W{1'b0}};
        in_valid_f   = rst_n && (idx_f < TOTAL);
        in_disp_f    = (idx_f < TOTAL) ? disp_mem[idx_f] : 16'd0;
        in_ssum_f    = (idx_f < TOTAL) ? ssum_mem[idx_f] : {SS_W{1'b0}};
        if (!bp_en) begin
            out_ready_ref = 1'b1;
            out_ready_f   = 1'b1;
        end else begin
            if (cyc < bp_hold)
                out_ready_ref = 1'b0;
            else if ((cyc % (bp_mod*7)) < (bp_mod*3))
                out_ready_ref = 1'b0;
            else
                out_ready_ref = (lfsr[3:0] < 4'd6) || (lfsr[7:4] < 4'd3);
            out_ready_f = out_ready_ref;
        end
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
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) lfsr <= 32'h1234_5678;
        else lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) cyc <= 0;
        else cyc <= cyc + 1;
    end

    sgm_backend #(
        .IMG_WIDTH(W), .IMG_HEIGHT(H), .MAX_MATCH_DEPTH_WIDTH(DW),
        .SGM_P2(SGM_P2), .SUB_FRAC_BITS(SUB)
    ) u_ref (
        .clk(clk), .rst_n(rst_n), .frame_start(frame_start), .abort(1'b0),
        .conf_thresh(cthr), .backend_cfg(cfg), .fill_max_dist(fmd),
        .in_valid(in_valid_ref), .in_ready(in_ready_ref),
        .in_disp(in_disp_ref), .in_ssum(in_ssum_ref),
        .out_valid(out_valid_ref), .out_ready(out_ready_ref), .out_data(out_data_ref)
    );

    sgm_backend_fpga #(
        .IMG_WIDTH(W), .IMG_HEIGHT(H), .MAX_MATCH_DEPTH_WIDTH(DW),
        .SGM_P2(SGM_P2), .SUB_FRAC_BITS(SUB)
    ) u_dut (
        .clk(clk), .rst_n(rst_n), .frame_start(frame_start), .abort(1'b0),
        .conf_thresh(cthr), .backend_cfg(cfg), .fill_max_dist(fmd),
        .in_valid(in_valid_f), .in_ready(in_ready_f),
        .in_disp(in_disp_f), .in_ssum(in_ssum_f),
        .out_valid(out_valid_f), .out_ready(out_ready_f), .out_data(out_data_f)
    );

    logic stall_prev;
    logic [63:0] stall_data;
    logic mon_en;
    int stable_err;
    int throttle_cnt;
    always @(negedge clk) begin
        if (mon_en && (u_dut.state == 3'd4) && !((u_dut.eng_row < 2) || (u_dut.emit_row >= (u_dut.eng_row - 1)))) throttle_cnt <= throttle_cnt + 1;
        if (mon_en) begin
            if (stall_prev) begin
                if (!out_valid_f) begin
                    stable_err <= stable_err + 1;
                    $display("STABILITY FAIL cyc=%0d out_valid dropped", cyc);
                end else if (out_data_f !== stall_data) begin
                    stable_err <= stable_err + 1;
                    $display("STABILITY FAIL cyc=%0d data %h -> %h", cyc, stall_data, out_data_f);
                end
            end
            stall_prev <= out_valid_f && !out_ready_f;
            stall_data <= out_data_f;
        end else begin
            stall_prev <= 1'b0;
        end
    end

    int mism, i, d, rv, tmo, only, seed2;
    int run_cfg, run_bp, run_bpmod;

    task automatic do_reset;
        begin
            mon_en = 1'b0;
            rst_n = 1'b0;
            frame_start = 1'b0;
            bp_en = 1'b0;
            stable_err = 0;
            throttle_cnt = 0;
            repeat (4) @(negedge clk);
            rst_n = 1'b1;
            repeat (2) @(negedge clk);
        end
    endtask

    initial begin
        only = -1;
        void'($value$plusargs("ONLY=%d", only));
        mon_en = 1'b0;
        rst_n = 1'b0;
        frame_start = 1'b0;
        cfg = 4'b0011;
        fmd = 12'd0;
        cthr = 8'd8;
        bp_en = 1'b0;
        throttle_cnt = 0;
        lfsr = 32'h1234_5678;
        bp_hold = 0; bp_mod = 1;
        stable_err = 0;
        for (run_cfg = 0; run_cfg < 7; run_cfg = run_cfg + 1) begin
            if ((only < 0) || (only == run_cfg)) begin
                case (run_cfg)
                    0: begin cfg = 4'b0011; fmd = 12'd0; cthr = 8'd8; run_bp = 0; run_bpmod = 1; end
                    1: begin cfg = 4'b0001; fmd = 12'd0; cthr = 8'd8; run_bp = 0; run_bpmod = 1; end
                    2: begin cfg = 4'b0010; fmd = 12'd0; cthr = 8'd8; run_bp = 0; run_bpmod = 1; end
                    3: begin cfg = 4'b1011; fmd = 12'd0; cthr = 8'd8; run_bp = 0; run_bpmod = 1; end
                    4: begin cfg = 4'b0011; fmd = 12'd7; cthr = 8'd8; run_bp = 0; run_bpmod = 1; end
                    5: begin cfg = 4'b0011; fmd = 12'd0; cthr = 8'd8; run_bp = 1; run_bpmod = 11; end
                    6: begin cfg = 4'b1011; fmd = 12'd5; cthr = 8'd20; run_bp = 1; run_bpmod = 17; end
                    default: begin cfg = 4'b0011; fmd = 12'd0; cthr = 8'd8; run_bp = 0; run_bpmod = 1; end
                endcase
                do_reset();
                seed2 = 32'h1357_2468 + run_cfg * 32'h0101_0101 + W * 17 + H * 31;
                for (i = 0; i < TOTAL; i = i + 1) begin
                    disp_mem[i] = $urandom(seed2) % D;
                    for (d = 0; d < D; d = d + 1) begin
                        rv = $urandom(seed2);
                        if (run_cfg == 3 || run_cfg == 6)
                            ssum_mem[i][d*SUM_WIDTH +: SUM_WIDTH] = rv[SUM_WIDTH-1:0];
                        else
                            ssum_mem[i][d*SUM_WIDTH +: SUM_WIDTH] = rv % 96;
                    end
                end
                cyc = 0;
                first_acc_cyc = -1;
                last_out_cyc = -1;
                bp_en = run_bp;
                bp_hold = W * 20 + 2000;
                bp_mod = run_bpmod;
                lfsr = 32'h1234_5678;
                @(negedge clk);
                frame_start = 1'b1;
                @(negedge clk);
                frame_start = 1'b0;
                mon_en = 1'b1;
                tmo = 0;
                while (((cnt_ref < TOTAL) || (cnt_f < TOTAL)) && (tmo < 400*TOTAL + 400000)) begin
                    @(negedge clk);
                    if (first_acc_cyc < 0 && in_valid_f && in_ready_f)
                        first_acc_cyc = cyc;
                    if (out_valid_f && out_ready_f && (cnt_f == TOTAL-1))
                        last_out_cyc = cyc;
                    tmo = tmo + 1;
                end
                mon_en = 1'b0;
                if ((cnt_ref != TOTAL) || (cnt_f != TOTAL)) begin
                    $display("CFG%0d TIMEOUT cnt_ref=%0d cnt_f=%0d idx_ref=%0d idx_f=%0d cyc=%0d", run_cfg, cnt_ref, cnt_f, idx_ref, idx_f, cyc);
                end else begin
                    mism = 0;
                    for (i = 0; i < TOTAL; i = i + 1) begin
                        if (got_ref[i] !== got_f[i]) begin
                            mism = mism + 1;
                            if (mism <= 6)
                                $display("CFG%0d MISMATCH %0d ref=%h f=%h", run_cfg, i, got_ref[i], got_f[i]);
                        end
                    end
                    $display("CFG%0d cfg=%b fmd=%0d thr=%0d bp=%0d mismatches=%0d of %0d stable_err=%0d throttle_cycles=%0d cycles=%0d dut_window=%0d", run_cfg, cfg, fmd, cthr, run_bp, mism, TOTAL, stable_err, throttle_cnt, cyc, (last_out_cyc - first_acc_cyc + 1));
                    if ((mism == 0) && (stable_err == 0)) $display("CFG%0d PASS", run_cfg);
                    else $display("CFG%0d FAIL", run_cfg);
                end
            end
        end
        $display("DONE");
        $finish;
    end
endmodule