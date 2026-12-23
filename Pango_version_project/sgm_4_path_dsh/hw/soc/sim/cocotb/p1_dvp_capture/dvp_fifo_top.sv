// P1-02 test harness (simulation-only, NOT RTL): soc_dvp_capture + soc_async_fifo.
//
// Mirrors the SoC integration in soc_top.sv (u_cam1_dvp + u_cam1_fifo):
//   * capture writes 264-bit entries {tag[7:0], data[255:0]} into the async FIFO
//   * FIFO write clock = pclk (~71.43 MHz, 14 ns), read clock = aclk (125 MHz, 8 ns)
//   * FIFO depth = 32 entries (ADDR_BITS=5, same as soc_top)
// The FIFO read port (rpop/rdata/rempty) is driven/monitored by the cocotb test.
module dvp_fifo_top #(
    parameter int unsigned WARMUP_FRAMES  = 10,
    parameter int unsigned FIFO_ADDR_BITS = 5
) (
    input  logic         pclk,
    input  logic         aclk,
    input  logic         rst_n,
    input  logic         enable,
    input  logic [7:0]   din,
    input  logic         href,
    input  logic         vref,
    input  logic         rpop,
    output logic [263:0] rdata,
    output logic         rempty,
    // debug-only observation of the capture write side
    output logic [263:0] wdata,
    output logic         wpush,
    output logic         wfull
);
    soc_dvp_capture #(.WARMUP_FRAMES(WARMUP_FRAMES)) u_cap (
        .pclk   (pclk),
        .rst_n  (rst_n),
        .enable (enable),
        .din    (din),
        .href   (href),
        .vref   (vref),
        .wdata  (wdata),
        .wpush  (wpush),
        .wfull  (wfull)
    );

    soc_async_fifo #(.WIDTH(264), .ADDR_BITS(FIFO_ADDR_BITS)) u_fifo (
        .wclk   (pclk),
        .wrst_n (rst_n),
        .wpush  (wpush),
        .wdata  (wdata),
        .wfull  (wfull),
        .rclk   (aclk),
        .rrst_n (rst_n),
        .rpop   (rpop),
        .rdata  (rdata),
        .rempty (rempty)
    );
endmodule
