// =============================================================================
// tb_ddr3_top.sv -- P2 DDR3 controller IP (HMIC_S v1.16a / ddr3_std) cocotb TB top
// -----------------------------------------------------------------------------
// STATUS: SCAFFOLD ONLY. S0 = NO-GO on this machine (88/92 IP sources are
// IEEE-1735 encrypted .vp and no licensed/decrypting simulator is available).
// This file has NEVER been elaborated with the real IP (see reports/p2_s0/
// S0_FEASIBILITY.md). It is written for a future authorised simulator / a
// decrypted copy of the same vendor IP, config unchanged.
//
// Contents
//   * ddr3_std               -- HMIC_S v1.16a controller+PHY, same parameters and
//                               tie-offs as hw/soc/rtl/soc_top.sv (I_ips_ddr_top).
//   * 2 x Micron ddr3 x16    -- hw/soc/sim/ddr3_model/ddr3.v (modified copy of the
//                               vendor example model; see ddr3_model/README.md),
//                               compile with -Dden4096Mb -Dx16 (+ -Dsg187E as in
//                               the vendor sim_file_list.f).
//                               Device 0 = mem_dq[15:0]/dqs[1:0]/dm[1:0],
//                               Device 1 = mem_dq[31:16]/dqs[3:2]/dm[3:2].
//   * `define names required by ddr3_std.v are taken from ipcore/ddr3_std/define.vh
//     (AXI_STANDARD_EN, CONTROLLER_PHY_MODE, CS_N_EN, ...). Add ipcore/ddr3_std
//     to the include path so `include "./define.vh"` resolves.
//   * Include path for ddr3.v's `include "../../example_design/bench/mem/
//     ddr3_parameters.vh"`: add ipcore/ddr3_std/rtl/ddrphy as an include dir
//     (rtl/ddrphy/../../example_design/bench/mem/ddr3_parameters.vh exists) or
//     stage ddr3.v + ddr3_parameters.vh in a matching directory tree.
//
// Clocks / reset (driven from cocotb, NOT here)
//   * ref_clk : 125 MHz input, driven by cocotb Clock(dut.ref_clk, 8, "ns").
//   * resetn  : active-low board reset, held low then released by cocotb.
//   * core_clk: OBSERVED output of the IP (do NOT drive it from cocotb).
//   * AXI4 (256-bit data / 32-bit strobe / 30-bit address / 8-bit ID) is sampled
//     by cocotbext-axi on dut.core_clk.
//
// Reference: ipcore/ddr3_std/example_design/bench/ddr3_tb/ddr3_test_top_tb.v
//   (per-device CA skew CA_FIRST_DLY / CA_GROUP_TO_GROUP_DLY and the
//   disable_tdstdh/disable_trfc_max forces until ddr_init_done are copied from
//   the vendor demo; the vendor demo reaches into test_ddr, this wrapper talks
//   directly to ddr3_std).
// =============================================================================
`timescale 1ns/1ps

module tb_ddr3_top #(
    parameter real CA_FIRST_DLY          = 0.15,
    parameter real CA_GROUP_TO_GROUP_DLY = 0.05
) (
    // ---- clock / reset / status ------------------------------------------------
    input  wire         ref_clk,
    input  wire         resetn,
    output wire         core_clk,
    output wire         pll_lock,
    output wire         phy_pll_lock,
    output wire         gpll_lock,
    output wire         rst_gpll_lock,
    output wire         ddrphy_cpd_lock,
    output wire         ddr_init_done,

    // ---- AXI4 slave (names match cocotbext-axi prefix "axi") -------------------
    input  wire [29:0]  axi_awaddr,
    input  wire [7:0]   axi_awid,
    input  wire [7:0]   axi_awlen,
    input  wire [2:0]   axi_awsize,
    input  wire [1:0]   axi_awburst,
    output wire         axi_awready,
    input  wire         axi_awvalid,

    input  wire [255:0] axi_wdata,
    input  wire [31:0]  axi_wstrb,
    input  wire         axi_wlast,
    input  wire         axi_wvalid,
    output wire         axi_wready,

    input  wire         axi_bready,
    output wire [7:0]   axi_bid,
    output wire [1:0]   axi_bresp,
    output wire         axi_bvalid,

    input  wire [29:0]  axi_araddr,
    input  wire [7:0]   axi_arid,
    input  wire [7:0]   axi_arlen,
    input  wire [2:0]   axi_arsize,
    input  wire [1:0]   axi_arburst,
    input  wire         axi_arvalid,
    output wire         axi_arready,

    input  wire         axi_rready,
    output wire [255:0] axi_rdata,
    output wire         axi_rvalid,
    output wire         axi_rlast,
    output wire [7:0]   axi_rid,
    output wire [1:0]   axi_rresp,

    // ---- DDR3 pins (2 x x16 Micron devices = 32-bit data bus) -------------------
    output wire         mem_cs_n,
    output wire         mem_rst_n,
    output wire         mem_ck,
    output wire         mem_ck_n,
    output wire         mem_cke,
    output wire         mem_ras_n,
    output wire         mem_cas_n,
    output wire         mem_we_n,
    output wire         mem_odt,
    output wire [14:0]  mem_a,
    output wire [2:0]   mem_ba,
    inout  wire [3:0]   mem_dqs,
    inout  wire [3:0]   mem_dqs_n,
    inout  wire [31:0]  mem_dq,
    output wire [3:0]   mem_dm
);

    // -------------------------------------------------------------------------
    // DDR3 controller IP (HMIC_S v1.16a ddr3_std), config copied from soc_top.sv
    // -------------------------------------------------------------------------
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
    ) u_dut (
        .ref_clk                   (ref_clk),
        .resetn                    (resetn),
        .core_clk                  (core_clk),
        .pll_lock                  (pll_lock),
        .phy_pll_lock              (phy_pll_lock),
        .gpll_lock                 (gpll_lock),
        .rst_gpll_lock             (rst_gpll_lock),
        .ddrphy_cpd_lock           (ddrphy_cpd_lock),
        .ddr_init_done             (ddr_init_done),

        .axi_awaddr                (axi_awaddr),
        .axi_awid                  (axi_awid),
        .axi_awlen                 (axi_awlen),
        .axi_awsize                (axi_awsize),
        .axi_awburst               (axi_awburst),
        .axi_awready               (axi_awready),
        .axi_awvalid               (axi_awvalid),
        .axi_wdata                 (axi_wdata),
        .axi_wstrb                 (axi_wstrb),
        .axi_wlast                 (axi_wlast),
        .axi_wvalid                (axi_wvalid),
        .axi_wready                (axi_wready),
        .axi_bready                (axi_bready),
        .axi_bid                   (axi_bid),
        .axi_bresp                 (axi_bresp),
        .axi_bvalid                (axi_bvalid),
        .axi_araddr                (axi_araddr),
        .axi_arid                  (axi_arid),
        .axi_arlen                 (axi_arlen),
        .axi_arsize                (axi_arsize),
        .axi_arburst               (axi_arburst),
        .axi_arvalid               (axi_arvalid),
        .axi_arready               (axi_arready),
        .axi_rready                (axi_rready),
        .axi_rdata                 (axi_rdata),
        .axi_rvalid                (axi_rvalid),
        .axi_rlast                 (axi_rlast),
        .axi_rid                   (axi_rid),
        .axi_rresp                 (axi_rresp),

        // APB register interface: inactive as in soc_top.sv (tie-offs identical)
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

        // debug inputs: idle defaults copied from soc_top.sv (passing PDS BIST build)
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
        .debug_cpd_offset_adj      (1'b0),
        .debug_cpd_offset_dir      (1'b0),
        .debug_cpd_offset          (10'd0),
        .ck_dly_en                 (1'b1),
        .init_ck_dly_step          (8'd0),
        // debug outputs intentionally left unconnected
        .debug_calib_ctrl          (),
        .dbg_slice_status          (),
        .dbg_slice_state           (),
        .debug_data                (),
        .dbg_dll_upd_state         (),
        .debug_gpll_dps_phase      (),
        .dbg_rst_dps_state         (),
        .dbg_tran_err_rst_cnt      (),
        .dbg_ddrphy_init_fail      (),
        .debug_dps_cnt_dir0        (),
        .debug_dps_cnt_dir1        (),
        .ck_dly_set_bin            (),
        .dq_idly_bin               (),
        .dq_odly_bin               (),
        .align_error               (),
        .debug_rst_state           (),
        .debug_cpd_state           ()
    );

    // -------------------------------------------------------------------------
    // Board-level CA skew modelled by the vendor example bench:
    // all CA/clock pins delayed by CA_FIRST_DLY; device 1 additionally delayed
    // by CA_GROUP_TO_GROUP_DLY. Data/strobe pins are connected directly.
    // (ddr3_test_top_tb.v lines 19-20, 114-151.)
    // -------------------------------------------------------------------------
    wire        rst_n_d0, ck_d0, ck_n_d0, cke_d0, cs_n_d0, ras_n_d0, cas_n_d0, we_n_d0, odt_d0;
    wire [14:0] addr_d0;
    wire [2:0]  ba_d0;
    wire        rst_n_d1, ck_d1, ck_n_d1, cke_d1, cs_n_d1, ras_n_d1, cas_n_d1, we_n_d1, odt_d1;
    wire [14:0] addr_d1;
    wire [2:0]  ba_d1;

    assign #(CA_FIRST_DLY) rst_n_d0 = mem_rst_n;
    assign #(CA_FIRST_DLY) ck_d0    = mem_ck;
    assign #(CA_FIRST_DLY) ck_n_d0  = mem_ck_n;
    assign #(CA_FIRST_DLY) cke_d0   = mem_cke;
    assign #(CA_FIRST_DLY) cs_n_d0  = mem_cs_n;
    assign #(CA_FIRST_DLY) ras_n_d0 = mem_ras_n;
    assign #(CA_FIRST_DLY) cas_n_d0 = mem_cas_n;
    assign #(CA_FIRST_DLY) we_n_d0  = mem_we_n;
    assign #(CA_FIRST_DLY) odt_d0   = mem_odt;
    assign #(CA_FIRST_DLY) addr_d0  = mem_a;
    assign #(CA_FIRST_DLY) ba_d0    = mem_ba;

    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) rst_n_d1 = mem_rst_n;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) ck_d1    = mem_ck;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) ck_n_d1  = mem_ck_n;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) cke_d1   = mem_cke;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) cs_n_d1  = mem_cs_n;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) ras_n_d1 = mem_ras_n;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) cas_n_d1 = mem_cas_n;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) we_n_d1  = mem_we_n;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) odt_d1   = mem_odt;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) addr_d1  = mem_a;
    assign #(CA_FIRST_DLY + CA_GROUP_TO_GROUP_DLY) ba_d1    = mem_ba;

    // ADDR_BITS for den4096Mb + x16 is 15 (ddr3_parameters.vh), == mem_a width,
    // so no zero extension is needed (vendor tb zero-extends to ADDR_BITS).

    // -------------------------------------------------------------------------
    // 2 x Micron DDR3 x16 models (4Gb, x16 -> -Dden4096Mb -Dx16; vendor
    // sim_file_list.f additionally uses +define+sg187E).
    // -------------------------------------------------------------------------
    ddr3 u_ddr3_lo (
        .rst_n   (rst_n_d0),
        .ck      (ck_d0),
        .ck_n    (ck_n_d0),
        .cke     (cke_d0),
        .cs_n    (cs_n_d0),
        .ras_n   (ras_n_d0),
        .cas_n   (cas_n_d0),
        .we_n    (we_n_d0),
        .dm_tdqs (mem_dm[1:0]),
        .ba      (ba_d0),
        .addr    (addr_d0),
        .dq      (mem_dq[15:0]),
        .dqs     (mem_dqs[1:0]),
        .dqs_n   (mem_dqs_n[1:0]),
        .tdqs_n  (),
        .odt     (odt_d0)
    );

    ddr3 u_ddr3_hi (
        .rst_n   (rst_n_d1),
        .ck      (ck_d1),
        .ck_n    (ck_n_d1),
        .cke     (cke_d1),
        .cs_n    (cs_n_d1),
        .ras_n   (ras_n_d1),
        .cas_n   (cas_n_d1),
        .we_n    (we_n_d1),
        .dm_tdqs (mem_dm[3:2]),
        .ba      (ba_d1),
        .addr    (addr_d1),
        .dq      (mem_dq[31:16]),
        .dqs     (mem_dqs[3:2]),
        .dqs_n   (mem_dqs_n[3:2]),
        .tdqs_n  (),
        .odt     (odt_d1)
    );

    // -------------------------------------------------------------------------
    // Vendor-bench work-around (ddr3_test_top_tb.v lines 133-139): relax the
    // Micron model's tRAS-max and tDSTDH checks during PHY training/init.
    // Verilator has no hierarchical force of model regs, so skip it there and
    // document that the Verilator path would keep those checks enabled.
    // -------------------------------------------------------------------------
`ifndef VERILATOR
    initial begin
        force u_ddr3_lo.disable_tdstdh   = 1'b1;
        force u_ddr3_hi.disable_tdstdh   = 1'b1;
        force u_ddr3_lo.disable_trfc_max = 1'b1;
        force u_ddr3_hi.disable_trfc_max = 1'b1;
        @(posedge ddr_init_done);
        force u_ddr3_lo.disable_tdstdh   = 1'b0;
        force u_ddr3_hi.disable_tdstdh   = 1'b0;
        force u_ddr3_lo.disable_trfc_max = 1'b0;
        force u_ddr3_hi.disable_trfc_max = 1'b0;
    end
`endif

endmodule
