//============================================================================
// sgm_pango_ram_pango.sv
// Thin wrapper around Pango IP Compiler generated simple dual-port RAMs.
// The generated IPs have synchronous read (rd_data updates on the clock edge
// after rd_addr is sampled) and no read-enable.  Keep rd_addr stable when
// the read data is not being consumed.
//============================================================================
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
    generate
        if ((WIDTH == 41) && (AW == 10)) begin : g_w41
            sgm_sdp_w41 u_ip (
                .wr_data (wd ),
                .wr_addr (wa ),
                .wr_en   (we ),
                .wr_clk  (clk),
                .wr_rst  (~rst_n),
                .rd_data (rd ),
                .rd_addr (ra ),
                .rd_clk  (clk),
                .rd_rst  (~rst_n)
            );
        end else if ((WIDTH == 17) && (AW == 10)) begin : g_w17
            sgm_sdp_w17 u_ip (
                .wr_data (wd ),
                .wr_addr (wa ),
                .wr_en   (we ),
                .wr_clk  (clk),
                .wr_rst  (~rst_n),
                .rd_data (rd ),
                .rd_addr (ra ),
                .rd_clk  (clk),
                .rd_rst  (~rst_n)
            );
        end else if ((WIDTH == 28) && (AW == 10)) begin : g_w28
            sgm_sdp_w28 u_ip (
                .wr_data (wd ),
                .wr_addr (wa ),
                .wr_en   (we ),
                .wr_clk  (clk),
                .wr_rst  (~rst_n),
                .rd_data (rd ),
                .rd_addr (ra ),
                .rd_clk  (clk),
                .rd_rst  (~rst_n)
            );
        end else if ((WIDTH == 58) && (AW == 10)) begin : g_w58
            sgm_sdp_w58 u_ip (
                .wr_data (wd ),
                .wr_addr (wa ),
                .wr_en   (we ),
                .wr_clk  (clk),
                .wr_rst  (~rst_n),
                .rd_data (rd ),
                .rd_addr (ra ),
                .rd_clk  (clk),
                .rd_rst  (~rst_n)
            );
        end else if ((WIDTH == 224) && (AW == 11)) begin : g_w224
            sgm_rowbuf_ip u_ip (
                .wr_data (wd ),
                .wr_addr (wa ),
                .wr_en   (we ),
                .wr_clk  (clk),
                .wr_rst  (~rst_n),
                .rd_data (rd ),
                .rd_addr (ra ),
                .rd_clk  (clk),
                .rd_rst  (~rst_n)
            );
        end
    endgenerate
endmodule
