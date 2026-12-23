`timescale 1ns/1ps
// Unit testbench: soc_display_out + soc_display_fetch + soc_display_linebuf
// (TMDS primitives replaced by stub_serdes.v; only the pixel datapath is checked).
//  - hold_valid_l/r = 1, hold_valid_p = 0
//  - raw L / R rows are preloaded (480 rows x 40 words, pixel = 0xA000+x / 0x5000+x)
//  - monitors the internal pix565 for every active pixel from vcnt=73 (ypos 32)
//    up to ypos 570: L and R regions must deliver the full 640x480 frames,
//    the pseudo region (en_p=0) and all non-region pixels must be black.
module tb_display;
    logic pix_clk = 0; always #5 pix_clk = ~pix_clk;   // nominal 100 MHz (functional)
    logic aclk = 0;    always #4 aclk = ~aclk;         // 125 MHz fetch clock
    logic rst_pix_n, rst_a_n;

    // display_out <-> fetch / linebuf
    wire [5:0]  ready_tog;
    wire [63:0] q_l0, q_l1, q_r0, q_r1, q_p0, q_p1;
    wire [7:0]  ra;
    wire [10:0] disp_line_gray;
    wire        frame_tog;
    wire [29:0] raw_l_base, raw_r_base, pseudo_base;
    wire        en_l, en_r, en_p;
    wire [7:0]  wa;
    wire [63:0] wd;
    wire        we_l, we_r, we_p, wbank;
    wire [10:0] dbg_x, dbg_y;
    wire        dbg_de, dbg_hsync, dbg_vsync;
    wire        tmds_clk_p, tmds_clk_n;
    wire [2:0]  tmds_data_p, tmds_data_n;
    wire [10:0] fetch_dbg_line;
    wire        fetch_err;

    // AXI read master (fetch) -> behavioural memory
    wire [7:0]   arid; wire [29:0] araddr; wire [7:0] arlen; wire [2:0] arsize;
    wire [1:0]   arburst; wire arvalid, arready; wire [255:0] rdata;
    wire [7:0]   rid; wire [1:0] rresp; wire rlast, rvalid, rready;
    assign rid = 8'd0; assign rresp = 2'b00;

    soc_display_out u_out (
        .pix_clk(pix_clk), .rst_n(rst_pix_n), .tmds_clk(pix_clk), .oclkdiv(pix_clk),
        .ready_tog(ready_tog),
        .q_l0(q_l0), .q_l1(q_l1), .q_r0(q_r0), .q_r1(q_r1), .q_p0(q_p0), .q_p1(q_p1),
        .hold_slot_l(2'd0), .hold_slot_r(2'd0), .hold_slot_p(2'd0),
        .hold_valid_l(1'b1), .hold_valid_r(1'b1), .hold_valid_p(1'b0),
        .frame_tog(frame_tog),
        .disp_raw_l_base(raw_l_base), .disp_raw_r_base(raw_r_base), .disp_pseudo_base(pseudo_base),
        .disp_en_l(en_l), .disp_en_r(en_r), .disp_en_p(en_p),
        .ra(ra), .disp_line_gray(disp_line_gray),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
        .tmds_data_p(tmds_data_p), .tmds_data_n(tmds_data_n),
        .dbg_x(dbg_x), .dbg_y(dbg_y), .dbg_de(dbg_de), .dbg_hsync(dbg_hsync), .dbg_vsync(dbg_vsync)
    );

    soc_display_fetch u_fetch (
        .clk(aclk), .rst_n(rst_a_n), .disp_line_gray(disp_line_gray),
        .raw_l_base(raw_l_base), .raw_r_base(raw_r_base), .pseudo_base(pseudo_base),
        .en_l(en_l), .en_r(en_r), .en_p(en_p),
        .ready_tog(ready_tog),
        .we_l(we_l), .we_r(we_r), .we_p(we_p), .wbank(wbank), .wa(wa), .wd(wd),
        .dbg_line(fetch_dbg_line),
        .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen), .m_axi_arsize(arsize),
        .m_axi_arburst(arburst), .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rdata(rdata), .m_axi_rid(rid), .m_axi_rresp(rresp), .m_axi_rlast(rlast),
        .m_axi_rvalid(rvalid), .m_axi_rready(rready), .err(fetch_err)
    );

    soc_display_linebuf u_lb (
        .wclk(aclk), .we_l(we_l), .we_r(we_r), .we_p(we_p), .wbank(wbank), .wa(wa), .wd(wd),
        .rclk(pix_clk), .ra(ra),
        .q_l0(q_l0), .q_l1(q_l1), .q_r0(q_r0), .q_r1(q_r1), .q_p0(q_p0), .q_p1(q_p1)
    );

    // ---------------- AXI4 read memory: INCR bursts of ARLEN+1 beats ----------------
    localparam int MEMW = 160000;
    logic [255:0] mem [0:MEMW-1];
    logic rbusy; logic [29:0] ar_q; logic [7:0] arlen_q; logic [8:0] rbeat;
    assign arready = !rbusy;
    assign rvalid  = rbusy;
    assign rlast   = (rbeat == {1'b0, arlen_q});
    assign rdata   = mem[(ar_q >> 5) + rbeat];
    always_ff @(posedge aclk) begin
        if (!rst_a_n) begin rbusy <= 1'b0; rbeat <= 9'd0; ar_q <= 30'd0; arlen_q <= 8'd0; end
        else begin
            if (arvalid && arready) begin
                ar_q <= araddr; arlen_q <= arlen; rbusy <= 1'b1; rbeat <= 9'd0;
            end else if (rvalid && rready) begin
                if (rlast) rbusy <= 1'b0;
                rbeat <= rbeat + 9'd1;
            end
        end
    end

    // ---------------- monitor the pixel pipeline ----------------
    integer errors = 0;
    integer n_l = 0, n_r = 0, n_p = 0, n_black = 0;
    integer exp;
    integer last_err_y = -1;
    logic [10:0] prev_x = 0, prev_y = 0;
    logic prev_de = 0;
    always @(posedge pix_clk) begin
        if (!rst_pix_n) begin
            prev_x <= 0; prev_y <= 0; prev_de <= 0;
        end else begin
            prev_x <= dbg_x; prev_y <= dbg_y; prev_de <= dbg_de;
            if (u_out.de_q && u_out.rsel_q == 2'd1) begin
                exp = (((prev_y - 11'd32) & 11'd7) << 10) + (prev_x - 11'd160);
                n_l = n_l + 1;
                if (u_out.pix565 !== exp[15:0]) begin
                    errors = errors + 1;
                    if (prev_y != last_err_y) begin
                        last_err_y = prev_y;
                        $display("FAILROW L y=%0d x=%0d got=%h exp=%h", prev_y, prev_x, u_out.pix565, exp[15:0]);
                    end
                end
            end else if (u_out.de_q && u_out.rsel_q == 2'd2) begin
                exp = 16'h4000 + (((prev_y - 11'd32) & 11'd7) << 10) + (prev_x - 11'd1120);
                n_r = n_r + 1;
                if (u_out.pix565 !== exp[15:0]) begin
                    errors = errors + 1;
                    if (errors < 12) $display("FAIL R pixel y=%0d x=%0d got=%h exp=%h", prev_y, prev_x, u_out.pix565, exp[15:0]);
                end
            end else if (u_out.de_q) begin
                // region 3 (pseudo, en_p=0 -> invalid -> black) or no region (black)
                if (u_out.rsel_q == 2'd3) n_p = n_p + 1;
                else                      n_black = n_black + 1;
                if (u_out.pix565 !== 16'h0000) begin
                    errors = errors + 1;
                    if (errors < 12) $display("FAIL expected black y=%0d x=%0d got=%h rsel=%0d", prev_y, prev_x, u_out.pix565, u_out.rsel_q);
                end
            end
        end
    end

    // ---------------- memory preload + run ----------------
    integer y, w, k, x;
    logic [255:0] wd_l;
    initial begin
        rst_pix_n = 0; rst_a_n = 0;
        // preload raw L (base 0) and raw R (base 0x40_0000) full frames: 480 rows x 40 words
        for (y = 0; y < 480; y = y + 1)
            for (w = 0; w < 40; w = w + 1) begin
                for (k = 0; k < 16; k = k + 1) begin
                    x = w * 16 + k;
                    wd_l[16*k +: 16] = ((y & 7) << 10) + x;   // row-dependent (mod 8)
                end
                mem[y * 40 + w] = wd_l;
                for (k = 0; k < 16; k = k + 1) begin
                    x = w * 16 + k;
                    wd_l[16*k +: 16] = 16'h4000 + ((y & 7) << 10) + x;
                end
                mem[(30'h0040_0000 >> 5) + y * 40 + w] = wd_l;
            end
        repeat (5) @(posedge aclk);
        rst_a_n = 1; rst_pix_n = 1;

        // run until ypos == 570 (vcnt 611): raw regions fully covered + first 9 pseudo lines
        wait (dbg_y == 11'd570);
        @(posedge pix_clk); @(posedge pix_clk);
        $display("INFO display counts: L=%0d R=%0d pseudo=%0d black=%0d errors=%0d",
                 n_l, n_r, n_p, n_black, errors);
        if (n_l != 307200 || n_r != 307200) begin
            errors = errors + 1;
            $display("FAIL expected 307200 checked pixels per raw region");
        end
        if (n_p != 640 * 9) $display("INFO pseudo-area pixels seen: %0d", n_p);
        if (errors == 0) $display("TB_DISPLAY_PASS");
        else             $display("TB_DISPLAY_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
