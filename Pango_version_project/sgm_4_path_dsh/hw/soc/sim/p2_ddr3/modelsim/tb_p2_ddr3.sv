`timescale 1ns/1ps
// P2 DDR3 IP standalone ModelSim testbench (own TB, not vendor example)
// DUT: ddr3_std (HMIC_S v1.16a, PG2L200H config), 2x Micron ddr3 x16 model.
module tb_p2_ddr3;
`include "../../example_design/bench/mem/ddr3_parameters.vh"

parameter CA_FIRST_DLY          = 0.15;
parameter CA_GROUP_TO_GROUP_DLY = 0.05;
localparam real CLKIN_FREQ  = 125.0;
localparam real ACTUAL_RATE = 1000.0;
localparam integer PLL_REFCLK_IN_PERIOD = 8; // ns, 125MHz

localparam MEM_DQ_WIDTH  = 32;
localparam MEM_DQS_WIDTH = MEM_DQ_WIDTH/8;
localparam MEM_ROW_WIDTH = 15;

// ---------------- clocks / reset ----------------
reg ref_clk125;
reg rst_board;
reg grs_n;

initial ref_clk125 = 1'b0;
always #(PLL_REFCLK_IN_PERIOD/2.0) ref_clk125 = ~ref_clk125;

GTP_GRS GRS_INST(.GRS_N(grs_n));
initial begin
    grs_n = 1'b0;
    #5 grs_n = 1'b1;
end
initial begin
    rst_board = 1'b1;
    #10 rst_board = 1'b0;
    #200 rst_board = 1'b1;
end

wire core_clk;
wire pll_lock_w, phy_pll_lock_w, gpll_lock_w, rst_gpll_lock_w, ddrphy_cpd_lock_w, ddr_init_done_w;

// ---------------- AXI4 master signals (driven by TB) ----------------
reg  [29:0] awaddr;
reg  [7:0]  awid;
reg  [7:0]  awlen;
reg  [2:0]  awsize;
reg  [1:0]  awburst;
reg         awvalid;
wire        awready;

reg  [255:0] wdata;
reg  [31:0]  wstrb;
reg          wlast;
reg          wvalid;
wire         wready;

reg          bready;
wire  [7:0]  bid;
wire  [1:0]  bresp;
wire         bvalid;

reg  [29:0] araddr;
reg  [7:0]  arid;
reg  [7:0]  arlen;
reg  [2:0]  arsize;
reg  [1:0]  arburst;
reg         arvalid;
wire        arready;

reg          rready;
wire  [255:0] rdata;
wire          rvalid;
wire          rlast;
wire  [7:0]  rid;
wire  [1:0]  rresp;

// ---------------- DRAM pins ----------------
wire mem_rst_n, mem_ck, mem_ck_n, mem_cke, mem_cs_n, mem_ras_n, mem_cas_n, mem_we_n, mem_odt;
wire [MEM_ROW_WIDTH-1:0] mem_a;
wire [2:0]   mem_ba;
wire [MEM_DQS_WIDTH-1:0] mem_dqs, mem_dqs_n, mem_dm;
wire [MEM_DQ_WIDTH-1:0]  mem_dq;
wire [ADDR_BITS-1:0]     mem_addr;
assign mem_addr = {{(ADDR_BITS-MEM_ROW_WIDTH){1'b0}}, mem_a};

// ---------------- DUT ----------------
ddr3_std #(
    .MEM_ROW_WIDTH    (15),
    .MEM_COLUMN_WIDTH (10),
    .MEM_BANK_WIDTH   (3),
    .MEM_DQ_WIDTH     (32),
    .MEM_DM_WIDTH     (4),
    .MEM_DQS_WIDTH    (4),
    .CTRL_ADDR_WIDTH  (28),
    .AXI_ADDR_SHIFT   (2),
    .AXI_ADDR_WIDTH   (30),
    .AXI_DATA_WIDTH   (256),
    .DEVICE_ID        (0)
) I_ips_ddr_top (
    .ref_clk                   (ref_clk125),
    .resetn                    (rst_board),
    .core_clk                  (core_clk),
    .pll_lock                  (pll_lock_w),
    .phy_pll_lock              (phy_pll_lock_w),
    .gpll_lock                 (gpll_lock_w),
    .rst_gpll_lock             (rst_gpll_lock_w),
    .ddrphy_cpd_lock           (ddrphy_cpd_lock_w),
    .ddr_init_done             (ddr_init_done_w),
    .axi_awaddr                (awaddr),
    .axi_awid                  (awid),
    .axi_awlen                 (awlen),
    .axi_awsize                (awsize),
    .axi_awburst               (awburst),
    .axi_awready               (awready),
    .axi_awvalid               (awvalid),
    .axi_wdata                 (wdata),
    .axi_wstrb                 (wstrb),
    .axi_wlast                 (wlast),
    .axi_wvalid                (wvalid),
    .axi_wready                (wready),
    .axi_bready                (bready),
    .axi_bid                   (bid),
    .axi_bresp                 (bresp),
    .axi_bvalid                (bvalid),
    .axi_araddr                (araddr),
    .axi_arid                  (arid),
    .axi_arlen                 (arlen),
    .axi_arsize                (arsize),
    .axi_arburst               (arburst),
    .axi_arvalid               (arvalid),
    .axi_arready               (arready),
    .axi_rready                (rready),
    .axi_rdata                 (rdata),
    .axi_rvalid                (rvalid),
    .axi_rlast                 (rlast),
    .axi_rid                   (rid),
    .axi_rresp                 (rresp),
    .apb_clk                   (1'b0),
    .apb_rst_n                 (1'b0),
    .apb_sel                   (1'b0),
    .apb_enable                (1'b0),
    .apb_addr                  (8'd0),
    .apb_write                 (1'b0),
    .apb_ready                 (),
    .apb_wdata                 (16'd0),
    .apb_rdata                 (),
    .mem_cs_n                  (mem_cs_n),
    .mem_rst_n                 (mem_rst_n),
    .mem_ck                    (mem_ck),
    .mem_ck_n                  (mem_ck_n),
    .mem_cke                   (mem_cke),
    .mem_ras_n                 (mem_ras_n),
    .mem_cas_n                 (mem_cas_n),
    .mem_we_n                  (mem_we_n),
    .mem_odt                   (mem_odt),
    .mem_a                     (mem_a),
    .mem_ba                    (mem_ba),
    .mem_dqs                   (mem_dqs),
    .mem_dqs_n                 (mem_dqs_n),
    .mem_dq                    (mem_dq),
    .mem_dm                    (mem_dm),
    .dbg_gate_start            (1'b0),
    .dbg_cpd_start             (1'b0),
    .dbg_ddrphy_rst_n          (1'b1),
    .dbg_gpll_scan_rst         (1'b0),
    .samp_position_dyn_adj     (1'b0),
    .init_samp_position_even   (32'd0),
    .wrcal_position_dyn_adj    (1'b0),
    .init_wrcal_position       (32'd0),
    .force_read_clk_ctrl       (1'b0),
    .init_slip_step            (16'd0),
    .init_read_clk_ctrl        (12'd0),
    .debug_calib_ctrl          (),
    .dbg_slice_status          (),
    .dbg_slice_state           (),
    .debug_data                (),
    .dbg_dll_upd_state         (),
    .debug_gpll_dps_phase      (),
    .dbg_rst_dps_state         (),
    .dbg_tran_err_rst_cnt      (),
    .dbg_ddrphy_init_fail      (),
    .debug_cpd_offset_adj      (1'b0),
    .debug_cpd_offset_dir      (1'b0),
    .debug_cpd_offset          (10'd0),
    .debug_dps_cnt_dir0        (),
    .debug_dps_cnt_dir1        (),
    .ck_dly_en                 (1'b1),
    .init_ck_dly_step          (8'd0),
    .ck_dly_set_bin            (),
    .dq_idly_bin               (),
    .dq_odly_bin               (),
    .align_error               (),
    .debug_rst_state           (),
    .debug_cpd_state           ()
);

// ---------------- Micron DDR3 models (2 x x16) ----------------
wire [MEM_DQS_WIDTH+1:0] mem_ck_dly;
wire [MEM_DQS_WIDTH+1:0] mem_ck_n_dly;
wire [(MEM_DQS_WIDTH+2)*ADDR_BITS:0] mem_addr_dly;
wire [MEM_DQS_WIDTH+1:0] mem_cke_dly;
wire [MEM_DQS_WIDTH+1:0] mem_odt_dly;
wire [MEM_DQS_WIDTH+1:0] mem_ras_n_dly;
wire [MEM_DQS_WIDTH+1:0] mem_cas_n_dly;
wire [MEM_DQS_WIDTH+1:0] mem_we_n_dly;
wire [MEM_DQS_WIDTH*3+6:0] mem_ba_dly;
wire [MEM_DQS_WIDTH+1:0] mem_cs_n_dly;
wire [MEM_DQS_WIDTH+1:0] mem_rst_n_dly;

assign #CA_FIRST_DLY mem_ck_dly[1:0]               = {mem_ck,mem_ck};
assign #CA_FIRST_DLY mem_ck_n_dly[1:0]             = {mem_ck_n,mem_ck_n};
assign #CA_FIRST_DLY mem_addr_dly[ADDR_BITS*2-1:0] = {mem_addr,mem_addr};
assign #CA_FIRST_DLY mem_cke_dly[1:0]              = {mem_cke,mem_cke};
assign #CA_FIRST_DLY mem_odt_dly[1:0]              = {mem_odt,mem_odt};
assign #CA_FIRST_DLY mem_ras_n_dly[1:0]            = {mem_ras_n,mem_ras_n};
assign #CA_FIRST_DLY mem_cas_n_dly[1:0]            = {mem_cas_n,mem_cas_n};
assign #CA_FIRST_DLY mem_we_n_dly[1:0]             = {mem_we_n,mem_we_n};
assign #CA_FIRST_DLY mem_ba_dly[5:0]               = {mem_ba,mem_ba};
assign #CA_FIRST_DLY mem_cs_n_dly[1:0]             = {mem_cs_n,mem_cs_n};
assign #CA_FIRST_DLY mem_rst_n_dly[1:0]            = {mem_rst_n,mem_rst_n};

genvar gen_mem;
generate
for (gen_mem=0; gen_mem<(MEM_DQS_WIDTH/2); gen_mem=gen_mem+1) begin : i_mem
    initial begin
        force tb_p2_ddr3.i_mem[gen_mem].mem_core.disable_tdstdh = 1'b1;
        force tb_p2_ddr3.i_mem[gen_mem].mem_core.disable_trfc_max = 1'b1;
        @(posedge ddr_init_done_w);
        force tb_p2_ddr3.i_mem[gen_mem].mem_core.disable_tdstdh = 1'b0;
        force tb_p2_ddr3.i_mem[gen_mem].mem_core.disable_trfc_max = 1'b0;
    end

    assign #CA_GROUP_TO_GROUP_DLY mem_addr_dly[(ADDR_BITS*(gen_mem+1)+ADDR_BITS)*2-1:(ADDR_BITS*(gen_mem+1))*2] = mem_addr_dly[(ADDR_BITS*gen_mem+ADDR_BITS)*2-1:(ADDR_BITS*gen_mem)*2];
    assign #CA_GROUP_TO_GROUP_DLY mem_cke_dly[2*gen_mem+3:2*gen_mem+2] = mem_cke_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_odt_dly[2*gen_mem+3:2*gen_mem+2] = mem_odt_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_ras_n_dly[2*gen_mem+3:2*gen_mem+2] = mem_ras_n_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_cas_n_dly[2*gen_mem+3:2*gen_mem+2] = mem_cas_n_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_we_n_dly[2*gen_mem+3:2*gen_mem+2] = mem_we_n_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_ba_dly[(gen_mem+1)*6+5:(gen_mem+1)*6] = mem_ba_dly[gen_mem*6+5:gen_mem*6];
    assign #CA_GROUP_TO_GROUP_DLY mem_cs_n_dly[2*gen_mem+3:2*gen_mem+2] = mem_cs_n_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_rst_n_dly[2*gen_mem+3:2*gen_mem+2] = mem_rst_n_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_ck_dly[2*gen_mem+3:2*gen_mem+2] = mem_ck_dly[2*gen_mem+1:2*gen_mem];
    assign #CA_GROUP_TO_GROUP_DLY mem_ck_n_dly[2*gen_mem+3:2*gen_mem+2] = mem_ck_n_dly[2*gen_mem+1:2*gen_mem];

    ddr3 mem_core (
        .rst_n    (mem_rst_n_dly[2*gen_mem+1:2*gen_mem]),
        .ck       (mem_ck_dly[2*gen_mem+1:2*gen_mem]),
        .ck_n     (mem_ck_n_dly[2*gen_mem+1:2*gen_mem]),
        .cs_n     (mem_cs_n_dly[2*gen_mem+1:2*gen_mem]),
        .ras_n    (mem_ras_n_dly[2*gen_mem+1:2*gen_mem]),
        .cas_n    (mem_cas_n_dly[2*gen_mem+1:2*gen_mem]),
        .we_n     (mem_we_n_dly[2*gen_mem+1:2*gen_mem]),
        .addr     (mem_addr_dly[(ADDR_BITS*gen_mem+ADDR_BITS)*2-1:ADDR_BITS*gen_mem*2]),
        .ba       (mem_ba_dly[gen_mem*6+5:gen_mem*6]),
        .odt      (mem_odt_dly[2*gen_mem+1:2*gen_mem]),
        .cke      (mem_cke_dly[2*gen_mem+1:2*gen_mem]),
        .dq       (mem_dq[16*gen_mem+15:16*gen_mem]),
        .dqs      (mem_dqs[2*gen_mem+1:2*gen_mem]),
        .dqs_n    (mem_dqs_n[2*gen_mem+1:2*gen_mem]),
        .dm_tdqs  (mem_dm[2*gen_mem+1:2*gen_mem]),
        .tdqs_n   ()
    );
end
endgenerate

// ---------------- monitors ----------------
always @(posedge pll_lock_w)        $display("MON %0t ns: pll_lock rises", $time);
always @(posedge gpll_lock_w)       $display("MON %0t ns: gpll_lock rises", $time);
always @(posedge phy_pll_lock_w)    $display("MON %0t ns: phy_pll_lock rises", $time);
always @(posedge ddrphy_cpd_lock_w) $display("MON %0t ns: ddrphy_cpd_lock rises", $time);
always @(posedge ddr_init_done_w)   $display("MON %0t ns: ddr_init_done rises", $time);

// ---------------- helpers ----------------
integer errors;
integer checks;
reg [255:0] rd_buf [0:263];
reg [7:0] got_rid [0:3];

function [255:0] mkpat(input integer seed);
  integer kk; reg [255:0] v; reg [31:0] w;
  begin
    v = 256'd0;
    for (kk=0; kk<8; kk=kk+1) begin
      w = (32'h9E37_79B9 * (seed*7 + kk + 3)) ^ 32'h5A5A_A5A5;
      v = {v[223:0], w};
    end
    mkpat = v;
  end
endfunction

task automatic axi_write_burst(
    input [29:0] addr, input [7:0] id, input [7:0] len,
    input integer seed, input [31:0] strb,
    output reg to, output reg [7:0] o_bid, output reg [1:0] o_bresp);
integer ii, guard; reg aw_done, w_done;
begin
    to = 0; o_bid = 8'hxx; o_bresp = 2'hx;
    ii = 0;
    @(posedge core_clk);
    awaddr <= addr; awid <= id; awlen <= len; awsize <= 3'd5; awburst <= 2'b01; awvalid <= 1'b1;
    wdata <= mkpat(seed); wstrb <= strb; wlast <= (len==0); wvalid <= 1'b1;
    bready <= 1'b1;
    aw_done = 0; w_done = 0; guard = 0;
    while ((!aw_done || !w_done) && guard < 60000) begin
        @(posedge core_clk);
        guard = guard + 1;
        if (awvalid && awready) begin aw_done = 1; awvalid <= 1'b0; end
        if (wvalid && wready) begin
            if (ii == len) begin w_done = 1; wvalid <= 1'b0; wlast <= 1'b0; end
            else begin ii = ii + 1; wdata <= mkpat(seed + ii); wlast <= (ii == len); end
        end
    end
    if (guard >= 60000) begin
        to = 1;
        $display("%0t WR_TIMEOUT addr=%h id=%h len=%0d aw_done=%0d w_done=%0d", $time, addr, id, len, aw_done, w_done);
        bready <= 1'b0;
        disable axi_write_burst;
    end
    guard = 0;
    while (!(bvalid && bready) && guard < 40000) begin
        @(posedge core_clk); guard = guard + 1;
    end
    if (guard >= 40000) begin
        to = 1;
        $display("%0t WR_B_TIMEOUT addr=%h id=%h len=%0d", $time, addr, id, len);
    end else begin
        o_bid = bid; o_bresp = bresp;
        $display("%0t WR_DONE addr=%h id=%h len=%0d bid=%h bresp=%h", $time, addr, id, len, bid, bresp);
    end
    bready <= 1'b0;
end
endtask

task automatic axi_read_burst(
    input [29:0] addr, input [7:0] id, input [7:0] len,
    output integer beats, output reg to, output reg [1:0] o_rresp, output reg [7:0] o_rid);
integer guard; reg first_resp;
begin
    to = 0; beats = 0; o_rresp = 2'bxx; o_rid = 8'hxx; first_resp = 0;
    @(posedge core_clk);
    araddr <= addr; arid <= id; arlen <= len; arsize <= 3'd5; arburst <= 2'b01; arvalid <= 1'b1;
    rready <= 1'b1;
    guard = 0;
    while (!(arvalid && arready) && guard < 40000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 40000) begin to = 1; $display("%0t RD_AR_TIMEOUT addr=%h id=%h", $time, addr, id); end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 120000) begin
        @(posedge core_clk); guard = guard + 1;
        if (rvalid && rready) begin
            rd_buf[beats] = rdata;
            if (!first_resp) begin o_rresp = rresp; o_rid = rid; first_resp = 1; end
            if (rresp !== 2'b00) $display("%0t RD_RESP_NONZERO resp=%h beat=%0d", $time, rresp, beats);
            if (rid !== id) $display("%0t RD_ID_MISMATCH exp=%h got=%h beat=%0d", $time, id, rid, beats);
            if (beats < len && rlast === 1'b1) $display("%0t RD_EARLY_RLAST beat=%0d", $time, beats);
            beats = beats + 1;
        end
    end
    if (beats <= len && guard >= 120000) begin
        to = 1;
        $display("%0t RD_R_TIMEOUT addr=%h id=%h got=%0d len=%0d", $time, addr, id, beats, len);
    end
    rready <= 1'b0;
end
endtask

// mode 1: after 'stall_after' beats, deassert rready for 'stall_len' cycles.
// mode 2: periodic rready: 1 cycle high, 4 cycles low.
task automatic axi_read_burst_stall(
    input [29:0] addr, input [7:0] id, input [7:0] len,
    input integer mode, input integer stall_after, input integer stall_len,
    output integer beats, output reg to, output integer rv_stalled);
integer guard; integer st, scnt;
begin
    to = 0; beats = 0; rv_stalled = 0; st = 0; scnt = 0;
    @(posedge core_clk);
    araddr <= addr; arid <= id; arlen <= len; arsize <= 3'd5; arburst <= 2'b01; arvalid <= 1'b1;
    rready <= 1'b1;
    guard = 0;
    while (!(arvalid && arready) && guard < 40000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 40000) begin to = 1; $display("%0t RDS_AR_TIMEOUT addr=%h", $time, addr); end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 120000) begin
        @(posedge core_clk); guard = guard + 1;
        if (rvalid && rready) begin
            rd_buf[beats] = rdata;
            if (rresp !== 2'b00) $display("%0t RDS_RESP_NONZERO resp=%h beat=%0d", $time, rresp, beats);
            if (rid !== id) $display("%0t RDS_ID_MISMATCH exp=%h got=%h beat=%0d", $time, id, rid, beats);
            beats = beats + 1;
        end
        if (rvalid && !rready) rv_stalled = rv_stalled + 1;
        if (mode == 1) begin
            if (st == 0 && beats >= stall_after && beats <= len) begin rready <= 1'b0; st = 1; scnt = 0; end
            else if (st == 1) begin
                scnt = scnt + 1;
                if (scnt >= stall_len) begin rready <= 1'b1; st = 2; end
            end
        end else if (mode == 2) begin
            if (st < 4) begin rready <= 1'b0; st = st + 1; end
            else begin rready <= 1'b1; st = 0; end
        end
    end
    if (beats <= len && guard >= 120000) begin
        to = 1;
        $display("%0t RDS_R_TIMEOUT addr=%h id=%h got=%0d len=%0d", $time, addr, id, beats, len);
    end
    rready <= 1'b0;
end
endtask

// check len+1 beats in rd_buf against mkpat(seed+i)
task automatic check_burst(input integer seed, input integer len, input string label);
integer ii, mism;
begin
    mism = 0;
    for (ii = 0; ii <= len; ii = ii + 1) begin
        if (rd_buf[ii] !== mkpat(seed + ii)) mism = mism + 1;
    end
    checks = checks + 1;
    if (mism == 0) $display("CHECK %s PASS", label);
    else begin
        errors = errors + 1;
        $display("CHECK %0s FAIL mismatched_beats=%0d/%0d", label, mism, len+1);
        for (ii = 0; ii <= len && ii < 8; ii = ii + 1)
            $display("   beat%0d got=%h exp=%h", ii, rd_buf[ii], mkpat(seed+ii));
    end
end
endtask

// ---------------- main ----------------
initial begin
    errors = 0; checks = 0;
    awaddr=0; awid=0; awlen=0; awsize=3'd5; awburst=2'b01; awvalid=0;
    wdata=0; wstrb=32'hffffffff; wlast=0; wvalid=0; bready=0;
    araddr=0; arid=0; arlen=0; arsize=3'd5; arburst=2'b01; arvalid=0; rready=0;

    wait (ddr_init_done_w === 1'b1);
    $display("INIT_DONE at %0t ns", $time);
    $display("CHECK A12_init_done PASS");
    repeat (20) @(posedge core_clk);

    // ================= T1: single beat write/read (A1) =================
    begin : T1
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg [1:0] rr; reg [7:0] rid_o;
        axi_write_burst(30'h0000_0040, 8'h11, 8'd0, 100, 32'hffff_ffff, to, bid_o, bresp_o);
        if (to) begin errors=errors+1; $display("CHECK A1_single_wr_rd FAIL (write timeout)"); end
        if (bid_o !== 8'h11) begin $display("NOTE A1 bid echo got=%h", bid_o); end
        axi_read_burst(30'h0000_0040, 8'h11, 8'd0, beats, to, rr, rid_o);
        if (to || beats != 1) begin errors=errors+1; $display("CHECK A1_single_wr_rd FAIL beats=%0d to=%0d", beats, to); end
        else check_burst(100, 0, "A1_single_wr_rd");
        $display("NOTE A1 rresp=%h rid=%h", rr, rid_o);
    end

    // ================= T2: burst len=7 write/read (A2) =================
    begin : T2
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg [1:0] rr; reg [7:0] rid_o;
        axi_write_burst(30'h0000_2000, 8'h21, 8'd7, 200, 32'hffff_ffff, to, bid_o, bresp_o);
        axi_read_burst(30'h0000_2000, 8'h21, 8'd7, beats, to, rr, rid_o);
        if (to || beats != 8) begin errors=errors+1; $display("CHECK A2_len7_rd_wr FAIL beats=%0d to=%0d", beats, to); end
        else check_burst(200, 7, "A2_len7_wr_rd");
        $display("NOTE A2 bid=%h bresp=%h rresp=%h rid=%h", bid_o, bresp_o, rr, rid_o);
    end

    // ================= T3: length sweep (A2) =================
    begin : T3
        integer li, L, beats; reg [29:0] base_addr; reg to; reg [7:0] bid_o; reg [1:0] bresp_o, rr; reg [7:0] rid_o;
        integer lens [0:8];
        lens[0]=0; lens[1]=1; lens[2]=2; lens[3]=3; lens[4]=7; lens[5]=15; lens[6]=31; lens[7]=63; lens[8]=127;
        for (li=0; li<9; li=li+1) begin
            L = lens[li];
            base_addr = 30'h0001_0000 + li * 30'h2000;
            axi_write_burst(base_addr, 8'h31, L[7:0], 1000 + li*256, 32'hffff_ffff, to, bid_o, bresp_o);
            if (to) begin errors=errors+1; $display("CHECK A2_len_%0d FAIL (write timeout)", L); end
            else begin
                axi_read_burst(base_addr, 8'h31, L[7:0], beats, to, rr, rid_o);
                if (to || beats != L+1) begin errors=errors+1; $display("CHECK A2_len_%0d FAIL beats=%0d to=%0d", L, beats, to); end
                else begin
                    case (li)
                      0: check_burst(1000+li*256, 0, "A2_len0");
                      1: check_burst(1000+li*256, 1, "A2_len1");
                      2: check_burst(1000+li*256, 2, "A2_len2");
                      3: check_burst(1000+li*256, 3, "A2_len3");
                      4: check_burst(1000+li*256, 7, "A2_len7");
                      5: check_burst(1000+li*256, 15, "A2_len15");
                      6: check_burst(1000+li*256, 31, "A2_len31");
                      7: check_burst(1000+li*256, 63, "A2_len63");
                      default: check_burst(1000+li*256, 127, "A2_len127");
                    endcase
                end
            end
        end
    end

    // ================= T4: WSTRB partial (A6) =================
    begin : T4
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg [1:0] rr; reg [7:0] rid_o;
        reg [255:0] a, b, expv;
        a = mkpat(300); b = mkpat(400);
        expv = {a[255:128], b[127:0]};
        axi_write_burst(30'h0001_4000, 8'h41, 8'd0, 300, 32'hffff_ffff, to, bid_o, bresp_o);
        axi_write_burst(30'h0001_4000, 8'h41, 8'd0, 400, 32'h0000_ffff, to, bid_o, bresp_o);
        axi_read_burst(30'h0001_4000, 8'h41, 8'd0, beats, to, rr, rid_o);
        checks = checks + 1;
        if (!to && beats == 1 && rd_buf[0] === expv) $display("CHECK A6_wstrb_low16 PASS");
        else begin errors=errors+1; $display("CHECK A6_wstrb_low16 FAIL beats=%0d got=%h exp=%h", beats, rd_buf[0], expv); end
        // zero strobe must not change memory
        axi_write_burst(30'h0001_4000, 8'h41, 8'd0, 500, 32'h0000_0000, to, bid_o, bresp_o);
        axi_read_burst(30'h0001_4000, 8'h41, 8'd0, beats, to, rr, rid_o);
        checks = checks + 1;
        if (!to && beats == 1 && rd_buf[0] === expv) $display("CHECK A6_wstrb_zero PASS");
        else begin errors=errors+1; $display("CHECK A6_wstrb_zero FAIL beats=%0d got=%h exp=%h", beats, rd_buf[0], expv); end
    end

    // ================= T5: column (4KB) boundary crossing =================
    begin : T5
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg [1:0] rr; reg [7:0] rid_o;
        reg [255:0] before0, before1;
        // prefill: 0x0000 region (8 beats), 0xF00 region (8 beats), 0x1000 region (8 beats)
        axi_write_burst(30'h0000_0000, 8'h50, 8'd7, 5000, 32'hffff_ffff, to, bid_o, bresp_o);
        axi_write_burst(30'h0000_0F00, 8'h50, 8'd7, 5200, 32'hffff_ffff, to, bid_o, bresp_o);
        axi_write_burst(30'h0000_1000, 8'h50, 8'd7, 5400, 32'hffff_ffff, to, bid_o, bresp_o);
        // crossing write: start 0xFE0, len=7 -> beats at FE0,1000,1020,...,10C0 (crosses 4KB)
        axi_write_burst(30'h0000_0FE0, 8'h51, 8'd7, 6000, 32'hffff_ffff, to, bid_o, bresp_o);
        $display("NOTE T5 crossing write to=%0d bid=%h bresp=%h", to, bid_o, bresp_o);
        // read beat at 0x1000 and at 0x0000 (wrap target)
        axi_read_burst(30'h0000_1000, 8'h52, 8'd0, beats, to, rr, rid_o); before1 = rd_buf[0];
        axi_read_burst(30'h0000_0000, 8'h53, 8'd0, beats, to, rr, rid_o); before0 = rd_buf[0];
        $display("OBS T5 beat@1000=%h exp_if_linear=%h  beat@0000=%h exp_if_wrap=%h", before1, mkpat(6000+1), before0, mkpat(6000+1));
        checks = checks + 1;
        if (before1 === mkpat(6000+1) && before0 === mkpat(5000)) begin
            $display("CHECK A5_4kb_cross_write_linear PASS (beat@1000 updated, beat@0000 unchanged)");
        end else if (before0 === mkpat(6000+1) && before1 === mkpat(5400)) begin
            $display("CHECK A5_4kb_cross_write_wrap (observed: beat written to 0000 instead of 1000 - Column Address Rounding)");
        end else begin
            $display("CHECK A5_4kb_cross_write OTHER (see OBS line above)");
        end
        // crossing read: read burst start 0xFE0 len=7, compare beat1 with 0x1000 content
        axi_read_burst(30'h0000_0FE0, 8'h54, 8'd7, beats, to, rr, rid_o);
        $display("OBS T5 cross-read beats=%0d to=%0d beat0=%h beat1=%h (0xF00 beat=%h 0x1000 beat=%h 0x0000 beat=%h)",
                 beats, to, rd_buf[0], rd_buf[1], mkpat(5200+7), mkpat(5400), mkpat(5000));
    end

    // ================= T7: RREADY deassert mid-burst (LIM-02, A9) =================
    begin : T7
        integer beats, rvs; reg to; reg [7:0] bid_o; reg [1:0] bresp_o, rr; reg [7:0] rid_o;
        axi_write_burst(30'h0002_0000, 8'h71, 8'd7, 7000, 32'hffff_ffff, to, bid_o, bresp_o);
        // baseline read
        axi_read_burst(30'h0002_0000, 8'h71, 8'd7, beats, to, rr, rid_o);
        if (to || beats != 8) begin errors=errors+1; $display("CHECK A9_rready_stall FAIL baseline beats=%0d to=%0d", beats, to); end
        else check_burst(7000, 7, "A9_rready_normal");
        // mode 1: deassert rready after 2 beats for 16 cycles
        axi_read_burst_stall(30'h0002_0000, 8'h71, 8'd7, 1, 2, 16, beats, to, rvs);
        $display("NOTE T7 stall16: beats=%0d to=%0d rvalid_while_rready_low=%0d", beats, to, rvs);
        checks = checks + 1;
        if (!to && beats == 8) begin
            // check data
            begin : ck
                integer ii, mism; mism = 0;
                for (ii=0; ii<8; ii=ii+1) if (rd_buf[ii] !== mkpat(7000+ii)) mism = mism + 1;
                if (mism==0) $display("CHECK A9_rready_stall16_data PASS");
                else begin errors=errors+1; $display("CHECK A9_rready_stall16_data FAIL mism=%0d", mism); end
            end
        end else begin $display("CHECK A9_rready_stall16_data (no complete burst: beats=%0d to=%0d)", beats, to); end
        // mode 2: periodic 1-on/4-off rready (like soc_display_fetch F_PUSH pattern)
        axi_read_burst_stall(30'h0002_0000, 8'h71, 8'd7, 2, 0, 0, beats, to, rvs);
        $display("NOTE T7 periodic: beats=%0d to=%0d rvalid_while_rready_low=%0d", beats, to, rvs);
        checks = checks + 1;
        if (!to && beats == 8) begin : ck2
            integer ii, mism; mism = 0;
            for (ii=0; ii<8; ii=ii+1) if (rd_buf[ii] !== mkpat(7000+ii)) mism = mism + 1;
            if (mism==0) $display("CHECK A9_rready_periodic_data PASS");
            else begin errors=errors+1; $display("CHECK A9_rready_periodic_data FAIL mism=%0d", mism); end
        end else begin $display("CHECK A9_rready_periodic_data (no complete burst: beats=%0d to=%0d)", beats, to); end
    end

    // ================= T8: ID semantics / two outstanding reads (A10, A8) =================
    begin : T8
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o; reg [1:0] rr; reg [7:0] rid_o; integer beats; integer guard, nn; reg [7:0] rid_s [0:1]; reg [255:0] dat_s [0:1];
        axi_write_burst(30'h0002_4000, 8'h61, 8'd0, 8000, 32'hffff_ffff, to, bid_o, bresp_o);
        $display("NOTE T8 write1 id=61 bid=%h bresp=%h", bid_o, bresp_o);
        checks = checks + 1;
        if (bid_o === 8'h61 && bresp_o === 2'b00) $display("CHECK A10_bid_echo_1 PASS"); else begin errors=errors+1; $display("CHECK A10_bid_echo_1 FAIL bid=%h", bid_o); end
        axi_write_burst(30'h0002_4020, 8'h62, 8'd0, 8100, 32'hffff_ffff, to, bid_o, bresp_o);
        checks = checks + 1;
        if (bid_o === 8'h62 && bresp_o === 2'b00) $display("CHECK A10_bid_echo_2 PASS"); else begin errors=errors+1; $display("CHECK A10_bid_echo_2 FAIL bid=%h", bid_o); end

        // two outstanding reads with different IDs, issued back-to-back
        @(posedge core_clk);
        araddr <= 30'h0002_4000; arid <= 8'h51; arlen <= 8'd0; arsize <= 3'd5; arburst <= 2'b01; arvalid <= 1'b1; rready <= 1'b0;
        guard = 0;
        while (!(arvalid && arready) && guard < 40000) begin @(posedge core_clk); guard = guard + 1; end
        if (guard >= 40000) $display("NOTE T8 AR1 timeout");
        // second AR, back-to-back (keep arvalid high)
        araddr <= 30'h0002_4020; arid <= 8'h52;
        @(posedge core_clk);
        guard = 0;
        while (!(arvalid && arready) && guard < 40000) begin @(posedge core_clk); guard = guard + 1; end
        if (guard >= 40000) $display("NOTE T8 AR2 timeout");
        arvalid <= 1'b0;
        rready <= 1'b1;
        nn = 0; guard = 0;
        while (nn < 2 && guard < 40000) begin
            @(posedge core_clk); guard = guard + 1;
            if (rvalid && rready) begin rid_s[nn] = rid; dat_s[nn] = rdata; nn = nn + 1; end
        end
        rready <= 1'b0;
        $display("NOTE T8 two reads returned: n=%0d [0] rid=%h data=%h [1] rid=%h data=%h", nn, rid_s[0], dat_s[0], rid_s[1], dat_s[1]);
        checks = checks + 1;
        if (nn == 2 && rid_s[0] === 8'h51 && rid_s[1] === 8'h52 && dat_s[0] === mkpat(8000) && dat_s[1] === mkpat(8100))
            $display("CHECK A10_two_outstanding_reads_in_order PASS");
        else if (nn == 2 && rid_s[0] === 8'h52 && rid_s[1] === 8'h51)
            $display("CHECK A10_two_outstanding_reads_reordered (out-of-order by ID allowed)");
        else $display("CHECK A10_two_outstanding_reads OTHER (see NOTE)");
    end

    // ================= T9: W before AW (A7) =================
    begin : T9
        reg to; integer guard; reg aw_done, w_done, wr_before;
        reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg [1:0] rr; reg [7:0] rid_o;
        to = 0; aw_done = 0; w_done = 0; wr_before = 0;
        @(posedge core_clk);
        wdata <= mkpat(9000); wstrb <= 32'hffff_ffff; wlast <= 1'b1; wvalid <= 1'b1; bready <= 1'b1; awvalid <= 1'b0;
        repeat (4) begin @(posedge core_clk); $display("NOTE T9 pre-AW: wvalid=%b wready=%b", wvalid, wready); if (wvalid && wready) begin w_done=1; wvalid<=0; end end
        awaddr <= 30'h0002_8000; awid <= 8'h91; awlen <= 0; awsize <= 3'd5; awburst <= 2'b01; awvalid <= 1'b1;
        guard = 0;
        while ((!aw_done || !w_done) && guard < 60000) begin
            @(posedge core_clk); guard = guard + 1;
            if (awvalid && awready) begin aw_done=1; awvalid<=0; end
            if (wvalid && wready) begin w_done=1; wvalid<=0; wlast<=0; end
        end
        if (guard >= 60000) begin errors=errors+1; $display("CHECK A7_w_before_aw FAIL timeout aw=%0d w=%0d", aw_done, w_done); end
        else begin
            guard = 0;
            while (!(bvalid && bready) && guard < 40000) begin @(posedge core_clk); guard=guard+1; end
            checks = checks + 1;
            if (guard < 40000) $display("CHECK A7_w_before_aw PASS (bid=%h bresp=%h)", bid, bresp);
            else begin errors=errors+1; $display("CHECK A7_w_before_aw FAIL no B"); end
        end
        bready <= 1'b0;
        // readback
        axi_read_burst(30'h0002_8000, 8'h91, 8'd0, beats, to, rr, rid_o);
        if (beats == 1) check_burst(9000, 0, "A7_w_before_aw_data");
        else $display("CHECK A7_w_before_aw_data FAIL beats=%0d", beats);
    end

    // ================= T10: B/R backpressure (A8/A9) =================
    begin : T10
        integer guard; reg aw_done, w_done; reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg to; reg [1:0] rr; reg [7:0] rid_o;
        // ---- write with bready held low for 20 cycles after AW/W ----
        @(posedge core_clk);
        awaddr <= 30'h0002_C000; awid <= 8'ha1; awlen <= 0; awsize <= 3'd5; awburst <= 2'b01; awvalid <= 1'b1;
        wdata <= mkpat(9500); wstrb <= 32'hffff_ffff; wlast <= 1'b1; wvalid <= 1'b1; bready <= 1'b0;
        aw_done = 0; w_done = 0; guard = 0;
        while ((!aw_done || !w_done) && guard < 60000) begin
            @(posedge core_clk); guard = guard + 1;
            if (awvalid && awready) begin aw_done = 1; awvalid <= 1'b0; end
            if (wvalid && wready) begin w_done = 1; wvalid <= 1'b0; wlast <= 1'b0; end
        end
        $display("NOTE T10 write handshake aw_done=%0d w_done=%0d guard=%0d", aw_done, w_done, guard);
        // hold bready low, observe bvalid
        repeat (20) @(posedge core_clk);
        $display("NOTE T10 bvalid during bready-low=%b", bvalid);
        bready <= 1'b1;
        guard = 0;
        while (!(bvalid && bready) && guard < 40000) begin @(posedge core_clk); guard = guard + 1; end
        $display("NOTE T10 B accepted bid=%h bresp=%h", bid, bresp);
        bready <= 1'b0;
        // ---- read 1 beat with rready held low for 20 cycles after AR ----
        @(posedge core_clk);
        araddr <= 30'h0002_C000; arid <= 8'ha1; arlen <= 0; arsize <= 3'd5; arburst <= 2'b01; arvalid <= 1'b1; rready <= 1'b0;
        guard = 0;
        while (!(arvalid && arready) && guard < 40000) begin @(posedge core_clk); guard = guard + 1; end
        arvalid <= 1'b0;
        repeat (20) @(posedge core_clk);
        $display("NOTE T10 rvalid during rready-low=%b rdata=%h", rvalid, rdata);
        rready <= 1'b1;
        beats = 0; guard = 0;
        while (beats < 1 && guard < 40000) begin @(posedge core_clk); guard = guard + 1; if (rvalid && rready) begin rd_buf[0] = rdata; beats = beats + 1; end end
        rready <= 1'b0;
        checks = checks + 1;
        if (beats == 1 && rd_buf[0] === mkpat(9500)) $display("CHECK A8A9_backpressure PASS");
        else begin errors=errors+1; $display("CHECK A8A9_backpressure FAIL beats=%0d data=%h", beats, rd_buf[0]); end
    end

    // ================= T11: address space / high address (A13) =================
    begin : T11
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg [1:0] rr; reg [7:0] rid_o;
        axi_write_burst(30'h3FFF_FFE0, 8'hb1, 8'd0, 11000, 32'hffff_ffff, to, bid_o, bresp_o);
        if (to) begin errors=errors+1; $display("CHECK A13_top_addr FAIL write timeout"); end
        else begin
            axi_read_burst(30'h3FFF_FFE0, 8'hb1, 8'd0, beats, to, rr, rid_o);
            if (beats == 1) check_burst(11000, 0, "A13_top_addr_3FFFFFE0");
            else begin errors=errors+1; $display("CHECK A13_top_addr_3FFFFFE0 FAIL beats=%0d", beats); end
        end
    end

    // ================= T12: throughput (A14) =================
    begin : T12
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o; integer beats; reg [1:0] rr; reg [7:0] rid_o;
        time t0, t1; integer ns;
        t0 = $time;
        axi_write_burst(30'h0004_0000, 8'hc1, 8'd127, 12000, 32'hffff_ffff, to, bid_o, bresp_o);
        t1 = $time; ns = t1 - t0;
        $display("PERF A14 write128 beats: %0d ns wall from task start to B (%0d MB/s payload)", ns, (4096*1000)/ns);
        t0 = $time;
        axi_read_burst(30'h0004_0000, 8'hc1, 8'd127, beats, to, rr, rid_o);
        t1 = $time; ns = t1 - t0;
        $display("PERF A14 read128 beats: %0d ns wall from task start to last beat (%0d MB/s payload)", ns, (4096*1000)/ns);
        if (beats == 128) check_burst(12000, 127, "A14_128beat_data");
        else begin errors=errors+1; $display("CHECK A14_128beat_data FAIL beats=%0d", beats); end
    end

    $display("=== SIM_DONE errors=%0d checks=%0d at %0t ns ===", errors, checks, $time);
    $finish;
end

// watchdog
initial begin
    #20000000; // 20 ms sim time
    $display("WATCHDOG_TIMEOUT at %0t", $time);
    $finish;
end
endmodule
