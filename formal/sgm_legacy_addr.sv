// =============================================================================
// sgm_legacy_addr.sv - the *pre-fix* address expression, kept as a demo
//
// The historical RTL/sgm_new_4.v originally formed the row-buffer address as
//   {ram_row_bank, stage4_col_d1}
// with a per-path depth of MEM_DEPTH = 2 * IMG_WIDTH. For a non-power-of-two
// IMG_WIDTH the bit concatenation adds bank * 2^COL_CNT_WIDTH instead of
// bank * IMG_WIDTH, so the address can walk past MEM_DEPTH at high columns.
//
// This file exists only to show SymbiYosys finding that counterexample. It is
// NOT part of the design. Running the job reports FAIL with a trace - that is
// the expected result.
// =============================================================================
`default_nettype none

module sgm_legacy_addr #(
    parameter integer IMG_WIDTH     = 640,
    parameter integer COL_CNT_WIDTH = 10        // $clog2(IMG_WIDTH)
) (
    input  wire                      clk,
    input  wire                      ram_row_bank,
    input  wire [COL_CNT_WIDTH-1:0]  stage4_col_d1
);

    localparam integer OLD_DEPTH = 2 * IMG_WIDTH;
    localparam integer OLD_AW    = $clog2(OLD_DEPTH);

    // the old bit-concatenation address (bug: width is 2^COL_CNT_WIDTH, not IMG_WIDTH)
    wire [OLD_AW-1:0] legacy_addr = {ram_row_bank, stage4_col_d1};

`ifdef FORMAL
    always @(posedge clk) begin
        assume(stage4_col_d1 < IMG_WIDTH);
        assert(legacy_addr < OLD_DEPTH);
    end
`endif

endmodule
