// Camera raw-frame DDR writer (SOC_SPEC 7.2 sys_clk side), 125 MHz AXI4 master.
//
// Drains the per-camera asynchronous capture FIFO (264-bit entries: {tag,data})
// and writes each valid frame into one of the four RAW slots of that camera:
//   awaddr = CAM_BASE + slot*0x10_0000 + beat_idx*32, AWLEN=7 (8 beats = 128
//   pixels per burst), AWSIZE=5, INCR, WSTRB all ones, waits for OKAY BRESP.
// The slot is frame_seq[1:0] (cyclic 0..3; full FREE/FILL/READY/OLD ownership
// is not implemented yet - documented limitation).
//
// A frame is published (ev_good pulse, frame_seq/slot updated) only when
//   beats==19200, pixels==307200, lines==480, no FIFO overflow flag, and all
//   2400 write bursts returned OKAY.  Otherwise ev_bad pulses (cam_ovf count).
// If a marker arrives in the middle of an 8-beat burst the remaining W beats
// are padded with zeros and the marker is processed after the BRESP.
// A new SOF arriving before the EOF (the old frame's EOF was lost) reports the
// old frame with ev_bad (old cur_seq/cur_slot) and then starts the new frame
// through the normal alloc_req/alloc_ok handshake (D_SOF2ALLOC -> D_ALLOC).
module soc_cam_dma #(
    parameter logic [29:0] CAM_BASE = 30'h0000_0000,
    parameter logic [7:0]  AXI_ID   = 8'h61
) (
    input  logic         clk,
    input  logic         rst_n,
    // async FIFO read side (combinational read data)
    input  logic [263:0] rdata,
    input  logic         rempty,
    output logic         rpop,
    // AXI4 write master
    output logic [7:0]   m_axi_awid,
    output logic [29:0]  m_axi_awaddr,
    output logic [7:0]   m_axi_awlen,
    output logic [2:0]   m_axi_awsize,
    output logic [1:0]   m_axi_awburst,
    output logic         m_axi_awvalid,
    input  logic         m_axi_awready,
    output logic [255:0] m_axi_wdata,
    output logic [31:0]  m_axi_wstrb,
    output logic         m_axi_wlast,
    output logic         m_axi_wvalid,
    input  logic         m_axi_wready,
    input  logic [7:0]   m_axi_bid,
    input  logic [1:0]   m_axi_bresp,
    input  logic         m_axi_bvalid,
    output logic         m_axi_bready,
    // status / statistics events
    output logic [15:0]  frame_seq,
    output logic [1:0]   slot,
    output logic         ev_good,
    output logic         ev_bad,
    output logic         err,
    // slot ownership handshake to soc_frame_mgr (aclk125)
    output logic         alloc_req,      // level while asking for the slot at frame start
    input  logic         alloc_ok,       // slot is FREE (or evictable)
    output logic [15:0]  cur_seq,        // sequence number of the frame in flight
    output logic [1:0]   cur_slot,       // slot allocated to the frame in flight
    output logic         ev_starve       // frame dropped: no allocatable slot
);
    localparam logic [14:0] BEATS_PER_FRAME = 15'd19200;
    localparam logic [19:0] PIX_PER_FRAME   = 20'd307200;

    typedef enum logic [3:0] {D_IDLE, D_ALLOC, D_AW, D_W, D_B, D_NEXT, D_EOFW, D_MARK, D_DROP,
                              D_SOF2ALLOC, D_FILL} dst_t;
    dst_t st;
    logic [14:0] beat_idx;
    logic [1:0]  slot_q;
    logic [15:0] seq_q;
    logic        bad_q;
    logic [3:0]  w_cnt;
    logic        wvalid_r;
    logic [255:0] wdata_r;
    logic [255:0] bbuf [0:7];   // burst prefill buffer: 8 beats collected before AW
    logic [3:0]   bcnt;
    logic        marker_valid;
    logic [263:0] marker_q;

    wire [7:0] tag_in = rdata[263:256];

    assign rpop = !rempty && (
                    (st == D_IDLE) || (st == D_EOFW) || (st == D_DROP) ||
                    (st == D_FILL) ||
                    ((st == D_NEXT) && !marker_valid && (tag_in != 8'h00)) );

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= D_IDLE; beat_idx <= 15'd0; slot_q <= 2'd0; seq_q <= 16'd0; bad_q <= 1'b0;
            w_cnt <= 4'd0; wvalid_r <= 1'b0; wdata_r <= 256'd0;
            marker_valid <= 1'b0; marker_q <= 264'd0;
            bcnt <= 4'd0;
            frame_seq <= 16'd0; slot <= 2'd0;
            ev_good <= 1'b0; ev_bad <= 1'b0; err <= 1'b0; ev_starve <= 1'b0;
        end else begin
            ev_good <= 1'b0;
            ev_bad  <= 1'b0;
            ev_starve <= 1'b0;
            case (st)
                D_IDLE: begin
                    if (!rempty) begin
                        if (tag_in == 8'h01) begin
                            // SOF: new frame
                            seq_q   <= rdata[15:0];
                            slot_q  <= rdata[1:0];
                            beat_idx <= 15'd0;
                            bad_q   <= 1'b0;
                            w_cnt   <= 4'd0;
                            wvalid_r <= 1'b0;
                            marker_valid <= 1'b0;
                            st <= D_ALLOC;      // ask the frame manager for slot ownership
                        end
                        // any other tag in IDLE is discarded (rpop above)
                    end
                end
                D_ALLOC: begin
                    if (alloc_ok) begin bcnt <= 4'd0; st <= D_FILL; end
                    else          st <= D_DROP;   // no FREE slot: drop this whole frame
                end
                D_DROP: begin
                    // discard entries until the EOF marker of the dropped frame.
                    // If a new SOF shows up first (the dropped frame's EOF was lost, e.g.
                    // FIFO overflow), report the drop of the old frame and resynchronise:
                    // marker_q keeps the new SOF for D_SOF2ALLOC (ev_starve still carries
                    // the old seq_q/slot_q in this and the next cycle).
                    if (!rempty) begin
                        if (tag_in == 8'h02) begin
                            ev_starve <= 1'b1;
                            st <= D_IDLE;
                        end else if (tag_in == 8'h01) begin
                            ev_starve    <= 1'b1;
                            marker_q     <= rdata;
                            marker_valid <= 1'b0;
                            st           <= D_SOF2ALLOC;
                        end
                    end
                end
                D_AW: begin
                    if (m_axi_awready) begin
                        w_cnt   <= 4'd0;
                        wvalid_r <= 1'b0;
                        st <= D_W;
                    end
                end
                D_W: begin
                    // send the 8 beats already collected in bbuf[] (no FIFO pop here)
                    if (wvalid_r && m_axi_wready) begin
                        wvalid_r <= 1'b0;
                        if (w_cnt == 4'd7) begin
                            st <= D_B;
                        end else begin
                            w_cnt <= w_cnt + 4'd1;
                        end
                    end
                    else if (!wvalid_r) begin
                        wvalid_r <= 1'b1;
                        wdata_r  <= bbuf[w_cnt[2:0]];
                    end
                end
                D_B: begin
                    if (m_axi_bvalid) begin
                        if (m_axi_bresp != 2'b00) begin
                            bad_q <= 1'b1;
                            err   <= 1'b1;
                        end
                        if (beat_idx + 15'd8 >= BEATS_PER_FRAME) begin
                            beat_idx <= BEATS_PER_FRAME;
                            st <= D_EOFW;
                        end else begin
                            beat_idx <= beat_idx + 15'd8;
                            st <= D_NEXT;
                        end
                    end
                end
                D_NEXT: begin
                    if (marker_valid) begin
                        st <= D_MARK;
                    end else if (!rempty && (tag_in != 8'h00)) begin
                        // a marker before all 19200 beats were written (premature EOF / new SOF)
                        marker_q     <= rdata;
                        marker_valid <= 1'b1;
                        st <= D_MARK;
                    end else begin
                        // v0.14-LINK: do NOT open the next AXI write burst yet. Collect the
                        // next 8 beats in bbuf first; opening AW while the DVP FIFO is slow
                        // held the single-issue axi_interconnect in STATE_WRITE for ~85% of
                        // the time and starved display_fetch (M1 bring-up finding).
                        bcnt <= 4'd0;
                        st   <= D_FILL;
                    end
                end
                D_FILL: begin
                    // gather one full 8-beat burst from the DVP async FIFO into bbuf[].
                    // The AXI write transaction is only opened once the burst is ready.
                    if (!rempty) begin
                        if (tag_in == 8'h00) begin
                            bbuf[bcnt[2:0]] <= rdata[255:0];
                            if (bcnt == 4'd7) begin
                                bcnt <= 4'd8;
                                st   <= D_AW;
                            end else begin
                                bcnt <= bcnt + 4'd1;
                            end
                        end else begin
                            // marker before 8 data beats: keep collected beats, zero-pad the rest,
                            // process the marker after the burst response (as before)
                            marker_q     <= rdata;
                            marker_valid <= 1'b1;
                            for (int j = 0; j < 8; j = j + 1) begin
                                if (j >= bcnt) bbuf[j] <= 256'd0;
                            end
                            bcnt <= 4'd8;
                            st   <= D_AW;
                        end
                    end
                end
                D_EOFW: begin
                    if (!rempty) begin
                        if (tag_in == 8'h02) begin
                            marker_q     <= rdata;
                            marker_valid <= 1'b1;
                            st <= D_MARK;
                        end
                        // stray data entries are discarded while waiting for EOF
                    end
                end
                D_MARK: begin
                    marker_valid <= 1'b0;
                    if (marker_q[263:256] == 8'h02) begin
                        // EOF marker of the current frame
                        if ((beat_idx == BEATS_PER_FRAME) &&
                            (marker_q[19:0] == PIX_PER_FRAME) &&
                            (marker_q[35:20] == 16'd480) &&
                            (marker_q[51:36] == 16'd19200) &&
                            (marker_q[59:52] == 8'd0) && !bad_q) begin
                            ev_good  <= 1'b1;
                            frame_seq <= seq_q;
                            slot      <= slot_q;
                        end else begin
                            ev_bad <= 1'b1;
                        end
                        st <= D_IDLE;
                    end else if (marker_q[263:256] == 8'h01) begin
                        // A new SOF while a frame was in flight (the old frame's EOF was lost):
                        // the previous frame is bad.  Pulse ev_bad with the OLD seq_q/slot_q
                        // (not updated in this cycle) so soc_frame_mgr frees the old FILL slot;
                        // D_SOF2ALLOC then adopts the new SOF and goes through the normal
                        // D_ALLOC handshake (granted -> D_AW, denied -> D_DROP -> ev_starve).
                        ev_bad <= 1'b1;
                        st     <= D_SOF2ALLOC;
                    end else begin
                        st <= D_IDLE;
                    end
                end
                D_SOF2ALLOC: begin
                    // Second half of a mid-stream (re)synchronisation (from D_MARK or D_DROP):
                    // ev_bad/ev_starve for the old frame was pulsed in the previous cycle with
                    // the old seq_q/slot_q.  Adopt the pending SOF held in marker_q and request
                    // slot ownership exactly like a normal frame start in D_IDLE.
                    seq_q        <= marker_q[15:0];
                    slot_q       <= marker_q[1:0];
                    beat_idx     <= 15'd0;
                    bad_q        <= 1'b0;
                    w_cnt        <= 4'd0;
                    wvalid_r     <= 1'b0;
                    marker_valid <= 1'b0;
                    st           <= D_ALLOC;
                end
                default: st <= D_IDLE;
            endcase
        end
    end

    assign m_axi_awid    = AXI_ID;
    assign m_axi_awaddr  = CAM_BASE + ({28'd0, slot_q, 20'd0}) + ({10'd0, beat_idx, 5'd0});
    assign m_axi_awlen   = 8'd7;
    assign m_axi_awsize  = 3'd5;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awvalid = (st == D_AW);
    assign m_axi_wdata   = wdata_r;
    assign m_axi_wstrb   = 32'hFFFF_FFFF;
    assign m_axi_wlast   = wvalid_r && (w_cnt == 4'd7);
    assign m_axi_wvalid  = wvalid_r;
    assign m_axi_bready  = (st == D_B);
    assign alloc_req = (st == D_ALLOC);
    assign cur_seq   = seq_q;
    assign cur_slot  = slot_q;

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, m_axi_bid};
    /* verilator lint_on UNUSED */
endmodule
