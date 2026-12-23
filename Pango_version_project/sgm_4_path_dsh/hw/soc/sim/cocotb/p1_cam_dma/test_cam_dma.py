"""P1-03: soc_cam_dma cocotb tests (cocotb 2.1.0 + iverilog 12.0).

DUT: hw/soc/rtl/soc_cam_dma.sv (includes the P1-FIX-3 fix for FINDING-DMA-2,
see BUG.md), elaborated with the camera-2
parameters used in soc_top.sv: CAM_BASE = 30'h0040_0000, AXI_ID = 8'h62
(slot stride 0x10_0000, address = CAM_BASE + slot*0x10_0000 + beat*32).
Stimulus: 264-bit FIFO entries generated in Python (same format as
soc_dvp_capture: SOF tag=1 data[15:0]=seq, data tags=0, EOF tag=2).
AXI4 slave: local AxiWriteRam (256-bit data, 30-bit address, 8-bit ID) in
cam_dma_model.py; alloc_req/alloc_ok/cur_seq/cur_slot follow soc_frame_mgr
semantics via AllocModel.

Observed RTL facts (documented in BUG.md / README.md, tests assert the actual
RTL behavior):
  * An EOF-bad frame (count mismatch / overflow flag / BRESP error) HAS already
    streamed all its beats into the AXI slot before the EOF marker is evaluated;
    what is suppressed is publication: ev_good is not pulsed and frame_seq/slot
    outputs keep the previous good frame.  ev_bad pulses instead and the
    frame_mgr model releases the FILL slot back to FREE.
  * There is no explicit "slot release" signal on soc_cam_dma; ownership is
    returned through ev_bad/ev_good observed by soc_frame_mgr.
  * FIXED (was FINDING-DMA-2): a new SOF marker arriving mid-frame (instead of
    an EOF) used to switch to the new frame directly from D_MARK to D_AW
    without an alloc handshake while ev_bad carried the NEW cur_seq/cur_slot.
    Now D_MARK pulses ev_bad with the OLD seq_q/slot_q, D_SOF2ALLOC adopts the
    new SOF and the frame goes through D_ALLOC (granted -> D_AW, denied ->
    D_DROP -> ev_starve).  D_DROP also resynchronises when it meets a new SOF
    instead of the dropped frame's EOF.  The tests below assert this fixed
    behaviour (two alloc requests for the restarted two-frame stream, old slot
    freed, new slot READY, no leak).
"""

from __future__ import annotations

import json
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from cam_dma_model import (
    MASK256,
    AXI_ID,
    AllocModel,
    AxiWriteRam,
    Checker,
    EntryFifo,
    build_frame,
    mk_eof,
    mk_sof,
    sim_ns,
)

CAM_BASE = 0x0040_0000
SLOT_STRIDE = 0x10_0000
NBEATS = 19200
NBURSTS = 2400


def write_meta():
    p = os.environ.get("A2_META")
    if p:
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"sim_time_ns": sim_ns()}, f)


class DmaEnv:
    def __init__(self, dut, seed=20261222):
        self.dut = dut
        self.seed = seed
        self.fifo = EntryFifo(dut)
        self.axi = AxiWriteRam(dut, expect_id=AXI_ID)
        self.alloc = AllocModel(dut)

    async def start(self):
        dut = self.dut
        dut.rst_n.value = 0
        dut.alloc_ok.value = 0
        dut.rdata.value = 0
        dut.rempty.value = 1
        dut.m_axi_awready.value = 0
        dut.m_axi_wready.value = 0
        dut.m_axi_bvalid.value = 0
        dut.m_axi_bid.value = 0
        dut.m_axi_bresp.value = 0
        cocotb.start_soon(Clock(dut.clk, 8, unit="ns").start())
        cocotb.start_soon(self.fifo.run())
        cocotb.start_soon(self.axi.run())
        cocotb.start_soon(self.alloc.run())
        for _ in range(5):
            await RisingEdge(dut.clk)
        dut.rst_n.value = 1
        for _ in range(4):
            await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)

    async def load(self, entries):
        await FallingEdge(self.dut.clk)
        self.fifo.load(entries)

    async def wait_event_count(self, n, timeout_ns=60_000_000):
        t0 = sim_ns()
        while len(self.alloc.events) < n:
            await Timer(4000, unit="ns")
            if sim_ns() - t0 > timeout_ns:
                raise AssertionError(
                    f"timeout waiting for {n} events after {sim_ns() - t0} ns; have {len(self.alloc.events)}: {self.alloc.events}"
                )
        await Timer(400, unit="ns")


def check_slot_memory(ck, name, mem, slot, golden):
    base_word = (CAM_BASE + slot * SLOT_STRIDE) >> 5
    bad = None
    for i, g in enumerate(golden):
        got = mem.get(base_word + i)
        if got != (g & MASK256):
            bad = f"beat {i}: got={got if got is None else hex(got)} expect={g & MASK256:#066x}"
            break
    ck(name, bad is None, bad or "")


def check_burst_addresses(ck, name, bursts, start_idx, slot, nbursts=NBURSTS):
    base = CAM_BASE + slot * SLOT_STRIDE
    bad = None
    for j in range(nbursts):
        b = bursts[start_idx + j]
        exp = base + j * 256
        if b["addr"] != exp:
            bad = f"burst {j}: addr={b['addr']:#x} expect={exp:#x}"
            break
    ck(name, bad is None, bad or "")


def check_bursts_well_formed(ck, name, axi, expect_bad_bresp=0):
    bad = None
    n_bad_resp = 0
    for b in axi.bursts:
        ok = (
            b["len"] == 7 and b["size"] == 5 and b["burst"] == 1 and b["awid"] == AXI_ID
            and b["nbeats"] == 8 and b["b_ok"] is not None and b["strb_bad"] == 0 and b["wlast_bad"] == 0
        )
        if not ok:
            bad = f"burst {b['idx']}: len={b['len']} size={b['size']} burst={b['burst']} id={b['awid']:#x} nbeats={b['nbeats']} b_ok={b['b_ok']} strb_bad={b['strb_bad']} wlast_bad={b['wlast_bad']}"
            break
        if b["b_ok"] is False:
            n_bad_resp += 1
    ck(name, bad is None and n_bad_resp == expect_bad_bresp,
       (bad or "") + f" n_bad_bresp={n_bad_resp} expect={expect_bad_bresp}")


@cocotb.test()
async def test_good_frames_slot_cycle_and_alloc(dut):
    """5 good frames -> slots 0,1,2,3,0; one denied frame (slot READY) -> ev_starve, then release and retry."""
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} good frames: slots 0..3 cycle, READY-slot alloc denial, release+retry")
    rng = random.Random(seed ^ 0xA001)
    env = DmaEnv(dut, seed=seed)
    await env.start()

    ck("reset_outputs_idle",
       int(dut.frame_seq.value) == 0 and int(dut.slot.value) == 0 and int(dut.ev_good.value) == 0
       and int(dut.ev_bad.value) == 0 and int(dut.ev_starve.value) == 0 and int(dut.alloc_req.value) == 0
       and int(dut.err.value) == 0)
    ck("initial_slots_all_FREE", env.alloc.state == ["FREE"] * 4, f"{env.alloc.state}")

    for seq in range(4):
        beats = [rng.getrandbits(256) for _ in range(NBEATS)]
        aw0, w0, b0 = env.axi.n_aw, env.axi.n_w, env.axi.n_b
        await env.load(build_frame(seq, beats))
        await env.wait_event_count(seq + 1)
        ev = env.alloc.events[-1]
        slot = seq % 4
        ck(f"seq{seq}_ev_good_pulsed_seq{seq}_slot{slot}",
           ev["kind"] == "good" and ev["seq"] == seq and ev["slot"] == slot, f"{ev}")
        ck(f"seq{seq}_frame_seq_and_slot_outputs",
           int(dut.frame_seq.value) == seq and int(dut.slot.value) == slot,
           f"frame_seq={int(dut.frame_seq.value)} slot={int(dut.slot.value)}")
        lastreq = env.alloc.requests[-1] if env.alloc.requests else {}
        ck(f"seq{seq}_alloc_req_once_cur_seq{seq}_cur_slot{slot}_granted",
           len(env.alloc.requests) == seq + 1 and lastreq.get("seq") == seq and lastreq.get("slot") == slot
           and lastreq.get("granted") is True, f"{lastreq}")
        ck(f"seq{seq}_2400_AW_19200_W_2400_B",
           env.axi.n_aw - aw0 == NBURSTS and env.axi.n_w - w0 == NBEATS and env.axi.n_b - b0 == NBURSTS,
           f"dAW={env.axi.n_aw - aw0} dW={env.axi.n_w - w0} dB={env.axi.n_b - b0}")
        check_burst_addresses(ck, f"seq{seq}_burst_addresses_slot{slot}_base_plus_jx256", env.axi.bursts, aw0, slot)
        check_slot_memory(ck, f"seq{seq}_slot{slot}_memory_bit_exact_19200_words", env.axi.mem, slot, beats)
        ck(f"seq{seq}_slot{slot}_state_READY_after_ev_good", env.alloc.state[slot] == "READY", f"{env.alloc.state}")
        ck(f"seq{seq}_fifo_drained", len(env.fifo.q) == 0, f"q={len(env.fifo.q)}")
    ck("after_4_good_slots_0_3_READY", env.alloc.state == ["READY"] * 4, f"{env.alloc.state}")
    ck("counts_after_4_good_good4_bad0_starve0", env.alloc.counts == {"good": 4, "bad": 0, "starve": 0}, f"{env.alloc.counts}")
    ck("err_output_0_after_good_frames", int(dut.err.value) == 0)

    # ---- frame seq=4 wants slot 0 which is READY -> alloc denied -> whole frame dropped ----
    aw0 = env.axi.n_aw
    beats4a = [rng.getrandbits(256) for _ in range(NBEATS)]
    await env.load(build_frame(4, beats4a))
    await env.wait_event_count(5)
    ev = env.alloc.events[-1]
    ck("seq4_slot0_READY_alloc_denied_ev_starve", ev["kind"] == "starve" and ev["seq"] == 4 and ev["slot"] == 0, f"{ev}")
    lastreq = env.alloc.requests[-1]
    ck("seq4_denied_request_logged_cur_seq4_slot0_ungranted",
       len(env.alloc.requests) == 5 and lastreq["seq"] == 4 and lastreq["slot"] == 0 and lastreq["granted"] is False,
       f"{lastreq}")
    ck("seq4_denied_whole_frame_dropped_no_AXI_bursts_no_W_beats",
       env.axi.n_aw == aw0 and len(env.fifo.q) == 0, f"n_aw={env.axi.n_aw} aw0={aw0} q={len(env.fifo.q)}")
    ck("seq4_denied_not_counted_as_ev_bad_or_good",
       env.alloc.counts == {"good": 4, "bad": 0, "starve": 1}, f"{env.alloc.counts}")
    ck("seq4_denied_frame_seq_slot_unchanged_3_3", int(dut.frame_seq.value) == 3 and int(dut.slot.value) == 3)
    ck("seq4_denied_slot0_still_READY", env.alloc.state[0] == "READY", f"{env.alloc.state}")

    # ---- release slot 0 (stand-in for display consuming it), retry seq=4 -> accepted, overwrite ----
    env.alloc.release(0)
    ck("release_slot0_to_FREE", env.alloc.state[0] == "FREE", f"{env.alloc.state}")
    beats4b = [rng.getrandbits(256) for _ in range(NBEATS)]
    aw0, w0 = env.axi.n_aw, env.axi.n_w
    await env.load(build_frame(4, beats4b))
    await env.wait_event_count(6)
    ev = env.alloc.events[-1]
    ck("seq4_retry_ev_good_seq4_slot0", ev["kind"] == "good" and ev["seq"] == 4 and ev["slot"] == 0, f"{ev}")
    ck("seq4_retry_outputs_4_0", int(dut.frame_seq.value) == 4 and int(dut.slot.value) == 0)
    lastreq = env.alloc.requests[-1]
    ck("seq4_retry_alloc_granted", len(env.alloc.requests) == 6 and lastreq["seq"] == 4 and lastreq["granted"] is True, f"{lastreq}")
    ck("seq4_retry_2400_AW_19200_W", env.axi.n_aw - aw0 == NBURSTS and env.axi.n_w - w0 == NBEATS)
    check_burst_addresses(ck, "seq4_retry_burst_addresses_slot0", env.axi.bursts, aw0, 0)
    check_slot_memory(ck, "seq4_retry_slot0_overwritten_new_golden_bit_exact", env.axi.mem, 0, beats4b)
    ck("seq4_retry_slot0_READY_again", env.alloc.state[0] == "READY", f"{env.alloc.state}")

    ck("total_12000_AW_96000_W_12000_B_12000_WLAST",
       env.axi.n_aw == 12000 and env.axi.n_w == 96000 and env.axi.n_b == 12000 and env.axi.n_wlast == 12000,
       f"aw={env.axi.n_aw} w={env.axi.n_w} b={env.axi.n_b} wlast={env.axi.n_wlast}")
    check_bursts_well_formed(ck, "all_12000_bursts_AWLEN7_AWSIZE5_INCR_ID62_WSTRB_all_8beats_B_OKAY", env.axi)
    ck("no_axi_field_violations", len(env.axi.viol) == 0, f"{env.axi.viol[:3]}")
    ck("no_axi_protocol_errors", len(env.axi.protocol_errors) == 0, f"{env.axi.protocol_errors[:3]}")
    ck("final_counts_good5_bad0_starve1", env.alloc.counts == {"good": 5, "bad": 0, "starve": 1}, f"{env.alloc.counts}")
    ck("alloc_requests_6_total_5_granted_1_denied",
       len(env.alloc.requests) == 6 and sum(1 for r in env.alloc.requests if r["granted"]) == 5)
    ck("err_output_stays_0", int(dut.err.value) == 0)
    write_meta()
    ck.finish()


@cocotb.test()
async def test_bad_frames_not_published_and_alloc_denied(dut):
    """EOF count mismatches / overflow flag -> ev_bad, no publication, slot released; alloc denied drops frame."""
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} bad frames: pix/lines/beats mismatch + overflow flag; alloc denied on FREE slot")
    rng = random.Random(seed ^ 0xA002)
    env = DmaEnv(dut, seed=seed)
    await env.start()

    cases = [
        ("pix_mismatch", 5, {"pix": 307199}),
        ("lines_mismatch", 6, {"lines": 479}),
        ("beats_mismatch", 7, {"eof_beats": 19199}),
        ("overflow_flag", 8, {"flags": 0x02}),
    ]
    for i, (name, seq, kw) in enumerate(cases):
        beats = [rng.getrandbits(256) for _ in range(NBEATS)]
        slot = seq % 4
        aw0, w0, b0 = env.axi.n_aw, env.axi.n_w, env.axi.n_b
        await env.load(build_frame(seq, beats, **kw))
        await env.wait_event_count(i + 1)
        ev = env.alloc.events[-1]
        ck(f"bad_{name}_ev_bad_seq{seq}_slot{slot}", ev["kind"] == "bad" and ev["seq"] == seq and ev["slot"] == slot, f"{ev}")
        ck(f"bad_{name}_not_published_no_ev_good_frame_seq_slot_unchanged",
           env.alloc.counts["good"] == 0 and int(dut.frame_seq.value) == 0 and int(dut.slot.value) == 0)
        lastreq = env.alloc.requests[-1]
        ck(f"bad_{name}_alloc_request_granted_once",
           len(env.alloc.requests) == i + 1 and lastreq["seq"] == seq and lastreq["slot"] == slot and lastreq["granted"] is True,
           f"{lastreq}")
        ck(f"bad_{name}_slot{slot}_released_FREE_by_ev_bad", env.alloc.state[slot] == "FREE", f"{env.alloc.state}")
        # RTL streams the 19200 beats into the slot before EOF is evaluated
        ck(f"bad_{name}_rtl_wrote_2400_bursts_19200_beats_before_EOF",
           env.axi.n_aw - aw0 == NBURSTS and env.axi.n_w - w0 == NBEATS and env.axi.n_b - b0 == NBURSTS,
           f"dAW={env.axi.n_aw - aw0} dW={env.axi.n_w - w0} dB={env.axi.n_b - b0}")
        ck(f"bad_{name}_err_output_0_only_BRESP_sets_err", int(dut.err.value) == 0)
        ck(f"bad_{name}_fifo_drained", len(env.fifo.q) == 0, f"q={len(env.fifo.q)}")
        check_slot_memory(ck, f"bad_{name}_slot{slot}_written_data_unpublished_rtl_behavior", env.axi.mem, slot, beats)
    ck("counts_good0_bad4_starve0", env.alloc.counts == {"good": 0, "bad": 4, "starve": 0}, f"{env.alloc.counts}")
    ck("all_slots_FREE_after_4_bad_frames", env.alloc.state == ["FREE"] * 4, f"{env.alloc.state}")

    # ---- force alloc denied on a FREE slot (seq=9 -> slot 1): whole frame dropped, ev_starve, no bursts ----
    env.alloc.force_deny = True
    aw0 = env.axi.n_aw
    await env.load(build_frame(9, [rng.getrandbits(256) for _ in range(NBEATS)]))
    await env.wait_event_count(5)
    ev = env.alloc.events[-1]
    ck("alloc_denied_FREE_slot_ev_starve_seq9_slot1", ev["kind"] == "starve" and ev["seq"] == 9 and ev["slot"] == 1, f"{ev}")
    ck("alloc_denied_no_AXI_bursts_no_W_beats_frame_dropped",
       env.axi.n_aw == aw0 and len(env.fifo.q) == 0, f"n_aw={env.axi.n_aw} q={len(env.fifo.q)}")
    ck("alloc_denied_not_counted_ev_bad_or_good", env.alloc.counts == {"good": 0, "bad": 4, "starve": 1}, f"{env.alloc.counts}")
    lastreq = env.alloc.requests[-1]
    ck("alloc_denied_request_logged_cur_seq9_slot1_ungranted",
       len(env.alloc.requests) == 5 and lastreq["seq"] == 9 and lastreq["slot"] == 1 and lastreq["granted"] is False, f"{lastreq}")
    ck("alloc_denied_slot1_remains_FREE", env.alloc.state[1] == "FREE", f"{env.alloc.state}")
    ck("alloc_denied_frame_seq_slot_outputs_unchanged", int(dut.frame_seq.value) == 0 and int(dut.slot.value) == 0)
    env.alloc.force_deny = False

    # ---- same frame accepted once slot ownership is allowed again ----
    beats9 = [rng.getrandbits(256) for _ in range(NBEATS)]
    aw0, w0, b0 = env.axi.n_aw, env.axi.n_w, env.axi.n_b
    await env.load(build_frame(9, beats9))
    await env.wait_event_count(6)
    ev = env.alloc.events[-1]
    ck("recovery_after_deny_ev_good_seq9_slot1", ev["kind"] == "good" and ev["seq"] == 9 and ev["slot"] == 1, f"{ev}")
    ck("recovery_outputs_frame_seq9_slot1", int(dut.frame_seq.value) == 9 and int(dut.slot.value) == 1)
    ck("recovery_2400_AW_19200_W_2400_B",
       env.axi.n_aw - aw0 == NBURSTS and env.axi.n_w - w0 == NBEATS and env.axi.n_b - b0 == NBURSTS)
    check_burst_addresses(ck, "recovery_burst_addresses_slot1", env.axi.bursts, aw0, 1)
    check_slot_memory(ck, "recovery_slot1_memory_bit_exact_19200_words", env.axi.mem, 1, beats9)
    ck("recovery_slot1_READY", env.alloc.state[1] == "READY", f"{env.alloc.state}")
    ck("total_12000_AW_96000_W_12000_B", env.axi.n_aw == 12000 and env.axi.n_w == 96000 and env.axi.n_b == 12000,
       f"aw={env.axi.n_aw} w={env.axi.n_w} b={env.axi.n_b}")
    check_bursts_well_formed(ck, "all_12000_bursts_well_formed_B_OKAY", env.axi)
    ck("no_axi_field_violations", len(env.axi.viol) == 0, f"{env.axi.viol[:3]}")
    ck("no_axi_protocol_errors", len(env.axi.protocol_errors) == 0, f"{env.axi.protocol_errors[:3]}")
    ck("final_counts_good1_bad4_starve1", env.alloc.counts == {"good": 1, "bad": 4, "starve": 1}, f"{env.alloc.counts}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_premature_eof_mid_burst_zero_pad(dut):
    """100 beats then EOF in the middle of an 8-beat burst: remaining 4 W beats zero-padded, ev_bad, slot freed, next frame good."""
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} premature EOF after 100 beats: zero-pad + ev_bad + recovery")
    rng = random.Random(seed ^ 0xA003)
    env = DmaEnv(dut, seed=seed)
    await env.start()

    beats = [rng.getrandbits(256) for _ in range(100)]
    # 100 data beats then an EOF marker: the DMA expects 19200 beats / 307200 px /
    # 480 lines, so the short frame is judged bad when the marker is processed.
    await env.load([mk_sof(2)] + beats + [mk_eof(307200, 480, 19200, 0)])
    await env.wait_event_count(1)
    ev = env.alloc.events[-1]
    ck("premature_eof_ev_bad_seq2_slot2", ev["kind"] == "bad" and ev["seq"] == 2 and ev["slot"] == 2, f"{ev}")
    ck("premature_eof_13_bursts_104_W_beats_13_WLAST_13_B",
       env.axi.n_aw == 13 and env.axi.n_w == 104 and env.axi.n_wlast == 13 and env.axi.n_b == 13,
       f"aw={env.axi.n_aw} w={env.axi.n_w} wlast={env.axi.n_wlast} b={env.axi.n_b}")
    base_word = (CAM_BASE + 2 * SLOT_STRIDE) >> 5
    ck("premature_eof_first_100_beats_bit_exact_golden",
       all(env.axi.mem.get(base_word + i) == beats[i] for i in range(100)))
    ck("premature_eof_remaining_4_beats_of_burst_zero_padded",
       all(env.axi.mem.get(base_word + i) == 0 for i in range(100, 104)), "burst 12 beats must be 0,0,0,0")
    ck("premature_eof_slot2_released_FREE", env.alloc.state[2] == "FREE", f"{env.alloc.state}")
    ck("premature_eof_not_published", env.alloc.counts["good"] == 0 and int(dut.frame_seq.value) == 0 and int(dut.slot.value) == 0)
    ck("premature_eof_fifo_drained", len(env.fifo.q) == 0, f"q={len(env.fifo.q)}")
    check_bursts_well_formed(ck, "premature_eof_13_bursts_well_formed", env.axi)

    beats2 = [rng.getrandbits(256) for _ in range(NBEATS)]
    aw0 = env.axi.n_aw
    await env.load(build_frame(2, beats2))
    await env.wait_event_count(2)
    ev = env.alloc.events[-1]
    ck("recover_after_premature_eof_ev_good_seq2_slot2", ev["kind"] == "good" and ev["seq"] == 2 and ev["slot"] == 2, f"{ev}")
    ck("recover_outputs_frame_seq2_slot2", int(dut.frame_seq.value) == 2 and int(dut.slot.value) == 2)
    ck("recover_2413_total_AW_19304_W_2413_B",
       env.axi.n_aw == 2413 and env.axi.n_w == 19304 and env.axi.n_b == 2413,
       f"aw={env.axi.n_aw} w={env.axi.n_w} b={env.axi.n_b}")
    check_burst_addresses(ck, "recover_burst_addresses_slot2", env.axi.bursts, aw0, 2)
    check_slot_memory(ck, "recover_slot2_memory_bit_exact_new_golden", env.axi.mem, 2, beats2)
    check_bursts_well_formed(ck, "all_2413_bursts_well_formed_B_OKAY", env.axi)
    ck("no_axi_field_violations", len(env.axi.viol) == 0, f"{env.axi.viol[:3]}")
    ck("no_axi_protocol_errors", len(env.axi.protocol_errors) == 0, f"{env.axi.protocol_errors[:3]}")
    ck("final_counts_good1_bad1_starve0", env.alloc.counts == {"good": 1, "bad": 1, "starve": 0}, f"{env.alloc.counts}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_sof_restart_mid_frame_alloc_handshake(dut):
    """New SOF mid-frame (no EOF): ev_bad with the OLD seq/slot, then the new frame does a normal alloc handshake.

    Regression for P1-FIX-3 (BUG.md FINDING-DMA-2, status FIXED):
    D_MARK pulses ev_bad while cur_seq/cur_slot still hold the old 6/2, then
    D_SOF2ALLOC adopts SOF(7) and requests slot 3 through D_ALLOC.  The frame
    manager frees the old FILL slot 2, grants slot 3, and frame 7 is written
    and becomes READY via ev_good: no slot leak and no un-owned write.
    """
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} new SOF mid-frame (FIXED): ev_bad old seq6/slot2, new frame 7/3 via D_ALLOC handshake")
    rng = random.Random(seed ^ 0xA004)
    env = DmaEnv(dut, seed=seed)
    await env.start()

    beatsA = [rng.getrandbits(256) for _ in range(100)]
    beatsB = [rng.getrandbits(256) for _ in range(NBEATS)]
    entries = [mk_sof(6)] + beatsA + [mk_sof(7)] + beatsB + [mk_eof(307200, 480, 19200, 0)]
    await env.load(entries)
    await env.wait_event_count(2)
    evs = env.alloc.events
    ck("sof_restart_events_bad_then_good", [e["kind"] for e in evs] == ["bad", "good"], f"{evs}")
    ck("sof_restart_ev_bad_pulse_carries_OLD_cur_seq6_cur_slot2", evs[0]["seq"] == 6 and evs[0]["slot"] == 2, f"{evs[0]}")
    ck("sof_restart_ev_good_seq7_slot3_outputs", evs[1]["seq"] == 7 and evs[1]["slot"] == 3
       and int(dut.frame_seq.value) == 7 and int(dut.slot.value) == 3)
    ck("sof_restart_TWO_alloc_requests_old6_2_and_new7_3_each_granted",
       len(env.alloc.requests) == 2
       and env.alloc.requests[0]["seq"] == 6 and env.alloc.requests[0]["slot"] == 2 and env.alloc.requests[0]["granted"] is True
       and env.alloc.requests[1]["seq"] == 7 and env.alloc.requests[1]["slot"] == 3 and env.alloc.requests[1]["granted"] is True,
       f"requests={env.alloc.requests}")
    ck("sof_restart_new_frame_alloc_req_AFTER_old_ev_bad",
       env.alloc.requests[0]["ns"] < evs[0]["ns"] < env.alloc.requests[1]["ns"],
       f"req0={env.alloc.requests[0]['ns']} ev_bad={evs[0]['ns']} req1={env.alloc.requests[1]['ns']}")
    ck("sof_restart_2413_AW_19304_W_2413_B",
       env.axi.n_aw == 2413 and env.axi.n_w == 19304 and env.axi.n_b == 2413,
       f"aw={env.axi.n_aw} w={env.axi.n_w} b={env.axi.n_b}")
    baseA = (CAM_BASE + 2 * SLOT_STRIDE) >> 5
    ck("sof_restart_slot2_first_100_beats_golden_then_4_zero_pad",
       all(env.axi.mem.get(baseA + i) == beatsA[i] for i in range(100))
       and all(env.axi.mem.get(baseA + i) == 0 for i in range(100, 104)))
    check_slot_memory(ck, "sof_restart_slot3_memory_bit_exact_beatsB", env.axi.mem, 3, beatsB)
    ck("sof_restart_frame_mgr_old_slot2_FREE_new_slot3_READY_no_leak",
       env.alloc.state == ["FREE", "FREE", "FREE", "READY"], f"{env.alloc.state}")
    ck("sof_restart_no_axi_field_violations", len(env.axi.viol) == 0, f"{env.axi.viol[:3]}")
    ck("sof_restart_no_protocol_errors", len(env.axi.protocol_errors) == 0, f"{env.axi.protocol_errors[:3]}")

    # a normal frame afterwards (seq=8 -> slot 0, FREE) still goes through the alloc handshake and publishes
    beatsC = [rng.getrandbits(256) for _ in range(NBEATS)]
    aw0 = env.axi.n_aw
    await env.load(build_frame(8, beatsC))
    await env.wait_event_count(3)
    ev = env.alloc.events[-1]
    ck("after_sof_restart_normal_frame_alloc_and_publish",
       ev["kind"] == "good" and ev["seq"] == 8 and ev["slot"] == 0 and len(env.alloc.requests) == 3
       and env.alloc.requests[2]["seq"] == 8 and env.alloc.requests[2]["slot"] == 0 and env.alloc.requests[2]["granted"] is True,
       f"ev={ev} reqs={env.alloc.requests}")
    ck("after_sof_restart_outputs_8_0", int(dut.frame_seq.value) == 8 and int(dut.slot.value) == 0)
    check_burst_addresses(ck, "after_sof_restart_burst_addresses_slot0", env.axi.bursts, aw0, 0)
    check_slot_memory(ck, "after_sof_restart_slot0_memory_bit_exact_beatsC", env.axi.mem, 0, beatsC)
    ck("after_sof_restart_4813_AW_4813_B", env.axi.n_aw == 4813 and env.axi.n_b == 4813,
       f"aw={env.axi.n_aw} b={env.axi.n_b}")
    check_bursts_well_formed(ck, "all_4813_bursts_well_formed_B_OKAY", env.axi)
    ck("final_counts_good2_bad1_starve0", env.alloc.counts == {"good": 2, "bad": 1, "starve": 0}, f"{env.alloc.counts}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_sof_restart_alloc_denied_and_drop_resync(dut):
    """Mid-frame new SOF whose alloc is denied -> ev_starve + D_DROP; D_DROP resyncs when it meets a new SOF.

    Part 1 (denied new frame): slot 3 is READY (held).  Stream SOF(6)+100 beats+
    SOF(7)+19200 beats+EOF.  Frame 6 is granted on slot 2 and ev_bad(6,2) frees
    it when SOF(7) arrives; frame 7 requests slot 3, alloc_ok=0 -> D_DROP
    discards all of frame 7 -> ev_starve(7,3), zero AXI bursts for frame 7 and
    slot 3 content untouched.
    Part 2 (D_DROP resync): slot 1 is READY (held).  Frame 5 (slot 1) is denied
    and enters D_DROP; instead of frame 5's EOF the stream presents SOF(8)
    (slot 0, FREE) + 19200 beats + EOF.  D_DROP pulses ev_starve with the old
    (5,1), D_SOF2ALLOC adopts seq 8/slot 0 and goes through D_ALLOC -> frame 8
    is granted, written and published normally.
    """
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} mid-frame SOF with denied alloc (ev_starve/D_DROP) + D_DROP resync on a new SOF")
    rng = random.Random(seed ^ 0xA006)
    env = DmaEnv(dut, seed=seed)
    await env.start()

    # ---- setup: good frame seq=3 -> slot 3 READY (held) ----
    beats3 = [rng.getrandbits(256) for _ in range(NBEATS)]
    await env.load(build_frame(3, beats3))
    await env.wait_event_count(1)
    ck("setup_good_seq3_slot3_READY", env.alloc.state == ["FREE", "FREE", "FREE", "READY"], f"{env.alloc.state}")
    ck("setup_good_2400_AW_19200_W", env.axi.n_aw == 2400 and env.axi.n_w == 19200)

    # ---- Part 1: frame 6 granted on slot 2, interrupted by SOF(7) whose slot 3 is READY -> alloc denied ----
    beatsA = [rng.getrandbits(256) for _ in range(100)]
    beatsB = [rng.getrandbits(256) for _ in range(NBEATS)]      # frame 7 data, must be dropped
    await env.load([mk_sof(6)] + beatsA + [mk_sof(7)] + beatsB + [mk_eof(307200, 480, 19200, 0)])
    await env.wait_event_count(3)       # good(3,3) setup, bad(6,2), starve(7,3)
    evs = env.alloc.events
    ck("deny_events_good_then_bad6_2_then_starve7_3",
       [e["kind"] for e in evs] == ["good", "bad", "starve"]
       and evs[1]["seq"] == 6 and evs[1]["slot"] == 2 and evs[2]["seq"] == 7 and evs[2]["slot"] == 3,
       f"{evs}")
    reqs = env.alloc.requests
    ck("deny_requests_3_3_granted_6_2_granted_7_3_denied",
       len(reqs) == 3 and reqs[0]["seq"] == 3 and reqs[0]["slot"] == 3 and reqs[0]["granted"] is True
       and reqs[1]["seq"] == 6 and reqs[1]["slot"] == 2 and reqs[1]["granted"] is True
       and reqs[2]["seq"] == 7 and reqs[2]["slot"] == 3 and reqs[2]["granted"] is False,
       f"requests={reqs}")
    ck("deny_frame6_ev_bad_carries_OLD_seq6_slot2", evs[1]["seq"] == 6 and evs[1]["slot"] == 2, f"{evs[1]}")
    ck("deny_only_13_bursts_for_frame6_no_bursts_for_denied_frame7",
       env.axi.n_aw == 2400 + 13 and env.axi.n_w == 19200 + 104 and env.axi.n_b == 2413,
       f"aw={env.axi.n_aw} w={env.axi.n_w} b={env.axi.n_b}")
    ck("deny_slot2_released_FREE_slot3_still_READY_no_leak",
       env.alloc.state == ["FREE", "FREE", "FREE", "READY"], f"{env.alloc.state}")
    check_slot_memory(ck, "deny_slot3_content_untouched_still_beats3", env.axi.mem, 3, beats3)
    baseA = (CAM_BASE + 2 * SLOT_STRIDE) >> 5
    ck("deny_slot2_partial_frame6_100_beats_golden_then_4_zero_pad",
       all(env.axi.mem.get(baseA + i) == beatsA[i] for i in range(100))
       and all(env.axi.mem.get(baseA + i) == 0 for i in range(100, 104)))
    ck("deny_frame_seq_slot_outputs_still_from_good_seq3",
       int(dut.frame_seq.value) == 3 and int(dut.slot.value) == 3)
    ck("deny_fifo_drained_after_D_DROP", len(env.fifo.q) == 0, f"q={len(env.fifo.q)}")

    # ---- Part 2: make slot 1 READY (held), then alloc-denied frame 5 followed by SOF(8) inside D_DROP ----
    beats1 = [rng.getrandbits(256) for _ in range(NBEATS)]
    await env.load(build_frame(1, beats1))
    await env.wait_event_count(4)
    ck("setup_good_seq1_slot1_READY", env.alloc.state == ["FREE", "READY", "FREE", "READY"], f"{env.alloc.state}")

    beats8 = [rng.getrandbits(256) for _ in range(NBEATS)]
    drop_beats = [rng.getrandbits(256) for _ in range(50)]
    stream = [mk_sof(5)] + drop_beats + [mk_sof(8)] + beats8 + [mk_eof(307200, 480, 19200, 0)]
    await env.load(stream)
    await env.wait_event_count(6)       # starve(5,1), good(8,0)
    evs = env.alloc.events
    ck("drop_resync_events_starve5_1_then_good8_0",
       evs[4]["kind"] == "starve" and evs[4]["seq"] == 5 and evs[4]["slot"] == 1
       and evs[5]["kind"] == "good" and evs[5]["seq"] == 8 and evs[5]["slot"] == 0,
       f"evs4={evs[4]} evs5={evs[5]}")
    reqs = env.alloc.requests
    ck("drop_resync_requests_5_1_denied_then_8_0_granted",
       len(reqs) == 6 and reqs[4]["seq"] == 5 and reqs[4]["slot"] == 1 and reqs[4]["granted"] is False
       and reqs[5]["seq"] == 8 and reqs[5]["slot"] == 0 and reqs[5]["granted"] is True,
       f"requests={reqs}")
    ck("drop_resync_new_frame_alloc_req_after_old_ev_starve", reqs[4]["ns"] < evs[4]["ns"] < reqs[5]["ns"],
       f"req_5={reqs[4]['ns']} ev_starve={evs[4]['ns']} req_8={reqs[5]['ns']}")
    ck("drop_resync_outputs_seq8_slot0", int(dut.frame_seq.value) == 8 and int(dut.slot.value) == 0)
    aw0 = 2400 + 13 + 2400
    ck("drop_resync_total_7213_AW_57704_W_7213_B",
       env.axi.n_aw == 7213 and env.axi.n_w == 57704 and env.axi.n_b == 7213,
       f"aw={env.axi.n_aw} w={env.axi.n_w} b={env.axi.n_b}")
    check_burst_addresses(ck, "drop_resync_frame8_burst_addresses_slot0", env.axi.bursts, aw0, 0)
    check_slot_memory(ck, "drop_resync_slot0_memory_bit_exact_beats8", env.axi.mem, 0, beats8)
    check_slot_memory(ck, "drop_resync_slot1_content_untouched_still_beats1", env.axi.mem, 1, beats1)
    ck("drop_resync_slot_states_slot0_READY_slot1_READY_slot3_READY_no_leak",
       env.alloc.state == ["READY", "READY", "FREE", "READY"], f"{env.alloc.state}")
    ck("drop_resync_fifo_drained", len(env.fifo.q) == 0, f"q={len(env.fifo.q)}")
    ck("final_counts_good3_bad1_starve2", env.alloc.counts == {"good": 3, "bad": 1, "starve": 2}, f"{env.alloc.counts}")
    check_bursts_well_formed(ck, "all_7213_bursts_well_formed_B_OKAY_no_slverr", env.axi)
    ck("no_axi_field_violations", len(env.axi.viol) == 0, f"{env.axi.viol[:3]}")
    ck("no_axi_protocol_errors", len(env.axi.protocol_errors) == 0, f"{env.axi.protocol_errors[:3]}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_bresp_error_sticky_and_backpressure(dut):
    """BRESP SLVERR on one burst: err=1 sticky, frame ev_bad not published; next good frame publishes; AXI stalls."""
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} BRESP SLVERR on burst 10 + AW/W backpressure, sticky err")
    rng = random.Random(seed ^ 0xA005)
    env = DmaEnv(dut, seed=seed)
    # deterministic backpressure: AWREADY low 2 of every 5 cycles, WREADY low 1 of every 3
    env.axi.awready_fn = lambda cyc: (cyc % 5) not in (0, 1)
    env.axi.wready_fn = lambda cyc, cnt: (cyc % 3) != 0
    env.axi.inject_bresp[10] = 0b10      # SLVERR on the 11th burst of the first frame
    await env.start()

    beatsE = [rng.getrandbits(256) for _ in range(NBEATS)]
    await env.load(build_frame(5, beatsE))     # seq 5 -> slot 1
    await env.wait_event_count(1)
    ev = env.alloc.events[-1]
    ck("bresp_err_ev_bad_seq5_slot1", ev["kind"] == "bad" and ev["seq"] == 5 and ev["slot"] == 1, f"{ev}")
    ck("bresp_err_err_output_1", int(dut.err.value) == 1)
    ck("bresp_err_not_published", env.alloc.counts["good"] == 0 and int(dut.frame_seq.value) == 0 and int(dut.slot.value) == 0)
    ck("bresp_err_frame_still_2400_AW_19200_W_2400_B",
       env.axi.n_aw == 2400 and env.axi.n_w == 19200 and env.axi.n_b == 2400 and env.axi.n_wlast == 2400)
    ck("bresp_err_only_burst10_slverr_others_okay",
       env.axi.n_bad_bresp == 1 and env.axi.bursts[10]["bresp"] == 0b10 and env.axi.bursts[10]["b_ok"] is False
       and all(b["b_ok"] is True for i, b in enumerate(env.axi.bursts) if i != 10),
       f"n_bad_bresp={env.axi.n_bad_bresp}")
    ck("bresp_err_slot1_released_FREE", env.alloc.state[1] == "FREE", f"{env.alloc.state}")
    check_slot_memory(ck, "bresp_err_slot1_data_was_written_but_unpublished", env.axi.mem, 1, beatsE)
    check_bursts_well_formed(ck, "bresp_err_bursts_fields_well_formed_except_slverr", env.axi, expect_bad_bresp=1)

    # next frame: err is sticky, but a clean frame still publishes
    beatsF = [rng.getrandbits(256) for _ in range(NBEATS)]
    aw0, w0 = env.axi.n_aw, env.axi.n_w
    await env.load(build_frame(6, beatsF))     # seq 6 -> slot 2
    await env.wait_event_count(2)
    ev = env.alloc.events[-1]
    ck("after_bresp_err_good_frame_publishes_seq6_slot2",
       ev["kind"] == "good" and ev["seq"] == 6 and ev["slot"] == 2
       and int(dut.frame_seq.value) == 6 and int(dut.slot.value) == 2, f"{ev}")
    ck("after_bresp_err_err_output_remains_1_sticky", int(dut.err.value) == 1)
    ck("after_bresp_err_2400_AW_19200_W_2400_B",
       env.axi.n_aw - aw0 == NBURSTS and env.axi.n_w - w0 == NBEATS and env.axi.n_b == 4800)
    check_burst_addresses(ck, "after_bresp_err_burst_addresses_slot2", env.axi.bursts, aw0, 2)
    check_slot_memory(ck, "after_bresp_err_slot2_memory_bit_exact", env.axi.mem, 2, beatsF)
    ck("after_bresp_err_slot2_READY", env.alloc.state[2] == "READY", f"{env.alloc.state}")
    ck("backpressure_was_actually_exercised",
       env.axi.aw_stall_cycles > 0 and env.axi.w_stall_cycles > 0,
       f"aw_stall={env.axi.aw_stall_cycles} w_stall={env.axi.w_stall_cycles}")
    ck("no_protocol_errors_payload_stable_under_backpressure",
       len(env.axi.protocol_errors) == 0, f"{env.axi.protocol_errors[:3]}")
    ck("no_axi_field_violations", len(env.axi.viol) == 0, f"{env.axi.viol[:3]}")
    check_bursts_well_formed(ck, "all_4800_bursts_well_formed_1_slverr", env.axi, expect_bad_bresp=1)
    ck("final_counts_good1_bad1_starve0", env.alloc.counts == {"good": 1, "bad": 1, "starve": 0}, f"{env.alloc.counts}")
    ck("alloc_requests_2_both_granted", len(env.alloc.requests) == 2 and all(r["granted"] for r in env.alloc.requests))
    log.info(f"backpressure: aw_stall_cycles={env.axi.aw_stall_cycles} w_stall_cycles={env.axi.w_stall_cycles}")
    write_meta()
    ck.finish()
