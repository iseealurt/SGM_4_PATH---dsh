// DDR bring-up init master (125 MHz AXI4 write master, 256-bit).
// After DDR init it zero-fills the CORR_L / CORR_R gray and rect_valid mask
// planes (a deterministic all-zero input for the first SGM bring-up frame).
// It also acts as the second AXI4 master on the SoC interconnect, so the
// arbitration path is really exercised by two independent masters.
module soc_ddr_fill_master #(
    parameter logic [29:0] CORR_L_BASE = 30'h0080_0000,
    parameter logic [29:0] CORR_R_BASE = 30'h0088_0000,
    parameter logic [29:0] MASK_OFFSET = 30'h0004_B000,
    parameter logic [7:0]  AXI_ID      = 8'h22
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    output logic         busy,
    output logic         done,
    output logic         err,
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
    typedef enum logic [2:0] {F_IDLE, F_AW, F_W, F_B, F_DONE, F_ERR} state_t;
    state_t state;
    logic [1:0]  seg;        // 0=L gray, 1=L mask, 2=R gray, 3=R mask
    logic [13:0] beat_cnt;   // beats already written in this segment
    logic [3:0]  beat;
    logic [13:0] seg_beats;

    always_comb begin
        case (seg)
            2'd0: seg_beats = 14'd9600;
            2'd1: seg_beats = 14'd1200;
            2'd2: seg_beats = 14'd9600;
            default: seg_beats = 14'd1200;
        endcase
    end

    logic [29:0] seg_base;
    always_comb begin
        case (seg)
            2'd0: seg_base = CORR_L_BASE;
            2'd1: seg_base = CORR_L_BASE + MASK_OFFSET;
            2'd2: seg_base = CORR_R_BASE;
            default: seg_base = CORR_R_BASE + MASK_OFFSET;
        endcase
    end

    assign m_axi_awid    = AXI_ID;
    assign m_axi_awlen   = 8'd15;
    assign m_axi_awsize  = 3'd5;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awaddr  = seg_base + {beat_cnt, 5'b00000};
    assign m_axi_awvalid = (state == F_AW);
    assign m_axi_wdata   = 256'd0;
    assign m_axi_wstrb   = 32'hFFFF_FFFF;
    assign m_axi_wlast   = (beat == 4'd15);
    assign m_axi_wvalid  = (state == F_W);
    assign m_axi_bready  = (state == F_B);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= F_IDLE;
            seg      <= 2'd0;
            beat_cnt <= 14'd0;
            beat     <= 4'd0;
            busy     <= 1'b0;
            done     <= 1'b0;
            err      <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                F_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        busy     <= 1'b1;
                        err      <= 1'b0;
                        seg      <= 2'd0;
                        beat_cnt <= 14'd0;
                        beat     <= 4'd0;
                        state    <= F_AW;
                    end
                end
                F_AW: if (m_axi_awready) begin
                    beat  <= 4'd0;
                    state <= F_W;
                end
                F_W: if (m_axi_wready) begin
                    if (beat == 4'd15)
                        state <= F_B;
                    else
                        beat <= beat + 4'd1;
                end
                F_B: if (m_axi_bvalid) begin
                    if (m_axi_bresp != 2'b00) begin
                        err   <= 1'b1;
                        state <= F_ERR;
                    end else if (beat_cnt == seg_beats - 14'd16) begin
                        beat_cnt <= 14'd0;
                        if (seg == 2'd3) begin
                            busy  <= 1'b0;
                            done  <= 1'b1;
                            state <= F_DONE;
                        end else begin
                            seg   <= seg + 2'd1;
                            state <= F_AW;
                        end
                    end else begin
                        beat_cnt <= beat_cnt + 14'd16;
                        state    <= F_AW;
                    end
                end
                F_DONE: state <= F_IDLE;
                F_ERR:  begin busy <= 1'b0; state <= F_IDLE; end
                default: state <= F_IDLE;
            endcase
        end
    end
endmodule
