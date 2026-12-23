"""P1-01a: bit-level checks of soc_sccb_wr (TICK_DIV=4 build, 100 MHz clk).

The build uses TICK_DIV=4 (instead of the default 100) so one bit is 4 ticks =
16 clk = 160 ns (SCL = 6.25 MHz in this fast build; the 250 kHz timing with the
default TICK_DIV=100 is checked by test_sccb_250k.py on a separate elaboration).
Only the divider parameter is changed - the FSM is the unmodified RTL.
"""

from __future__ import annotations

import json
import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from sccb_model import Checker, SccbSlave, scl_metrics, sim_ns

TICK_DIV = 4
CLK_NS = 10
TICK_NS = TICK_DIV * CLK_NS          # 40 ns
BIT_NS = 4 * TICK_NS                 # 160 ns
HALF_BIT_NS = 2 * TICK_NS            # 80 ns


def write_meta():
    p = os.environ.get("A2_META")
    if p:
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"sim_time_ns": sim_ns()}, f)


async def reset(dut):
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


async def run_txn(dut, addr, data, max_cycles=3000):
    """Pulse start for one cycle and wait for the done pulse."""
    await FallingEdge(dut.clk)
    dut.addr.value = addr
    dut.data.value = data
    dut.start.value = 1
    await FallingEdge(dut.clk)
    dut.start.value = 0
    cycles = 0
    busy_seen = False
    while True:
        await RisingEdge(dut.clk)
        cycles += 1
        if int(dut.busy.value):
            busy_seen = True
        if int(dut.done.value):
            break
        if cycles > max_cycles:
            raise AssertionError(f"timeout waiting for done (addr={addr:04x} data={data:02x})")
    nack = int(dut.nack.value)
    busy_at_done = int(dut.busy.value)
    t_done = sim_ns()
    await RisingEdge(dut.clk)
    done_after = int(dut.done.value)
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    return {
        "cycles": cycles,
        "busy_seen": busy_seen,
        "nack": nack,
        "busy_at_done": busy_at_done,
        "done_after": done_after,
        "t_done": t_done,
    }


@cocotb.test()
async def test_sccb_wr_protocol(dut):
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} TICK_DIV={TICK_DIV} clk_period={CLK_NS}ns")

    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    await reset(dut)
    slave = SccbSlave(dut)
    cocotb.start_soon(slave.run())
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)

    # ---------------- idle state ----------------
    ck("reset_idle_outputs",
       int(dut.scl_oe.value) == 0 and int(dut.sda_oe.value) == 0
       and int(dut.busy.value) == 0 and int(dut.done.value) == 0,
       f"scl_oe={int(dut.scl_oe.value)} sda_oe={int(dut.sda_oe.value)} busy={int(dut.busy.value)} done={int(dut.done.value)}")

    # ---------------- transaction 1: all bytes ACKed ----------------
    r1 = await run_txn(dut, 0x3103, 0x11)
    await FallingEdge(dut.clk)
    tx1 = slave.transactions[-1]
    ck("txn1_start_condition", [e[0] for e in slave.events][-2:] == ["START", "STOP"],
       f"events={[e[0] for e in slave.events]}")
    ck("txn1_bytes_78_addrhi_addrlo_data",
       tx1["bytes"] == [0x78, 0x31, 0x03, 0x11], f"bytes={[hex(b) for b in tx1['bytes']]}")
    ck("txn1_ack_all_four_bytes", tx1["acks"] == [0, 0, 0, 0], f"acks={tx1['acks']}")
    ck("txn1_nack_flag_low", r1["nack"] == 0)
    ck("txn1_busy_high_during_txn", r1["busy_seen"])
    ck("txn1_done_one_cycle_pulse_busy_low", r1["busy_at_done"] == 0 and r1["done_after"] == 0,
       f"busy_at_done={r1['busy_at_done']} done_after={r1['done_after']}")
    bit_rises, periods, highs, lows = scl_metrics(tx1)
    ck("txn1_36_scl_bit_clocks", len(bit_rises) == 36 and len(tx1["rises"]) == 37 and len(tx1["falls"]) == 37,
       f"bit_rises={len(bit_rises)} rises={len(tx1['rises'])} falls={len(tx1['falls'])}")
    ck("txn1_scl_period_4_ticks", len(periods) == 35 and all(p == BIT_NS for p in periods),
       f"periods={sorted(set(periods))} expect={BIT_NS}")
    ck("txn1_scl_high_2_ticks", len(highs) == 36 and all(h == HALF_BIT_NS for h in highs),
       f"highs={sorted(set(highs))} expect={HALF_BIT_NS}")
    ck("txn1_scl_low_2_ticks", len(lows) == 35 and all(lo == HALF_BIT_NS for lo in lows),
       f"lows={sorted(set(lows))} expect={HALF_BIT_NS}")
    ck("txn1_open_drain_master_releases_sda_for_ack", all(tx1["ack_master_released"]),
       f"ack_master_released={tx1['ack_master_released']}")
    ck("txn1_open_drain_oe_high_line_low", slave.master_drove_high == 0)
    ck("txn1_lines_released_after_txn",
       int(dut.scl_oe.value) == 0 and int(dut.sda_oe.value) == 0)

    # ---------------- transaction 2: slave never ACKs -> nack=1 ----------------
    slave.set_ack_fn(lambda tx_id, bi, byte, rx: False)
    r2 = await run_txn(dut, 0x3008, 0x82)
    await FallingEdge(dut.clk)
    tx2 = slave.transactions[-1]
    ck("nack_txn_all_four_bytes_still_sent",
       tx2["bytes"] == [0x78, 0x30, 0x08, 0x82], f"bytes={[hex(b) for b in tx2['bytes']]}")
    ck("nack_txn_ninth_clock_high_for_all_bytes", tx2["acks"] == [1, 1, 1, 1], f"acks={tx2['acks']}")
    ck("nack_txn_nack_flag_high", r2["nack"] == 1)
    ck("nack_txn_busy_low_at_done", r2["busy_at_done"] == 0 and r2["busy_seen"])
    ck("nack_txn_done_still_pulses", r2["done_after"] == 0)
    ck("nack_txn_lines_released_after_txn",
       int(dut.scl_oe.value) == 0 and int(dut.sda_oe.value) == 0)

    # ---------------- transaction 3: only the data byte is NACKed ----------------
    slave.set_ack_fn(lambda tx_id, bi, byte, rx: bi != 3)
    r3 = await run_txn(dut, 0x3821, 0x00)
    await FallingEdge(dut.clk)
    tx3 = slave.transactions[-1]
    ck("partial_nack_bytes", tx3["bytes"] == [0x78, 0x38, 0x21, 0x00],
       f"bytes={[hex(b) for b in tx3['bytes']]}")
    ck("partial_nack_only_data_byte_nacked", tx3["acks"] == [0, 0, 0, 1], f"acks={tx3['acks']}")
    ck("partial_nack_flag_sticky_any_byte", r3["nack"] == 1)

    # ---------------- transaction 4: start pulse while busy is ignored ----------------
    slave.set_ack_fn(None)
    n_before = len(slave.transactions)
    await FallingEdge(dut.clk)
    dut.addr.value = 0x1111
    dut.data.value = 0x22
    dut.start.value = 1
    await FallingEdge(dut.clk)
    dut.start.value = 0
    cycles = 0
    injected = False
    while True:
        await RisingEdge(dut.clk)
        cycles += 1
        # fire a spurious start in the middle of the transaction
        if not injected and cycles == 40:
            await FallingEdge(dut.clk)
            dut.addr.value = 0xDEAD
            dut.data.value = 0xEE
            dut.start.value = 1
            await FallingEdge(dut.clk)
            dut.start.value = 0
            injected = True
        if int(dut.done.value):
            break
        if cycles > 3000:
            raise AssertionError("timeout on txn4")
    nack4 = int(dut.nack.value)
    # wait: make sure the ignored start does not launch a second transaction
    for _ in range(400):
        await RisingEdge(dut.clk)
        if int(dut.done.value):
            raise AssertionError("unexpected second done pulse after ignored start-while-busy")
    await FallingEdge(dut.clk)
    tx4 = slave.transactions[-1]
    ck("start_while_busy_ignored_single_txn", len(slave.transactions) == n_before + 1,
       f"before={n_before} after={len(slave.transactions)}")
    ck("start_while_busy_original_payload_kept",
       tx4["bytes"] == [0x78, 0x11, 0x11, 0x22], f"bytes={[hex(b) for b in tx4['bytes']]}")
    ck("start_while_busy_nack_cleared_by_new_txn", nack4 == 0)
    ck("all_txns_accounted", len(slave.transactions) == 4, f"n={len(slave.transactions)}")
    ck("no_transaction_bytes_lost", all(len(t["bytes"]) == 4 and len(t["acks"]) == 4 for t in slave.transactions))

    log.info(f"n_txns={len(slave.transactions)} ids={[t['id'] for t in slave.transactions]}")
    write_meta()
    ck.finish()
