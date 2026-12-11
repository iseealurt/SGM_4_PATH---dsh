//============================================================================
// Module Name: sdp_ram
// Description : Simple dual-port RAM (one write port + one read port),
//               self-contained behavioural model, no vendor IP required.
//               - synchronous write
//               - synchronous read (first-word-fall-through not used; rd_data
//                 becomes valid one clock after rd_en is sampled)
//               - wr_en has priority when both access the same address
//============================================================================
module sdp_ram #(
    parameter   ADDR_WIDTH  = 10        ,
    parameter   DATA_WIDTH  = 224       ,
    parameter   MEM_DEPTH   = 1024
)(
    input   wire                        clk         ,
    input   wire                        rst_n       ,

    input   wire    [ADDR_WIDTH-1:0]    wr_addr     ,
    input   wire    [DATA_WIDTH-1:0]    wr_data     ,
    input   wire                        wr_en       ,

    input   wire    [ADDR_WIDTH-1:0]    rd_addr     ,
    input   wire                        rd_en       ,
    output  reg     [DATA_WIDTH-1:0]    rd_data
);

    reg [DATA_WIDTH-1:0] mem [0:MEM_DEPTH-1];
    integer i;

    always @(posedge clk) begin
        if (!rst_n) begin
            for (i = 0; i < MEM_DEPTH; i = i + 1) begin
                mem[i] <= {DATA_WIDTH{1'b0}};
            end
            rd_data <= {DATA_WIDTH{1'b0}};
        end
        else begin
            if (wr_en) begin
                mem[wr_addr] <= wr_data;
            end
            if (rd_en) begin
                rd_data <= mem[rd_addr];
            end
        end
    end

endmodule
