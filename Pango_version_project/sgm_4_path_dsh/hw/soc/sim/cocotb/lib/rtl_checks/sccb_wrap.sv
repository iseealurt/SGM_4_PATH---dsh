// Wrapper for the lib RTL check: exposes resolved open-drain bus lines for the
// cocotb SccbSlave model and lets cocotb drive the slave pull-down directly.
// (Accelerated TICK_DIV=4; the SCCB FSM is identical to the 250 kHz config.)
`timescale 1ns/1ps
module sccb_wrap (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic [15:0] addr,
    input  logic [7:0]  data,
    output logic        busy,
    output logic        done,
    output logic        nack,
    output logic        scl_line,
    output logic        sda_line,
    input  logic        slave_sda_low
);
    logic scl_oe, sda_oe;
    assign scl_line = scl_oe ? 1'b0 : 1'b1;
    assign sda_line = (sda_oe | slave_sda_low) ? 1'b0 : 1'b1;
    soc_sccb_wr #(.TICK_DIV(4)) dut (
        .clk(clk), .rst_n(rst_n), .start(start), .addr(addr), .data(data),
        .busy(busy), .done(done), .nack(nack),
        .scl_oe(scl_oe), .sda_oe(sda_oe), .sda_in(sda_line)
    );
endmodule
