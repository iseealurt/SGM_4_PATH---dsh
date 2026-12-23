//////////////////////////////////////////////////////////////////////////////
// A6-formal: FORMAL ABSTRACTION STUB of the encrypted Pango DDR3 controller
// wrapper `ips2l_mcdq_wrapper_v1_9` (rtl/mcdq/ips2l_mcdq_wrapper_v1_9.vp,
// IEEE-1735 / Synplify pragma protect, not readable by Yosys/iverilog/Verilator).
//
// THIS IS NOT THE IP AND CONTAINS NO IP LOGIC.
// Every output is an unconstrained free variable ((* anyseq *)); inputs are
// ignored.  The port names, directions and widths are taken from the
// instantiation in the plaintext top wrapper ddr3_std.v
// (macros CONTROLLER_PHY_MODE + AXI_STANDARD_EN + CS_N_EN active, AXI_REDUCED_EN
// and PHY_ONLY_MODE inactive -- see ipcore/ddr3_std/define.vh).
//
// Purpose: let Yosys elaborate and flatten the plaintext top wrapper so that
// wrapper-level wire connectivity can be proven with `sat -prove`.  Nothing
// about the internal AXI behaviour of the real encrypted controller is modelled
// or proven.
//////////////////////////////////////////////////////////////////////////////
module ips2l_mcdq_wrapper_v1_9 #(
  parameter MEM_ROW_ADDR_WIDTH = 15,
  parameter MEM_COL_ADDR_WIDTH = 10,
  parameter MEM_BA_ADDR_WIDTH  = 3,
  parameter MEM_DQ_WIDTH       = 32,
  parameter CTRL_ADDR_WIDTH    = 28,
  parameter AXI_ADDR_WIDTH     = 30,
  parameter AXI_DATA_WIDTH     = 256,
  parameter ADDR_MAPPING_SEL   = 0,
  parameter MR0_DDR3           = 16'h0000,
  parameter MR1_DDR3           = 16'h0000,
  parameter MR2_DDR3           = 16'h0000,
  parameter MR3_DDR3           = 16'h0000,
  parameter REF_NUM            = 8,
  parameter TXSDLL             = 512,
  parameter TCCD               = 4,
  parameter TXP                = 4,
  parameter TFAW               = 22,
  parameter TRAS               = 19,
  parameter TRCD               = 7,
  parameter TREFI              = 3900,
  parameter TRFC               = 150,
  parameter TRC                = 25,
  parameter TRP                = 7,
  parameter TRRD               = 5,
  parameter TRTP               = 4,
  parameter TWR                = 8,
  parameter TWTR               = 4
)(
  input  wire                              clk,
  input  wire                              rst_n,
  output wire                              phy_init_done,
  output wire                              ddr_init_done,

  // AXI write address / data / response
  input  wire [AXI_ADDR_WIDTH-1:0]         axi_awaddr,
  input  wire [7:0]                        axi_awid,
  input  wire [7:0]                        axi_awlen,
  input  wire [2:0]                        axi_awsize,
  input  wire [1:0]                        axi_awburst,
  output wire                              axi_awready,
  input  wire                              axi_awvalid,
  input  wire [AXI_DATA_WIDTH-1:0]         axi_wdata,
  input  wire [MEM_DQ_WIDTH-1:0]           axi_wstrb,
  input  wire                              axi_wlast,
  input  wire                              axi_wvalid,
  output wire                              axi_wready,
  input  wire                              axi_bready,
  output wire [7:0]                        axi_bid,
  output wire [1:0]                        axi_bresp,
  output wire                              axi_bvalid,

  // AXI read address / data
  input  wire [AXI_ADDR_WIDTH-1:0]         axi_araddr,
  input  wire [7:0]                        axi_arid,
  input  wire [7:0]                        axi_arlen,
  input  wire [2:0]                        axi_arsize,
  input  wire [1:0]                        axi_arburst,
  input  wire                              axi_arvalid,
  output wire                              axi_arready,
  input  wire                              axi_rready,
  output wire [AXI_DATA_WIDTH-1:0]         axi_rdata,
  output wire                              axi_rvalid,
  output wire                              axi_rlast,
  output wire [7:0]                        axi_rid,
  output wire [1:0]                        axi_rresp,

  // APB
  input  wire                              apb_clk,
  input  wire                              apb_rst_n,
  input  wire                              apb_sel,
  input  wire                              apb_enable,
  input  wire [7:0]                        apb_addr,
  input  wire                              apb_write,
  output wire                              apb_ready,
  input  wire [15:0]                       apb_wdata,
  output wire [15:0]                       apb_rdata,

  // DFI (controller -> PHY)
  output wire                              dfi_phyupd_req,
  input  wire                              dfi_phyupd_ack,
  output wire [4*MEM_ROW_ADDR_WIDTH-1:0]   dfi_address,
  output wire [4*MEM_BA_ADDR_WIDTH-1:0]    dfi_bank,
  output wire [3:0]                        dfi_cs_n,
  output wire [3:0]                        dfi_ras_n,
  output wire [3:0]                        dfi_cas_n,
  output wire [3:0]                        dfi_we_n,
  output wire [3:0]                        dfi_cke,
  output wire [3:0]                        dfi_odt,
  output wire [2*4*MEM_DQ_WIDTH-1:0]       dfi_wrdata,
  output wire [3:0]                        dfi_wrdata_en,
  output wire [2*4*MEM_DQ_WIDTH/8-1:0]     dfi_wrdata_mask,
  input  wire [2*4*MEM_DQ_WIDTH-1:0]       dfi_rddata,
  input  wire                              dfi_rddata_valid,

  // misc
  input  wire                              ddr_zqcs_req,
  output wire                              ddr_zqcs_ack
);

  // Unconstrained free values for every output pin (blackbox semantics).
  (* anyseq *) wire        f_phy_init_done;
  (* anyseq *) wire        f_ddr_init_done;
  (* anyseq *) wire        f_axi_awready;
  (* anyseq *) wire        f_axi_wready;
  (* anyseq *) wire [7:0]  f_axi_bid;
  (* anyseq *) wire [1:0]  f_axi_bresp;
  (* anyseq *) wire        f_axi_bvalid;
  (* anyseq *) wire        f_axi_arready;
  (* anyseq *) wire [AXI_DATA_WIDTH-1:0] f_axi_rdata;
  (* anyseq *) wire        f_axi_rvalid;
  (* anyseq *) wire        f_axi_rlast;
  (* anyseq *) wire [7:0]  f_axi_rid;
  (* anyseq *) wire [1:0]  f_axi_rresp;
  (* anyseq *) wire        f_apb_ready;
  (* anyseq *) wire [15:0] f_apb_rdata;
  (* anyseq *) wire        f_dfi_phyupd_req;
  (* anyseq *) wire [4*MEM_ROW_ADDR_WIDTH-1:0] f_dfi_address;
  (* anyseq *) wire [4*MEM_BA_ADDR_WIDTH-1:0]  f_dfi_bank;
  (* anyseq *) wire [3:0]  f_dfi_cs_n;
  (* anyseq *) wire [3:0]  f_dfi_ras_n;
  (* anyseq *) wire [3:0]  f_dfi_cas_n;
  (* anyseq *) wire [3:0]  f_dfi_we_n;
  (* anyseq *) wire [3:0]  f_dfi_cke;
  (* anyseq *) wire [3:0]  f_dfi_odt;
  (* anyseq *) wire [2*4*MEM_DQ_WIDTH-1:0]   f_dfi_wrdata;
  (* anyseq *) wire [3:0]  f_dfi_wrdata_en;
  (* anyseq *) wire [2*4*MEM_DQ_WIDTH/8-1:0] f_dfi_wrdata_mask;
  (* anyseq *) wire        f_ddr_zqcs_ack;

  assign phy_init_done   = f_phy_init_done;
  assign ddr_init_done   = f_ddr_init_done;
  assign axi_awready     = f_axi_awready;
  assign axi_wready      = f_axi_wready;
  assign axi_bid         = f_axi_bid;
  assign axi_bresp       = f_axi_bresp;
  assign axi_bvalid      = f_axi_bvalid;
  assign axi_arready     = f_axi_arready;
  assign axi_rdata       = f_axi_rdata;
  assign axi_rvalid      = f_axi_rvalid;
  assign axi_rlast       = f_axi_rlast;
  assign axi_rid         = f_axi_rid;
  assign axi_rresp       = f_axi_rresp;
  assign apb_ready       = f_apb_ready;
  assign apb_rdata       = f_apb_rdata;
  assign dfi_phyupd_req  = f_dfi_phyupd_req;
  assign dfi_address     = f_dfi_address;
  assign dfi_bank        = f_dfi_bank;
  assign dfi_cs_n        = f_dfi_cs_n;
  assign dfi_ras_n       = f_dfi_ras_n;
  assign dfi_cas_n       = f_dfi_cas_n;
  assign dfi_we_n        = f_dfi_we_n;
  assign dfi_cke         = f_dfi_cke;
  assign dfi_odt         = f_dfi_odt;
  assign dfi_wrdata      = f_dfi_wrdata;
  assign dfi_wrdata_en   = f_dfi_wrdata_en;
  assign dfi_wrdata_mask = f_dfi_wrdata_mask;
  assign ddr_zqcs_ack    = f_ddr_zqcs_ack;

endmodule
