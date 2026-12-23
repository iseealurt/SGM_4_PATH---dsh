// Raw frame buffer ownership + frame-pair window controller (SOC_SPEC 6.6, 7.3).
// Runs in the 125 MHz system domain (same clock as the camera DMAs).
//
// Per camera: 4 raw slots with state FREE/FILL/READY/OLD, refcnt (2-bit),
// seq and timestamp_ms.  The camera DMA asks `alloc_ok` for the slot it is
// about to write (slot = seq[1:0]); a slot is allocatable if FREE, or if it is
// OLD / non-latest READY with refcnt==0 (evicted).  No allocatable slot =>
// the DMA drops the whole frame and pulses ev_starve (raw_starve).
//   ev_good (frame fully written, B responses OK) : slot -> READY (latest),
//       previous latest -> OLD (or FREE when refcnt==0); pending[c] replaced
//       (drop_superseded when a pending already existed).
//   ev_bad  (overflow / count mismatch / bus error) : FILL slot -> FREE.
//
// Pair window: pending[L], pending[R]; dt = abs(tsL-tsR) with 32-bit wrap.
//   dt < threshold  -> valid pair (ev_paired).  If compute is enabled and the
//       sequencer is idle the pair starts immediately (start_pair pulse), else
//       it becomes/replaces the candidate (ev_drop_busy if it replaced one).
//   dt >= threshold -> the older pending is dropped (ev_rej_window), the newer
//       stays pending.  threshold==0: no pairing, the older pending is dropped
//       and counted as rej_window (window-reject; same rule as out-of-window).
//   candidate is started as soon as compute_enabled && !compute_busy.
//   pair_done (pulse from the sequencer) releases the processing references.
//
// All events are single-cycle pulses in clk (125 MHz).
module soc_frame_mgr (
    input  logic        clk,
    input  logic        rst_n,
    // camera 1 = LEFT (raw writer handshake)
    input  logic        c1_alloc_req,
    input  logic [1:0]  c1_alloc_slot,
    output logic        c1_alloc_ok,
    input  logic        c1_ev_good,
    input  logic        c1_ev_bad,
    input  logic [15:0] c1_cur_seq,
    input  logic [1:0]  c1_cur_slot,
    input  logic        c1_ev_starve,
    // camera 2 = RIGHT
    input  logic        c2_alloc_req,
    input  logic [1:0]  c2_alloc_slot,
    output logic        c2_alloc_ok,
    input  logic        c2_ev_good,
    input  logic        c2_ev_bad,
    input  logic [15:0] c2_cur_seq,
    input  logic [1:0]  c2_cur_slot,
    input  logic        c2_ev_starve,
    // time base and control
    input  logic [31:0] timestamp_ms,
    input  logic [15:0] threshold_ms,
    input  logic        compute_enabled,
    input  logic        compute_busy,
    // sequencer interface
    output logic        start_pair,
    output logic [1:0]  pair_slot_l,
    output logic [1:0]  pair_slot_r,
    output logic [15:0] pair_seq_l,
    output logic [15:0] pair_seq_r,
    input  logic        pair_done,
    // statistics events
    output logic        ev_paired,
    output logic        ev_rej_window,
    output logic        ev_drop_busy,
    output logic        ev_drop_superseded,
    output logic        ev_raw_starve,
    output logic [31:0] last_dt_ms,
    // command ABORT pulse (1 cycle in clk): clear candidate/pending, discard in-flight pair
    input  logic        abort_pulse,
    // display acquire (pulse, already synchronised from the display frame start)
    input  logic        disp_acq,
    output logic [1:0]  hold_slot_l, hold_slot_r, hold_slot_p,
    output logic        hold_valid_l, hold_valid_r, hold_valid_p,
    // pseudo-colour slot reserved for the next pair (first FREE of 3)
    output logic [1:0]  pair_pseudo_slot,
    output logic        cand_valid_o
);
    assign cand_valid_o = cand_valid;
    localparam logic [1:0] S_FREE = 2'd0, S_FILL = 2'd1, S_READY = 2'd2, S_OLD = 2'd3;

    // ---------------- per-camera slot tables ----------------
    logic [3:0][1:0]  st1, st2;
    logic [3:0][15:0] sq1, sq2;
    logic [3:0][31:0] ts1, ts2;
    logic [3:0][1:0]  ref1, ref2;
    logic [1:0] latest1, latest2;
    logic       latest1_valid, latest2_valid;

    // ---------------- pending / candidate / processing ----------------
    logic       pend1_valid, pend2_valid;
    logic [1:0] pend1_slot, pend2_slot;
    logic       cand_valid;
    logic [1:0] cand_slot_l, cand_slot_r;
    logic [15:0] cand_seq_l, cand_seq_r;
    logic [1:0] proc_slot_l, proc_slot_r;

    // ---------------- pseudo-colour triple buffer (3 slots) ----------------
    logic [3:0][1:0] pst, pref;
    logic [1:0] p_latest, cur_pslot;
    logic       p_latest_valid;
    logic       acq_pend;
    logic       abort_pend;
    logic       proc_active;
    logic [1:0] dhold_l, dhold_r, dhold_p;
    logic       dhold_vl, dhold_vr, dhold_vp;
    wire pe0 = (pst[0] == S_FREE) ||
               ((pref[0] == 2'd0) &&
                ((pst[0] == S_OLD) || ((pst[0] == S_READY) && !(p_latest_valid && (p_latest == 2'd0)))));
    wire pe1 = (pst[1] == S_FREE) ||
               ((pref[1] == 2'd0) &&
                ((pst[1] == S_OLD) || ((pst[1] == S_READY) && !(p_latest_valid && (p_latest == 2'd1)))));
    wire pe2 = (pst[2] == S_FREE) ||
               ((pref[2] == 2'd0) &&
                ((pst[2] == S_OLD) || ((pst[2] == S_READY) && !(p_latest_valid && (p_latest == 2'd2)))));
    wire  [1:0] pfree = pe0 ? 2'd0 : pe1 ? 2'd1 : 2'd2;
    wire        pseudo_avail = pe0 | pe1 | pe2;
    logic [1:0] pair_pseudo_slot_r;
    assign pair_pseudo_slot = pair_pseudo_slot_r;
    assign hold_slot_l = dhold_l; assign hold_slot_r = dhold_r; assign hold_slot_p = dhold_p;
    assign hold_valid_l = dhold_vl; assign hold_valid_r = dhold_vr; assign hold_valid_p = dhold_vp;

    // allocation eligibility (combinational, used by the DMA in D_ALLOC)
    wire elig1 = (st1[c1_alloc_slot] == S_FREE) ||
                 ((ref1[c1_alloc_slot] == 2'd0) &&
                  ((st1[c1_alloc_slot] == S_OLD) ||
                   ((st1[c1_alloc_slot] == S_READY) &&
                    !(latest1_valid && (latest1 == c1_alloc_slot)))));
    wire elig2 = (st2[c2_alloc_slot] == S_FREE) ||
                 ((ref2[c2_alloc_slot] == 2'd0) &&
                  ((st2[c2_alloc_slot] == S_OLD) ||
                   ((st2[c2_alloc_slot] == S_READY) &&
                    !(latest2_valid && (latest2 == c2_alloc_slot)))));
    assign c1_alloc_ok = elig1;
    assign c2_alloc_ok = elig2;

    wire [31:0] ts_l = ts1[pend1_slot];
    wire [31:0] ts_r = ts2[pend2_slot];
    wire [31:0] dsel = ts_l - ts_r;
    wire [31:0] dt_ms = dsel[31] ? (32'd0 - dsel) : dsel;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st1 <= '0; st2 <= '0; sq1 <= '0; sq2 <= '0; ts1 <= '0; ts2 <= '0;
            ref1 <= '0; ref2 <= '0;
            latest1 <= 2'd0; latest2 <= 2'd0; latest1_valid <= 1'b0; latest2_valid <= 1'b0;
            pend1_valid <= 1'b0; pend2_valid <= 1'b0; pend1_slot <= 2'd0; pend2_slot <= 2'd0;
            cand_valid <= 1'b0; cand_slot_l <= 2'd0; cand_slot_r <= 2'd0;
            cand_seq_l <= 16'd0; cand_seq_r <= 16'd0; proc_slot_l <= 2'd0; proc_slot_r <= 2'd0;
            start_pair <= 1'b0; pair_slot_l <= 2'd0; pair_slot_r <= 2'd0;
            pair_seq_l <= 16'd0; pair_seq_r <= 16'd0;
            ev_paired <= 1'b0; ev_rej_window <= 1'b0; ev_drop_busy <= 1'b0;
            ev_drop_superseded <= 1'b0; ev_raw_starve <= 1'b0; last_dt_ms <= 32'd0;
            pst <= '0; pref <= '0;
            p_latest <= 2'd0; p_latest_valid <= 1'b0; cur_pslot <= 2'd0;
            pair_pseudo_slot_r <= 2'd0;
            acq_pend <= 1'b0;
            abort_pend <= 1'b0;
            proc_active <= 1'b0;
            dhold_l <= 2'd0; dhold_r <= 2'd0; dhold_p <= 2'd0;
            dhold_vl <= 1'b0; dhold_vr <= 1'b0; dhold_vp <= 1'b0;
        end else begin
            start_pair <= 1'b0;
            ev_paired <= 1'b0; ev_rej_window <= 1'b0; ev_drop_busy <= 1'b0;
            ev_drop_superseded <= 1'b0; ev_raw_starve <= 1'b0;
            if (c1_ev_starve || c2_ev_starve) ev_raw_starve <= 1'b1;
            if (disp_acq) acq_pend <= 1'b1;
            if (abort_pulse) abort_pend <= 1'b1;

            // ---------- 1. slot allocation ----------
            if (c1_alloc_req && c1_alloc_ok) begin
                st1[c1_alloc_slot] <= S_FILL;
                ref1[c1_alloc_slot] <= 2'd0;
            end
            if (c2_alloc_req && c2_alloc_ok) begin
                st2[c2_alloc_slot] <= S_FILL;
                ref2[c2_alloc_slot] <= 2'd0;
            end

            // ---------- 2. frame commit / bad frame ----------
            if (c1_ev_good) begin
                // previous latest -> OLD (or FREE if nobody references it)
                if (latest1_valid && (latest1 != c1_cur_slot)) begin
                    if (ref1[latest1] == 2'd0) st1[latest1] <= S_FREE;
                    else                       st1[latest1] <= S_OLD;
                end
                st1[c1_cur_slot] <= S_READY;
                sq1[c1_cur_slot] <= c1_cur_seq;
                ts1[c1_cur_slot] <= timestamp_ms;
                latest1 <= c1_cur_slot;
                latest1_valid <= 1'b1;
                // pending[c] is replaced by this new frame
                if (pend1_valid) begin
                    ev_drop_superseded <= 1'b1;
                    if (ref1[pend1_slot] != 2'd0) ref1[pend1_slot] <= ref1[pend1_slot] - 2'd1;
                    if ((ref1[pend1_slot] <= 2'd1) &&
                        ((st1[pend1_slot] == S_OLD) ||
                         ((st1[pend1_slot] == S_READY) && !(latest1 == pend1_slot)))) begin
                        st1[pend1_slot] <= S_FREE;
                    end
                end
                pend1_valid <= 1'b1;
                pend1_slot  <= c1_cur_slot;
                ref1[c1_cur_slot] <= ref1[c1_cur_slot] + 2'd1;
            end
            if (c1_ev_bad) begin
                if (st1[c1_cur_slot] == S_FILL) st1[c1_cur_slot] <= S_FREE;
            end

            if (c2_ev_good) begin
                if (latest2_valid && (latest2 != c2_cur_slot)) begin
                    if (ref2[latest2] == 2'd0) st2[latest2] <= S_FREE;
                    else                       st2[latest2] <= S_OLD;
                end
                st2[c2_cur_slot] <= S_READY;
                sq2[c2_cur_slot] <= c2_cur_seq;
                ts2[c2_cur_slot] <= timestamp_ms;
                latest2 <= c2_cur_slot;
                latest2_valid <= 1'b1;
                if (pend2_valid) begin
                    ev_drop_superseded <= 1'b1;
                    if (ref2[pend2_slot] != 2'd0) ref2[pend2_slot] <= ref2[pend2_slot] - 2'd1;
                    if ((ref2[pend2_slot] <= 2'd1) &&
                        ((st2[pend2_slot] == S_OLD) ||
                         ((st2[pend2_slot] == S_READY) && !(latest2 == pend2_slot)))) begin
                        st2[pend2_slot] <= S_FREE;
                    end
                end
                pend2_valid <= 1'b1;
                pend2_slot  <= c2_cur_slot;
                ref2[c2_cur_slot] <= ref2[c2_cur_slot] + 2'd1;
            end
            if (c2_ev_bad) begin
                if (st2[c2_cur_slot] == S_FILL) st2[c2_cur_slot] <= S_FREE;
            end

            // ---------- 3. pair window evaluation (not on a commit cycle) ----------
            if (!pair_done && !c1_ev_good && !c2_ev_good) begin
                if (abort_pend) begin
                    // ---- ABORT: clear candidate & pendings, discard the pair in processing ----
                    abort_pend <= 1'b0;
                    if (cand_valid) begin
                        if (ref1[cand_slot_l] != 2'd0) ref1[cand_slot_l] <= ref1[cand_slot_l] - 2'd1;
                        if ((ref1[cand_slot_l] <= 2'd1) &&
                            ((st1[cand_slot_l] == S_OLD) ||
                             ((st1[cand_slot_l] == S_READY) && !(latest1_valid && (latest1 == cand_slot_l)))))
                            st1[cand_slot_l] <= S_FREE;
                        if (ref2[cand_slot_r] != 2'd0) ref2[cand_slot_r] <= ref2[cand_slot_r] - 2'd1;
                        if ((ref2[cand_slot_r] <= 2'd1) &&
                            ((st2[cand_slot_r] == S_OLD) ||
                             ((st2[cand_slot_r] == S_READY) && !(latest2_valid && (latest2 == cand_slot_r)))))
                            st2[cand_slot_r] <= S_FREE;
                        cand_valid <= 1'b0;
                    end
                    if (pend1_valid) begin
                        if (ref1[pend1_slot] != 2'd0) ref1[pend1_slot] <= ref1[pend1_slot] - 2'd1;
                        if ((ref1[pend1_slot] <= 2'd1) &&
                            ((st1[pend1_slot] == S_OLD) ||
                             ((st1[pend1_slot] == S_READY) && !(latest1_valid && (latest1 == pend1_slot)))))
                            st1[pend1_slot] <= S_FREE;
                        pend1_valid <= 1'b0;
                    end
                    if (pend2_valid) begin
                        if (ref2[pend2_slot] != 2'd0) ref2[pend2_slot] <= ref2[pend2_slot] - 2'd1;
                        if ((ref2[pend2_slot] <= 2'd1) &&
                            ((st2[pend2_slot] == S_OLD) ||
                             ((st2[pend2_slot] == S_READY) && !(latest2_valid && (latest2 == pend2_slot)))))
                            st2[pend2_slot] <= S_FREE;
                        pend2_valid <= 1'b0;
                    end
                    if (proc_active) begin
                        if (ref1[proc_slot_l] != 2'd0) ref1[proc_slot_l] <= ref1[proc_slot_l] - 2'd1;
                        if ((ref1[proc_slot_l] <= 2'd1) &&
                            ((st1[proc_slot_l] == S_OLD) ||
                             ((st1[proc_slot_l] == S_READY) && !(latest1_valid && (latest1 == proc_slot_l)))))
                            st1[proc_slot_l] <= S_FREE;
                        if (ref2[proc_slot_r] != 2'd0) ref2[proc_slot_r] <= ref2[proc_slot_r] - 2'd1;
                        if ((ref2[proc_slot_r] <= 2'd1) &&
                            ((st2[proc_slot_r] == S_OLD) ||
                             ((st2[proc_slot_r] == S_READY) && !(latest2_valid && (latest2 == proc_slot_r)))))
                            st2[proc_slot_r] <= S_FREE;
                        pst[cur_pslot] <= S_FREE; pref[cur_pslot] <= 2'd0;
                        proc_active <= 1'b0;
                    end
                end else if (acq_pend) begin
                    // ---- display frame start: release old holds, acquire latest READY ----
                    // v0.13 fix (BUG-01): when the re-acquired latest slot is the same
                    // slot as the current hold (dhold_* == latest*), keep refcnt unchanged
                    // (net 0) instead of letting the release dec and acquire inc collide
                    // on the same register (last NBA wins -> old+1 leak).
                    acq_pend <= 1'b0;
                    if (dhold_vl && !(latest1_valid && (latest1 == dhold_l))) begin
                        if (ref1[dhold_l] != 2'd0) ref1[dhold_l] <= ref1[dhold_l] - 2'd1;
                        if ((ref1[dhold_l] <= 2'd1) &&
                            ((st1[dhold_l] == S_OLD) ||
                             ((st1[dhold_l] == S_READY) && !(latest1_valid && (latest1 == dhold_l)))))
                            st1[dhold_l] <= S_FREE;
                    end
                    if (dhold_vr && !(latest2_valid && (latest2 == dhold_r))) begin
                        if (ref2[dhold_r] != 2'd0) ref2[dhold_r] <= ref2[dhold_r] - 2'd1;
                        if ((ref2[dhold_r] <= 2'd1) &&
                            ((st2[dhold_r] == S_OLD) ||
                             ((st2[dhold_r] == S_READY) && !(latest2_valid && (latest2 == dhold_r)))))
                            st2[dhold_r] <= S_FREE;
                    end
                    if (dhold_vp && !(p_latest_valid && (p_latest == dhold_p))) begin
                        if (pref[dhold_p] != 2'd0) pref[dhold_p] <= pref[dhold_p] - 2'd1;
                        if ((pref[dhold_p] <= 2'd1) &&
                            ((pst[dhold_p] == S_OLD) ||
                             ((pst[dhold_p] == S_READY) && !(p_latest_valid && (p_latest == dhold_p)))))
                            pst[dhold_p] <= S_FREE;
                    end
                    if (latest1_valid) begin
                        dhold_l <= latest1; dhold_vl <= 1'b1;
                        if (!(dhold_vl && (dhold_l == latest1)))
                            ref1[latest1] <= ref1[latest1] + 2'd1;
                    end else dhold_vl <= 1'b0;
                    if (latest2_valid) begin
                        dhold_r <= latest2; dhold_vr <= 1'b1;
                        if (!(dhold_vr && (dhold_r == latest2)))
                            ref2[latest2] <= ref2[latest2] + 2'd1;
                    end else dhold_vr <= 1'b0;
                    if (p_latest_valid) begin
                        dhold_p <= p_latest; dhold_vp <= 1'b1;
                        if (!(dhold_vp && (dhold_p == p_latest)))
                            pref[p_latest] <= pref[p_latest] + 2'd1;
                    end else dhold_vp <= 1'b0;
                end else if (cand_valid && compute_enabled && !compute_busy && pseudo_avail) begin
                    // launch the candidate we were holding (reserve a FREE pseudo slot)
                    start_pair  <= 1'b1;
                    pair_slot_l <= cand_slot_l; pair_slot_r <= cand_slot_r;
                    pair_seq_l  <= cand_seq_l;  pair_seq_r  <= cand_seq_r;
                    proc_slot_l <= cand_slot_l; proc_slot_r <= cand_slot_r;
                    cur_pslot   <= pfree;
                    pst[pfree]  <= S_FILL; pref[pfree] <= 2'd0;
                    pair_pseudo_slot_r <= pfree;
                    proc_active <= 1'b1;
                    cand_valid  <= 1'b0;
                end else if (pend1_valid && pend2_valid) begin
                    if (threshold_ms == 16'd0) begin
                        // no pairing accepted: drop the older pending (same rule as out-of-window)
                        ev_rej_window <= 1'b1; last_dt_ms <= dt_ms;
                        if (ts_l <= ts_r) begin
                            if (ref1[pend1_slot] != 2'd0) ref1[pend1_slot] <= ref1[pend1_slot] - 2'd1;
                            if ((ref1[pend1_slot] <= 2'd1) &&
                                ((st1[pend1_slot] == S_OLD) ||
                                 ((st1[pend1_slot] == S_READY) && !(latest1 == pend1_slot))))
                                st1[pend1_slot] <= S_FREE;
                            pend1_valid <= 1'b0;
                        end else begin
                            if (ref2[pend2_slot] != 2'd0) ref2[pend2_slot] <= ref2[pend2_slot] - 2'd1;
                            if ((ref2[pend2_slot] <= 2'd1) &&
                                ((st2[pend2_slot] == S_OLD) ||
                                 ((st2[pend2_slot] == S_READY) && !(latest2 == pend2_slot))))
                                st2[pend2_slot] <= S_FREE;
                            pend2_valid <= 1'b0;
                        end
                    end else if (dt_ms < {16'd0, threshold_ms}) begin
                        ev_paired <= 1'b1; last_dt_ms <= dt_ms;
                        if (cand_valid) begin
                            // replace the old candidate
                            ev_drop_busy <= 1'b1;
                            if (ref1[cand_slot_l] != 2'd0) ref1[cand_slot_l] <= ref1[cand_slot_l] - 2'd1;
                            if ((ref1[cand_slot_l] <= 2'd1) &&
                                ((st1[cand_slot_l] == S_OLD) ||
                                 ((st1[cand_slot_l] == S_READY) && !(latest1 == cand_slot_l))))
                                st1[cand_slot_l] <= S_FREE;
                            if (ref2[cand_slot_r] != 2'd0) ref2[cand_slot_r] <= ref2[cand_slot_r] - 2'd1;
                            if ((ref2[cand_slot_r] <= 2'd1) &&
                                ((st2[cand_slot_r] == S_OLD) ||
                                 ((st2[cand_slot_r] == S_READY) && !(latest2 == cand_slot_r))))
                                st2[cand_slot_r] <= S_FREE;
                        end
                        if (compute_enabled && !compute_busy && !cand_valid && pseudo_avail) begin
                            start_pair  <= 1'b1;
                            pair_slot_l <= pend1_slot; pair_slot_r <= pend2_slot;
                            pair_seq_l  <= sq1[pend1_slot]; pair_seq_r <= sq2[pend2_slot];
                            proc_slot_l <= pend1_slot; proc_slot_r <= pend2_slot;
                            cur_pslot   <= pfree;
                            pst[pfree]  <= S_FILL; pref[pfree] <= 2'd0;
                            pair_pseudo_slot_r <= pfree;
                            proc_active <= 1'b1;
                        end else begin
                            cand_valid  <= 1'b1;
                            cand_slot_l <= pend1_slot; cand_slot_r <= pend2_slot;
                            cand_seq_l  <= sq1[pend1_slot]; cand_seq_r <= sq2[pend2_slot];
                        end
                        pend1_valid <= 1'b0; pend2_valid <= 1'b0;
                    end else begin
                        // outside the window: drop the older pending, keep the newer
                        ev_rej_window <= 1'b1; last_dt_ms <= dt_ms;
                        if (ts_l <= ts_r) begin
                            if (ref1[pend1_slot] != 2'd0) ref1[pend1_slot] <= ref1[pend1_slot] - 2'd1;
                            if ((ref1[pend1_slot] <= 2'd1) &&
                                ((st1[pend1_slot] == S_OLD) ||
                                 ((st1[pend1_slot] == S_READY) && !(latest1 == pend1_slot))))
                                st1[pend1_slot] <= S_FREE;
                            pend1_valid <= 1'b0;
                        end else begin
                            if (ref2[pend2_slot] != 2'd0) ref2[pend2_slot] <= ref2[pend2_slot] - 2'd1;
                            if ((ref2[pend2_slot] <= 2'd1) &&
                                ((st2[pend2_slot] == S_OLD) ||
                                 ((st2[pend2_slot] == S_READY) && !(latest2 == pend2_slot))))
                                st2[pend2_slot] <= S_FREE;
                            pend2_valid <= 1'b0;
                        end
                    end
                end
            end

            // ---------- 4. processing done: release the two slots ----------
            if (pair_done && proc_active) begin
                if (ref1[proc_slot_l] != 2'd0) ref1[proc_slot_l] <= ref1[proc_slot_l] - 2'd1;
                if ((ref1[proc_slot_l] <= 2'd1) &&
                    ((st1[proc_slot_l] == S_OLD) ||
                     ((st1[proc_slot_l] == S_READY) && !(latest1_valid && latest1 == proc_slot_l))))
                    st1[proc_slot_l] <= S_FREE;
                if (ref2[proc_slot_r] != 2'd0) ref2[proc_slot_r] <= ref2[proc_slot_r] - 2'd1;
                if ((ref2[proc_slot_r] <= 2'd1) &&
                    ((st2[proc_slot_r] == S_OLD) ||
                     ((st2[proc_slot_r] == S_READY) && !(latest2_valid && latest2 == proc_slot_r))))
                    st2[proc_slot_r] <= S_FREE;
                // pseudo-colour frame committed -> READY (latest), previous latest -> OLD/FREE
                if (p_latest_valid && (p_latest != cur_pslot)) begin
                    if (pref[p_latest] == 2'd0) pst[p_latest] <= S_FREE;
                    else                        pst[p_latest] <= S_OLD;
                end
                pst[cur_pslot] <= S_READY;
                p_latest <= cur_pslot;
                p_latest_valid <= 1'b1;
                proc_active <= 1'b0;
            end
        end
    end

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, latest1, latest2};
    /* verilator lint_on UNUSED */
endmodule
