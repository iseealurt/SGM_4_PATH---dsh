// Compile/synthesis probe top for the SoC UART blocks: echoes each received byte.
module soc_uart_echo_top #(
    parameter integer CLK_HZ = 27_000_000,
    parameter integer BAUD   = 115_200
) (
    input  logic sys_clk,
    input  logic sys_rst_n,
    input  logic uart_rxd,
    output logic uart_txd,
    output logic uart_busy,
    output logic uart_framing_error
);
    logic [7:0] rx_data;
    logic       rx_valid, rx_busy;
    logic       tx_busy, tx_done;
    soc_uart_rx #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) u_rx (
        .clk(sys_clk), .rst_n(sys_rst_n), .rxd(uart_rxd), .data(rx_data),
        .valid(rx_valid), .busy(rx_busy), .framing_error(uart_framing_error)
    );
    soc_uart_tx #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) u_tx (
        .clk(sys_clk), .rst_n(sys_rst_n), .start(rx_valid), .data(rx_data),
        .txd(uart_txd), .busy(tx_busy), .done(tx_done)
    );
    assign uart_busy = tx_busy | rx_busy;
endmodule
