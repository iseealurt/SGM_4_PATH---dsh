// Gate E / M0b: same AXI BFM traffic as the ModelSim DDR3-IP latency TB (tb_p2_ddr3_lat.sv),
// but run against hwsim ddr3_std (axi_ram + latency layer) in Verilator.
// The BFM is written for Verilator timing: drives at negedge, detects handshakes from
// posedge-registered hs_* flags (sampled values visible at the following negedge).
`timescale 1ns/1ps
module tb_mem_lat;
    reg ref_clk = 1'b0;
    always #4.0 ref_clk = ~ref_clk;
    reg resetn = 1'b1;
    wire core_clk, pll_lock, phy_pll_lock, gpll_lock, rst_gpll_lock, ddrphy_cpd_lock, ddr_init_done;

    reg  [29:0] axi_awaddr; reg [7:0] axi_awid, axi_awlen; reg [2:0] axi_awsize; reg [1:0] axi_awburst;
    reg         axi_awvalid; wire axi_awready;
    reg  [255:0] axi_wdata; reg [31:0] axi_wstrb; reg axi_wlast, axi_wvalid; wire axi_wready;
    reg         axi_bready; wire [7:0] axi_bid; wire [1:0] axi_bresp; wire axi_bvalid;
    reg  [29:0] axi_araddr; reg [7:0] axi_arid, axi_arlen; reg [2:0] axi_arsize; reg [1:0] axi_arburst;
    reg         axi_arvalid; wire axi_arready; reg axi_rready;
    wire [255:0] axi_rdata; wire axi_rvalid, axi_rlast; wire [7:0] axi_rid; wire [1:0] axi_rresp;

    ddr3_std #(
        .MEM_ROW_WIDTH(15), .MEM_COLUMN_WIDTH(10), .MEM_BANK_WIDTH(3), .MEM_DQ_WIDTH(32),
        .MEM_DM_WIDTH(4), .MEM_DQS_WIDTH(4), .CTRL_ADDR_WIDTH(28), .AXI_ADDR_SHIFT(2),
        .AXI_ADDR_WIDTH(30), .AXI_DATA_WIDTH(256), .DEVICE_ID(0)
    ) dut (
        .ref_clk(ref_clk), .resetn(resetn), .core_clk(core_clk),
        .pll_lock(pll_lock), .phy_pll_lock(phy_pll_lock), .gpll_lock(gpll_lock),
        .rst_gpll_lock(rst_gpll_lock), .ddrphy_cpd_lock(ddrphy_cpd_lock), .ddr_init_done(ddr_init_done),
        .axi_awaddr(axi_awaddr), .axi_awid(axi_awid), .axi_awlen(axi_awlen), .axi_awsize(axi_awsize),
        .axi_awburst(axi_awburst), .axi_awready(axi_awready), .axi_awvalid(axi_awvalid),
        .axi_wdata(axi_wdata), .axi_wstrb(axi_wstrb), .axi_wlast(axi_wlast), .axi_wvalid(axi_wvalid),
        .axi_wready(axi_wready), .axi_bready(axi_bready), .axi_bid(axi_bid), .axi_bresp(axi_bresp),
        .axi_bvalid(axi_bvalid),
        .axi_araddr(axi_araddr), .axi_arid(axi_arid), .axi_arlen(axi_arlen), .axi_arsize(axi_arsize),
        .axi_arburst(axi_arburst), .axi_arvalid(axi_arvalid), .axi_arready(axi_arready),
        .axi_rready(axi_rready), .axi_rdata(axi_rdata), .axi_rvalid(axi_rvalid), .axi_rlast(axi_rlast),
        .axi_rid(axi_rid), .axi_rresp(axi_rresp)
    );

    integer errors; integer checks;

    function [255:0] mkpat(input integer seed);
        integer kk; reg [255:0] v; reg [31:0] w;
        begin
            v = 256'd0;
            for (kk = 0; kk < 8; kk = kk + 1) begin
                w = (32'h9E37_79B9 * (seed*7 + kk + 3)) ^ 32'h5A5A_A5A5;
                v = {v[223:0], w};
            end
            mkpat = v;
        end
    endfunction

    integer cyc;
    initial cyc = 0;
    always @(posedge core_clk) cyc = cyc + 1;

    // handshake monitors sampled at posedge (pre-edge valid/ready), visible at negedge
    reg aw_hs_q, w_hs_q, b_hs_q, ar_hs_q, r_hs_q, rlast_q;
    reg [255:0] rdata_q; reg [7:0] rid_q; reg [1:0] rresp_q;
    always @(posedge core_clk) begin
        aw_hs_q <= axi_awvalid && axi_awready;
        w_hs_q  <= axi_wvalid && axi_wready;
        b_hs_q  <= axi_bvalid && axi_bready;
        ar_hs_q <= axi_arvalid && axi_arready;
        r_hs_q  <= axi_rvalid && axi_rready;
        if (axi_rvalid && axi_rready) begin
            rdata_q <= axi_rdata; rlast_q <= axi_rlast; rid_q <= axi_rid; rresp_q <= axi_rresp;
        end
    end

    task automatic lat_write(
        input [29:0] addr, input [7:0] id, input [7:0] len, input integer seed,
        output integer c_req, output integer c_aw, output integer c_w0,
        output integer c_wl, output integer c_b, output reg to);
        integer guard, wi; reg aw_done, w_done, b_done;
        begin
            to = 0; c_req = 0; c_aw = -1; c_w0 = -1; c_wl = -1; c_b = -1;
            aw_done = 0; w_done = 0; b_done = 0; wi = 0; guard = 0;
            @(negedge core_clk);
            axi_awaddr <= addr; axi_awid <= id; axi_awlen <= len; axi_awsize <= 3'd5; axi_awburst <= 2'b01; axi_awvalid <= 1'b1;
            axi_wdata <= mkpat(seed); axi_wstrb <= 32'hffff_ffff; axi_wlast <= (len == 0); axi_wvalid <= 1'b1; axi_bready <= 1'b1;
            c_req = cyc;
            while (!(aw_done && w_done) && guard < 8000) begin
                @(negedge core_clk); guard = guard + 1;
                if (aw_hs_q) begin c_aw = cyc; axi_awvalid <= 1'b0; aw_done = 1; end
                if (w_hs_q) begin
                    if (wi == 0) c_w0 = cyc;
                    if (wi == len) begin c_wl = cyc; axi_wvalid <= 1'b0; axi_wlast <= 1'b0; w_done = 1; end
                    else begin wi = wi + 1; axi_wdata <= mkpat(seed + wi); axi_wlast <= (wi == len); end
                end
            end
            if (!(aw_done && w_done)) begin to = 1; $display("LAT_ERR wr_timeout addr=%h len=%0d", addr, len); end
            guard = 0;
            while (!b_done && guard < 8000) begin
                @(negedge core_clk); guard = guard + 1;
                if (b_hs_q) begin c_b = cyc; b_done = 1; end
            end
            if (!b_done) begin to = 1; $display("LAT_ERR wr_b_timeout addr=%h len=%0d", addr, len); end
            axi_bready <= 1'b0;
            @(negedge core_clk);
        end
    endtask

    task automatic lat_read(
        input [29:0] addr, input [7:0] id, input [7:0] len, input integer seed,
        output integer c_req, output integer c_ar, output integer c_r0,
        output integer c_rl, output integer c_beats, output integer mism, output reg to);
        integer guard; reg done;
        begin
            to = 0; c_req = 0; c_ar = -1; c_r0 = -1; c_rl = -1; c_beats = 0; mism = 0; done = 0; guard = 0;
            @(negedge core_clk);
            axi_araddr <= addr; axi_arid <= id; axi_arlen <= len; axi_arsize <= 3'd5; axi_arburst <= 2'b01; axi_arvalid <= 1'b1; axi_rready <= 1'b1;
            c_req = cyc;
            while (!(c_ar >= 0) && guard < 8000) begin
                @(negedge core_clk); guard = guard + 1;
                if (ar_hs_q) begin c_ar = cyc; axi_arvalid <= 1'b0; end
            end
            if (c_ar < 0) begin to = 1; $display("LAT_ERR rd_ar_timeout addr=%h len=%0d", addr, len); end
            guard = 0;
            while (!done && guard < 30000) begin
                @(negedge core_clk); guard = guard + 1;
                if (r_hs_q) begin
                    if (c_beats == 0) c_r0 = cyc;
                    if (rdata_q !== mkpat(seed + c_beats)) mism = mism + 1;
                    c_beats = c_beats + 1;
                    if (c_beats == len + 1) begin c_rl = cyc; done = 1; end
                end
            end
            if (!done) begin to = 1; $display("LAT_ERR rd_r_timeout addr=%h len=%0d got=%0d", addr, len, c_beats); end
            axi_rready <= 1'b0;
            @(negedge core_clk);
        end
    endtask

    initial begin : main
        integer li, ii, n, L, to, seed;
        integer c_req, c_aw, c_w0, c_wl, c_b, c_ar, c_r0, c_rl, c_beats, mism;
        reg [29:0] addr;
        integer lens [0:3];
        integer nper [0:3];
        errors = 0; checks = 0;
        axi_awaddr=0; axi_awid=0; axi_awlen=0; axi_awsize=3'd5; axi_awburst=2'b01; axi_awvalid=0;
        axi_wdata=0; axi_wstrb=32'hffffffff; axi_wlast=0; axi_wvalid=0; axi_bready=0;
        axi_araddr=0; axi_arid=0; axi_arlen=0; axi_arsize=3'd5; axi_arburst=2'b01; axi_arvalid=0; axi_rready=0;
        resetn = 1'b0; #200 resetn = 1'b1;
        wait (ddr_init_done === 1'b1);
        $display("LAT INIT_DONE at %0t ns", $time);
        repeat (20) @(posedge core_clk);

        lens[0]=0; lens[1]=7; lens[2]=15; lens[3]=255;
        nper[0]=32; nper[1]=32; nper[2]=32; nper[3]=16;
        for (li = 0; li < 4; li = li + 1) begin
            L = lens[li]; n = nper[li];
            for (ii = 0; ii < n; ii = ii + 1) begin
                addr = 30'h0100_0000 + li * 30'h0008_0000 + ii * ((L + 1) * 32);
                seed = 100000 + li*1000 + ii*300;
                lat_write(addr, 8'h40 + li[7:0], L[7:0], seed, c_req, c_aw, c_w0, c_wl, c_b, to);
                $display("LAT wr len=%0d idx=%0d addr=%h c_req=%0d c_aw=%0d c_w0=%0d c_wl=%0d c_b=%0d to=%0d", L, ii, addr, c_req, c_aw, c_w0, c_wl, c_b, to);
            end
        end
        for (li = 0; li < 4; li = li + 1) begin
            L = lens[li]; n = nper[li];
            for (ii = 0; ii < n; ii = ii + 1) begin
                addr = 30'h0100_0000 + li * 30'h0008_0000 + ii * ((L + 1) * 32);
                seed = 100000 + li*1000 + ii*300;
                lat_read(addr, 8'h50 + li[7:0], L[7:0], seed, c_req, c_ar, c_r0, c_rl, c_beats, mism, to);
                $display("LAT rd len=%0d idx=%0d addr=%h c_req=%0d c_ar=%0d c_r0=%0d c_rl=%0d beats=%0d mism=%0d to=%0d", L, ii, addr, c_req, c_ar, c_r0, c_rl, c_beats, mism, to);
            end
        end
        $display("LAT_DONE errors=%0d at %0t ns", errors, $time);
        $finish;
    end

    initial begin
        #2000000;
        $display("LAT_WATCHDOG at %0t ns", $time);
        $finish;
    end
endmodule
