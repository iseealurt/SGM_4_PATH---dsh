"""cocotb tests for ``soc_reset_sync`` (P1-09).

RTL: hw/soc/rtl/soc_reset_sync.sv
    always_ff @(posedge clk or negedge arst_n)
        if (!arst_n) sync <= 2'b00; else sync <= {sync[0], 1'b1};
    assign rst_n = sync[1];

There is no parameter in this RTL: the synchroniser is a fixed two-flop chain.
The checks below therefore verify the actual two-stage behaviour:
  * assertion: ``arst_n`` falling low clears ``rst_n`` asynchronously (no clock
    edge needed);
  * de-assertion: ``rst_n`` rises exactly on the 2nd rising clk edge after
    ``arst_n`` went high, never asynchronously and never on another edge;
  * while reset is held, the output stays low;
  * a monitor over every ``rst_n`` value change proves there are no glitches:
    every 1 transition coincides with a rising clk edge and every 0 transition
    coincides with a falling ``arst_n``, and the sequence matches a golden model
    (2nd rising edge strictly after each release) over 25 release events with
    randomised hold lengths and release phases.
"""
from __future__ import annotations

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer, ValueChange
from cocotb.utils import get_sim_time

from tb_util import check, get_seed, report_sim_ns

TAG = "reset_sync"
SEED = get_seed()
CLK_NS = 10  # 100 MHz

_BG = []


def now_ps() -> int:
    return int(round(get_sim_time(unit="ps")))


async def watch_rst(dut, changes):
    prev = int(dut.rst_n.value)
    while True:
        await ValueChange(dut.rst_n)
        try:
            v = int(dut.rst_n.value)
        except ValueError:
            continue
        if v != prev:
            changes.append((now_ps(), v))
            prev = v


async def watch_clk(dut, rises):
    while True:
        await RisingEdge(dut.clk)
        rises.append(now_ps())


@cocotb.test()
async def test_reset_sync_async_assert_sync_release(dut):
    rng = random.Random(SEED ^ 0x5E5E7)
    dut.arst_n.value = 0
    _BG.append(cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start()))
    await Timer(1, unit="ns")
    check(f"{TAG}.initial_reset_output_low", int(dut.rst_n.value) == 0 and int(dut.sync.value) == 0,
          f"rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value)}")

    changes = []
    clk_rises = []
    arst_falls = []
    releases = []
    _BG.append(cocotb.start_soon(watch_rst(dut, changes)))
    _BG.append(cocotb.start_soon(watch_clk(dut, clk_rises)))

    # --- deterministic release in the middle of the low phase: rst_n must
    #     stay low at release and after edge #1, and rise exactly at edge #2 --
    await FallingEdge(dut.clk)  # t = 10 ns; next rising edges at 15 ns, 25 ns
    rel0 = now_ps()
    dut.arst_n.value = 1
    releases.append(rel0)
    await Timer(1, unit="ns")
    check(f"{TAG}.release_between_edges_keeps_reset",
          int(dut.rst_n.value) == 0, f"rst_n={int(dut.rst_n.value)} mid-cycle after release")
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    check(f"{TAG}.first_clk_edge_after_release_stays_reset",
          int(dut.rst_n.value) == 0 and int(dut.sync.value) == 0b01,
          f"rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value):02b}")
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")
    check(f"{TAG}.second_clk_edge_after_release_releases",
          int(dut.rst_n.value) == 1 and int(dut.sync.value) == 0b11,
          f"rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value):02b}")

    # --- asynchronous assertion between edges: output must drop immediately
    await RisingEdge(dut.clk)
    await Timer(2, unit="ns")
    ta = now_ps()
    dut.arst_n.value = 0
    arst_falls.append(ta)
    await Timer(1, unit="ps")
    check(f"{TAG}.async_assert_immediate",
          int(dut.rst_n.value) == 0 and int(dut.sync.value) == 0,
          f"rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value):02b} 1 ps after arst_n fell")
    held_ok = True
    for _ in range(3):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        if int(dut.rst_n.value) != 0 or int(dut.sync.value) != 0:
            held_ok = False
    check(f"{TAG}.held_reset_output_stays_low", held_ok,
          f"rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value):02b} while arst_n=0")

    # --- randomised hold lengths / release phases / assertion phases ---------
    loop_fail = ""
    for it in range(24):
        # release in the low phase at a random offset after the falling edge
        await FallingEdge(dut.clk)
        await Timer(rng.randint(500, 4000), unit="ps")
        rel = now_ps()
        dut.arst_n.value = 1
        releases.append(rel)
        await Timer(1, unit="ps")
        if int(dut.rst_n.value) != 0:
            loop_fail = f"it{it}: rst_n rose immediately on arst_n release"
        await RisingEdge(dut.clk)
        await Timer(1, unit="ps")
        if int(dut.rst_n.value) != 0 or int(dut.sync.value) != 0b01:
            loop_fail = f"it{it}: after 1st edge rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value):02b}"
        await RisingEdge(dut.clk)
        await Timer(1, unit="ps")
        if int(dut.rst_n.value) != 1 or int(dut.sync.value) != 0b11:
            loop_fail = f"it{it}: after 2nd edge rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value):02b}"
        for _ in range(rng.randint(0, 2)):
            await RisingEdge(dut.clk)
            await Timer(200, unit="ps")
            if int(dut.rst_n.value) != 1:
                loop_fail = f"it{it}: rst_n dropped while arst_n high"
        # assert asynchronously in the high phase at a random offset
        await RisingEdge(dut.clk)
        await Timer(rng.randint(300, 3800), unit="ps")
        ta = now_ps()
        dut.arst_n.value = 0
        arst_falls.append(ta)
        await Timer(1, unit="ps")
        if int(dut.rst_n.value) != 0 or int(dut.sync.value) != 0:
            loop_fail = f"it{it}: not cleared immediately (rst_n={int(dut.rst_n.value)} sync={int(dut.sync.value):02b})"
        for _ in range(rng.randint(1, 4)):
            await RisingEdge(dut.clk)
            await Timer(200, unit="ps")
            if int(dut.rst_n.value) != 0 or int(dut.sync.value) != 0:
                loop_fail = f"it{it}: reset not held while arst_n=0"
    check(f"{TAG}.randomized_phase_sweep_direct_checks", loop_fail == "", loop_fail)

    # let the watcher task observe the last values before inspecting its lists
    await Timer(1, unit="ns")
    rises = [t for (t, v) in changes if v == 1]
    falls = [t for (t, v) in changes if v == 0]
    exp_rises = []
    for rt in releases:
        later = [e for e in clk_rises if e > rt]
        exp_rises.append(later[1] if len(later) >= 2 else -1)
    exp_falls = sorted(arst_falls)

    check(f"{TAG}.assert_transitions_match_arst_fall_times",
          falls == exp_falls and len(falls) == len(arst_falls),
          f"falls={falls[:4]}..({len(falls)}) exp={exp_falls[:4]}..({len(exp_falls)})")
    check(f"{TAG}.every_rise_on_clk_edge_no_glitch",
          all(r in set(clk_rises) for r in rises) and len(rises) == len(releases),
          f"n_rises={len(rises)} n_releases={len(releases)} "
          f"off_edge={[r for r in rises if r not in set(clk_rises)][:4]}")
    check(f"{TAG}.deassert_on_second_clk_edge_golden_model",
          rises == exp_rises,
          f"rises={rises[:6]}.. exp={exp_rises[:6]}.. (n={len(rises)}/{len(exp_rises)})")
    check(f"{TAG}.change_times_only_at_async_assert_or_posedge",
          len(changes) == 2 * len(releases) and len(releases) == 25,
          f"n_changes={len(changes)} releases={len(releases)}")
    report_sim_ns()
