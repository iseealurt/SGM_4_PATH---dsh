`timescale 1ns/1ps
module tb_sccb;
    logic clk = 1'b0;
    always #5 clk = ~clk;              // 100 MHz
    logic rst_n, start;
    logic [15:0] addr;
    logic [7:0]  data;
    wire busy, done, nack, scl_oe, sda_oe;
    logic slave_low;
    wire sda_line;
    wire scl_line;
    assign sda_line = (sda_oe | slave_low) ? 1'b0 : 1'b1;
    assign scl_line = scl_oe ? 1'b0 : 1'b1;

    soc_sccb_wr #(.TICK_DIV(4)) dut (
        .clk(clk), .rst_n(rst_n), .start(start), .addr(addr), .data(data),
        .busy(busy), .done(done), .nack(nack), .scl_oe(scl_oe), .sda_oe(sda_oe),
        .sda_in(sda_line)
    );

    // ------------------------------------------------------------------
    // behavioural SCCB slave: samples bytes at scl rising edges and drives
    // ACK low during the 9th clock if ack_en is set
    // ------------------------------------------------------------------
    bit ack_en;
    logic [7:0] rx [0:3];
    integer byte_i, bit_i;
    initial begin : slave
        slave_low = 1'b0;
        byte_i = 0; bit_i = 0;
        forever begin
            // wait for START: sda falling while scl high
            @(negedge sda_line);
            if (scl_line === 1'b1) begin
                for (byte_i = 0; byte_i < 4; byte_i = byte_i + 1) begin
                    for (bit_i = 0; bit_i < 8; bit_i = bit_i + 1) begin
                        @(posedge scl_line);
                        rx[byte_i] = {rx[byte_i][6:0], sda_line};
                    end
                    // drive ACK during the 9th clock
                    if (ack_en) slave_low = 1'b1;
                    @(posedge scl_line);
                    if (ack_en && sda_line !== 1'b0) $display("TB_WARN: ack not low at 9th clock");
                    @(negedge scl_line);
                    slave_low = 1'b0;
                end
                byte_i = 0;
                // wait for STOP (sda rising while scl high)
                wait (sda_line === 1'b1 && scl_line === 1'b1);
            end
        end
    end

    integer errors = 0;
    initial begin
        rst_n = 1'b0; start = 1'b0; addr = 16'h3103; data = 8'h11; ack_en = 1'b1;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);
        @(negedge clk); start = 1'b1;
        @(negedge clk); start = 1'b0;
        wait (done === 1'b1);
        @(posedge clk);
        $display("TB_SCCB first txn: nack=%0b rx0=%02h rx1=%02h rx2=%02h rx3=%02h",
                 nack, rx[0], rx[1], rx[2], rx[3]);
        if (nack !== 1'b0) errors = errors + 1;
        if (rx[0] !== 8'h78 || rx[1] !== 8'h31 || rx[2] !== 8'h03 || rx[3] !== 8'h11) errors = errors + 1;
        repeat (20) @(posedge clk);
        // second transaction: no ACK from the slave -> nack must be 1
        ack_en = 1'b0;
        @(negedge clk); addr = 16'h3008; data = 8'h82; start = 1'b1;
        @(negedge clk); start = 1'b0;
        wait (done === 1'b1);
        @(posedge clk);
        $display("TB_SCCB second txn (no ack): nack=%0b busy=%0b", nack, busy);
        if (nack !== 1'b1) errors = errors + 1;
        if (errors == 0) $display("TB_SCCB_PASS");
        else             $display("TB_SCCB_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
