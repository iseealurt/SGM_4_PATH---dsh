//============================================================================
// Module Name: signal_sync
// Description : Pulse synchronizer used by sgm_data_engine.
//               A rising edge on sig_unsync (signal_clk domain) is captured
//               as a level, double-flopped into sys_clk domain, and re-timed
//               to a pulse of SIG_RATE sys_clk cycles on sig_synced.
//               A handshake clears the source level.
// SystemVerilog migration of signal_sync.v: module/port/parameter names and
// CDC handshake behaviour unchanged.
//============================================================================
module signal_sync #(
    parameter int SIG_RATE = 10
)(
    input   logic           sys_clk     ,
    input   logic           rst_n       ,
    input   logic           signal_clk  ,
    input   logic           sig_unsync  ,
    output  logic           sig_synced
);

    localparam int SIG_CNT_WIDTH = $clog2(SIG_RATE + 1);

    // ---------------- source clock domain : level capture -----------------
    logic           unsync_d;
    logic           level_s;
    logic   [1:0]   ack_meta;

    logic           ack_unsync_async;   // asserted in sys_clk domain
    logic           ack_synced;
    assign ack_synced = ack_meta[1];

    always_ff @(posedge signal_clk or negedge rst_n) begin
        if (!rst_n) begin
            unsync_d <= 1'b0;
            level_s  <= 1'b0;
            ack_meta <= 2'b00;
        end
        else begin
            ack_meta <= {ack_meta[0], ack_unsync_async};
            unsync_d <= sig_unsync;
            if (sig_unsync && !unsync_d) begin
                level_s <= 1'b1;
            end
            else if (ack_synced) begin
                level_s <= 1'b0;
            end
        end
    end

    // ---------------- destination clock domain : pulse generation ----------
    logic   [1:0]               level_meta;
    logic                       level_d;
    logic                       active;
    logic   [SIG_CNT_WIDTH-1:0] pulse_cnt;

    always_ff @(posedge sys_clk or negedge rst_n) begin
        if (!rst_n) begin
            level_meta       <= 2'b00;
            level_d          <= 1'b0;
            active           <= 1'b0;
            pulse_cnt        <= {SIG_CNT_WIDTH{1'b0}};
            sig_synced       <= 1'b0;
            ack_unsync_async <= 1'b0;
        end
        else begin
            level_meta <= {level_meta[0], level_s};
            level_d    <= level_meta[1];

            ack_unsync_async <= 1'b0;

            if (!active && level_meta[1] && !level_d) begin
                // synchronized rising edge -> start pulse
                active     <= 1'b1;
                pulse_cnt  <= {SIG_CNT_WIDTH{1'b0}};
                sig_synced <= 1'b1;
            end
            else if (active) begin
                if (pulse_cnt == SIG_RATE - 1'b1) begin
                    active            <= 1'b0;
                    sig_synced        <= 1'b0;
                    ack_unsync_async  <= 1'b1;
                end
                else begin
                    pulse_cnt  <= pulse_cnt + 1'b1;
                    sig_synced <= 1'b1;
                end
            end
        end
    end

endmodule
