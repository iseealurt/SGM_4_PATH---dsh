// SoC Link Bench — hwsim: minimal behavioural Pango GTP primitive shims (Verilator).
// Only the primitives actually instantiated by soc_top are provided here.
`timescale 1ns/1ps

module GTP_INBUFDS (
    input  wire I,
    input  wire IB,
    output wire O
);
    assign O = I;
endmodule

module GTP_CLKBUFG (
    input  wire CLKIN,
    output wire CLKOUT
);
    assign CLKOUT = CLKIN;
endmodule
