"""P1-05 cocotb tests for soc_pseudo_writer.

Full-frame test (307200 pixels): random/structured masks (even/odd rows differ,
crafted high-bit R-mask rows for the old mr_win[670:0] truncation bug), 307200
64-bit result words, AXI read/write slave memory in Python, bit-exact golden
compare of all 19200 PSEUDO memory words and the complete AXI burst pattern.
Error-injection tests: RRESP SLVERR, RLAST=0, BRESP SLVERR, read error mid-row.
"""
import os
import random
import time

import sys
from pathlib import Path as _P
sys.path.insert(0, str(_P(__file__).resolve().parent.parent / "lib"))

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge
from cocotb.utils import get_sim_time

from pseudo_common import (AXI_ID, CORR_L_BASE, CORR_R_BASE, HEIGHT, JET32,
                           MASK_BASE_L, MASK_BASE_R, MASK_OFFSET, MASK_WORDS,
                           PIXELS, PseudoAxiSlave, WIDTH, disp_to_d,
                           expected_read_addrs, expected_write_addrs,
                           mask_words_from_bytes)

CLK_NS = 8
PSEUDO_BASE = 0x00B24000     # non-default 1024-aligned slot base (sequencer-chosen)
MAX_FRAME_CYCLES = 1400000


def log_check(dut, errors, name, cond, detail=""):
    status = "PASS" if cond else "FAIL"
    msg = "CHECK %s %s" % (name, status)
    if detail:
        msg += " " + str(detail)
    dut._log.info("%s", msg)
    if not cond:
        errors.append("%s: %s" % (name, detail))


def init_inputs(dut, pseudo_base=PSEUDO_BASE):
    dut.rst_n.value = 0
    dut.start.value = 0
    dut.pseudo_base.value = pseudo_base
    dut.r_valid.value = 0
    dut.r_data.value = 0
    # slave-driven AXI inputs
    dut.m_axi_arready.value = 0
    dut.m_axi_rdata.value = 0
    dut.m_axi_rid.value = 0
    dut.m_axi_rresp.value = 0
    dut.m_axi_rlast.value = 0
    dut.m_axi_rvalid.value = 0
    dut.m_axi_awready.value = 0
    dut.m_axi_wready.value = 0
    dut.m_axi_bid.value = 0
    dut.m_axi_bresp.value = 0
    dut.m_axi_bvalid.value = 0


async def reset_dut(dut, pseudo_base=PSEUDO_BASE):
    init_inputs(dut, pseudo_base)
    for _ in range(4):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)


async def run_writer(dut, words, slave, max_cycles, pseudo_base=PSEUDO_BASE):
    """Run one pseudo_writer frame from a falling edge; poll done/err."""
    total = len(words)
    pin = 0
    prev_pop = 0
    pop_count = 0
    cycles = 0
    first = True
    busy_seen = False
    dut.r_valid.value = 1
    dut.r_data.value = words[0]
    while cycles < max_cycles:
        if first:
            dut.start.value = 1
            first = False
        elif cycles == 1:
            dut.start.value = 0
        # advance the result stream after the word consumed at the last edge
        if prev_pop:
            if pin < total - 1:
                pin += 1
            dut.r_data.value = words[pin]
        pop_now = int(dut.r_pop.value)
        prev_pop = pop_now
        pop_count += pop_now
        slave.tick(dut)
        if cycles == 30:
            busy_seen = (int(dut.busy.value) == 1)
        await FallingEdge(dut.clk)
        cycles += 1
        if int(dut.done.value) == 1 or int(dut.err.value) == 1:
            break
    return {"cycles": cycles, "pin": pin, "pops": pop_count, "busy_seen": busy_seen}


async def quiet_ticks(dut, slave, n=32):
    for _ in range(n):
        slave.tick(dut)
        await FallingEdge(dut.clk)


# ---------------------------------------------------------------------------
# Stimulus builders
# ---------------------------------------------------------------------------
SPECIAL_A = (0, 1, 2, 3)        # d=1 for x in 610..638, else d=0 -> x-d 609..637, 639
SPECIAL_B = (476, 477)          # d=1 for x>=610 -> x-d covers 609..638


def build_masks(rng):
    lm = bytearray()
    rm = bytearray()
    for y in range(HEIGHT):
        if y in SPECIAL_A or y in SPECIAL_B:
            lb = bytearray(b"\xff" * 80)
            rb = bytearray(rng.randbytes(80))
            for x in range(609, 640):
                rb[x >> 3] |= (1 << (x & 7))
        else:
            lb = bytearray(rng.randbytes(80))
            rb = bytearray(rng.randbytes(80))
            if y & 1:
                # odd rows deliberately different from even rows
                for i in range(80):
                    lb[i] ^= 0x5A
                    rb[i] ^= 0xA5
        lm += lb
        rm += rb
    return bytes(lm), bytes(rm)


def build_words(rng):
    """307200 64-bit result words (raster order).

    * even non-special rows: structured d=(x+y)%32, disp=d*16, filled=(x*3+y)%11!=0
    * SPECIAL rows: crafted d for the x-d in [609..639] mr_win regression
    * odd rows: randomised d / rounding offset / saturation (disp=0xFFFF) /
      boundary (487,488) / filled, with junk in the ignored bits.
    """
    words = []
    for y in range(HEIGHT):
        for x in range(WIDTH):
            if y in SPECIAL_A:
                d = 1 if 610 <= x <= 638 else 0
                disp, filled = d * 16, 1
            elif y in SPECIAL_B:
                d = 1 if x >= 610 else 0
                disp, filled = d * 16, 1
            elif (y & 1) == 0:
                d = (x + y) % 32
                disp = d * 16
                filled = 1 if ((x * 3 + y) % 11) != 0 else 0
            else:
                r = rng.random()
                if r < 0.08:
                    disp = 0xFFFF
                elif r < 0.16:
                    disp = 487 if rng.random() < 0.5 else 488
                else:
                    d0 = rng.randrange(32)
                    disp = d0 * 16 + rng.randrange(16)
                filled = 1 if rng.random() < 0.8 else 0
            word = ((disp & 0xFFFF) << 48) | (filled << 41) | \
                   (rng.getrandbits(6) << 42) | rng.getrandbits(41)
            words.append(word)
    return words


def verify_frame(dut, errors, slave, words, lm, rm, pseudo_base, tag="frame"):
    """Bit-exact compare of all 307200 pixels via 19200 256-bit memory words."""
    wbase = pseudo_base >> 5
    bad = 0
    first_bad = []
    valid_px = 0
    zero_px = 0
    d_seen = set()
    hi_hits = set()
    hi_candidates = 0
    sat_hits = 0
    for y in range(HEIGHT):
        lmr = int.from_bytes(lm[y * 80:(y + 1) * 80], "little")
        rmr = int.from_bytes(rm[y * 80:(y + 1) * 80], "little")
        for beat in range(40):
            exp_word = 0
            for k in range(16):
                x = beat * 16 + k
                w = words[y * WIDTH + x]
                disp = (w >> 48) & 0xFFFF
                filled = (w >> 41) & 1
                d = disp_to_d(disp)
                col = 0
                if filled and ((lmr >> x) & 1) and x >= d:
                    idx = x - d
                    if idx < WIDTH and ((rmr >> idx) & 1):
                        col = JET32[d]
                        valid_px += 1
                        d_seen.add(d)
                        if disp > 0x1F0:
                            sat_hits += 1
                        if 609 <= idx <= 639:
                            hi_candidates += 1
                            hi_hits.add(idx)
                    else:
                        zero_px += 1
                else:
                    zero_px += 1
                exp_word |= col << (16 * k)
            got = slave.writes.get(wbase + y * 40 + beat)
            if got != exp_word:
                bad += 1
                if len(first_bad) < 8:
                    first_bad.append((y, beat, None if got is None else hex(got), hex(exp_word)))
    extra = len(set(slave.written_words) - set(range(wbase, wbase + 19200)))
    log_check(dut, errors, "%s_pixel_exact" % tag,
              bad == 0 and extra == 0 and len(slave.written_words) == 19200,
              "bad_words=%d written=%d extra=%d first_bad=%s" %
              (bad, len(slave.written_words), extra, first_bad))
    log_check(dut, errors, "%s_pixel_valid_and_zero_mix" % tag, valid_px > 0 and zero_px > 0,
              "valid_px=%d zero_px=%d" % (valid_px, zero_px))
    log_check(dut, errors, "%s_jet32_all_d_covered" % tag, len(d_seen) == 32,
              "distinct_d=%d" % len(d_seen))
    log_check(dut, errors, "%s_mr_win_high_d_indices" % tag,
              len(hi_hits) == 31 and hi_candidates > 0,
              "hit_indices=%d/31 candidates=%d missing=%s" %
              (len(hi_hits), hi_candidates, sorted(set(range(609, 640)) - hi_hits)))
    log_check(dut, errors, "%s_d_saturation_covered" % tag, sat_hits > 0, "hits=%d" % sat_hits)
    return valid_px


def verify_axi(dut, errors, slave, pseudo_base, tag="frame"):
    reads = slave.reads
    exp_r = expected_read_addrs()
    bad_r = sum(1 for i, r in enumerate(reads) if i >= len(exp_r) or r["addr"] != exp_r[i])
    bad_rf = sum(1 for r in reads if not (r["len"] == 0 and r["size"] == 5 and r["burst"] == 1 and r["id"] == AXI_ID))
    log_check(dut, errors, "%s_ar_count_2880" % tag, len(reads) == 2880, "got=%d" % len(reads))
    log_check(dut, errors, "%s_ar_addr_seq" % tag, bad_r == 0,
              "bad=%d first_bad=%s" % (bad_r, next(((i, r["addr"], exp_r[i]) for i, r in enumerate(reads)
                                                    if i < len(exp_r) and r["addr"] != exp_r[i]), None)))
    log_check(dut, errors, "%s_ar_format" % tag, bad_rf == 0, "bad=%d" % bad_rf)

    bursts = slave.bursts
    exp_w = expected_write_addrs(pseudo_base)
    bad_w = sum(1 for i, b in enumerate(bursts) if i >= len(exp_w) or b["addr"] != exp_w[i])
    bad_wf = sum(1 for b in bursts if not (b["len"] == 7 and b["size"] == 5 and b["burst"] == 1 and b["id"] == AXI_ID))
    log_check(dut, errors, "%s_aw_count_2400" % tag, len(bursts) == 2400, "got=%d" % len(bursts))
    log_check(dut, errors, "%s_aw_addr_seq" % tag, bad_w == 0,
              "bad=%d first_bad=%s" % (bad_w, next(((i, b["addr"], exp_w[i]) for i, b in enumerate(bursts)
                                                    if i < len(exp_w) and b["addr"] != exp_w[i]), None)))
    log_check(dut, errors, "%s_aw_format" % tag, bad_wf == 0, "bad=%d" % bad_wf)
    log_check(dut, errors, "%s_wbeat_count_19200" % tag, slave.wbeats == 19200, "got=%d" % slave.wbeats)
    log_check(dut, errors, "%s_wstrb_all" % tag, sum(b["wstrb_bad"] for b in bursts) == 0,
              "bad=%d" % sum(b["wstrb_bad"] for b in bursts))
    log_check(dut, errors, "%s_wlast_pattern" % tag, sum(b["wlast_bad"] for b in bursts) == 0,
              "bad=%d" % sum(b["wlast_bad"] for b in bursts))
    bad_4k = sum(1 for b in bursts if (b["addr"] >> 12) != ((b["addr"] + 255) >> 12))
    log_check(dut, errors, "%s_aw_4k_boundary" % tag, bad_4k == 0, "bad=%d" % bad_4k)


# ===========================================================================
# Full frame: 307200 result words -> 19200 PSEUDO memory words bit-exact
# ===========================================================================
@cocotb.test()
async def test_full_frame_bit_exact(dut):
    seed = int(os.environ.get("SEED", "20261222"))
    rng = random.Random(seed ^ 0x50534555)
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    await reset_dut(dut)
    errors = []
    t0 = time.time()
    lm, rm = build_masks(rng)
    words = build_words(rng)
    mask_words = mask_words_from_bytes(lm, rm)
    dut._log.info("stimulus built in %.1fs; mask_words=%d", time.time() - t0, len(mask_words))
    slave = PseudoAxiSlave(mask_words)
    t1 = time.time()
    res = await run_writer(dut, words, slave, MAX_FRAME_CYCLES)
    dt = time.time() - t1
    dut._log.info("full frame: cycles=%d pops=%d pin=%d (%.1fs)", res["cycles"], res["pops"], res["pin"], dt)
    log_check(dut, errors, "done_pulse_seen",
              int(dut.done.value) == 1 and int(dut.err.value) == 0 and res["cycles"] < MAX_FRAME_CYCLES,
              "cycles=%d done=%d err=%d" % (res["cycles"], int(dut.done.value), int(dut.err.value)))
    log_check(dut, errors, "busy_seen_during_run", res["busy_seen"])
    log_check(dut, errors, "busy_low_after_done", int(dut.busy.value) == 0)
    log_check(dut, errors, "r_pop_count_307200", res["pops"] == PIXELS and res["pin"] == PIXELS - 1,
              "pops=%d pin=%d" % (res["pops"], res["pin"]))
    await quiet_ticks(dut, slave, 16)
    log_check(dut, errors, "done_returns_low", int(dut.done.value) == 0, "")
    log_check(dut, errors, "no_activity_after_done",
              len(slave.bursts) == 2400 and len(slave.reads) == 2880 and slave.wbeats == 19200,
              "bursts=%d reads=%d wbeats=%d" % (len(slave.bursts), len(slave.reads), slave.wbeats))
    verify_axi(dut, errors, slave, PSEUDO_BASE)
    verify_frame(dut, errors, slave, words, lm, rm, PSEUDO_BASE)
    # cross-check the local golden against the shared cocotb/lib (A1) if present
    try:
        from jet32 import JET32 as LIB_JET32, disparity_index as lib_disp
        lib_ok = (tuple(JET32) == tuple(LIB_JET32) and
                  all(lib_disp(d) == disp_to_d(d) for d in list(range(0, 600, 1)) + [0xFFFF, 0x01E8, 0x01E7]))
        log_check(dut, errors, "golden_consistent_with_cocotb_lib_jet32", lib_ok,
                  "table=%d entries, disparity_index checked" % len(LIB_JET32))
    except ImportError as exc:  # shared lib optional; local golden remains authoritative
        dut._log.warning("cocotb/lib jet32 not importable (%r); local golden used", exc)
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# Error injection
# ===========================================================================
@cocotb.test()
async def test_axi_error_injection(dut):
    """RRESP!=OKAY, RLAST=0, BRESP!=OKAY -> err=1, busy=0, stop; done not set."""
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    errors = []
    zeros_lm = bytes(WIDTH * HEIGHT // 8)
    mask_words = {}
    words = [0] * PIXELS
    wbase = PSEUDO_BASE >> 5

    # (a) read response SLVERR on read #2 (row 0, mi=2): stops before any write
    await reset_dut(dut)
    slave = PseudoAxiSlave(mask_words, inject_read=lambda i: {"rresp": 2, "rlast": 1} if i == 2 else None)
    res = await run_writer(dut, words, slave, 20000)
    await quiet_ticks(dut, slave, 32)
    ok = (int(dut.err.value) == 1 and int(dut.busy.value) == 0 and int(dut.done.value) == 0 and
          len(slave.reads) == 3 and len(slave.bursts) == 0 and slave.wbeats == 0 and
          slave.reads[2]["rresp"] == 2)
    log_check(dut, errors, "rresp_slverr", ok,
              "cycles=%d err=%d busy=%d done=%d reads=%d bursts=%d wbeats=%d" %
              (res["cycles"], int(dut.err.value), int(dut.busy.value), int(dut.done.value),
               len(slave.reads), len(slave.bursts), slave.wbeats))

    # (b) RLAST=0 on read #0 with OKAY response: rd_err via !rlast
    await reset_dut(dut)
    slave = PseudoAxiSlave(mask_words, inject_read=lambda i: {"rresp": 0, "rlast": 0} if i == 0 else None)
    res = await run_writer(dut, words, slave, 20000)
    await quiet_ticks(dut, slave, 32)
    ok = (int(dut.err.value) == 1 and int(dut.busy.value) == 0 and int(dut.done.value) == 0 and
          len(slave.reads) == 1 and len(slave.bursts) == 0 and slave.reads[0]["rlast"] == 0)
    log_check(dut, errors, "rlast_low", ok,
              "cycles=%d err=%d busy=%d done=%d reads=%d bursts=%d" %
              (res["cycles"], int(dut.err.value), int(dut.busy.value), int(dut.done.value),
               len(slave.reads), len(slave.bursts)))

    # (c) BRESP=SLVERR on write burst #1 (row 0, second of 5 bursts): stops after it
    await reset_dut(dut)
    slave = PseudoAxiSlave(mask_words, inject_bresp=lambda i, rec: 2 if i == 1 else 0)
    res = await run_writer(dut, words, slave, 40000)
    await quiet_ticks(dut, slave, 32)
    ok = (int(dut.err.value) == 1 and int(dut.busy.value) == 0 and int(dut.done.value) == 0 and
          len(slave.bursts) == 2 and slave.wbeats == 16 and len(slave.reads) == 6 and
          slave.bursts[1]["bresp"] == 2 and len(slave.written_words) == 16)
    log_check(dut, errors, "bresp_slverr", ok,
              "cycles=%d err=%d busy=%d done=%d bursts=%d wbeats=%d reads=%d bresp=%s" %
              (res["cycles"], int(dut.err.value), int(dut.busy.value), int(dut.done.value),
               len(slave.bursts), slave.wbeats, len(slave.reads), slave.bursts[-1]["bresp"]))

    # (d) read error mid-row 1 (read #10 = row1 mi=4): row 0's 5 bursts already written
    await reset_dut(dut)
    slave = PseudoAxiSlave(mask_words, inject_read=lambda i: {"rresp": 3, "rlast": 1} if i == 10 else None)
    res = await run_writer(dut, words, slave, 40000)
    await quiet_ticks(dut, slave, 32)
    ok = (int(dut.err.value) == 1 and int(dut.busy.value) == 0 and int(dut.done.value) == 0 and
          len(slave.reads) == 11 and len(slave.bursts) == 5 and slave.wbeats == 40 and
          slave.reads[10]["rresp"] == 3)
    log_check(dut, errors, "rresp_decerr_midrow", ok,
              "cycles=%d err=%d busy=%d done=%d reads=%d bursts=%d wbeats=%d" %
              (res["cycles"], int(dut.err.value), int(dut.busy.value), int(dut.done.value),
               len(slave.reads), len(slave.bursts), slave.wbeats))

    # (e) reset after an error clears err / busy and state returns idle
    await reset_dut(dut)
    log_check(dut, errors, "reset_clears_err",
              int(dut.err.value) == 0 and int(dut.busy.value) == 0 and int(dut.done.value) == 0, "")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)
