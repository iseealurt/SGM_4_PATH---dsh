"""P1-04 cocotb tests for soc_frame_mgr.

Strategy
--------
* ``model.py`` is an independent Python state model of the frame manager
  (slot table, refcnt, seq/ts, pending/candidate/processing, pair window, pseudo
  triple buffer, display acquire/hold, abort, pair_done).  ``Bench`` drives the
  DUT one clock at a time and compares ALL outputs and internal slot state
  every cycle (cycle-accurate equivalence).
* Directed scenarios assert the acceptance points explicitly (event pulses,
  hold slots, pair_pseudo_slot register stability, refcnt, ABORT, ...).
* A protocol-aware constrained-random run (seeded) adds 6000 cycles of extra
  state-space coverage against the same reference model.
* ``test_rerelease_refcnt_fixed`` / ``test_rerelease_acquire_stress`` are the
  BUG-01 regression (RTL v0.13 fix): disp_acq re-acquiring the same latest
  slot keeps refcnt unchanged, old slots are freed and allocatable again;
  repeated/alternating acquires over L/R/pseudo preserve the refcnt==holders
  invariant - see BUG.md (FIXED).
"""
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge
from cocotb.utils import get_sim_time

from model import (FILL, FREE, IN_KEYS, M32, OLD, READY, FrameMgrModel,
                   blank_inputs)

CLK_NS = 8

SINGLE_INTERNAL = [
    "latest1", "latest2", "latest1_valid", "latest2_valid",
    "pend1_valid", "pend2_valid", "pend1_slot", "pend2_slot",
    "cand_valid", "cand_slot_l", "cand_slot_r", "cand_seq_l", "cand_seq_r",
    "proc_slot_l", "proc_slot_r", "pair_pseudo_slot_r",
    "p_latest", "p_latest_valid", "cur_pslot", "acq_pend", "abort_pend",
    "proc_active", "dhold_l", "dhold_r", "dhold_p", "dhold_vl", "dhold_vr",
    "dhold_vp",
]


def check(dut, errors, name, cond, detail=""):
    status = "PASS" if cond else "FAIL"
    msg = "CHECK %s %s" % (name, status)
    if detail:
        msg += " " + str(detail)
    dut._log.info("%s", msg)
    if not cond:
        errors.append("%s: %s" % (name, detail))


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.model = FrameMgrModel()
        self.inp = blank_inputs()
        self.cycle = 0
        self.has_internal = False
        try:
            int(dut.st1.value)
            int(dut.pst.value)
            self.has_internal = True
        except Exception as exc:  # noqa: BLE001
            dut._log.warning("hierarchical internal access unavailable: %r", exc)

    def drive(self, inp):
        for k in IN_KEYS:
            getattr(self.dut, k).value = inp[k]
        self.inp = dict(inp)

    def _packed(self, name, width, n=4):
        v = int(getattr(self.dut, name).value)
        return [(v >> (width * i)) & ((1 << width) - 1) for i in range(n)]

    def field(self, cam, name, slot):
        width = {"st": 2, "ref": 2, "sq": 16, "ts": 32}[name]
        return self._packed("%s%d" % (name, cam), width)[slot]

    def compare(self, tag=""):
        exp = self.model.outputs(self.inp)
        mism = []
        for k, v in exp.items():
            got = int(getattr(self.dut, k).value)
            if got != v:
                mism.append((k, got, v))
        if self.has_internal:
            got_state = {}
            for cam in (1, 2):
                for name, width in (("st", 2), ("ref", 2), ("sq", 16), ("ts", 32)):
                    vals = self._packed("%s%d" % (name, cam), width)
                    for s in range(4):
                        got_state["%s%d_%d" % (name, cam, s)] = vals[s]
            for name in ("pst", "pref"):
                vals = self._packed(name, 2)
                for i in range(4):
                    got_state["%s_%d" % (name, i)] = vals[i]
            for k in SINGLE_INTERNAL:
                got_state[k] = int(getattr(self.dut, k).value)
            for k, v in self.model.state_view().items():
                if k in got_state and got_state[k] != v:
                    mism.append(("int." + k, got_state[k], v))
        if mism:
            detail = ", ".join("%s: got=%s exp=%s" % m for m in mism[:16])
            raise AssertionError("DUT/model mismatch at cycle %d (%s): %s" %
                                 (self.cycle, tag, detail))

    async def step_inputs(self, inp):
        self.compare("pre")
        self.drive(inp)
        self.model.step(inp)
        await FallingEdge(self.dut.clk)
        self.cycle += 1


class Seq:
    def __init__(self, bench, threshold=20, compute_enabled=1, compute_busy=0, timestamp=0):
        self.b = bench
        self.dut = bench.dut
        self.lvl = {"threshold_ms": threshold, "compute_enabled": compute_enabled,
                    "compute_busy": compute_busy, "timestamp_ms": timestamp}

    async def cyc(self, n=1, **pulses):
        for _ in range(n):
            inp = blank_inputs()
            inp.update(self.lvl)
            inp.update(pulses)
            await self.b.step_inputs(inp)

    async def set(self, **kw):
        self.lvl.update(kw)

    async def send_good(self, cam, slot, seq, ts):
        self.lvl["timestamp_ms"] = ts
        ok = self.b.model.alloc_ok(cam, slot)
        assert ok == 1, "test bug: slot %d cam%d not allocatable" % (slot, cam)
        await self.cyc(**{"c%d_alloc_req" % cam: 1, "c%d_alloc_slot" % cam: slot})
        await self.cyc(**{"c%d_ev_good" % cam: 1, "c%d_cur_slot" % cam: slot,
                          "c%d_cur_seq" % cam: seq})


async def start_test(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    for k in IN_KEYS:
        getattr(dut, k).value = 0
    dut.rst_n.value = 0
    for _ in range(4):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)
    return Bench(dut)


# ===========================================================================
# 1. reset, slot allocation, alloc_ok rule, ev_bad, raw_starve
# ===========================================================================
@cocotb.test()
async def test_reset_alloc_and_starve(dut):
    bench = await start_test(dut)
    errors = []
    m = bench.model
    bench.compare("reset")
    check(dut, errors, "internal_state_visible", bench.has_internal,
          "internal packed-array comparison enabled=%s" % bench.has_internal)
    check(dut, errors, "reset_slots_free",
          all(m.st[c][s] == FREE and m.ref[c][s] == 0 for c in (1, 2) for s in range(4)), "")
    check(dut, errors, "reset_hold_invalid",
          int(dut.hold_valid_l.value) == 0 and int(dut.hold_valid_r.value) == 0 and
          int(dut.hold_valid_p.value) == 0 and int(dut.pair_pseudo_slot.value) == 0, "")
    # reset values captured in the model are checked every cycle by Bench.compare
    # alloc_ok combinational for every slot on a fresh table
    seq = Seq(bench, threshold=20, compute_enabled=1, compute_busy=0)
    ok_all = True
    for cam in (1, 2):
        for slot in range(4):
            await seq.cyc(**{"c%d_alloc_slot" % cam: slot})
            ok_all &= (int(getattr(dut, "c%d_alloc_ok" % cam).value) == 1)
    check(dut, errors, "fresh_slots_alloc_ok", ok_all, "all 8 slots alloc_ok=1")

    # fill all 4 slots of camera 1 with FILL frames (no ev_good)
    for slot in range(4):
        await seq.cyc(c1_alloc_req=1, c1_alloc_slot=slot)
        assert int(dut.c1_alloc_ok.value) == 0  # FILL after alloc
    check(dut, errors, "c1_all_fill",
          all(m.st[1][s] == FILL for s in range(4)), str(m.st[1]))
    nf = 0
    for slot in range(4):
        await seq.cyc(c1_alloc_slot=slot)
        nf += int(dut.c1_alloc_ok.value)
    check(dut, errors, "fill_slots_not_allocatable", nf == 0, "alloc_ok count=%d" % nf)
    # no allocatable slot -> DMA pulses ev_starve -> ev_raw_starve next cycle
    await seq.cyc(c1_ev_starve=1)
    check(dut, errors, "raw_starve_pulse", int(dut.ev_raw_starve.value) == 1, "")
    await seq.cyc()
    check(dut, errors, "raw_starve_single_cycle", int(dut.ev_raw_starve.value) == 0, "")
    # camera2 starve also maps to the shared ev_raw_starve (single event pulse)
    await seq.cyc(c2_ev_starve=1)
    await seq.cyc()
    check(dut, errors, "raw_starve_cam2", m.cov.get("raw_starve", 0) == 2, str(m.cov.get("raw_starve")))
    await seq.cyc()
    check(dut, errors, "ev_raw_starve_only_pulse", int(dut.ev_raw_starve.value) == 0, "")

    # ev_bad releases a FILL slot to FREE (only if it was FILL)
    await seq.cyc(c1_ev_bad=1, c1_cur_slot=2)
    check(dut, errors, "ev_bad_fill_to_free", m.st[1][2] == FREE, "st=%s" % m.st[1])
    await seq.cyc(c1_alloc_slot=2)
    check(dut, errors, "freed_slot_alloc_ok", int(dut.c1_alloc_ok.value) == 1, "")
    await seq.cyc(c1_ev_good=1, c1_cur_slot=0, c1_cur_seq=7)
    # commit slot3 (was FILL) while slot0 is still the pending frame:
    #   old latest slot0 -> OLD; its pending ref is released by drop_superseded
    #   (ref 1 -> 0) but the READY->OLD assignment happened first, so st stays OLD
    await seq.cyc(c1_ev_good=1, c1_cur_slot=3, c1_cur_seq=8)
    check(dut, errors, "drop_superseded_on_good",
          int(dut.ev_drop_superseded.value) == 1, "")
    check(dut, errors, "latest_moves_to_slot3",
          m.st[1][3] == READY and m.st[1][0] == OLD and m.latest[1] == 3 and
          m.latest_valid[1] == 1 and m.pend_slot[1] == 3 and m.ref[1][0] == 0,
          "st=%s ref=%s latest=%d" % (m.st[1], m.ref[1], m.latest[1]))
    if bench.has_internal:
        check(dut, errors, "seq_ts_stored",
              bench.field(1, "sq", 3) == 8 and bench.field(1, "sq", 0) == 7,
              "sq1[3]=%d sq1[0]=%d" % (bench.field(1, "sq", 3), bench.field(1, "sq", 0)))
    # latest READY slot is not allocatable; OLD slot with ref==0 is allocatable
    await seq.cyc(c1_alloc_slot=3)
    check(dut, errors, "latest_ready_not_allocatable", int(dut.c1_alloc_ok.value) == 0, "")
    await seq.cyc(c1_alloc_slot=0)
    check(dut, errors, "old_ref0_allocatable", int(dut.c1_alloc_ok.value) == 1, "")
    # ev_bad on a READY (latest) slot is ignored
    await seq.cyc(c1_ev_bad=1, c1_cur_slot=3)
    check(dut, errors, "ev_bad_ready_ignored", m.st[1][3] == READY, "st=%s" % m.st[1])

    # re-commit slot0 (OLD ref0 -> alloc FILL -> good): latest 3 -> OLD, seq/ts stored
    await seq.send_good(1, 0, 9, 120)
    check(dut, errors, "latest_moves_to_slot0_old_kept",
          m.st[1][0] == READY and m.st[1][3] == OLD and m.latest[1] == 0 and
          m.ref[1][3] == 0, "st=%s ref=%s" % (m.st[1], m.ref[1]))
    if bench.has_internal:
        check(dut, errors, "ts_stored", bench.field(1, "ts", 0) == 120, "ts1[0]=%d" % bench.field(1, "ts", 0))
    # ev_bad releases the remaining FILL slot (slot1) to FREE
    await seq.cyc(c1_ev_bad=1, c1_cur_slot=1)
    await seq.cyc(c1_alloc_slot=1)
    check(dut, errors, "free_slot1_alloc_ok", int(dut.c1_alloc_ok.value) == 1, "")
    await seq.cyc()
    bench.compare("final")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# 2. pair window, candidate, display acquire/hold, pseudo triple buffer
# ===========================================================================
@cocotb.test()
async def test_pair_window_display_candidate(dut):
    bench = await start_test(dut)
    m = bench.model
    errors = []
    seq = Seq(bench, threshold=20, compute_enabled=1, compute_busy=0, timestamp=100)

    # --- first pair: dt=2 < 20 -> paired + start_pair ---
    await seq.send_good(1, 0, 0, 100)
    await seq.send_good(2, 0, 1, 102)
    check(dut, errors, "no_hold_before_acquire", int(dut.hold_valid_l.value) == 0 and
          int(dut.hold_valid_r.value) == 0, "")
    await seq.cyc()          # pairing evaluated on the cycle after the commit
    check(dut, errors, "first_pair_paired", int(dut.ev_paired.value) == 1, "")
    check(dut, errors, "first_pair_start", int(dut.start_pair.value) == 1, "")
    check(dut, errors, "first_pair_slots_seqs",
          int(dut.pair_slot_l.value) == 0 and int(dut.pair_slot_r.value) == 0 and
          int(dut.pair_seq_l.value) == 0 and int(dut.pair_seq_r.value) == 1 and
          int(dut.last_dt_ms.value) == 2, "dt=%d" % int(dut.last_dt_ms.value))
    check(dut, errors, "first_pair_pseudo_slot_0", int(dut.pair_pseudo_slot.value) == 0, "")
    await seq.cyc()
    check(dut, errors, "first_pair_pulse_clears",
          int(dut.ev_paired.value) == 0 and int(dut.start_pair.value) == 0, "")

    # --- display acquire while processing: holds latched, refs held ---
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "disp_hold_raw_valid",
          int(dut.hold_valid_l.value) == 1 and int(dut.hold_slot_l.value) == 0 and
          int(dut.hold_valid_r.value) == 1 and int(dut.hold_slot_r.value) == 0, "")
    check(dut, errors, "disp_hold_p_invalid_before_commit", int(dut.hold_valid_p.value) == 0, "")
    check(dut, errors, "disp_hold_refcnt", m.ref[1][0] == 2 and m.ref[2][0] == 2,
          "ref1=%s ref2=%s" % (m.ref[1], m.ref[2]))

    # --- busy: new pair becomes candidate, replaced -> drop_busy ---
    await seq.set(compute_busy=1)
    await seq.cyc(pair_done=1)        # finishes pair 0: releases proc refs, pst0 READY
    check(dut, errors, "pair_done_pseudo_ready",
          int(dut.hold_valid_p.value) == 0 and m.pst[0] == READY and m.p_latest == 0 and
          m.p_latest_valid == 1, "pst=%s p_latest=%d" % (m.pst, m.p_latest))
    await seq.send_good(1, 1, 2, 200)
    await seq.send_good(2, 1, 3, 201)
    await seq.cyc()
    check(dut, errors, "second_pair_paired_candidate",
          int(dut.ev_paired.value) == 1 and int(dut.start_pair.value) == 0 and
          int(dut.cand_valid_o.value) == 1, "")
    check(dut, errors, "candidate_slots_seqs",
          m.cand_slot_l == 1 and m.cand_slot_r == 1 and m.cand_seq_l == 2 and m.cand_seq_r == 3, "")
    await seq.send_good(1, 2, 4, 210)
    await seq.send_good(2, 2, 5, 211)
    await seq.cyc()
    check(dut, errors, "third_pair_paired", int(dut.ev_paired.value) == 1, "")
    check(dut, errors, "candidate_replaced_drop_busy",
          int(dut.ev_drop_busy.value) == 1 and m.cand_slot_l == 2 and m.cand_slot_r == 2 and
          m.cand_seq_l == 4 and m.cand_seq_r == 5, "")
    check(dut, errors, "candidate_old_refs_released",
          m.ref[1][1] == 0 and m.ref[2][1] == 0 and m.st[1][1] == FREE and m.st[2][1] == FREE,
          "ref1=%s st1=%s" % (m.ref[1], m.st[1]))
    await seq.cyc()
    check(dut, errors, "no_start_while_compute_busy",
          m.cov.get("pair_launch", 0) == 1 and m.cov.get("cand_launch", 0) == 0, str(m.cov))

    # --- release compute_busy -> candidate starts, pseudo slot 1 reserved ---
    await seq.set(compute_busy=0)
    await seq.cyc()
    check(dut, errors, "candidate_launch_start",
          int(dut.start_pair.value) == 1 and int(dut.pair_slot_l.value) == 2 and
          int(dut.pair_slot_r.value) == 2 and int(dut.pair_seq_l.value) == 4 and
          int(dut.pair_seq_r.value) == 5 and int(dut.pair_pseudo_slot.value) == 1,
          "pair_pseudo_slot=%d" % int(dut.pair_pseudo_slot.value))
    check(dut, errors, "cand_valid_cleared_after_launch", int(dut.cand_valid_o.value) == 0, "")
    # pair_pseudo_slot is a REGISTER (old combinational bug: would show the new
    # first-free slot 2 now that slot1 is FILL)
    await seq.cyc(3)
    check(dut, errors, "pair_pseudo_slot_registered_stable",
          int(dut.pair_pseudo_slot.value) == 1 and m._pfree_avail(m)[0] == 2,
          "pair_pseudo_slot=%d pfree=%d" % (int(dut.pair_pseudo_slot.value), m._pfree_avail(m)[0]))
    # new READY after acquire only takes effect at the NEXT display frame
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "display_acquire_after_pair_done",
          int(dut.hold_valid_p.value) == 1 and int(dut.hold_slot_p.value) == 0 and
          int(dut.hold_slot_l.value) == 2 and int(dut.hold_slot_r.value) == 2, "")
    check(dut, errors, "hold_refs_updated",
          m.ref[1][2] == 2 and m.ref[2][2] == 2 and m.pref[0] == 1,
          "ref1=%s pref=%s" % (m.ref[1], m.pref))
    # keep compute_busy high while the previous pair is still in flight so
    # the new READY frames become a candidate (protocol-clean overlap)
    await seq.set(compute_busy=1)
    await seq.send_good(1, 3, 6, 300)
    await seq.send_good(2, 3, 7, 301)
    check(dut, errors, "new_ready_not_visible_until_next_acquire",
          int(dut.hold_slot_l.value) == 2 and int(dut.hold_slot_r.value) == 2, "")
    await seq.cyc()
    check(dut, errors, "new_pair_candidate_while_prev_proc_active",
          m.proc_active == 1 and m.cur_pslot == 1 and m.cand_valid == 1 and
          m.cand_slot_l == 3 and m.cand_slot_r == 3 and m.cand_seq_l == 6 and m.cand_seq_r == 7,
          "cur_pslot=%d cand=%d slots=%d/%d" % (m.cur_pslot, m.cand_valid,
                                                m.cand_slot_l, m.cand_slot_r))
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "next_acquire_switches_to_latest",
          int(dut.hold_slot_l.value) == 3 and int(dut.hold_slot_r.value) == 3 and
          int(dut.hold_slot_p.value) == 0, "hold=%d/%d/%d" % (int(dut.hold_slot_l.value),
          int(dut.hold_slot_r.value), int(dut.hold_slot_p.value)))
    # finish pair 2 (cur_pslot=1): pseudo slot 1 READY/latest, slot 0 (held) -> OLD
    await seq.cyc(pair_done=1)
    check(dut, errors, "pair_done_commits_pseudo_slot1",
          m.proc_active == 0 and m.p_latest == 1 and m.pst[1] == READY and
          m.pst[0] == OLD and m.pst[2] == FREE, "pst=%s p_latest=%d" % (m.pst, m.p_latest))
    await seq.cyc(pair_done=1)  # second pair_done: proc_active==0 -> ignored (gating)
    check(dut, errors, "pair_done_gated_by_proc_active", m.proc_active == 0 and m.p_latest == 1, "")
    # release compute_busy: the candidate (3/3, seq 6/7) launches into pseudo slot 2
    await seq.set(compute_busy=0)
    await seq.cyc()
    check(dut, errors, "candidate_launches_pseudo_slot2",
          int(dut.start_pair.value) == 1 and int(dut.pair_slot_l.value) == 3 and
          int(dut.pair_slot_r.value) == 3 and int(dut.pair_seq_l.value) == 6 and
          int(dut.pair_seq_r.value) == 7 and int(dut.pair_pseudo_slot.value) == 2 and
          m.cur_pslot == 2 and m.cand_valid == 0, "")
    await seq.cyc(pair_done=1)
    check(dut, errors, "pair3_done_latest2", m.p_latest == 2 and m.pst[2] == READY and m.pst[1] == FREE, "")

    # --- out of window: dt=100 >= 20 -> reject older pending, newer stays ---
    await seq.set(compute_busy=1)
    await seq.send_good(1, 0, 8, 400)
    await seq.send_good(2, 0, 9, 500)
    await seq.cyc()
    check(dut, errors, "dt_100_rejected",
          int(dut.ev_rej_window.value) == 1 and int(dut.ev_paired.value) == 0 and
          int(dut.last_dt_ms.value) == 100, "dt=%d" % int(dut.last_dt_ms.value))
    check(dut, errors, "rej_older_pending_dropped_newer_kept",
          m.pend_valid[1] == 0 and m.pend_valid[2] == 1 and m.pend_slot[2] == 0, "")
    # c1 new frame close to the kept c2 pending -> pair candidate
    await seq.send_good(1, 1, 10, 505)
    await seq.cyc()
    check(dut, errors, "kept_pending_pairs_with_new_frame",
          int(dut.ev_paired.value) == 1 and int(dut.last_dt_ms.value) == 5 and
          int(dut.start_pair.value) == 0 and int(dut.cand_valid_o.value) == 1, "")

    # --- threshold change takes effect immediately ---
    await seq.set(compute_busy=0)
    await seq.cyc()   # candidate launches
    await seq.cyc(pair_done=1)
    await seq.set(threshold_ms=5)
    await seq.send_good(1, 2, 11, 600)
    await seq.send_good(2, 1, 12, 605)     # dt = 5 == threshold -> reject
    await seq.cyc()
    check(dut, errors, "dt_equal_threshold_rejected",
          int(dut.ev_rej_window.value) == 1 and int(dut.ev_paired.value) == 0 and
          int(dut.last_dt_ms.value) == 5, "")
    await seq.set(threshold_ms=6)
    await seq.send_good(1, 0, 13, 604)     # pairs with kept c2 ts=605, dt=1 < 6
    await seq.cyc()
    check(dut, errors, "threshold_raise_effective",
          int(dut.ev_paired.value) == 1 and int(dut.last_dt_ms.value) == 1, "")
    await seq.cyc(pair_done=1)

    # --- timestamp wrap and out-of-order ts (L newer than R) ---
    await seq.set(threshold_ms=20, compute_busy=0)
    await seq.send_good(1, 1, 14, 0x00000005)
    await seq.send_good(2, 2, 15, 0xFFFFFFFC)   # dt = 9 across wrap
    await seq.cyc()
    check(dut, errors, "timestamp_wrap_dt_9",
          int(dut.ev_paired.value) == 1 and int(dut.last_dt_ms.value) == 9, "")
    await seq.cyc(pair_done=1)
    await seq.send_good(1, 2, 16, 0x200)
    await seq.send_good(2, 0, 17, 0x190)        # L newer -> dt=0x70=112 >= 20
    await seq.cyc()
    check(dut, errors, "l_newer_reject_drops_older_r_keeps_l",
          int(dut.ev_rej_window.value) == 1 and int(dut.last_dt_ms.value) == 112 and
          m.pend_valid[1] == 1 and m.pend_valid[2] == 0, "")

    # --- threshold == 0: never pairs, newer pending dropped, rej_window ---
    await seq.set(threshold_ms=0)
    # kept L pending (ts=0x200=512); R frame at ts=0x300=768 -> dt=256, th=0 rejects
    await seq.send_good(2, 2, 18, 0x300)
    await seq.cyc()
    check(dut, errors, "thresh0_drops_older_keeps_newer",
          int(dut.ev_rej_window.value) == 1 and int(dut.ev_paired.value) == 0 and
          int(dut.last_dt_ms.value) == 256 and m.pend_valid[1] == 0 and m.pend_valid[2] == 1,
          "last_dt=%d (THRESH=0 drops the older pending, same as out-of-window; "
          "RTL comment/doc aligned in v0.13, BUG-02)" % int(dut.last_dt_ms.value))
    await seq.cyc()
    check(dut, errors, "thresh0_no_pair", int(dut.ev_paired.value) == 0, "")
    # exact dt=0 with threshold 0 also rejects (never pairs)
    await seq.send_good(1, 0, 19, 0x400)
    await seq.send_good(2, 1, 20, 0x400)
    await seq.cyc()
    check(dut, errors, "thresh0_dt0_rejected",
          int(dut.ev_rej_window.value) == 1 and int(dut.ev_paired.value) == 0 and
          int(dut.last_dt_ms.value) == 0, "")

    await seq.cyc()
    bench.compare("final")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# 3. drop_superseded, ABORT (candidate / pendings / processing / pseudo)
# ===========================================================================
@cocotb.test()
async def test_superseded_and_abort(dut):
    bench = await start_test(dut)
    m = bench.model
    errors = []
    seq = Seq(bench, threshold=20, compute_enabled=1, compute_busy=0, timestamp=500)

    # --- drop_superseded: same-camera new good while pending exists ---
    await seq.send_good(1, 0, 0, 500)
    await seq.send_good(1, 1, 1, 501)
    check(dut, errors, "drop_superseded_pulse", int(dut.ev_drop_superseded.value) == 1, "")
    check(dut, errors, "superseded_pending_released",
          m.st[1][0] == OLD and m.ref[1][0] == 0 and m.pend_slot[1] == 1 and m.ref[1][1] == 1,
          "st1=%s ref1=%s" % (m.st[1], m.ref[1]))
    await seq.send_good(1, 2, 2, 502)   # release slot0? slot2 FILL; pending 1 released
    check(dut, errors, "superseded_second",
          int(dut.ev_drop_superseded.value) == 1 and m.st[1][1] == OLD and m.pend_slot[1] == 2, "")
    await seq.send_good(1, 0, 3, 503)
    check(dut, errors, "superseded_third", int(dut.ev_drop_superseded.value) == 1, "")

    # --- paired while compute_busy -> candidate; ABORT clears candidate ---
    await seq.set(compute_busy=1)
    await seq.send_good(2, 0, 4, 504)
    await seq.cyc()
    check(dut, errors, "candidate_formed_before_abort",
          int(dut.cand_valid_o.value) == 1 and int(dut.ev_paired.value) == 1, "")
    await seq.cyc(abort_pulse=1)
    check(dut, errors, "abort_pend_not_immediate",
          int(dut.cand_valid_o.value) == 1 and m.abort_pend == 1, "")
    await seq.cyc()
    check(dut, errors, "abort_clears_candidate",
          int(dut.cand_valid_o.value) == 0 and m.abort_pend == 0 and m.cand_valid == 0, "")
    check(dut, errors, "abort_candidate_refs_released",
          m.ref[1][0] == 0 and m.ref[2][0] == 0 and m.st[1][0] == READY and m.st[2][0] == READY,
          "ref1=%s ref2=%s st1=%s st2=%s" % (m.ref[1], m.ref[2], m.st[1], m.st[2]))

    # --- start a pair, leave a pending frame, ABORT releases processing slot ---
    await seq.set(compute_busy=0, timestamp=600)
    await seq.send_good(1, 1, 5, 600)
    await seq.send_good(2, 1, 6, 601)
    await seq.cyc()
    check(dut, errors, "pair_for_abort_started",
          m.proc_active == 1 and int(dut.start_pair.value) == 1 and m.cur_pslot == 0 and
          int(dut.pair_pseudo_slot.value) == 0, "")
    await seq.set(compute_busy=1)
    await seq.send_good(1, 3, 7, 602)   # c1 pending (slot3)
    await seq.cyc()
    check(dut, errors, "pending_kept_before_abort",
          m.pend_valid[1] == 1 and m.pend_slot[1] == 3 and m.proc_active == 1, "")
    ref_before_l1 = m.ref[1][1]
    await seq.cyc(abort_pulse=1)
    await seq.cyc()
    check(dut, errors, "abort_clears_pending",
          m.pend_valid[1] == 0 and m.pend_valid[2] == 0, "")
    check(dut, errors, "abort_releases_processing",
          m.proc_active == 0 and m.ref[1][1] == 0 and m.ref[2][1] == 0 and
          m.pst[0] == FREE and m.pref[0] == 0 and m.st[1][1] == FREE,
          "ref1=%s st1=%s pst=%s pref=%s" % (m.ref[1], m.st[1], m.pst, m.pref))
    check(dut, errors, "abort_pseudo_slot_back_free_registered",
          int(dut.pair_pseudo_slot.value) == 0 and m.pst[0] == FREE and m.pst[1] == FREE and
          m.pst[2] == FREE, "pair_pseudo_slot=%d" % int(dut.pair_pseudo_slot.value))

    # --- abort_pulse on the same edge as a camera commit blocks pairing ---
    await seq.set(compute_busy=0, timestamp=700)
    await seq.send_good(1, 2, 8, 700)
    # R commits while abort_pulse is high: pairing must NOT happen next cycle
    await seq.cyc(c2_alloc_req=1, c2_alloc_slot=2)
    await seq.cyc(c2_ev_good=1, c2_cur_slot=2, c2_cur_seq=9, abort_pulse=1)
    # note: ev_good commit went through (abort only blocks the pair evaluation)
    await seq.cyc()
    check(dut, errors, "abort_on_commit_clears_both_pendings",
          m.pend_valid[1] == 0 and m.pend_valid[2] == 0 and int(dut.ev_paired.value) == 0 and
          int(dut.start_pair.value) == 0 and int(dut.cand_valid_o.value) == 0, "")
    check(dut, errors, "abort_on_commit_keeps_latest_frames",
          m.st[1][2] == READY and m.st[2][2] == READY and m.latest[1] == 2 and m.latest[2] == 2, "")

    # --- ABORT has priority over a simultaneous pending display acquire ---
    await seq.send_good(1, 0, 10, 710)
    await seq.send_good(2, 0, 11, 711)
    await seq.cyc()
    check(dut, errors, "pair_before_abort_acq", m.proc_active == 1, "")
    await seq.cyc(disp_acq=1, abort_pulse=1)
    await seq.cyc()
    check(dut, errors, "abort_priority_over_acq",
          m.proc_active == 0 and m.acq_pend == 1 and int(dut.hold_valid_l.value) == 0, "")
    await seq.cyc()
    check(dut, errors, "acq_executes_after_abort",
          m.acq_pend == 0 and int(dut.hold_valid_l.value) == 1 and
          int(dut.hold_slot_l.value) == m.latest[1] and int(dut.hold_slot_r.value) == m.latest[2],
          "hold=%d/%d latest=%d/%d" % (int(dut.hold_slot_l.value), int(dut.hold_slot_r.value),
                                       m.latest[1], m.latest[2]))
    await seq.cyc()
    bench.compare("final")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# 4. pseudo triple buffer: pfree order, triple-buffer exhaustion, compute_en
# ===========================================================================
@cocotb.test()
async def test_pseudo_triple_buffer(dut):
    bench = await start_test(dut)
    m = bench.model
    errors = []
    seq = Seq(bench, threshold=20, compute_enabled=1, compute_busy=0, timestamp=1000)

    # pair 1 -> pseudo slot 0
    await seq.send_good(1, 0, 0, 1000)
    await seq.send_good(2, 0, 0, 1001)
    await seq.cyc()
    check(dut, errors, "p1_start_pseudo0",
          int(dut.start_pair.value) == 1 and int(dut.pair_pseudo_slot.value) == 0, "")
    await seq.cyc()
    check(dut, errors, "p1_pseudo_slot_reg_stays_0",
          int(dut.pair_pseudo_slot.value) == 0 and m.pst[0] == FILL, "")
    await seq.cyc(pair_done=1)
    check(dut, errors, "p1_done_pst0_ready", m.pst[0] == READY and m.p_latest == 0, "")
    # pair 2 -> pfree=1 (slot0 READY latest not eligible)
    await seq.send_good(1, 1, 1, 1010)
    await seq.send_good(2, 1, 1, 1011)
    await seq.cyc()
    check(dut, errors, "p2_start_pseudo1",
          int(dut.start_pair.value) == 1 and int(dut.pair_pseudo_slot.value) == 1, "")
    await seq.cyc(2)
    check(dut, errors, "p2_pseudo_slot_reg_stays_1",
          int(dut.pair_pseudo_slot.value) == 1 and m._pfree_avail(m)[0] == 2,
          "reg=%d comb_pfree=%d" % (int(dut.pair_pseudo_slot.value), m._pfree_avail(m)[0]))
    await seq.cyc(pair_done=1)
    check(dut, errors, "p2_done_prev_latest_free",
          m.pst[0] == FREE and m.pst[1] == READY and m.p_latest == 1, "pst=%s" % m.pst)
    # display holds pseudo slot 0? no: p_latest=1 -> acquire holds slot1
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "p2_display_hold_slot1",
          int(dut.hold_valid_p.value) == 1 and int(dut.hold_slot_p.value) == 1 and m.pref[1] == 1, "")
    # pair 3 -> pfree=0 (slot0 FREE)
    await seq.send_good(1, 2, 2, 1020)
    await seq.send_good(2, 2, 2, 1021)
    await seq.cyc()
    check(dut, errors, "p3_start_pseudo0",
          int(dut.start_pair.value) == 1 and int(dut.pair_pseudo_slot.value) == 0, "")
    await seq.cyc(pair_done=1)
    check(dut, errors, "p3_done_hold_slot1_becomes_old",
          m.pst[0] == READY and m.pst[1] == OLD and m.pref[1] == 1 and m.p_latest == 0,
          "pst=%s pref=%s" % (m.pst, m.pref))
    # pair 4 -> pfree=2 (0 latest, 1 OLD held, 2 FREE)
    await seq.send_good(1, 3, 3, 1030)
    await seq.send_good(2, 3, 3, 1031)
    await seq.cyc()
    check(dut, errors, "p4_start_pseudo2",
          int(dut.start_pair.value) == 1 and int(dut.pair_pseudo_slot.value) == 2, "")
    # while pair 4 is in flight all 3 pseudo slots are unavailable; a valid pair
    # must become a candidate (no start) even though compute is enabled+idle.
    await seq.send_good(1, 0, 4, 1040)
    await seq.send_good(2, 0, 4, 1041)
    await seq.cyc()
    check(dut, errors, "no_pseudo_avail_candidate",
          int(dut.ev_paired.value) == 1 and int(dut.start_pair.value) == 0 and
          int(dut.cand_valid_o.value) == 1 and m._pfree_avail(m)[1] == 0,
          "pst=%s pref=%s cand=%d" % (m.pst, m.pref, m.cand_valid))
    # finish pair 4: pst2 READY latest, pst0 (prev latest, ref 0) -> FREE
    await seq.cyc(pair_done=1)
    check(dut, errors, "p4_done_frees_slot0",
          m.pst[0] == FREE and m.pst[1] == OLD and m.pst[2] == READY and m.p_latest == 2,
          "pst=%s" % m.pst)
    await seq.cyc()
    check(dut, errors, "candidate_launches_when_pseudo_available",
          int(dut.start_pair.value) == 1 and int(dut.pair_pseudo_slot.value) == 0 and
          int(dut.pair_slot_l.value) == 0 and int(dut.pair_slot_r.value) == 0, "")
    await seq.cyc(pair_done=1)
    check(dut, errors, "p5_done_latest_0",
          m.pst[0] == READY and m.p_latest == 0 and m.pst[2] == FREE, "pst=%s" % m.pst)
    # next display acquire releases old hold slot1 (OLD ref1 -> FREE), holds slot0
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "display_release_old_hold_to_free",
          m.pst[1] == FREE and m.pref[1] == 0 and int(dut.hold_slot_p.value) == 0 and m.pref[0] == 1,
          "pst=%s pref=%s" % (m.pst, m.pref))

    # --- compute_enabled=0: valid pair becomes candidate, no start ---
    await seq.set(compute_enabled=0)
    await seq.send_good(1, 1, 5, 1100)
    await seq.send_good(2, 1, 5, 1101)
    await seq.cyc()
    check(dut, errors, "compute_disabled_no_start",
          int(dut.ev_paired.value) == 1 and int(dut.start_pair.value) == 0 and
          int(dut.cand_valid_o.value) == 1, "")
    await seq.set(compute_enabled=1)
    await seq.cyc()
    check(dut, errors, "compute_enabled_launches_candidate",
          int(dut.start_pair.value) == 1 and int(dut.pair_pseudo_slot.value) == 1 and
          int(dut.cand_valid_o.value) == 0, "")
    await seq.cyc(pair_done=1)
    await seq.cyc()
    bench.compare("final")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# 5. BUG-01 regression (RTL v0.13): disp_acq re-acquiring the same latest slot
# ===========================================================================
def ref_invariant_errors(m):
    """Reference-count invariant: refcnt == number of logical holders.

    Raw slot holders: display hold, pending[c], candidate[c], processing[c].
    Pseudo slot holders: display hold_p, in-flight processing (cur_pslot).
    (Before the v0.13 BUG-01 fix, re-acquiring the same latest slot broke this
    invariant: ref grew to old+1 while only the display hold remained.)
    """
    bad = []
    for cam in (1, 2):
        hv, hs = (m.dhold_vl, m.dhold_l) if cam == 1 else (m.dhold_vr, m.dhold_r)
        csl, csr = m.cand_slot_l, m.cand_slot_r
        proc_s = m.proc_slot_l if cam == 1 else m.proc_slot_r
        for s in range(4):
            exp = (int(bool(hv and hs == s)) + int(bool(m.pend_valid[cam] and m.pend_slot[cam] == s)) +
                   int(bool(m.cand_valid and (csl if cam == 1 else csr) == s)) +
                   int(bool(m.proc_active and proc_s == s)))
            if m.ref[cam][s] != exp:
                bad.append("ref%d[%d]=%d exp=%d st=%d" % (cam, s, m.ref[cam][s], exp, m.st[cam][s]))
    for s in range(3):
        exp = int(bool(m.dhold_vp and m.dhold_p == s)) + int(bool(m.proc_active and m.cur_pslot == s))
        if m.pref[s] != exp:
            bad.append("pref[%d]=%d exp=%d pst=%d" % (s, m.pref[s], exp, m.pst[s]))
    return bad


@cocotb.test()
async def test_rerelease_refcnt_fixed(dut):
    """BUG-01 regression (spec expectation, RTL v0.13+): disp_acq re-acquiring
    the same latest slot keeps refcnt unchanged; old latest slots are released
    to FREE on the next acquire and become allocatable again."""
    bench = await start_test(dut)
    m = bench.model
    errors = []
    seq = Seq(bench, threshold=20, compute_enabled=1, compute_busy=1, timestamp=100)

    await seq.send_good(1, 0, 0, 100)
    await seq.send_good(2, 0, 1, 101)
    await seq.cyc()                    # paired -> candidate (compute_busy=1)
    await seq.set(compute_busy=0)
    await seq.cyc()                    # launch candidate
    await seq.cyc(pair_done=1)         # pseudo 0 READY, raw refs released
    await seq.cyc(disp_acq=1)
    await seq.cyc()                    # first acquire: hold L0/R0/p0, refs=1
    check(dut, errors, "first_acquire_refs_are_1",
          m.ref[1][0] == 1 and m.ref[2][0] == 1 and m.pref[0] == 1 and
          int(dut.hold_valid_l.value) == 1 and int(dut.hold_slot_l.value) == 0 and
          int(dut.hold_valid_r.value) == 1 and int(dut.hold_slot_r.value) == 0 and
          int(dut.hold_valid_p.value) == 1 and int(dut.hold_slot_p.value) == 0,
          "ref1=%s ref2=%s pref=%s" % (m.ref[1], m.ref[2], m.pref))

    # repeated disp_acq with NO new frame: pure keep, refs stay 1 (was 2,3,0,1... BUG-01)
    ok_keep = True
    for _ in range(10):
        await seq.cyc(disp_acq=1)
        await seq.cyc()
        ok_keep &= (m.ref[1][0] == 1 and m.ref[2][0] == 1 and m.pref[0] == 1 and
                    int(dut.hold_slot_l.value) == 0 and int(dut.hold_slot_r.value) == 0 and
                    int(dut.hold_slot_p.value) == 0 and not ref_invariant_errors(m))
    check(dut, errors, "ten_reacquires_same_latest_refs_stay_1", ok_keep,
          "ref1=%s ref2=%s pref=%s cov_acq_same=%d/%d/%d" %
          (m.ref[1], m.ref[2], m.pref, m.cov.get("acq_same_l", 0),
           m.cov.get("acq_same_r", 0), m.cov.get("acq_same_p", 0)))

    # new L frame (slot1): slot0 becomes OLD with ref 1 (hold); next acquire
    # releases slot0 to FREE and acquires slot1 (L ref 2 = pending ref + hold)
    await seq.set(compute_busy=1)
    await seq.send_good(1, 1, 2, 200)
    check(dut, errors, "new_L_frame_old_slot_old_ref1",
          m.st[1][0] == OLD and m.ref[1][0] == 1 and m.st[1][1] == READY and m.ref[1][1] == 1,
          "st1=%s ref1=%s" % (m.st[1], m.ref[1]))
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "new_L_frame_old_slot_released_to_free",
          m.st[1][0] == FREE and m.ref[1][0] == 0 and int(dut.hold_slot_l.value) == 1 and
          m.ref[1][1] == 2, "st1=%s ref1=%s hold_l=%d" %
          (m.st[1], m.ref[1], int(dut.hold_slot_l.value)))
    check(dut, errors, "unchanged_R_and_pseudo_keep_refs",
          m.ref[2][0] == 1 and m.pref[0] == 1 and int(dut.hold_slot_r.value) == 0 and
          int(dut.hold_slot_p.value) == 0 and not ref_invariant_errors(m),
          "ref2=%s pref=%s" % (m.ref[2], m.pref))
    await seq.cyc(c1_alloc_slot=0)
    check(dut, errors, "freed_old_slot0_alloc_ok", int(dut.c1_alloc_ok.value) == 1, "")

    # new R frame (slot1) pairs with pending L slot1 -> candidate; disp_acq
    # releases R slot0 to FREE while keeping L slot1 (already held)
    await seq.send_good(2, 1, 3, 201)
    await seq.cyc()
    check(dut, errors, "L_R_pair_forms_candidate",
          int(dut.cand_valid_o.value) == 1 and m.cand_slot_l == 1 and m.cand_slot_r == 1, "")
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "new_R_frame_old_slot_released_keep_L",
          m.st[2][0] == FREE and m.ref[2][0] == 0 and int(dut.hold_slot_r.value) == 1 and
          m.ref[2][1] == 2 and int(dut.hold_slot_l.value) == 1 and not ref_invariant_errors(m),
          "st2=%s ref2=%s st1=%s ref1=%s" % (m.st[2], m.ref[2], m.st[1], m.ref[1]))
    await seq.cyc(c2_alloc_slot=0)
    check(dut, errors, "freed_old_R_slot0_alloc_ok", int(dut.c2_alloc_ok.value) == 1, "")

    # process the candidate -> pseudo slot 1 READY/latest, old p0 (held) -> OLD;
    # next acquire releases p0 to FREE and holds p1; repeated acquires keep pref=1
    await seq.set(compute_busy=0)
    await seq.cyc()                    # launch candidate (pseudo slot 1)
    await seq.cyc(pair_done=1)         # pseudo 1 READY/latest, raw refs released
    check(dut, errors, "pair_done_pseudo1_latest",
          m.p_latest == 1 and m.pst[1] == READY and m.pst[0] == OLD and m.pref[0] == 1 and
          m.ref[1][1] == 1 and m.ref[2][1] == 1, "pst=%s pref=%s ref1=%s" % (m.pst, m.pref, m.ref[1]))
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "pseudo_old_hold_p0_released_to_free",
          m.pst[0] == FREE and m.pref[0] == 0 and int(dut.hold_slot_p.value) == 1 and
          m.pref[1] == 1 and m.ref[1][1] == 1 and m.ref[2][1] == 1 and
          not ref_invariant_errors(m), "pst=%s pref=%s" % (m.pst, m.pref))
    ok_keep2 = True
    for _ in range(10):
        await seq.cyc(disp_acq=1)
        await seq.cyc()
        ok_keep2 &= (m.pref[1] == 1 and m.ref[1][1] == 1 and m.ref[2][1] == 1 and
                     int(dut.hold_slot_p.value) == 1 and int(dut.hold_slot_l.value) == 1 and
                     not ref_invariant_errors(m))
    check(dut, errors, "ten_more_reacquires_L_R_pseudo_refs_stay_1", ok_keep2,
          "ref1=%s ref2=%s pref=%s" % (m.ref[1], m.ref[2], m.pref))
    await seq.cyc()
    bench.compare("final")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


@cocotb.test()
async def test_rerelease_acquire_stress(dut):
    """Alternating disp_acq pattern (no new frame / L only / R only / both) over
    18 rounds with compute_busy=1: exercises same-slot re-acquire and
    acquire-new-slot for raw L, raw R and pseudo; checks the refcnt==holders
    invariant and hold slots every round (DUT==model every cycle)."""
    bench = await start_test(dut)
    m = bench.model
    errors = []
    seq = Seq(bench, threshold=20, compute_enabled=1, compute_busy=1, timestamp=1000)
    # initial pair -> pseudo 0 READY, then acquire all three (refs=1 each)
    await seq.send_good(1, 0, 0, 1000)
    await seq.send_good(2, 0, 0, 1001)
    await seq.cyc()
    await seq.set(compute_busy=0)
    await seq.cyc()
    await seq.cyc(pair_done=1)
    await seq.set(compute_busy=1)
    await seq.cyc(disp_acq=1)
    await seq.cyc()
    check(dut, errors, "stress_initial_hold_all_three",
          int(dut.hold_valid_l.value) == 1 and int(dut.hold_valid_r.value) == 1 and
          int(dut.hold_valid_p.value) == 1 and m.ref[1][0] == 1 and m.ref[2][0] == 1 and
          m.pref[0] == 1, "ref1=%s ref2=%s pref=%s" % (m.ref[1], m.ref[2], m.pref))
    seq_l, seq_r = 1, 1
    ts = 1000
    rounds = 18
    for rnd in range(rounds):
        mode = rnd % 6
        if mode in (2, 3, 4, 5):
            # commit new frames according to the mode
            if mode in (2, 4, 5):
                slot = seq_l & 3
                assert m.alloc_ok(1, slot) == 1, "stress: L slot %d not allocatable rnd=%d" % (slot, rnd)
                ts += 1
                await seq.send_good(1, slot, seq_l, ts)
                seq_l += 1
            if mode in (3, 4, 5):
                slot = seq_r & 3
                assert m.alloc_ok(2, slot) == 1, "stress: R slot %d not allocatable rnd=%d" % (slot, rnd)
                ts += 1
                await seq.send_good(2, slot, seq_r, ts)
                seq_r += 1
            if mode == 5:
                await seq.cyc()        # let the pending pair become candidate
        elif mode == 1:
            pass                        # no new frame: repeated-acquire mode
        # acquire pulse(s)
        n_acq = 3 if mode == 1 else 1
        if mode == 5:
            n_acq = 2
        for _ in range(n_acq):
            await seq.cyc(disp_acq=1)
            await seq.cyc()
            inv = ref_invariant_errors(m)
            if inv:
                errors.append("round %d ref invariant: %s" % (rnd, inv))
                dut._log.error("CHECK stress_round%02d_ref_invariant FAIL %s", rnd, inv)
            ok_hold = (int(dut.hold_valid_l.value) == 1 and int(dut.hold_slot_l.value) == m.latest[1] and
                       int(dut.hold_valid_r.value) == 1 and int(dut.hold_slot_r.value) == m.latest[2] and
                       int(dut.hold_valid_p.value) == 1 and int(dut.hold_slot_p.value) == m.p_latest)
            if not ok_hold:
                errors.append("round %d hold mismatch" % rnd)
                dut._log.error("CHECK stress_round%02d_hold_slots FAIL hold=%d/%d/%d latest=%d/%d/%d",
                               rnd, int(dut.hold_slot_l.value), int(dut.hold_slot_r.value),
                               int(dut.hold_slot_p.value), m.latest[1], m.latest[2], m.p_latest)
    check(dut, errors, "stress_18_rounds_ref_invariant_and_holds",
          not errors, "ref1=%s ref2=%s pref=%s st1=%s st2=%s pst=%s" %
          (m.ref[1], m.ref[2], m.pref, m.st[1], m.st[2], m.pst))
    # finish: launch pending candidate (if any), pair_done, acquire 3x, check
    await seq.set(compute_busy=0)
    await seq.cyc()
    await seq.cyc(pair_done=1)
    ok_end = True
    for _ in range(3):
        await seq.cyc(disp_acq=1)
        await seq.cyc()
        ok_end &= (not ref_invariant_errors(m) and
                   int(dut.hold_slot_l.value) == m.latest[1] and
                   int(dut.hold_slot_r.value) == m.latest[2] and
                   int(dut.hold_slot_p.value) == m.p_latest)
    check(dut, errors, "stress_end_acquires_ref_invariant", ok_end,
          "ref1=%s ref2=%s pref=%s pst=%s" % (m.ref[1], m.ref[2], m.pref, m.pst))
    # all FREE slots must be allocatable again (no leaked OLD ref>0 slots)
    leaked = []
    for cam in (1, 2):
        for s in range(4):
            if m.st[cam][s] == OLD and m.ref[cam][s] != 0:
                leaked.append((cam, s, m.ref[cam][s]))
            if m.st[cam][s] == FREE and m.ref[cam][s] != 0:
                leaked.append((cam, s, m.ref[cam][s]))
    check(dut, errors, "stress_no_leaked_refs", not leaked and m.cov.get("acq_same_l", 0) >= 10 and
          m.cov.get("acq_same_r", 0) >= 10 and m.cov.get("acq_same_p", 0) >= 10,
          "leaked=%s acq_same=%d/%d/%d" % (leaked, m.cov.get("acq_same_l", 0),
                                           m.cov.get("acq_same_r", 0), m.cov.get("acq_same_p", 0)))
    await seq.cyc()
    bench.compare("final")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# 6. Constrained-random protocol-aware stress against the reference model
# ===========================================================================
@cocotb.test()
async def test_random_model_equiv(dut):
    seed = int(os.environ.get("SEED", "20261222"))
    rng = random.Random(seed ^ 0x46524D47)
    bench = await start_test(dut)
    m = bench.model
    errors = []
    N = 6000
    # environment state
    seq_no = {1: 0, 2: 0}
    plan = {1: None, 2: None}      # (kind, slot, seq, due_cycle)
    ts = 1000
    threshold = 20
    compute_enabled = 1
    compute_busy = 0
    aborts = 0
    for cyc in range(N):
        inp = blank_inputs()
        # ---- level inputs ----
        if rng.random() < 0.25:
            r = rng.random()
            if r < 0.7:
                ts = (ts + rng.randrange(0, 5)) & M32
            elif r < 0.9:
                ts = (ts + rng.randrange(20, 300)) & M32
            else:
                ts = (ts + rng.choice([0x7FFFFFF0, 0xFFFFFFF0, 0x80000000])) & M32
        if rng.random() < 0.012:
            threshold = rng.choice([0, 1, 2, 3, 5, 10, 20, 60, 200, 1000, 65535])
        if rng.random() < 0.015:
            compute_enabled ^= 1
        if rng.random() < 0.05:
            compute_busy = rng.random() < 0.55
        elif m.proc_active and rng.random() < 0.08:
            compute_busy = 1
        inp["timestamp_ms"] = ts
        inp["threshold_ms"] = threshold
        inp["compute_enabled"] = compute_enabled
        inp["compute_busy"] = compute_busy
        if rng.random() < 0.04 and not m.proc_active and not m.abort_pend:
            inp["disp_acq"] = 1
        if rng.random() < 0.006:
            inp["abort_pulse"] = 1
        if m.proc_active and rng.random() < 0.06:
            inp["pair_done"] = 1
        elif m.proc_active and rng.random() < 0.05:
            inp["abort_pulse"] = 1
        elif not m.proc_active and rng.random() < 0.003:
            inp["pair_done"] = 1
        # ---- camera DMA protocol-aware events ----
        for cam in (1, 2):
            pre = "c%d_" % cam
            p = plan[cam]
            if p is not None and p[3] <= cyc:
                kind, slot, sq, _ = p
                plan[cam] = None
                if kind == "commit":
                    inp[pre + "ev_good"] = 1
                    inp[pre + "cur_slot"] = slot
                    inp[pre + "cur_seq"] = sq
                elif kind == "bad":
                    inp[pre + "ev_bad"] = 1
                    inp[pre + "cur_slot"] = slot
                    inp[pre + "cur_seq"] = sq
                elif kind == "stall":
                    # frame abandoned with ev_bad while still FILL or simply nothing
                    pass
            elif p is not None and p[0] == "alloc_wait":
                # waiting for a free slot, retry later (not typical but harmless)
                plan[cam] = None
            elif p is None and rng.random() < 0.22:
                slot = seq_no[cam] & 3
                sq = seq_no[cam] & 0xFFFF
                seq_no[cam] += 1
                if m.alloc_ok(cam, slot):
                    inp[pre + "alloc_req"] = 1
                    inp[pre + "alloc_slot"] = slot
                    r = rng.random()
                    due = cyc + 1 + (1 if rng.random() < 0.3 else 0)
                    if r < 0.80:
                        plan[cam] = ("commit", slot, sq, due)
                    elif r < 0.93:
                        plan[cam] = ("bad", slot, sq, due)
                    else:
                        plan[cam] = ("stall", slot, sq, due)
                else:
                    inp[pre + "ev_starve"] = 1
            # small chance of chaos events (arbitrary cur_slot / ev_good)
            if p is None and rng.random() < 0.015:
                r = rng.random()
                if r < 0.4:
                    inp[pre + "ev_good"] = 1
                    inp[pre + "cur_slot"] = rng.randrange(4)
                    inp[pre + "cur_seq"] = rng.randrange(65536)
                elif r < 0.7:
                    inp[pre + "ev_bad"] = 1
                    inp[pre + "cur_slot"] = rng.randrange(4)
                else:
                    inp[pre + "ev_starve"] = 1
        if inp["abort_pulse"]:
            aborts += 1
        await bench.step_inputs(inp)
    bench.compare("random_final")
    # drain a few cycles
    for _ in range(4):
        inp = blank_inputs()
        inp["threshold_ms"] = threshold
        inp["compute_enabled"] = 1
        inp["compute_busy"] = 0
        await bench.step_inputs(inp)
    bench.compare("random_drain")
    cov = m.cov
    dut._log.info("RANDOM COVERAGE seed=%d cycles=%d aborts=%d cov=%s", seed, N, aborts, dict(sorted(cov.items())))
    check(dut, errors, "random_model_equiv_%d_cycles" % N, True, "all outputs+internal state matched")
    # Only the categories that every seed reaches reliably are hard assertions
    # here; all remaining event types (rej_zero, pair_done, pair_launch,
    # cand_launch, drop_busy, abort_proc, abort_cand, ...) are covered
    # deterministically by the directed testcases above and are reported as
    # extra statistics from the random run (seed-dependent).
    for key in ("alloc1", "alloc2", "paired", "rej_window", "drop_superseded",
                "raw_starve", "ev_good1", "ev_good2", "acq_exec"):
        check(dut, errors, "random_cov_%s" % key, cov.get(key, 0) > 0,
              "count=%d" % cov.get(key, 0))
    extra = {k: cov.get(k, 0) for k in ("rej_zero", "pair_done", "pair_launch", "cand_launch",
                                        "drop_busy", "abort_proc", "abort_cand", "cand_no_pseudo")}
    dut._log.info("RANDOM COVERAGE extra (seed-dependent, directed tests cover): %s", extra)
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)
