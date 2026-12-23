// OV5640 power-up / register initialisation controller (one instance per camera,
// SOC_SPEC 7.1).  clk = 100 MHz control clock (soc_aclk100).
//
// Sequence (auto-started by the top):
//   1. cam_rst_n = 0 for RST_LOW_US (10 ms);
//   2. cam_rst_n = 1 and wait RST_WAIT_US (20 ms) for the sensor clock / power;
//   3. write the 254 reference table entries through soc_sccb_wr
//      (0x78, addr hi, addr lo, data), 200 us gap between entries; a 5 ms gap
//      follows the software-reset entry 0x3008=0x82;
//   4. NACK -> retry the same entry up to RETRY_MAX times, then error=1;
//      an overall watchdog (~5.3 s at 100 MHz) sets error=1 and stops.
// done stays 1 after all 254 entries were acknowledged (until reset).
module soc_ov5640_init #(
    parameter int unsigned CLK_HZ       = 100_000_000,
    parameter int unsigned RST_LOW_US   = 10_000,
    parameter int unsigned RST_WAIT_US  = 20_000,
    parameter int unsigned WR_GAP_US    = 200,
    parameter int unsigned RESET_GAP_US = 5_000,
    parameter int unsigned RETRY_MAX    = 8
) (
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
    localparam int unsigned US = CLK_HZ / 1_000_000;
    localparam logic [23:0] RST_LOW_CYCLES   = RST_LOW_US * US;
    localparam logic [23:0] RST_WAIT_CYCLES  = RST_WAIT_US * US;
    localparam logic [23:0] GAP_CYCLES       = WR_GAP_US * US;
    localparam logic [23:0] RESET_GAP_CYCLES = RESET_GAP_US * US;
    localparam logic [28:0] TMR_LAST         = 29'h1FFF_FFFF;   // ~5.4 s at 100 MHz

    logic [7:0]  idx;
    logic [23:0] entry;
    soc_ov5640_table u_table (.idx(idx), .entry(entry));

    logic        sccb_start, sccb_done, sccb_nack, sccb_busy;
    logic [15:0] sccb_addr;
    logic [7:0]  sccb_data;
    soc_sccb_wr #(.TICK_DIV(US)) u_sccb (
        .clk     (clk),
        .rst_n   (rst_n),
        .start   (sccb_start),
        .addr    (sccb_addr),
        .data    (sccb_data),
        .busy    (sccb_busy),
        .done    (sccb_done),
        .nack    (sccb_nack),
        .scl_oe  (scl_oe),
        .sda_oe  (sda_oe),
        .sda_in  (sda_in)
    );

    typedef enum logic [3:0] {I_IDLE, I_RST_LOW, I_RST_WAIT, I_GAP, I_SEND, I_WAIT,
                              I_DONE, I_ERR} ist_t;
    ist_t        st;
    logic [23:0] cnt;
    logic [23:0] gap_lim;
    logic [3:0]  retry;
    logic [28:0] tmr;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= I_IDLE; idx <= 8'd0; cnt <= 24'd0; gap_lim <= GAP_CYCLES;
            retry <= 4'd0; tmr <= 29'd0;
            done <= 1'b0; busy <= 1'b0; error <= 1'b0;
            cam_rst_n <= 1'b0;
            sccb_start <= 1'b0; sccb_addr <= 16'd0; sccb_data <= 8'd0;
        end else begin
            sccb_start <= 1'b0;

            if (st == I_IDLE)                tmr <= 29'd0;
            else if (tmr != TMR_LAST)        tmr <= tmr + 29'd1;

            if ((st != I_IDLE) && (st != I_DONE) && (st != I_ERR) && (tmr == TMR_LAST)) begin
                st    <= I_ERR;
                error <= 1'b1;
                busy  <= 1'b0;
            end else begin
                case (st)
                    I_IDLE: begin
                        cam_rst_n <= 1'b0;
                        busy      <= 1'b0;
                        if (start && !done && !error) begin
                            busy      <= 1'b1;
                            cam_rst_n <= 1'b0;
                            cnt       <= 24'd0;
                            st        <= I_RST_LOW;
                        end
                    end
                    I_RST_LOW: begin
                        if (cnt == RST_LOW_CYCLES - 24'd1) begin
                            cnt <= 24'd0; cam_rst_n <= 1'b1; st <= I_RST_WAIT;
                        end else cnt <= cnt + 24'd1;
                    end
                    I_RST_WAIT: begin
                        if (cnt == RST_WAIT_CYCLES - 24'd1) begin
                            cnt <= 24'd0; idx <= 8'd0; retry <= 4'd0;
                            gap_lim <= GAP_CYCLES; st <= I_GAP;
                        end else cnt <= cnt + 24'd1;
                    end
                    I_GAP: begin
                        if (cnt == gap_lim - 24'd1) begin cnt <= 24'd0; st <= I_SEND; end
                        else cnt <= cnt + 24'd1;
                    end
                    I_SEND: begin
                        sccb_start <= 1'b1;
                        sccb_addr  <= entry[23:8];
                        sccb_data  <= entry[7:0];
                        st         <= I_WAIT;
                    end
                    I_WAIT: begin
                        if (sccb_done) begin
                            cnt <= 24'd0;
                            if (sccb_nack) begin
                                if (retry == RETRY_MAX - 1) begin
                                    st <= I_ERR; error <= 1'b1; busy <= 1'b0;
                                end else begin
                                    retry <= retry + 4'd1; gap_lim <= GAP_CYCLES; st <= I_GAP;
                                end
                            end else begin
                                retry <= 4'd0;
                                if (idx == 8'd253) st <= I_DONE;
                                else begin
                                    idx <= idx + 8'd1;
                                    if ((entry[23:8] == 16'h3008) && (entry[7:0] == 8'h82))
                                        gap_lim <= RESET_GAP_CYCLES;
                                    else
                                        gap_lim <= GAP_CYCLES;
                                    st <= I_GAP;
                                end
                            end
                        end
                    end
                    I_DONE: begin done <= 1'b1; busy <= 1'b0; st <= I_DONE; end
                    I_ERR:  begin error <= 1'b1; busy <= 1'b0; cam_rst_n <= 1'b0; st <= I_ERR; end
                    default: st <= I_IDLE;
                endcase
            end
        end
    end

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, sccb_busy};
    /* verilator lint_on UNUSED */
endmodule
