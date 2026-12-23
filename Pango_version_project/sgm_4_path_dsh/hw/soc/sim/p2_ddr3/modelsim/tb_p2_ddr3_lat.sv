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


// ---------------- M0b latency characterization main ----------------
integer cyc;
initial cyc = 0;
always @(posedge core_clk) cyc = cyc + 1;

task automatic lat_write(
    input [29:0] addr, input [7:0] id, input [7:0] len, input integer seed,
    output integer c_req, output integer c_aw, output integer c_w0,
    output integer c_wl, output integer c_b, output reg to);
integer guard, wi; reg aw_done, w_done;
begin
    to = 0; c_req = 0; c_aw = -1; c_w0 = -1; c_wl = -1; c_b = -1;
    aw_done = 0; w_done = 0; wi = 0; guard = 0;
    @(posedge core_clk);
    awaddr <= addr; awid <= id; awlen <= len; awsize <= 3'd5; awburst <= 2'b01; awvalid <= 1'b1;
    wdata <= mkpat(seed); wstrb <= 32'hffff_ffff; wlast <= (len == 0); wvalid <= 1'b1; bready <= 1'b1;
    c_req = cyc;
    while (!(aw_done && w_done) && guard < 8000) begin
        @(posedge core_clk); guard = guard + 1;
        if (awvalid && awready) begin c_aw = cyc; awvalid <= 1'b0; aw_done = 1; end
        if (wvalid && wready) begin
            if (wi == 0) c_w0 = cyc;
            if (wi == len) begin c_wl = cyc; wvalid <= 1'b0; wlast <= 1'b0; w_done = 1; end
            else begin wi = wi + 1; wdata <= mkpat(seed + wi); wlast <= (wi == len); end
        end
    end
    if (!(aw_done && w_done)) begin to = 1; $display("LAT_ERR wr_timeout addr=%h len=%0d aw_done=%0d w_done=%0d", addr, len, aw_done, w_done); end
    guard = 0;
    while (!(bvalid && bready) && guard < 8000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 8000) begin to = 1; $display("LAT_ERR wr_b_timeout addr=%h len=%0d", addr, len); end
    else c_b = cyc;
    bready <= 1'b0;
    @(posedge core_clk);
end
endtask

task automatic lat_read(
    input [29:0] addr, input [7:0] id, input [7:0] len, input integer seed,
    output integer c_req, output integer c_ar, output integer c_r0,
    output integer c_rl, output integer c_beats, output integer mism, output reg to);
integer guard; reg done;
begin
    to = 0; c_req = 0; c_ar = -1; c_r0 = -1; c_rl = -1; c_beats = 0; mism = 0; done = 0; guard = 0;
    @(posedge core_clk);
    araddr <= addr; arid <= id; arlen <= len; arsize <= 3'd5; arburst <= 2'b01; arvalid <= 1'b1; rready <= 1'b1;
    c_req = cyc;
    while (!(arvalid && arready) && guard < 8000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 8000) begin to = 1; $display("LAT_ERR rd_ar_timeout addr=%h len=%0d", addr, len); end
    else begin c_ar = cyc; arvalid <= 1'b0; end
    guard = 0;
    while (!done && guard < 30000) begin
        @(posedge core_clk); guard = guard + 1;
        if (rvalid && rready) begin
            if (c_beats == 0) c_r0 = cyc;
            if (rdata !== mkpat(seed + c_beats)) mism = mism + 1;
            c_beats = c_beats + 1;
            if (c_beats == len + 1) begin c_rl = cyc; done = 1; end
        end
    end
    if (!done) begin to = 1; $display("LAT_ERR rd_r_timeout addr=%h len=%0d got=%0d", addr, len, c_beats); end
    rready <= 1'b0;
    @(posedge core_clk);
end
endtask

initial begin : lat_main
    integer li, ii, k, n, L, to, seed, addr_i;
    integer c_req, c_aw, c_w0, c_wl, c_b, c_ar, c_r0, c_rl, c_beats, mism;
    reg [29:0] addr;
    integer lens [0:3];
    integer nper [0:3];
    errors = 0; checks = 0;
    awaddr=0; awid=0; awlen=0; awsize=3'd5; awburst=2'b01; awvalid=0;
    wdata=0; wstrb=32'hffffffff; wlast=0; wvalid=0; bready=0;
    araddr=0; arid=0; arlen=0; arsize=3'd5; arburst=2'b01; arvalid=0; rready=0;

    wait (ddr_init_done_w === 1'b1);
    $display("LAT INIT_DONE at %0t ns", $time);
    repeat (20) @(posedge core_clk);

    lens[0]=0; lens[1]=7; lens[2]=15; lens[3]=255;
    nper[0]=32; nper[1]=32; nper[2]=32; nper[3]=16;

    // ---- write classes ----
    for (li=0; li<4; li=li+1) begin
        L = lens[li]; n = nper[li];
        for (ii=0; ii<n; ii=ii+1) begin
            addr = 30'h0100_0000 + li * 30'h0008_0000 + ii * ((L + 1) * 32);
            seed = 100000 + li*1000 + ii*300;
            lat_write(addr, 8'h40 + li[7:0], L[7:0], seed, c_req, c_aw, c_w0, c_wl, c_b, to);
            $display("LAT wr len=%0d idx=%0d addr=%h c_req=%0d c_aw=%0d c_w0=%0d c_wl=%0d c_b=%0d to=%0d", L, ii, addr, c_req, c_aw, c_w0, c_wl, c_b, to);
        end
    end

    // ---- read classes (same regions) ----
    for (li=0; li<4; li=li+1) begin
        L = lens[li]; n = nper[li];
        for (ii=0; ii<n; ii=ii+1) begin
            addr = 30'h0100_0000 + li * 30'h0008_0000 + ii * ((L + 1) * 32);
            seed = 100000 + li*1000 + ii*300;
            lat_read(addr, 8'h50 + li[7:0], L[7:0], seed, c_req, c_ar, c_r0, c_rl, c_beats, mism, to);
            $display("LAT rd len=%0d idx=%0d addr=%h c_req=%0d c_ar=%0d c_r0=%0d c_rl=%0d beats=%0d mism=%0d to=%0d", L, ii, addr, c_req, c_ar, c_r0, c_rl, c_beats, mism, to);
        end
    end

    $display("LAT_DONE errors=%0d at %0t ns", errors, $time);
    $finish;
end

initial begin
    #2000000;
    $display("LAT_WATCHDOG at %0t ns", $time);
    $finish;
end

endmodule
