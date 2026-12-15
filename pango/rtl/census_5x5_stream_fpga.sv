//============================================================================
// census_5x5_stream_fpga.sv
// BRAM-friendly streaming 5x5 census transform for PG2L50H deployment.
// Function is identical to census_5x5_stream.sv (strict '>', bit23=p11,
// centre excluded, outer 2 rows/cols zero, exactly W*H outputs).
//
// Official Pango SDPRAM organisation:
//   8 row banks x 1024 x 17  (16-bit {right,left} gray + pad bit)
// A 5x5 window is built with a streaming read of one column and 5x5 shift
// registers.  Row r uses banks of rows r-2..r+2; the writer may run up to
// row r+5, because 8 banks are enough to keep all of r-2..r+5 distinct.
//============================================================================
module census_5x5_stream_fpga #(
    parameter int IMG_WIDTH  = 640,
    parameter int IMG_HEIGHT = 480
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        frame_start,
    input  logic        abort,
    input  logic        in_valid,
    output logic        in_ready,
    input  logic [15:0] in_data,
    output logic        out_valid,
    input  logic        out_ready,
    output logic [23:0] out_l_census,
    output logic [23:0] out_r_census
);
    localparam int TOTAL = IMG_WIDTH * IMG_HEIGHT;

    logic active;
    int wr_row, wr_col, rows_written;
    int out_row, out_col;
    int issue_a;
    logic arr_vld;
    int arr_a;
    logic out_v_r;
    logic [23:0] out_l_r, out_r_r;

    // ------------------------------------------------------------------
    // Input writer + 8 row RAM banks (official Pango SDPRAMs)
    // ------------------------------------------------------------------
    assign in_ready = active && (wr_row < IMG_HEIGHT) && !abort &&
                      (wr_row <= (out_row + 5));

    logic [7:0]  row_we;
    logic [9:0]  row_wa;
    logic [16:0] row_wd;
    logic [9:0]  row_ra;
    logic [16:0] row_rd [0:7];

    always_comb begin
        row_wa = wr_col[9:0];
        row_wd = {1'b0, in_data};
        row_we = 8'd0;
        if (in_valid && in_ready)
            row_we[wr_row[2:0]] = 1'b1;
        if (issue_a < 0)
            row_ra = 10'd0;
        else if (issue_a >= IMG_WIDTH)
            row_ra = IMG_WIDTH[9:0] - 10'd1;
        else
            row_ra = issue_a[9:0];
    end

    genvar gb;
    generate
        for (gb = 0; gb < 8; gb = gb + 1) begin : g_row
            sgm_pango_ram #(.WIDTH(17), .AW(10)) u_row (
                .clk(clk), .rst_n(rst_n),
                .we(row_we[gb]), .wa(row_wa), .wd(row_wd),
                .ra(row_ra), .rd(row_rd[gb])
            );
        end
    endgenerate

    // ------------------------------------------------------------------
    // 5x5 streaming window
    // ------------------------------------------------------------------
    logic [15:0] win [0:24];
    logic [15:0] win_next [0:24];
    logic [15:0] cin [0:4];
    integer wr_i, rr_i, cc_i, ri;
    logic [15:0] center_c;
    logic interior;
    logic [23:0] census_l_c, census_r_c;
    integer bit_idx;

    always_comb begin
        for (ri = 0; ri < 5; ri = ri + 1)
            cin[ri] = 16'd0;
        if ((issue_a == 0) || 1'b1) begin
            // cin is evaluated for the arrival currently being registered.
            for (ri = 0; ri < 5; ri = ri + 1) begin
                if (arr_vld && (arr_a >= 0) && (arr_a < IMG_WIDTH)) begin
                    rr_i = out_row - 2 + ri;
                    if ((rr_i >= 0) && (rr_i < IMG_HEIGHT))
                        cin[ri] = row_rd[rr_i[2:0]][15:0];
                end
            end
        end

        for (rr_i = 0; rr_i < 5; rr_i = rr_i + 1) begin
            win_next[rr_i*5 + 0] = win[rr_i*5 + 1];
            win_next[rr_i*5 + 1] = win[rr_i*5 + 2];
            win_next[rr_i*5 + 2] = win[rr_i*5 + 3];
            win_next[rr_i*5 + 3] = win[rr_i*5 + 4];
            win_next[rr_i*5 + 4] = cin[rr_i];
        end

        center_c = win_next[12];
        interior = (out_row >= 2) && ((out_row + 2) < IMG_HEIGHT) &&
                   (out_col >= 2) && ((out_col + 2) < IMG_WIDTH);
        census_l_c = 24'd0;
        census_r_c = 24'd0;
        bit_idx = 23;
        if (interior) begin
            for (rr_i = 0; rr_i < 5; rr_i = rr_i + 1) begin
                for (cc_i = 0; cc_i < 5; cc_i = cc_i + 1) begin
                    if (!((rr_i == 2) && (cc_i == 2))) begin
                        census_l_c[bit_idx] = (win_next[rr_i*5 + cc_i][7:0] > center_c[7:0]);
                        census_r_c[bit_idx] = (win_next[rr_i*5 + cc_i][15:8] > center_c[15:8]);
                        bit_idx = bit_idx - 1;
                    end
                end
            end
        end
    end

    assign out_valid    = out_v_r;
    assign out_l_census = out_l_r;
    assign out_r_census = out_r_r;

    // ------------------------------------------------------------------
    // Input writer sequential
    // ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active       <= 1'b0;
            wr_row       <= 0;
            wr_col       <= 0;
            rows_written <= 0;
        end else if (abort) begin
            active       <= 1'b0;
            wr_row       <= 0;
            wr_col       <= 0;
            rows_written <= 0;
        end else if (frame_start) begin
            active       <= 1'b1;
            wr_row       <= 0;
            wr_col       <= 0;
            rows_written <= 0;
        end else if (in_valid && in_ready) begin
            if (wr_col == IMG_WIDTH - 1) begin
                wr_col       <= 0;
                wr_row       <= wr_row + 1;
                rows_written <= rows_written + 1;
            end else begin
                wr_col <= wr_col + 1;
            end
        end
    end

    // ------------------------------------------------------------------
    // Output window engine sequential
    // ------------------------------------------------------------------
    int need_row;
    always_comb begin
        if ((out_row + 2) < IMG_HEIGHT)
            need_row = out_row + 2;
        else
            need_row = IMG_HEIGHT - 1;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_row   <= 0;
            out_col   <= 0;
            issue_a   <= -2;
            arr_vld   <= 1'b0;
            arr_a     <= 0;
            out_v_r   <= 1'b0;
            out_l_r   <= 24'd0;
            out_r_r   <= 24'd0;
            for (wr_i = 0; wr_i < 25; wr_i = wr_i + 1)
                win[wr_i] <= 16'd0;
        end else if (abort) begin
            out_row   <= 0;
            out_col   <= 0;
            issue_a   <= -2;
            arr_vld   <= 1'b0;
            out_v_r   <= 1'b0;
            for (wr_i = 0; wr_i < 25; wr_i = wr_i + 1)
                win[wr_i] <= 16'd0;
        end else if (frame_start) begin
            out_row   <= 0;
            out_col   <= 0;
            issue_a   <= -2;
            arr_vld   <= 1'b0;
            out_v_r   <= 1'b0;
            out_l_r   <= 24'd0;
            out_r_r   <= 24'd0;
            for (wr_i = 0; wr_i < 25; wr_i = wr_i + 1)
                win[wr_i] <= 16'd0;
        end else begin
            // Arrival from the previous read request.
            if (arr_vld) begin
                for (wr_i = 0; wr_i < 25; wr_i = wr_i + 1)
                    win[wr_i] <= win_next[wr_i];
                if (arr_a >= 2) begin
                    out_l_r <= census_l_c;
                    out_r_r <= census_r_c;
                    out_v_r <= 1'b1;
                end
                arr_vld <= 1'b0;
            end

            // Output handshake advances the raster column / row.
            if (out_v_r && out_ready) begin
                out_v_r <= 1'b0;
                if (out_col == (IMG_WIDTH - 1)) begin
                    out_col <= 0;
                    if (out_row == (IMG_HEIGHT - 1)) begin
                        out_row <= IMG_HEIGHT;
                    end else begin
                        out_row <= out_row + 1;
                        issue_a <= -2;
                        for (wr_i = 0; wr_i < 25; wr_i = wr_i + 1)
                            win[wr_i] <= 16'd0;
                    end
                end else begin
                    out_col <= out_col + 1;
                end
            end

            // Issue one read when the pipeline and output register are free.
            if (active && (out_row < IMG_HEIGHT) && !arr_vld && !out_v_r &&
                (issue_a <= (IMG_WIDTH + 1)) &&
                ((issue_a != -2) || (rows_written > need_row))) begin
                arr_vld <= 1'b1;
                arr_a   <= issue_a;
                issue_a <= issue_a + 1;
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused;
    assign _unused = &{1'b0, issue_a[31:0], row_rd[0][16]};
    /* verilator lint_on UNUSEDSIGNAL */

endmodule
