// LUT / parameter loader (SOC_SPEC section 9).
//
// Reads the 64-byte parameter header and both 614400-byte Q4.3 rectification LUT
// images through a byte-stream "flash read" port
//   fl_req, fl_addr -> fl_valid, fl_data (one byte per cycle while fl_valid)
// validates the header fields + header CRC32, streams the two LUT images into
// DDR (LUT_L / LUT_R) through an AXI4 write master (16-beat INCR bursts, 512 B),
// computes the CRC32 of each image and sets lut_valid only when both CRC32 match
// the header.  Any failure sets lut_err_hdr / lut_err_crc (sticky until reset).
//
// CRC32: reflected polynomial 0xEDB88320, init 0xFFFF_FFFF, final XOR 0xFFFF_FFFF.
// The real flash reader (which physical QSPI device / pins) is still pending
// hardware confirmation; soc_lut_preload_src provides a preloaded/simulated image
// (identity LUT dx=dy=0 + a valid header) as allowed by SOC_SPEC 9.1.
module soc_lut_loader #(
    parameter logic [29:0] LUT_L_BASE = 30'h0090_0000,
    parameter logic [29:0] LUT_R_BASE = 30'h00A0_0000,
    parameter logic [7:0]  AXI_ID     = 8'h71,
    parameter logic [19:0] LUT_BYTES  = 20'd614400
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    output logic         busy,
    output logic         done,          // 1 after the load finished (success or failure)
    output logic         lut_valid,     // header + both LUT CRC32 OK
    output logic         lut_err_hdr,   // header magic/version/fields/CRC error
    output logic         lut_err_crc,   // LUT data CRC error (or AXI write error)
    // flash byte stream
    output logic         fl_req,
    output logic [31:0]  fl_addr,
    input  logic         fl_valid,
    input  logic [7:0]   fl_data,
    // AXI4 write master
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
    localparam logic [31:0] FLASH_HDR_BASE = 32'h0100_0000;

    function automatic logic [31:0] crc32_byte(input logic [31:0] crc_in, input logic [7:0] d);
        logic [31:0] c;
        integer i;
        begin
            c = crc_in ^ {24'd0, d};
            for (i = 0; i < 8; i = i + 1)
                c = c[0] ? ((c >> 1) ^ 32'hEDB8_8320) : (c >> 1);
            crc32_byte = c;
        end
    endfunction

    typedef enum logic [3:0] {L_IDLE, L_HDR, L_HDRCHK, L_DATA, L_BURST_AW, L_BURST_W,
                              L_BURST_B, L_DONE, L_ERR} lst_t;
    lst_t st;
    logic [63:0][7:0] hdr;
    logic [5:0]  hdr_idx;
    logic [31:0] crc_hdr, hdr_crc_calc, crc_data;
    logic [19:0] byte_idx;
    logic [10:0] burst_idx;
    logic [3:0]  word_in_burst, wcnt;
    logic [255:0] wacc;
    logic [15:0][255:0] wbuf;
    logic [29:0] burst_base;
    logic        eye;
    logic [31:0] off_l, off_r, crc_l_exp, crc_r_exp;

    // header field decode
    wire [15:0] h_ver   = {hdr[5],  hdr[4]};
    wire [15:0] h_hsize = {hdr[7],  hdr[6]};
    wire [15:0] h_w     = {hdr[9],  hdr[8]};
    wire [15:0] h_h     = {hdr[11], hdr[10]};
    wire [15:0] h_fmt   = {hdr[13], hdr[12]};
    wire [15:0] h_rsv0  = {hdr[15], hdr[14]};
    wire [31:0] h_loff  = {hdr[19], hdr[18], hdr[17], hdr[16]};
    wire [31:0] h_lsize = {hdr[23], hdr[22], hdr[21], hdr[20]};
    wire [31:0] h_lcrc  = {hdr[27], hdr[26], hdr[25], hdr[24]};
    wire [31:0] h_roff  = {hdr[31], hdr[30], hdr[29], hdr[28]};
    wire [31:0] h_rsize = {hdr[35], hdr[34], hdr[33], hdr[32]};
    wire [31:0] h_rcrc  = {hdr[39], hdr[38], hdr[37], hdr[36]};
    wire [31:0] h_hcrc  = {hdr[63], hdr[62], hdr[61], hdr[60]};
    logic h_rsvd_ok;
    integer ri;
    always_comb begin
        h_rsvd_ok = 1'b1;
        for (ri = 40; ri < 60; ri = ri + 1)
            h_rsvd_ok = h_rsvd_ok & (hdr[ri] == 8'd0);
    end
    wire hdr_magic_ok = (hdr[0] == 8'h53) && (hdr[1] == 8'h47) &&
                        (hdr[2] == 8'h4C) && (hdr[3] == 8'h54);   // "SGLT"
    wire hdr_ok = hdr_magic_ok &&
                  (h_ver   == 16'd1) &&
                  (h_hsize == 16'd64) &&
                  (h_w     == 16'd640) &&
                  (h_h     == 16'd480) &&
                  (h_fmt   == 16'd1) &&
                  (h_rsv0  == 16'd0) &&
                  (h_loff  == 32'h0100_1000) &&
                  (h_lsize == {12'd0, LUT_BYTES}) &&
                  (h_roff  == 32'h0109_7000) &&
                  (h_rsize == {12'd0, LUT_BYTES}) &&
                  h_rsvd_ok &&
                  (h_hcrc  == ~hdr_crc_calc);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= L_IDLE;
            hdr <= '0; hdr_idx <= 6'd0; crc_hdr <= 32'hFFFF_FFFF; hdr_crc_calc <= 32'd0;
            crc_data <= 32'hFFFF_FFFF;
            byte_idx <= 20'd0; burst_idx <= 11'd0; word_in_burst <= 4'd0; wcnt <= 4'd0;
            wacc <= 256'd0; wbuf <= '0; burst_base <= 30'd0; eye <= 1'b0;
            off_l <= 32'd0; off_r <= 32'd0; crc_l_exp <= 32'd0; crc_r_exp <= 32'd0;
            busy <= 1'b0; done <= 1'b0; lut_valid <= 1'b0; lut_err_hdr <= 1'b0; lut_err_crc <= 1'b0;
        end else begin
            case (st)
                L_IDLE: begin
                    busy <= 1'b0;
                    if (start && !done) begin
                        st <= L_HDR; hdr_idx <= 6'd0; crc_hdr <= 32'hFFFF_FFFF;
                        busy <= 1'b1;
                    end
                end
                L_HDR: if (fl_valid) begin
                    hdr[hdr_idx] <= fl_data;
                    if (hdr_idx < 6'd60) begin
                        crc_hdr <= crc32_byte(crc_hdr, fl_data);
                        if (hdr_idx == 6'd59) hdr_crc_calc <= crc32_byte(crc_hdr, fl_data);
                    end
                    if (hdr_idx == 6'd63) begin
                        hdr_idx <= 6'd0; st <= L_HDRCHK;
                    end else hdr_idx <= hdr_idx + 6'd1;
                end
                L_HDRCHK: begin
                    if (hdr_ok) begin
                        off_l <= h_loff; off_r <= h_roff;
                        crc_l_exp <= h_lcrc; crc_r_exp <= h_rcrc;
                        eye <= 1'b0; byte_idx <= 20'd0; burst_idx <= 11'd0;
                        word_in_burst <= 4'd0; wacc <= 256'd0; crc_data <= 32'hFFFF_FFFF;
                        st <= L_DATA;
                    end else begin
                        lut_err_hdr <= 1'b1; busy <= 1'b0; done <= 1'b1; st <= L_ERR;
                    end
                end
                L_DATA: if (fl_valid) begin
                    crc_data <= crc32_byte(crc_data, fl_data);
                    byte_idx <= byte_idx + 20'd1;
                    if (byte_idx[4:0] == 5'd31) begin
                        wbuf[word_in_burst] <= {fl_data, wacc[255:8]};
                        wacc <= 256'd0;
                        if (word_in_burst == 4'd15) begin
                            burst_base <= (eye ? LUT_R_BASE : LUT_L_BASE) + {5'd0, burst_idx, 9'd0};
                            wcnt <= 4'd0;
                            st <= L_BURST_AW;
                        end else begin
                            word_in_burst <= word_in_burst + 4'd1;
                        end
                    end else begin
                        wacc <= {fl_data, wacc[255:8]};
                    end
                end
                L_BURST_AW: if (m_axi_awready) begin wcnt <= 4'd0; st <= L_BURST_W; end
                L_BURST_W: if (m_axi_wready) begin
                    if (wcnt == 4'd15) st <= L_BURST_B;
                    else wcnt <= wcnt + 4'd1;
                end
                L_BURST_B: if (m_axi_bvalid) begin
                    if (m_axi_bresp != 2'b00) begin
                        lut_err_crc <= 1'b1; busy <= 1'b0; done <= 1'b1; st <= L_ERR;
                    end else if (byte_idx == LUT_BYTES) begin
                        if (eye == 1'b0) begin
                            if (crc_data == ~crc_l_exp) begin
                                eye <= 1'b1; byte_idx <= 20'd0; burst_idx <= 11'd0;
                                word_in_burst <= 4'd0; wacc <= 256'd0; crc_data <= 32'hFFFF_FFFF;
                                st <= L_DATA;
                            end else begin
                                lut_err_crc <= 1'b1; busy <= 1'b0; done <= 1'b1; st <= L_ERR;
                            end
                        end else begin
                            if (crc_data == ~crc_r_exp) begin
                                lut_valid <= 1'b1; busy <= 1'b0; done <= 1'b1; st <= L_DONE;
                            end else begin
                                lut_err_crc <= 1'b1; busy <= 1'b0; done <= 1'b1; st <= L_ERR;
                            end
                        end
                    end else begin
                        burst_idx <= burst_idx + 11'd1;
                        word_in_burst <= 4'd0;
                        st <= L_DATA;
                    end
                end
                L_DONE: begin busy <= 1'b0; done <= 1'b1; end
                L_ERR:  begin busy <= 1'b0; done <= 1'b1; end
                default: st <= L_IDLE;
            endcase
        end
    end

    assign fl_req  = (st == L_HDR) || (st == L_DATA);
    assign fl_addr = (st == L_HDR) ? (FLASH_HDR_BASE + {26'd0, hdr_idx}) :
                     (st == L_DATA) ? ((eye ? off_r : off_l) + {12'd0, byte_idx}) : 32'd0;

    assign m_axi_awid    = AXI_ID;
    assign m_axi_awaddr  = burst_base;
    assign m_axi_awlen   = 8'd15;
    assign m_axi_awsize  = 3'd5;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awvalid = (st == L_BURST_AW);
    assign m_axi_wdata   = wbuf[wcnt];
    assign m_axi_wstrb   = 32'hFFFF_FFFF;
    assign m_axi_wlast   = (st == L_BURST_W) && (wcnt == 4'd15);
    assign m_axi_wvalid  = (st == L_BURST_W);
    assign m_axi_bready  = (st == L_BURST_B);

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, fl_req, m_axi_bid, hdr_idx, hdr_ok};
    /* verilator lint_on UNUSED */
endmodule
