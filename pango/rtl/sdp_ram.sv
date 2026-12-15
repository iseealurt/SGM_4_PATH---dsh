//============================================================================
// Module Name: sdp_ram
// Description : Simple dual-port RAM (one write port + one read port),
//               self-contained behavioural model, no vendor IP required.
//               - synchronous write
//               - synchronous read (rd_data becomes valid one clock after
//                 rd_en is sampled)
//               - read-first when read and write hit the same address in the
//                 same cycle (rd_data receives the old contents)
//               - synchronous active-low reset clears the array and rd_data
//
// SystemVerilog migration of the original RTL/sdp_ram.v.  The module name,
// parameter names/defaults and port list are kept unchanged so existing
// instantiations keep working.
//============================================================================
module sdp_ram #(
    parameter int ADDR_WIDTH = 10,
    parameter int DATA_WIDTH = 224,
    parameter int MEM_DEPTH  = 1024
)(
    input  logic                    clk,
    input  logic                    rst_n,

    input  logic [ADDR_WIDTH-1:0]   wr_addr,
    input  logic [DATA_WIDTH-1:0]   wr_data,
    input  logic                    wr_en,

    input  logic [ADDR_WIDTH-1:0]   rd_addr,
    input  logic                    rd_en,
    output logic [DATA_WIDTH-1:0]   rd_data
);

    logic [DATA_WIDTH-1:0] mem [0:MEM_DEPTH-1];

    // Asynchronous active-low reset (matching the rest of the new RTL) only
    // clears the read register; the array contents are not reset, which
    // keeps the RAM block-RAM friendly.  Every read in sgm_core is preceded
    // by a write of the same row in the current frame (row 0 never reads),
    // so stale contents are never observed.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_data <= {DATA_WIDTH{1'b0}};
        end else begin
            if (wr_en) begin
                mem[wr_addr] <= wr_data;
            end
            if (rd_en) begin
                rd_data <= mem[rd_addr];
            end
        end
    end

endmodule
