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
    while ((!aw_done || !w_done) && guard < 6000) begin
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
    while (!(bvalid && bready) && guard < 6000) begin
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
    while (!(arvalid && arready) && guard < 6000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 40000) begin to = 1; $display("%0t RD_AR_TIMEOUT addr=%h id=%h", $time, addr, id); end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 22000) begin
        @(posedge core_clk); guard = guard + 1;
        if (rvalid && rready) begin
            rd_buf[beats] = rdata;
            if (!first_resp) begin o_rresp = rresp; o_rid = rid; first_resp = 1; end
            if (rresp !== 2'b00) begin errors=errors+1; $display("%0t RD_RESP_NONZERO resp=%h beat=%0d", $time, rresp, beats); end
            if (rid !== id) begin errors=errors+1; $display("%0t RD_ID_MISMATCH exp=%h got=%h beat=%0d", $time, id, rid, beats); end
            if (beats < len && rlast === 1'b1) begin errors=errors+1; $display("%0t RD_EARLY_RLAST beat=%0d", $time, beats); end
            if (beats == len && rlast !== 1'b1) begin errors=errors+1; $display("%0t RD_RLAST_MISSING at final beat", $time); end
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
    while (!(arvalid && arready) && guard < 6000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 40000) begin to = 1; $display("%0t RDS_AR_TIMEOUT addr=%h", $time, addr); end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 22000) begin
        @(posedge core_clk); guard = guard + 1;
        if (rvalid && rready) begin
            rd_buf[beats] = rdata;
            if (rresp !== 2'b00) begin errors=errors+1; $display("%0t RDS_RESP_NONZERO resp=%h beat=%0d", $time, rresp, beats); end
            if (rid !== id) begin errors=errors+1; $display("%0t RDS_ID_MISMATCH exp=%h got=%h beat=%0d", $time, id, rid, beats); end
            if (beats == len && rlast !== 1'b1) begin errors=errors+1; $display("%0t RDS_RLAST_MISSING at final beat", $time); end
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

// extra power-up monitors
reg mem_ck_seen = 0;
always @(posedge mem_ck) if (!mem_ck_seen) begin mem_ck_seen = 1; $display("MONP %0t ns: first posedge mem_ck", $time); end
always @(posedge mem_rst_n) $display("MONP %0t ns: mem_rst_n rises", $time);
always @(posedge mem_cke)  $display("MONP %0t ns: mem_cke rises", $time);

function [255:0] merge_strb(input [255:0] oldv, input [255:0] newv, input [31:0] strb);
integer bb;
begin
    merge_strb = oldv;
    for (bb=0; bb<32; bb=bb+1)
        if (strb[bb]) merge_strb[8*bb +: 8] = newv[8*bb +: 8];
end
endfunction

task automatic axi_read_burst_bt(
    input [29:0] addr, input [7:0] id, input [7:0] len, input [1:0] bt,
    output integer beats, output reg to, output reg [1:0] o_rresp, output reg [7:0] o_rid);
integer guard; reg first;
begin
    to = 0; beats = 0; o_rresp = 2'bxx; o_rid = 8'hxx; first = 0;
    @(posedge core_clk);
    araddr <= addr; arid <= id; arlen <= len; arsize <= 3'd5; arburst <= bt; arvalid <= 1'b1;
    rready <= 1'b1;
    guard = 0;
    while (!(arvalid && arready) && guard < 6000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 6000) begin to = 1; $display("%0t GA3_AR_TIMEOUT bt=%b", $time, bt); end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 22000) begin
        @(posedge core_clk); guard = guard + 1;
        if (rvalid && rready) begin
            rd_buf[beats] = rdata;
            if (!first) begin o_rresp = rresp; o_rid = rid; first = 1; end
            if (rresp !== 2'b00) begin errors = errors + 1; $display("%0t GA3_RESP_NONZERO resp=%h beat=%0d", $time, rresp, beats); end
            if (rid !== id) begin errors = errors + 1; $display("%0t GA3_ID_MISMATCH exp=%h got=%h beat=%0d", $time, id, rid, beats); end
            if (beats == len && rlast !== 1'b1) begin errors = errors + 1; $display("%0t GA3_RLAST_MISSING at final beat", $time); end
            if (beats < len && rlast === 1'b1) begin errors = errors + 1; $display("%0t GA3_RLAST_EARLY beat=%0d", $time, beats); end
            beats = beats + 1;
        end
    end
    if (beats <= len && guard >= 22000) begin to = 1; $display("%0t GA3_R_TIMEOUT bt=%b got=%0d len=%0d", $time, bt, beats, len); end
    rready <= 1'b0;
end
endtask

// ---------------- gaps main ----------------
initial begin
    errors = 0; checks = 0;
    awaddr=0; awid=0; awlen=0; awsize=3'd5; awburst=2'b01; awvalid=0;
    wdata=0; wstrb=32'hffffffff; wlast=0; wvalid=0; bready=0;
    araddr=0; arid=0; arlen=0; arsize=3'd5; arburst=2'b01; arvalid=0; rready=0;

    wait (ddr_init_done_w === 1'b1);
    $display("GAPS INIT_DONE at %0t ns", $time);
    repeat (20) @(posedge core_clk);

    // ===== A2 extra lengths 4,8,16,32,64,128 =====
    begin : GA2
        integer li, L, beats, mism, ii; reg [29:0] addr; reg to; reg [7:0] bid_o; reg [1:0] bresp_o, rr; reg [7:0] rid_o;
        integer lens2 [0:5];
        lens2[0]=4; lens2[1]=8; lens2[2]=16; lens2[3]=32; lens2[4]=64; lens2[5]=128;
        for (li=0; li<6; li=li+1) begin
            L = lens2[li];
            addr = 30'h0008_0000 + li * 30'h4000;
            axi_write_burst(addr, 8'ha2, L[7:0], 5000 + li*100, 32'hffff_ffff, to, bid_o, bresp_o);
            if (to) begin errors=errors+1; $display("CHECK A2_extra_len%0d FAIL write timeout", L); end
            else begin
                axi_read_burst(addr, 8'ha2, L[7:0], beats, to, rr, rid_o);
                mism = 0;
                if (to || beats != L+1) mism = 1;
                else for (ii=0; ii<=L; ii=ii+1) if (rd_buf[ii] !== mkpat(5000 + li*100 + ii)) mism = mism + 1;
                checks = checks + 1;
                if (mism==0) $display("CHECK A2_extra_len%0d PASS", L);
                else begin errors=errors+1; $display("CHECK A2_extra_len%0d FAIL beats=%0d to=%0d mism=%0d", L, beats, to, mism); end
            end
        end
    end

    // ===== A6 extra WSTRB masks =====
    begin : GA6
        reg to; reg [7:0] bid_o; reg [1:0] bresp_o, rr; reg [7:0] rid_o; integer beats, ii, mism;
        reg [255:0] cur, nw, expv;
        axi_write_burst(30'h000e_0000, 8'ha6, 8'd0, 55000, 32'hffff_ffff, to, bid_o, bresp_o);
        cur = mkpat(55000);
        nw = mkpat(55001);
        axi_write_burst(30'h000e_0000, 8'ha6, 8'd0, 55001, 32'h0000_0020, to, bid_o, bresp_o);
        expv = merge_strb(cur, nw, 32'h0000_0020);
        axi_read_burst(30'h000e_0000, 8'ha6, 8'd0, beats, to, rr, rid_o);
        checks=checks+1;
        if (!to && beats==1 && rd_buf[0]===expv) $display("CHECK A6_strb_byte5 PASS");
        else begin errors=errors+1; $display("CHECK A6_strb_byte5 FAIL beats=%0d got=%h exp=%h", beats, rd_buf[0], expv); end
        cur = expv;
        nw = mkpat(55002);
        axi_write_burst(30'h000e_0000, 8'ha6, 8'd0, 55002, 32'h8000_0000, to, bid_o, bresp_o);
        expv = merge_strb(cur, nw, 32'h8000_0000);
        axi_read_burst(30'h000e_0000, 8'ha6, 8'd0, beats, to, rr, rid_o);
        checks=checks+1;
        if (!to && beats==1 && rd_buf[0]===expv) $display("CHECK A6_strb_byte31 PASS");
        else begin errors=errors+1; $display("CHECK A6_strb_byte31 FAIL beats=%0d got=%h exp=%h", beats, rd_buf[0], expv); end
        cur = expv;
        nw = mkpat(55003);
        axi_write_burst(30'h000e_0000, 8'ha6, 8'd0, 55003, 32'hA5A5_5A5A, to, bid_o, bresp_o);
        expv = merge_strb(cur, nw, 32'hA5A5_5A5A);
        axi_read_burst(30'h000e_0000, 8'ha6, 8'd0, beats, to, rr, rid_o);
        checks=checks+1;
        if (!to && beats==1 && rd_buf[0]===expv) $display("CHECK A6_strb_randmask PASS");
        else begin errors=errors+1; $display("CHECK A6_strb_randmask FAIL beats=%0d got=%h exp=%h", beats, rd_buf[0], expv); end
        // burst partial strobe
        axi_write_burst(30'h000e_1000, 8'ha6, 8'd3, 55100, 32'hffff_ffff, to, bid_o, bresp_o);
        axi_write_burst(30'h000e_1000, 8'ha6, 8'd3, 55200, 32'h0F0F_0F0F, to, bid_o, bresp_o);
        axi_read_burst(30'h000e_1000, 8'ha6, 8'd3, beats, to, rr, rid_o);
        mism=0;
        if (to || beats != 4) mism=1;
        else for (ii=0; ii<4; ii=ii+1) if (rd_buf[ii] !== merge_strb(mkpat(55100+ii), mkpat(55200+ii), 32'h0F0F_0F0F)) mism = mism + 1;
        checks=checks+1;
        if (mism==0) $display("CHECK A6_burst_strb_0F0F0F0F PASS");
        else begin errors=errors+1; $display("CHECK A6_burst_strb_0F0F0F0F FAIL mism=%0d", mism); end
    end

    // ===== A7 multi-AW then W + A8 bready low (multi write) =====
    begin : GA7
        integer guard, n; reg [7:0] bids [0:1]; integer beats; reg to; reg [1:0] rr, bresp_o; reg [7:0] bid_o, rid_o;
        @(posedge core_clk);
        awaddr<=30'h000f_0000; awid<=8'h71; awlen<=0; awsize<=3'd5; awburst<=2'b01; awvalid<=1'b1;
        guard=0; while (!(awvalid && awready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        $display("NOTE GA7 AW1 handshake guard=%0d", guard);
        awaddr<=30'h000f_0020; awid<=8'h72;
        @(posedge core_clk); guard=0;
        while (!(awvalid && awready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        $display("NOTE GA7 AW2 handshake guard=%0d", guard);
        awvalid<=1'b0;
        @(posedge core_clk); wdata<=mkpat(56000); wstrb<=32'hffff_ffff; wlast<=1'b1; wvalid<=1'b1; bready<=1'b0;
        guard=0; while (!(wvalid && wready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        $display("NOTE GA7 W1 handshake guard=%0d", guard);
        wdata<=mkpat(56100); wlast<=1'b1;
        @(posedge core_clk); guard=0;
        while (!(wvalid && wready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        $display("NOTE GA7 W2 handshake guard=%0d", guard);
        wvalid<=1'b0; wlast<=1'b0;
        repeat (20) @(posedge core_clk);
        $display("NOTE GA8 after 20 cycles bready=0: bvalid=%b bid=%h bresp=%h", bvalid, bid, bresp);
        bready<=1'b1;
        n=0; guard=0;
        while (n<2 && guard<6000) begin
            @(posedge core_clk); guard=guard+1;
            if (bvalid && bready) begin bids[n]=bid; n=n+1; $display("NOTE GA7/8 B[%0d] bid=%h bresp=%h guard=%0d", n-1, bid, bresp, guard); end
        end
        bready<=1'b0;
        checks=checks+1;
        if (n==2) $display("CHECK A7_multi_aw_then_w_order PASS bids=%h,%h", bids[0], bids[1]);
        else begin errors=errors+1; $display("CHECK A7_multi_aw_then_w_order FAIL n=%0d", n); end
        axi_read_burst(30'h000f_0000, 8'h71, 8'd0, beats, to, rr, rid_o);
        if (beats==1 && rd_buf[0]===mkpat(56000)) $display("CHECK A7_multi_aw_data0 PASS");
        else begin errors=errors+1; $display("CHECK A7_multi_aw_data0 FAIL beats=%0d", beats); end
        axi_read_burst(30'h000f_0020, 8'h72, 8'd0, beats, to, rr, rid_o);
        if (beats==1 && rd_buf[0]===mkpat(56100)) $display("CHECK A7_multi_aw_data1 PASS");
        else begin errors=errors+1; $display("CHECK A7_multi_aw_data1 FAIL beats=%0d", beats); end
    end

    // ===== A9 4 outstanding AR; same-ID 2 AR; random rready =====
    begin : GA9
        integer guard, nn, k; reg to; reg [7:0] rid_s [0:3]; reg [255:0] dat_s [0:3]; reg [7:0] rid_o, bid_o; reg [1:0] rr, bresp_o; integer beats;
        axi_write_burst(30'h000f_4000, 8'ha9, 8'd3, 57000, 32'hffff_ffff, to, bid_o, bresp_o);
        @(posedge core_clk);
        araddr<=30'h000f_4000; arid<=8'h51; arlen<=0; arsize<=3'd5; arburst<=2'b01; arvalid<=1'b1; rready<=1'b0;
        guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        araddr<=30'h000f_4020; arid<=8'h52;
        @(posedge core_clk); guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        araddr<=30'h000f_4040; arid<=8'h53;
        @(posedge core_clk); guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        araddr<=30'h000f_4060; arid<=8'h54;
        @(posedge core_clk); guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        arvalid<=1'b0; rready<=1'b1;
        nn=0; guard=0;
        while (nn<4 && guard<22000) begin
            @(posedge core_clk); guard=guard+1;
            if (rvalid && rready) begin
                if (rlast !== 1'b1) begin errors=errors+1; $display("NOTE A9_4out missing rlast at beat %0d", nn); end
                rid_s[nn]=rid; dat_s[nn]=rdata; nn=nn+1;
            end
        end
        rready<=1'b0;
        begin : ck4
            integer ii, mism; mism=0;
            for (ii=0; ii<4; ii=ii+1) if (rid_s[ii] !== (8'h51 + ii) || dat_s[ii] !== mkpat(57000+ii)) mism=mism+1;
            checks=checks+1;
            if (nn==4 && mism==0) $display("CHECK A9_four_outstanding_len0 PASS");
            else begin errors=errors+1; $display("CHECK A9_four_outstanding_len0 FAIL nn=%0d mism=%0d", nn, mism); end
        end
        // same-ID two outstanding reads
        @(posedge core_clk);
        araddr<=30'h000f_4000; arid<=8'h33; arlen<=0; arsize<=3'd5; arburst<=2'b01; arvalid<=1'b1; rready<=1'b0;
        guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        araddr<=30'h000f_4020; arid<=8'h33;
        @(posedge core_clk); guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        arvalid<=1'b0; rready<=1'b1;
        nn=0; guard=0;
        while (nn<2 && guard<22000) begin @(posedge core_clk); guard=guard+1; if (rvalid && rready) begin if (rlast !== 1'b1) begin errors=errors+1; $display("NOTE A10_sameid missing rlast at beat %0d", nn); end rid_s[nn]=rid; dat_s[nn]=rdata; nn=nn+1; end end
        rready<=1'b0;
        checks=checks+1;
        if (nn==2 && rid_s[0]===8'h33 && rid_s[1]===8'h33 && dat_s[0]===mkpat(57000) && dat_s[1]===mkpat(57001)) $display("CHECK A10_same_id_2_outstanding_in_order PASS");
        else begin errors=errors+1; $display("CHECK A10_same_id_2_outstanding_in_order FAIL nn=%0d", nn); end
    end

    // ===== A9 random rready backpressure on 8-beat read =====
    begin : GRND
        integer guard, beats, ii, mism; reg to; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o, rr;
        axi_write_burst(30'h000f_4800, 8'h55, 8'd7, 57500, 32'hffff_ffff, to, bid_o, bresp_o);
        @(posedge core_clk);
        araddr<=30'h000f_4800; arid<=8'h55; arlen<=7; arsize<=3'd5; arburst<=2'b01; arvalid<=1'b1; rready<=1'b0;
        guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        arvalid<=1'b0; rready<=1'b1; beats=0; guard=0;
        while (beats<8 && guard<8000) begin
            @(posedge core_clk); guard=guard+1;
            if (rvalid && rready) begin
                rd_buf[beats]=rdata;
                if (rresp!==2'b00 || rid!==8'h55) begin errors=errors+1; $display("NOTE A9_rand rresp/rid bad beat=%0d rresp=%h rid=%h", beats, rresp, rid); end
                if (beats==7 && rlast!==1'b1) begin errors=errors+1; $display("NOTE A9_rand missing rlast at last beat"); end
                beats=beats+1;
            end
            rready <= $random;
        end
        rready<=1'b0;
        mism=0; for (ii=0; ii<8; ii=ii+1) if (rd_buf[ii]!==mkpat(57500+ii)) mism=mism+1;
        checks=checks+1;
        if (beats==8 && mism==0) $display("CHECK A9_random_rready_backpressure PASS");
        else begin errors=errors+1; $display("CHECK A9_random_rready_backpressure FAIL beats=%0d mism=%0d", beats, mism); end
    end

    // ===== A10 IDs 0x00,0x01,0x7F,0xFF =====
    begin : GA10
        integer k, beats; reg to; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o, rr; reg [29:0] addr;
        reg [7:0] ids [0:3];
        ids[0]=8'h00; ids[1]=8'h01; ids[2]=8'h7f; ids[3]=8'hff;
        for (k=0;k<4;k=k+1) begin
            addr = 30'h000f_8000 + k * 32;
            axi_write_burst(addr, ids[k], 8'd0, 58000 + k*10, 32'hffff_ffff, to, bid_o, bresp_o);
            axi_read_burst(addr, ids[k], 8'd0, beats, to, rr, rid_o);
            checks=checks+1;
            if (!to && beats==1 && bid_o===ids[k] && rid_o===ids[k] && rd_buf[0]===mkpat(58000+k*10))
                $display("CHECK A10_special_id_%02h PASS", ids[k]);
            else begin errors=errors+1; $display("CHECK A10_special_id_%02h FAIL bid=%h rid=%h beats=%0d", ids[k], bid_o, rid_o, beats); end
        end
    end

    // ===== A14 bulk 15/255 + single-beat read latency =====
    begin : GA14
        integer guard, beats, ii, mism; reg to; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o, rr; time t0, t1; integer ns;
        t0=$time;
        axi_write_burst(30'h0010_0000, 8'hb1, 8'd15, 59000, 32'hffff_ffff, to, bid_o, bresp_o);
        t1=$time; ns=t1-t0; $display("PERF A14 AWLEN15 write16beats: %0d ns (%0d MB/s payload)", ns, (512*1000)/ns);
        t0=$time;
        axi_read_burst(30'h0010_0000, 8'hb1, 8'd15, beats, to, rr, rid_o);
        t1=$time; ns=t1-t0; $display("PERF A14 ARLEN15 read16beats: %0d ns (%0d MB/s payload)", ns, (512*1000)/ns);
        mism=0; if (to || beats!=16) mism=1; else for (ii=0; ii<16; ii=ii+1) if (rd_buf[ii]!==mkpat(59000+ii)) mism=mism+1;
        checks=checks+1;
        if (mism==0) $display("CHECK A14_awlen15_arlen15_data PASS"); else begin errors=errors+1; $display("CHECK A14_awlen15_arlen15_data FAIL mism=%0d beats=%0d", mism, beats); end
        // 256-beat
        t0=$time;
        axi_write_burst(30'h0010_2000, 8'hb2, 8'd255, 59500, 32'hffff_ffff, to, bid_o, bresp_o);
        t1=$time; ns=t1-t0; $display("PERF A14 AWLEN255 write256beats: %0d ns (%0d MB/s payload)", ns, (8192*1000)/ns);
        t0=$time;
        axi_read_burst(30'h0010_2000, 8'hb2, 8'd255, beats, to, rr, rid_o);
        t1=$time; ns=t1-t0; $display("PERF A14 ARLEN255 read256beats: %0d ns (%0d MB/s payload)", ns, (8192*1000)/ns);
        mism=0; if (to || beats!=256) mism=1; else for (ii=0; ii<256; ii=ii+1) if (rd_buf[ii]!==mkpat(59500+ii)) mism=mism+1;
        checks=checks+1;
        if (mism==0) $display("CHECK A14_awlen255_arlen255_data PASS"); else begin errors=errors+1; $display("CHECK A14_awlen255_arlen255_data FAIL mism=%0d beats=%0d", mism, beats); end
        // single-beat read latency (AR handshake -> first R beat)
        axi_write_burst(30'h0011_0000, 8'hb3, 8'd0, 60000, 32'hffff_ffff, to, bid_o, bresp_o);
        @(posedge core_clk);
        araddr<=30'h0011_0000; arid<=8'hb3; arlen<=0; arsize<=3'd5; arburst<=2'b01; arvalid<=1'b1; rready<=1'b0;
        guard=0; while (!(arvalid && arready) && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        t0=$time; arvalid<=1'b0; rready<=1'b1; beats=0; guard=0;
        while (beats<1 && guard<4000) begin
            @(posedge core_clk); guard=guard+1;
            if (rvalid && rready) begin rd_buf[0]=rdata; t1=$time; beats=1; end
        end
        rready<=1'b0;
        ns = t1 - t0;
        $display("PERF A14 single-beat read latency (AR hs -> first R hs): %0d ns = %0d core_clk cycles; data_ok=%0d", ns, ns/8, rd_buf[0]===mkpat(60000));
        checks=checks+1;
        if (beats==1 && rd_buf[0]===mkpat(60000)) $display("CHECK A14_single_read_data PASS"); else begin errors=errors+1; $display("CHECK A14_single_read_data FAIL beats=%0d", beats); end
    end

    // ===== A13 lowest addr + 1GiB-top crossing =====
    begin : GA13
        integer beats, ii, mism; reg to; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o, rr; reg [255:0] old0;
        axi_write_burst(30'h0000_0000, 8'hb4, 8'd0, 61500, 32'hffff_ffff, to, bid_o, bresp_o);
        axi_read_burst(30'h0000_0000, 8'hb4, 8'd0, beats, to, rr, rid_o);
        checks=checks+1;
        if (!to && beats==1 && rd_buf[0]===mkpat(61500)) $display("CHECK A13_lowest_addr_0 PASS"); else begin errors=errors+1; $display("CHECK A13_lowest_addr_0 FAIL beats=%0d to=%0d", beats, to); end
        old0 = rd_buf[0];
        // top crossing: 0x3FFFFFE0 + len=7 (8 beats -> 0x40000000+)
        axi_write_burst(30'h3FFF_FFE0, 8'hb5, 8'd7, 61000, 32'hffff_ffff, to, bid_o, bresp_o);
        $display("OBS A13_top_cross_write to=%0d bid=%h bresp=%h", to, bid_o, bresp_o);
        // read top beat and lowest beat
        axi_read_burst(30'h3FFF_FFE0, 8'hb5, 8'd0, beats, to, rr, rid_o);
        $display("OBS A13_after_cross top_beat=%h (exp mkpat(61000)=%h)", rd_buf[0], mkpat(61000));
        axi_read_burst(30'h0000_0000, 8'hb4, 8'd0, beats, to, rr, rid_o);
        $display("OBS A13_after_cross addr0_beat=%h (old=%h; wrap_expect mkpat(61001)=%h)", rd_buf[0], old0, mkpat(61001));
        checks=checks+1;
        if (rd_buf[0] === old0) $display("CHECK A13_top_cross_no_wrap_to_zero PASS (addr0 unchanged)");
        else $display("CHECK A13_top_cross_wrapped_to_zero (addr0 changed; observed wrap)");
    end

    // ===== A12 reset re-assert / re-init / read-write =====
    begin : GA12
        integer guard, beats; reg to; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o, rr;
        rst_board = 1'b0;
        #1000;
        $display("NOTE A12 reset asserted 1000ns; releasing at %0t (ddr_init_done=%b)", $time, ddr_init_done_w);
        rst_board = 1'b1;
        guard=0;
        while (ddr_init_done_w !== 1'b0 && guard<6000) begin @(posedge core_clk); guard=guard+1; end
        $display("NOTE A12 after reset: ddr_init_done_low_seen=%0d guard=%0d", (ddr_init_done_w===1'b0), guard);
        guard=0;
        while (ddr_init_done_w !== 1'b1 && guard<70000) begin @(posedge core_clk); guard=guard+1; end
        $display("MONP REINIT ddr_init_done rises at %0t (guard=%0d val=%b)", $time, guard, ddr_init_done_w);
        if (ddr_init_done_w !== 1'b1) begin errors=errors+1; $display("CHECK A12_reset_reinit_rw FAIL init_done not high"); end
        else begin
            repeat (20) @(posedge core_clk);
            axi_write_burst(30'h0012_0000, 8'hb6, 8'd0, 62000, 32'hffff_ffff, to, bid_o, bresp_o);
            axi_read_burst(30'h0012_0000, 8'hb6, 8'd0, beats, to, rr, rid_o);
            checks=checks+1;
            if (!to && beats==1 && rd_buf[0]===mkpat(62000)) $display("CHECK A12_reset_reinit_rw PASS");
            else begin errors=errors+1; $display("CHECK A12_reset_reinit_rw FAIL beats=%0d to=%0d got=%h exp=%h", beats, to, rd_buf[0], mkpat(62000)); end
        end
    end

    // ===== A3 arburst non-INCR reads =====
    begin : GA3r
        integer k, beats, ii, mism; reg to; reg [1:0] rr; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o; reg [1:0] btv [0:2];
        axi_write_burst(30'h0014_0000, 8'hb7, 8'd3, 64000, 32'hffff_ffff, to, bid_o, bresp_o);
        btv[0]=2'b00; btv[1]=2'b10; btv[2]=2'b11;
        for (k=0;k<3;k=k+1) begin
            axi_read_burst_bt(30'h0014_0000, 8'hb7, 8'd3, btv[k], beats, to, rr, rid_o);
            mism=0;
            if (!to && beats==4) for (ii=0; ii<4; ii=ii+1) if (rd_buf[ii] !== mkpat(64000+ii)) mism=mism+1;
            else mism=1;
            if (mism==0) $display("OBS A3_arburst_%b: completed, beats=4, data matches INCR-linear contents (rresp=%h rid=%h)", btv[k], rr, rid_o);
            else $display("OBS A3_arburst_%b: to=%0d beats=%0d mism=%0d rresp=%h rid=%h", btv[k], to, beats, mism, rr, rid_o);
        end
    end

    // ===== A4 awsize/arsize 0..4 (illegal / non-standard usage; observe only) =====
    begin : GA4
        integer sz, guard; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o; integer beats;
        for (sz=0; sz<5; sz=sz+1) begin
            @(posedge core_clk);
            awaddr<=30'h0013_0000 + sz*256; awid<=8'hb8; awlen<=0; awsize<=sz; awburst<=2'b01; awvalid<=1'b1;
            wdata<=mkpat(63000+sz); wstrb<=32'hffff_ffff; wlast<=1'b1; wvalid<=1'b1; bready<=1'b1;
            guard=0; while (!(awvalid && awready) && guard<3000) begin @(posedge core_clk); guard=guard+1; end
            $display("OBS A4 awsize=%0d AW handshake guard=%0d", sz, guard);
            awvalid<=1'b0;
            guard=0; while (!(wvalid && wready) && guard<3000) begin @(posedge core_clk); guard=guard+1; end
            $display("OBS A4 awsize=%0d W handshake guard=%0d", sz, guard);
            wvalid<=1'b0; wlast<=1'b0;
            guard=0; while (!(bvalid && bready) && guard<3000) begin @(posedge core_clk); guard=guard+1; end
            $display("OBS A4 awsize=%0d B guard=%0d bvalid=%b bid=%h bresp=%h", sz, guard, (bvalid&&bready), bid, bresp);
            bready<=1'b0;
            repeat (4) @(posedge core_clk);
        end
        for (sz=0; sz<5; sz=sz+1) begin
            @(posedge core_clk);
            araddr<=30'h0013_0000 + sz*256; arid<=8'hb9; arlen<=0; arsize<=sz; arburst<=2'b01; arvalid<=1'b1; rready<=1'b1;
            guard=0; while (!(arvalid && arready) && guard<3000) begin @(posedge core_clk); guard=guard+1; end
            $display("OBS A4 arsize=%0d AR handshake guard=%0d", sz, guard);
            arvalid<=1'b0; beats=0; guard=0;
            while (beats<1 && guard<3000) begin @(posedge core_clk); guard=guard+1; if (rvalid && rready) begin rd_buf[0]=rdata; rid_o=rid; beats=1; end end
            rready<=1'b0;
            if (beats==1) $display("OBS A4 arsize=%0d R beat: rresp=%h rid=%h rlast=%b data=%h", sz, rresp, rid, rlast, rd_buf[0]);
            else $display("OBS A4 arsize=%0d NO R beat within 3000 cycles (guard=%0d)", sz, guard);
            repeat (4) @(posedge core_clk);
        end
    end

    $display("=== GAPS_DONE errors=%0d checks=%0d at %0t ns ===", errors, checks, $time);
    $finish;
end

// watchdog (900 us sim time)
initial begin
    #900000;
    $display("WATCHDOG_TIMEOUT at %0t", $time);
    $finish;
end
endmodule
