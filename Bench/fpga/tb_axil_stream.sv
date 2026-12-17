`timescale 1ns/1ps
// End-to-end AXI4-Lite streaming throughput bench for sgm_axil_top.
// Drives DATA_IN writes and DATA_OUT_LO/HI reads concurrently at the final
// 100 MHz AXI / 62.5 MHz SGM clocks (640x480) and reports the frame time
// from START to the last output word.  DW overrides D=2^DW (default 5 -> 32).
module tb_axil_stream #(
    parameter int DW = 5
);
    localparam int W = 640;
    localparam int H = 480;
    localparam int TOTAL = W * H;

    logic clk, sgm_clk, rst_n;
    logic [7:0] awaddr, araddr;
    logic [2:0] awprot, arprot;
    logic awvalid, awready, wvalid, wready, bvalid, bready;
    logic [31:0] wdata, rdata;
    logic [3:0] wstrb;
    logic [1:0] bresp, rresp;
    logic arvalid, arready, rvalid, rready;
    int unsigned cyc;
    int unsigned b_count;
    int unsigned last_word_cyc;
    int unsigned out_words;
    logic [31:0] st;
    logic [31:0] lo, hi;

    initial clk = 1'b0;
    initial sgm_clk = 1'b0;
    always #5 clk = ~clk;       // 100 MHz AXI
    always #8 sgm_clk = ~sgm_clk; // 62.5 MHz SGM

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) cyc <= 0;
        else cyc <= cyc + 1;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) b_count <= 0;
        else if (bvalid && bready) b_count <= b_count + 1;
    end

    sgm_axil_top #(
        .IMG_WIDTH(W), .IMG_HEIGHT(H), .MAX_MATCH_DEPTH_WIDTH(DW),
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
        int unsigned target;
        begin
            @(negedge clk);
            target = b_count + 1;
            awaddr = a; wdata = d; wstrb = 4'hF;
            awvalid = 1'b1; wvalid = 1'b1; bready = 1'b1;
            do @(posedge clk); while (!(awvalid && awready) || !(wvalid && wready));
            @(negedge clk);
            awvalid = 1'b0; wvalid = 1'b0;
            while (b_count < target) @(negedge clk);
        end
    endtask

    task automatic axil_read(input [7:0] a, output [31:0] d);
        begin
            @(negedge clk);
            araddr = a; arvalid = 1'b1; rready = 1'b1;
            do @(posedge clk); while (!(arvalid && arready));
            @(negedge clk);
            arvalid = 1'b0;
            while (!rvalid) @(negedge clk);
            d = rdata;
            @(posedge clk);
            @(negedge clk);
        end
    endtask

    task automatic send_inputs;
        int i;
        logic [7:0] l, r;
        begin
            for (i = 0; i < TOTAL; i = i + 1) begin
                l = i[7:0];
                r = (i * 3 + 8'h5A) & 8'hFF;
                axil_write(8'h0C, {16'd0, r, l});
            end
        end
    endtask

    task automatic drain_outputs;
        begin
            while (out_words < TOTAL) begin
                axil_read(8'h10, lo);
                axil_read(8'h14, hi);
                out_words = out_words + 1;
                if (out_words == TOTAL) last_word_cyc = cyc;
            end
        end
    endtask

    initial begin
        int unsigned start_cyc;
        awaddr = 0; awprot = 0; awvalid = 0; wdata = 0; wstrb = 0; wvalid = 0;
        bready = 0; araddr = 0; arprot = 0; arvalid = 0; rready = 0;
        out_words = 0; last_word_cyc = 0; rst_n = 1'b0;
        repeat (4) @(posedge sgm_clk);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(negedge clk);
        bready = 1'b1;
        axil_write(8'h04, 32'h0000_0308);
        axil_write(8'h00, 32'h0000_0001);
        start_cyc = cyc;
        fork
            send_inputs();
            drain_outputs();
        join
        axil_read(8'h08, st);
        $display("STREAM DONE words=%0d cycles=%0d fps=%.4f status=%h",
                 out_words, last_word_cyc - start_cyc,
                 (100000000.0) / (last_word_cyc - start_cyc), st);
        if (out_words == TOTAL) $display("PASS");
        else $display("FAIL");
        $finish;
    end
endmodule
