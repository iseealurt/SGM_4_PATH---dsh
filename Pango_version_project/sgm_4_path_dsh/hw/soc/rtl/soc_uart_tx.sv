// 8N1 UART transmitter for the SoC control link. One start pulse accepts one byte.
module soc_uart_tx #(
    parameter integer CLK_HZ = 27_000_000,
    parameter integer BAUD   = 115_200
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       start,
    input  logic [7:0] data,
    output logic       txd,
    output logic       busy,
    output logic       done
);
    localparam integer DIV = (CLK_HZ + BAUD/2) / BAUD;
    localparam integer CW  = $clog2(DIV);
    logic [CW-1:0] cnt;
    logic [3:0]    bitno;
    logic [7:0]    shreg;
    assign busy = (bitno != 4'd0);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            txd <= 1'b1; done <= 1'b0; cnt <= '0; bitno <= 4'd0; shreg <= 8'd0;
        end else begin
            done <= 1'b0;
            if (bitno == 4'd0) begin
                txd <= 1'b1;
                if (start) begin shreg <= data; bitno <= 4'd1; cnt <= '0; txd <= 1'b0; end
            end else if (cnt == CW'(DIV-1)) begin
                cnt <= '0;
                case (bitno)
                    4'd1,4'd2,4'd3,4'd4,4'd5,4'd6,4'd7,4'd8: begin
                        txd <= shreg[0]; shreg <= {1'b0, shreg[7:1]}; bitno <= bitno + 4'd1;
                    end
                    4'd9: begin txd <= 1'b1; bitno <= 4'd10; end
                    default: begin txd <= 1'b1; bitno <= 4'd0; done <= 1'b1; end
                endcase
            end else cnt <= cnt + CW'(1);
        end
    end
endmodule
