// DVP 8-bit RGB565 capture front-end (one per camera, SOC_SPEC 7.2), pclk domain.
//
// The camera I/O cells register din/href/vref (camera_j26_pg2l200h.fdc), so
// everything here runs on the pixel clock.  vref rising edge = start of frame
// (frame boundary); href high = valid bytes.  Two bytes per pixel: first byte
// is the RGB565 high byte, second the low byte (to be confirmed on the board).
// 16 pixels are packed into one 256-bit beat, pixel 0 in bits [15:0].
//
// 10 warm-up frames are discarded (WARMUP_FRAMES).  For every captured frame
// the pclk domain pushes to an asynchronous FIFO (264 bits = {tag[7:0], data}):
//   tag 0x00 : one 256-bit pixel beat
//   tag 0x01 : SOF, data[15:0] = frame sequence number
//   tag 0x02 : EOF, data[19:0]=pixel count, [35:20]=line count,
//              [51:36]=beat count, [59:52]=error flags (bit1 (data[53]) = FIFO overflow)
// The 125 MHz side (soc_cam_dma) drains the FIFO and writes DDR.
module soc_dvp_capture #(
    parameter int unsigned WARMUP_FRAMES = 10
) (
    input  logic         pclk,
    input  logic         rst_n,       // pclk-domain reset (soc_reset_sync)
    input  logic         enable,      // camera init done (aclk100), synchronised here
    input  logic [7:0]   din,
    input  logic         href,
    input  logic         vref,
    output logic [263:0] wdata,
    output logic         wpush,
    input  logic         wfull
);
    logic en1, en2;
    logic vref_d, href_d;
    logic [15:0] next_idx;    // index of the frame that will start at the next vref rise
    logic [15:0] cur_idx;
    logic        capturing;
    logic [19:0] pix_cnt;
    logic [15:0] line_cnt;
    logic [15:0] beat_cnt;
    logic        ovf;
    logic        byte_phase;
    logic [7:0]  hi_byte;
    logic [255:0] beat_sr;
    logic [3:0]  pix_in_beat;
    logic        sof_pend;
    logic [15:0] sof_val;

    wire vref_rise = vref && !vref_d;
    wire href_rise = href && !href_d;

    always_ff @(posedge pclk or negedge rst_n) begin
        if (!rst_n) begin
            en1 <= 1'b0; en2 <= 1'b0;
            vref_d <= 1'b0; href_d <= 1'b0;
            next_idx <= 16'd0; cur_idx <= 16'd0; capturing <= 1'b0;
            pix_cnt <= 20'd0; line_cnt <= 16'd0; beat_cnt <= 16'd0; ovf <= 1'b0;
            byte_phase <= 1'b0; hi_byte <= 8'd0; beat_sr <= 256'd0; pix_in_beat <= 4'd0;
            sof_pend <= 1'b0; sof_val <= 16'd0;
            wdata <= 264'd0; wpush <= 1'b0;
        end else begin
            en1 <= enable; en2 <= en1;
            vref_d <= vref; href_d <= href;
            wpush <= 1'b0;

            if (!en2) begin
                // capture disabled (or camera still initialising): idle
                next_idx <= 16'd0; cur_idx <= 16'd0; capturing <= 1'b0;
                pix_cnt <= 20'd0; line_cnt <= 16'd0; beat_cnt <= 16'd0; ovf <= 1'b0;
                byte_phase <= 1'b0; beat_sr <= 256'd0; pix_in_beat <= 4'd0;
                sof_pend <= 1'b0;
            end else if (sof_pend) begin
                wpush    <= 1'b1;
                wdata    <= {8'h01, 240'd0, sof_val};
                sof_pend <= 1'b0;
            end else if (vref_rise) begin
                // end of the previous frame: emit EOF with its counters
                if (capturing) begin
                    wpush <= 1'b1;
                    wdata <= {8'h02, 196'd0, 6'd0, ovf, 1'b0,
                              beat_cnt, line_cnt, pix_cnt};
                end
                // start of frame `next_idx`
                cur_idx    <= next_idx;
                capturing  <= (next_idx >= WARMUP_FRAMES);
                if (next_idx >= WARMUP_FRAMES) begin
                    sof_pend <= 1'b1;
                    sof_val  <= next_idx;
                end
                next_idx   <= next_idx + 16'd1;
                pix_cnt    <= 20'd0;
                line_cnt   <= 16'd0;
                beat_cnt   <= 16'd0;
                ovf        <= 1'b0;
                beat_sr    <= 256'd0;
                pix_in_beat <= 4'd0;
                byte_phase <= 1'b0;
            end else if (capturing) begin
                if (href_rise) line_cnt <= line_cnt + 16'd1;
                if (href) begin
                    if (!byte_phase) begin
                        hi_byte    <= din;
                        byte_phase <= 1'b1;
                    end else begin
                        byte_phase <= 1'b0;
                        pix_cnt    <= pix_cnt + 20'd1;
                        if (pix_in_beat == 4'd15) begin
                            // this pixel completes the 16-pixel beat
                            wpush <= 1'b1;
                            wdata <= {8'h00, hi_byte, din, beat_sr[255:16]};
                            if (wfull) ovf <= 1'b1;
                            beat_sr     <= 256'd0;
                            pix_in_beat <= 4'd0;
                            beat_cnt    <= beat_cnt + 16'd1;
                        end else begin
                            beat_sr     <= {hi_byte, din, beat_sr[255:16]};
                            pix_in_beat <= pix_in_beat + 4'd1;
                        end
                    end
                end else begin
                    byte_phase <= 1'b0;   // href low: pixel byte phase must restart
                end
            end
        end
    end

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, cur_idx};
    /* verilator lint_on UNUSED */
endmodule
