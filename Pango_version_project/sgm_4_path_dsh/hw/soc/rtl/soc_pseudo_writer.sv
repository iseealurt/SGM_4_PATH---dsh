// SGM result consumer + pseudo-colour DDR writer (SOC_SPEC.md section 10.5).
//
// Consumes one 64-bit result word per output pixel from the output FIFO:
//   disp_final = word[63:48], valid_filled = word[41]
//   d_raw = (disp_final + 8) >> 4; d = min(d_raw, 31)
//   valid = valid_filled && rect_valid_L(x,y) && x>=d && rect_valid_R(x-d,y)
//   rgb565 = valid ? JET32[d] : 16'h0000
// 16 pixels are packed per 256-bit beat (pixel 0 in [15:0]) and 8 beats are
// written per INCR burst (AWLEN=7, AWSIZE=5) to the PSEUDO slot.
//
// Rect-valid masks are read per output row: CORR masks are 80 bytes/row, so 3
// aligned 32-byte beats (96 B) are fetched per eye and shifted by 0 or 128
// bits depending on the row byte-offset parity (80 mod 32 = 16).
//
// Timing structure (125 MHz):
//   * the FIFO word is registered into d_q first (P_PIX -> P_PIX2), so the
//     LUT-RAM read path ends at a fabric register;
//   * the mask rows are consumed as shift registers (ml_sr / mr_win) instead
//     of 640:1 indexed muxes: ml_sr[0] = mask_L[x]; mr_win is shifted so that
//     index (31-d) = mask_R[x-d] (32:1 mux only, five-bit index);
//   * beat packing uses a 16-bit shift accumulator and an 8-word beat buffer.
module soc_pseudo_writer #(
    parameter logic [29:0] CORR_L_BASE = 30'h0080_0000,
    parameter logic [29:0] CORR_R_BASE = 30'h0088_0000,
    parameter logic [29:0] PSEUDO_BASE = 30'h00B0_0000,
    parameter logic [29:0] MASK_OFFSET = 30'h0004_B000,
    parameter logic [7:0]  AXI_ID      = 8'h41,
    parameter int          TOTAL_PIX   = 307200
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    input  logic [29:0]  pseudo_base,   // destination READY slot (from sequencer)
    output logic         busy,
    output logic         done,
    output logic         err,
    // SGM 64-bit result FIFO read side
    input  logic         r_valid,
    input  logic [63:0]  r_data,
    output logic         r_pop,
    // AXI4 master
    output logic [7:0]   m_axi_arid,
    output logic [29:0]  m_axi_araddr,
    output logic [7:0]   m_axi_arlen,
    output logic [2:0]   m_axi_arsize,
    output logic [1:0]   m_axi_arburst,
    output logic         m_axi_arvalid,
    input  logic         m_axi_arready,
    input  logic [255:0] m_axi_rdata,
    input  logic [7:0]   m_axi_rid,
    input  logic [1:0]   m_axi_rresp,
    input  logic         m_axi_rlast,
    input  logic         m_axi_rvalid,
    output logic         m_axi_rready,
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
    // ------------------------------------------------------------------
    // JET32 RGB565 table (SOC_SPEC.md appendix A)
    // ------------------------------------------------------------------
    function automatic [15:0] jet_rgb(input logic [4:0] d);
        begin
            case (d)
                5'd0:  jet_rgb = 16'h0010;  5'd1:  jet_rgb = 16'h0014;
                5'd2:  jet_rgb = 16'h0019;  5'd3:  jet_rgb = 16'h001D;
                5'd4:  jet_rgb = 16'h003F;  5'd5:  jet_rgb = 16'h013F;
                5'd6:  jet_rgb = 16'h023F;  5'd7:  jet_rgb = 16'h033F;
                5'd8:  jet_rgb = 16'h045F;  5'd9:  jet_rgb = 16'h055F;
                5'd10: jet_rgb = 16'h065F;  5'd11: jet_rgb = 16'h075E;
                5'd12: jet_rgb = 16'h1FFA;  5'd13: jet_rgb = 16'h3FF7;
                5'd14: jet_rgb = 16'h57F4;  5'd15: jet_rgb = 16'h6FF1;
                5'd16: jet_rgb = 16'h8FED;  5'd17: jet_rgb = 16'hA7EA;
                5'd18: jet_rgb = 16'hBFE7;  5'd19: jet_rgb = 16'hD7E3;
                5'd20: jet_rgb = 16'hF7C0;  5'd21: jet_rgb = 16'hFEC0;
                5'd22: jet_rgb = 16'hFDE0;  5'd23: jet_rgb = 16'hFCE0;
                5'd24: jet_rgb = 16'hFBE0;  5'd25: jet_rgb = 16'hFB00;
                5'd26: jet_rgb = 16'hFA00;  5'd27: jet_rgb = 16'hF920;
                5'd28: jet_rgb = 16'hE820;  5'd29: jet_rgb = 16'hC800;
                5'd30: jet_rgb = 16'hA000;  default: jet_rgb = 16'h8000;
            endcase
        end
    endfunction

    // ------------------------------------------------------------------
    // AXI4 read engine (mask row fetch)
    // Supports 1..3 beat INCR bursts (rd_len_in = beats-1). The 3-beat
    // (96 B) mask bursts are only used when they fit inside one 4 KB page;
    // rows crossing a 4 KB boundary fall back to three single-beat reads.
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {RD_IDLE, RD_AR, RD_R} rd_t;
    rd_t rd_state;
    logic        rd_start;
    logic [29:0] rd_addr_in, rd_addr_q;
    logic [2:0]  rd_len_in, rd_len_q;
    logic [2:0]  rd_beat;
    logic        rd_done, rd_err;
    logic [255:0] rd_data;
    logic [255:0] rd_buf [0:2];
    assign m_axi_arid    = AXI_ID;
    assign m_axi_arlen   = {5'd0, rd_len_q};
    assign m_axi_arsize  = 3'd5;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arvalid = (rd_state == RD_AR);
    assign m_axi_araddr  = rd_addr_q;
    assign m_axi_rready  = (rd_state == RD_R);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_state <= RD_IDLE; rd_addr_q <= 30'd0; rd_done <= 1'b0;
            rd_len_q <= 3'd0; rd_beat <= 3'd0; rd_err <= 1'b0; rd_data <= 256'd0;
        end else begin
            rd_done <= 1'b0;
            case (rd_state)
                RD_IDLE: if (rd_start) begin
                    rd_addr_q <= rd_addr_in; rd_len_q <= rd_len_in; rd_beat <= 3'd0;
                    rd_state <= RD_AR;
                end
                RD_AR: if (m_axi_arready) rd_state <= RD_R;
                RD_R: if (m_axi_rvalid) begin
                    rd_buf[rd_beat] <= m_axi_rdata;
                    rd_data <= m_axi_rdata;
                    if (m_axi_rlast) begin
                        rd_done <= 1'b1;
                        rd_err  <= (m_axi_rresp != 2'b00) || (rd_beat != rd_len_q);
                        rd_state <= RD_IDLE;
                    end else if (rd_beat == rd_len_q) begin
                        rd_done <= 1'b1;
                        rd_err  <= 1'b1;
                        rd_state <= RD_IDLE;
                    end else begin
                        rd_beat <= rd_beat + 3'd1;
                    end
                end
                default: rd_state <= RD_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // 8-beat AXI4 write burst engine
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {WR_IDLE, WR_AW, WR_W, WR_B} wr_t;
    wr_t wr_state;
    logic        wr_start;
    logic [29:0] wr_addr_in, wr_addr_q;
    logic        wr_done, wr_err;
    logic [2:0]  wr_beat;
    logic [255:0] wbuf [0:7];
    assign m_axi_awid    = AXI_ID;
    assign m_axi_awlen   = 8'd7;
    assign m_axi_awsize  = 3'd5;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awvalid = (wr_state == WR_AW);
    assign m_axi_awaddr  = wr_addr_q;
    assign m_axi_wdata   = wbuf[wr_beat];
    assign m_axi_wstrb   = 32'hFFFF_FFFF;
    assign m_axi_wlast   = (wr_beat == 3'd7);
    assign m_axi_wvalid  = (wr_state == WR_W);
    assign m_axi_bready  = (wr_state == WR_B);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_state <= WR_IDLE; wr_addr_q <= 30'd0; wr_beat <= 3'd0;
            wr_done <= 1'b0; wr_err <= 1'b0;
        end else begin
            wr_done <= 1'b0;
            case (wr_state)
                WR_IDLE: if (wr_start) begin wr_addr_q <= wr_addr_in; wr_beat <= 3'd0; wr_state <= WR_AW; end
                WR_AW: if (m_axi_awready) wr_state <= WR_W;
                WR_W: if (m_axi_wready) begin
                    if (wr_beat == 3'd7) wr_state <= WR_B;
                    else wr_beat <= wr_beat + 3'd1;
                end
                WR_B: if (m_axi_bvalid) begin
                    wr_done <= 1'b1;
                    wr_err  <= (m_axi_bresp != 2'b00);
                    wr_state <= WR_IDLE;
                end
                default: wr_state <= WR_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Row mask capture and pixel datapath
    // ------------------------------------------------------------------
    logic [255:0] lbeat0, lbeat1, lbeat2, rbeat0, rbeat1, rbeat2;
    logic [767:0] lfull_c, rfull_c, lshift_c, rshift_c;
    logic [639:0] ml_sr;
    logic [670:0] mr_win;   // rshift mask << 31 needs 671 bits (640+31) to keep mask bits 609..639
    always_comb begin
        lfull_c  = {lbeat2, lbeat1, lbeat0};
        rfull_c  = {rbeat2, rbeat1, rbeat0};
        lshift_c = y_q[0] ? (lfull_c >> 128) : lfull_c;
        rshift_c = y_q[0] ? (rfull_c >> 128) : rfull_c;
    end

    logic [8:0]  y_q;
    logic [10:0] x_q;        // next pixel index to fetch, 0..640
    logic [9:0]  xp_q;       // pixel index being processed (P_PIX2)
    logic [63:0] d_q;        // registered FIFO result word
    logic [2:0]  mi;
    logic [2:0]  sub;
    logic [2:0]  beat_in_burst;
    logic        req_sent;
    logic [255:0] wacc;

    typedef enum logic [3:0] {
        P_IDLE, P_MASK_REQ, P_MASK_WAIT, P_MASK_CALC, P_PIX, P_PIX2,
        P_BURST_WAIT, P_ROW_END, P_DONE, P_ERR
    } pstate_t;
    pstate_t state_q;

    // pixel datapath from registered word d_q and shift-register masks
    wire [15:0] disp_final = d_q[63:48];
    wire        vfilled    = d_q[41];
    wire [16:0] d_raw      = ({1'b0, disp_final} + 17'd8) >> 4;
    wire [4:0]  dsel       = (d_raw > 17'd31) ? 5'd31 : d_raw[4:0];
    wire        x_ge_d     = (xp_q >= {5'd0, dsel});
    wire        ml_bit     = ml_sr[0];
    wire        mr_bit     = mr_win[5'd31 - dsel];
    wire        pix_valid  = vfilled && ml_bit && x_ge_d && mr_bit;
    wire [15:0] pix_rgb    = pix_valid ? jet_rgb(dsel) : 16'h0000;
    wire [255:0] wacc_next = {pix_rgb, wacc[255:16]};

    assign r_pop = (state_q == P_PIX) && r_valid;

    wire [29:0] rowbase_c = (({21'd0, y_q} * 30'd80) & 30'h3FFF_FFE0);
    wire [29:0] beat_addr_c = (mi == 3'd0) ?
        (CORR_L_BASE + MASK_OFFSET + rowbase_c) :
        (CORR_R_BASE + MASK_OFFSET + rowbase_c);
    // 3 beats * 32 B = 96 B; start is 32-byte aligned. Only use a burst if
    // all 96 bytes remain within the same 4 KB page.
    wire mask_burst_safe = (beat_addr_c[11:0] <= 12'd4000);
    wire [29:0] burst_beat_c = {21'd0, y_q} * 30'd40 + {25'd0, xp_q[9:4]} - 30'd7;
    wire [29:0] burst_addr_c = pseudo_base + (burst_beat_c << 5);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q <= P_IDLE; busy <= 1'b0; done <= 1'b0; err <= 1'b0;
            y_q <= 9'd0; x_q <= 11'd0; xp_q <= 10'd0; d_q <= 64'd0;
            mi <= 3'd0; sub <= 3'd0; beat_in_burst <= 3'd0;
            req_sent <= 1'b0; rd_start <= 1'b0; wr_start <= 1'b0;
            rd_addr_in <= 30'd0; rd_len_in <= 3'd0; wr_addr_in <= 30'd0;
            lbeat0 <= 256'd0; lbeat1 <= 256'd0; lbeat2 <= 256'd0;
            rbeat0 <= 256'd0; rbeat1 <= 256'd0; rbeat2 <= 256'd0;
            ml_sr <= 640'd0; mr_win <= 671'd0;
            wacc <= 256'd0;
            wbuf[0] <= 256'd0; wbuf[1] <= 256'd0; wbuf[2] <= 256'd0; wbuf[3] <= 256'd0;
            wbuf[4] <= 256'd0; wbuf[5] <= 256'd0; wbuf[6] <= 256'd0; wbuf[7] <= 256'd0;
        end else begin
            done     <= 1'b0;
            rd_start <= 1'b0;
            wr_start <= 1'b0;
            case (state_q)
                P_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        busy <= 1'b1; err <= 1'b0;
                        y_q <= 9'd0; x_q <= 11'd0; mi <= 3'd0; sub <= 3'd0;
                        beat_in_burst <= 3'd0; req_sent <= 1'b0;
                        state_q <= P_MASK_REQ;
                    end
                end
                P_MASK_REQ: begin
                    if (!req_sent) begin
                        if (rd_state == RD_IDLE) begin
                            rd_start    <= 1'b1;
                            if (mask_burst_safe) begin
                                rd_addr_in <= beat_addr_c;
                                rd_len_in  <= 3'd2;   // 3-beat burst (96 B)
                            end else begin
                                rd_addr_in <= beat_addr_c + ({27'd0, sub} << 5);
                                rd_len_in  <= 3'd0;   // single-beat fallback near 4 KB boundary
                            end
                            req_sent    <= 1'b1;
                            state_q     <= P_MASK_WAIT;
                        end
                    end
                end
                P_MASK_WAIT: begin
                    if (rd_done) begin
                        req_sent <= 1'b0;
                        if (rd_err) begin err <= 1'b1; state_q <= P_ERR; end
                        else begin
                            if (mask_burst_safe) begin
                                if (mi == 3'd0) begin
                                    lbeat0 <= rd_buf[0]; lbeat1 <= rd_buf[1]; lbeat2 <= rd_buf[2];
                                    mi <= 3'd1; sub <= 3'd0; state_q <= P_MASK_REQ;
                                end else begin
                                    rbeat0 <= rd_buf[0]; rbeat1 <= rd_buf[1]; rbeat2 <= rd_buf[2];
                                    state_q <= P_MASK_CALC;
                                end
                            end else begin
                                if (mi == 3'd0) begin
                                    case (sub)
                                        3'd0: lbeat0 <= rd_buf[0];
                                        3'd1: lbeat1 <= rd_buf[0];
                                        default: lbeat2 <= rd_buf[0];
                                    endcase
                                end else begin
                                    case (sub)
                                        3'd0: rbeat0 <= rd_buf[0];
                                        3'd1: rbeat1 <= rd_buf[0];
                                        default: rbeat2 <= rd_buf[0];
                                    endcase
                                end
                                if (sub == 3'd2) begin
                                    sub <= 3'd0;
                                    if (mi == 3'd0) begin mi <= 3'd1; state_q <= P_MASK_REQ; end
                                    else state_q <= P_MASK_CALC;
                                end else begin
                                    sub <= sub + 3'd1; state_q <= P_MASK_REQ;
                                end
                            end
                        end
                    end
                end
                P_MASK_CALC: begin
                    ml_sr       <= lshift_c[639:0];
                    mr_win      <= {rshift_c[639:0], 31'd0};
                    x_q         <= 11'd0;
                    beat_in_burst <= 3'd0;
                    state_q     <= P_PIX;
                end
                P_PIX: begin
                    if (r_valid) begin
                        d_q     <= r_data;        // ends the LUT-RAM read path
                        xp_q    <= x_q[9:0];
                        state_q <= P_PIX2;
                    end
                end
                P_PIX2: begin
                    wacc   <= wacc_next;
                    ml_sr  <= {1'b0, ml_sr[639:1]};
                    mr_win <= {1'b0, mr_win[670:1]};
                    x_q    <= x_q + 11'd1;
                    if (xp_q[3:0] == 4'd15) begin
                        wbuf[beat_in_burst] <= wacc_next;
                        if (beat_in_burst == 3'd7) begin
                            wr_start   <= 1'b1;
                            wr_addr_in <= burst_addr_c;
                            state_q    <= P_BURST_WAIT;
                        end else begin
                            beat_in_burst <= beat_in_burst + 3'd1;
                            state_q       <= P_PIX;
                        end
                    end else begin
                        state_q <= P_PIX;
                    end
                end
                P_BURST_WAIT: begin
                    if (wr_done) begin
                        if (wr_err) begin err <= 1'b1; state_q <= P_ERR; end
                        else if (xp_q == 10'd639) state_q <= P_ROW_END;
                        else begin beat_in_burst <= 3'd0; state_q <= P_PIX; end
                    end
                end
                P_ROW_END: begin
                    if (y_q == 9'd479) state_q <= P_DONE;
                    else begin
                        y_q <= y_q + 9'd1;
                        mi <= 3'd0; sub <= 3'd0; req_sent <= 1'b0;
                        state_q <= P_MASK_REQ;
                    end
                end
                P_DONE: begin
                    busy <= 1'b0; done <= 1'b1; state_q <= P_IDLE;
                end
                P_ERR: begin
                    busy <= 1'b0; err <= 1'b1; state_q <= P_IDLE;
                end
                default: state_q <= P_IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, m_axi_rid, m_axi_bid, wacc[15:0]};
    /* verilator lint_on UNUSED */
endmodule
