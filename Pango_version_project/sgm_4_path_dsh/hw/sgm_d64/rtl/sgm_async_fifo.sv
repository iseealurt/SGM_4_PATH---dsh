//============================================================================
// Gray-pointer asynchronous FIFO with an official dual-clock Pango SDPRAM.
// Registered full/empty, registered-read interface.  The FWFT wrapper below
// adds a one-word read prefetch so downstream logic can use valid/ready.
//============================================================================
module sgm_async_fifo #(
    parameter int DW = 16,
    parameter int AW = 9
)(
    input  logic          wr_clk,
    input  logic          wr_rst_n,
    input  logic          wr_en,
    input  logic [DW-1:0] wr_data,
    output logic          wr_full,

    input  logic          rd_clk,
    input  logic          rd_rst_n,
    input  logic          rd_en,
    output logic          rd_valid,
    output logic [DW-1:0] rd_data,
    output logic          rd_empty
);
    localparam int PTR = AW + 1;
    logic [PTR-1:0] wr_bin, wr_gray, rd_bin, rd_gray;
    logic [PTR-1:0] wr_gray_s1, wr_gray_s2;
    logic [PTR-1:0] rd_gray_s1, rd_gray_s2;
    logic wr_full_r, rd_empty_r, rd_valid_r;
    logic wr_inc, rd_inc;
    logic [PTR-1:0] wr_bin_nxt, wr_gray_nxt, rd_bin_nxt, rd_gray_nxt;
    logic wr_full_nxt, rd_empty_nxt;

    assign wr_full  = wr_full_r;
    assign rd_empty = rd_empty_r;
    assign rd_valid = rd_valid_r;
    assign wr_inc   = wr_en && !wr_full_r;
    assign rd_inc   = rd_en && !rd_empty_r;

    assign wr_bin_nxt  = wr_bin + {{(PTR-1){1'b0}}, wr_inc};
    assign wr_gray_nxt = (wr_bin_nxt >> 1) ^ wr_bin_nxt;
    assign rd_bin_nxt  = rd_bin + {{(PTR-1){1'b0}}, rd_inc};
    assign rd_gray_nxt = (rd_bin_nxt >> 1) ^ rd_bin_nxt;

    assign wr_full_nxt  = (wr_gray_nxt == {~rd_gray_s2[PTR-1:PTR-2], rd_gray_s2[PTR-3:0]});
    assign rd_empty_nxt = (rd_gray_nxt == wr_gray_s2);

    always_ff @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            wr_bin      <= {PTR{1'b0}};
            wr_gray     <= {PTR{1'b0}};
            wr_full_r   <= 1'b0;
            rd_gray_s1  <= {PTR{1'b0}};
            rd_gray_s2  <= {PTR{1'b0}};
        end else begin
            wr_bin    <= wr_bin_nxt;
            wr_gray   <= wr_gray_nxt;
            wr_full_r <= wr_full_nxt;
            rd_gray_s1 <= rd_gray;
            rd_gray_s2 <= rd_gray_s1;
        end
    end

    always_ff @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            rd_bin      <= {PTR{1'b0}};
            rd_gray     <= {PTR{1'b0}};
            rd_empty_r  <= 1'b1;
            rd_valid_r  <= 1'b0;
            wr_gray_s1  <= {PTR{1'b0}};
            wr_gray_s2  <= {PTR{1'b0}};
        end else begin
            rd_bin     <= rd_bin_nxt;
            rd_gray    <= rd_gray_nxt;
            rd_empty_r <= rd_empty_nxt;
            rd_valid_r <= rd_inc;
            wr_gray_s1 <= wr_gray;
            wr_gray_s2 <= wr_gray_s1;
        end
    end

    sgm_pango_ram_2clk #(.WIDTH(DW), .AW(AW)) u_mem (
        .wr_clk   (wr_clk),
        .wr_rst_n (wr_rst_n),
        .we       (wr_inc),
        .wa       (wr_bin[AW-1:0]),
        .wd       (wr_data),
        .rd_clk   (rd_clk),
        .rd_rst_n (rd_rst_n),
        .ra       (rd_bin[AW-1:0]),
        .rd       (rd_data)
    );
endmodule

// First-word-fall-through read wrapper.
module sgm_async_fifo_fwft #(
    parameter int DW = 16,
    parameter int AW = 9
)(
    input  logic          wr_clk,
    input  logic          wr_rst_n,
    input  logic          wr_en,
    input  logic [DW-1:0] wr_data,
    output logic          wr_full,

    input  logic          rd_clk,
    input  logic          rd_rst_n,
    output logic          rd_valid,
    output logic [DW-1:0] rd_data,
    input  logic          rd_pop
);
    logic core_empty, core_rd_valid, core_rd_en;
    logic [DW-1:0] core_rd_data;
    logic buf_valid, pending;
    logic [DW-1:0] buf_data;

    assign core_rd_en = !buf_valid && !pending && !core_empty;
    assign rd_valid   = buf_valid;
    assign rd_data    = buf_data;

    always_ff @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            buf_valid <= 1'b0;
            pending   <= 1'b0;
            buf_data  <= {DW{1'b0}};
        end else begin
            if (pending && core_rd_valid) begin
                buf_data  <= core_rd_data;
                buf_valid <= 1'b1;
                pending   <= 1'b0;
            end
            if (core_rd_en)
                pending <= 1'b1;
            if (rd_pop && buf_valid)
                buf_valid <= 1'b0;
        end
    end

    sgm_async_fifo #(.DW(DW), .AW(AW)) u_fifo (
        .wr_clk   (wr_clk),
        .wr_rst_n (wr_rst_n),
        .wr_en    (wr_en),
        .wr_data  (wr_data),
        .wr_full  (wr_full),
        .rd_clk   (rd_clk),
        .rd_rst_n (rd_rst_n),
        .rd_en    (core_rd_en),
        .rd_valid (core_rd_valid),
        .rd_data  (core_rd_data),
        .rd_empty (core_empty)
    );
endmodule
