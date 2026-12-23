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
    while (!(arvalid && arready) && guard < 6000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 40000) begin to = 1; $display("%0t RDS_AR_TIMEOUT addr=%h", $time, addr); end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 22000) begin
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

// ---------------- random stress TB main (A11) ----------------
reg [255:0] golden [0:2047];

function [255:0] merge_strb(input [255:0] oldv, input [255:0] newv, input [31:0] strb);
integer bb;
begin
    merge_strb = oldv;
    for (bb=0; bb<32; bb=bb+1)
        if (strb[bb]) merge_strb[8*bb +: 8] = newv[8*bb +: 8];
end
endfunction

// read burst with random rready backpressure; checks RLAST on final beat
task automatic axi_read_burst_randbp(
    input [29:0] addr, input [7:0] id, input [7:0] len,
    output integer beats, output reg to, output reg [1:0] o_rresp, output reg [7:0] o_rid);
integer guard; reg first;
begin
    to = 0; beats = 0; o_rresp = 2'bxx; o_rid = 8'hxx; first = 0;
    @(posedge core_clk);
    araddr <= addr; arid <= id; arlen <= len; arsize <= 3'd5; arburst <= 2'b01; arvalid <= 1'b1;
    rready <= 1'b1;
    guard = 0;
    while (!(arvalid && arready) && guard < 6000) begin @(posedge core_clk); guard = guard + 1; end
    if (guard >= 6000) begin to = 1; $display("%0t RND_AR_TIMEOUT addr=%h id=%h", $time, addr, id); end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 22000) begin
        @(posedge core_clk); guard = guard + 1;
        if (rvalid && rready) begin
            rd_buf[beats] = rdata;
            if (!first) begin o_rresp = rresp; o_rid = rid; first = 1; end
            if (rresp !== 2'b00) begin errors=errors+1; $display("%0t RND_RESP_NONZERO resp=%h beat=%0d", $time, rresp, beats); end
            if (rid !== id) begin errors=errors+1; $display("%0t RND_ID_MISMATCH exp=%h got=%h beat=%0d", $time, id, rid, beats); end
            if (beats < len && rlast === 1'b1) begin errors=errors+1; $display("%0t RND_RLAST_EARLY beat=%0d", $time, beats); end
            if (beats == len && rlast !== 1'b1) begin errors=errors+1; $display("%0t RND_RLAST_MISSING at final beat", $time); end
            beats = beats + 1;
        end
        rready <= $random;
    end
    if (beats <= len && guard >= 22000) begin
        to = 1;
        $display("%0t RND_R_TIMEOUT addr=%h id=%h got=%0d len=%0d", $time, addr, id, beats, len);
    end
    rready <= 1'b0;
end
endtask

initial begin
    errors = 0; checks = 0;
    awaddr=0; awid=0; awlen=0; awsize=3'd5; awburst=2'b01; awvalid=0;
    wdata=0; wstrb=32'hffffffff; wlast=0; wvalid=0; bready=0;
    araddr=0; arid=0; arlen=0; arsize=3'd5; arburst=2'b01; arvalid=0; rready=0;

    wait (ddr_init_done_w === 1'b1);
    $display("RAND INIT_DONE at %0t ns", $time);
    repeat (20) @(posedge core_clk);

    // prefill 64KB region (0x200000..0x20FFFF, 2048 x 32B) in 16 bursts of 128 beats
    begin : PREFILL
        integer i, beats; reg to; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o, rr;
        for (i=0; i<16; i=i+1) begin
            axi_write_burst(30'h0020_0000 + i*30'h1000, 8'hcc, 8'd127, 10000 + i*128, 32'hffff_ffff, to, bid_o, bresp_o);
            if (to) begin errors=errors+1; $display("CHECK A11_prefill FAIL timeout at burst %0d", i); end
        end
        for (i=0; i<2048; i=i+1) golden[i] = mkpat(10000 + i);
        $display("NOTE A11 prefill done at %0t ns", $time);
    end

    // constrained random ops: write (random len/id/strb/gap) then read with random rready; golden memory check
    begin : RAND
        integer k, nops, len, widx, ii, beats, mism, rnd, mode;
        reg [7:0] id; reg [31:0] strb; reg [29:0] addr; reg to; reg [7:0] bid_o, rid_o; reg [1:0] bresp_o, rr;
        reg [7:0] idlist [0:15];
        idlist[0]=8'h00; idlist[1]=8'h01; idlist[2]=8'h11; idlist[3]=8'h21;
        idlist[4]=8'h41; idlist[5]=8'h51; idlist[6]=8'h61; idlist[7]=8'h62;
        idlist[8]=8'h71; idlist[9]=8'h7f; idlist[10]=8'h80; idlist[11]=8'haa;
        idlist[12]=8'hff; idlist[13]=8'h01; idlist[14]=8'h11; idlist[15]=8'h33;
        nops = 400; mism = 0;
        for (k=0; k<nops; k=k+1) begin
            rnd = $random;
            len = rnd & 32'h7;
            rnd = $random;
            widx = rnd & 32'h7ff;
            if (widx + len > 2047) widx = 2047 - len;
            rnd = $random;
            id = idlist[rnd & 32'hF];
            rnd = $random;
            mode = rnd & 32'h3;
            case (mode)
              0: strb = 32'hffff_ffff;
              1: strb = 32'h0000_0000;
              2: strb = $random;
              default: strb = $random & $random;
            endcase
            addr = 30'h0020_0000 + widx*32;
            repeat (($random & 32'h3)) @(posedge core_clk);
            axi_write_burst(addr, id, len[7:0], 70000 + k*8, strb, to, bid_o, bresp_o);
            if (to) mism = mism + 1;
            for (ii=0; ii<=len; ii=ii+1)
                golden[widx+ii] = merge_strb(golden[widx+ii], mkpat(70000 + k*8 + ii), strb);
            axi_read_burst_randbp(addr, id, len[7:0], beats, to, rr, rid_o);
            if (to || beats != len+1) mism = mism + 1;
            else for (ii=0; ii<=len; ii=ii+1) if (rd_buf[ii] !== golden[widx+ii]) mism = mism + 1;
        end
        checks = checks + 1;
        if (mism == 0) $display("CHECK A11_constrained_random_%0d_PASS ops(avg_len~3.5, random id/strb/widx/gap + random rready)", nops);
        else begin errors=errors+1; $display("CHECK A11_constrained_random_%0d FAIL mism=%0d", nops, mism); end
    end

    $display("=== RAND_DONE errors=%0d checks=%0d at %0t ns ===", errors, checks, $time);
    $finish;
end

initial begin
    #1500000;
    $display("WATCHDOG_TIMEOUT at %0t", $time);
    $finish;
end
endmodule
