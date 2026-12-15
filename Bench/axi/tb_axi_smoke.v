// ============================================================================
// tb_axi_smoke.v - 4-state Icarus smoke test for sgm_top
//
// Complements the Verilator/C++ BFM (which is 2-state):
//   - checks that no top-level output carries X/Z after reset and during
//     AXI4-Lite transactions / START / ABORT (catches uninitialised state)
//   - reads reset defaults of CAP0/STATUS/CAP2, exercises a CONF_THRESH
//     write/read back and a START/ABORT cycle
// Not a substitute for the full Verilator protocol/data regression.
// ============================================================================
`timescale 1ns/1ps
module tb_axi_smoke;
  localparam int W = 32;
  localparam int H = 12;

  logic aclk = 0;
  logic sgm_clk = 0;
  logic aresetn = 0;
  always #5 aclk = ~aclk;
  always #30 sgm_clk = ~sgm_clk;

  // AXI4-Full
  logic [3:0]  awid = 0, arid = 0;
  logic [31:0] awaddr = 0, araddr = 0;
  logic [7:0]  awlen = 0, arlen = 0;
  logic [2:0]  awsize = 0, arsize = 0;
  logic [1:0]  awburst = 0, arburst = 0;
  logic        awlock = 0, arlock = 0;
  logic [3:0]  awcache = 0, arcache = 0;
  logic [2:0]  awprot = 0, arprot = 0;
  logic [3:0]  awqos = 0, arqos = 0, awregion = 0, arregion = 0;
  logic        awvalid = 0, awready, arvalid = 0, arready;
  logic [63:0] wdata = 0;
  logic [7:0]  wstrb = 0;
  logic        wlast = 0, wvalid = 0, wready;
  logic [3:0]  bid, rid;
  logic [1:0]  bresp, rresp;
  logic        bvalid, bready = 0, rlast, rvalid, rready = 0;
  logic [63:0] rdata;

  // AXI4-Lite
  logic [7:0]  axil_awaddr = 0, axil_araddr = 0;
  logic [2:0]  axil_awprot = 0, axil_arprot = 0;
  logic        axil_awvalid = 0, axil_awready, axil_arvalid = 0, axil_arready;
  logic [31:0] axil_wdata = 0, axil_rdata;
  logic [3:0]  axil_wstrb = 0;
  logic        axil_wvalid = 0, axil_wready;
  logic [1:0]  axil_bresp, axil_rresp;
  logic        axil_bvalid, axil_bready = 0, axil_rvalid, axil_rready = 0;

  sgm_top #(
    .IMG_WIDTH(W), .IMG_HEIGHT(H), .MAX_MATCH_DEPTH_WIDTH(5),
    .SGM_P1(3), .SGM_P2(24), .SGM_INVALID_COST(48),
    .AXI_ADDR_WIDTH(32), .AXI_DATA_WIDTH(64), .AXI_ID_WIDTH(4),
    .AXIL_ADDR_WIDTH(8), .CONF_THRESH_DEFAULT(8)
  ) dut (
    .aclk(aclk), .aresetn(aresetn), .sgm_clk(sgm_clk),
    .s_axi_awid(awid), .s_axi_awaddr(awaddr), .s_axi_awlen(awlen),
    .s_axi_awsize(awsize), .s_axi_awburst(awburst), .s_axi_awlock(awlock),
    .s_axi_awcache(awcache), .s_axi_awprot(awprot), .s_axi_awqos(awqos),
    .s_axi_awregion(awregion), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
    .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(wlast),
    .s_axi_wvalid(wvalid), .s_axi_wready(wready),
    .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
    .s_axi_arid(arid), .s_axi_araddr(araddr), .s_axi_arlen(arlen),
    .s_axi_arsize(arsize), .s_axi_arburst(arburst), .s_axi_arlock(arlock),
    .s_axi_arcache(arcache), .s_axi_arprot(arprot), .s_axi_arqos(arqos),
    .s_axi_arregion(arregion), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
    .s_axi_rid(rid), .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rlast(rlast),
    .s_axi_rvalid(rvalid), .s_axi_rready(rready),
    .s_axil_awaddr(axil_awaddr), .s_axil_awprot(axil_awprot),
    .s_axil_awvalid(axil_awvalid), .s_axil_awready(axil_awready),
    .s_axil_wdata(axil_wdata), .s_axil_wstrb(axil_wstrb),
    .s_axil_wvalid(axil_wvalid), .s_axil_wready(axil_wready),
    .s_axil_bresp(axil_bresp), .s_axil_bvalid(axil_bvalid), .s_axil_bready(axil_bready),
    .s_axil_araddr(axil_araddr), .s_axil_arprot(axil_arprot),
    .s_axil_arvalid(axil_arvalid), .s_axil_arready(axil_arready),
    .s_axil_rdata(axil_rdata), .s_axil_rresp(axil_rresp),
    .s_axil_rvalid(axil_rvalid), .s_axil_rready(axil_rready)
  );

  wire [216:0] out_vec = {
    awready, wready, bid, bresp, bvalid, arready, rid, rdata, rresp, rlast, rvalid,
    axil_awready, axil_wready, axil_bresp, axil_bvalid, axil_arready,
    axil_rdata, axil_rresp, axil_rvalid
  };
  integer errors = 0;
  integer x_errors = 0;
  integer checks = 0;

  always @(posedge aclk) begin
    if (aresetn) begin
      if ((^out_vec) === 1'bx) begin
        $display("[X] top-level output has X/Z at time %0t: %b", $time, out_vec);
        x_errors = x_errors + 1;
      end
    end
  end

  task automatic axil_write(input logic [7:0] addr, input logic [31:0] data);
    integer aw_done, w_done, b_done;
    begin
      aw_done = 0; w_done = 0; b_done = 0;
      @(negedge aclk);
      axil_awaddr = addr; axil_awvalid = 1;
      axil_wdata = data; axil_wstrb = 4'hF; axil_wvalid = 1;
      axil_bready = 1;
      while (!b_done) begin
        @(posedge aclk);
        if (axil_awvalid && axil_awready) aw_done = 1;
        if (axil_wvalid && axil_wready) w_done = 1;
        if (axil_bvalid && axil_bready) b_done = 1;
        @(negedge aclk);
        if (aw_done) axil_awvalid = 0;
        if (w_done) axil_wvalid = 0;
        if (b_done) axil_bready = 0;
      end
      if (axil_bresp !== 2'b00) begin
        $display("[FAIL] axil_write 0x%02x BRESP=%b", addr, axil_bresp);
        errors = errors + 1;
      end
    end
  endtask

  task automatic axil_read(input logic [7:0] addr, output logic [31:0] data);
    integer ar_done, r_done;
    begin
      ar_done = 0; r_done = 0;
      @(negedge aclk);
      axil_araddr = addr; axil_arvalid = 1; axil_rready = 1;
      while (!r_done) begin
        @(posedge aclk);
        if (axil_arvalid && axil_arready) ar_done = 1;
        if (axil_rvalid && axil_rready) begin data = axil_rdata; r_done = 1; end
        @(negedge aclk);
        if (ar_done) axil_arvalid = 0;
        if (r_done) axil_rready = 0;
      end
      if (axil_rresp !== 2'b00) begin
        $display("[FAIL] axil_read 0x%02x RRESP=%b", addr, axil_rresp);
        errors = errors + 1;
      end
    end
  endtask

  task automatic expect32(input logic [31:0] got, input logic [31:0] exp, input string what);
    begin
      checks = checks + 1;
      if (got !== exp) begin
        $display("[FAIL] %s: got 0x%08x expected 0x%08x", what, got, exp);
        errors = errors + 1;
      end
    end
  endtask

  logic [31:0] rd;
  initial begin
    // wait for the asynchronous reset to have been clocked at least once
    repeat (2) @(posedge aclk);
    #1;
    if ((^out_vec) === 1'bx) begin
      $display("[FAIL] X on outputs during reset");
      x_errors = x_errors + 1;
    end
    repeat (4) @(posedge aclk);
    @(negedge aclk);
    aresetn = 1;
    repeat (4) @(posedge aclk);

    axil_read(8'h04, rd); expect32(rd, 32'h0, "STATUS reset");
    axil_read(8'h08, rd); expect32(rd, 32'h8, "CONF_THRESH default");
    axil_read(8'h0C, rd); expect32(rd, 32'h3, "BACKEND_CFG default");
    axil_read(8'h14, rd); expect32(rd, 32'h0, "FRAME_COUNT reset");
    axil_read(8'h18, rd); expect32(rd, 32'h000C0020, "CAP0");
    axil_read(8'h1C, rd); expect32(rd, 32'h01000405, "CAP1");
    axil_read(8'h20, rd); expect32(rd, 32'h00000408, "CAP2");
    axil_read(8'h24, rd); expect32(rd, 32'h0, "ERR_INFO reset");

    axil_write(8'h08, 32'h0000005A);
    axil_read(8'h08, rd); expect32(rd, 32'h5A, "CONF_THRESH write/read");
    // unaligned read -> SLVERR (do not use axil_read helper's OKAY check)
    @(negedge aclk);
    axil_araddr = 8'h09; axil_arvalid = 1; axil_rready = 1;
    @(posedge aclk);
    @(negedge aclk);
    axil_arvalid = 0;
    @(posedge aclk);
    checks = checks + 1;
    if (axil_rresp !== 2'b10) begin
      $display("[FAIL] unaligned read RRESP=%b", axil_rresp);
      errors = errors + 1;
    end
    @(negedge aclk);
    axil_rready = 0;

    // START / BUSY / START-while-busy / ABORT
    axil_write(8'h00, 32'h1);
    repeat (4) @(posedge aclk);
    axil_read(8'h04, rd);
    checks = checks + 1;
    if (rd[0] !== 1'b1) begin
      $display("[FAIL] BUSY not set after START (STATUS=0x%08x)", rd);
      errors = errors + 1;
    end
    axil_write(8'h00, 32'h1);   // START while busy -> ERR_PROTOCOL
    repeat (2) @(posedge aclk);
    axil_read(8'h04, rd);
    checks = checks + 1;
    if (rd[2] !== 1'b1) begin
      $display("[FAIL] ERR_PROTOCOL not set by START while busy (STATUS=0x%08x)", rd);
      errors = errors + 1;
    end
    axil_write(8'h00, 32'h4);   // ABORT
    repeat (16) @(posedge aclk);
    axil_read(8'h04, rd);
    checks = checks + 1;
    if (rd[0] !== 1'b0 || rd[5] !== 1'b1) begin
      $display("[FAIL] ABORT status unexpected (STATUS=0x%08x)", rd);
      errors = errors + 1;
    end

    $display("tb_axi_smoke: checks=%0d errors=%0d x_errors=%0d", checks, errors, x_errors);
    if (errors == 0 && x_errors == 0) $display("SMOKE: PASS");
    else $display("SMOKE: FAIL");
    $finish;
  end

  initial begin
    #2000000;
    $display("[FAIL] timeout");
    $display("SMOKE: FAIL");
    $finish;
  end
endmodule
