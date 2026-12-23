// SoC Link Bench — hwsim: OSERDES/serialiser stub for the TMDS output.
// Replaces hw/soc/rtl/outputserdes.v (same module name and ports) for Verilator.
// The bench captures TMDS at the 10-bit symbol level (u_disp_out.u_rgb2tmds.pdataoutraw),
// i.e. BEFORE serialisation; the serial pins are therefore tied off in this profile.
// (Pin-level serial capture is a later/optional profile using a real 10:1 model.)
`timescale 1ns/1ps

module outputserdes #(
    parameter KPARALLELWIDTH = 10
)(
    input  wire                  pixelclk,
    input  wire                  serialclk,
    input  wire                  rstn,
    input  wire [KPARALLELWIDTH-1:0] pdataout,
    output wire                  sdataout_p,
    output wire                  sdataout_n
);
    assign sdataout_p = 1'b0;
    assign sdataout_n = 1'b1;
endmodule
