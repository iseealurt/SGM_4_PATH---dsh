// SoC Link Bench — hwsim: memory/clock stand-in for the Pango HMIC_S DDR3 controller IP.
// Module name is `ddr3_std` (same as ipcore/ddr3_std/ddr3_std.v) so soc_top is compiled
// UNMODIFIED; only the file list swaps the encrypted IP RTL for this behavioural model.
//
// v1 (M0a) functionality:
//   - core_clk = ref_clk (125 MHz); locks / ddr_init_done rise after a short modelled delay;
//   - AXI4 slave = verilog-axi `axi_ram` (in-order, OKAY) mapped to a 16 MiB window
//     (addr[23:0]; SoC uses < 14 MiB), 256-bit data / 32-bit WSTRB / 8-bit ID;
//   - memory/DRAM pins and debug outputs are tied off (no PHY modelled).
// Latency distribution control (Gate E / M0b) will be layered on top in a later step.
// NOTE: NOT equivalent to the real DDR3 IP until Gate E (MEM_EQUIVALENCE.md) is passed.
`timescale 1ns/1ps

module ddr3_std #(
    parameter MEM_ROW_WIDTH    = 15,
    parameter MEM_COLUMN_WIDTH = 10,
    parameter MEM_BANK_WIDTH   = 3,
    parameter MEM_DQ_WIDTH     = 32,
    parameter MEM_DM_WIDTH     = 4,
    parameter MEM_DQS_WIDTH    = 4,
    parameter CTRL_ADDR_WIDTH  = MEM_ROW_WIDTH + MEM_COLUMN_WIDTH + MEM_BANK_WIDTH,
    parameter AXI_ADDR_SHIFT   = 2,
    parameter AXI_ADDR_WIDTH   = CTRL_ADDR_WIDTH + AXI_ADDR_SHIFT,
    parameter AXI_DATA_WIDTH   = 8*MEM_DQ_WIDTH,
    parameter DEVICE_ID        = 0
)(
    input  wire                        ref_clk,
    input  wire                        resetn,
    output wire                        core_clk,
    output wire                        pll_lock,
    output wire                        phy_pll_lock,
    output wire                        gpll_lock,
    output wire                        rst_gpll_lock,
    output wire                        ddrphy_cpd_lock,
    output wire                        ddr_init_done,

    input  wire [AXI_ADDR_WIDTH-1:0]   axi_awaddr,
    input  wire [7:0]                  axi_awid,
    input  wire [7:0]                  axi_awlen,
    input  wire [2:0]                  axi_awsize,
    input  wire [1:0]                  axi_awburst,
    output wire                        axi_awready,
    input  wire                        axi_awvalid,

    input  wire [AXI_DATA_WIDTH-1:0]   axi_wdata,
    input  wire [AXI_DATA_WIDTH/8-1:0] axi_wstrb,
    input  wire                        axi_wlast,
    input  wire                        axi_wvalid,
    output wire                        axi_wready,

    input  wire                        axi_bready,
    output wire [7:0]                  axi_bid,
    output wire [1:0]                  axi_bresp,
    output wire                        axi_bvalid,

    input  wire [AXI_ADDR_WIDTH-1:0]   axi_araddr,
    input  wire [7:0]                  axi_arid,
    input  wire [7:0]                  axi_arlen,
    input  wire [2:0]                  axi_arsize,
    input  wire [1:0]                  axi_arburst,
    input  wire                        axi_arvalid,
    output wire                        axi_arready,
    input  wire                        axi_rready,
    output wire [AXI_DATA_WIDTH-1:0]   axi_rdata,
    output wire                        axi_rvalid,
    output wire                        axi_rlast,
    output wire [7:0]                  axi_rid,
    output wire [1:0]                  axi_rresp,

    input  wire                        apb_clk,
    input  wire                        apb_rst_n,
    input  wire                        apb_sel,
    input  wire                        apb_enable,
    input  wire [7:0]                  apb_addr,
    input  wire                        apb_write,
    output wire                        apb_ready,
    input  wire [15:0]                 apb_wdata,
    output wire [15:0]                 apb_rdata,

    output wire                        mem_cs_n,
    output wire                        mem_rst_n,
    output wire                        mem_ck,
    output wire                        mem_ck_n,
    output wire                        mem_cke,
    output wire                        mem_ras_n,
    output wire                        mem_cas_n,
    output wire                        mem_we_n,
    output wire                        mem_odt,
    output wire [MEM_ROW_WIDTH-1:0]    mem_a,
    output wire [MEM_BANK_WIDTH-1:0]   mem_ba,
    inout  wire [MEM_DQS_WIDTH-1:0]    mem_dqs,
    inout  wire [MEM_DQS_WIDTH-1:0]    mem_dqs_n,
    inout  wire [MEM_DQ_WIDTH-1:0]     mem_dq,
    output wire [MEM_DM_WIDTH-1:0]     mem_dm,

    input  wire                        dbg_gate_start,
    input  wire                        dbg_cpd_start,
    input  wire                        dbg_ddrphy_rst_n,
    input  wire                        dbg_gpll_scan_rst,
    input  wire                        samp_position_dyn_adj,
    input  wire [8*MEM_DQS_WIDTH-1:0]  init_samp_position_even,
    input  wire                        wrcal_position_dyn_adj,
    input  wire [8*MEM_DQS_WIDTH-1:0]  init_wrcal_position,
    input  wire                        force_read_clk_ctrl,
    input  wire [4*MEM_DQS_WIDTH-1:0]  init_slip_step,
    input  wire [3*MEM_DQS_WIDTH-1:0]  init_read_clk_ctrl,

    output wire [33:0]                 debug_calib_ctrl,
    output wire [4*MEM_DQS_WIDTH+16:0] dbg_slice_status,
    output wire [24*MEM_DQS_WIDTH-1:0] dbg_slice_state,
    output wire [75*MEM_DQS_WIDTH-1:0] debug_data,
    output wire [1:0]                  dbg_dll_upd_state,
    output wire [8:0]                  debug_gpll_dps_phase,
    output wire [2:0]                  dbg_rst_dps_state,
    output wire [5:0]                  dbg_tran_err_rst_cnt,
    output wire                        dbg_ddrphy_init_fail,
    input  wire                        debug_cpd_offset_adj,
    input  wire                        debug_cpd_offset_dir,
    input  wire [9:0]                  debug_cpd_offset,
    output wire [9:0]                  debug_dps_cnt_dir0,
    output wire [9:0]                  debug_dps_cnt_dir1,
    input  wire                        ck_dly_en,
    input  wire [7:0]                  init_ck_dly_step,
    output wire [7:0]                  ck_dly_set_bin,
    output wire [8*8*MEM_DQS_WIDTH-1:0] dq_idly_bin,
    output wire [8*8*MEM_DQS_WIDTH-1:0] dq_odly_bin,
    output wire                        align_error,
    output wire [3:0]                  debug_rst_state,
    output wire [3:0]                  debug_cpd_state
);
    // ------------------------------------------------------------------
    // clock / init / locks
    // ------------------------------------------------------------------
    assign core_clk = ref_clk;

    localparam int unsigned INIT_CYCLES = 64;
    logic [15:0] init_cnt;
    logic        init_done_r;

    always_ff @(posedge ref_clk or negedge resetn) begin
        if (!resetn) begin
            init_cnt    <= 16'd0;
            init_done_r <= 1'b0;
        end else if (!init_done_r) begin
            if (init_cnt >= INIT_CYCLES-1) init_done_r <= 1'b1;
            else init_cnt <= init_cnt + 16'd1;
        end
    end

    assign ddr_init_done   = init_done_r;
    assign pll_lock        = init_done_r;
    assign phy_pll_lock    = init_done_r;
    assign gpll_lock       = init_done_r;
    assign rst_gpll_lock   = init_done_r;
    assign ddrphy_cpd_lock = init_done_r;

    // ------------------------------------------------------------------
    // AXI4 slave -> verilog-axi axi_ram (16 MiB window: addr[23:0])
    // ------------------------------------------------------------------
    localparam int unsigned RAM_AW = 24;
    wire [AXI_ADDR_WIDTH-1:0] awaddr_w = {{(AXI_ADDR_WIDTH-24){1'b0}}, axi_awaddr[23:0]};
    wire [AXI_ADDR_WIDTH-1:0] araddr_w = {{(AXI_ADDR_WIDTH-24){1'b0}}, axi_araddr[23:0]};

    // ------------------------------------------------------------------
    // latency profile (Gate E / M0b): per read/write burst-length tables.
    // lat_profile_v1.hex layout: see mem_equiv/make_lat_profile.py
    //   0..31 rd len0, 32..63 rd len7, 64..95 rd len15, 96..111 rd len255,
    //   128..159 wr len0, 160..191 wr len7, 192..223 wr len15, 224..239 wr len255
    // ------------------------------------------------------------------
    reg [31:0] lat_tbl [0:255];
    integer    lat_i;
    string     lat_file;
    initial begin
        for (lat_i = 0; lat_i < 256; lat_i = lat_i + 1) lat_tbl[lat_i] = 32'd13;
        if ($value$plusargs("MEM_LAT_HEX=%s", lat_file))
            $readmemh(lat_file, lat_tbl);
    end

    function automatic [31:0] lat_rd_sample(input [7:0] len, input [7:0] idx);
        begin
            case (len)
                8'd0:    lat_rd_sample = lat_tbl[0   + {27'd0, idx[4:0]}];
                8'd7:    lat_rd_sample = lat_tbl[32  + {27'd0, idx[4:0]}];
                8'd15:   lat_rd_sample = lat_tbl[64  + {27'd0, idx[4:0]}];
                8'd255:  lat_rd_sample = lat_tbl[96  + {27'd0, idx[3:0]}];
                default: lat_rd_sample = 32'd37;
            endcase
        end
    endfunction

    function automatic [31:0] lat_wr_sample(input [7:0] len, input [7:0] idx);
        begin
            case (len)
                8'd0:    lat_wr_sample = lat_tbl[128 + {27'd0, idx[4:0]}];
                8'd7:    lat_wr_sample = lat_tbl[160 + {27'd0, idx[4:0]}];
                8'd15:   lat_wr_sample = lat_tbl[192 + {27'd0, idx[4:0]}];
                8'd255:  lat_wr_sample = lat_tbl[224 + {27'd0, idx[3:0]}];
                default: lat_wr_sample = 32'd13;
            endcase
        end
    endfunction

    wire        ram_bvalid, ram_rvalid, ram_rlast;
    wire [7:0]  ram_bid, ram_rid;
    wire [1:0]  ram_bresp, ram_rresp;
    wire [255:0] ram_rdata;
    wire        ram_bready, ram_rready;

    reg  [7:0]  lat_rd_ctr, lat_wr_ctr, lat_wr_len;
    reg  [31:0] lat_rd_cnt, lat_wr_cnt;
    reg         lat_rd_wait, lat_rd_pass, lat_wr_wait, lat_b_pass;

    assign ram_rready = lat_rd_pass ? axi_rready : 1'b0;
    assign axi_rvalid = lat_rd_pass ? ram_rvalid : 1'b0;
    assign axi_rdata  = ram_rdata;
    assign axi_rlast  = ram_rlast;
    assign axi_rid    = ram_rid;
    assign axi_rresp  = ram_rresp;

    assign ram_bready = lat_b_pass ? axi_bready : 1'b0;
    assign axi_bvalid = lat_b_pass ? ram_bvalid : 1'b0;
    assign axi_bid    = ram_bid;
    assign axi_bresp  = ram_bresp;

    always_ff @(posedge ref_clk or negedge resetn) begin
        if (!resetn) begin
            lat_rd_ctr <= 8'd0; lat_rd_cnt <= 32'd0; lat_rd_wait <= 1'b0; lat_rd_pass <= 1'b0;
            lat_wr_ctr <= 8'd0; lat_wr_cnt <= 32'd0; lat_wr_wait <= 1'b0; lat_b_pass <= 1'b0;
            lat_wr_len <= 8'd0;
        end else if (!init_done_r) begin
            lat_rd_ctr <= 8'd0; lat_rd_cnt <= 32'd0; lat_rd_wait <= 1'b0; lat_rd_pass <= 1'b0;
            lat_wr_ctr <= 8'd0; lat_wr_cnt <= 32'd0; lat_wr_wait <= 1'b0; lat_b_pass <= 1'b0;
            lat_wr_len <= 8'd0;
        end else begin
            // ---- read: delay between AR handshake and first R beat ----
            if (axi_arvalid && axi_arready) begin
                lat_rd_cnt  <= lat_rd_sample(axi_arlen, lat_rd_ctr) - 32'd1;
                lat_rd_ctr  <= lat_rd_ctr + 8'd1;
                lat_rd_wait <= 1'b1;
                lat_rd_pass <= 1'b0;
            end else if (lat_rd_wait) begin
                if (lat_rd_cnt <= 32'd1) begin
                    lat_rd_wait <= 1'b0;
                    lat_rd_pass <= 1'b1;
                end else begin
                    lat_rd_cnt <= lat_rd_cnt - 32'd1;
                end
            end else if (lat_rd_pass && axi_rvalid && axi_rready && axi_rlast) begin
                lat_rd_pass <= 1'b0;
            end
            // ---- write: delay between last W handshake and B response ----
            if (axi_awvalid && axi_awready) lat_wr_len <= axi_awlen;
            if (axi_wvalid && axi_wready && axi_wlast) begin
                lat_wr_cnt  <= lat_wr_sample(lat_wr_len, lat_wr_ctr) - 32'd1;
                lat_wr_ctr  <= lat_wr_ctr + 8'd1;
                lat_wr_wait <= 1'b1;
                lat_b_pass  <= 1'b0;
            end else if (lat_wr_wait) begin
                if (lat_wr_cnt <= 32'd1) begin
                    lat_wr_wait <= 1'b0;
                    lat_b_pass <= 1'b1;
                end else begin
                    lat_wr_cnt <= lat_wr_cnt - 32'd1;
                end
            end else if (lat_b_pass && axi_bvalid && axi_bready) begin
                lat_b_pass <= 1'b0;
            end
        end
    end

    axi_ram #(
        .DATA_WIDTH       (AXI_DATA_WIDTH),
        .ADDR_WIDTH       (RAM_AW),
        .STRB_WIDTH       (AXI_DATA_WIDTH/8),
        .ID_WIDTH         (8),
        .PIPELINE_OUTPUT  (1)
    ) u_ram (
        .clk             (ref_clk),
        .rst             (!resetn || !init_done_r),
        .s_axi_awid      (axi_awid),
        .s_axi_awaddr    (awaddr_w[RAM_AW-1:0]),
        .s_axi_awlen     (axi_awlen),
        .s_axi_awsize    (axi_awsize),
        .s_axi_awburst   (axi_awburst),
        .s_axi_awlock    (1'b0),
        .s_axi_awcache   (4'b0),
        .s_axi_awprot    (3'b0),
        .s_axi_awvalid   (axi_awvalid),
        .s_axi_awready   (axi_awready),
        .s_axi_wdata     (axi_wdata),
        .s_axi_wstrb     (axi_wstrb),
        .s_axi_wlast     (axi_wlast),
        .s_axi_wvalid    (axi_wvalid),
        .s_axi_wready    (axi_wready),
        .s_axi_bid       (ram_bid),
        .s_axi_bresp     (ram_bresp),
        .s_axi_bvalid    (ram_bvalid),
        .s_axi_bready    (ram_bready),
        .s_axi_arid      (axi_arid),
        .s_axi_araddr    (araddr_w[RAM_AW-1:0]),
        .s_axi_arlen     (axi_arlen),
        .s_axi_arsize    (axi_arsize),
        .s_axi_arburst   (axi_arburst),
        .s_axi_arlock    (1'b0),
        .s_axi_arcache   (4'b0),
        .s_axi_arprot    (3'b0),
        .s_axi_arvalid   (axi_arvalid),
        .s_axi_arready   (axi_arready),
        .s_axi_rid       (ram_rid),
        .s_axi_rdata     (ram_rdata),
        .s_axi_rresp     (ram_rresp),
        .s_axi_rlast     (ram_rlast),
        .s_axi_rvalid    (ram_rvalid),
        .s_axi_rready    (ram_rready)
    );

    // ------------------------------------------------------------------
    // tie-offs: APB, DRAM pins, debug
    // ------------------------------------------------------------------
    assign apb_ready = 1'b0;
    assign apb_rdata = 16'd0;

    assign mem_cs_n  = 1'b1;
    assign mem_rst_n = 1'b1;
    assign mem_ck    = 1'b0;
    assign mem_ck_n  = 1'b1;
    assign mem_cke   = 1'b0;
    assign mem_ras_n = 1'b1;
    assign mem_cas_n = 1'b1;
    assign mem_we_n  = 1'b1;
    assign mem_odt   = 1'b0;
    assign mem_a     = '0;
    assign mem_ba    = '0;
    assign mem_dm    = '0;
    assign mem_dqs   = 'z;
    assign mem_dqs_n = 'z;
    assign mem_dq    = 'z;

    assign debug_calib_ctrl      = '0;
    assign dbg_slice_status      = '0;
    assign dbg_slice_state       = '0;
    assign debug_data            = '0;
    assign dbg_dll_upd_state     = '0;
    assign debug_gpll_dps_phase  = '0;
    assign dbg_rst_dps_state     = '0;
    assign dbg_tran_err_rst_cnt  = '0;
    assign dbg_ddrphy_init_fail  = 1'b0;
    assign debug_dps_cnt_dir0    = '0;
    assign debug_dps_cnt_dir1    = '0;
    assign ck_dly_set_bin        = '0;
    assign dq_idly_bin           = '0;
    assign dq_odly_bin           = '0;
    assign align_error           = 1'b0;
    assign debug_rst_state       = '0;
    assign debug_cpd_state       = '0;
endmodule
