// Toggle-based single-cycle event pulse synchroniser (src clock -> dst clock).
// Each source pulse flips a toggle in the source domain; the destination
// synchronises the toggle through three flops and emits a one-cycle pulse on
// every change.  Source pulses must be at least one source clock wide and at
// least two destination clocks apart.
module soc_event_sync #(
    parameter int N = 1
) (
    input  logic         clk_src,
    input  logic         rst_src_n,
    input  logic [N-1:0] src_pulse,
    input  logic         clk_dst,
    input  logic         rst_dst_n,
    output logic [N-1:0] dst_pulse
);
    logic [N-1:0] t;
    always_ff @(posedge clk_src or negedge rst_src_n) begin
        if (!rst_src_n) t <= '0;
        else            t <= t ^ src_pulse;
    end
    logic [N-1:0] s1, s2, s3;
    always_ff @(posedge clk_dst or negedge rst_dst_n) begin
        if (!rst_dst_n) begin s1 <= '0; s2 <= '0; s3 <= '0; end
        else begin s1 <= t; s2 <= s1; s3 <= s2; end
    end
    assign dst_pulse = s2 ^ s3;
endmodule
