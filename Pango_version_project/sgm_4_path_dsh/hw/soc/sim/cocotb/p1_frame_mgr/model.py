"""Cycle-accurate Python reference model of soc_frame_mgr.

Transcribed from the SOC_SPEC semantics / the RTL register-transfer description:
  * per camera 4 raw slots (FREE/FILL/READY/OLD) + refcnt(2b) + seq + ts
  * pair window (dt = |tsL-tsR| with 32-bit wrap, dt < threshold, threshold==0
    never pairs), pending/candidate/processing raw slots
  * pseudo-colour triple buffer (3 slots, p_latest, cur_pslot, p_latest_valid)
  * display acquire -> dhold_l/r/p + refcnts (released on the next acquire)
  * abort: clears candidate/pending, discards the in-flight pair, pseudo slot
    back to FREE
  * pair_done: releases processing refs and commits cur_pslot READY/latest

All non-blocking assignments keep the RTL's "read old state, last write wins"
semantics.  Since RTL v0.13 (BUG-01 fix) a display acquire that re-acquires the
same latest slot as the current hold is a pure keep: the reference count stays
unchanged (the old RTL's dec/inc collision on the same register, which leaked
+1 per re-acquire, is no longer modelled).
"""

FREE, FILL, READY, OLD = 0, 1, 2, 3
M32 = 0xFFFFFFFF

IN_KEYS = (
    "c1_alloc_req", "c1_alloc_slot", "c1_ev_good", "c1_ev_bad", "c1_cur_seq",
    "c1_cur_slot", "c1_ev_starve",
    "c2_alloc_req", "c2_alloc_slot", "c2_ev_good", "c2_ev_bad", "c2_cur_seq",
    "c2_cur_slot", "c2_ev_starve",
    "timestamp_ms", "threshold_ms", "compute_enabled", "compute_busy",
    "pair_done", "abort_pulse", "disp_acq",
)


def blank_inputs():
    d = {k: 0 for k in IN_KEYS}
    return d


class FrameMgrModel:
    def __init__(self):
        self.reset()

    def reset(self):
        self.st = {1: [0, 0, 0, 0], 2: [0, 0, 0, 0]}
        self.sq = {1: [0, 0, 0, 0], 2: [0, 0, 0, 0]}
        self.ts = {1: [0, 0, 0, 0], 2: [0, 0, 0, 0]}
        self.ref = {1: [0, 0, 0, 0], 2: [0, 0, 0, 0]}
        self.latest = {1: 0, 2: 0}
        self.latest_valid = {1: 0, 2: 0}
        self.pend_valid = {1: 0, 2: 0}
        self.pend_slot = {1: 0, 2: 0}
        self.cand_valid = 0
        self.cand_slot_l = 0
        self.cand_slot_r = 0
        self.cand_seq_l = 0
        self.cand_seq_r = 0
        self.proc_slot_l = 0
        self.proc_slot_r = 0
        self.start_pair = 0
        self.pair_slot_l = 0
        self.pair_slot_r = 0
        self.pair_seq_l = 0
        self.pair_seq_r = 0
        self.ev_paired = 0
        self.ev_rej_window = 0
        self.ev_drop_busy = 0
        self.ev_drop_superseded = 0
        self.ev_raw_starve = 0
        self.last_dt = 0
        self.pst = [0, 0, 0, 0]
        self.pref = [0, 0, 0, 0]
        self.p_latest = 0
        self.p_latest_valid = 0
        self.cur_pslot = 0
        self.pair_pseudo_slot = 0
        self.acq_pend = 0
        self.abort_pend = 0
        self.proc_active = 0
        self.dhold_l = 0
        self.dhold_r = 0
        self.dhold_p = 0
        self.dhold_vl = 0
        self.dhold_vr = 0
        self.dhold_vp = 0
        self.cov = {}

    # ------------------------------------------------------------------ comb
    @staticmethod
    def _elig_state(st, ref, lv, latest, slot):
        if st[slot] == FREE:
            return 1
        if ref[slot] == 0 and (st[slot] == OLD or
                               (st[slot] == READY and not (lv and latest == slot))):
            return 1
        return 0

    def alloc_ok(self, cam, slot):
        return self._elig_state(self.st[cam], self.ref[cam], self.latest_valid[cam],
                                self.latest[cam], slot)

    def _pe(self, s, i):
        return (s.pst[i] == FREE or
                (s.pref[i] == 0 and (s.pst[i] == OLD or
                                     (s.pst[i] == READY and not (s.p_latest_valid and s.p_latest == i)))))

    def _pfree_avail(self, s):
        p0, p1, p2 = self._pe(s, 0), self._pe(s, 1), self._pe(s, 2)
        pf = 0 if p0 else 1 if p1 else 2
        return pf, 1 if (p0 or p1 or p2) else 0

    def outputs(self, inp):
        """All DUT outputs given current state and current input values."""
        return {
            "c1_alloc_ok": self.alloc_ok(1, inp["c1_alloc_slot"] & 3),
            "c2_alloc_ok": self.alloc_ok(2, inp["c2_alloc_slot"] & 3),
            "start_pair": self.start_pair,
            "pair_slot_l": self.pair_slot_l,
            "pair_slot_r": self.pair_slot_r,
            "pair_seq_l": self.pair_seq_l,
            "pair_seq_r": self.pair_seq_r,
            "ev_paired": self.ev_paired,
            "ev_rej_window": self.ev_rej_window,
            "ev_drop_busy": self.ev_drop_busy,
            "ev_drop_superseded": self.ev_drop_superseded,
            "ev_raw_starve": self.ev_raw_starve,
            "last_dt_ms": self.last_dt,
            "hold_slot_l": self.dhold_l,
            "hold_slot_r": self.dhold_r,
            "hold_slot_p": self.dhold_p,
            "hold_valid_l": self.dhold_vl,
            "hold_valid_r": self.dhold_vr,
            "hold_valid_p": self.dhold_vp,
            "pair_pseudo_slot": self.pair_pseudo_slot,
            "cand_valid_o": self.cand_valid,
        }

    def state_view(self):
        """Internal state as flat ints (packed Signal views are compared to this)."""
        view = {
            "latest1": self.latest[1], "latest2": self.latest[2],
            "latest1_valid": self.latest_valid[1], "latest2_valid": self.latest_valid[2],
            "pend1_valid": self.pend_valid[1], "pend2_valid": self.pend_valid[2],
            "pend1_slot": self.pend_slot[1], "pend2_slot": self.pend_slot[2],
            "cand_valid": self.cand_valid,
            "cand_slot_l": self.cand_slot_l, "cand_slot_r": self.cand_slot_r,
            "cand_seq_l": self.cand_seq_l, "cand_seq_r": self.cand_seq_r,
            "proc_slot_l": self.proc_slot_l, "proc_slot_r": self.proc_slot_r,
            "pair_pseudo_slot_r": self.pair_pseudo_slot,
            "p_latest": self.p_latest, "p_latest_valid": self.p_latest_valid,
            "cur_pslot": self.cur_pslot, "acq_pend": self.acq_pend,
            "abort_pend": self.abort_pend, "proc_active": self.proc_active,
            "dhold_l": self.dhold_l, "dhold_r": self.dhold_r, "dhold_p": self.dhold_p,
            "dhold_vl": self.dhold_vl, "dhold_vr": self.dhold_vr, "dhold_vp": self.dhold_vp,
            "last_dt_ms": self.last_dt,
            "ev_paired": self.ev_paired, "ev_rej_window": self.ev_rej_window,
            "ev_drop_busy": self.ev_drop_busy, "ev_drop_superseded": self.ev_drop_superseded,
            "ev_raw_starve": self.ev_raw_starve, "start_pair": self.start_pair,
            "pair_slot_l": self.pair_slot_l, "pair_slot_r": self.pair_slot_r,
            "pair_seq_l": self.pair_seq_l, "pair_seq_r": self.pair_seq_r,
        }
        for cam, tag in ((1, "1"), (2, "2")):
            for s in range(4):
                view["st%s_%d" % (tag, s)] = self.st[cam][s]
                view["ref%s_%d" % (tag, s)] = self.ref[cam][s]
                view["sq%s_%d" % (tag, s)] = self.sq[cam][s]
                view["ts%s_%d" % (tag, s)] = self.ts[cam][s]
        for i in range(4):
            view["pst_%d" % i] = self.pst[i]
            view["pref_%d" % i] = self.pref[i]
        return view

    def _clone(self):
        n = FrameMgrModel.__new__(FrameMgrModel)
        n.st = {1: list(self.st[1]), 2: list(self.st[2])}
        n.sq = {1: list(self.sq[1]), 2: list(self.sq[2])}
        n.ts = {1: list(self.ts[1]), 2: list(self.ts[2])}
        n.ref = {1: list(self.ref[1]), 2: list(self.ref[2])}
        n.latest = dict(self.latest)
        n.latest_valid = dict(self.latest_valid)
        n.pend_valid = dict(self.pend_valid)
        n.pend_slot = dict(self.pend_slot)
        n.pst = list(self.pst)
        n.pref = list(self.pref)
        n.cov = self.cov
        for k in ("cand_valid", "cand_slot_l", "cand_slot_r", "cand_seq_l", "cand_seq_r",
                  "proc_slot_l", "proc_slot_r", "start_pair", "pair_slot_l", "pair_slot_r",
                  "pair_seq_l", "pair_seq_r", "ev_paired", "ev_rej_window", "ev_drop_busy",
                  "ev_drop_superseded", "ev_raw_starve", "last_dt", "p_latest",
                  "p_latest_valid", "cur_pslot", "pair_pseudo_slot", "acq_pend",
                  "abort_pend", "proc_active", "dhold_l", "dhold_r", "dhold_p",
                  "dhold_vl", "dhold_vr", "dhold_vp"):
            setattr(n, k, getattr(self, k))
        return n

    def _bump(self, key, k=1):
        self.cov[key] = self.cov.get(key, 0) + k

    # ------------------------------------------------------------------ step
    def step(self, i):
        """Advance the model across one rising clock edge (one RTL always_ff)."""
        s = self
        n = self._clone()
        cov = self.cov

        # ------------- defaults / pulse inputs -------------
        n.start_pair = 0
        n.ev_paired = 0
        n.ev_rej_window = 0
        n.ev_drop_busy = 0
        n.ev_drop_superseded = 0
        n.ev_raw_starve = 0
        if i["c1_ev_starve"] or i["c2_ev_starve"]:
            n.ev_raw_starve = 1
            self._bump("raw_starve")
        if i["disp_acq"]:
            n.acq_pend = 1
        if i["abort_pulse"]:
            n.abort_pend = 1

        def rel(cam, slot, with_lv):
            """Release one reference; RHS always reads the OLD state s."""
            if s.ref[cam][slot] != 0:
                n.ref[cam][slot] = (s.ref[cam][slot] - 1) & 3
            if with_lv:
                cond_st = (s.st[cam][slot] == OLD or
                           (s.st[cam][slot] == READY and not (s.latest_valid[cam] and s.latest[cam] == slot)))
            else:
                cond_st = (s.st[cam][slot] == OLD or
                           (s.st[cam][slot] == READY and not (s.latest[cam] == slot)))
            if s.ref[cam][slot] <= 1 and cond_st:
                n.st[cam][slot] = FREE

        # ------------- 1. slot allocation -------------
        if i["c1_alloc_req"] and s.alloc_ok(1, i["c1_alloc_slot"] & 3):
            n.st[1][i["c1_alloc_slot"] & 3] = FILL
            n.ref[1][i["c1_alloc_slot"] & 3] = 0
            self._bump("alloc1")
        if i["c2_alloc_req"] and s.alloc_ok(2, i["c2_alloc_slot"] & 3):
            n.st[2][i["c2_alloc_slot"] & 3] = FILL
            n.ref[2][i["c2_alloc_slot"] & 3] = 0
            self._bump("alloc2")

        # ------------- 2. frame commit / bad frame -------------
        for cam in (1, 2):
            pre = "c%d_" % cam
            cs = i[pre + "cur_slot"] & 3
            cseq = i[pre + "cur_seq"] & 0xFFFF
            if i[pre + "ev_good"]:
                self._bump("ev_good%d" % cam)
                if s.latest_valid[cam] and s.latest[cam] != cs:
                    if s.ref[cam][s.latest[cam]] == 0:
                        n.st[cam][s.latest[cam]] = FREE
                    else:
                        n.st[cam][s.latest[cam]] = OLD
                n.st[cam][cs] = READY
                n.sq[cam][cs] = cseq
                n.ts[cam][cs] = i["timestamp_ms"] & M32
                n.latest[cam] = cs
                n.latest_valid[cam] = 1
                if s.pend_valid[cam]:
                    self._bump("drop_superseded")
                    n.ev_drop_superseded = 1
                    ps = s.pend_slot[cam]
                    if s.ref[cam][ps] != 0:
                        n.ref[cam][ps] = (s.ref[cam][ps] - 1) & 3
                    if (s.ref[cam][ps] <= 1 and
                            (s.st[cam][ps] == OLD or
                             (s.st[cam][ps] == READY and not (s.latest[cam] == ps)))):
                        n.st[cam][ps] = FREE
                n.pend_valid[cam] = 1
                n.pend_slot[cam] = cs
                n.ref[cam][cs] = (s.ref[cam][cs] + 1) & 3
                if s.ref[cam][cs] >= 3:
                    self._bump("ref_wrap")
            if i[pre + "ev_bad"]:
                if s.st[cam][cs] == FILL:
                    n.st[cam][cs] = FREE
                    self._bump("ev_bad_free")

        # ------------- 3. pair window evaluation -------------
        if (not i["pair_done"]) and (not i["c1_ev_good"]) and (not i["c2_ev_good"]):
            if s.abort_pend:
                self._bump("abort_exec")
                n.abort_pend = 0
                if s.cand_valid:
                    self._bump("abort_cand")
                    rel(1, s.cand_slot_l, True)
                    rel(2, s.cand_slot_r, True)
                    n.cand_valid = 0
                if s.pend_valid[1]:
                    self._bump("abort_pend1")
                    rel(1, s.pend_slot[1], True)
                    n.pend_valid[1] = 0
                if s.pend_valid[2]:
                    self._bump("abort_pend2")
                    rel(2, s.pend_slot[2], True)
                    n.pend_valid[2] = 0
                if s.proc_active:
                    self._bump("abort_proc")
                    rel(1, s.proc_slot_l, True)
                    rel(2, s.proc_slot_r, True)
                    n.pst[s.cur_pslot] = FREE
                    n.pref[s.cur_pslot] = 0
                    n.proc_active = 0
            elif s.acq_pend:
                self._bump("acq_exec")
                n.acq_pend = 0
                # v0.13 fixed semantics (BUG-01): if the latest slot is the
                # same slot we already hold, the acquire is a pure keep: its
                # reference must stay unchanged (no release dec + acquire inc).
                # ---- raw camera 1 ----
                if s.latest_valid[1]:
                    if s.dhold_vl and s.dhold_l == s.latest[1]:
                        self._bump("acq_same_l")
                    else:
                        if s.dhold_vl:
                            rel(1, s.dhold_l, True)
                        n.dhold_l = s.latest[1]
                        n.dhold_vl = 1
                        n.ref[1][s.latest[1]] = (s.ref[1][s.latest[1]] + 1) & 3
                else:
                    if s.dhold_vl:
                        rel(1, s.dhold_l, True)
                    n.dhold_vl = 0
                # ---- raw camera 2 ----
                if s.latest_valid[2]:
                    if s.dhold_vr and s.dhold_r == s.latest[2]:
                        self._bump("acq_same_r")
                    else:
                        if s.dhold_vr:
                            rel(2, s.dhold_r, True)
                        n.dhold_r = s.latest[2]
                        n.dhold_vr = 1
                        n.ref[2][s.latest[2]] = (s.ref[2][s.latest[2]] + 1) & 3
                else:
                    if s.dhold_vr:
                        rel(2, s.dhold_r, True)
                    n.dhold_vr = 0
                # ---- pseudo slot ----
                def rel_p(slot):
                    self._bump("acq_release_p")
                    if s.pref[slot] != 0:
                        n.pref[slot] = (s.pref[slot] - 1) & 3
                    if (s.pref[slot] <= 1 and
                            (s.pst[slot] == OLD or
                             (s.pst[slot] == READY and not (s.p_latest_valid and s.p_latest == slot)))):
                        n.pst[slot] = FREE
                if s.p_latest_valid:
                    if s.dhold_vp and s.dhold_p == s.p_latest:
                        self._bump("acq_same_p")
                    else:
                        if s.dhold_vp:
                            rel_p(s.dhold_p)
                        n.dhold_p = s.p_latest
                        n.dhold_vp = 1
                        n.pref[s.p_latest] = (s.pref[s.p_latest] + 1) & 3
                else:
                    if s.dhold_vp:
                        rel_p(s.dhold_p)
                    n.dhold_vp = 0
            elif (s.cand_valid and i["compute_enabled"] and not i["compute_busy"] and
                  s._pfree_avail(s)[1]):
                self._bump("cand_launch")
                pf = s._pfree_avail(s)[0]
                n.start_pair = 1
                n.pair_slot_l = s.cand_slot_l
                n.pair_slot_r = s.cand_slot_r
                n.pair_seq_l = s.cand_seq_l
                n.pair_seq_r = s.cand_seq_r
                n.proc_slot_l = s.cand_slot_l
                n.proc_slot_r = s.cand_slot_r
                n.cur_pslot = pf
                n.pst[pf] = FILL
                n.pref[pf] = 0
                n.pair_pseudo_slot = pf
                n.proc_active = 1
                n.cand_valid = 0
            elif s.pend_valid[1] and s.pend_valid[2]:
                ps1, ps2 = s.pend_slot[1], s.pend_slot[2]
                tl, tr = s.ts[1][ps1], s.ts[2][ps2]
                dsel = (tl - tr) & M32
                dt = ((-dsel) & M32) if (dsel >> 31) else dsel
                th = i["threshold_ms"] & 0xFFFF
                if th == 0:
                    self._bump("rej_zero")
                    n.ev_rej_window = 1
                    n.last_dt = dt
                    if tl <= tr:
                        rel(1, ps1, False)
                        n.pend_valid[1] = 0
                    else:
                        rel(2, ps2, False)
                        n.pend_valid[2] = 0
                elif dt < th:
                    self._bump("paired")
                    n.ev_paired = 1
                    n.last_dt = dt
                    if s.cand_valid:
                        self._bump("drop_busy")
                        n.ev_drop_busy = 1
                        rel(1, s.cand_slot_l, False)
                        rel(2, s.cand_slot_r, False)
                    if (i["compute_enabled"] and not i["compute_busy"] and not s.cand_valid and
                            s._pfree_avail(s)[1]):
                        self._bump("pair_launch")
                        pf = s._pfree_avail(s)[0]
                        n.start_pair = 1
                        n.pair_slot_l = ps1
                        n.pair_slot_r = ps2
                        n.pair_seq_l = s.sq[1][ps1]
                        n.pair_seq_r = s.sq[2][ps2]
                        n.proc_slot_l = ps1
                        n.proc_slot_r = ps2
                        n.cur_pslot = pf
                        n.pst[pf] = FILL
                        n.pref[pf] = 0
                        n.pair_pseudo_slot = pf
                        n.proc_active = 1
                    else:
                        if not s._pfree_avail(s)[1] and i["compute_enabled"] and not i["compute_busy"]:
                            self._bump("cand_no_pseudo")
                        if i["compute_enabled"] and not i["compute_busy"] and s.cand_valid:
                            self._bump("cand_replace_nobusy")
                        n.cand_valid = 1
                        n.cand_slot_l = ps1
                        n.cand_slot_r = ps2
                        n.cand_seq_l = s.sq[1][ps1]
                        n.cand_seq_r = s.sq[2][ps2]
                    n.pend_valid[1] = 0
                    n.pend_valid[2] = 0
                else:
                    self._bump("rej_window")
                    n.ev_rej_window = 1
                    n.last_dt = dt
                    if tl <= tr:
                        rel(1, ps1, False)
                        n.pend_valid[1] = 0
                    else:
                        rel(2, ps2, False)
                        n.pend_valid[2] = 0

        # ------------- 4. processing done -------------
        if i["pair_done"] and s.proc_active:
            self._bump("pair_done")
            rel(1, s.proc_slot_l, True)
            rel(2, s.proc_slot_r, True)
            if s.p_latest_valid and s.p_latest != s.cur_pslot:
                if s.pref[s.p_latest] == 0:
                    n.pst[s.p_latest] = FREE
                else:
                    n.pst[s.p_latest] = OLD
            n.pst[s.cur_pslot] = READY
            n.p_latest = s.cur_pslot
            n.p_latest_valid = 1
            n.proc_active = 0

        # commit next state (keep cov reference)
        cov_ref = self.cov
        self.__dict__.update(n.__dict__)
        self.cov = cov_ref
