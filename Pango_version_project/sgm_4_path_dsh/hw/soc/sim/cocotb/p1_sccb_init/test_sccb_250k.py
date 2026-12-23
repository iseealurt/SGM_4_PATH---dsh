"""P1-01b: default TICK_DIV=100 -> SCL = 250 kHz @ 100 MHz (unmodified RTL default).

One complete 4-byte SCCB write (0x78, 0x38, 0x21, 0x00) on the default
elaboration.  One bit is 4 ticks of 100 clk @ 10 ns = 4000 ns -> 250 kHz,
50% duty.  Simulated duration is ~150 us (~15k clk), a few seconds in iverilog.
"""

from __future__ import annotations

import json
import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from sccb_model import Checker, SccbSlave, scl_metrics, sim_ns

EXPECT_PERIOD_NS = 4000       # 4 ticks * 100 clk * 10 ns
EXPECT_HALF_NS = 2000
EXPECT_FREQ_HZ = 250_000.0


def write_meta():
    p = os.environ.get("A2_META")
    if p:
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"sim_time_ns": sim_ns()}, f)


@cocotb.test()
async def test_sccb_wr_250khz_default_divider(dut):
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} TICK_DIV=100 (RTL default) clk=100MHz")

    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    dut.start.value = 0
    dut.addr.value = 0
    dut.data.value = 0
    dut.sda_in.value = 1
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)

    slave = SccbSlave(dut)
    cocotb.start_soon(slave.run())
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)

    t_start = sim_ns()
    dut.addr.value = 0x3821
    dut.data.value = 0x00
    dut.start.value = 1
    await FallingEdge(dut.clk)
    dut.start.value = 0
    cycles = 0
    while True:
        await RisingEdge(dut.clk)
        cycles += 1
        if int(dut.done.value):
            break
        if cycles > 50000:
            raise AssertionError("timeout waiting for SCCB done at TICK_DIV=100")
    nack = int(dut.nack.value)
    t_done = sim_ns()
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)

    tx = slave.transactions[-1]
    ck("txn_bytes", tx["bytes"] == [0x78, 0x38, 0x21, 0x00], f"bytes={[hex(b) for b in tx['bytes']]}")
    ck("txn_all_ack", tx["acks"] == [0, 0, 0, 0], f"acks={tx['acks']}")
    ck("txn_nack_flag_low", nack == 0)
    bit_rises, periods, highs, lows = scl_metrics(tx)
    ck("txn_36_scl_bit_clocks", len(bit_rises) == 36 and len(tx["rises"]) == 37 and len(tx["falls"]) == 37,
       f"bit_rises={len(bit_rises)} rises={len(tx['rises'])} falls={len(tx['falls'])}")
    ck("scl_period_exactly_4000ns", len(periods) == 35 and all(p == EXPECT_PERIOD_NS for p in periods),
       f"periods={sorted(set(periods))}")
    ck("scl_high_exactly_2000ns", len(highs) == 36 and all(h == EXPECT_HALF_NS for h in highs),
       f"highs={sorted(set(highs))}")
    ck("scl_low_exactly_2000ns", len(lows) == 35 and all(lo == EXPECT_HALF_NS for lo in lows),
       f"lows={sorted(set(lows))}")
    avg_period = sum(periods) / len(periods)
    freq = 1e9 / avg_period
    ck("scl_frequency_250khz", abs(freq - EXPECT_FREQ_HZ) <= EXPECT_FREQ_HZ * 0.01,
       f"freq={freq:.1f}Hz avg_period={avg_period}ns")
    ck("scl_minmax_period_within_1pct",
       all(abs(p - EXPECT_PERIOD_NS) <= EXPECT_PERIOD_NS * 0.01 for p in periods),
       f"min={min(periods)} max={max(periods)}")
    txn_ns = t_done - t_start
    ck("txn_duration_reasonable_150us", 140_000 <= txn_ns <= 170_000, f"txn_ns={txn_ns} cycles={cycles}")
    log.info(f"SCL avg period={avg_period}ns freq={freq:.1f}Hz txn_ns={txn_ns} cycles={cycles}")
    write_meta()
    ck.finish()
