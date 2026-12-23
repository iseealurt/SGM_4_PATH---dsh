// Asynchronous assertion, two-flop synchronous de-assertion for each SoC clock domain.
module soc_reset_sync (
    input  logic clk,
    input  logic arst_n,
    output logic rst_n
);
    logic [1:0] sync;
    always_ff @(posedge clk or negedge arst_n) begin
        if (!arst_n) sync <= 2'b00;
        else         sync <= {sync[0], 1'b1};
    end
    assign rst_n = sync[1];
endmodule
