//============================================================================
// census_5x5_stream.sv
// Streaming dual-camera 5x5 census transform.
//
//   * Input : one raw gray pair per accepted beat, raster order
//             in_data[7:0]  = left  gray
//             in_data[15:8] = right gray
//   * Output: paired 24-bit census words, strictly raster ordered, W*H pairs
//             per frame.  Both cameras have identical latency.
//   * 5x5 window (row major p11..p55), centre p33 excluded:
//             bit23 = (p11 > p33) ... bit0 = (p55 > p33), strict '>'
//             (identical to MATLAB census_5x5_ref and RTL census_5x5)
//   * Outer 2 rows / outer 2 columns are forced to census = 0.
//   * Frame tail: the last two rows/columns are emitted (as boundary zeros);
//     exactly W*H output pairs are produced, no more and no less.
//   * valid/ready on both ports: stalls are lossless.  The 5-line ring
//     buffer is protected against overwrite while the read side is stalled.
//
// Implementation: behavioural line buffers (5 rows x W x 8 bit per camera,
// no vendor IP), a raster output scheduler that inserts the boundary zeros,
// and a combinational 5x5 window read.  Throughput up to 1 pixel/cycle.
//============================================================================
module census_5x5_stream #(
    parameter int IMG_WIDTH  = 640,
    parameter int IMG_HEIGHT = 480
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        frame_start,   // 1-cycle pulse: start a new frame
    input  logic        abort,         // 1-cycle pulse: clear frame state
    input  logic        in_valid,
    output logic        in_ready,
    input  logic [15:0] in_data,       // {right_gray, left_gray}
    output logic        out_valid,
    input  logic        out_ready,
    output logic [23:0] out_l_census,
    output logic [23:0] out_r_census
);

    localparam int TOTAL = IMG_WIDTH * IMG_HEIGHT;

    // ------------------------------------------------------------------
    // 5-row ring line buffers per camera (row slot = row % 5)
    // ------------------------------------------------------------------
    logic [7:0] lb_l [0:4][0:IMG_WIDTH-1];
    logic [7:0] lb_r [0:4][0:IMG_WIDTH-1];

    int unsigned in_row, in_col;      // next input pixel position
    int unsigned out_row, out_col;    // next output centre position
    int unsigned in_total, out_total; // accepted input / emitted output count
    logic [2:0]  in_slot, out_slot;   // row % 5 ring slot of in_row / out_row
    logic        active;              // frame started and not aborted

    // ------------------------------------------------------------------
    // Ring slot helper: (base + offset) mod 5 for offset in [-2, +2]
    // ------------------------------------------------------------------
    function automatic logic [2:0] slot_add(input logic [2:0] base, input integer offset);
        integer v;
        begin
            v = {29'd0, base} + offset;
            if (v < 0) v = v + 5;
            if (v < 0) v = v + 5;
            if (v >= 5) v = v - 5;
            if (v >= 5) v = v - 5;
            slot_add = v[2:0];
        end
    endfunction

    // ------------------------------------------------------------------
    // Input flow control.
    // Accepting pixel (in_row, in_col) writes slot in_row % 5, overwriting
    // row in_row-5.  That old row is still needed by output centres up to
    // row in_row-3; it is safe once the output has reached row in_row-2.
    // Rows 0..4 have no old contents to protect.
    // ------------------------------------------------------------------
    always_comb begin
        if (in_row < 5)
            in_ready = active && (in_total < TOTAL) && !abort;
        else
            in_ready = active && (in_total < TOTAL) && !abort && ((out_row + 2) >= in_row);
    end

    // ------------------------------------------------------------------
    // Output availability.  Centre (r,c) needs input pixels through
    // (min(r+2,H-1), min(c+2,W-1)); this also makes the final outputs wait
    // for the last input pixel, so the frame tail is complete before the
    // last pixel is emitted.  Boundary centres are always census = 0 but
    // still follow the same pacing.
    // ------------------------------------------------------------------
    int unsigned req_row, req_col, req_idx;
    logic        interior;
    logic        out_avail;

    always_comb begin
        req_row = ((out_row + 2) < IMG_HEIGHT) ? (out_row + 2) : (IMG_HEIGHT - 1);
        req_col = ((out_col + 2) < IMG_WIDTH)  ? (out_col + 2) : (IMG_WIDTH - 1);
        req_idx = req_row * IMG_WIDTH + req_col;
        out_avail = (in_total > req_idx);
        interior  = (out_row >= 2) && ((out_row + 2) < IMG_HEIGHT) &&
                    (out_col >= 2) && ((out_col + 2) < IMG_WIDTH);
        out_valid = active && (out_total < TOTAL) && out_avail && !abort;
    end

    // ------------------------------------------------------------------
    // Combinational 5x5 window read for the current output centre.
    // ------------------------------------------------------------------
    integer     dr, dc, bit_idx;
    logic [2:0] srow;
    logic [7:0] center_l, center_r;
    logic [23:0] census_l_c, census_r_c;

    always_comb begin
        census_l_c = 24'd0;
        census_r_c = 24'd0;
        center_l   = 8'd0;
        center_r   = 8'd0;
        bit_idx    = 23;
        srow       = 3'd0;
        if (interior) begin
            center_l = lb_l[out_slot][out_col];
            center_r = lb_r[out_slot][out_col];
            for (dr = -2; dr <= 2; dr = dr + 1) begin
                srow = slot_add(out_slot, dr);
                for (dc = -2; dc <= 2; dc = dc + 1) begin
                    if (!((dr == 0) && (dc == 0))) begin
                        census_l_c[bit_idx] = (lb_l[srow][out_col + dc] > center_l);
                        census_r_c[bit_idx] = (lb_r[srow][out_col + dc] > center_r);
                        bit_idx = bit_idx - 1;
                    end
                end
            end
        end
    end

    assign out_l_census = census_l_c;
    assign out_r_census = census_r_c;

    // ------------------------------------------------------------------
    // Sequential state: input write side + output read side (independent
    // handshakes so either side may stall without losing data).
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active    <= 1'b0;
            in_row    <= 0;
            in_col    <= 0;
            out_row   <= 0;
            out_col   <= 0;
            in_total  <= 0;
            out_total <= 0;
            in_slot   <= 3'd0;
            out_slot  <= 3'd0;
        end else if (abort) begin
            active    <= 1'b0;
            in_row    <= 0;
            in_col    <= 0;
            out_row   <= 0;
            out_col   <= 0;
            in_total  <= 0;
            out_total <= 0;
            in_slot   <= 3'd0;
            out_slot  <= 3'd0;
        end else if (frame_start) begin
            active    <= 1'b1;
            in_row    <= 0;
            in_col    <= 0;
            out_row   <= 0;
            out_col   <= 0;
            in_total  <= 0;
            out_total <= 0;
            in_slot   <= 3'd0;
            out_slot  <= 3'd0;
        end else begin
            if (in_valid && in_ready) begin
                lb_l[in_slot][in_col] <= in_data[7:0];
                lb_r[in_slot][in_col] <= in_data[15:8];
                in_total <= in_total + 1;
                if (in_col == IMG_WIDTH - 1) begin
                    in_col  <= 0;
                    in_row  <= in_row + 1;
                    in_slot <= (in_slot == 3'd4) ? 3'd0 : (in_slot + 3'd1);
                end else begin
                    in_col <= in_col + 1;
                end
            end

            if (out_valid && out_ready) begin
                out_total <= out_total + 1;
                if (out_col == IMG_WIDTH - 1) begin
                    out_col  <= 0;
                    out_row  <= out_row + 1;
                    out_slot <= (out_slot == 3'd4) ? 3'd0 : (out_slot + 3'd1);
                end else begin
                    out_col <= out_col + 1;
                end
            end
        end
    end

endmodule
