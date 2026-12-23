"""cocotb tests for ``soc_event_sync`` (P1-09).

RTL: hw/soc/rtl/soc_event_sync.sv (parameter N, default 1).
  * source domain: ``t <= t ^ src_pulse`` (one toggle per source pulse);
  * destination domain: three-flop synchroniser ``s1, s2, s3`` of ``t`` and
    ``dst_pulse = s2 ^ s3`` -> one destination-clock-wide pulse per toggle;
  * RTL contract: source pulses at least one source clock wide and at least
    two destination clocks apart.  The driver keeps consecutive pulses of the
    same lane >= ceil((2*Tdst + 2 ns)/Tsrc) source cycles apart (4 cycles =
    32 ns here, Tdst = 14 ns) and pulses are exactly one source cycle wide.
"""
from __future__ import annotations

import math
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from tb_util import check, get_seed, report_sim_ns

N = int(os.environ.get("P1_ES_N", "1"))
TAG = os.environ.get("P1_ES_TAG", f"event_n{N}")
SEED = get_seed()

SRC_NS = 8  # 125 MHz source clock
DST_NS = 14  # 14 ns destination clock (~71.43 MHz)
# Source cycles between two pulses of the same lane: at least two destination
# clocks apart (2*14 ns = 28 ns) plus 2 ns margin -> 4 * 8 ns = 32 ns.
MIN_GAP = int(math.ceil((2 * DST_NS + 2) / SRC_NS))

_BG = []


def start_clocks(dut):
    _BG.append(cocotb.start_soon(Clock(dut.clk_src, SRC_NS, unit="ns").start()))
    _BG.append(cocotb.start_soon(Clock(dut.clk_dst, DST_NS, unit="ns").start()))


async def reset_both(dut):
    """Assert both resets asynchronously, then release them asynchronously."""
    start_clocks(dut)
    dut.rst_src_n.value = 0
    dut.rst_dst_n.value = 0
    dut.src_pulse.value = 0
    await Timer(1, unit="ns")
    for _ in range(4):
        await RisingEdge(dut.clk_src)
    for _ in range(4):
        await RisingEdge(dut.clk_dst)
    # Release at a moment that is strictly between edges of both clocks:
    # dst falling edge + 1 ns (dst falls at 14+14k; src edges at multiples of
    # 4 ns; 15+14k is 1 or 3 mod 4, never 0).
    await FallingEdge(dut.clk_dst)
    await Timer(1, unit="ns")
    dut.rst_src_n.value = 1
    dut.rst_dst_n.value = 1
    for _ in range(4):
        await FallingEdge(dut.clk_dst)


async def send_traffic(dut, rng, targets, gap_lo=MIN_GAP, gap_hi=MIN_GAP, p_activate=1.0,
                       long_gap_prob=0.0, long_gap=(16, 48), flush_dst_cycles=12):
    """Drive N-lane source pulses and count N-lane destination pulses.

    ``targets[i]`` is the number of source pulses to send on lane i.  The
    returned dict contains ``sent``/``recvd``/``width_errors`` per lane plus
    ``pulse_at`` (destination cycle index of every pulse).
    """
    sent = [0] * N
    recvd = [0] * N
    width_errors = [0] * N
    pulse_at = [[] for _ in range(N)]
    stats = {"high_cycles": 0, "bit_high_cycles": 0, "monitor_cycles": 0}
    stop = False

    async def monitor():
        prev = 0
        cyc = 0
        while not stop:
            await FallingEdge(dut.clk_dst)
            cur = int(dut.dst_pulse.value)
            if cur:
                stats["high_cycles"] += 1
                stats["bit_high_cycles"] += bin(cur).count("1")
            for i in range(N):
                b = (cur >> i) & 1
                if b:
                    if (prev >> i) & 1:
                        width_errors[i] += 1
                    else:
                        recvd[i] += 1
                        pulse_at[i].append(cyc)
            prev = cur
            cyc += 1
            stats["monitor_cycles"] = cyc

    mon = cocotb.start_soon(monitor())
    await Timer(DST_NS * 2, unit="ns")

    next_ok = [0] * N
    cycle = 0
    while any(sent[i] < targets[i] for i in range(N)):
        await FallingEdge(dut.clk_src)
        vec = 0
        for i in range(N):
            if sent[i] < targets[i] and cycle >= next_ok[i]:
                if p_activate >= 1.0 or rng.random() < p_activate:
                    vec |= (1 << i)
                    if long_gap_prob and rng.random() < long_gap_prob:
                        gap = rng.randint(long_gap[0], long_gap[1])
                    else:
                        gap = rng.randint(gap_lo, gap_hi)
                    gap = max(gap, MIN_GAP)
                    next_ok[i] = cycle + gap
        dut.src_pulse.value = vec
        await RisingEdge(dut.clk_src)
        for i in range(N):
            if (vec >> i) & 1:
                sent[i] += 1
        cycle += 1
    await FallingEdge(dut.clk_src)
    dut.src_pulse.value = 0
    # Let the 3-flop synchroniser and the pulse stretch through the pipeline.
    await Timer(DST_NS * flush_dst_cycles, unit="ns")
    stop = True
    await mon
    return {"sent": sent, "recvd": recvd, "width_errors": width_errors,
            "pulse_at": pulse_at, "stats": stats}


@cocotb.test()
async def test_event_sync_back_to_back(dut):
    """Minimum-spacing (back-to-back) pulses on every lane, exact count."""
    rng = random.Random(SEED ^ 0xB2B ^ (N << 4))
    await reset_both(dut)
    idle_ok = True
    for _ in range(20):
        await FallingEdge(dut.clk_dst)
        if int(dut.dst_pulse.value) != 0:
            idle_ok = False
    check(f"{TAG}.idle_no_spurious_pulse", idle_ok, "dst_pulse asserted without source pulses")

    targets = [128] * N
    res = await send_traffic(dut, rng, targets, gap_lo=MIN_GAP, gap_hi=MIN_GAP, p_activate=1.0)
    check(f"{TAG}.back_to_back_source_count",
          res["sent"] == targets and all(s == 128 for s in res["sent"]),
          f"sent={res['sent']} targets={targets}")
    check(f"{TAG}.back_to_back_dst_count_exact_no_loss_no_dup",
          res["recvd"] == res["sent"] and all(r == 128 for r in res["recvd"]),
          f"sent={res['sent']} recvd={res['recvd']}")
    check(f"{TAG}.back_to_back_pulse_one_dst_cycle",
          all(w == 0 for w in res["width_errors"]),
          f"width_errors={res['width_errors']}")
    check(f"{TAG}.back_to_back_total_pulses",
          sum(res["recvd"]) == 128 * N and res["stats"]["bit_high_cycles"] == 128 * N
          and res["stats"]["high_cycles"] == 128,
          f"sum_recvd={sum(res['recvd'])} bit_high_cycles={res['stats']['bit_high_cycles']} "
          f"active_cycles={res['stats']['high_cycles']} expect={128 * N}")
    report_sim_ns()


@cocotb.test()
async def test_event_sync_random_gaps(dut):
    """Random inter-event gaps (including minimum gap bursts), exact per-lane count."""
    rng = random.Random(SEED ^ 0x6A95 ^ (N << 3))
    await reset_both(dut)
    targets = [400] * N
    res = await send_traffic(
        dut, rng, targets,
        gap_lo=MIN_GAP, gap_hi=MIN_GAP + 9, p_activate=0.4,
        long_gap_prob=0.05, long_gap=(16, 48),
    )
    check(f"{TAG}.random_gaps_source_count",
          res["sent"] == targets,
          f"sent={res['sent']} targets={targets}")
    check(f"{TAG}.random_gaps_dst_count_exact_no_loss_no_dup",
          res["recvd"] == res["sent"] and all(r == 400 for r in res["recvd"]),
          f"sent={res['sent']} recvd={res['recvd']}")
    check(f"{TAG}.random_gaps_pulse_one_dst_cycle",
          all(w == 0 for w in res["width_errors"]),
          f"width_errors={res['width_errors']}")
    check(f"{TAG}.random_gaps_total_pulses",
          sum(res["recvd"]) == 400 * N and res["stats"]["bit_high_cycles"] == 400 * N,
          f"sum_recvd={sum(res['recvd'])} bit_high_cycles={res['stats']['bit_high_cycles']} expect={400 * N}")
    report_sim_ns()


@cocotb.test()
async def test_event_sync_reset_and_resume(dut):
    """Async reset clears toggle + synchroniser (no phantom pulse); events resume."""
    rng = random.Random(SEED ^ 0x5E7 ^ (N << 2))
    await reset_both(dut)

    # Odd number of events per lane -> every toggle bit is 1 after the burst.
    r1 = await send_traffic(dut, rng, [25] * N, gap_lo=MIN_GAP, gap_hi=MIN_GAP + 3, p_activate=0.8)
    check(f"{TAG}.pre_reset_phase_count_exact",
          r1["sent"] == [25] * N and r1["recvd"] == [25] * N and all(w == 0 for w in r1["width_errors"]),
          f"sent={r1['sent']} recvd={r1['recvd']} width_errors={r1['width_errors']}")
    t_all_ones = (1 << N) - 1
    check(f"{TAG}.odd_events_toggle_state_all_ones",
          int(dut.t.value) == t_all_ones and int(dut.dst_pulse.value) == 0,
          f"t={int(dut.t.value):#x} expect={t_all_ones:#x} dst_pulse={int(dut.dst_pulse.value)}")

    # Asynchronous reset at a moment strictly between edges of both clocks:
    # dst falling edge + 1 ns.
    await FallingEdge(dut.clk_dst)
    await Timer(1, unit="ns")
    dut.rst_src_n.value = 0
    dut.rst_dst_n.value = 0
    await Timer(1, unit="ps")
    check(f"{TAG}.async_reset_clears_toggle_and_sync",
          int(dut.dst_pulse.value) == 0 and int(dut.t.value) == 0
          and int(dut.s1.value) == 0 and int(dut.s2.value) == 0 and int(dut.s3.value) == 0,
          f"dst_pulse={int(dut.dst_pulse.value)} t={int(dut.t.value)} "
          f"s1={int(dut.s1.value)} s2={int(dut.s2.value)} s3={int(dut.s3.value)}")
    hold_ok = True
    for _ in range(3):
        await RisingEdge(dut.clk_dst)
        await Timer(1, unit="ns")
        if int(dut.dst_pulse.value) != 0 or int(dut.t.value) != 0 or int(dut.s2.value) != 0:
            hold_ok = False
    check(f"{TAG}.reset_holds_zeros", hold_ok, "non-zero toggle/pulse observed while reset held")

    # Release resets between edges, then watch for phantom pulses.
    await FallingEdge(dut.clk_dst)
    await Timer(1, unit="ns")
    dut.rst_src_n.value = 1
    dut.rst_dst_n.value = 1
    phantom = 0
    for _ in range(20):
        await FallingEdge(dut.clk_dst)
        if int(dut.dst_pulse.value) != 0:
            phantom += 1
    check(f"{TAG}.no_phantom_pulse_after_reset", phantom == 0, f"phantom_cycles={phantom}")

    r2 = await send_traffic(dut, rng, [24] * N, gap_lo=MIN_GAP, gap_hi=MIN_GAP + 5, p_activate=0.6)
    check(f"{TAG}.post_reset_events_count_exact_no_loss_no_dup",
          r2["sent"] == [24] * N and r2["recvd"] == [24] * N and all(w == 0 for w in r2["width_errors"]),
          f"sent={r2['sent']} recvd={r2['recvd']} width_errors={r2['width_errors']}")
    report_sim_ns()
