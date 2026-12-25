// SGM input DMA (125 MHz AXI4 read master side).
//
// Reads the 8-bit gray plane of CORR_L and CORR_R in raster order (256-bit
// beats, 32 pixels per beat), pairs left/right bytes into {right,left} 16-bit
// words and pushes them into the async FIFO towards the SGM AXI-Lite stream
// bridge.
//
// Performance: each AR is an 8-beat INCR burst (ARLEN=7, 256 B). A burst of 8
// beats covers 256 pixels; left and right bursts are buffered in lbuf/rbuf and
// then pushed as 256 pixel-pairs. This reduces the number of AR transactions
// per frame from 19200 (two single-beat reads per 32 px) to 2400 (two 8-beat
// bursts per 256 px).
//
// AXI4 4 KB rule: CORR_L_BASE / CORR_R_BASE are 4 KB aligned; every group is
// 256 bytes (= 8 beats x 32 B) and starts at a 256-byte aligned address, so no
// 256-byte burst can cross a 4 KB boundary. BEATS (9600) must be a multiple of 8
// for this first integrated version (307200 bytes = 1200 groups).
module soc_sgm_in_dma #(
    parameter logic [29:0] CORR_L_BASE = 30'h0080_0000,
    parameter logic [29:0] CORR_R_BASE = 30'h0088_0000,
    parameter int          BEATS       = 9600,       // 307200 bytes / 32
    parameter logic [7:0]  AXI_ID      = 8'h11
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    output logic         busy,
    output logic         done,
    output logic         err,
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
    // pixel-pair FIFO write side
    output logic         fifo_push,
    output logic [15:0]  fifo_data,
    input  logic         fifo_full
);
    typedef enum logic [2:0] {
        S_IDLE, S_ARB_L, S_RB_L, S_ARB_R, S_RB_R, S_PUSH, S_DONE, S_ERR
    } state_t;
    state_t state;
    logic [13:0] beat_idx;     // 32-byte beat index, multiples of 8 at burst start
    logic [2:0]  beat_in_burst;
    logic [2:0]  push_beat;
    logic [5:0]  push_cnt;
    logic [255:0] lbuf [0:7];
    logic [255:0] rbuf [0:7];
    logic [255:0] lcur, rcur;

    assign m_axi_arid    = AXI_ID;
    assign m_axi_arlen   = 8'd7;
    assign m_axi_arsize  = 3'd5;
    assign m_axi_arburst = 2'b01;

    always_comb begin
        m_axi_araddr  = 30'd0;
        m_axi_arvalid = 1'b0;
        m_axi_rready  = 1'b0;
        case (state)
            S_ARB_L: begin
                m_axi_arvalid = 1'b1;
                // beat_idx is a multiple of 8 here; byte offset = group*256
                m_axi_araddr  = CORR_L_BASE + {beat_idx[13:3], 8'b00000000};
            end
            S_RB_L: m_axi_rready = 1'b1;
            S_ARB_R: begin
                m_axi_arvalid = 1'b1;
                m_axi_araddr  = CORR_R_BASE + {beat_idx[13:3], 8'b00000000};
            end
            S_RB_R: m_axi_rready = 1'b1;
            default: ;
        endcase
    end

    assign fifo_push = (state == S_PUSH) && !fifo_full;
    assign fifo_data = {rcur[7:0], lcur[7:0]};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= S_IDLE;
            beat_idx      <= 14'd0;
            beat_in_burst <= 3'd0;
            push_beat     <= 3'd0;
            push_cnt      <= 6'd0;
            lcur          <= 256'd0;
            rcur          <= 256'd0;
            busy          <= 1'b0;
            done          <= 1'b0;
            err           <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        busy          <= 1'b1;
                        err           <= 1'b0;
                        beat_idx      <= 14'd0;
                        beat_in_burst <= 3'd0;
                        push_beat     <= 3'd0;
                        push_cnt      <= 6'd0;
                        state         <= S_ARB_L;
                    end
                end
                S_ARB_L: if (m_axi_arready) begin
                    beat_in_burst <= 3'd0;
                    state <= S_RB_L;
                end
                S_RB_L: if (m_axi_rvalid) begin
                    lbuf[beat_in_burst] <= m_axi_rdata;
                    if (m_axi_rresp != 2'b00) begin
                        err <= 1'b1;
                        state <= S_ERR;
                    end else if (m_axi_rlast) begin
                        if (beat_in_burst != 3'd7) begin
                            err <= 1'b1;
                            state <= S_ERR;
                        end else begin
                            beat_in_burst <= 3'd0;
                            state <= S_ARB_R;
                        end
                    end else if (beat_in_burst == 3'd7) begin
                        err <= 1'b1;
                        state <= S_ERR;
                    end else begin
                        beat_in_burst <= beat_in_burst + 3'd1;
                    end
                end
                S_ARB_R: if (m_axi_arready) begin
                    beat_in_burst <= 3'd0;
                    state <= S_RB_R;
                end
                S_RB_R: if (m_axi_rvalid) begin
                    rbuf[beat_in_burst] <= m_axi_rdata;
                    if (m_axi_rresp != 2'b00) begin
                        err <= 1'b1;
                        state <= S_ERR;
                    end else if (m_axi_rlast) begin
                        if (beat_in_burst != 3'd7) begin
                            err <= 1'b1;
                            state <= S_ERR;
                        end else begin
                            lcur      <= lbuf[0];
                            rcur      <= rbuf[0];
                            push_beat <= 3'd0;
                            push_cnt  <= 6'd0;
                            state     <= S_PUSH;
                        end
                    end else if (beat_in_burst == 3'd7) begin
                        err <= 1'b1;
                        state <= S_ERR;
                    end else begin
                        beat_in_burst <= beat_in_burst + 3'd1;
                    end
                end
                S_PUSH: if (!fifo_full) begin
                    lcur <= {8'd0, lcur[255:8]};
                    rcur <= {8'd0, rcur[255:8]};
                    if (push_cnt == 6'd31) begin
                        push_cnt <= 6'd0;
                        if (push_beat == 3'd7) begin
                            push_beat <= 3'd0;
                            if (beat_idx == 14'(BEATS-8)) begin
                                busy  <= 1'b0;
                                done  <= 1'b1;
                                state <= S_DONE;
                            end else begin
                                beat_idx      <= beat_idx + 14'd8;
                                beat_in_burst <= 3'd0;
                                state         <= S_ARB_L;
                            end
                        end else begin
                            push_beat <= push_beat + 3'd1;
                            lcur      <= lbuf[push_beat + 3'd1];
                            rcur      <= rbuf[push_beat + 3'd1];
                        end
                    end else begin
                        push_cnt <= push_cnt + 6'd1;
                    end
                end
                S_DONE: state <= S_IDLE;
                S_ERR: begin
                    busy  <= 1'b0;
                    state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused_ok;
    assign _unused_ok = &{1'b0, m_axi_rid};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
