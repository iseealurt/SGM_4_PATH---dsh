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

// ---------------- helpers ----------------
integer errors;
integer checks;
reg [255:0] rd_buf [0:63];
reg [255:0] exp_buf [0:63];

task automatic init_axi;
begin
    awaddr=0; awid=0; awlen=0; awsize=3'd5; awburst=2'b01; awvalid=0;
    wdata=0; wstrb=32'hffffffff; wlast=0; wvalid=0;
    bready=0;
    araddr=0; arid=0; arlen=0; arsize=3'd5; arburst=2'b01; arvalid=0;
    rready=0;
end
endtask

// write burst: len beats; data[beat] = base ^ (beat pattern)
task automatic axi_write_burst(
    input [29:0] addr, input [7:0] id, input [7:0] len,
    input [255:0] base_data, input [255:0] beat_xor, input [31:0] strb,
    output reg timed_out
);
integer i;
integer guard;
reg aw_done, w_done;
begin
    timed_out = 0;
    i = 0;
    @(posedge core_clk);
    awaddr <= addr; awid <= id; awlen <= len; awsize <= 3'd5; awburst <= 2'b01; awvalid <= 1'b1;
    wdata <= base_data; wstrb <= strb; wlast <= (len==0); wvalid <= 1'b1;
    bready <= 1'b1;
    aw_done = 0; w_done = 0;
    guard = 0;
    while ((!aw_done || !w_done) && guard < 20000) begin
        @(posedge core_clk);
        guard = guard + 1;
        if (awvalid && awready) begin
            aw_done = 1;
            awvalid <= 1'b0;
        end
        if (wvalid && wready) begin
            if (i == len || (i == 0 && len == 0)) begin
                w_done = 1;
                wvalid <= 1'b0;
                wlast <= 1'b0;
            end else begin
                i = i + 1;
                wdata <= base_data ^ (beat_xor * i);
                wlast <= (i == len);
            end
        end
    end
    if (guard >= 20000) begin
        timed_out = 1;
        $display("%t AXI_WR_TIMEOUT addr=%h len=%0d aw_done=%0d w_done=%0d", $time, addr, len, aw_done, w_done);
        disable axi_write_burst;
    end
    // wait for bvalid
    guard = 0;
    while (!(bvalid && bready) && guard < 20000) begin
        @(posedge core_clk);
        guard = guard + 1;
    end
    if (guard >= 20000) begin
        timed_out = 1;
        $display("%t AXI_B_TIMEOUT addr=%h", $time, addr);
    end else begin
        $display("%t AXI_WR_DONE addr=%h len=%0d bid=%h bresp=%h", $time, addr, len, bid, bresp);
    end
    bready <= 1'b0;
end
endtask

task automatic axi_read_burst(
    input [29:0] addr, input [7:0] id, input [7:0] len,
    output integer beats,
    output reg timed_out
);
integer guard;
begin
    timed_out = 0;
    beats = 0;
    @(posedge core_clk);
    araddr <= addr; arid <= id; arlen <= len; arsize <= 3'd5; arburst <= 2'b01; arvalid <= 1'b1;
    rready <= 1'b1;
    guard = 0;
    while (!(arvalid && arready) && guard < 20000) begin
        @(posedge core_clk);
        guard = guard + 1;
    end
    if (guard >= 20000) begin
        timed_out = 1;
        $display("%t AXI_AR_TIMEOUT addr=%h", $time, addr);
    end
    arvalid <= 1'b0;
    guard = 0;
    while (beats <= len && guard < 40000) begin
        @(posedge core_clk);
        guard = guard + 1;
        if (rvalid) begin
            rd_buf[beats] = rdata;
            if (rready !== 1'b1) $display("%t AXIR_UNEXPECTED rvalid with rready=%b", $time, rready);
            beats = beats + 1;
            if (rresp !== 2'b00 || rid !== id) begin
                $display("%t AXI_RD_META id=%h rid=%h resp=%h beat=%0d", $time, id, rid, rresp, beats-1);
            end
            if (beats > len && rlast !== 1'b1) $display("%t AXI_RD_LAST_MISSING beat=%0d rlast=%b", $time, beats-1, rlast);
            if (beats <= len && rlast === 1'b1) $display("%t AXI_RD_EARLY_LAST beat=%0d", $time, beats-1);
        end
    end
    if (guard >= 40000) begin
        timed_out = 1;
        $display("%t AXI_R_TIMEOUT addr=%h got_beats=%0d len=%0d", $time, addr, beats, len);
    end
    rready <= 1'b0;
    $display("%t AXI_RD_DONE addr=%h len=%0d beats=%0d rlast=%b", $time, addr, len, beats, rlast);
end
endtask

// ---------------- main ----------------
initial begin
    init_axi();
    errors = 0;
    checks = 0;
    wait (ddr_init_done_w === 1'b1);
    $display("INIT_DONE at %t ns", $time);
    repeat (20) @(posedge core_clk);
    $display("INIT_DONE +20clks at %t ns", $time);

    // T1: single beat write/read
    begin : T1
        reg to; integer beat_i;
        axi_write_burst(30'h0000_0040, 8'h11, 8'd0, 256'h0123_4567_89ab_cdef_fedc_ba98_7654_3210_0011_2233_4455_6677_8899_aabb_ccdd_eeff, 256'd0, 32'hffff_ffff, to);
        axi_read_burst(30'h0000_0040, 8'h11, 8'd0, beat_i, to);
        if (beat_i == 1 && rd_buf[0] === 256'h0123_4567_89ab_cdef_fedc_ba98_7654_3210_0011_2233_4455_6677_8899_aabb_ccdd_eeff) begin
            checks = checks + 1;
            $display("CHECK T1_single_wr_rd PASS");
        end else begin
            errors = errors + 1;
            $display("CHECK T1_single_wr_rd FAIL beats=%0d rdata=%h", beat_i, rd_buf[0]);
        end
    end

    $display("=== SIM_DONE errors=%0d checks=%0d at %t ===", errors, checks, $time);
    $finish;
end

// watchdog
initial begin
    #4000000;
    $display("WATCHDOG_TIMEOUT at %t", $time);
    $finish;
end
endmodule
