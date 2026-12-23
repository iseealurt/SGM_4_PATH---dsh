// P0 cocotb environment smoke DUT (NOT a SoC module; verification scaffolding only).
//
//   * 32-bit free-running counter (clock / reset / Timer assertions)
//   * AXI4 master BFM (256-bit, 30-bit addr): writes one 8-beat burst to
//     0x100 with beat k = {8{32'hA5000000 | k}}, waits for B, reads it back
//     with an 8-beat AR burst and compares every beat.  Exposes axi_wr_done,
//     axi_rd_done, axi_err -> attached to cocotbext-axi AxiRam (DUT is master;
//     proves the 256-bit AxiRam path used by P1-03/05/06/08).
//   * AXI4 slave RAM (s_axi_*, 256-bit, 32 KiB window at addr[14:0]) ->
//     driven by cocotbext-axi AxiMaster from cocotb (proves 256-bit AxiMaster).
//   * AXI-Lite slave registers (s_axil_*):
//       0x00 RW scratch reg (WSTRB byte enables honoured)
//       0x04 RO free-running counter
//       0x08 RO 0x5A5A1234 (magic)
//     driven by cocotbext-axi AxiLiteMaster from cocotb.
`timescale 1ns/1ps
module p0_smoke_dut (
    input  logic         clk,
    input  logic         rst_n,
    output logic [31:0]  counter,

    output logic         axi_wr_done,
    output logic         axi_rd_done,
    output logic         axi_err,

    // ---- AXI4 master port (DUT -> AxiRam, 256-bit) ----
    output logic [7:0]   m_axi_awid,
    output logic [29:0]  m_axi_awaddr,
    output logic [7:0]   m_axi_awlen,
    output logic [2:0]   m_axi_awsize,
    output logic [1:0]   m_axi_awburst,
    output logic         m_axi_awvalid,
    input  logic         m_axi_awready,
    output logic [255:0] m_axi_wdata,
    output logic [31:0]  m_axi_wstrb,
    output logic         m_axi_wlast,
    output logic         m_axi_wvalid,
    input  logic         m_axi_wready,
    input  logic [7:0]   m_axi_bid,
    input  logic [1:0]   m_axi_bresp,
    input  logic         m_axi_bvalid,
    output logic         m_axi_bready,
    output logic [7:0]   m_axi_arid,
    output logic [29:0]  m_axi_araddr,
    output logic [7:0]   m_axi_arlen,
    output logic [2:0]   m_axi_arsize,
    output logic [1:0]   m_axi_arburst,
    output logic         m_axi_arvalid,
    input  logic         m_axi_arready,
    input  logic [255:0] m_axi_rdata,
    input  logic [7:0]   m_axi_rid,
    input  logic [1:0]   m_axi_rresp,
    input  logic         m_axi_rlast,
    input  logic         m_axi_rvalid,
    output logic         m_axi_rready,

    // ---- AXI4 slave port (cocotbext AxiMaster -> DUT, 256-bit) ----
    input  logic [7:0]   s_axi_awid,
    input  logic [29:0]  s_axi_awaddr,
    input  logic [7:0]   s_axi_awlen,
    input  logic [2:0]   s_axi_awsize,
    input  logic [1:0]   s_axi_awburst,
    input  logic         s_axi_awvalid,
    output logic         s_axi_awready,
    input  logic [255:0] s_axi_wdata,
    input  logic [31:0]  s_axi_wstrb,
    input  logic         s_axi_wlast,
    input  logic         s_axi_wvalid,
    output logic         s_axi_wready,
    output logic [7:0]   s_axi_bid,
    output logic [1:0]   s_axi_bresp,
    output logic         s_axi_bvalid,
    input  logic         s_axi_bready,
    input  logic [7:0]   s_axi_arid,
    input  logic [29:0]  s_axi_araddr,
    input  logic [7:0]   s_axi_arlen,
    input  logic [2:0]   s_axi_arsize,
    input  logic [1:0]   s_axi_arburst,
    input  logic         s_axi_arvalid,
    output logic         s_axi_arready,
    output logic [255:0] s_axi_rdata,
    output logic [7:0]   s_axi_rid,
    output logic [1:0]   s_axi_rresp,
    output logic         s_axi_rlast,
    output logic         s_axi_rvalid,
    input  logic         s_axi_rready,

    // ---- AXI-Lite slave port (cocotbext AxiLiteMaster -> DUT) ----
    input  logic [7:0]   s_axil_awaddr,
    input  logic         s_axil_awvalid,
    output logic         s_axil_awready,
    input  logic [31:0]  s_axil_wdata,
    input  logic [3:0]   s_axil_wstrb,
    input  logic         s_axil_wvalid,
    output logic         s_axil_wready,
    output logic [1:0]   s_axil_bresp,
    output logic         s_axil_bvalid,
    input  logic         s_axil_bready,
    input  logic [7:0]   s_axil_araddr,
    input  logic         s_axil_arvalid,
    output logic         s_axil_arready,
    output logic [31:0]  s_axil_rdata,
    output logic [1:0]   s_axil_rresp,
    output logic         s_axil_rvalid,
    input  logic         s_axil_rready
);

    // ------------------------------------------------------------------
    // free-running counter
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) counter <= 32'd0;
        else        counter <= counter + 32'd1;
    end

    // ------------------------------------------------------------------
    // AXI4 master BFM: 8-beat write @0x100 then 8-beat read-back
    // ------------------------------------------------------------------
    localparam logic [29:0] BFM_ADDR = 30'h0000_0100;
    localparam logic [7:0]  BFM_LEN  = 8'd7;

    function automatic [255:0] bfm_word(input logic [3:0] k);
        logic [31:0] lane;
        begin
            lane = 32'hA500_0000 | {28'd0, k};
            bfm_word = {8{lane}};
        end
    endfunction

    typedef enum logic [3:0] {M_IDLE, M_AW, M_W, M_B, M_AR, M_R, M_DONE} mst_t;
    mst_t mst;
    logic [3:0] mcnt, rcnt;

    assign m_axi_awid    = 8'h11;
    assign m_axi_awaddr  = BFM_ADDR;
    assign m_axi_awlen   = BFM_LEN;
    assign m_axi_awsize  = 3'd5;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awvalid = (mst == M_AW);
    assign m_axi_wdata   = bfm_word(mcnt);
    assign m_axi_wstrb   = 32'hFFFF_FFFF;
    assign m_axi_wlast   = (mst == M_W) && (mcnt == 4'd7);
    assign m_axi_wvalid  = (mst == M_W);
    assign m_axi_bready  = (mst == M_B);
    assign m_axi_arid    = 8'h22;
    assign m_axi_araddr  = BFM_ADDR;
    assign m_axi_arlen   = BFM_LEN;
    assign m_axi_arsize  = 3'd5;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arvalid = (mst == M_AR);
    assign m_axi_rready  = (mst == M_R);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mst <= M_IDLE; mcnt <= 4'd0; rcnt <= 4'd0;
            axi_wr_done <= 1'b0; axi_rd_done <= 1'b0; axi_err <= 1'b0;
        end else begin
            case (mst)
                M_IDLE: begin
                    axi_wr_done <= 1'b0; axi_rd_done <= 1'b0; axi_err <= 1'b0;
                    mcnt <= 4'd0; rcnt <= 4'd0;
                    mst <= M_AW;
                end
                M_AW: if (m_axi_awready) begin mcnt <= 4'd0; mst <= M_W; end
                M_W: if (m_axi_wready) begin
                    if (mcnt == 4'd7) mst <= M_B;
                    else mcnt <= mcnt + 4'd1;
                end
                M_B: if (m_axi_bvalid) begin
                    if (m_axi_bresp != 2'b00 || m_axi_bid != 8'h11) axi_err <= 1'b1;
                    axi_wr_done <= 1'b1;
                    rcnt <= 4'd0;
                    mst <= M_AR;
                end
                M_AR: if (m_axi_arready) begin rcnt <= 4'd0; mst <= M_R; end
                M_R: if (m_axi_rvalid) begin
                    if (m_axi_rresp != 2'b00 || m_axi_rid != 8'h22) axi_err <= 1'b1;
                    if (m_axi_rdata !== bfm_word(rcnt)) axi_err <= 1'b1;
                    if (rcnt == 4'd7) begin
                        if (!m_axi_rlast) axi_err <= 1'b1;
                        axi_rd_done <= 1'b1;
                        mst <= M_DONE;
                    end else begin
                        if (m_axi_rlast) axi_err <= 1'b1;
                        rcnt <= rcnt + 4'd1;
                    end
                end
                M_DONE: ; // flags stay high until the next reset
                default: mst <= M_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // AXI4 slave RAM (1024 x 256-bit = 32 KiB window, INCR bursts, WSTRB)
    // ------------------------------------------------------------------
    logic [255:0] slv_mem [0:1023];
    integer       ii;
    initial begin
        for (ii = 0; ii < 1024; ii = ii + 1) slv_mem[ii] = 256'd0;
    end
    logic         slv_aw_full, slv_bvalid;
    logic [29:0]  slv_awaddr_q;
    logic [7:0]   slv_awlen_q, slv_awid_q;
    logic [3:0]   slv_wcnt;
    integer       bi;

    wire [9:0] slv_widx = (slv_awaddr_q[14:5] + {6'd0, slv_wcnt}) & 10'h3FF;

    assign s_axi_awready = ~slv_aw_full && ~slv_bvalid;
    assign s_axi_wready  = slv_aw_full;
    assign s_axi_bvalid  = slv_bvalid;
    assign s_axi_bid     = slv_awid_q;
    assign s_axi_bresp   = 2'b00;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            slv_aw_full <= 1'b0; slv_bvalid <= 1'b0; slv_wcnt <= 4'd0;
            slv_awaddr_q <= 30'd0; slv_awlen_q <= 8'd0; slv_awid_q <= 8'd0;
        end else begin
            if (s_axi_awvalid && s_axi_awready) begin
                slv_aw_full <= 1'b1;
                slv_awaddr_q <= s_axi_awaddr;
                slv_awlen_q  <= s_axi_awlen;
                slv_awid_q   <= s_axi_awid;
                slv_wcnt     <= 4'd0;
            end
            if (s_axi_wvalid && s_axi_wready) begin
                for (bi = 0; bi < 32; bi = bi + 1)
                    if (s_axi_wstrb[bi])
                        slv_mem[slv_widx][8*bi +: 8] <= s_axi_wdata[8*bi +: 8];
                if (s_axi_wlast || (slv_wcnt == slv_awlen_q[3:0])) begin
                    slv_aw_full <= 1'b0;
                    slv_bvalid  <= 1'b1;
                end else begin
                    slv_wcnt <= slv_wcnt + 4'd1;
                end
            end
            if (slv_bvalid && s_axi_bready) slv_bvalid <= 1'b0;
        end
    end

    // AXI4 slave read path
    logic        slv_rvalid;
    logic [29:0] slv_araddr_q;
    logic [7:0]  slv_arlen_q, slv_arid_q, slv_rcnt;
    wire [9:0]   slv_ridx = (slv_araddr_q[14:5] + {2'b00, slv_rcnt}) & 10'h3FF;

    wire slv_rlast = slv_rvalid && (slv_rcnt == slv_arlen_q);

    assign s_axi_arready = ~slv_rvalid;
    assign s_axi_rvalid  = slv_rvalid;
    assign s_axi_rdata   = slv_mem[slv_ridx];
    assign s_axi_rid     = slv_arid_q;
    assign s_axi_rresp   = 2'b00;
    assign s_axi_rlast   = slv_rlast;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            slv_rvalid <= 1'b0; slv_araddr_q <= 30'd0;
            slv_arlen_q <= 8'd0; slv_arid_q <= 8'd0; slv_rcnt <= 8'd0;
        end else begin
            if (s_axi_arvalid && s_axi_arready) begin
                slv_araddr_q <= s_axi_araddr;
                slv_arlen_q  <= s_axi_arlen;
                slv_arid_q   <= s_axi_arid;
                slv_rcnt     <= 8'd0;
                slv_rvalid   <= 1'b1;
            end else if (slv_rvalid && s_axi_rready) begin
                if (slv_rlast) slv_rvalid <= 1'b0;
                else           slv_rcnt   <= slv_rcnt + 8'd1;
            end
        end
    end

    // ------------------------------------------------------------------
    // AXI-Lite slave registers
    // ------------------------------------------------------------------
    logic [31:0] axil_reg0;
    logic        axil_aw_pend, axil_w_pend, axil_bvalid;
    logic [7:0]  axil_awaddr_q;
    logic [31:0] axil_wdata_q;
    logic [3:0]  axil_wstrb_q;
    logic        axil_rvalid;
    logic [31:0] axil_rdata_q, axil_rd_mux;
    integer      li;

    wire axil_aw_hs = s_axil_awvalid && s_axil_awready;
    wire axil_w_hs  = s_axil_wvalid  && s_axil_wready;
    wire axil_aw_eff = axil_aw_pend ? axil_awaddr_q : s_axil_awaddr;
    wire [31:0] axil_wdata_eff = axil_w_pend ? axil_wdata_q : s_axil_wdata;
    wire [3:0]  axil_wstrb_eff = axil_w_pend ? axil_wstrb_q : s_axil_wstrb;

    assign s_axil_awready = ~axil_aw_pend && ~axil_bvalid;
    assign s_axil_wready  = ~axil_w_pend && ~axil_bvalid;
    assign s_axil_bvalid  = axil_bvalid;
    assign s_axil_bresp   = 2'b00;
    assign s_axil_arready = ~axil_rvalid;
    assign s_axil_rvalid  = axil_rvalid;
    assign s_axil_rdata   = axil_rdata_q;
    assign s_axil_rresp   = 2'b00;

    always_comb begin
        case (s_axil_araddr[7:2])
            6'h00:   axil_rd_mux = axil_reg0;
            6'h01:   axil_rd_mux = counter;
            6'h02:   axil_rd_mux = 32'h5A5A_1234;
            default: axil_rd_mux = 32'hDEAD_0000 | {24'd0, s_axil_araddr};
        endcase
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            axil_reg0 <= 32'd0;
            axil_aw_pend <= 1'b0; axil_w_pend <= 1'b0; axil_bvalid <= 1'b0;
            axil_awaddr_q <= 8'd0; axil_wdata_q <= 32'd0; axil_wstrb_q <= 4'd0;
            axil_rvalid <= 1'b0; axil_rdata_q <= 32'd0;
        end else begin
            if (axil_aw_hs) begin axil_aw_pend <= 1'b1; axil_awaddr_q <= s_axil_awaddr; end
            if (axil_w_hs)  begin axil_w_pend  <= 1'b1; axil_wdata_q  <= s_axil_wdata;
                                                   axil_wstrb_q  <= s_axil_wstrb; end
            if ((axil_aw_pend || axil_aw_hs) && (axil_w_pend || axil_w_hs)) begin
                if (axil_aw_eff == 8'h00) begin
                    for (li = 0; li < 4; li = li + 1)
                        if (axil_wstrb_eff[li])
                            axil_reg0[8*li +: 8] <= axil_wdata_eff[8*li +: 8];
                end
                axil_aw_pend <= 1'b0;
                axil_w_pend  <= 1'b0;
                axil_bvalid  <= 1'b1;
            end
            if (axil_bvalid && s_axil_bready) axil_bvalid <= 1'b0;
            if (s_axil_arvalid && s_axil_arready) begin
                axil_rdata_q <= axil_rd_mux;
                axil_rvalid  <= 1'b1;
            end else if (axil_rvalid && s_axil_rready) begin
                axil_rvalid <= 1'b0;
            end
        end
    end

endmodule
