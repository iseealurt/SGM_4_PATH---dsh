`timescale 1ns/1ps
// Unit testbench for soc_cam_dma with a behavioural FIFO + AXI4 write slave.
module tb_cam_dma;
    logic clk = 0; always #4 clk = ~clk;
    logic rst_n;

    // ---- behavioural capture FIFO (264-bit entries) ----
    logic [263:0] fmem [0:299999];
    integer fw = 0, fr = 0;
    wire [263:0] rdata = fmem[fr];
    wire rempty = (fr == fw);
    wire rpop;

    // ---- AXI4 write master wires ----
    wire [7:0]   awid, awlen, bid;
    wire [29:0]  awaddr;
    wire [2:0]   awsize;
    wire [1:0]   awburst, bresp;
    wire         awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    wire [255:0] wdata;
    wire [31:0]  wstrb;
    wire [15:0]  frame_seq;
    wire [1:0]   slot, cur_slot;
    wire [15:0]  cur_seq;
    wire         ev_good, ev_bad, err, alloc_req, ev_starve;
    logic        alloc_ok;
    logic        alloc_ok_force_low;

    soc_cam_dma #(.CAM_BASE(30'h0040_0000), .AXI_ID(8'h62)) dut (
        .clk(clk), .rst_n(rst_n), .rdata(rdata), .rempty(rempty), .rpop(rpop),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(awsize),
        .m_axi_awburst(awburst), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast), .m_axi_wvalid(wvalid),
        .m_axi_wready(wready), .m_axi_bid(bid), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid),
        .m_axi_bready(bready), .frame_seq(frame_seq), .slot(slot),
        .ev_good(ev_good), .ev_bad(ev_bad), .err(err),
        .alloc_req(alloc_req), .alloc_ok(alloc_ok), .cur_seq(cur_seq), .cur_slot(cur_slot),
        .ev_starve(ev_starve)
    );
    assign alloc_ok = !alloc_ok_force_low;

    // ---- AXI4 write slave model (256-bit memory, 8-beat bursts) ----
    logic [255:0] memw [0:262143];
    logic aw_busy; logic [29:0] awaddr_q; logic [7:0] awlen_q; logic [3:0] wcnt;
    logic bvalid_r;
    assign awready = !aw_busy;
    assign wready  = aw_busy;
    assign bvalid  = bvalid_r;
    assign bresp   = 2'b00;
    assign bid     = 8'd0;
    integer n_bursts = 0, n_wbeats = 0, n_bad_len = 0, n_bad_size = 0, n_bad_strb = 0;
    integer alloc_req_cnt = 0, n_good = 0, n_bad = 0, n_starve = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            aw_busy <= 0; bvalid_r <= 0; wcnt <= 0;
        end else begin
            if (awvalid && awready) begin
                aw_busy <= 1; awaddr_q <= awaddr; awlen_q <= awlen; wcnt <= 0;
                n_bursts = n_bursts + 1;
                if (awlen != 8'd7) n_bad_len = n_bad_len + 1;
                if (awsize != 3'd5) n_bad_size = n_bad_size + 1;
            end
            if (wvalid && wready) begin
                memw[(awaddr_q >> 5) + wcnt] <= wdata;
                n_wbeats = n_wbeats + 1;
                if (wstrb != 32'hFFFF_FFFF) n_bad_strb = n_bad_strb + 1;
                wcnt <= wcnt + 1;
                if (wlast) begin aw_busy <= 0; bvalid_r <= 1; end
            end
            if (bvalid_r && bready) bvalid_r <= 0;
            if (alloc_req) alloc_req_cnt = alloc_req_cnt + 1;
            if (ev_good) n_good = n_good + 1;
            if (ev_bad) n_bad = n_bad + 1;
            if (ev_starve) n_starve = n_starve + 1;
        end
    end
    always @(posedge clk) if (rpop && !rempty) fr <= fr + 1;

    integer errors = 0;
    task automatic check(input logic cond, input string msg);
        if (!cond) begin errors = errors + 1; $display("FAIL @%0t: %s", $time, msg); end
    endtask

    task automatic push_entry(input logic [7:0] tag, input logic [255:0] data);
        begin
            fmem[fw] = {tag, data}; fw = fw + 1;
        end
    endtask

    task automatic push_sof(input logic [15:0] seq);
        push_entry(8'h01, {240'd0, seq});
    endtask

    task automatic push_eof(input logic [19:0] pix, input logic [15:0] lines,
                            input logic [15:0] beats, input logic [7:0] eflags);
        push_entry(8'h02, {196'd0, eflags, beats, lines, pix});   // [51:36] beats etc (see dvp_capture)
    endtask

    task automatic push_beats(input integer n, input integer seed);
        integer i;
        logic [255:0] d;
        begin
            for (i = 0; i < n; i = i + 1) begin
                d = {16{16'h1000 + ((seed + i) & 16'h0FFF)}};
                push_entry(8'h00, d);
            end
        end
    endtask

    task automatic wait_fifo_drain;
        integer guard;
        begin
            guard = 0;
            while ((fr != fw) && guard < 200000) begin @(posedge clk); guard = guard + 1; end
            repeat (20) @(posedge clk);
        end
    endtask

    integer i;
    initial begin
        rst_n = 0; alloc_ok_force_low = 0;
        repeat (5) @(posedge clk); rst_n = 1; repeat (2) @(posedge clk);

        // ---------- 1. good frame seq=5 -> slot 1 (base 0x40_0000 + 0x10_0000) ----------
        push_sof(16'd5);
        push_beats(19200, 1);
        push_eof(20'd307200, 16'd480, 16'd19200, 8'd0);
        wait_fifo_drain;
        check(n_good == 1, "ev_good after complete frame");
        check(n_bad == 0, "no ev_bad for good frame");
        check(frame_seq == 16'd5, "frame_seq=5");
        check(slot == 2'd1, "slot=1 (seq[1:0])");
        check(n_bursts == 2400, "2400 bursts for 19200 beats");
        check(n_wbeats == 19200, "19200 W beats");
        check(n_bad_len == 0 && n_bad_size == 0 && n_bad_strb == 0, "awlen/awsize/wstrb well formed");
        check(awaddr_q == (30'h0040_0000 + 32'h10_0000 + 15'd19192 * 32), "last burst address");
        check(memw[(30'h0040_0000 >> 5) + 0] == {16{16'h1001}}, "slot1 first word written with pixel data");
        $display("INFO good frame: bursts=%0d wbeats=%0d last_addr=%h", n_bursts, n_wbeats, awaddr_q);

        // ---------- 2. bad frame (pixel count mismatch) seq=6 -> ev_bad ----------
        push_sof(16'd6);
        push_beats(19200, 2);
        push_eof(20'd307199, 16'd480, 16'd19200, 8'd0);
        wait_fifo_drain;
        check(n_bad == 1, "ev_bad for wrong pixel count");
        check(n_good == 1, "no new good");
        check(frame_seq == 16'd5, "frame_seq unchanged after bad frame");

        // ---------- 3. overflow flag -> ev_bad ----------
        push_sof(16'd7);
        push_beats(19200, 3);
        push_eof(20'd307200, 16'd480, 16'd19200, 8'h02);
        wait_fifo_drain;
        check(n_bad == 2, "ev_bad for overflow flag");

        // ---------- 4. alloc denied -> drop frame, ev_starve, no new bursts ----------
        i = n_bursts;
        alloc_ok_force_low = 1;
        push_sof(16'd8);
        push_beats(19200, 4);
        push_eof(20'd307200, 16'd480, 16'd19200, 8'd0);
        wait_fifo_drain;
        check(n_starve == 1, "ev_starve when alloc denied");
        check(n_bursts == i, "no AXI bursts for dropped frame");
        check(n_bad == 2, "dropped frame does not count ev_bad");
        alloc_ok_force_low = 0;

        // ---------- 5. frame again after drop -> works (seq=9 -> slot 1) ----------
        push_sof(16'd9);
        push_beats(19200, 5);
        push_eof(20'd307200, 16'd480, 16'd19200, 8'd0);
        wait_fifo_drain;
        check(n_good == 2, "good frame after drop");
        check(frame_seq == 16'd9 && slot == 2'd1, "seq/slot after drop frame");

        // ---------- 6. EOF in the middle of a burst: zero pad + ev_bad ----------
        push_sof(16'd10);
        push_beats(100, 6);                            // premature EOF after 100 beats
        push_eof(20'd307200, 16'd480, 16'd19200, 8'd0);
        wait_fifo_drain;
        check(n_bad == 3, "ev_bad for premature EOF (mid-burst)");
        // next SOF should be picked up correctly
        push_sof(16'd11);
        push_beats(19200, 7);
        push_eof(20'd307200, 16'd480, 16'd19200, 8'd0);
        wait_fifo_drain;
        check(n_good == 3, "good frame after mid-burst restart");
        check(frame_seq == 16'd11, "seq 11 after restart");

        if (errors == 0)
            $display("TB_CAM_DMA_PASS (good=%0d bad=%0d starve=%0d bursts=%0d wbeats=%0d alloc_req=%0d)",
                     n_good, n_bad, n_starve, n_bursts, n_wbeats, alloc_req_cnt);
        else
            $display("TB_CAM_DMA_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
