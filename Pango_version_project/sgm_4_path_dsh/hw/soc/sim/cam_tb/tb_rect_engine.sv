`timescale 1ns/1ps
// Unit testbench for soc_rect_engine with a behavioural 256-bit AXI4 memory.
// Two eyes with mirrored two-tone RGB565 patterns; three passes:
//   pass 0: LUT dx=dy=0 (identity)  -> expected gray = source gray, mask=1 for x<639
//   pass 1: LUT dx=+8 (shift 1 px)  -> gray_out(x) = src[x+1], valid x<=637
//   pass 2: LUT dx=+4 (0.5 px)      -> rounded bilinear of src[x], src[x+1]
module tb_rect_engine;
    logic clk = 0; always #4 clk = ~clk;      // 125 MHz
    logic rst_n;

    logic start, busy, done, err;
    logic [29:0] raw_l_base, raw_r_base, lut_l_base, lut_r_base;
    // AXI
    wire [7:0]   arid, arlen, awid, awlen, rid, bid;
    wire [29:0]  araddr, awaddr;
    wire [2:0]   arsize, awsize;
    wire [1:0]   arburst, awburst, rresp, bresp;
    wire         arvalid, arready, rlast, rvalid, rready;
    wire [255:0] rdata, wdata;
    wire [31:0]  wstrb;
    wire         awvalid, awready, wlast, wvalid, wready, bvalid, bready;

    soc_rect_engine dut (
        .clk(clk), .rst_n(rst_n), .start(start), .busy(busy), .done(done), .err(err),
        .raw_l_base(raw_l_base), .raw_r_base(raw_r_base),
        .lut_l_base(lut_l_base), .lut_r_base(lut_r_base),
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

    // ------------------------------------------------------------------
    // behavioural AXI4 memory: 360000 x 256-bit words (single-beat only)
    // ------------------------------------------------------------------
    localparam int MEMW = 360000;
    logic [255:0] mem [0:MEMW-1];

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

    logic wbusy, bvalid_q; logic [29:0] aw_q;
    assign awready = !wbusy && !bvalid_q;
    assign wready  = wbusy;
    assign bvalid  = bvalid_q;
    assign bresp   = 2'b00;
    assign bid     = 8'd0;
    always_ff @(posedge clk) begin
        if (!rst_n) begin wbusy <= 1'b0; bvalid_q <= 1'b0; end
        else begin
            if (awvalid && awready) begin aw_q <= awaddr; wbusy <= 1'b1; end
            if (wvalid && wready) begin
                mem[aw_q[29:5]] <= wdata;
                wbusy <= 1'b0; bvalid_q <= 1'b1;
            end
            if (bvalid_q && bready) bvalid_q <= 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------
    integer errors = 0;
    task automatic check(input logic cond, input string msg);
        if (!cond) begin errors = errors + 1; $display("FAIL @%0t: %s", $time, msg); end
    endtask

    function automatic [15:0] raw_px(input integer eye, input integer x);
        if (eye == 0) raw_px = (x < 320) ? 16'h8410 : 16'h4208;
        else          raw_px = (x < 320) ? 16'h4208 : 16'h8410;
    endfunction
    function automatic integer gray_px(input integer eye, input integer x);
        if (x < 0 || x > 639) gray_px = 0;
        else if (eye == 0) gray_px = (x < 320) ? 128 : 64;
        else               gray_px = (x < 320) ? 64 : 128;
    endfunction

    task automatic fill_raw;
        integer y, w, k, x;
        logic [255:0] wd;
        begin
            for (y = 0; y < 480; y = y + 1)
                for (w = 0; w < 40; w = w + 1) begin
                    for (k = 0; k < 16; k = k + 1) begin
                        x = w * 16 + k;
                        wd[16*k +: 16] = raw_px(0, x);
                    end
                    mem[y * 40 + w] = wd;                       // raw L, base 0
                    for (k = 0; k < 16; k = k + 1) begin
                        x = w * 16 + k;
                        wd[16*k +: 16] = raw_px(1, x);
                    end
                    mem[(30'h0040_0000 >> 5) + y * 40 + w] = wd; // raw R
                end
        end
    endtask

    // LUT for both eyes: each pixel entry = {dy[7:0], dx[7:0]} = {8'h00, dx8}
    task automatic fill_lut(input logic [7:0] dx, input logic [7:0] dy);
        integer y, w, k;
        logic [255:0] wd;
        begin
            for (k = 0; k < 16; k = k + 1) wd[16*k +: 16] = {dy, dx};
            for (y = 0; y < 480; y = y + 1)
                for (w = 0; w < 40; w = w + 1) begin
                    mem[(30'h0090_0000 >> 5) + y * 40 + w] = wd;
                    mem[(30'h00A0_0000 >> 5) + y * 40 + w] = wd;
                end
        end
    endtask

    task automatic run_frame(input integer pass);
        integer guard;
        begin
            start = 1; @(posedge clk); start = 0;
            guard = 0;
            while (!done && !err && guard < 60000000) begin @(posedge clk); guard = guard + 1; end
            check(done === 1'b1 && err === 1'b0, "rect engine finished without error");
            if (pass == 0) $display("INFO pass0 done after %0d cycles", guard);
        end
    endtask

    // read CORR gray word: eye 0 = 0x800000, eye 1 = 0x880000
    // CORR gray is 32 pixels per 256-bit word (LSB = first pixel), 20 words per row.
    task automatic check_gray(input integer eye, input integer y, input integer w,
                              input integer mode);
        integer k, x, exp, w32;
        logic [255:0] got;
        begin
            w32 = w / 2;
            got = mem[((eye == 0) ? 30'h0080_0000 : 30'h0088_0000) / 32 + y * 20 + w32];
            for (k = 0; k < 32; k = k + 1) begin
                x = w32 * 32 + k;
                // dy=0 everywhere: iy=y, so the bottom row (y=479, iy=479) is invalid
                if (y == 479)       exp = 0;
                else if (mode == 0) exp = (x <= 638) ? gray_px(eye, x) : 0;
                else if (mode == 1) exp = (x <= 637) ? gray_px(eye, x + 1) : 0;
                else begin
                    if (x >= 639) exp = 0;
                    else if (x == 319) exp = 96;
                    else exp = gray_px(eye, x);
                end
                if (got[8*k +: 8] !== exp[7:0]) begin
                    errors = errors + 1;
                    if (errors < 40)
                        $display("FAIL gray eye=%0d y=%0d x=%0d got=%0d exp=%0d (mode %0d)",
                                 eye, y, x, got[8*k +: 8], exp, mode);
                end
            end
        end
    endtask

    task automatic check_mask(input integer eye, input integer y, input integer x, input logic exp);
        integer p, wd, bitpos;
        logic [255:0] got;
        begin
            p = y * 640 + x;
            wd = p >> 8; bitpos = p & 255;
            got = mem[((eye == 0) ? 30'h0080_0000 : 30'h0088_0000) / 32 + 9600 + wd];
            if (got[bitpos] !== exp) begin
                errors = errors + 1;
                if (errors < 40) $display("FAIL mask eye=%0d y=%0d x=%0d got=%b exp=%b", eye, y, x, got[bitpos], exp);
            end
        end
    endtask

    integer pass;
    initial begin
        rst_n = 0; start = 0;
        raw_l_base = 30'h0000_0000; raw_r_base = 30'h0040_0000;
        lut_l_base = 30'h0090_0000; lut_r_base = 30'h00A0_0000;
        repeat (5) @(posedge clk);
        fill_raw;
        fill_lut(8'd0, 8'd0);
        rst_n = 1; repeat (5) @(posedge clk);

        // ---------- pass 0: identity ----------
        run_frame(0);
        check_gray(0, 0, 0, 0);  check_gray(0, 0, 19, 0); check_gray(0, 0, 20, 0); check_gray(0, 0, 39, 0);
        check_gray(1, 0, 0, 0);  check_gray(1, 0, 19, 0); check_gray(1, 0, 20, 0); check_gray(1, 0, 39, 0);
        check_gray(0, 479, 0, 0); check_gray(0, 479, 39, 0);
        check_gray(1, 479, 20, 0); check_gray(1, 479, 39, 0);
        check_mask(0, 0, 0, 1'b1);    check_mask(0, 0, 638, 1'b1); check_mask(0, 0, 639, 1'b0);
        check_mask(1, 0, 639, 1'b0);  check_mask(1, 479, 638, 1'b0); check_mask(1, 479, 639, 1'b0); check_mask(0, 478, 638, 1'b1);
        check_mask(0, 240, 320, 1'b1); check_mask(1, 100, 319, 1'b1);
        $display("INFO pass0 checks done (errors=%0d)", errors);

        // ---------- pass 1: dx=+8 (integer 1-pixel shift) ----------
        fill_lut(8'd8, 8'd0);
        run_frame(1);
        check_gray(0, 0, 0, 1);  check_gray(0, 0, 19, 1);  check_gray(0, 0, 20, 1);  check_gray(0, 0, 39, 1);
        check_gray(1, 0, 19, 1); check_gray(1, 479, 39, 1);
        check_mask(0, 0, 637, 1'b1); check_mask(0, 0, 638, 1'b0); check_mask(0, 0, 639, 1'b0);
        check_mask(1, 0, 637, 1'b1); check_mask(1, 0, 638, 1'b0);
        $display("INFO pass1 checks done (errors=%0d)", errors);

        // ---------- pass 2: dx=+4 (0.5 pixel bilinear) ----------
        fill_lut(8'd4, 8'd0);
        run_frame(2);
        check_gray(0, 0, 19, 2);  check_gray(0, 0, 20, 2);  check_gray(1, 0, 19, 2);
        check_gray(1, 0, 20, 2);  check_gray(0, 100, 39, 2); check_gray(1, 200, 0, 2);
        check_mask(0, 0, 639, 1'b0); check_mask(0, 0, 638, 1'b1); check_mask(1, 0, 638, 1'b1);
        $display("INFO pass2 checks done (errors=%0d)", errors);

        if (errors == 0) $display("TB_RECT_ENGINE_PASS");
        else             $display("TB_RECT_ENGINE_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
