// Display line fetch engine (125 MHz AXI4 read master, master 4).
//
// The 148.5 MHz display side exports the current display line number as an
// 11-bit Gray code (disp_line_gray = vcnt ^ (vcnt>>1)).  This module
// synchronises it with two flops per bit and prepares display line
// (vcnt+1) ahead of time: for raw L, raw R (vcnt 73..552 -> source rows
// 0..479) and pseudo colour (vcnt 603..1082 -> source rows 0..479) it reads
// one source row (640 x 16-bit = 1280 B = 40 x 256-bit beats) and writes it
// into the line buffer bank matching the target line parity.
//
// Row read = five 8-beat INCR bursts (ARLEN=7, 256 B each, 40 beats total).
// Row start = base + row*1280 is 256-byte aligned (1280 = 5*256, bases are
// 4KB aligned), so every 256 B burst stays inside one 4KB page (AXI4 rule:
// a burst must not cross a 4KB address boundary).  Each accepted 256-bit beat
// is written as four 64-bit words (4 pixels per word, pixel 0 in bits [15:0]);
// all 40 beats are written (no discarded beats, beat_no = burst*8 + beat).
//
// Bank ready handshake: after a region row has been completely written the
// module toggles ready_tog[2*region + bank]; the display domain synchronises
// these toggles and consumes each bank once (double-buffered line buffers:
// the display reads bank L&1 while this engine writes bank (L+1)&1).
module soc_display_fetch #(
    parameter logic [7:0]  AXI_ID      = 8'h51
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic [10:0]  disp_line_gray,
    // per-display-frame slot bases + validity (quasi-static, from the pixel domain;
    // synchronised with two flops per bit here)
    input  logic [29:0]  raw_l_base,
    input  logic [29:0]  raw_r_base,
    input  logic [29:0]  pseudo_base,
    input  logic         en_l, en_r, en_p,
    output logic [5:0]   ready_tog,
    // line-buffer write port (to three pairs of dual-clock RAM banks)
    output logic         we_l, we_r, we_p,
    output logic         wbank,
    output logic [7:0]   wa,
    output logic [63:0]  wd,
    output logic [10:0]  dbg_line,
    // AXI4 read master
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
    output logic         err
);
    // ---------------------------------------------------------------
    // Gray-coded display line synchroniser (148.5 -> 125 MHz)
    // ---------------------------------------------------------------
    logic [10:0] dg1, dg2;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dg1 <= 11'd0; dg2 <= 11'd0;
        end else begin
            dg1 <= disp_line_gray; dg2 <= dg1;
        end
    end
    logic [10:0] dbin;
    always_comb begin
        dbin[10] = dg2[10];
        for (int i = 9; i >= 0; i--) dbin[i] = dbin[i+1] ^ dg2[i];
    end
    assign dbg_line = dbin;
    wire [10:0] target = (dbin >= 11'd1124) ? 11'd0 : (dbin + 11'd1);

    // quasi-static display slot bases / enables: 2FF per bit into the 125 MHz domain
    logic [29:0] bl1, bl2, br1, br2, bp1, bp2;
    logic        el1, el2, er1, er2, ep1, ep2;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bl1 <= 30'd0; bl2 <= 30'd0; br1 <= 30'h0040_0000; br2 <= 30'h0040_0000;
            bp1 <= 30'h00B0_0000; bp2 <= 30'h00B0_0000;
            el1 <= 1'b0; el2 <= 1'b0; er1 <= 1'b0; er2 <= 1'b0; ep1 <= 1'b0; ep2 <= 1'b0;
        end else begin
            bl1 <= raw_l_base; bl2 <= bl1;
            br1 <= raw_r_base; br2 <= br1;
            bp1 <= pseudo_base; bp2 <= bp1;
            el1 <= en_l; el2 <= el1;
            er1 <= en_r; er2 <= er1;
            ep1 <= en_p; ep2 <= ep1;
        end
    end

    // ---------------------------------------------------------------
    // FSM
    // ---------------------------------------------------------------
    typedef enum logic [2:0] {F_IDLE, F_REG_CHK, F_AR, F_WAIT_R, F_PUSH, F_DONE} fst_t;
    fst_t fst;
    logic [10:0]  cur_line, prepared_line;
    logic [1:0]   reg_idx;
    logic [2:0]   burst_idx;
    logic [2:0]   beat_in_burst;
    logic [7:0]   beat_no;
    logic [255:0] beat_q;
    logic [1:0]   slice;

    // target-line region decode: vcnt 73..552 -> raw rows 0..479,
    // vcnt 603..1082 -> pseudo rows 0..479 (display active starts at vcnt 41)
    logic        act_c;
    logic [8:0]  src_row_c;
    logic [29:0] base_c;
    always_comb begin
        act_c = 1'b0; src_row_c = 9'd0; base_c = bl2;
        case (reg_idx)
            2'd0: if (el2 && cur_line >= 11'd73 && cur_line <= 11'd552) begin
                act_c = 1'b1; src_row_c = cur_line - 11'd73; base_c = bl2;
            end
            2'd1: if (er2 && cur_line >= 11'd73 && cur_line <= 11'd552) begin
                act_c = 1'b1; src_row_c = cur_line - 11'd73; base_c = br2;
            end
            default: if (ep2 && cur_line >= 11'd603 && cur_line <= 11'd1082) begin
                act_c = 1'b1; src_row_c = cur_line - 11'd603; base_c = bp2;
            end
        endcase
    end
    wire [29:0] burst_addr = base_c + ({21'd0, src_row_c} * 30'd1280) +
                             ({27'd0, burst_idx} << 8);

    assign m_axi_arid    = AXI_ID;
    assign m_axi_arlen   = 8'd7;
    assign m_axi_arsize  = 3'd5;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arvalid = (fst == F_AR);
    assign m_axi_araddr  = burst_addr;
    assign m_axi_rready  = (fst == F_WAIT_R);

    assign we_l  = (fst == F_PUSH) && (reg_idx == 2'd0) && (beat_no < 8'd40);
    assign we_r  = (fst == F_PUSH) && (reg_idx == 2'd1) && (beat_no < 8'd40);
    assign we_p  = (fst == F_PUSH) && (reg_idx == 2'd2) && (beat_no < 8'd40);
    assign wbank = cur_line[0];
    assign wa    = {beat_no[5:0], slice};
    assign wd    = beat_q[64*slice +: 64];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fst <= F_IDLE; cur_line <= 11'd0; prepared_line <= 11'h7FF;
            reg_idx <= 2'd0; burst_idx <= 3'd0; beat_in_burst <= 3'd0;
            beat_no <= 8'd0; beat_q <= 256'd0; slice <= 2'd0;
            ready_tog <= 6'd0; err <= 1'b0;
        end else begin
            case (fst)
                F_IDLE: begin
                    if (prepared_line != target) begin
                        cur_line <= target;
                        reg_idx  <= 2'd0;
                        fst      <= F_REG_CHK;
                    end
                end
                F_REG_CHK: begin
                    if (!act_c) begin
                        if (reg_idx == 2'd2) fst <= F_DONE;
                        else reg_idx <= reg_idx + 2'd1;
                    end else begin
                        burst_idx <= 3'd0;
                        fst       <= F_AR;
                    end
                end
                F_AR: begin
                    if (m_axi_arready) begin
                        beat_in_burst <= 3'd0;
                        fst           <= F_WAIT_R;
                    end
                end
                F_WAIT_R: begin
                    if (m_axi_rvalid) begin
                        if (m_axi_rresp != 2'b00) begin
                            err <= 1'b1;
                            fst <= F_IDLE;
                        end else begin
                            beat_q <= m_axi_rdata;
                            beat_no <= {2'b00, burst_idx, beat_in_burst}; // burst_idx*8 + beat (0..39)
                            slice  <= 2'd0;
                            fst    <= F_PUSH;
                        end
                    end
                end
                F_PUSH: begin
                    if (slice == 2'd3) begin
                        if (beat_in_burst == 3'd7) begin
                            if (burst_idx == 3'd4) begin
                                // whole region row written: mark bank ready
                                ready_tog[reg_idx*2 + cur_line[0]] <=
                                    ~ready_tog[reg_idx*2 + cur_line[0]];
                                if (reg_idx == 2'd2) fst <= F_DONE;
                                else begin reg_idx <= reg_idx + 2'd1; fst <= F_REG_CHK; end
                            end else begin
                                burst_idx <= burst_idx + 3'd1;
                                fst       <= F_AR;
                            end
                        end else begin
                            beat_in_burst <= beat_in_burst + 3'd1;
                            fst           <= F_WAIT_R;
                        end
                    end else begin
                        slice <= slice + 2'd1;
                    end
                end
                F_DONE: begin
                    prepared_line <= cur_line;
                    fst           <= F_IDLE;
                end
                default: fst <= F_IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, m_axi_rid, m_axi_rlast, dbg_line[0], burst_addr[1:0]};
    /* verilator lint_on UNUSED */
endmodule
