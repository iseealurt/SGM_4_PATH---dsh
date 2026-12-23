// 8N1 UART receiver for the SoC control link, mid-bit sampling.
module soc_uart_rx #(
    parameter integer CLK_HZ = 27_000_000,
    parameter integer BAUD   = 115_200
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       rxd,
    output logic [7:0] data,
    output logic       valid,
    output logic       busy,
    output logic       framing_error
);
    localparam integer DIV = (CLK_HZ + BAUD/2) / BAUD;
    localparam integer CW  = $clog2(DIV);
    logic [1:0]    sync;
    logic          prev, fall;
    logic [CW-1:0] cnt;
    logic [3:0]    bitno;
    logic [7:0]    shreg;
    assign fall = prev & ~sync[1];
    assign busy = (bitno != 4'd0);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync <= 2'b11; prev <= 1'b1; cnt <= '0; bitno <= 4'd0; shreg <= 8'd0;
            data <= 8'd0; valid <= 1'b0; framing_error <= 1'b0;
        end else begin
            sync <= {sync[0], rxd}; prev <= sync[1];
            valid <= 1'b0; framing_error <= 1'b0;
            if (bitno == 4'd0) begin
                if (fall) begin cnt <= CW'(DIV/2 - 1); bitno <= 4'd1; end
            end else if (cnt == '0) begin
                cnt <= CW'(DIV-1);
                case (bitno)
                    4'd1: begin // confirmed start bit at mid-bit
                        if (sync[1] !== 1'b0) bitno <= 4'd0;
                        else bitno <= 4'd2;
                    end
                    4'd2,4'd3,4'd4,4'd5,4'd6,4'd7,4'd8,4'd9: begin
                        shreg <= {sync[1], shreg[7:1]}; bitno <= bitno + 4'd1;
                    end
                    4'd10: begin // stop bit sampled at mid-bit
                        data <= shreg; valid <= sync[1]; framing_error <= ~sync[1]; bitno <= 4'd0;
                    end
                    default: bitno <= 4'd0;
                endcase
            end else cnt <= cnt - CW'(1);
        end
    end
endmodule
