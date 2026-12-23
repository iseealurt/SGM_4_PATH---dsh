//////////////////////////////////////////////////////////////////////////////
// A6-formal: FORMAL ABSTRACTION STUB of the Pango DDR3 PHY top
// `ddr3_std_ddrphy_top`.
//
// The real ddr3_std_ddrphy_top.v is plaintext, but every sub-block it
// instantiates is IEEE-1735 encrypted (.vp) and it also instantiates missing
// Pango vendor primitives (GTP_GPLL, GTP_CLKBUFG, ...).  For the wrapper-level
// connectivity proof we therefore replace the whole PHY top by this stub.
//
// THIS IS NOT THE IP AND CONTAINS NO IP LOGIC.
// Every output (and the tristate DQ/DQS pads, driven here as free variables) is
// an unconstrained (* anyseq *) value; inputs are ignored.  Port names,
// directions and widths follow the plaintext ddr3_std_ddrphy_top.v header
// (CS_N_EN defined, see ipcore/ddr3_std/define.vh).
//////////////////////////////////////////////////////////////////////////////
module ddr3_std_ddrphy_top #(
  parameter         MEM_TYPE          = "DDR3",
  parameter [7:0]   TMRD              = 1,
  parameter [7:0]   TMOD              = 3,
  parameter [7:0]   TXPR              = 39,
  parameter [7:0]   TRP               = 2,
  parameter [7:0]   TRFC              = 38,
  parameter [7:0]   TRCD              = 2,
  parameter         MEM_ROW_WIDTH     = 15,
  parameter         TOTAL_ADDR_WIDTH  = 15,
  parameter         MEM_BANK_WIDTH    = 3,
  parameter         MEM_DQ_WIDTH      = 32,
  parameter         MEM_DM_WIDTH      = 4,
  parameter         DEVICE_ID         = 0,
  parameter         MEM_DQS_WIDTH     = 4
)(
  input  wire                              ref_clk,
  input  wire                              ddr_rstn,
  output wire                              pll_lock,
  output wire                              phy_pll_lock,
  output wire                              gpll_lock,
  output wire                              rst_gpll_lock,
  output wire                              ddrphy_cpd_lock,
  output wire                              ddrphy_sysclk,

  // DFI
  input  wire [4*TOTAL_ADDR_WIDTH-1:0]     dfi_address,
  input  wire [4*MEM_BANK_WIDTH-1:0]       dfi_bank,
  input  wire [3:0]                        dfi_cs_n,
  input  wire [3:0]                        dfi_cas_n,
  input  wire [3:0]                        dfi_ras_n,
  input  wire [3:0]                        dfi_we_n,
  input  wire [3:0]                        dfi_cke,
  input  wire [3:0]                        dfi_odt,
  input  wire [3:0]                        dfi_wrdata_en,
  input  wire [8*MEM_DQ_WIDTH-1:0]         dfi_wrdata,
  input  wire [8*MEM_DM_WIDTH-1:0]         dfi_wrdata_mask,
  output wire [8*MEM_DQ_WIDTH-1:0]         dfi_rddata,
  output wire                              dfi_rddata_valid,
  input  wire                              dfi_reset_n,
  output wire                              dfi_phyupd_req,
  input  wire                              dfi_phyupd_ack,
  output wire                              dfi_init_complete,
  output wire                              dfi_error,

  // DRAM pins
  output wire                              mem_cs_n,
  output wire                              mem_rst_n,
  output wire                              mem_ck,
  output wire                              mem_ck_n,
  output wire                              mem_cke,
  output wire                              mem_ras_n,
  output wire                              mem_cas_n,
  output wire                              mem_we_n,
  output wire                              mem_odt,
  output wire [TOTAL_ADDR_WIDTH-1:0]       mem_a,
  output wire [MEM_BANK_WIDTH-1:0]         mem_ba,
  inout  wire [MEM_DQS_WIDTH-1:0]          mem_dqs,
  inout  wire [MEM_DQS_WIDTH-1:0]          mem_dqs_n,
  inout  wire [MEM_DQ_WIDTH-1:0]           mem_dq,
  output wire [MEM_DM_WIDTH-1:0]           mem_dm,

  // debug / calibration
  input  wire                              dbg_gate_start,
  input  wire                              dbg_cpd_start,
  input  wire                              dbg_ddrphy_rst_n,
  input  wire                              dbg_gpll_scan_rst,
  input  wire                              force_samp_position,
  input  wire                              samp_position_dyn_adj,
  input  wire [8*MEM_DQS_WIDTH-1:0]        init_samp_position_even,
  input  wire                              wrlvl_en,
  input  wire [8*MEM_DQS_WIDTH-1:0]        init_wrlvl_step,
  input  wire                              ck_dly_en,
  input  wire [7:0]                        init_ck_dly_step,
  input  wire                              wrcal_position_dyn_adj,
  input  wire [8*MEM_DQS_WIDTH-1:0]        init_wrcal_position,
  input  wire                              force_read_clk_ctrl,
  input  wire [3*MEM_DQS_WIDTH-1:0]        init_read_clk_ctrl,
  input  wire [4*MEM_DQS_WIDTH-1:0]        init_slip_step,
  output wire [33:0]                       debug_calib_ctrl,
  output wire [4*MEM_DQS_WIDTH + 16:0]     dbg_slice_status,
  output wire [24*MEM_DQS_WIDTH -1:0]      dbg_slice_state,
  output wire [75*MEM_DQS_WIDTH -1:0]      debug_data,
  output wire [1:0]                        dbg_dll_upd_state,
  output wire [8:0]                        debug_gpll_dps_phase,
  output wire [2:0]                        dbg_rst_dps_state,
  output wire [5:0]                        dbg_tran_err_rst_cnt,
  output wire                              dbg_ddrphy_init_fail,
  input  wire                              debug_cpd_offset_adj,
  input  wire                              debug_cpd_offset_dir,
  input  wire [9:0]                        debug_cpd_offset,
  output wire [9:0]                        debug_dps_cnt_dir0,
  output wire [9:0]                        debug_dps_cnt_dir1,
  output wire [7:0]                        ck_dly_set_bin,
  output wire [8*8*MEM_DQS_WIDTH-1:0]      dq_idly_bin,
  output wire [8*8*MEM_DQS_WIDTH-1:0]      dq_odly_bin,
  output wire                              ck_step_ov_warning,
  output wire [MEM_DQS_WIDTH-1:0]          wl_step_ov_warning,
  output wire [7:0]                        rstclk_phase_adj_cnt,
  output wire [3:0]                        debug_check_out_sync_point_state,
  output wire                              align_error,
  output wire [3:0]                        debug_rst_state,
  output wire [3:0]                        debug_cpd_state
);

  // Unconstrained free values for every output pin (blackbox semantics).
  (* anyseq *) wire        f_pll_lock, f_phy_pll_lock, f_gpll_lock, f_rst_gpll_lock,
                           f_ddrphy_cpd_lock, f_ddrphy_sysclk;
  (* anyseq *) wire [8*MEM_DQ_WIDTH-1:0] f_dfi_rddata;
  (* anyseq *) wire        f_dfi_rddata_valid, f_dfi_phyupd_req, f_dfi_init_complete, f_dfi_error;
  (* anyseq *) wire        f_mem_cs_n, f_mem_rst_n, f_mem_ck, f_mem_ck_n, f_mem_cke,
                           f_mem_ras_n, f_mem_cas_n, f_mem_we_n, f_mem_odt;
  (* anyseq *) wire [TOTAL_ADDR_WIDTH-1:0] f_mem_a;
  (* anyseq *) wire [MEM_BANK_WIDTH-1:0]   f_mem_ba;
  (* anyseq *) wire [MEM_DQS_WIDTH-1:0]    f_mem_dqs, f_mem_dqs_n;
  (* anyseq *) wire [MEM_DQ_WIDTH-1:0]     f_mem_dq;
  (* anyseq *) wire [MEM_DM_WIDTH-1:0]     f_mem_dm;
  (* anyseq *) wire [33:0]                 f_debug_calib_ctrl;
  (* anyseq *) wire [4*MEM_DQS_WIDTH+16:0] f_dbg_slice_status;
  (* anyseq *) wire [24*MEM_DQS_WIDTH-1:0] f_dbg_slice_state;
  (* anyseq *) wire [75*MEM_DQS_WIDTH-1:0] f_debug_data;
  (* anyseq *) wire [1:0]                  f_dbg_dll_upd_state;
  (* anyseq *) wire [8:0]                  f_debug_gpll_dps_phase;
  (* anyseq *) wire [2:0]                  f_dbg_rst_dps_state;
  (* anyseq *) wire [5:0]                  f_dbg_tran_err_rst_cnt;
  (* anyseq *) wire                        f_dbg_ddrphy_init_fail;
  (* anyseq *) wire [9:0]                  f_debug_dps_cnt_dir0, f_debug_dps_cnt_dir1;
  (* anyseq *) wire [7:0]                  f_ck_dly_set_bin;
  (* anyseq *) wire [8*8*MEM_DQS_WIDTH-1:0] f_dq_idly_bin, f_dq_odly_bin;
  (* anyseq *) wire                        f_ck_step_ov_warning;
  (* anyseq *) wire [MEM_DQS_WIDTH-1:0]    f_wl_step_ov_warning;
  (* anyseq *) wire [7:0]                  f_rstclk_phase_adj_cnt;
  (* anyseq *) wire [3:0]                  f_debug_check_out_sync_point_state;
  (* anyseq *) wire                        f_align_error;
  (* anyseq *) wire [3:0]                  f_debug_rst_state, f_debug_cpd_state;

  assign pll_lock          = f_pll_lock;
  assign phy_pll_lock      = f_phy_pll_lock;
  assign gpll_lock         = f_gpll_lock;
  assign rst_gpll_lock     = f_rst_gpll_lock;
  assign ddrphy_cpd_lock   = f_ddrphy_cpd_lock;
  assign ddrphy_sysclk     = f_ddrphy_sysclk;
  assign dfi_rddata        = f_dfi_rddata;
  assign dfi_rddata_valid  = f_dfi_rddata_valid;
  assign dfi_phyupd_req    = f_dfi_phyupd_req;
  assign dfi_init_complete = f_dfi_init_complete;
  assign dfi_error         = f_dfi_error;
  assign mem_cs_n          = f_mem_cs_n;
  assign mem_rst_n         = f_mem_rst_n;
  assign mem_ck            = f_mem_ck;
  assign mem_ck_n          = f_mem_ck_n;
  assign mem_cke           = f_mem_cke;
  assign mem_ras_n         = f_mem_ras_n;
  assign mem_cas_n         = f_mem_cas_n;
  assign mem_we_n          = f_mem_we_n;
  assign mem_odt           = f_mem_odt;
  assign mem_a             = f_mem_a;
  assign mem_ba            = f_mem_ba;
  assign mem_dqs           = f_mem_dqs;
  assign mem_dqs_n         = f_mem_dqs_n;
  assign mem_dq            = f_mem_dq;
  assign mem_dm            = f_mem_dm;
  assign debug_calib_ctrl  = f_debug_calib_ctrl;
  assign dbg_slice_status  = f_dbg_slice_status;
  assign dbg_slice_state   = f_dbg_slice_state;
  assign debug_data        = f_debug_data;
  assign dbg_dll_upd_state = f_dbg_dll_upd_state;
  assign debug_gpll_dps_phase = f_debug_gpll_dps_phase;
  assign dbg_rst_dps_state = f_dbg_rst_dps_state;
  assign dbg_tran_err_rst_cnt = f_dbg_tran_err_rst_cnt;
  assign dbg_ddrphy_init_fail = f_dbg_ddrphy_init_fail;
  assign debug_dps_cnt_dir0 = f_debug_dps_cnt_dir0;
  assign debug_dps_cnt_dir1 = f_debug_dps_cnt_dir1;
  assign ck_dly_set_bin    = f_ck_dly_set_bin;
  assign dq_idly_bin       = f_dq_idly_bin;
  assign dq_odly_bin       = f_dq_odly_bin;
  assign ck_step_ov_warning = f_ck_step_ov_warning;
  assign wl_step_ov_warning = f_wl_step_ov_warning;
  assign rstclk_phase_adj_cnt = f_rstclk_phase_adj_cnt;
  assign debug_check_out_sync_point_state = f_debug_check_out_sync_point_state;
  assign align_error       = f_align_error;
  assign debug_rst_state   = f_debug_rst_state;
  assign debug_cpd_state   = f_debug_cpd_state;

endmodule
