// SCCB (I2C-compatible) single-byte write master for OV5640 (SOC_SPEC 7.1).
//
// One transaction: START + 4 bytes {0x78, addr[15:8], addr[7:0], data} + STOP.
// OV5640 uses 16-bit register addresses and a 3-byte SCCB write; the device
// write address is 0x78 = (0x3C << 1).
//
// SCL/SDA are exposed as open-drain output enables (oe=1 pulls the line low;
// oe=0 releases it, the module has its own pull-ups).  With a 100 MHz clk and
// TICK_DIV=100 a "tick" is 1 us: one bit is 4 ticks = 4 us -> SCL = 250 kHz.
// The FSM is fully deterministic (OV5640 does not stretch SCL in SCCB mode).
module soc_sccb_wr #(
    parameter int unsigned TICK_DIV = 100
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic [15:0] addr,
    input  logic [7:0]  data,
    output logic        busy,
    output logic        done,      // 1-cycle pulse at end of transaction
    output logic        nack,      // valid with done: any byte was not acknowledged
    output logic        scl_oe,    // 1 = drive SCL low
    output logic        sda_oe,    // 1 = drive SDA low
    input  logic        sda_in
);
    localparam logic [7:0] TICK_LAST = TICK_DIV - 1;

    logic [7:0] div_cnt;
    logic       tick;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) div_cnt <= 8'd0;
        else if (!busy) div_cnt <= 8'd0;
        else if (tick) div_cnt <= 8'd0;
        else div_cnt <= div_cnt + 8'd1;
    end
    assign tick = busy && (div_cnt == TICK_LAST);

    typedef enum logic [2:0] {W_IDLE, W_START, W_BIT, W_STOP, W_DONE} wst_t;
    wst_t st;
    logic [1:0]  ph;
    logic [1:0]  byte_idx;
    logic [3:0]  bit_idx;
    logic [15:0] addr_q;
    logic [7:0]  data_q;
    logic        nack_q;

    function automatic logic [7:0] tx_byte(input logic [1:0] bi,
                                           input logic [15:0] a,
                                           input logic [7:0] d);
        case (bi)
            2'd0:    tx_byte = 8'h78;        // device address 0x3C << 1, write
            2'd1:    tx_byte = a[15:8];      // register address high
            2'd2:    tx_byte = a[7:0];       // register address low
            default: tx_byte = d;            // data
        endcase
    endfunction
    wire [7:0] cur_byte = tx_byte(byte_idx, addr_q, data_q);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= W_IDLE; ph <= 2'd0; byte_idx <= 2'd0; bit_idx <= 4'd8;
            addr_q <= 16'd0; data_q <= 8'd0;
            busy <= 1'b0; done <= 1'b0; nack <= 1'b0; nack_q <= 1'b0;
            scl_oe <= 1'b0; sda_oe <= 1'b0;
        end else begin
            done <= 1'b0;
            case (st)
                W_IDLE: begin
                    busy <= 1'b0; scl_oe <= 1'b0; sda_oe <= 1'b0;
                    if (start) begin
                        addr_q <= addr; data_q <= data;
                        byte_idx <= 2'd0; bit_idx <= 4'd8; ph <= 2'd0;
                        busy <= 1'b1; nack <= 1'b0; nack_q <= 1'b0;
                        st <= W_START;
                    end
                end
                W_START: begin
                    if (tick) begin
                        case (ph)
                            2'd0: begin sda_oe <= 1'b1; ph <= 2'd1; end   // SDA falls while SCL high
                            2'd1: begin scl_oe <= 1'b1; ph <= 2'd2; end   // SCL falls
                            default: begin ph <= 2'd0; st <= W_BIT; end
                        endcase
                    end
                end
                W_BIT: begin
                    if (tick) begin
                        case (ph)
                            2'd0: begin
                                // SCL is low: drive the data bit (bit_idx 8..1), release for ACK (0)
                                if (bit_idx != 4'd0) sda_oe <= ~cur_byte[bit_idx - 4'd1];
                                else                 sda_oe <= 1'b0;
                                ph <= 2'd1;
                            end
                            2'd1: begin scl_oe <= 1'b0; ph <= 2'd2; end        // SCL rises
                            2'd2: begin
                                if ((bit_idx == 4'd0) && sda_in) nack_q <= 1'b1; // sample ACK
                                ph <= 2'd3;
                            end
                            default: begin
                                scl_oe <= 1'b1;                            // SCL falls
                                if (bit_idx == 4'd0) begin
                                    if (byte_idx == 2'd3) begin
                                        nack <= nack_q;
                                        ph   <= 2'd0;
                                        st   <= W_STOP;
                                        sda_oe <= 1'b1;   // SDA low while SCL low, before STOP
                                    end else begin
                                        byte_idx <= byte_idx + 2'd1;
                                        bit_idx  <= 4'd8;
                                        ph       <= 2'd0;
                                    end
                                end else begin
                                    bit_idx <= bit_idx - 4'd1;
                                    ph      <= 2'd0;
                                end
                            end
                        endcase
                    end
                end
                W_STOP: begin
                    if (tick) begin
                        case (ph)
                            2'd0: begin scl_oe <= 1'b0; ph <= 2'd1; end   // SCL rises
                            2'd1: begin sda_oe <= 1'b0; ph <= 2'd2; end   // SDA rises -> STOP
                            default: begin ph <= 2'd0; st <= W_DONE; end
                        endcase
                    end
                end
                W_DONE: begin
                    done <= 1'b1;
                    busy <= 1'b0;
                    st   <= W_IDLE;
                end
                default: st <= W_IDLE;
            endcase
        end
    end
endmodule
