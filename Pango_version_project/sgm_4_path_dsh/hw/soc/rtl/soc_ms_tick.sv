// Millisecond time base (SOC_SPEC 7.3): 1-cycle tick every 1 ms and a free
// running 32-bit timestamp_ms counter in the 125 MHz system domain.
module soc_ms_tick #(
    parameter int unsigned CLK_HZ = 125_000_000
) (
    input  logic        clk,
    input  logic        rst_n,
    output logic        tick,
    output logic [31:0] timestamp_ms
);
    localparam int unsigned DIV = CLK_HZ / 1000;
    localparam logic [19:0] DIV_LAST = DIV - 1;
    logic [19:0] cnt;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt <= 20'd0; tick <= 1'b0; timestamp_ms <= 32'd0;
        end else if (cnt == DIV_LAST) begin
            cnt <= 20'd0;
            tick <= 1'b1;
            timestamp_ms <= timestamp_ms + 32'd1;
        end else begin
            cnt <= cnt + 20'd1;
            tick <= 1'b0;
        end
    end
endmodule
