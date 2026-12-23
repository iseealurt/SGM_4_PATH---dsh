// SoC Link Bench — hwsim (v1 basic-link profile): fast camera-init shim.
// Same module name/params/ports as hw/soc/rtl/soc_ov5640_init.sv.
// v1 verifies the camera -> RAW -> HDMI data link; SCCB register programming (254 entries,
// ~86 ms of real simulated time: RST_LOW 10ms + RST_WAIT 20ms + 254*WR_GAP 200us ...) is
// covered by the P1 cocotb unit test (p1_sccb_init). This shim marks the camera as
// initialised after 64 aclk100 cycles and keeps the SCCB lines idle; the result records
// cam_init=fast_shim. Not a proof of the real init controller.
`timescale 1ns/1ps

module soc_ov5640_init #(
    parameter int unsigned CLK_HZ       = 100_000_000,
    parameter int unsigned RST_LOW_US   = 10_000,
    parameter int unsigned RST_WAIT_US  = 20_000,
    parameter int unsigned WR_GAP_US    = 200,
    parameter int unsigned RESET_GAP_US = 5_000,
    parameter int unsigned RETRY_MAX    = 8
)(
    input  logic clk,
    input  logic rst_n,
    input  logic start,
    output logic done,
    output logic busy,
    output logic error,
    output logic scl_oe,
    output logic sda_oe,
    input  logic sda_in,
    output logic cam_rst_n
);
    localparam int unsigned FAST_DONE_CYCLES = 64;
    logic [7:0] cnt;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt       <= 8'd0;
            done      <= 1'b0;
            busy      <= 1'b0;
            error     <= 1'b0;
            scl_oe    <= 1'b0;
            sda_oe    <= 1'b0;
            cam_rst_n <= 1'b1;
        end else begin
            scl_oe    <= 1'b0;
            sda_oe    <= 1'b0;
            cam_rst_n <= 1'b1;
            error     <= 1'b0;
            if (start && !done) begin
                busy <= 1'b1;
                if (cnt >= FAST_DONE_CYCLES - 1) begin
                    done <= 1'b1;
                    busy <= 1'b0;
                end else begin
                    cnt <= cnt + 8'd1;
                end
            end else begin
                busy <= 1'b0;
            end
        end
    end
endmodule
