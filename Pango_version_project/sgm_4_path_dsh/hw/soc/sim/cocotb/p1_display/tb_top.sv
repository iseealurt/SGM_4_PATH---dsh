`timescale 1ns/1ps
// P1-08 cocotb DUT wrapper (structural only: no checking / no stimulus logic here).
// Instantiates the unmodified RTL:
//   soc_display_out (which contains soc_hdmi_timing, rgb2tmds, tmds_encoder, outputserdes)
//   soc_display_fetch, soc_display_linebuf
// GTP_OSERDES_E2 / GTP_OUTBUFDS are provided by cam_tb/stub_serdes.v (behavioural stubs),
// so the 10-bit TMDS symbols are observed at rgb2tmds.pdataoutraw (tmds_encoder outputs).
//
// Clocks are generated here (free-running) so the 2.475M-cycle full frame does not pay
// two Python clock callbacks per cycle.  Pixel clock = 148.5 MHz nominal (period 6.734 ns),
// fetch/AXI clock = 125 MHz (period 8.000 ns).  Reset, hold_* inputs and the AXI4 read
// slave interface (arready/rvalid/rdata/...) are driven from cocotb.
// The packed probe0..probe3 / probe_wd outputs are pure observability wiring for cocotb.
module p1_display_dut (
    input  logic         rst_pix_n,
    input  logic         rst_a_n,
    input  logic [1:0]   hold_slot_l,
    input  logic [1:0]   hold_slot_r,
    input  logic [1:0]   hold_slot_p,
    input  logic         hold_valid_l,
    input  logic         hold_valid_r,
    input  logic         hold_valid_p,
    // AXI4 read slave signals (driven from cocotb)
    input  logic         m_axi_arready,
    input  logic [255:0] m_axi_rdata,
    input  logic [7:0]   m_axi_rid,
    input  logic [1:0]   m_axi_rresp,
    input  logic         m_axi_rlast,
    input  logic         m_axi_rvalid,
    output logic [7:0]   m_axi_arid,
    output logic [29:0]  m_axi_araddr,
    output logic [7:0]   m_axi_arlen,
    output logic [2:0]   m_axi_arsize,
    output logic [1:0]   m_axi_arburst,
    output logic         m_axi_arvalid,
    output logic         m_axi_rready,
    // TMDS serial pins (stub_serdes => constant 0; kept for pin-level sanity checks)
    output logic         tmds_clk_p,
    output logic         tmds_clk_n,
    output logic [2:0]   tmds_data_p,
    output logic [2:0]   tmds_data_n,
    // observability probes
    output logic [63:0]  probe0,
    output logic [63:0]  probe1,
    output logic [63:0]  probe2,
    output logic [63:0]  probe3,
    output logic [63:0]  probe_wd
);
    // ------------------------------------------------------------------
    // Clocks: 148.5 MHz pixel domain, 125 MHz fetch/AXI domain.
    // ------------------------------------------------------------------
    logic pix_clk = 1'b0;
    logic aclk    = 1'b0;
    always #3.367 pix_clk = ~pix_clk;   // 6.734 ns period (~148.50 MHz)
    always #4.000 aclk    = ~aclk;      // 8.000 ns period (125.00 MHz)

    // ------------------------------------------------------------------
    // Internal nets (same connectivity as cam_tb/tb_display.sv)
    // ------------------------------------------------------------------
    wire [5:0]  ready_tog;
    wire [63:0] q_l0, q_l1, q_r0, q_r1, q_p0, q_p1;
    wire [7:0]  ra;
    wire [10:0] disp_line_gray;
    wire        frame_tog;
    wire [29:0] raw_l_base, raw_r_base, pseudo_base;
    wire        en_l, en_r, en_p;
    wire [7:0]  wa;
    wire [63:0] wd;
    wire        we_l, we_r, we_p, wbank;
    wire [10:0] dbg_x, dbg_y;
    wire        dbg_de, dbg_hsync, dbg_vsync;
    wire [10:0] fetch_dbg_line;
    wire        fetch_err;

    soc_display_out u_out (
        .pix_clk(pix_clk), .rst_n(rst_pix_n), .tmds_clk(pix_clk), .oclkdiv(pix_clk),
        .ready_tog(ready_tog),
        .q_l0(q_l0), .q_l1(q_l1), .q_r0(q_r0), .q_r1(q_r1), .q_p0(q_p0), .q_p1(q_p1),
        .hold_slot_l(hold_slot_l), .hold_slot_r(hold_slot_r), .hold_slot_p(hold_slot_p),
        .hold_valid_l(hold_valid_l), .hold_valid_r(hold_valid_r), .hold_valid_p(hold_valid_p),
        .frame_tog(frame_tog),
        .disp_raw_l_base(raw_l_base), .disp_raw_r_base(raw_r_base), .disp_pseudo_base(pseudo_base),
        .disp_en_l(en_l), .disp_en_r(en_r), .disp_en_p(en_p),
        .ra(ra), .disp_line_gray(disp_line_gray),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
        .tmds_data_p(tmds_data_p), .tmds_data_n(tmds_data_n),
        .dbg_x(dbg_x), .dbg_y(dbg_y), .dbg_de(dbg_de), .dbg_hsync(dbg_hsync), .dbg_vsync(dbg_vsync)
    );

    soc_display_fetch u_fetch (
        .clk(aclk), .rst_n(rst_a_n), .disp_line_gray(disp_line_gray),
        .raw_l_base(raw_l_base), .raw_r_base(raw_r_base), .pseudo_base(pseudo_base),
        .en_l(en_l), .en_r(en_r), .en_p(en_p),
        .ready_tog(ready_tog),
        .we_l(we_l), .we_r(we_r), .we_p(we_p), .wbank(wbank), .wa(wa), .wd(wd),
        .dbg_line(fetch_dbg_line),
        .m_axi_arid(m_axi_arid), .m_axi_araddr(m_axi_araddr), .m_axi_arlen(m_axi_arlen),
        .m_axi_arsize(m_axi_arsize), .m_axi_arburst(m_axi_arburst),
        .m_axi_arvalid(m_axi_arvalid), .m_axi_arready(m_axi_arready),
        .m_axi_rdata(m_axi_rdata), .m_axi_rid(m_axi_rid), .m_axi_rresp(m_axi_rresp),
        .m_axi_rlast(m_axi_rlast), .m_axi_rvalid(m_axi_rvalid), .m_axi_rready(m_axi_rready),
        .err(fetch_err)
    );

    soc_display_linebuf u_lb (
        .wclk(aclk), .we_l(we_l), .we_r(we_r), .we_p(we_p), .wbank(wbank), .wa(wa), .wd(wd),
        .rclk(pix_clk), .ra(ra),
        .q_l0(q_l0), .q_l1(q_l1), .q_r0(q_r0), .q_r1(q_r1), .q_p0(q_p0), .q_p1(q_p1)
    );

    // ------------------------------------------------------------------
    // Observability probes (packed, little-endian field order as documented in README)
    // ------------------------------------------------------------------
    // probe0: [11:0] hcnt, [23:12] vcnt, [34:24] xpos, [45:35] ypos, [46] de, [47] hsync,
    //         [48] vsync, [49] frame_tog, [50] disp_en_l, [51] disp_en_r, [52] disp_en_p,
    //         [53] avail_l, [54] avail_r, [55] avail_p, [61:56] rt2, [62] fetch_err,
    //         [63] frame_start
    assign probe0 = {u_out.frame_start, fetch_err, u_out.rt2,
                     u_out.avail_p, u_out.avail_r, u_out.avail_l,
                     en_p, en_r, en_l, frame_tog,
                     u_out.vsync, u_out.hsync, u_out.de,
                     u_out.ypos, u_out.xpos, u_out.vcnt, u_out.hcnt};
    // probe1: [10:0] dbg_x, [21:11] dbg_y, [22] dbg_de, [23] dbg_hsync, [24] dbg_vsync,
    //         [25] de_q, [26] hs_q, [27] vs_q, [29:28] rsel_q, [31:30] pixidx_q,
    //         [32] bank_q, [33] ok_q, [49:34] pix565, [57:50] ra, [59:58] rsel,
    //         [60] line_start
    assign probe1 = {3'b0, u_out.line_start, u_out.rsel, ra, u_out.pix565,
                     u_out.ok_q, u_out.bank_q, u_out.pixidx_q, u_out.rsel_q,
                     u_out.vs_q, u_out.hs_q, u_out.de_q,
                     dbg_vsync, dbg_hsync, dbg_de, dbg_y, dbg_x};
    // probe2: [23:0] {r8,g8,b8} (rgb2tmds vid_pdata), [33:24] sym0 (B lane),
    //         [43:34] sym1 (G lane), [53:44] sym2 (R lane), [63:54] unused
    assign probe2 = {10'd0, u_out.u_rgb2tmds.pdataoutraw[2],
                     u_out.u_rgb2tmds.pdataoutraw[1], u_out.u_rgb2tmds.pdataoutraw[0],
                     u_out.r8, u_out.g8, u_out.b8};
    // probe3 (aclk domain): [0] we_l, [1] we_r, [2] we_p, [3] wbank, [11:4] wa,
    //         [22:12] fetch dbg_line, [23] fetch_err, [24] arvalid, [25] arready,
    //         [26] rvalid, [27] rready, [28] rlast, [31:29] fst, [42:32] cur_line,
    //         [50:43] beat_no, [52:51] slice, [55:53] burst_idx (3b, 0..4), [57:56] reg_idx,
    //         [60:58] beat_in_burst (3b, 0..7), [61] prepared==target, [63:62] zero
    //         (widths follow soc_display_fetch after the 5x8-beat FIX-4 RTL change)
    assign probe3 = {2'b0, u_fetch.prepared_line == u_fetch.target, u_fetch.beat_in_burst,
                     u_fetch.reg_idx, u_fetch.burst_idx, u_fetch.slice, u_fetch.beat_no,
                     u_fetch.cur_line, u_fetch.fst,
                     m_axi_rlast, m_axi_rready, m_axi_rvalid, m_axi_arready, m_axi_arvalid,
                     fetch_err, fetch_dbg_line, wa, wbank, we_p, we_r, we_l};
    assign probe_wd = wd;
endmodule
