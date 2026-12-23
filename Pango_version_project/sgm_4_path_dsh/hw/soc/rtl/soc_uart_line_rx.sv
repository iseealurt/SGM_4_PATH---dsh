// UART ASCII line assembler for the v1 command channel.
// Lines end on LF or CR (CRLF is treated as one terminator). Max 64 bytes including newline.
module soc_uart_line_rx (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         rx_valid,
    input  logic [7:0]   rx_data,
    output logic         line_valid,
    output logic         line_overflow,
    output logic [6:0]   line_len,
    output logic [8*64-1:0] line_data
);
    logic [6:0] count;
    logic       over;
    logic [8*64-1:0] line_buf;
    wire is_eol = (rx_data == 8'h0A) || (rx_data == 8'h0D);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            count <= 7'd0; over <= 1'b0; line_buf <= '0;
            line_valid <= 1'b0; line_overflow <= 1'b0; line_len <= 7'd0; line_data <= '0;
        end else begin
            line_valid <= 1'b0; line_overflow <= 1'b0;
            if (rx_valid) begin
                if (is_eol) begin
                    if (count != 7'd0) begin
                        if (over) line_overflow <= 1'b1;
                        else begin
                            line_valid <= 1'b1; line_len <= count; line_data <= line_buf;
                        end
                    end
                    count <= 7'd0; over <= 1'b0; line_buf <= '0;
                end else if (count == 7'd63) begin
                    over <= 1'b1;
                end else begin
                    // Store upper-case ASCII; digits, '=', '?', '-' pass through unchanged.
                    if ((rx_data >= 8'h61) && (rx_data <= 8'h7A)) line_buf[count*8 +: 8] <= rx_data - 8'h20;
                    else line_buf[count*8 +: 8] <= rx_data;
                    count <= count + 7'd1;
                end
            end
        end
    end
endmodule
