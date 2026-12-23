// Generic dual-clock FIFO (Gray-coded pointers, asynchronous read data).
// Used by the SoC for explicit clock-domain crossings between the 125 MHz
// AXI4/DDR domain, the 100 MHz SGM AXI-Lite domain and later the camera /
// display pixel domains.
module soc_async_fifo #(
    parameter int WIDTH     = 16,
    parameter int ADDR_BITS = 10
) (
    input  logic             wclk,
    input  logic             wrst_n,
    input  logic             wpush,
    input  logic [WIDTH-1:0] wdata,
    output logic             wfull,
    input  logic             rclk,
    input  logic             rrst_n,
    input  logic             rpop,
    output logic [WIDTH-1:0] rdata,
    output logic             rempty
);
    localparam int DEPTH = 1 << ADDR_BITS;

    logic [WIDTH-1:0] mem [0:DEPTH-1];

    logic [ADDR_BITS:0] wbin,  wgray,  rbin,  rgray;
    logic [ADDR_BITS:0] wbin_n, wgray_n, rbin_n, rgray_n;
    logic [ADDR_BITS:0] rgray_w1, rgray_w2, wgray_r1, wgray_r2;

    function automatic logic [ADDR_BITS:0] bin2gray(input logic [ADDR_BITS:0] b);
        return b ^ (b >> 1);
    endfunction

    localparam logic [ADDR_BITS:0] FULL_XOR = {2'b11, {(ADDR_BITS-1){1'b0}}};

    assign wbin_n  = wbin + {{ADDR_BITS{1'b0}}, (wpush && !wfull)};
    assign wgray_n = bin2gray(wbin_n);
    assign rbin_n  = rbin + {{ADDR_BITS{1'b0}}, (rpop && !rempty)};
    assign rgray_n = bin2gray(rbin_n);

    // Write clock domain.  The memory write is registered by one extra stage
    // (we_q/wa_q/wd_q) so the RAM write-address/enable path starts at fabric
    // registers instead of the pointer carry chain.  The Gray pointer still
    // advances immediately; the read side cannot observe the new entry before
    // the two-flop pointer synchroniser, so this is functionally transparent.
    logic                 we_q;
    logic [ADDR_BITS-1:0] wa_q;
    logic [WIDTH-1:0]     wd_q;
    always_ff @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) begin
            wbin     <= '0;
            wgray    <= '0;
            rgray_w1 <= '0;
            rgray_w2 <= '0;
            wfull    <= 1'b0;
            we_q     <= 1'b0;
            wa_q     <= '0;
            wd_q     <= '0;
        end else begin
            if (we_q)
                mem[wa_q] <= wd_q;
            we_q     <= wpush && !wfull;
            wa_q     <= wbin[ADDR_BITS-1:0];
            wd_q     <= wdata;
            wbin     <= wbin_n;
            wgray    <= wgray_n;
            rgray_w1 <= rgray;
            rgray_w2 <= rgray_w1;
            wfull    <= (wgray_n == (rgray_w2 ^ FULL_XOR));
        end
    end

    // Read clock domain
    always_ff @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) begin
            rbin     <= '0;
            rgray    <= '0;
            wgray_r1 <= '0;
            wgray_r2 <= '0;
            rempty   <= 1'b1;
        end else begin
            rbin     <= rbin_n;
            rgray    <= rgray_n;
            wgray_r1 <= wgray;
            wgray_r2 <= wgray_r1;
            rempty   <= (rgray_n == wgray_r2);
        end
    end

    assign rdata = mem[rbin[ADDR_BITS-1:0]];

endmodule
