// =============================================================================
// sgm_addr_bounds.sv - formal model of the shared row-buffer address logic
//
// The expressions below are copied from the historical Verilog-2001
// RTL/sgm_new_4.v (removed from the working tree after the SystemVerilog
// migration; the current core is RTL/sgm_core.sv):
//   localparams              : lines 429-434
//   column extension         : lines 453-456
//   read/write address terms : lines 561-587
//
// The historical RTL/sgm_new_4.v is a streaming pipeline; its state space (line buffers, FIFO
// handshake, delay chains) is far larger than the address arithmetic under
// test. Extracting that arithmetic into this checker keeps the proof small and
// makes the property explicit. Keep the two in sync if the address layout ever
// changes.
//
// Property proved: with the column counters inside their legal range
// (0 <= col < IMG_WIDTH), every enabled read and write address of the shared
// row buffer is below SHARED_RAM_DEPTH = 3 * 2 * IMG_WIDTH.
//
// The bounds are conditional on the same column conditions the RTL uses to
// gate the enables:
//   lr1_rd_en requires col > 0          (otherwise col-1 wraps around)
//   lr3_rd_en requires col < IMG_WIDTH-1 (otherwise col+1 reaches 2*IMG_WIDTH)
// This is why an unconditional check would fail on the wrap-around cases.
//
// Run:  sby -f formal/sgm_addr_bounds.sby        (see formal/README.md)
// =============================================================================
`default_nettype none

module sgm_addr_bounds #(
    parameter integer IMG_WIDTH     = 640,
    parameter integer COL_CNT_WIDTH = 10        // $clog2(IMG_WIDTH)
) (
    input  wire                      clk,
    input  wire                      ram_row_bank,
    input  wire [COL_CNT_WIDTH-1:0]  stage4_col_d1,
    input  wire [COL_CNT_WIDTH-1:0]  stage4_col_d2
);

    localparam integer PATH_RAM_PATHS   = 3;
    localparam integer SHARED_RAM_DEPTH = PATH_RAM_PATHS * 2 * IMG_WIDTH;
    localparam integer SHARED_RAM_AW    = $clog2(SHARED_RAM_DEPTH);
    localparam [SHARED_RAM_AW-1:0] PATH_RAM_BANK_OFFSET = IMG_WIDTH[SHARED_RAM_AW-1:0];
    localparam [SHARED_RAM_AW-1:0] PATH_RAM_PATH_OFFSET = (2 * IMG_WIDTH);

    wire [SHARED_RAM_AW-1:0] stage4_col_d1_ext =
        {{(SHARED_RAM_AW-COL_CNT_WIDTH){1'b0}}, stage4_col_d1};
    wire [SHARED_RAM_AW-1:0] stage4_col_d2_ext =
        {{(SHARED_RAM_AW-COL_CNT_WIDTH){1'b0}}, stage4_col_d2};

    // write addresses: path_id * 2W + bank * W + col
    wire [SHARED_RAM_AW-1:0] lr1_wr_addr =
          {SHARED_RAM_AW{1'b0}}
        + (ram_row_bank ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
        + stage4_col_d1_ext;
    wire [SHARED_RAM_AW-1:0] lr2_wr_addr =
          PATH_RAM_PATH_OFFSET
        + (ram_row_bank ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
        + stage4_col_d1_ext;
    wire [SHARED_RAM_AW-1:0] lr3_wr_addr =
          (2 * PATH_RAM_PATH_OFFSET)
        + (ram_row_bank ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
        + stage4_col_d2_ext;

    // read addresses come from the *other* row bank
    wire [SHARED_RAM_AW-1:0] lr1_rd_addr =
          {SHARED_RAM_AW{1'b0}}
        + ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
        + (stage4_col_d1_ext - {{(SHARED_RAM_AW-1){1'b0}}, 1'b1});
    wire [SHARED_RAM_AW-1:0] lr2_rd_addr =
          PATH_RAM_PATH_OFFSET
        + ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
        + stage4_col_d1_ext;
    wire [SHARED_RAM_AW-1:0] lr3_rd_addr =
          (2 * PATH_RAM_PATH_OFFSET)
        + ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
        + (stage4_col_d1_ext + {{(SHARED_RAM_AW-1){1'b0}}, 1'b1});

`ifdef FORMAL
    always @(posedge clk) begin
        // invariant: the column counters never leave 0 .. IMG_WIDTH-1
        assume(stage4_col_d1 < IMG_WIDTH);
        assume(stage4_col_d2 < IMG_WIDTH);

        assert(lr1_wr_addr < SHARED_RAM_DEPTH);
        assert(lr2_wr_addr < SHARED_RAM_DEPTH);
        assert(lr3_wr_addr < SHARED_RAM_DEPTH);

        assert(lr2_rd_addr < SHARED_RAM_DEPTH);
        // these two addresses wrap around at the row ends, so they are only
        // meaningful when the corresponding read enable is asserted
        if (stage4_col_d1 != 0)
            assert(lr1_rd_addr < SHARED_RAM_DEPTH);
        if (stage4_col_d1 < IMG_WIDTH - 1)
            assert(lr3_rd_addr < SHARED_RAM_DEPTH);
    end
`endif

endmodule
