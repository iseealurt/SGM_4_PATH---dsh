// SGM input DMA (125 MHz AXI4 read master side).
// Reads the 8-bit gray plane of CORR_L and CORR_R in raster order (256-bit
// beats, 32 pixels per beat), pairs left/right bytes into {right,left}
// 16-bit words and pushes them into the async FIFO towards the SGM AXI-Lite
// stream bridge.  Burst length is 1 beat in this first integrated version;
// a 16-beat variant can replace the AR/R FSM without touching the interface.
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
        S_IDLE, S_AR_L, S_R_L, S_AR_R, S_R_R, S_PUSH, S_DONE, S_ERR
    } state_t;
    state_t state;
    logic [13:0] beat_idx;
    logic [5:0]  push_cnt;
    logic [255:0] lcur, rcur;

    assign m_axi_arid    = AXI_ID;
    assign m_axi_arlen   = 8'd0;
    assign m_axi_arsize  = 3'd5;
    assign m_axi_arburst = 2'b01;

    always_comb begin
        m_axi_araddr  = 30'd0;
        m_axi_arvalid = 1'b0;
        m_axi_rready  = 1'b0;
        case (state)
            S_AR_L: begin
                m_axi_arvalid = 1'b1;
                m_axi_araddr  = CORR_L_BASE + {beat_idx, 5'b00000};
            end
            S_R_L: begin
                m_axi_rready = 1'b1;
            end
            S_AR_R: begin
                m_axi_arvalid = 1'b1;
                m_axi_araddr  = CORR_R_BASE + {beat_idx, 5'b00000};
            end
            S_R_R: begin
                m_axi_rready = 1'b1;
            end
            default: ;
        endcase
    end

    assign fifo_push = (state == S_PUSH) && !fifo_full;
    assign fifo_data = {rcur[7:0], lcur[7:0]};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= S_IDLE;
            beat_idx <= 14'd0;
            push_cnt <= 6'd0;
            lcur     <= 256'd0;
            rcur     <= 256'd0;
            busy     <= 1'b0;
            done     <= 1'b0;
            err      <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        busy     <= 1'b1;
                        err      <= 1'b0;
                        beat_idx <= 14'd0;
                        state    <= S_AR_L;
                    end
                end
                S_AR_L: if (m_axi_arready) state <= S_R_L;
                S_R_L: if (m_axi_rvalid) begin
                    if (m_axi_rresp != 2'b00 || !m_axi_rlast) begin
                        err   <= 1'b1;
                        state <= S_ERR;
                    end else begin
                        lcur  <= m_axi_rdata;
                        state <= S_AR_R;
                    end
                end
                S_AR_R: if (m_axi_arready) state <= S_R_R;
                S_R_R: if (m_axi_rvalid) begin
                    if (m_axi_rresp != 2'b00 || !m_axi_rlast) begin
                        err   <= 1'b1;
                        state <= S_ERR;
                    end else begin
                        rcur     <= m_axi_rdata;
                        push_cnt <= 6'd0;
                        state    <= S_PUSH;
                    end
                end
                S_PUSH: if (!fifo_full) begin
                    lcur <= {8'd0, lcur[255:8]};
                    rcur <= {8'd0, rcur[255:8]};
                    if (push_cnt == 6'd31) begin
                        if (beat_idx == 14'(BEATS-1)) begin
                            busy  <= 1'b0;
                            done  <= 1'b1;
                            state <= S_DONE;
                        end else begin
                            beat_idx <= beat_idx + 14'd1;
                            state    <= S_AR_L;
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
endmodule
