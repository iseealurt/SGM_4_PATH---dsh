// SoC Link Bench — hwsim: behavioural PLLs (same module names/ports as hw/soc/ip/soc_pll_*).
// Frequencies follow the IP configuration (see hw/soc/ip/soc_pll_*/soc_pll_*.idf):
//   soc_pll_sys : clkin1 125MHz -> clkout0=100MHz (aclk100), clkout1=62.5MHz (sgm_clk)
//   soc_pll_disp: clkin1  27MHz -> clkout0=148.5MHz (pix), clkout1=742.5MHz (TMDS serial)
// NOTE: the 742.5MHz serial clock is gated OFF by default (only the OSERDES serialiser
// would use it; in this bench the TMDS capture is the 10-bit symbol tap, so the serial
// clock is not needed). Run with +KEEP_SERIAL_CLK to enable it for pin-level experiments.
`timescale 1ns/1ps

module soc_pll_sys (
    input  wire clkin1,
    output reg  clkout0,
    output reg  clkout1,
    output reg  lock
);
    initial begin
        clkout0 = 1'b0;
        clkout1 = 1'b0;
        lock    = 1'b0;
        #100 lock = 1'b1;
    end
    always #5.0 clkout0 = ~clkout0;   // 100.0 MHz
    always #8.0 clkout1 = ~clkout1;   // 62.5 MHz
endmodule

module soc_pll_disp (
    input  wire clkin1,
    output reg  clkout0,
    output reg  clkout1,
    output reg  lock
);
    reg ser_en;
    initial begin
        clkout0 = 1'b0;
        clkout1 = 1'b0;
        lock    = 1'b0;
        ser_en  = 1'b0;
        if ($test$plusargs("KEEP_SERIAL_CLK")) ser_en = 1'b1;
        #100 lock = 1'b1;
    end
    always #3.367 clkout0 = ~clkout0;        // 148.5 MHz (period 6.734 ns)
    always #0.6734 if (ser_en) clkout1 = ~clkout1; // 742.5 MHz (period 1.3468 ns) when enabled
endmodule
