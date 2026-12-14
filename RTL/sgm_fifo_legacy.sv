//============================================================================
// sgm_fifo_legacy.sv
// Description : Self-contained replacements for the three FIFO IP black boxes
//               that the legacy VESA / matrix_5x5 flows instantiate:
//
//   FIFO_8w1024d : synchronous 8-bit x 1024 FIFO (used by matrix_5x5 as a
//                  line buffer). rst is ACTIVE HIGH (instantiated as ~rst_n).
//                  Read side is read-ahead (FWFT): rd_data is the current head
//                  entry, available in the same cycle rd_en is asserted; the
//                  read pointer advances on the clock edge. This matches the
//                  way matrix_5x5 feeds fifo*_rdata straight into its pipeline
//                  registers while fifo*_renb is high.
//
//   fifo_256b6d  : asynchronous dual-clock 256-bit FIFO (VESA_AXI data FIFO),
//                  wr_clk = pclk, rd_clk = axi_clk. Read-ahead (FWFT) output
//                  because VESA_AXI drives axi_wdata directly from rd_data.
//   fifo_24b6d   : asynchronous dual-clock 24-bit FIFO (VESA_AXI address
//                  FIFO), same handshake as fifo_256b6d.
//
// Depth of fifo_256b6d / fifo_24b6d:
//   The IP names end in "6d": 6-bit address -> 64 entries (the 7-bit
//   wr/rd_water_level ports also cover 0..64, while a 256-deep FIFO would
//   need 9 bits). This is also large enough for the VESA_AXI usage: at
//   640 px/line a 256-bit data word is written once per 32 pixels (20/line)
//   and an address word once per 320 pixels (2/line), and a burst consumes
//   AXI_WLEN = 10 data words (see VESA_AXI_v_3_0).
//
// Async FIFO implementation:
//   * Gray-coded pointers, two-flop synchronised into the opposite domain.
//   * full  : write pointer has caught up with the synchronised read pointer
//             a full depth ahead (gray compare with two MSBs inverted).
//   * empty : read pointer equals the synchronised write pointer.
//   * Because the opposite pointer is synchronised, full/empty are
//     conservative (never over-report space or data).
//   * water levels: number of stored words as seen in that clock domain
//     (write domain: wbin - rbin_sync; read domain: wbin_sync - rbin).
//   * almost_full  = wr_level >= DEPTH-2
//     almost_empty = rd_level <= 2
//   * wr_rst / rd_rst are independent active-high asynchronous resets for
//     their own domain; in VESA_AXI both are driven by the same fifo_rst.
//   * Memory is not cleared on reset; rd_data is forced to 0 while empty so
//     no X leaves the FIFO in simulation.
//
// Only synthesizable SystemVerilog-2012 subset is used (Verilator 5.020,
// Icarus 12 -g2012, ModelSim 2020.4 friendly).
//============================================================================

//----------------------------------------------------------------------------
// FIFO_8w1024d : synchronous 8-bit x 1024 line-buffer FIFO, active-high rst
//----------------------------------------------------------------------------
module FIFO_8w1024d (
    input  logic        clk         ,
    input  logic        rst         ,   // active high
    input  logic [7:0]  wr_data     ,
    input  logic        wr_en       ,
    output logic        wr_full     ,
    output logic [7:0]  rd_data     ,
    input  logic        rd_en       ,
    output logic        rd_empty
);

    localparam int ADDR_W = 10;
    localparam int DEPTH  = 1024;

    logic [7:0]        mem [0:DEPTH-1];
    logic [ADDR_W-1:0] wr_ptr;
    logic [ADDR_W-1:0] rd_ptr;
    logic [ADDR_W:0]   count;
    logic              do_wr;
    logic              do_rd;

    assign wr_full  = (count == DEPTH);
    assign rd_empty = (count == 0);
    assign do_wr    = wr_en && !wr_full;
    assign do_rd    = rd_en && !rd_empty;

    // Read-ahead (FWFT): head entry is visible combinationally, pointer
    // increments at the clock edge when rd_en is accepted.
    assign rd_data  = rd_empty ? 8'h00 : mem[rd_ptr];

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
            count  <= '0;
        end
        else begin
            if (do_wr) begin
                mem[wr_ptr] <= wr_data;
                wr_ptr      <= wr_ptr + 1'b1;
            end
            if (do_rd) begin
                rd_ptr <= rd_ptr + 1'b1;
            end
            case ({do_wr, do_rd})
                2'b10:   count <= count + 1'b1;
                2'b01:   count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end

endmodule

//----------------------------------------------------------------------------
// fifo_256b6d : async dual-clock 256-bit x 64 FIFO (VESA_AXI data FIFO)
//----------------------------------------------------------------------------
module fifo_256b6d #(
    parameter int ADDR_W = 6                // 6-bit address -> depth 64
)(
    input  logic         wr_en           ,
    input  logic [255:0] wr_data         ,
    input  logic         wr_clk          ,
    output logic         full            ,
    input  logic         wr_rst          ,   // active high
    output logic         almost_full     ,
    output logic [6:0]   wr_water_level  ,

    output logic [255:0] rd_data         ,
    input  logic         rd_en           ,
    input  logic         rd_clk          ,
    output logic         empty           ,
    input  logic         rd_rst          ,   // active high
    output logic         almost_empty    ,
    output logic [6:0]   rd_water_level
);

    localparam int DEPTH = 1 << ADDR_W;
    localparam int PTR_W = ADDR_W + 1;

    logic [255:0]       mem [0:DEPTH-1];

    // write clock domain
    logic [PTR_W-1:0]   wbin, wgray;
    logic [PTR_W-1:0]   rgray_w1, rgray_w2;     // read ptr synced to wr_clk
    logic [PTR_W-1:0]   rbin_w;
    logic [PTR_W-1:0]   wr_level;

    // read clock domain
    logic [PTR_W-1:0]   rbin, rgray;
    logic [PTR_W-1:0]   wgray_r1, wgray_r2;     // write ptr synced to rd_clk
    logic [PTR_W-1:0]   wbin_r;
    logic [PTR_W-1:0]   rd_level;

    function automatic logic [PTR_W-1:0] bin2gray(input logic [PTR_W-1:0] b);
        bin2gray = (b >> 1) ^ b;
    endfunction

    function automatic logic [PTR_W-1:0] gray2bin(input logic [PTR_W-1:0] g);
        logic [PTR_W-1:0] b;
        integer i;
        begin
            b[PTR_W-1] = g[PTR_W-1];
            for (i = PTR_W-2; i >= 0; i = i - 1) begin
                b[i] = b[i+1] ^ g[i];
            end
            gray2bin = b;
        end
    endfunction

    // ------------------------- write clock domain -------------------------
    always_ff @(posedge wr_clk or posedge wr_rst) begin
        if (wr_rst) begin
            wbin     <= '0;
            wgray    <= '0;
            rgray_w1 <= '0;
            rgray_w2 <= '0;
        end
        else begin
            rgray_w1 <= rgray;
            rgray_w2 <= rgray_w1;
            if (wr_en && !full) begin
                mem[wbin[ADDR_W-1:0]] <= wr_data;
                wbin                  <= wbin + 1'b1;
                wgray                 <= bin2gray(wbin + 1'b1);
            end
        end
    end

    assign rbin_w         = gray2bin(rgray_w2);
    assign wr_level       = wbin - rbin_w;
    assign full           = (wgray == {~rgray_w2[PTR_W-1:PTR_W-2],
                                       rgray_w2[PTR_W-3:0]});
    assign wr_water_level = wr_level[6:0];
    assign almost_full    = (wr_level >= (DEPTH - 2));

    // ------------------------- read clock domain --------------------------
    always_ff @(posedge rd_clk or posedge rd_rst) begin
        if (rd_rst) begin
            rbin     <= '0;
            rgray    <= '0;
            wgray_r1 <= '0;
            wgray_r2 <= '0;
        end
        else begin
            wgray_r1 <= wgray;
            wgray_r2 <= wgray_r1;
            if (rd_en && !empty) begin
                rbin  <= rbin + 1'b1;
                rgray <= bin2gray(rbin + 1'b1);
            end
        end
    end

    assign wbin_r         = gray2bin(wgray_r2);
    assign rd_level       = wbin_r - rbin;
    assign empty          = (rgray == wgray_r2);
    assign rd_data        = empty ? 256'd0 : mem[rbin[ADDR_W-1:0]];
    assign rd_water_level = rd_level[6:0];
    assign almost_empty   = (rd_level <= 2);

endmodule

//----------------------------------------------------------------------------
// fifo_24b6d : async dual-clock 24-bit x 64 FIFO (VESA_AXI address FIFO)
//----------------------------------------------------------------------------
module fifo_24b6d #(
    parameter int ADDR_W = 6                // 6-bit address -> depth 64
)(
    input  logic        wr_en           ,
    input  logic [23:0] wr_data         ,
    input  logic        wr_clk          ,
    output logic        full            ,
    input  logic        wr_rst          ,   // active high
    output logic        almost_full     ,

    output logic [23:0] rd_data         ,
    input  logic        rd_en           ,
    input  logic        rd_clk          ,
    output logic        empty           ,
    input  logic        rd_rst          ,   // active high
    output logic        almost_empty
);

    localparam int DEPTH = 1 << ADDR_W;
    localparam int PTR_W = ADDR_W + 1;

    logic [23:0]        mem [0:DEPTH-1];

    // write clock domain
    logic [PTR_W-1:0]   wbin, wgray;
    logic [PTR_W-1:0]   rgray_w1, rgray_w2;
    logic [PTR_W-1:0]   rbin_w;
    logic [PTR_W-1:0]   wr_level;

    // read clock domain
    logic [PTR_W-1:0]   rbin, rgray;
    logic [PTR_W-1:0]   wgray_r1, wgray_r2;
    logic [PTR_W-1:0]   wbin_r;
    logic [PTR_W-1:0]   rd_level;

    function automatic logic [PTR_W-1:0] bin2gray(input logic [PTR_W-1:0] b);
        bin2gray = (b >> 1) ^ b;
    endfunction

    function automatic logic [PTR_W-1:0] gray2bin(input logic [PTR_W-1:0] g);
        logic [PTR_W-1:0] b;
        integer i;
        begin
            b[PTR_W-1] = g[PTR_W-1];
            for (i = PTR_W-2; i >= 0; i = i - 1) begin
                b[i] = b[i+1] ^ g[i];
            end
            gray2bin = b;
        end
    endfunction

    // ------------------------- write clock domain -------------------------
    always_ff @(posedge wr_clk or posedge wr_rst) begin
        if (wr_rst) begin
            wbin     <= '0;
            wgray    <= '0;
            rgray_w1 <= '0;
            rgray_w2 <= '0;
        end
        else begin
            rgray_w1 <= rgray;
            rgray_w2 <= rgray_w1;
            if (wr_en && !full) begin
                mem[wbin[ADDR_W-1:0]] <= wr_data;
                wbin                  <= wbin + 1'b1;
                wgray                 <= bin2gray(wbin + 1'b1);
            end
        end
    end

    assign rbin_w      = gray2bin(rgray_w2);
    assign wr_level    = wbin - rbin_w;
    assign full        = (wgray == {~rgray_w2[PTR_W-1:PTR_W-2],
                                    rgray_w2[PTR_W-3:0]});
    assign almost_full = (wr_level >= (DEPTH - 2));

    // ------------------------- read clock domain --------------------------
    always_ff @(posedge rd_clk or posedge rd_rst) begin
        if (rd_rst) begin
            rbin     <= '0;
            rgray    <= '0;
            wgray_r1 <= '0;
            wgray_r2 <= '0;
        end
        else begin
            wgray_r1 <= wgray;
            wgray_r2 <= wgray_r1;
            if (rd_en && !empty) begin
                rbin  <= rbin + 1'b1;
                rgray <= bin2gray(rbin + 1'b1);
            end
        end
    end

    assign wbin_r       = gray2bin(wgray_r2);
    assign rd_level     = wbin_r - rbin;
    assign empty        = (rgray == wgray_r2);
    assign rd_data      = empty ? 24'd0 : mem[rbin[ADDR_W-1:0]];
    assign almost_empty = (rd_level <= 2);

endmodule
