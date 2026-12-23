"""P1-01c: soc_ov5640_init (+ soc_ov5640_table + soc_sccb_wr), accelerated build.

Build parameters (set by run.py, nothing in the RTL is changed):
    CLK_HZ=1_000_000  -> US = CLK_HZ/1e6 = 1 -> internal soc_sccb_wr TICK_DIV=1
                         (one SCCB tick = one 100 MHz clk; the real 250 kHz
                         divider is verified separately in test_sccb_250k.py)
    RST_LOW_US=10     -> 10 clk cam_rst_n low
    RST_WAIT_US=20    -> 20 clk wait after cam_rst_n rises
    WR_GAP_US=2       -> 2 clk gap between register writes
    RESET_GAP_US=6    -> 6 clk gap after the software-reset entry 0x3008=0x82
    RETRY_MAX=3       -> 3 attempts per entry before error=1

All 254 table entries are checked one by one at the SCCB pins: the slave model
decodes every wire transaction into {0x78, addr_hi, addr_lo, data}, and the
expected table is parsed independently from the RTL table source
(soc_ov5640_table.sv).  No entry is skipped.

The watchdog test preloads the internal 29-bit watchdog counter `tmr` close to
TMR_LAST with a VPI deposit: the timeout is fixed at ~5.4 s @ 100 MHz
(536,870,912 clk) in the unmodified RTL, which cannot be simulated cycle by
cycle.  The deposit only shortens the wait; the same `tmr == TMR_LAST` compare
path in the RTL is exercised.
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from sccb_model import Checker, SccbSlave, scl_metrics, sim_ns

RTL_DIR = Path(__file__).resolve().parent.parents[2] / "rtl"
TABLE_SV = RTL_DIR / "soc_ov5640_table.sv"

# accelerated parameters used by run.py for this elaboration
CLK_NS = 10
RST_LOW_US = 10
RST_WAIT_US = 20
WR_GAP_US = 2
RESET_GAP_US = 6
RETRY_MAX = 3
TMR_LAST = 0x1FFF_FFFF


def write_meta():
    p = os.environ.get("A2_META")
    if p:
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"sim_time_ns": sim_ns()}, f)


def parse_table(path: Path) -> dict[int, tuple[int, int]]:
    """Parse soc_ov5640_table.sv: `8'd<idx>: entry = 24'h<addr16><data8>;`."""
    text = path.read_text(encoding="utf-8", errors="replace")
    entries: dict[int, tuple[int, int]] = {}
    for m in re.finditer(r"8'd(\d+)\s*:\s*entry\s*=\s*24'h([0-9A-Fa-f]{6})\s*;", text):
        idx = int(m.group(1))
        val = int(m.group(2), 16)
        assert idx not in entries, f"duplicate table index {idx}"
        entries[idx] = ((val >> 8) & 0xFFFF, val & 0xFF)
    return entries


TABLE = parse_table(TABLE_SV)


async def setup(dut, ack_fn=None):
    """Start clock, reset DUT, attach slave; returns (slave)."""
    dut.rst_n.value = 0
    dut.start.value = 0
    dut.sda_in.value = 1
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    slave = SccbSlave(dut, ack_fn=ack_fn)
    cocotb.start_soon(slave.run())
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
    return slave


async def pulse_start(dut, cycles=1):
    await FallingEdge(dut.clk)
    dut.start.value = 1
    t0 = sim_ns()
    for _ in range(cycles):
        await FallingEdge(dut.clk)
    dut.start.value = 0
    return t0


def check_tx_sequence(ck, tag, txs, expected_idx, nack_ids=()):
    """Check that pin-level transactions match expected table entries (in order).

    nack_ids: attempt indices that are expected to be NACKed on the pins (the
    retry tests); every other attempt must be ACKed on all four bytes.
    """
    n = len(txs)
    ck(f"{tag}_tx_count", n == len(expected_idx), f"got={n} expect={len(expected_idx)}")
    if n != len(expected_idx):
        # compare the common prefix to give a useful diagnostic
        n_cmp = min(n, len(expected_idx))
    else:
        n_cmp = n
    bad = 0
    bad_ack = 0
    first_bad = None
    for i in range(n_cmp):
        addr, data = TABLE[expected_idx[i]]
        exp = [0x78, (addr >> 8) & 0xFF, addr & 0xFF, data]
        exp_acks = [1, 1, 1, 1] if i in nack_ids else [0, 0, 0, 0]
        if txs[i]["bytes"] != exp or not all(txs[i]["ack_master_released"]):
            bad += 1
            if first_bad is None:
                first_bad = (i, expected_idx[i], txs[i]["bytes"], exp)
        if txs[i]["acks"] != exp_acks:
            bad_ack += 1
    ck(f"{tag}_all_entries_addr_data_match_table", bad == 0 and n == len(expected_idx),
       f"bad={bad} first={first_bad}")
    ck(f"{tag}_all_acks_match_expectation", bad_ack == 0, f"bad_ack={bad_ack} nack_ids={sorted(nack_ids)}")
    ck(f"{tag}_all_txns_4_bytes", all(len(t["bytes"]) == 4 for t in txs))
    ck(f"{tag}_master_releases_sda_on_each_ack", all(all(t["ack_master_released"]) for t in txs))
    ck(f"{tag}_36_scl_bit_clocks_each", all(len(scl_metrics(t)[0]) == 36 for t in txs))


@cocotb.test()
async def test_table_source_matches_golden_anchors(dut):
    """Static sanity of the parsed table (anchors also checked by the old SV TB)."""
    ck = Checker(dut._log)
    ck("table_has_254_entries", len(TABLE) == 254, f"n={len(TABLE)}")
    ck("table_indices_0_to_253", sorted(TABLE.keys()) == list(range(254)))
    ck("table_entry0_3103_11", TABLE.get(0) == (0x3103, 0x11), f"{TABLE.get(0)}")
    ck("table_entry1_3008_82_sw_reset", TABLE.get(1) == (0x3008, 0x82), f"{TABLE.get(1)}")
    ck("table_entry253_3821_00", TABLE.get(253) == (0x3821, 0x00), f"{TABLE.get(253)}")
    # only one entry is the software reset 0x3008=0x82 (selects the long gap)
    sw = [i for i, (a, d) in TABLE.items() if a == 0x3008 and d == 0x82]
    ck("table_single_sw_reset_entry", sw == [1], f"indices={sw}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_init_happy_path_254_entries(dut):
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} init happy path: 254 entries, accelerated params "
             f"RST_LOW={RST_LOW_US} RST_WAIT={RST_WAIT_US} GAP={WR_GAP_US} RESET_GAP={RESET_GAP_US}")
    slave = await setup(dut)

    # idle state before start
    ck("init_idle_outputs",
       int(dut.done.value) == 0 and int(dut.busy.value) == 0 and int(dut.error.value) == 0
       and int(dut.cam_rst_n.value) == 0 and int(dut.scl_oe.value) == 0 and int(dut.sda_oe.value) == 0)

    t0 = await pulse_start(dut)
    # cam_rst_n must stay low for the reset-low phase, then rise
    t_rst = None
    cycles = 0
    while True:
        await RisingEdge(dut.clk)
        cycles += 1
        if int(dut.cam_rst_n.value) == 1:
            t_rst = sim_ns()
            break
        if cycles > 100:
            break
    ck("cam_rst_n_rises_after_rst_low", t_rst is not None, f"cycles={cycles}")
    rst_cycles = (t_rst - t0) / CLK_NS if t_rst is not None else -1
    log.info(f"cam_rst_n rise after start: {t_rst - t0} ns = {rst_cycles} clk")
    ck("rst_low_phase_length_matches_param", 9 <= rst_cycles <= 12, f"rst_cycles={rst_cycles} expect~{RST_LOW_US}")
    # busy is high from the cycle after start
    ck("busy_high_during_init", int(dut.busy.value) == 1)

    # wait for done with a generous guard
    guard = 0
    while int(dut.done.value) == 0 and int(dut.error.value) == 0:
        await RisingEdge(dut.clk)
        guard += 1
        if guard > 500_000:
            raise AssertionError(f"timeout waiting for init done (error={int(dut.error.value)})")
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    t_done = sim_ns()
    log.info(f"init finished after {guard} cycles, {t_done - t0} ns, txns={len(slave.transactions)}")

    ck("done_is_1", int(dut.done.value) == 1)
    ck("error_is_0", int(dut.error.value) == 0)
    ck("busy_is_0_after_done", int(dut.busy.value) == 0)
    ck("cam_rst_n_stays_1", int(dut.cam_rst_n.value) == 1)
    ck("idle_lines_released_after_done", int(dut.scl_oe.value) == 0 and int(dut.sda_oe.value) == 0)

    txs = slave.transactions
    ck("254_start_conditions", sum(1 for e in slave.events if e[0] == "START") == 254,
       f"starts={sum(1 for e in slave.events if e[0] == 'START')}")
    ck("254_stop_conditions", sum(1 for e in slave.events if e[0] == "STOP") == 254,
       f"stops={sum(1 for e in slave.events if e[0] == 'STOP')}")
    ck("events_alternate_start_stop", [e[0] for e in slave.events] == ["START", "STOP"] * 254)
    check_tx_sequence(ck, "init", txs, list(range(254)))
    ck("first_entry_3103_11", txs[0]["bytes"] == [0x78, 0x31, 0x03, 0x11], f"{txs[0]['bytes']}")
    ck("last_entry_3821_00", txs[-1]["bytes"] == [0x78, 0x38, 0x21, 0x00], f"{txs[-1]['bytes']}")

    # per-transaction SCL at TICK_DIV=1: 4 clk period (40 ns), 2 clk high (20 ns)
    all_periods_ok = True
    all_high_ok = True
    all_36 = True
    for t in txs:
        br, ps, hs, ls = scl_metrics(t)
        if len(br) != 36:
            all_36 = False
        if len(ps) != 35 or not all(p == 4 * CLK_NS for p in ps):
            all_periods_ok = False
            break
        if len(hs) != 36 or not all(h == 2 * CLK_NS for h in hs):
            all_high_ok = False
            break
    ck("scl_36_bit_clocks_for_all_254_txns", all_36)
    ck("scl_period_4_clk_for_all_254_txns", all_periods_ok)
    ck("scl_high_2_clk_for_all_254_txns", all_high_ok)

    # gap timing: constant START->START interval except after entry idx 1 (0x3008=0x82)
    starts = [t["start_ns"] for t in txs]
    diffs = [b - a for a, b in zip(starts, starts[1:])]
    normal = diffs[0]
    log.info(f"START->START normal gap={normal}ns reset-entry gap={diffs[1]}ns")
    ck("start_interval_normal_constant",
       all(d == normal for i, d in enumerate(diffs) if i != 1),
       f"unique={sorted(set(d for i, d in enumerate(diffs) if i != 1))}")
    ck("reset_gap_after_3008_82_is_4_clk_longer",
       diffs[1] == normal + (RESET_GAP_US - WR_GAP_US) * CLK_NS,
       f"normal={normal} after_sw_reset={diffs[1]} expect={normal + (RESET_GAP_US - WR_GAP_US) * CLK_NS}")
    first_start = starts[0]
    wait_to_first = (first_start - t0) / CLK_NS
    log.info(f"start->first SCCB START: {first_start - t0} ns = {wait_to_first} clk")
    ck("reset_wait_phase_before_first_write",
       wait_to_first >= RST_LOW_US + RST_WAIT_US and wait_to_first <= RST_LOW_US + RST_WAIT_US + 12,
       f"wait_to_first={wait_to_first}")

    # done stays 1 and nothing else happens afterwards
    n_ev = len(slave.events)
    for _ in range(500):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    ck("done_stays_1", int(dut.done.value) == 1)
    ck("error_stays_0", int(dut.error.value) == 0)
    ck("no_activity_after_done", len(slave.events) == n_ev and int(dut.busy.value) == 0)
    ck("cam_rst_n_stays_1_after_done", int(dut.cam_rst_n.value) == 1)

    write_meta()
    ck.finish()


@cocotb.test()
async def test_init_nack_permanent_error(dut):
    """Entry 3 is never ACKed -> RETRY_MAX=3 attempts, then error=1; nothing else written."""
    log = dut._log
    ck = Checker(log)
    log.info("init NACK permanent: slave ACKs only tx 0..2; entry 3 retried RETRY_MAX times")
    # ACK tx 0,1,2 only -> entries 0..2 succeed, entry 3's three attempts are NACKed
    slave = await setup(dut, ack_fn=lambda tx_id, bi, byte, rx: tx_id < 3)

    await pulse_start(dut)
    guard = 0
    while int(dut.error.value) == 0 and int(dut.done.value) == 0:
        await RisingEdge(dut.clk)
        guard += 1
        if guard > 100_000:
            raise AssertionError("timeout waiting for init error/done")
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)

    ck("error_is_1_after_retries_exhausted", int(dut.error.value) == 1)
    ck("done_is_0_on_error", int(dut.done.value) == 0)
    ck("busy_is_0_on_error", int(dut.busy.value) == 0)
    ck("cam_rst_n_low_on_error", int(dut.cam_rst_n.value) == 0)
    ck("pins_released_on_error", int(dut.scl_oe.value) == 0 and int(dut.sda_oe.value) == 0)

    txs = slave.transactions
    ck("total_attempts_3_good_plus_retrymax_nack", len(txs) == 3 + RETRY_MAX, f"n={len(txs)}")
    exp_idx = [0, 1, 2] + [3] * RETRY_MAX
    if len(txs) == len(exp_idx):
        ok = True
        for i, idx in enumerate(exp_idx):
            addr, data = TABLE[idx]
            exp = [0x78, (addr >> 8) & 0xFF, addr & 0xFF, data]
            acks_ok = txs[i]["acks"] == ([0, 0, 0, 0] if i < 3 else [1, 1, 1, 1])
            if txs[i]["bytes"] != exp or not acks_ok:
                ok = False
                log.error(f"attempt {i}: {txs[i]['bytes']} acks={txs[i]['acks']} exp={exp}")
        ck("retry_sequence_0_1_2_then_entry3_x3", ok)
    else:
        ck("retry_sequence_0_1_2_then_entry3_x3", False, f"n={len(txs)}")
    if len(txs) >= 3 + RETRY_MAX:
        ck("nack_attempts_are_pin_level_nacked", txs[3]["acks"] == [1, 1, 1, 1] and txs[3 + RETRY_MAX - 1]["acks"] == [1, 1, 1, 1])

    # error is terminal: no further SCCB activity even if start is pulsed again
    n_ev = len(slave.events)
    await FallingEdge(dut.clk)
    dut.start.value = 1
    await FallingEdge(dut.clk)
    dut.start.value = 0
    for _ in range(400):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    ck("error_stays_1_sticky", int(dut.error.value) == 1)
    ck("no_writes_after_error", len(slave.events) == n_ev and len(slave.transactions) == 3 + RETRY_MAX)
    ck("done_never_asserted", int(dut.done.value) == 0)
    write_meta()
    ck.finish()


@cocotb.test()
async def test_init_nack_retry_then_recover(dut):
    """NACK 2 attempts of entry 10 (3rd succeeds = RETRY_MAX) and 1 attempt of entry 200.

    Expected attempts: 254 + 2 + 1 = 257, all entries eventually written in order,
    done=1, error=0.  Proves retry re-sends the same entry and that the retry
    counter is reset after each successful entry.
    """
    log = dut._log
    ck = Checker(log)
    log.info("init NACK recover: NACK tx ids {10,11,202}, all other attempts ACK")
    nack_ids = {10, 11, 202}
    slave = await setup(dut, ack_fn=lambda tx_id, bi, byte, rx: tx_id not in nack_ids)

    await pulse_start(dut)
    guard = 0
    while int(dut.done.value) == 0 and int(dut.error.value) == 0:
        await RisingEdge(dut.clk)
        guard += 1
        if guard > 500_000:
            raise AssertionError("timeout waiting for init with retries")
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    ck("recover_done_1", int(dut.done.value) == 1)
    ck("recover_error_0", int(dut.error.value) == 0)
    ck("recover_busy_0", int(dut.busy.value) == 0)
    ck("recover_cam_rst_n_1", int(dut.cam_rst_n.value) == 1)

    exp_idx = (
        list(range(10)) + [10, 10, 10]
        + list(range(11, 200)) + [200, 200]
        + list(range(201, 254))
    )
    assert len(exp_idx) == 257
    txs = slave.transactions
    check_tx_sequence(ck, "recover", txs, exp_idx, nack_ids=nack_ids)
    if len(txs) == len(exp_idx):
        ck("nacked_attempts_have_nack_acks",
           txs[10]["acks"] == [1, 1, 1, 1] and txs[11]["acks"] == [1, 1, 1, 1] and txs[202]["acks"] == [1, 1, 1, 1])
        ck("successful_retry_attempts_acked",
           txs[12]["acks"] == [0, 0, 0, 0] and txs[203]["acks"] == [0, 0, 0, 0])
        ck("entry10_written_three_times_same_addr",
           all(txs[i]["bytes"] == [0x78, (TABLE[10][0] >> 8) & 0xFF, TABLE[10][0] & 0xFF, TABLE[10][1]] for i in (10, 11, 12)))
        ck("entry200_written_twice_same_addr",
           all(txs[i]["bytes"] == [0x78, (TABLE[200][0] >> 8) & 0xFF, TABLE[200][0] & 0xFF, TABLE[200][1]] for i in (202, 203)))
    write_meta()
    ck.finish()


@cocotb.test()
async def test_init_watchdog_timeout(dut):
    """Overall watchdog: tmr reaches TMR_LAST while not IDLE/DONE/ERR -> error=1, terminal.

    TMR_LAST is fixed at 2^29-1 clk (~5.4 s @100 MHz), so the internal counter is
    preloaded near the limit via VPI deposit instead of simulating 536M cycles.
    The RTL compare `(st != I_IDLE) && (st != I_DONE) && (st != I_ERR) && (tmr == TMR_LAST)`
    itself is unmodified and is what triggers here.
    """
    log = dut._log
    ck = Checker(log)
    log.info("init watchdog: preload internal tmr to TMR_LAST-5 during reset-low phase")
    slave = await setup(dut)

    await pulse_start(dut)
    # ~5 clk into the 10-clk reset-low phase
    for _ in range(5):
        await RisingEdge(dut.clk)
    ck("no_error_before_watchdog", int(dut.error.value) == 0 and int(dut.cam_rst_n.value) == 0)
    try:
        dut.tmr.value = TMR_LAST - 5
        await Timer(1, unit="ns")          # let the VPI deposit settle before reading back
    except Exception as e:  # noqa: BLE001
        ck("watchdog_counter_deposit_supported", False, f"{type(e).__name__}: {e}")
        write_meta()
        ck.finish()
        return
    ck("watchdog_counter_deposit_supported", int(dut.tmr.value) == TMR_LAST - 5, f"tmr={int(dut.tmr.value):#x}")

    hit = False
    for i in range(60):
        await RisingEdge(dut.clk)
        if int(dut.error.value) == 1:
            hit = True
            break
    await FallingEdge(dut.clk)
    ck("watchdog_error_1", hit and int(dut.error.value) == 1)
    ck("watchdog_done_0", int(dut.done.value) == 0)
    ck("watchdog_busy_0", int(dut.busy.value) == 0)
    ck("watchdog_cam_rst_n_0", int(dut.cam_rst_n.value) == 0)
    ck("watchdog_pins_released", int(dut.scl_oe.value) == 0 and int(dut.sda_oe.value) == 0)
    ck("watchdog_no_full_sequence_written", len(slave.transactions) <= 1, f"n={len(slave.transactions)}")

    n_ev = len(slave.events)
    for _ in range(500):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    ck("watchdog_error_sticky", int(dut.error.value) == 1)
    ck("watchdog_no_activity_after_error", len(slave.events) == n_ev)
    ck("watchdog_done_never_set", int(dut.done.value) == 0)
    write_meta()
    ck.finish()
