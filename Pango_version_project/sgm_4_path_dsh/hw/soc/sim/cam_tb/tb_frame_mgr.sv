`timescale 1ns/1ps
// Unit testbench for soc_frame_mgr (run with iverilog -g2012 in WSL).
module tb_frame_mgr;
    logic clk = 0;
    always #4 clk = ~clk;          // 125 MHz
    logic rst_n;

    logic c1_alloc_req, c1_alloc_ok, c1_ev_good, c1_ev_bad, c1_ev_starve;
    logic [1:0]  c1_alloc_slot, c1_cur_slot;
    logic [15:0] c1_cur_seq;
    logic c2_alloc_req, c2_alloc_ok, c2_ev_good, c2_ev_bad, c2_ev_starve;
    logic [1:0]  c2_alloc_slot, c2_cur_slot;
    logic [15:0] c2_cur_seq;

    logic [31:0] timestamp_ms;
    logic [15:0] threshold_ms;
    logic compute_enabled, compute_busy;
    logic start_pair, pair_done;
    logic [1:0]  pair_slot_l, pair_slot_r;
    logic [15:0] pair_seq_l, pair_seq_r;
    logic ev_paired, ev_rej_window, ev_drop_busy, ev_drop_superseded, ev_raw_starve;
    logic [31:0] last_dt_ms;
    logic disp_acq;
    logic [1:0] hold_slot_l, hold_slot_r, hold_slot_p;
    logic hold_valid_l, hold_valid_r, hold_valid_p;
    logic [1:0] pair_pseudo_slot;

    soc_frame_mgr dut (
        .clk(clk), .rst_n(rst_n),
        .c1_alloc_req(c1_alloc_req), .c1_alloc_slot(c1_alloc_slot), .c1_alloc_ok(c1_alloc_ok),
        .c1_ev_good(c1_ev_good), .c1_ev_bad(c1_ev_bad), .c1_cur_seq(c1_cur_seq), .c1_cur_slot(c1_cur_slot),
        .c1_ev_starve(c1_ev_starve),
        .c2_alloc_req(c2_alloc_req), .c2_alloc_slot(c2_alloc_slot), .c2_alloc_ok(c2_alloc_ok),
        .c2_ev_good(c2_ev_good), .c2_ev_bad(c2_ev_bad), .c2_cur_seq(c2_cur_seq), .c2_cur_slot(c2_cur_slot),
        .c2_ev_starve(c2_ev_starve),
        .timestamp_ms(timestamp_ms), .threshold_ms(threshold_ms),
        .compute_enabled(compute_enabled), .compute_busy(compute_busy),
        .start_pair(start_pair), .pair_slot_l(pair_slot_l), .pair_slot_r(pair_slot_r),
        .pair_seq_l(pair_seq_l), .pair_seq_r(pair_seq_r), .pair_done(pair_done),
        .ev_paired(ev_paired), .ev_rej_window(ev_rej_window), .ev_drop_busy(ev_drop_busy),
        .ev_drop_superseded(ev_drop_superseded), .ev_raw_starve(ev_raw_starve),
        .last_dt_ms(last_dt_ms),
        .disp_acq(disp_acq),
        .hold_slot_l(hold_slot_l), .hold_slot_r(hold_slot_r), .hold_slot_p(hold_slot_p),
        .hold_valid_l(hold_valid_l), .hold_valid_r(hold_valid_r), .hold_valid_p(hold_valid_p),
        .pair_pseudo_slot(pair_pseudo_slot)
    );

    integer errors = 0;
    task automatic check(input logic cond, input string msg);
        if (!cond) begin
            errors = errors + 1;
            $display("FAIL @%0t: %s", $time, msg);
        end
    endtask
    task automatic step; @(posedge clk); #1; endtask

    // counter of events
    integer n_paired = 0, n_rej = 0, n_dropbusy = 0, n_sup = 0, n_starve = 0, n_start = 0;
    always @(posedge clk) begin
        if (ev_paired) n_paired = n_paired + 1;
        if (ev_rej_window) n_rej = n_rej + 1;
        if (ev_drop_busy) n_dropbusy = n_dropbusy + 1;
        if (ev_drop_superseded) n_sup = n_sup + 1;
        if (ev_raw_starve) n_starve = n_starve + 1;
        if (start_pair) n_start = n_start + 1;
    end

    task automatic cam_frame(input logic cam, input logic [1:0] slot, input logic [15:0] seq);
        // ask + commit one good frame
        if (cam == 0) begin
            c1_alloc_slot = slot; c1_cur_slot = slot; c1_cur_seq = seq; c1_alloc_req = 1;
            #1; if (c1_alloc_ok !== 1'b1) $display("DBG c1 alloc fail t=%0t slot=%0d st=%0d,%0d,%0d,%0d ref=%0d,%0d,%0d,%0d latest=%0d v=%0b", $time, slot, dut.st1[0], dut.st1[1], dut.st1[2], dut.st1[3], dut.ref1[0], dut.ref1[1], dut.ref1[2], dut.ref1[3], dut.latest1, dut.latest1_valid);
            check(c1_alloc_ok === 1'b1, "c1 alloc_ok expected");
            step; c1_alloc_req = 0;
            c1_ev_good = 1; step; c1_ev_good = 0;
        end else begin
            c2_alloc_slot = slot; c2_cur_slot = slot; c2_cur_seq = seq; c2_alloc_req = 1;
            #1; if (c2_alloc_ok !== 1'b1) $display("DBG c2 alloc fail t=%0t slot=%0d st=%0d,%0d,%0d,%0d ref=%0d,%0d,%0d,%0d latest=%0d v=%0b", $time, slot, dut.st2[0], dut.st2[1], dut.st2[2], dut.st2[3], dut.ref2[0], dut.ref2[1], dut.ref2[2], dut.ref2[3], dut.latest2, dut.latest2_valid);
            check(c2_alloc_ok === 1'b1, "c2 alloc_ok expected");
            step; c2_alloc_req = 0;
            c2_ev_good = 1; step; c2_ev_good = 0;
        end
    endtask

    task automatic do_disp_acq;
        disp_acq = 1; step; disp_acq = 0;
        step; step;
    endtask

    initial begin
        rst_n = 0; c1_alloc_req = 0; c1_alloc_slot = 0; c1_ev_good = 0; c1_ev_bad = 0; c1_ev_starve = 0;
        c1_cur_seq = 0; c1_cur_slot = 0;
        c2_alloc_req = 0; c2_alloc_slot = 0; c2_ev_good = 0; c2_ev_bad = 0; c2_ev_starve = 0;
        c2_cur_seq = 0; c2_cur_slot = 0;
        timestamp_ms = 100; threshold_ms = 20; compute_enabled = 1; compute_busy = 0;
        pair_done = 0; disp_acq = 0;
        repeat (4) step; rst_n = 1; step;

        // ---- 1. one frame from each camera, dt=2ms < 20 -> paired + start_pair ----
        timestamp_ms = 100; cam_frame(0, 2'd0, 16'd0);
        check(hold_valid_l === 1'b0, "no display hold before acquire");
        timestamp_ms = 102; cam_frame(1, 2'd0, 16'd1);
        step; step;
        check(n_paired == 1, "paired count after first pair (n_paired)");
        check(n_start == 1, "start_pair pulse for first pair");
        check(pair_slot_l == 2'd0 && pair_slot_r == 2'd0, "pair slots are 0/0");
        check(pair_seq_l == 16'd0 && pair_seq_r == 16'd1, "pair seqs");
        check(pair_pseudo_slot == 2'd0, "pseudo slot reserved = 0");
        $display("INFO: first pair start, pseudo slot %0d", pair_pseudo_slot);

        // ---- 2. display acquire while processing: holds latched, refs held ----
        disp_acq = 1; step; disp_acq = 0; step; step; step;
        check(hold_valid_l === 1'b1 && hold_valid_r === 1'b1, "display holds valid after acquire");
        check(hold_slot_l == 2'd0 && hold_slot_r == 2'd0, "display holds slot0/0");
        check(hold_valid_p === 1'b0, "pseudo not ready yet");

        // ---- 3. busy: new valid pair becomes candidate; then replace -> drop_busy ----
        compute_busy = 1;
        // pair_done of pair 0 releases refs -> pseudo slot 0 READY/latest
        pair_done = 1; step; pair_done = 0;
        check(hold_valid_p === 1'b0, "pseudo hold still invalid until next acquire");
        timestamp_ms = 200; cam_frame(0, 2'd1, 16'd2);
        timestamp_ms = 201; cam_frame(1, 2'd1, 16'd3);
        step; step;
        check(n_paired == 2, "second pair paired (candidate)");
        check(n_start == 1, "no start while busy");
        timestamp_ms = 210; cam_frame(0, 2'd2, 16'd4);
        timestamp_ms = 211; cam_frame(1, 2'd2, 16'd5);
        step; step;
        check(n_paired == 3, "third pair paired");
        check(n_dropbusy == 1, "candidate replaced -> drop_busy");
        check(n_start == 1, "still no start while busy");

        // ---- 4. pair_done for pair0 done; release compute busy -> candidate starts ----
        compute_busy = 0;
        step; step;
        check(n_start == 2, "candidate started when compute free");
        check(pair_slot_l == 2'd2 && pair_slot_r == 2'd2, "started candidate slots 2/2");
        check(pair_seq_l == 16'd4 && pair_seq_r == 16'd5, "started candidate seqs");
        $display("INFO: candidate launched: slots %0d/%0d pseudo %0d", pair_slot_l, pair_slot_r, pair_pseudo_slot);

        // ---- 5. display acquire now sees pseudo slot 0 READY ----
        do_disp_acq;
        check(hold_valid_p === 1'b1 && hold_slot_p == 2'd0, "pseudo hold slot 0 after acquire");

        // ---- 6. out-of-window: dt=100 >= 20 -> reject older pending ----
        pair_done = 1; step; pair_done = 0;         // finish pair (2/2) -> its pseudo slot committed
        compute_busy = 1;
        timestamp_ms = 300; cam_frame(0, 2'd0, 16'd6);
        timestamp_ms = 400; cam_frame(1, 2'd0, 16'd7);   // dt=100 -> reject older (c1)
        step; step;
        check(n_rej == 1, "rej_window for dt>=threshold");
        check(n_paired == 3, "no pair for out-of-window");
        // c2 pending remains; c1 new frame arrives close to c2 -> pair candidate
        timestamp_ms = 405; cam_frame(0, 2'd1, 16'd8);
        step; step;
        check(n_paired == 4, "new c1 frame pairs with kept c2 pending");
        check(n_start == 2, "busy: candidate only");

        // ---- 7. drop_superseded: c1 new good while pending exists and busy ----
        // currently c1/c2 pendings were cleared by pairing; make new c1 pending then replace
        timestamp_ms = 500; cam_frame(0, 2'd3, 16'd9);
        timestamp_ms = 501; cam_frame(0, 2'd0, 16'd10);
        step; step;
        check(n_sup == 1, "drop_superseded on same-camera replace");

        // ---- 8. alloc refused for latest READY slot ----
        // reset to a clean state is complex; instead check slot 3 (just committed, latest c1) not allocatable
        c1_alloc_slot = 2'd0; c1_alloc_req = 1; #1;
        check(c1_alloc_ok === 1'b0, "latest READY slot must not be allocatable");
        step; c1_alloc_req = 0;

        // ---- 9. raw starve pulses ----
        c1_ev_starve = 1; step; c1_ev_starve = 0; step; step;
        check(n_starve == 1, "ev_raw_starve passed through");

        if (errors == 0) $display("TB_FRAME_MGR_PASS (paired=%0d rej=%0d dropbusy=%0d sup=%0d starve=%0d start=%0d)",
                                  n_paired, n_rej, n_dropbusy, n_sup, n_starve, n_start);
        else             $display("TB_FRAME_MGR_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
