"""cocotb tests for ``soc_ms_tick`` (P1-09).

RTL: hw/soc/rtl/soc_ms_tick.sv (parameter CLK_HZ = 125_000_000).
    DIV = CLK_HZ / 1000; DIV_LAST = DIV - 1;
    20-bit counter ``cnt`` counts 0..DIV_LAST; when cnt == DIV_LAST:
        cnt <= 0; tick <= 1; timestamp_ms <= timestamp_ms + 1;
    otherwise cnt <= cnt + 1 and tick <= 0.
So ``tick`` is high for exactly one clk cycle every DIV cycles (= 1 ms when
CLK_HZ matches the actual clock), and ``timestamp_ms`` is a free-running 32-bit
ms counter that increments at every tick.

Suites: CLK_HZ=125_000_000 (RTL default, real 8 ns clock -> 125,000 cycles per
1 ms) and CLK_HZ=1_000_000 (1,000 cycles per 1 ms with a 1000 ns clock), to
verify the parameterisation.  ``tick`` timing/width is measured via signal
edges and get_sim_time(), so idle cycles do not need a per-cycle Python loop.
"""
from __future__ import annotations

import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer
from cocotb.utils import get_sim_time

from tb_util import check, get_seed, report_sim_ns

CLK_HZ = int(os.environ.get("P1_TICK_CLK_HZ", "125000000"))
TAG = os.environ.get("P1_TICK_TAG", f"tick_hz{CLK_HZ}")
SEED = get_seed()
DIV = CLK_HZ // 1000
CLK_NS = 1_000_000_000 / CLK_HZ  # float ns; 8 ns @125MHz, 1000 ns @1MHz
PERIOD_PS = int(round(CLK_NS * 1000))
MS_PS = 1_000_000_000

_BG = []


def now_ps() -> int:
    return int(round(get_sim_time(unit="ps")))


async def start_with_reset(dut, label):
    """Start the clock, hold rst_n low, verify reset values."""
    _BG.append(cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start()))
    dut.rst_n.value = 0
    await Timer(1, unit="ns")
    check(f"{TAG}.{label}.reset_clears_outputs",
          int(dut.tick.value) == 0 and int(dut.timestamp_ms.value) == 0 and int(dut.cnt.value) == 0,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)} cnt={int(dut.cnt.value)}")
    hold_ok = True
    for _ in range(3):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        if int(dut.tick.value) != 0 or int(dut.timestamp_ms.value) != 0 or int(dut.cnt.value) != 0:
            hold_ok = False
    check(f"{TAG}.{label}.reset_holds_outputs_zero", hold_ok,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)} cnt={int(dut.cnt.value)}")


@cocotb.test()
async def test_ms_tick_period_width_timestamp(dut):
    """1 ms period (DIV clk cycles), 1-cycle tick width, timestamp increments."""
    label = "period"
    await start_with_reset(dut, label)

    await FallingEdge(dut.clk)
    t_rel = now_ps()
    dut.rst_n.value = 1
    await Timer(1, unit="ns")
    check(f"{TAG}.{label}.tick_low_timestamp_zero_right_after_release",
          int(dut.tick.value) == 0 and int(dut.timestamp_ms.value) == 0,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)}")

    # Half way to the first tick: still no tick and timestamp_ms still 0.
    await Timer(PERIOD_PS * (DIV // 2), unit="ps")
    mid_cnt_ok = (int(dut.cnt.value) == DIV // 2) if DIV % 2 == 0 else True
    check(f"{TAG}.{label}.no_early_tick_at_half_period",
          int(dut.tick.value) == 0 and int(dut.timestamp_ms.value) == 0 and mid_cnt_ok,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)} cnt={int(dut.cnt.value)} "
          f"expect_cnt={DIV // 2}")

    exp_first = t_rel + PERIOD_PS // 2 + (DIV - 1) * PERIOD_PS
    await RisingEdge(dut.tick)
    t1 = now_ps()
    await Timer(1, unit="ps")
    check(f"{TAG}.{label}.first_tick_at_exactly_DIV_clk_cycles",
          t1 == exp_first, f"t1={t1}ps expected={exp_first}ps delta={t1 - exp_first}ps")
    check(f"{TAG}.{label}.timestamp_is_1_at_first_tick",
          int(dut.timestamp_ms.value) == 1 and int(dut.tick.value) == 1,
          f"ts={int(dut.timestamp_ms.value)} tick={int(dut.tick.value)}")

    await FallingEdge(dut.tick)
    tf1 = now_ps()
    check(f"{TAG}.{label}.tick_width_one_clk_period",
          tf1 - t1 == PERIOD_PS and int(dut.timestamp_ms.value) == 1 and int(dut.tick.value) == 0,
          f"high_ps={tf1 - t1} clk_ps={PERIOD_PS} ts={int(dut.timestamp_ms.value)} tick={int(dut.tick.value)}")

    await RisingEdge(dut.tick)
    t2 = now_ps()
    await Timer(1, unit="ps")
    check(f"{TAG}.{label}.tick_period_1ms_exact",
          t2 - t1 == MS_PS, f"period_ps={t2 - t1} expected={MS_PS}")
    check(f"{TAG}.{label}.tick_period_DIV_clk_cycles",
          t2 - t1 == DIV * PERIOD_PS and t2 == exp_first + DIV * PERIOD_PS,
          f"period_ps={t2 - t1} DIV*T={DIV * PERIOD_PS} t2={t2} exp={exp_first + DIV * PERIOD_PS}")
    check(f"{TAG}.{label}.timestamp_increments_to_2",
          int(dut.timestamp_ms.value) == 2 and int(dut.tick.value) == 1,
          f"ts={int(dut.timestamp_ms.value)} tick={int(dut.tick.value)}")
    await FallingEdge(dut.tick)
    tf2 = now_ps()
    check(f"{TAG}.{label}.second_tick_width_one_clk",
          tf2 - t2 == PERIOD_PS and int(dut.timestamp_ms.value) == 2,
          f"high_ps={tf2 - t2} clk_ps={PERIOD_PS} ts={int(dut.timestamp_ms.value)}")
    check(f"{TAG}.{label}.timestamp_width_32b", len(dut.timestamp_ms) == 32,
          f"len={len(dut.timestamp_ms)}")
    report_sim_ns()


@cocotb.test()
async def test_ms_tick_timestamp_rollover(dut):
    """32-bit timestamp_ms wraps 0xFFFFFFFF -> 0 on the next tick (white-box near-wrap)."""
    label = "rollover"
    await start_with_reset(dut, label)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    # Deposit a near-wrap state so the wrap is reached in 3 clocks instead of
    # 2**32 ms; tick/timestamp arithmetic itself is untouched RTL.
    dut.cnt.value = DIV - 3
    dut.timestamp_ms.value = 0xFFFFFFFF
    await Timer(1, unit="ps")
    check(f"{TAG}.{label}.near_wrap_state_deposited",
          int(dut.cnt.value) == DIV - 3 and int(dut.timestamp_ms.value) == 0xFFFFFFFF,
          f"cnt={int(dut.cnt.value)} ts={int(dut.timestamp_ms.value):#x}")
    await RisingEdge(dut.tick)
    await Timer(1, unit="ps")
    check(f"{TAG}.{label}.timestamp_32b_wraps_ffffffff_to_0",
          int(dut.timestamp_ms.value) == 0 and int(dut.cnt.value) == 0,
          f"ts={int(dut.timestamp_ms.value):#x} cnt={int(dut.cnt.value)}")
    report_sim_ns()


@cocotb.test()
async def test_ms_tick_async_reset(dut):
    """Asynchronous reset mid-count clears cnt/tick/timestamp immediately; restart is clean."""
    label = "reset"
    await start_with_reset(dut, label)

    await FallingEdge(dut.clk)
    t_rel = now_ps()
    dut.rst_n.value = 1
    # Land T/4 after rising edge #(DIV//2 + 1): mid-cycle, counter half way.
    await Timer(PERIOD_PS // 2 + (DIV // 2) * PERIOD_PS + PERIOD_PS // 4, unit="ps")
    exp_mid_cnt = DIV // 2 + 1
    check(f"{TAG}.{label}.counter_running_before_reset",
          int(dut.tick.value) == 0 and int(dut.timestamp_ms.value) == 0 and int(dut.cnt.value) == exp_mid_cnt,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)} cnt={int(dut.cnt.value)} expect={exp_mid_cnt}")

    dut.rst_n.value = 0
    await Timer(1, unit="ps")
    check(f"{TAG}.{label}.async_reset_immediate_clear",
          int(dut.tick.value) == 0 and int(dut.timestamp_ms.value) == 0 and int(dut.cnt.value) == 0,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)} cnt={int(dut.cnt.value)}")

    hold_ok = True
    for _ in range(3):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        if int(dut.tick.value) != 0 or int(dut.timestamp_ms.value) != 0 or int(dut.cnt.value) != 0:
            hold_ok = False
    check(f"{TAG}.{label}.reset_holds_outputs_zero", hold_ok,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)} cnt={int(dut.cnt.value)}")

    await FallingEdge(dut.clk)
    t_rel2 = now_ps()
    dut.rst_n.value = 1
    await Timer(1, unit="ns")
    check(f"{TAG}.{label}.clean_state_right_after_reset_release",
          int(dut.tick.value) == 0 and int(dut.timestamp_ms.value) == 0,
          f"tick={int(dut.tick.value)} ts={int(dut.timestamp_ms.value)}")
    exp_first = t_rel2 + PERIOD_PS // 2 + (DIV - 1) * PERIOD_PS
    await RisingEdge(dut.tick)
    t1 = now_ps()
    await Timer(1, unit="ps")
    check(f"{TAG}.{label}.first_tick_after_reset_at_full_DIV_period",
          t1 == exp_first and int(dut.timestamp_ms.value) == 1,
          f"t1={t1}ps expected={exp_first}ps delta={t1 - exp_first}ps ts={int(dut.timestamp_ms.value)}")
    await FallingEdge(dut.tick)
    check(f"{TAG}.{label}.restart_tick_width_one_clk",
          now_ps() - t1 == PERIOD_PS, f"high_ps={now_ps() - t1} clk_ps={PERIOD_PS}")
    report_sim_ns()
