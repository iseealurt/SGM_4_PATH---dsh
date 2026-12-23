// P1-07 test wrapper (NOT a DUT RTL change): connects the real RTL modules the
// same way soc_top.sv does for the 100 MHz control plane:
//   soc_cmd_shell (100 MHz / 115200) <-> soc_stats (clk=aclk100)
//   soc_ms_tick #(.CLK_HZ(125_000_000)) on the 125 MHz clock (as in soc_top)
// plus a standalone soc_uart_rx / soc_uart_tx pair (100 MHz / 115200),
// TB-driven status_bits / err_set / event pulses / last_dt_ms and a second
// soc_cmd_shell with a parameterised (faster) time base used ONLY to observe
// the 1000-"ms" $STAT monitor period and MON=0/1 gating in reasonable sim time:
//   u_mon_accel: CLK_HZ=2_000_000, BAUD=2_305 -> DIV=(CLK_HZ+BAUD/2)/BAUD=868,
//   the exact same UART divider as the real 100 MHz/115200 instance, and
//   MON_DIV=CLK_HZ=2_000_000 clocks (instead of 100_000_000 clocks).
// The main u_cmd_shell instance keeps the real 100 MHz / 115200 parameters.
`timescale 1ns/1ps
module tb_uart_cmd_top (
    input  logic        rst_n,
    // shell UART (main instance, 100 MHz / 115200)
    input  logic        uart_rxd,
    output logic        uart_txd,
    // TB-injected live status / sticky error set / last_dt_ms
    input  logic [10:0] status_bits,
    input  logic [15:0] err_set,
    input  logic [31:0] last_dt_ms,
    // TB-injected statistics event pulses (soc_stats event inputs, as in soc_top)
    input  logic        ev_rxL,
    input  logic        ev_rxR,
    input  logic        ev_paired,
    input  logic        ev_rej_window,
    input  logic        ev_drop_busy,
    input  logic        ev_drop_superseded,
    input  logic        ev_rect_done,
    input  logic        ev_sgm_started,
    input  logic        ev_sgm_done,
    input  logic        ev_cam_ovfL,
    input  logic        ev_cam_ovfR,
    input  logic        ev_raw_starve,
    input  logic        ev_bus_err,
    // command side effects / configuration (main instance)
    output logic [15:0] window_ms,
    output logic        compute_enabled,
    output logic        mon_en,
    output logic        clrstat_pulse,
    output logic        start_pulse,
    output logic        stop_pulse,
    output logic        abort_pulse,
    // stats / sticky error outputs
    output logic [15:0] err_flags,
    output logic [31:0] st_rxL,
    output logic [31:0] st_rxR,
    output logic [31:0] st_paired,
    output logic [31:0] st_rej_window,
    output logic [31:0] st_drop_busy,
    output logic [31:0] st_drop_superseded,
    output logic [31:0] st_rect_done,
    output logic [31:0] st_sgm_started,
    output logic [31:0] st_sgm_done,
    output logic [31:0] st_aborts,
    output logic [31:0] st_cam_ovfL,
    output logic [31:0] st_cam_ovfR,
    output logic [31:0] st_raw_starve,
    output logic [31:0] st_bus_err,
    // TB pulse counters (observability of the 1-cycle command pulses)
    output logic [15:0] tb_start_cnt,
    output logic [15:0] tb_stop_cnt,
    output logic [15:0] tb_clrstat_cnt,
    output logic [15:0] tb_abort_cnt,
    // ms_tick (125 MHz, real soc_top parameters)
    output logic        tick125,
    output logic [31:0] timestamp_ms,
    // standalone UART RX / TX phy (100 MHz / 115200)
    input  logic        unit_rxd,
    output logic [7:0]  unit_rx_data,
    output logic        unit_rx_valid,
    output logic        unit_rx_busy,
    output logic        unit_rx_ferr,
    input  logic        unit_tx_start,
    input  logic [7:0]  unit_tx_data,
    output logic        unit_txd,
    output logic        unit_tx_busy,
    output logic        unit_tx_done,
    // accelerated monitor-time-base shell (see header comment)
    input  logic        accel_rxd,
    output logic        accel_txd,
    output logic [15:0] accel_window_ms,
    output logic        accel_mon_en
);
    localparam integer CLK_HZ = 100_000_000;
    localparam integer BAUD   = 115_200;

    // Free-running TB clocks with 1 ns/1 ps precision (100 MHz -> 10 ns period,
    // 125 MHz -> 8 ns period). Generated inside the HDL wrapper so that the
    // simulator does not have to call back into Python on every clock edge
    // (a Python cocotb Clock made iverilog ~20x slower in this environment).
    logic clk;
    logic clk125;
    initial begin clk = 1'b0;    forever #5 clk = ~clk;       end
    initial begin clk125 = 1'b0; forever #4 clk125 = ~clk125; end

    // ---------------- command shell + stats (control plane, 100 MHz) ----------
    logic [31:0] lastdt_c1, lastdt_c2;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin lastdt_c1 <= 32'd0; lastdt_c2 <= 32'd0; end
        else begin lastdt_c1 <= last_dt_ms; lastdt_c2 <= lastdt_c1; end
    end

    // pulse counters for observability of the 1-cycle command pulses
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tb_start_cnt <= 16'd0; tb_stop_cnt <= 16'd0;
            tb_clrstat_cnt <= 16'd0; tb_abort_cnt <= 16'd0;
        end else begin
            if (start_pulse)   tb_start_cnt   <= tb_start_cnt + 16'd1;
            if (stop_pulse)    tb_stop_cnt    <= tb_stop_cnt + 16'd1;
            if (clrstat_pulse) tb_clrstat_cnt <= tb_clrstat_cnt + 16'd1;
            if (abort_pulse)   tb_abort_cnt   <= tb_abort_cnt + 16'd1;
        end
    end

    // soc_top wires .ev_abort(cmd_abort_pulse)
    soc_stats u_stats (
        .clk                (clk),
        .rst_n              (rst_n),
        .clrstat            (clrstat_pulse),
        .err_set            (err_set),
        .ev_rxL             (ev_rxL),
        .ev_rxR             (ev_rxR),
        .ev_paired          (ev_paired),
        .ev_rej_window      (ev_rej_window),
        .ev_drop_busy       (ev_drop_busy),
        .ev_drop_superseded (ev_drop_superseded),
        .ev_rect_done       (ev_rect_done),
        .ev_sgm_started     (ev_sgm_started),
        .ev_sgm_done        (ev_sgm_done),
        .ev_abort           (abort_pulse),
        .ev_cam_ovfL        (ev_cam_ovfL),
        .ev_cam_ovfR        (ev_cam_ovfR),
        .ev_raw_starve      (ev_raw_starve),
        .ev_bus_err         (ev_bus_err),
        .st_rxL             (st_rxL),
        .st_rxR             (st_rxR),
        .st_paired          (st_paired),
        .st_rej_window      (st_rej_window),
        .st_drop_busy       (st_drop_busy),
        .st_drop_superseded (st_drop_superseded),
        .st_rect_done       (st_rect_done),
        .st_sgm_started     (st_sgm_started),
        .st_sgm_done        (st_sgm_done),
        .st_aborts          (st_aborts),
        .st_cam_ovfL        (st_cam_ovfL),
        .st_cam_ovfR        (st_cam_ovfR),
        .st_raw_starve      (st_raw_starve),
        .st_bus_err         (st_bus_err),
        .err_flags          (err_flags)
    );

    soc_cmd_shell #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_cmd_shell (
        .clk             (clk),
        .rst_n           (rst_n),
        .uart_rxd        (uart_rxd),
        .uart_txd        (uart_txd),
        .status_bits     (status_bits),
        .err_flags       (err_flags),
        .st_rxL          (st_rxL),
        .st_rxR          (st_rxR),
        .st_paired       (st_paired),
        .st_rej_window   (st_rej_window),
        .st_drop_busy    (st_drop_busy),
        .st_drop_superseded (st_drop_superseded),
        .st_rect_done    (st_rect_done),
        .st_sgm_started  (st_sgm_started),
        .st_sgm_done     (st_sgm_done),
        .st_aborts       (st_aborts),
        .st_cam_ovfL     (st_cam_ovfL),
        .st_cam_ovfR     (st_cam_ovfR),
        .st_raw_starve   (st_raw_starve),
        .st_bus_err      (st_bus_err),
        .last_dt_ms      (lastdt_c2),
        .window_ms       (window_ms),
        .compute_enabled (compute_enabled),
        .mon_en          (mon_en),
        .clrstat_pulse   (clrstat_pulse),
        .start_pulse     (start_pulse),
        .stop_pulse      (stop_pulse),
        .abort_pulse     (abort_pulse)
    );

    // ---------------- accelerated monitor-time-base shell ----------------------
    // Same RTL, same clock, same UART divider (868) as the real instance; only
    // CLK_HZ (and BAUD proportionally) is scaled so that one module-"ms" is
    // 2000 clocks and one $STAT period is 2_000_000 clocks = 20 ms of sim time.
    wire [15:0] a_clr_unused, a_start_unused, a_stop_unused, a_abort_unused;
    wire        a_compute_unused;
    soc_cmd_shell #(.CLK_HZ(2_000_000), .BAUD(2_305)) u_mon_accel (
        .clk             (clk),
        .rst_n           (rst_n),
        .uart_rxd        (accel_rxd),
        .uart_txd        (accel_txd),
        .status_bits     (11'd0),
        .err_flags       (16'd0),
        .st_rxL          (st_rxL),
        .st_rxR          (st_rxR),
        .st_paired       (st_paired),
        .st_rej_window   (st_rej_window),
        .st_drop_busy    (st_drop_busy),
        .st_drop_superseded (st_drop_superseded),
        .st_rect_done    (st_rect_done),
        .st_sgm_started  (st_sgm_started),
        .st_sgm_done     (st_sgm_done),
        .st_aborts       (st_aborts),
        .st_cam_ovfL     (st_cam_ovfL),
        .st_cam_ovfR     (st_cam_ovfR),
        .st_raw_starve   (st_raw_starve),
        .st_bus_err      (st_bus_err),
        .last_dt_ms      (lastdt_c2),
        .window_ms       (accel_window_ms),
        .compute_enabled (a_compute_unused),
        .mon_en          (accel_mon_en),
        .clrstat_pulse   (a_clr_unused[0]),
        .start_pulse     (a_start_unused[0]),
        .stop_pulse      (a_stop_unused[0]),
        .abort_pulse     (a_abort_unused[0])
    );

    // ---------------- millisecond tick, real soc_top parameters ----------------
    soc_ms_tick #(.CLK_HZ(125_000_000)) u_ms_tick (
        .clk          (clk125),
        .rst_n        (rst_n),
        .tick         (tick125),
        .timestamp_ms (timestamp_ms)
    );

    // ---------------- standalone UART phy (unit tests) --------------------------
    soc_uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_rx (
        .clk           (clk),
        .rst_n         (rst_n),
        .rxd           (unit_rxd),
        .data          (unit_rx_data),
        .valid         (unit_rx_valid),
        .busy          (unit_rx_busy),
        .framing_error (unit_rx_ferr)
    );

    soc_uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk   (clk),
        .rst_n (rst_n),
        .start (unit_tx_start),
        .data  (unit_tx_data),
        .txd   (unit_txd),
        .busy  (unit_tx_busy),
        .done  (unit_tx_done)
    );
endmodule
