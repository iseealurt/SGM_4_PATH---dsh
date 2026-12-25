// SGM AXI-Lite stream bridge / CSR master FSM (100 MHz aclk domain).
//
// This is the SoC-side controller for the frozen deployment core
// sgm_axil_top (D=64 four-path baseline, AXI-Lite pixel-stream port):
//   * after reset it AUTOMATICALLY probes CAP0/CAP1/VERSION, writes the default
//     CONF and clears DONE, then sets sgm_ready (boot-time init, independent of
//     the frame sequencer);
//   * on a per-frame `start` it issues CTRL.START and confirms STATUS.BUSY;
//   * interleaves DATA_IN writes (16-bit {right,left} pair from the input
//     async FIFO, one pixel per AXI-Lite write, B response required) with
//     DATA_OUT_LO/HI reads (64-bit result word, HI read releases the word);
//   * drains exactly 307200 input pixels and 307200 output words, then
//     clears sticky DONE and pulses frame_done.
//
// Boot-time init is required because soc_top's compute sequencer only starts a
// frame pair when sgm_ready=1 (seq_busy includes ~sgm_ready), while this bridge
// only receives `start` after a pair has been launched.  With an init that waited
// for `start` a compliant SGM core could never become ready (boot deadlock).
// Init failure (e.g. the raw_axiram idle stub that returns all zeros) latches
// C_ERR and keeps sgm_ready=0, which keeps compute blocked: raw-only behaviour
// is unchanged.
//
// The single AXI-Lite transaction engine is shared by control and stream
// accesses; input/output pacing is handled by the core's FIFOs and the
// external async FIFOs.  No access is issued before the configuration
// probe has completed.
module soc_sgm_bridge #(
    parameter int          TOTAL_PIX     = 307200,
    parameter logic [31:0] EXP_CAP0      = 32'h01E0_0280,
    parameter logic [31:0] EXP_CAP1      = 32'h0040_0001,
    parameter logic [31:0] EXP_VERSION   = 32'h0001_0000,
    parameter logic [31:0] CONF_VALUE    = 32'h0000_0308,
    parameter int          TMO_LIMIT     = 6_000_000
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    output logic        busy,
    output logic        frame_done,
    output logic        sgm_ready,
    output logic [7:0]  err_flags,
    // input pixel-pair FIFO (read side, 100 MHz)
    input  logic        in_valid,
    input  logic [15:0] in_data,
    output logic        in_pop,
    // output result FIFO (write side, 100 MHz)
    output logic        out_push,
    output logic [63:0] out_data,
    input  logic        out_full,
    // AXI4-Lite master
    output logic [7:0]  m_axil_awaddr,
    output logic [2:0]  m_axil_awprot,
    output logic        m_axil_awvalid,
    input  logic        m_axil_awready,
    output logic [31:0] m_axil_wdata,
    output logic [3:0]  m_axil_wstrb,
    output logic        m_axil_wvalid,
    input  logic        m_axil_wready,
    input  logic [1:0]  m_axil_bresp,
    input  logic        m_axil_bvalid,
    output logic        m_axil_bready,
    output logic [7:0]  m_axil_araddr,
    output logic [2:0]  m_axil_arprot,
    output logic        m_axil_arvalid,
    input  logic        m_axil_arready,
    input  logic [31:0] m_axil_rdata,
    input  logic [1:0]  m_axil_rresp,
    input  logic        m_axil_rvalid,
    output logic        m_axil_rready
);
    localparam logic [7:0] A_CTRL    = 8'h00;
    localparam logic [7:0] A_CONF    = 8'h04;
    localparam logic [7:0] A_STATUS  = 8'h08;
    localparam logic [7:0] A_DIN     = 8'h0C;
    localparam logic [7:0] A_DOUT_LO = 8'h10;
    localparam logic [7:0] A_DOUT_HI = 8'h14;
    localparam logic [7:0] A_CAP0    = 8'h18;
    localparam logic [7:0] A_CAP1    = 8'h1C;
    localparam logic [7:0] A_VERSION = 8'h20;

    // ------------------------------------------------------------------
    // AXI4-Lite single-transaction engine
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {E_IDLE, E_AW_W, E_B, E_AR, E_R} e_t;
    e_t          e_state;
    logic        cmd_start;
    logic        cmd_write;
    logic        cmd_done;
    logic [7:0]  cmd_addr;
    logic [31:0] cmd_wdata;
    logic [31:0] cmd_rdata;
    logic        cmd_resp_err;
    logic [7:0]  lat_addr;
    logic [31:0] lat_wdata;
    logic        aw_done, w_done;

    assign m_axil_awvalid = (e_state == E_AW_W) && !aw_done;
    assign m_axil_wvalid  = (e_state == E_AW_W) && !w_done;
    assign m_axil_awaddr  = lat_addr;
    assign m_axil_wdata   = lat_wdata;
    assign m_axil_wstrb   = 4'hF;
    assign m_axil_awprot  = 3'b000;
    assign m_axil_bready  = (e_state == E_B);
    assign m_axil_arvalid = (e_state == E_AR);
    assign m_axil_araddr  = lat_addr;
    assign m_axil_arprot  = 3'b000;
    assign m_axil_rready  = (e_state == E_R);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            e_state      <= E_IDLE;
            lat_addr     <= 8'd0;
            lat_wdata    <= 32'd0;
            aw_done      <= 1'b0;
            w_done       <= 1'b0;
            cmd_done     <= 1'b0;
            cmd_rdata    <= 32'd0;
            cmd_resp_err <= 1'b0;
        end else begin
            cmd_done <= 1'b0;
            case (e_state)
                E_IDLE: begin
                    if (cmd_start) begin
                        lat_addr  <= cmd_addr;
                        lat_wdata <= cmd_wdata;
                        aw_done   <= 1'b0;
                        w_done    <= 1'b0;
                        e_state   <= cmd_write ? E_AW_W : E_AR;
                    end
                end
                E_AW_W: begin
                    if (m_axil_awvalid && m_axil_awready) aw_done <= 1'b1;
                    if (m_axil_wvalid  && m_axil_wready ) w_done  <= 1'b1;
                    if ((aw_done || (m_axil_awvalid && m_axil_awready)) &&
                        (w_done  || (m_axil_wvalid  && m_axil_wready )))
                        e_state <= E_B;
                end
                E_B: if (m_axil_bvalid) begin
                    cmd_done     <= 1'b1;
                    cmd_resp_err <= (m_axil_bresp != 2'b00);
                    e_state      <= E_IDLE;
                end
                E_AR: if (m_axil_arready) e_state <= E_R;
                E_R: if (m_axil_rvalid) begin
                    cmd_rdata    <= m_axil_rdata;
                    cmd_done     <= 1'b1;
                    cmd_resp_err <= (m_axil_rresp != 2'b00);
                    e_state      <= E_IDLE;
                end
                default: e_state <= E_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Sequencer
    // ------------------------------------------------------------------
    typedef enum logic [5:0] {
        C_IDLE,
        C_I_CAP0, C_I_CAP1, C_I_VER, C_I_CONF, C_I_CONFCHK, C_I_CLR, C_I_CLRCHK,
        C_S_START, C_S_BUSY,
        C_R_DECIDE, C_R_IN, C_R_STAT, C_R_LO, C_R_HI, C_R_PUSH,
        C_F_STAT, C_F_CLR, C_F_DONE,
        C_ERR
    } cstate_t;
    cstate_t state;
    logic [18:0] in_cnt, out_cnt;
    logic [31:0] lo_word, hi_word;
    logic [6:0]  retry;
    logic [24:0] tmo;
    logic        inited;
    logic        cmd_sent;
    logic        state_is_cmd;

    always_comb begin
        cmd_write = 1'b0;
        cmd_addr  = 8'h00;
        cmd_wdata = 32'd0;
        state_is_cmd = 1'b1;
        case (state)
            C_I_CAP0:    cmd_addr = A_CAP0;
            C_I_CAP1:    cmd_addr = A_CAP1;
            C_I_VER:     cmd_addr = A_VERSION;
            C_I_CONF:    begin cmd_write = 1'b1; cmd_addr = A_CONF; cmd_wdata = CONF_VALUE; end
            C_I_CONFCHK: cmd_addr = A_CONF;
            C_I_CLR:     begin cmd_write = 1'b1; cmd_addr = A_CTRL; cmd_wdata = 32'h0000_0004; end
            C_I_CLRCHK:  cmd_addr = A_STATUS;
            C_S_START:   begin cmd_write = 1'b1; cmd_addr = A_CTRL; cmd_wdata = 32'h0000_0001; end
            C_S_BUSY:    cmd_addr = A_STATUS;
            C_R_IN:      begin cmd_write = 1'b1; cmd_addr = A_DIN;  cmd_wdata = {16'd0, in_data}; end
            C_R_STAT:    cmd_addr = A_STATUS;
            C_R_LO:      cmd_addr = A_DOUT_LO;
            C_R_HI:      cmd_addr = A_DOUT_HI;
            C_F_STAT:    cmd_addr = A_STATUS;
            C_F_CLR:     begin cmd_write = 1'b1; cmd_addr = A_CTRL; cmd_wdata = 32'h0000_0004; end
            C_F_DONE:    cmd_addr = A_STATUS;
            default:     state_is_cmd = 1'b0;
        endcase
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= C_I_CAP0;     // boot-time capability probe (runs before any start)
            cmd_start  <= 1'b0;
            cmd_sent   <= 1'b0;
            in_pop     <= 1'b0;
            out_push   <= 1'b0;
            out_data   <= 64'd0;
            busy       <= 1'b0;
            frame_done <= 1'b0;
            sgm_ready  <= 1'b0;
            inited     <= 1'b0;
            err_flags  <= 8'd0;
            in_cnt     <= 19'd0;
            out_cnt    <= 19'd0;
            lo_word    <= 32'd0;
            hi_word    <= 32'd0;
            retry      <= 7'd0;
            tmo        <= 25'd0;
        end else begin
            cmd_start  <= 1'b0;
            in_pop     <= 1'b0;
            out_push   <= 1'b0;
            frame_done <= 1'b0;

            // per-state watchdog
            if (tmo != 25'h1FF_FFFF) tmo <= tmo + 25'd1;
            if (tmo >= 25'(TMO_LIMIT) && state != C_IDLE && state != C_ERR) begin
                err_flags[2] <= 1'b1;
                busy         <= 1'b0;
                cmd_sent     <= 1'b0;
                state        <= C_ERR;
                tmo          <= 25'd0;
            end

            if (state == C_IDLE) begin
                tmo <= 25'd0;
                if (start) begin
                    busy      <= 1'b1;
                    err_flags <= 8'd0;
                    in_cnt    <= 19'd0;
                    out_cnt   <= 19'd0;
                    retry     <= 7'd0;
                    cmd_sent  <= 1'b0;
                    state     <= inited ? C_S_START : C_ERR;
                end
            end else if (state == C_ERR) begin
                busy <= 1'b0;
            end else if (state_is_cmd) begin
                if (!cmd_sent) begin
                    if (e_state == E_IDLE) begin
                        cmd_start <= 1'b1;
                        cmd_sent  <= 1'b1;
                        tmo       <= 25'd0;
                    end
                end else if (cmd_done) begin
                    cmd_sent <= 1'b0;
                    tmo      <= 25'd0;
                    if (cmd_resp_err) begin
                        err_flags[0] <= 1'b1;
                        busy         <= 1'b0;
                        state        <= C_ERR;
                    end else begin
                        case (state)
                            C_I_CAP0: begin
                                if (cmd_rdata != EXP_CAP0) begin
                                    err_flags[1] <= 1'b1; busy <= 1'b0; state <= C_ERR;
                                end else state <= C_I_CAP1;
                            end
                            C_I_CAP1: begin
                                if (cmd_rdata != EXP_CAP1) begin
                                    err_flags[1] <= 1'b1; busy <= 1'b0; state <= C_ERR;
                                end else state <= C_I_VER;
                            end
                            C_I_VER: begin
                                if (cmd_rdata != EXP_VERSION) begin
                                    err_flags[1] <= 1'b1; busy <= 1'b0; state <= C_ERR;
                                end else state <= C_I_CONF;
                            end
                            C_I_CONF:    state <= C_I_CONFCHK;
                            C_I_CONFCHK: begin
                                if (cmd_rdata[23:0] != CONF_VALUE[23:0]) begin
                                    err_flags[1] <= 1'b1; busy <= 1'b0; state <= C_ERR;
                                end else state <= C_I_CLR;
                            end
                            C_I_CLR:    state <= C_I_CLRCHK;
                            C_I_CLRCHK: begin
                                if (cmd_rdata[0]) begin
                                    err_flags[1] <= 1'b1; busy <= 1'b0; state <= C_ERR;
                                end else begin
                                    inited    <= 1'b1;
                                    sgm_ready <= 1'b1;
                                    busy      <= 1'b0;
                                    state     <= C_IDLE;   // wait for the per-frame start
                                end
                            end
                            C_S_START: begin
                                retry <= 7'd0;
                                state <= C_S_BUSY;
                            end
                            C_S_BUSY: begin
                                if (cmd_rdata[0]) begin
                                    state <= C_R_DECIDE;
                                end else if (retry == 7'd63) begin
                                    err_flags[4] <= 1'b1; busy <= 1'b0; state <= C_ERR;
                                end else begin
                                    retry <= retry + 7'd1;
                                    state <= C_S_BUSY;
                                end
                            end
                            C_R_IN: begin
                                in_pop <= 1'b1;
                                in_cnt <= in_cnt + 19'd1;
                                state  <= C_R_STAT;
                            end
                            C_R_STAT: begin
                                if (cmd_rdata[2] && (out_cnt < 19'(TOTAL_PIX)))
                                    state <= C_R_LO;
                                else
                                    state <= C_R_DECIDE;
                            end
                            C_R_LO: begin
                                lo_word <= cmd_rdata;
                                state   <= C_R_HI;
                            end
                            C_R_HI: begin
                                hi_word <= cmd_rdata;
                                state   <= C_R_PUSH;
                            end
                            C_F_STAT: begin
                                if (cmd_rdata[1])
                                    state <= C_F_CLR;
                                else
                                    state <= C_F_STAT;
                            end
                            C_F_CLR: state <= C_F_DONE;
                            C_F_DONE: begin
                                if (!cmd_rdata[1]) begin
                                    frame_done <= 1'b1;
                                    busy       <= 1'b0;
                                    state      <= C_IDLE;
                                end else begin
                                    state <= C_F_CLR;
                                end
                            end
                            default: state <= C_IDLE;
                        endcase
                    end
                end
            end else begin
                // non-command states: C_R_DECIDE, C_R_PUSH
                case (state)
                    C_R_DECIDE: begin
                        if ((in_cnt < 19'(TOTAL_PIX)) && in_valid)
                            state <= C_R_IN;
                        else if (out_cnt < 19'(TOTAL_PIX))
                            state <= C_R_STAT;
                        else
                            state <= C_F_STAT;
                    end
                    C_R_PUSH: begin
                        if (!out_full) begin
                            out_push <= 1'b1;
                            out_data <= {hi_word, lo_word};
                            out_cnt  <= out_cnt + 19'd1;
                            state    <= C_R_DECIDE;
                        end
                    end
                    default: state <= C_IDLE;
                endcase
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic _unused_ok;
    assign _unused_ok = &{1'b0, cmd_rdata[31:24], cmd_rdata[23:0] ^ cmd_rdata[23:0]};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
