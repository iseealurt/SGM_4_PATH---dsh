// Behavioural two-clock stand-in for sgm_pango_ram_2clk.
module sgm_pango_ram_2clk #(
    parameter int WIDTH = 16,
    parameter int AW    = 9
)(
    input  logic             wr_clk,
    input  logic             wr_rst_n,
    input  logic             we,
    input  logic [AW-1:0]    wa,
    input  logic [WIDTH-1:0] wd,
    input  logic             rd_clk,
    input  logic             rd_rst_n,
    input  logic [AW-1:0]    ra,
    output logic [WIDTH-1:0] rd
);
    logic [WIDTH-1:0] mem [0:(1<<AW)-1];
    always_ff @(posedge wr_clk) begin
        if (we)
            mem[wa] <= wd;
    end
    always_ff @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n)
            rd <= {WIDTH{1'b0}};
        else
            rd <= mem[ra];
    end
endmodule
