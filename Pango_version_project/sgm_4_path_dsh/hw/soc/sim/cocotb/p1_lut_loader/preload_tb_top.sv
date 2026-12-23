// P1-06 cocotb harness wrapper: soc_lut_loader + soc_lut_preload_src connected
// through the same byte-stream port a real flash reader uses.  Pure wiring only
// (no test logic, no RTL changes).
module preload_tb_top (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    output logic         busy,
    output logic         done,
    output logic         lut_valid,
    output logic         lut_err_hdr,
    output logic         lut_err_crc,
    output logic         fl_req,
    output logic [31:0]  fl_addr,
    output logic [7:0]   m_axi_awid,
    output logic [29:0]  m_axi_awaddr,
    output logic [7:0]   m_axi_awlen,
    output logic [2:0]   m_axi_awsize,
    output logic [1:0]   m_axi_awburst,
    output logic         m_axi_awvalid,
    input  logic         m_axi_awready,
    output logic [255:0] m_axi_wdata,
    output logic [31:0]  m_axi_wstrb,
    output logic         m_axi_wlast,
    output logic         m_axi_wvalid,
    input  logic         m_axi_wready,
    input  logic [7:0]   m_axi_bid,
    input  logic [1:0]   m_axi_bresp,
    input  logic         m_axi_bvalid,
    output logic         m_axi_bready
);
    logic [7:0] fl_data;
    soc_lut_preload_src u_src (
        .fl_addr (fl_addr),
        .fl_data (fl_data)
    );
    soc_lut_loader u_loader (
        .clk            (clk),
        .rst_n          (rst_n),
        .start          (start),
        .busy           (busy),
        .done           (done),
        .lut_valid      (lut_valid),
        .lut_err_hdr    (lut_err_hdr),
        .lut_err_crc    (lut_err_crc),
        .fl_req         (fl_req),
        .fl_addr        (fl_addr),
        .fl_valid       (fl_req),
        .fl_data        (fl_data),
        .m_axi_awid     (m_axi_awid),
        .m_axi_awaddr   (m_axi_awaddr),
        .m_axi_awlen    (m_axi_awlen),
        .m_axi_awsize   (m_axi_awsize),
        .m_axi_awburst  (m_axi_awburst),
        .m_axi_awvalid  (m_axi_awvalid),
        .m_axi_awready  (m_axi_awready),
        .m_axi_wdata    (m_axi_wdata),
        .m_axi_wstrb    (m_axi_wstrb),
        .m_axi_wlast    (m_axi_wlast),
        .m_axi_wvalid   (m_axi_wvalid),
        .m_axi_wready   (m_axi_wready),
        .m_axi_bid      (m_axi_bid),
        .m_axi_bresp    (m_axi_bresp),
        .m_axi_bvalid   (m_axi_bvalid),
        .m_axi_bready   (m_axi_bready)
    );
endmodule
