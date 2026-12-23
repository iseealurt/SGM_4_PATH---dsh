// SGM output result sink (125 MHz side of the output async FIFO).
// First integrated version: consumes exactly 307200 64-bit result words per
// frame, counts them and keeps the last word for debug observation.  Pseudo
// colour conversion / DDR write-back is a separate later block; keeping the
// FIFO drained here proves the SGM AXI-Lite output stream up to the 125 MHz
// domain without back-pressuring the core.
module soc_sgm_out_sink #(
    parameter int TOTAL_WORDS = 307200
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic        r_valid,
    input  logic [63:0] r_data,
    output logic        r_pop,
    output logic        busy,
    output logic        done,
    output logic        err,
    output logic [63:0] last_word,
    output logic [18:0] count
);
    assign r_pop = busy && r_valid && (count < 19'(TOTAL_WORDS));

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy      <= 1'b0;
            done      <= 1'b0;
            err       <= 1'b0;
            last_word <= 64'd0;
            count     <= 19'd0;
        end else begin
            done <= 1'b0;
            if (start) begin
                busy  <= 1'b1;
                count <= 19'd0;
                err   <= 1'b0;
            end else if (r_pop) begin
                last_word <= r_data;
                count     <= count + 19'd1;
                if (count == 19'(TOTAL_WORDS-1)) begin
                    busy <= 1'b0;
                    done <= 1'b1;
                end
            end
        end
    end
endmodule
