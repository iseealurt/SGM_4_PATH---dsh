// Two-clock wrapper around Pango official SDPRAM IPs for async FIFOs.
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
    generate
        if ((WIDTH == 16) && (AW == 9)) begin : g_in
            sgm_fifo_in u_ip (
                .wr_data (wd ),
                .wr_addr (wa ),
                .wr_en   (we ),
                .wr_clk  (wr_clk),
                .wr_rst  (~wr_rst_n),
                .rd_data (rd ),
                .rd_addr (ra ),
                .rd_clk  (rd_clk),
                .rd_rst  (~rd_rst_n)
            );
        end else if ((WIDTH == 64) && (AW == 9)) begin : g_out
            sgm_fifo_out u_ip (
                .wr_data (wd ),
                .wr_addr (wa ),
                .wr_en   (we ),
                .wr_clk  (wr_clk),
                .wr_rst  (~wr_rst_n),
                .rd_data (rd ),
                .rd_addr (ra ),
                .rd_clk  (rd_clk),
                .rd_rst  (~rd_rst_n)
            );
        end
    endgenerate
endmodule
