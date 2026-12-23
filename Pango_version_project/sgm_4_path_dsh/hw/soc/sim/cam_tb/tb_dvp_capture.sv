`timescale 1ns/1ps
// Unit testbench: soc_dvp_capture (pclk domain) + soc_async_fifo -> marker/beat stream.
module tb_dvp_capture;
    logic pclk = 0; always #7 pclk = ~pclk;      // ~71.4 MHz
    logic aclk = 0; always #4 aclk = ~aclk;      // 125 MHz
    logic rst_n;

    logic enable;
    logic [7:0] din;
    logic href, vref;

    wire [263:0] wdata;
    wire wpush, wfull;
    wire [263:0] rdata;
    wire rempty;
    logic rpop;

    soc_dvp_capture #(.WARMUP_FRAMES(1)) u_cap (
        .pclk(pclk), .rst_n(rst_n), .enable(enable),
        .din(din), .href(href), .vref(vref),
        .wdata(wdata), .wpush(wpush), .wfull(wfull)
    );
    soc_async_fifo #(.WIDTH(264), .ADDR_BITS(5)) u_fifo (
        .wclk(pclk), .wrst_n(rst_n), .wpush(wpush), .wdata(wdata), .wfull(wfull),
        .rclk(aclk), .rrst_n(rst_n), .rpop(rpop), .rdata(rdata), .rempty(rempty)
    );

    // reader: collect all FIFO entries into arrays
    logic [263:0] got [0:255];
    integer ngot = 0;
    assign rpop = !rempty;
    always @(posedge aclk) begin
        if (rst_n && !rempty) begin
            got[ngot] = rdata;
            ngot = ngot + 1;
        end
    end

    integer errors = 0;
    task automatic check(input logic cond, input string msg);
        if (!cond) begin errors = errors + 1; $display("FAIL @%0t: %s", $time, msg); end
    endtask

    // drive one pixel byte at a time (data changes on negedge, sampled on posedge)
    task automatic send_frame(input integer nlines, input integer npix, input logic [15:0] base);
        integer y, x;
        begin
            @(negedge pclk); vref = 1;
            repeat (4) @(negedge pclk);
            vref = 0;
            repeat (4) @(negedge pclk);
            for (y = 0; y < nlines; y = y + 1) begin
                href = 1;
                for (x = 0; x < npix; x = x + 1) begin
                    din = base[15:8];
                    @(negedge pclk);
                    din = (y * npix + x) & 8'hFF;
                    @(negedge pclk);
                end
                href = 0;
                @(negedge pclk); @(negedge pclk);
            end
        end
    endtask

    task automatic vref_pulse;
        begin
            @(negedge pclk); vref = 1;
            repeat (4) @(negedge pclk);
            vref = 0;
            repeat (4) @(negedge pclk);
        end
    endtask

    integer i, y, x;
    logic [255:0] exp;
    initial begin
        rst_n = 0; enable = 0; din = 0; href = 0; vref = 0;
        repeat (6) @(posedge pclk);
        rst_n = 1; repeat (4) @(posedge pclk);
        enable = 1; repeat (4) @(posedge pclk);

        // frame 0 = warm-up (skipped): just a vref pulse
        vref_pulse;

        // frame 1 = captured: 2 lines x 32 pixels
        send_frame(2, 32, 16'hA000);
        // start of frame 2 -> emits EOF of frame 1 and SOF of frame 2
        vref_pulse;
        repeat (60) @(posedge aclk);

        // ---- expected stream: SOF(1), 4 data beats, EOF(1) {pix=64, lines=2, beats=4, err=0} ----
        check(ngot >= 6, "at least 6 entries (SOF+4 beats+EOF)");
        check(got[0][263:256] == 8'h01, "entry0 = SOF");
        check(got[0][15:0] == 16'd1, "SOF seq = 1 (frame after 1 warm-up)");
        for (i = 0; i < 4; i = i + 1)
            check(got[1+i][263:256] == 8'h00, "data beat tag 0");
        check(got[5][263:256] == 8'h02, "entry5 = EOF");
        check(got[5][19:0] == 20'd64, "EOF pix count = 64");
        check(got[5][35:20] == 16'd2, "EOF line count = 2");
        check(got[5][51:36] == 16'd4, "EOF beat count = 4");
        check(got[5][59:52] == 8'd0, "EOF err flags = 0");

        // check beat 0 pixel order: pixel (0,0) = {A0, 00} = A000 in bits [15:0]
        check(got[1][15:0] == 16'hA000, "beat0 pixel0 = A000");
        check(got[1][31:16] == 16'hA001, "beat0 pixel1 = A001");
        check(got[1][255:240] == 16'hA00F, "beat0 pixel15 = A00F");
        check(got[2][15:0] == 16'hA010, "beat1 pixel0 = A010");
        // line 1 starts at beat 2 (32 pixels = 2 beats): pixel (0,1) = A100
        check(got[3][15:0] == 16'hA020, "beat2 pixel0 = A020 (line1)");
        check(got[3][255:240] == 16'hA02F, "beat2 pixel15 = A02F");

        if (errors == 0) $display("TB_DVP_CAPTURE_PASS (entries=%0d)", ngot);
        else             $display("TB_DVP_CAPTURE_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
