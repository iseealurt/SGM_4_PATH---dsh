`timescale 1ns/1ps
// AXIL-only top smoke/golden test on the 32x12 small vectors.
module tb_axil_top;
    localparam int W = 32;
    localparam int H = 12;
    localparam int TOTAL = W * H;
    logic clk;
    logic sgm_clk;
    logic rst_n;
    logic [7:0]  awaddr;
    logic [2:0]  awprot;
    logic        awvalid, awready;
    logic [31:0] wdata;
    logic [3:0]  wstrb;
    logic        wvalid, wready;
    logic [1:0]  bresp;
    logic        bvalid, bready;
    logic [7:0]  araddr;
    logic [2:0]  arprot;
    logic        arvalid, arready;
    logic [31:0] rdata;
    logic [1:0]  rresp;
    logic        rvalid, rready;

    logic [15:0] pix [0:TOTAL-1];
    logic [63:0] exp [0:TOTAL-1];
    int i, out_idx, errors, to;
    logic [31:0] st, lo, hi;
    logic [63:0] got;

    initial clk = 1'b0;
    initial sgm_clk = 1'b0;
    always #5 clk = ~clk;           // 100 MHz AXI clock
    always #8 sgm_clk = ~sgm_clk;   // 62.5 MHz SGM core clock

    sgm_axil_top #(
        .IMG_WIDTH(W), .IMG_HEIGHT(H), .MAX_MATCH_DEPTH_WIDTH(5),
        .SGM_P1(3), .SGM_P2(24), .SGM_INVALID_COST(48),
        .CONF_THRESH_DEFAULT(8), .USE_FPGA_BACKEND(1)
    ) u_dut (
        .aclk(clk), .aresetn(rst_n), .sgm_clk(sgm_clk),
        .s_axil_awaddr(awaddr), .s_axil_awprot(awprot),
        .s_axil_awvalid(awvalid), .s_axil_awready(awready),
        .s_axil_wdata(wdata), .s_axil_wstrb(wstrb),
        .s_axil_wvalid(wvalid), .s_axil_wready(wready),
        .s_axil_bresp(bresp), .s_axil_bvalid(bvalid), .s_axil_bready(bready),
        .s_axil_araddr(araddr), .s_axil_arprot(arprot),
        .s_axil_arvalid(arvalid), .s_axil_arready(arready),
        .s_axil_rdata(rdata), .s_axil_rresp(rresp),
        .s_axil_rvalid(rvalid), .s_axil_rready(rready)
    );

    task automatic axil_write(input [7:0] a, input [31:0] d);
        logic aw_done, w_done;
        begin
            @(negedge clk);
            awaddr = a; wdata = d; wstrb = 4'hF;
            awvalid = 1'b1; wvalid = 1'b1; aw_done = 0; w_done = 0;
            while (!(aw_done && w_done)) begin
                @(posedge clk);
                if (awvalid && awready) aw_done = 1'b1;
                if (wvalid && wready) w_done = 1'b1;
                @(negedge clk);
                if (aw_done) awvalid = 1'b0;
                if (w_done) wvalid = 1'b0;
            end
            bready = 1'b0;
            while (!bvalid) @(negedge clk);
            bready = 1'b1;
            @(posedge clk);
            @(negedge clk);
            bready = 1'b0;
            if (bresp != 2'b00) begin
                $display("ERR bresp=%b addr=%h data=%h", bresp, a, d);
                errors = errors + 1;
            end
        end
    endtask

    task automatic axil_read(input [7:0] a, output [31:0] d);
        begin
            @(negedge clk);
            araddr = a; arvalid = 1'b1;
            @(posedge clk);
            while (!(arvalid && arready)) @(posedge clk);
            @(negedge clk);
            arvalid = 1'b0;
            rready = 1'b0;
            while (!rvalid) @(negedge clk);
            d = rdata;
            if (rresp != 2'b00) errors = errors + 1;
            rready = 1'b1;
            @(posedge clk);
            @(negedge clk);
            rready = 1'b0;
        end
    endtask

    task automatic drain_outputs;
        begin
            axil_read(8'h08, st);
            while (st[2]) begin
                axil_read(8'h10, lo);
                axil_read(8'h14, hi);
                got = {hi, lo};
                if (out_idx < TOTAL) begin
                    if (got !== exp[out_idx]) begin
                        errors = errors + 1;
                        if (errors <= 8)
                            $display("MISMATCH out %0d got=%h exp=%h", out_idx, got, exp[out_idx]);
                    end
                end
                out_idx = out_idx + 1;
                axil_read(8'h08, st);
            end
        end
    endtask

    initial begin
        $readmemh("small_pix.hex", pix);
        $readmemh("small_exp_out.hex", exp);
        awaddr = 0; awprot = 0; awvalid = 0; wdata = 0; wstrb = 0; wvalid = 0;
        bready = 0; araddr = 0; arprot = 0; arvalid = 0; rready = 0;
        errors = 0; out_idx = 0; rst_n = 1'b0;
        repeat (4) @(posedge sgm_clk);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);
        axil_read(8'h18, st);
        $display("CAP0=%h", st);
        axil_write(8'h04, 32'h0000_0308); // fill_max=0, cfg=0011, thresh=8
        axil_write(8'h00, 32'h0000_0001); // START
        for (i = 0; i < TOTAL; i = i + 1) begin
            axil_write(8'h0C, {16'd0, pix[i]});
            drain_outputs();
        end
        to = 0;
        while ((out_idx < TOTAL) && (to < 200000)) begin
            drain_outputs();
            to = to + 1;
        end
        $display("DONE out_idx=%0d errors=%0d", out_idx, errors);
        if ((out_idx == TOTAL) && (errors == 0))
            $display("PASS");
        else
            $display("FAIL");
        $finish;
    end
endmodule
