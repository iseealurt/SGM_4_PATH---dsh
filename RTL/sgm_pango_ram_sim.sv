// Behavioral stand-in for sgm_pango_ram used only in simulation/lint.
// Matches the generated official IP: synchronous write, synchronous read
// with one clock of latency, and always-on read.
module sgm_pango_ram #(
    parameter int WIDTH = 41,
    parameter int AW    = 10
)(
    input  logic             clk,
    input  logic             rst_n,
    input  logic             we,
    input  logic [AW-1:0]    wa,
    input  logic [WIDTH-1:0] wd,
    input  logic [AW-1:0]    ra,
    output logic [WIDTH-1:0] rd
);
    logic [WIDTH-1:0] mem [0:(1<<AW)-1];
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd <= {WIDTH{1'b0}};
        end else begin
            if (we)
                mem[wa] <= wd;
            rd <= mem[ra];
        end
    end
endmodule
