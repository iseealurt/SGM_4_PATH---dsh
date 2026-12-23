`timescale 1ns/1ps
// Unit testbench for soc_pseudo_writer: CORR mask memory (AXI4 read, single beat) +
// 64-bit SGM result stream (307200 words) + PSEUDO write bursts (AWLEN=7).
module tb_pseudo_writer;
    logic clk = 0; always #4 clk = ~clk;      // 125 MHz
    logic rst_n;

    logic start, busy, done, err;
    logic [29:0] pseudo_base;
    logic r_valid, r_pop;
    logic [63:0] r_data;
    // AXI
    wire [7:0]   arid, arlen, awid, awlen, rid, bid;
    wire [29:0]  araddr, awaddr;
    wire [2:0]   arsize, awsize;
    wire [1:0]   arburst, awburst, rresp, bresp;
    wire         arvalid, arready, rlast, rvalid, rready;
    wire [255:0] rdata, wdata;
    wire [31:0]  wstrb;
    wire         awvalid, awready, wlast, wvalid, wready, bvalid, bready;

    soc_pseudo_writer dut (
        .clk(clk), .rst_n(rst_n), .start(start), .pseudo_base(pseudo_base),
        .busy(busy), .done(done), .err(err),
        .r_valid(r_valid), .r_data(r_data), .r_pop(r_pop),
        .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen), .m_axi_arsize(arsize),
        .m_axi_arburst(arburst), .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rdata(rdata), .m_axi_rid(rid), .m_axi_rresp(rresp), .m_axi_rlast(rlast),
        .m_axi_rvalid(rvalid), .m_axi_rready(rready),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(awsize),
        .m_axi_awburst(awburst), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast), .m_axi_wvalid(wvalid),
        .m_axi_wready(wready), .m_axi_bid(bid), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid),
        .m_axi_bready(bready)
    );

    localparam int MEMW = 392000;
    logic [255:0] mem [0:MEMW-1];

    // ---------------- AXI4 memory: single-beat reads, 8-beat burst writes ----------------
    logic rvalid_q; logic [29:0] raddr_q;
    assign arready = !rvalid_q;
    assign rdata   = mem[raddr_q[29:5]];
    assign rlast   = 1'b1;
    assign rresp   = 2'b00;
    assign rid     = 8'd0;
    assign rvalid  = rvalid_q;
    always_ff @(posedge clk) begin
        if (!rst_n) rvalid_q <= 1'b0;
        else begin
            if (arvalid && arready) begin raddr_q <= araddr; rvalid_q <= 1'b1; end
            else if (rvalid_q && rready) rvalid_q <= 1'b0;
        end
    end

    logic wbusy, bvalid_q; logic [29:0] aw_q; logic [7:0] awlen_q; logic [3:0] wcnt;
    integer n_bursts = 0, n_wbeats = 0, n_bad_len = 0, n_bad_strb = 0, n_bad_size = 0;
    integer n_rd = 0;
    assign awready = !wbusy && !bvalid_q;
    assign wready  = wbusy;
    assign bvalid  = bvalid_q;
    assign bresp   = 2'b00;
    assign bid     = 8'd0;
    always_ff @(posedge clk) begin
        if (!rst_n) begin wbusy <= 1'b0; bvalid_q <= 1'b0; wcnt <= 4'd0; end
        else begin
            if (arvalid && arready) n_rd = n_rd + 1;
            if (awvalid && awready) begin
                aw_q <= awaddr; awlen_q <= awlen; wbusy <= 1'b1; wcnt <= 4'd0;
                n_bursts = n_bursts + 1;
                if (awlen != 8'd7) n_bad_len = n_bad_len + 1;
                if (awsize != 3'd5) n_bad_size = n_bad_size + 1;
            end
            if (wvalid && wready) begin
                mem[aw_q[29:5] + wcnt] <= wdata;
                n_wbeats = n_wbeats + 1;
                if (wstrb != 32'hFFFF_FFFF) n_bad_strb = n_bad_strb + 1;
                if (wlast !== (wcnt == 4'd7)) $display("WARN wlast mismatch wcnt=%0d", wcnt);
                wcnt <= wcnt + 4'd1;
                if (wlast) begin wbusy <= 1'b0; bvalid_q <= 1'b1; end
            end
            if (bvalid_q && bready) bvalid_q <= 1'b0;
        end
    end

    // ---------------- test patterns ----------------
    function automatic [3:0] d_of(input integer x, input integer y);
        d_of = (x + y) % 32;
    endfunction
    function automatic logic vfilled_of(input integer x, input integer y);
        vfilled_of = (((x * 3 + y) % 11) != 0);
    endfunction
    function automatic logic lmask_of(input integer x, input integer y);
        if (y[0] == 1'b0) lmask_of = !(x >= 100 && x <= 110);
        else              lmask_of = !(x <= 7 || x >= 632);
    endfunction
    function automatic logic rmask_of(input integer x, input integer y);
        if (x < 0 || x > 639) rmask_of = 1'b0;
        else if (y[0] == 1'b0) rmask_of = !(x <= 2);
        else                   rmask_of = !(x >= 637);
    endfunction

    function automatic [15:0] jet(input integer d);
        case (d)
            0: jet = 16'h0010;  1: jet = 16'h0014;  2: jet = 16'h0019;  3: jet = 16'h001D;
            4: jet = 16'h003F;  5: jet = 16'h013F;  6: jet = 16'h023F;  7: jet = 16'h033F;
            8: jet = 16'h045F;  9: jet = 16'h055F; 10: jet = 16'h065F; 11: jet = 16'h075E;
           12: jet = 16'h1FFA; 13: jet = 16'h3FF7; 14: jet = 16'h57F4; 15: jet = 16'h6FF1;
           16: jet = 16'h8FED; 17: jet = 16'hA7EA; 18: jet = 16'hBFE7; 19: jet = 16'hD7E3;
           20: jet = 16'hF7C0; 21: jet = 16'hFEC0; 22: jet = 16'hFDE0; 23: jet = 16'hFCE0;
           24: jet = 16'hFBE0; 25: jet = 16'hFB00; 26: jet = 16'hFA00; 27: jet = 16'hF920;
           28: jet = 16'hE820; 29: jet = 16'hC800; 30: jet = 16'hA000; default: jet = 16'h8000;
        endcase
    endfunction

    // expected PSEUDO pixel
    function automatic [15:0] exp_px(input integer x, input integer y);
        integer d;
        logic v;
        begin
            d = (x + y) % 32;
            v = vfilled_of(x, y) && lmask_of(x, y) && (x >= d) && rmask_of(x - d, y);
            exp_px = v ? jet(d) : 16'h0000;
        end
    endfunction

    // ---------------- result stream: 307200 words in raster order ----------------
    integer pin = 0;
    always @(posedge clk) if (rst_n && r_pop) pin <= pin + 1;
    function automatic [63:0] word_of(input integer i);
        integer x, y, d;
        logic vf;
        begin
            x = i % 640; y = i / 640;
            d = (x + y) % 32;
            vf = (((x * 3 + y) % 11) != 0);
            word_of = 64'd0;
            word_of[63:48] = d * 16;
            word_of[41] = vf;
        end
    endfunction

    integer errors = 0;
    task automatic check(input logic cond, input string msg);
        if (!cond) begin errors = errors + 1; $display("FAIL @%0t: %s", $time, msg); end
    endtask

    integer i, x, y, p, mis;
    logic [255:0] expw, gotw;
    integer guard;
    initial begin
        rst_n = 0; start = 0; pseudo_base = 30'h00B0_0000;
        r_data = word_of(0);   // pin=0 -> always @(pin) never fires at time 0
        repeat (5) @(posedge clk);

        // mask memory: clear 1200 words per eye then set bits
        for (i = 0; i < 1200; i = i + 1) begin
            mem[(30'h0080_0000 >> 5) + 9600 + i] = 256'd0;
            mem[(30'h0088_0000 >> 5) + 9600 + i] = 256'd0;
        end
        for (y = 0; y < 480; y = y + 1)
            for (x = 0; x < 640; x = x + 1) begin
                p = y * 640 + x;
                if (lmask_of(x, y)) mem[(30'h0080_0000 >> 5) + 9600 + (p >> 8)][p & 255] = 1'b1;
                if (rmask_of(x, y)) mem[(30'h0088_0000 >> 5) + 9600 + (p >> 8)][p & 255] = 1'b1;
            end

        // combinational stream re-assignment (word_of)
        rst_n = 1; repeat (5) @(posedge clk);

        start = 1; @(posedge clk); start = 0;
        guard = 0;
        r_valid = 1;
        while (!done && !err && guard < 8000000) begin @(posedge clk); guard = guard + 1; end
        check(done === 1'b1 && err === 1'b0, "pseudo writer finished without error");
        $display("INFO pseudo writer done after %0d cycles, pin=%0d bursts=%0d wbeats=%0d rd=%0d",
                 guard, pin, n_bursts, n_wbeats, n_rd);
        check(n_bursts == 2400, "2400 write bursts (480 rows x 5)");
        check(n_wbeats == 19200, "19200 W beats");
        check(n_bad_len == 0 && n_bad_size == 0 && n_bad_strb == 0, "AWLEN=7/AWSIZE=5/WSTRB all ones");
        check(n_rd == 6 * 480, "6 mask beats per row (3 L + 3 R)");

        // full-frame compare
        mis = 0;
        for (y = 0; y < 480; y = y + 1)
            for (x = 0; x < 640; x = x + 1) begin
                gotw = mem[(30'h00B0_0000 >> 5) + y * 40 + (x >> 4)];
                if (gotw[16*(x & 15) +: 16] !== exp_px(x, y)) begin
                    mis = mis + 1;
                    if (mis <= 20)
                        $display("FAIL pseudo y=%0d x=%0d got=%h exp=%h", y, x,
                                 gotw[16*(x & 15) +: 16], exp_px(x, y));
                end
            end
        if (mis != 0) errors = errors + 1;
        $display("INFO pixel mismatches = %0d", mis);

        if (errors == 0) $display("TB_PSEUDO_WRITER_PASS");
        else             $display("TB_PSEUDO_WRITER_FAIL errors=%0d", errors);
        $finish;
    end

    // drive r_data from word_of(pin) (pin changes on r_pop)
    always @(pin) r_data = word_of(pin);

endmodule
