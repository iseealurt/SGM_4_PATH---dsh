`timescale 1ns/1ps
// Unit testbench: soc_ov5640_init register sequence (shortened delays; ACK tied low).
module tb_ov5640_init;
    logic clk = 0; always #5 clk = ~clk;      // 100 MHz
    logic rst_n, start;
    wire done, busy, error, scl_oe, sda_oe, cam_rst_n;

    soc_ov5640_init #(
        .CLK_HZ(1_000_000), .RST_LOW_US(10), .RST_WAIT_US(20),
        .WR_GAP_US(1), .RESET_GAP_US(2), .RETRY_MAX(3)
    ) dut (
        .clk(clk), .rst_n(rst_n), .start(start), .done(done), .busy(busy), .error(error),
        .scl_oe(scl_oe), .sda_oe(sda_oe), .sda_in(1'b0), .cam_rst_n(cam_rst_n)
    );

    integer nstart = 0;
    logic [15:0] last_addr = 0;
    logic [7:0]  last_data = 0;
    always @(posedge clk) begin
        if (dut.sccb_start) begin
            nstart = nstart + 1;
            last_addr = dut.sccb_addr;
            last_data = dut.sccb_data;
        end
    end

    integer errors = 0, guard = 0;
    initial begin
        rst_n = 0; start = 0;
        repeat (5) @(posedge clk);
        rst_n = 1; repeat (2) @(posedge clk);
        start = 1;
        while (!done && guard < 4000000) begin @(posedge clk); guard = guard + 1; end
        if (!done) begin errors = errors + 1; $display("FAIL: init did not finish (error=%b nstart=%0d)", error, nstart); end
        $display("INFO: done=%b error=%b nstart=%0d last=%04h/%02h cam_rst_n=%b", done, error, nstart, last_addr, last_data, cam_rst_n);
        if (nstart != 254) errors = errors + 1;
        if (last_addr !== 16'h3821 || last_data !== 8'h00) errors = errors + 1;
        if (error !== 1'b0) errors = errors + 1;
        if (cam_rst_n !== 1'b1) errors = errors + 1;
        // entry 0 of the table must be 0x3103 / 0x11 : check via a small peek isn't stored, so check the
        // table module separately below.
        if (errors == 0) $display("TB_OV5640_INIT_PASS");
        else             $display("TB_OV5640_INIT_FAIL errors=%0d", errors);
        $finish;
    end

    // sanity: table entry 0 / 1 / 253
    logic [7:0] tidx;
    wire [23:0] tentry;
    soc_ov5640_table utbl (.idx(tidx), .entry(tentry));
    initial begin
        #1; tidx = 8'd0; #1;
        if (tentry !== 24'h310311) $display("FAIL table[0]=%h", tentry);
        tidx = 8'd1; #1;
        if (tentry !== 24'h300882) $display("FAIL table[1]=%h", tentry);
        tidx = 8'd253; #1;
        if (tentry !== 24'h382100) $display("FAIL table[253]=%h", tentry);
    end
endmodule
