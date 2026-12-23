// SoC statistics counters and sticky error bits (SOC_SPEC.md sections 13.3/13.4).
// All counters are 32-bit wrapping; err_flags[15:0] holds the sticky error bits
// (bits 0..10 defined by the spec, upper bits reserved). CLRSTAT clears both the
// counters and the sticky error bits (hardware reset does the same).
module soc_stats (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        clrstat,
    input  logic [15:0] err_set,
    input  logic        ev_rxL,
    input  logic        ev_rxR,
    input  logic        ev_paired,
    input  logic        ev_rej_window,
    input  logic        ev_drop_busy,
    input  logic        ev_drop_superseded,
    input  logic        ev_rect_done,
    input  logic        ev_sgm_started,
    input  logic        ev_sgm_done,
    input  logic        ev_abort,
    input  logic        ev_cam_ovfL,
    input  logic        ev_cam_ovfR,
    input  logic        ev_raw_starve,
    input  logic        ev_bus_err,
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
    output logic [15:0] err_flags
);
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st_rxL           <= 32'd0;
            st_rxR           <= 32'd0;
            st_paired        <= 32'd0;
            st_rej_window    <= 32'd0;
            st_drop_busy     <= 32'd0;
            st_drop_superseded <= 32'd0;
            st_rect_done     <= 32'd0;
            st_sgm_started   <= 32'd0;
            st_sgm_done      <= 32'd0;
            st_aborts        <= 32'd0;
            st_cam_ovfL      <= 32'd0;
            st_cam_ovfR      <= 32'd0;
            st_raw_starve    <= 32'd0;
            st_bus_err       <= 32'd0;
            err_flags        <= 16'd0;
        end else if (clrstat) begin
            st_rxL           <= 32'd0;
            st_rxR           <= 32'd0;
            st_paired        <= 32'd0;
            st_rej_window    <= 32'd0;
            st_drop_busy     <= 32'd0;
            st_drop_superseded <= 32'd0;
            st_rect_done     <= 32'd0;
            st_sgm_started   <= 32'd0;
            st_sgm_done      <= 32'd0;
            st_aborts        <= 32'd0;
            st_cam_ovfL      <= 32'd0;
            st_cam_ovfR      <= 32'd0;
            st_raw_starve    <= 32'd0;
            st_bus_err       <= 32'd0;
            err_flags        <= 16'd0;
        end else begin
            if (ev_rxL)             st_rxL             <= st_rxL + 32'd1;
            if (ev_rxR)             st_rxR             <= st_rxR + 32'd1;
            if (ev_paired)          st_paired          <= st_paired + 32'd1;
            if (ev_rej_window)      st_rej_window      <= st_rej_window + 32'd1;
            if (ev_drop_busy)       st_drop_busy       <= st_drop_busy + 32'd1;
            if (ev_drop_superseded) st_drop_superseded <= st_drop_superseded + 32'd1;
            if (ev_rect_done)       st_rect_done       <= st_rect_done + 32'd1;
            if (ev_sgm_started)     st_sgm_started     <= st_sgm_started + 32'd1;
            if (ev_sgm_done)        st_sgm_done        <= st_sgm_done + 32'd1;
            if (ev_abort)           st_aborts          <= st_aborts + 32'd1;
            if (ev_cam_ovfL)        st_cam_ovfL        <= st_cam_ovfL + 32'd1;
            if (ev_cam_ovfR)        st_cam_ovfR        <= st_cam_ovfR + 32'd1;
            if (ev_raw_starve)      st_raw_starve      <= st_raw_starve + 32'd1;
            if (ev_bus_err)         st_bus_err         <= st_bus_err + 32'd1;
            err_flags <= err_flags | err_set;
        end
    end
endmodule
