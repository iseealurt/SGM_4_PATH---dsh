// ============================================================================
// sgm_fifo_axi.sv
// Synchronous FIFO used by the AXI4-Full frontend / frame FIFOs.
//   - Single clock (clk), asynchronous active-low reset (rst_n)
//   - Synchronous flush (clear) with priority over push/pop
//   - First-word-fall-through (combinational read of the head entry)
//   - DEPTH must be a power of two (256 / 128 / ...)
//   - Simultaneous push and pop is supported while neither side is full/empty
// ============================================================================
module sgm_fifo_axi #(
  parameter int WIDTH = 8,
  parameter int DEPTH = 16
) (
  input  logic                   clk,
  input  logic                   rst_n,
  input  logic                   clear,
  input  logic                   push,
  input  logic [WIDTH-1:0]       din,
  output logic                   full,
  input  logic                   pop,
  output logic [WIDTH-1:0]       dout,
  output logic                   empty,
  output logic [$clog2(DEPTH):0] count
);
  localparam int AW = (DEPTH > 1) ? $clog2(DEPTH) : 1;

  logic [WIDTH-1:0] mem [0:DEPTH-1];
  logic [AW:0]      wr_ptr;
  logic [AW:0]      rd_ptr;
  logic [AW:0]      cnt;
  logic             push_ok;
  logic             pop_ok;

  // For a power-of-two depth, the wrap bit of the count is the full flag.
  assign full    = cnt[AW];
  assign empty   = (cnt == '0);
  assign dout    = mem[rd_ptr[AW-1:0]];
  assign count   = cnt;
  assign push_ok = push && !full;
  assign pop_ok  = pop && !empty;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_ptr <= '0;
      rd_ptr <= '0;
      cnt    <= '0;
    end else if (clear) begin
      wr_ptr <= '0;
      rd_ptr <= '0;
      cnt    <= '0;
    end else begin
      if (push_ok) begin
        mem[wr_ptr[AW-1:0]] <= din;
        wr_ptr <= wr_ptr + 1'b1;
      end
      if (pop_ok) begin
        rd_ptr <= rd_ptr + 1'b1;
      end
      case ({push_ok, pop_ok})
        2'b10:   cnt <= cnt + 1'b1;
        2'b01:   cnt <= cnt - 1'b1;
        default: cnt <= cnt;
      endcase
    end
  end

  // Memory is not reset (matches BRAM inference); it is never read while empty.
endmodule
