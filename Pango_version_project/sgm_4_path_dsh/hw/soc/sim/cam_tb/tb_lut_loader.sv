`timescale 1ns/1ps
// Unit testbench: soc_lut_loader + soc_lut_preload_src + behavioural AXI4 write memory.
module tb_lut_loader;
    logic clk = 0; always #4 clk = ~clk;      // 125 MHz
    logic rst_n, start;
    wire busy, done, lut_valid, lut_err_hdr, lut_err_crc;
    wire fl_req; wire [31:0] fl_addr; wire [7:0] fl_data;
    // AXI
    wire [7:0] awid, awlen, bid; wire [29:0] awaddr; wire [2:0] awsize;
    wire [1:0] awburst, bresp; wire awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    wire [255:0] wdata; wire [31:0] wstrb;

    soc_lut_preload_src u_src (.fl_addr(fl_addr), .fl_data(fl_data));

    soc_lut_loader u_loader (
        .clk(clk), .rst_n(rst_n), .start(start),
        .busy(busy), .done(done), .lut_valid(lut_valid),
        .lut_err_hdr(lut_err_hdr), .lut_err_crc(lut_err_crc),
        .fl_req(fl_req), .fl_addr(fl_addr), .fl_valid(1'b1), .fl_data(fl_data),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(awsize),
        .m_axi_awburst(awburst), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast), .m_axi_wvalid(wvalid),
        .m_axi_wready(wready), .m_axi_bid(bid), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid),
        .m_axi_bready(bready)
    );

    localparam int MEMW = 350000;
    logic [255:0] mem [0:MEMW-1];
    logic wbusy, bvalid_q; logic [29:0] aw_q; logic [7:0] awlen_q; logic [4:0] wcnt;
    integer n_bursts = 0, n_wbeats = 0, n_bad_len = 0, n_bad_strb = 0, n_bad_addr = 0;
    integer exp_burst = 0;
    assign awready = !wbusy && !bvalid_q;
    assign wready  = wbusy;
    assign bvalid  = bvalid_q;
    assign bresp   = 2'b00;
    assign bid     = 8'd0;
    always_ff @(posedge clk) begin
        if (!rst_n) begin wbusy <= 1'b0; bvalid_q <= 1'b0; wcnt <= 5'd0; end
        else begin
            if (awvalid && awready) begin
                aw_q <= awaddr; awlen_q <= awlen; wbusy <= 1'b1; wcnt <= 5'd0;
                if (awlen != 8'd15) n_bad_len = n_bad_len + 1;
                if (awaddr !== ((exp_burst < 1200) ? (30'h0090_0000 + exp_burst * 512)
                                                   : (30'h00A0_0000 + (exp_burst - 1200) * 512)))
                    n_bad_addr = n_bad_addr + 1;
                n_bursts = n_bursts + 1;
                exp_burst = exp_burst + 1;
            end
            if (wvalid && wready) begin
                mem[aw_q[29:5] + wcnt] <= wdata;
                n_wbeats = n_wbeats + 1;
                if (wstrb != 32'hFFFF_FFFF) n_bad_strb = n_bad_strb + 1;
                wcnt <= wcnt + 5'd1;
                if (wlast) begin wbusy <= 1'b0; bvalid_q <= 1'b1; end
            end
            if (bvalid_q && bready) bvalid_q <= 1'b0;
        end
    end

    integer errors = 0, guard = 0, i;
    initial begin
        rst_n = 0; start = 0;
        repeat (5) @(posedge clk);
        rst_n = 1; repeat (3) @(posedge clk);
        start = 1; @(posedge clk); start = 0;
        while (!done && guard < 4000000) begin @(posedge clk); guard = guard + 1; end
        $display("INFO lut loader: done=%b busy=%b lut_valid=%b err_hdr=%b err_crc=%b guard=%0d",
                 done, busy, lut_valid, lut_err_hdr, lut_err_crc, guard);
        $display("INFO bursts=%0d wbeats=%0d bad_len=%0d bad_strb=%0d bad_addr=%0d",
                 n_bursts, n_wbeats, n_bad_len, n_bad_strb, n_bad_addr);
        $display("DBG hdr0..3=%h %h %h %h crc_calc=%h hcrc=%h ver=%h hsize=%h w=%h h=%h fmt=%h rsv0=%h",
                 u_loader.hdr[0], u_loader.hdr[1], u_loader.hdr[2], u_loader.hdr[3],
                 u_loader.hdr_crc_calc, u_loader.h_hcrc, u_loader.h_ver, u_loader.h_hsize,
                 u_loader.h_w, u_loader.h_h, u_loader.h_fmt, u_loader.h_rsv0);
        $display("DBG loff=%h lsize=%h lcrc=%h roff=%h rsize=%h rcrc=%h rsvd_ok=%b hdr_ok=%b",
                 u_loader.h_loff, u_loader.h_lsize, u_loader.h_lcrc, u_loader.h_roff,
                 u_loader.h_rsize, u_loader.h_rcrc, u_loader.h_rsvd_ok, u_loader.hdr_ok);
        if (done !== 1'b1 || lut_valid !== 1'b1) errors = errors + 1;
        if (lut_err_hdr !== 1'b0 || lut_err_crc !== 1'b0) errors = errors + 1;
        if (n_bursts != 2400 || n_wbeats != 38400) errors = errors + 1;
        if (n_bad_len != 0 || n_bad_strb != 0 || n_bad_addr != 0) errors = errors + 1;
        // sanity: first/last written words (identity LUT -> all zero bytes)
        if (mem[30'h0090_0000 >> 5] !== 256'd0) errors = errors + 1;
        if (mem[(30'h00A0_0000 >> 5) + 19199] !== 256'd0) errors = errors + 1;
        if (errors == 0) $display("TB_LUT_LOADER_PASS");
        else             $display("TB_LUT_LOADER_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
