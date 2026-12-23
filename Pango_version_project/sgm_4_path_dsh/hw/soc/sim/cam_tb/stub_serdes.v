// Behavioural stubs of the Pango SERDES primitives for Icarus Verilog only.
// (Not synthesized; lets tb_display simulate soc_display_out + rgb2tmds/tmds_encoder.)
module GTP_CLKBUFG (
    input CLKIN, output CLKOUT
);
    assign CLKOUT = CLKIN;
endmodule

module GTP_OUTBUFDS #(parameter IOSTANDARD = "TMDS") (
    output O, output OB, input I
);
    assign O  = I;
    assign OB = ~I;
endmodule

module GTP_OSERDES_E2 #(
    parameter GRS_EN = "TRUE", OSERDES_MODE = "DDR10TO1", TSERDES_EN = "FALSE",
    parameter UPD0_SHIFT_EN = "FALSE", UPD1_SHIFT_EN = "FALSE", INIT_SET = 2'b00,
    parameter GRS_TYPE_DQ = "RESET", LRS_TYPE_DQ0 = "ASYNC_RESET",
    parameter LRS_TYPE_DQ1 = "ASYNC_RESET", LRS_TYPE_DQ2 = "ASYNC_RESET",
    parameter LRS_TYPE_DQ3 = "ASYNC_RESET", GRS_TYPE_TQ = "RESET",
    parameter LRS_TYPE_TQ0 = "ASYNC_RESET", LRS_TYPE_TQ1 = "ASYNC_RESET",
    parameter LRS_TYPE_TQ2 = "ASYNC_RESET", LRS_TYPE_TQ3 = "ASYNC_RESET",
    parameter TRI_EN = "FALSE", TBYTE_EN = "FALSE", MIPI_EN = "FALSE",
    parameter OCASCADE_EN = "FALSE"
) (
    input  RST, OCE, TCE, OCLKDIV, SERCLK, OCLK, MIPI_CTRL, UPD0_SHIFT, UPD1_SHIFT,
    input  OSHIFTIN0, OSHIFTIN1,
    input  [7:0] DI,
    input  TI, TBYTE_IN,
    output OSHIFTOUT0, OSHIFTOUT1, DO, TQ
);
    assign DO        = 1'b0;
    assign OSHIFTOUT0 = 1'b0;
    assign OSHIFTOUT1 = 1'b0;
    assign TQ        = 1'b0;
endmodule
