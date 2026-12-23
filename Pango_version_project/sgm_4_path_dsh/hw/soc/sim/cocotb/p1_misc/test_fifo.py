"""cocotb tests for ``soc_async_fifo`` (P1-09).

RTL: hw/soc/rtl/soc_async_fifo.sv (WIDTH, ADDR_BITS; DEPTH = 1 << ADDR_BITS).

Handshake semantics of the RTL (read from the source, verified here):
  * write accepted on posedge wclk iff ``wpush && !wfull``;
  * read  accepted on posedge rclk iff ``rpop && !rempty``;
  * ``wfull``/``rempty`` are registered flags (they change on their own clock
    edge only), so they are stable from falling edge to rising edge and can be
    used by the testbench to decide whether a push/pop will be accepted;
  * ``rdata`` is an asynchronous (combinational) read of the current head, so
    the value consumed by an accepted pop is the ``rdata`` seen just before
    that pop's rising edge;
  * memory write is registered one extra write-clock stage after the pointer
    advance; the Gray-pointer synchroniser (2 flops) plus registered flag
    compare hides that latency on the read side.

Sequence of one clock-cycle iteration for the drivers below: decide/observe at
the falling edge, let the DUT sample at the following rising edge.
"""
from __future__ import annotations

import os
import random
from collections import deque

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, SimTimeoutError, Timer, with_timeout

from tb_util import check, get_seed, report_sim_ns

W = int(os.environ.get("P1_FIFO_WIDTH", "16"))
A = int(os.environ.get("P1_FIFO_ADDR_BITS", "10"))
DEPTH = 1 << A
TAG = os.environ.get("P1_FIFO_TAG", f"fifo_w{W}_a{A}")
SEED = get_seed()

WCLK_NS = 8  # 125 MHz write clock
RCLK_NS = 14  # 14 ns read clock (~71.43 MHz)

_BG = []


def start_clocks(dut):
    _BG.append(cocotb.start_soon(Clock(dut.wclk, WCLK_NS, unit="ns").start()))
    _BG.append(cocotb.start_soon(Clock(dut.rclk, RCLK_NS, unit="ns").start()))


async def init_reset(dut):
    """Assert both resets asynchronously, start clocks, release resets."""
    dut.wrst_n.value = 0
    dut.rrst_n.value = 0
    dut.wpush.value = 0
    dut.wdata.value = 0
    dut.rpop.value = 0
    start_clocks(dut)
    await Timer(1, unit="ns")
    for _ in range(4):
        await RisingEdge(dut.wclk)
    for _ in range(4):
        await RisingEdge(dut.rclk)
    await FallingEdge(dut.wclk)
    await Timer(1, unit="ns")
    dut.wrst_n.value = 1
    dut.rrst_n.value = 1


async def wait_sig(sig, expected, clk, max_cycles):
    """Poll ``sig`` at falling edges of ``clk``; return True when it matches."""
    for _ in range(max_cycles):
        await FallingEdge(clk)
        if int(sig.value) == expected:
            return True
    return False


def _reg(dut, name):
    """Read an internal register for white-box checks."""
    return int(getattr(dut, name).value)


# ---------------------------------------------------------------------------
# 1. Random 10k-item dual-clock ordering scoreboard
# ---------------------------------------------------------------------------
@cocotb.test()
async def test_fifo_random_10k_order(dut):
    rng = random.Random(SEED ^ 0x0F1F0 ^ (W << 8) ^ A)
    N = 10000
    await init_reset(dut)
    check(f"{TAG}.reset_flags_after_init", int(dut.wfull.value) == 0 and int(dut.rempty.value) == 1,
          f"wfull={int(dut.wfull.value)} rempty={int(dut.rempty.value)}")

    expected = deque()
    stats = {
        "writes": 0, "reads": 0, "mismatch": 0, "underflow": 0,
        "full_cycles": 0, "full_attempts": 0, "empty_cycles": 0, "empty_attempts": 0,
        "phase0_bad": 0, "full_seen": False,
    }

    async def writer():
        # Start slightly later so the reader can exercise empty-read attempts.
        for _ in range(40):
            await FallingEdge(dut.wclk)
        idle = 0
        full_run = 0
        while stats["writes"] < N:
            await FallingEdge(dut.wclk)
            full = int(dut.wfull.value)
            do_push = False
            v = 0
            if full:
                stats["full_cycles"] += 1
                full_run += 1
                # Attempt a write while full at least on the first two full
                # cycles of every episode (must be ignored by the DUT).
                if full_run <= 2 or rng.random() < 0.35:
                    dut.wpush.value = 1
                    dut.wdata.value = rng.getrandbits(W)
                    stats["full_attempts"] += 1
                else:
                    dut.wpush.value = 0
            else:
                full_run = 0
                idle += 1
                if rng.random() < 0.72 or idle > 3:
                    do_push = True
                    idle = 0
                    v = rng.getrandbits(W)
                    dut.wpush.value = 1
                    dut.wdata.value = v
                else:
                    dut.wpush.value = 0
            await RisingEdge(dut.wclk)
            if do_push and not full:
                expected.append(v)
                stats["writes"] += 1
        await FallingEdge(dut.wclk)
        dut.wpush.value = 0

    async def reader():
        # Phase 0: FIFO is empty (writer waiting); empty-read attempts must
        # never advance the read pointer or consume anything.
        for _ in range(16):
            await FallingEdge(dut.rclk)
            empty = int(dut.rempty.value)
            if empty != 1:
                stats["phase0_bad"] += 1
            if rng.random() < 0.5:
                dut.rpop.value = 1
                stats["empty_attempts"] += 1
            else:
                dut.rpop.value = 0
        await FallingEdge(dut.rclk)
        dut.rpop.value = 0
        # Phase 1: let the writer fill the FIFO completely, guaranteeing that
        # full backpressure (and rejected writes while full) is exercised.
        guard = 0
        guard_max = DEPTH * 6 + 2000
        while guard < guard_max:
            await FallingEdge(dut.rclk)
            guard += 1
            if int(dut.wfull.value) == 1:
                stats["full_seen"] = True
                break
        # Phase 2: random backpressure on both sides until N items are read.
        idle = 0
        while stats["reads"] < N:
            await FallingEdge(dut.rclk)
            empty = int(dut.rempty.value)
            do_pop = False
            val = None
            if empty:
                stats["empty_cycles"] += 1
                if rng.random() < 0.3:
                    dut.rpop.value = 1
                    stats["empty_attempts"] += 1
                else:
                    dut.rpop.value = 0
            else:
                idle += 1
                if rng.random() < 0.8 or idle > 2:
                    do_pop = True
                    idle = 0
                    val = int(dut.rdata.value)
                    dut.rpop.value = 1
                else:
                    dut.rpop.value = 0
            await RisingEdge(dut.rclk)
            if do_pop and not empty:
                if not expected:
                    stats["underflow"] += 1
                else:
                    exp = expected.popleft()
                    if val != exp:
                        stats["mismatch"] += 1
                stats["reads"] += 1
        await FallingEdge(dut.rclk)
        dut.rpop.value = 0

    w_task = cocotb.start_soon(writer())
    r_task = cocotb.start_soon(reader())
    timed_out = False
    try:
        await with_timeout(w_task, 800, "us")
        await with_timeout(r_task, 800, "us")
    except SimTimeoutError:
        timed_out = True
        w_task.cancel()
        r_task.cancel()

    check(f"{TAG}.random_10k_completed", (not timed_out) and stats["writes"] == N and stats["reads"] == N,
          f"timed_out={timed_out} stats={stats}")
    check(f"{TAG}.random_10k_order_scoreboard",
          stats["mismatch"] == 0 and stats["underflow"] == 0 and len(expected) == 0,
          f"stats={stats} expected_left={len(expected)}")
    drained = await wait_sig(dut.rempty, 1, dut.rclk, 40)
    await FallingEdge(dut.wclk)
    wf = int(dut.wfull.value)
    check(f"{TAG}.random_10k_flags_after_drain", drained and wf == 0, f"rempty_after={drained} wfull={wf}")
    check(f"{TAG}.random_10k_backpressure_exercised",
          stats["full_seen"] and stats["full_cycles"] > 0 and stats["full_attempts"] > 0
          and stats["empty_attempts"] > 0 and stats["phase0_bad"] == 0,
          f"stats={stats}")
    report_sim_ns()


# ---------------------------------------------------------------------------
# 2. Directed full backpressure / exact full threshold / empty hold
# ---------------------------------------------------------------------------
@cocotb.test()
async def test_fifo_full_backpressure_and_thresholds(dut):
    rng = random.Random(SEED ^ 0xF00D ^ (W << 4) ^ A)
    await init_reset(dut)
    await FallingEdge(dut.wclk)
    wfull0 = int(dut.wfull.value)
    await FallingEdge(dut.rclk)
    rempty0 = int(dut.rempty.value)
    check(f"{TAG}.reset_flags_wfull0_rempty1", wfull0 == 0 and rempty0 == 1, f"wfull={wfull0} rempty={rempty0}")

    # --- fill with DEPTH back-to-back accepted writes; wfull must assert
    #     exactly after the DEPTH-th push and never earlier -----------------
    vals = [rng.getrandbits(W) for _ in range(DEPTH)]
    flags_ok = True
    flag_err = ""
    await FallingEdge(dut.wclk)
    dut.wpush.value = 1
    for i in range(DEPTH):
        dut.wdata.value = vals[i]
        pre_full = int(dut.wfull.value)
        await RisingEdge(dut.wclk)
        await Timer(1, unit="ns")
        post_full = int(dut.wfull.value)
        if pre_full != 0:
            flags_ok = False
            flag_err = f"wfull=1 before push {i}"
        if i < DEPTH - 1 and post_full != 0:
            flags_ok = False
            flag_err = f"wfull asserted early after push {i}"
        if i == DEPTH - 1 and post_full != 1:
            flags_ok = False
            flag_err = f"wfull not asserted after last push {i}"
        await FallingEdge(dut.wclk)
    check(f"{TAG}.full_threshold_exact_depth_{DEPTH}", flags_ok, flag_err)

    # --- while full: extra write attempts with sentinel data are ignored ----
    sentinels = [rng.getrandbits(W) for _ in range(6)]
    wbin_before = _reg(dut, "wbin")
    wgray_before = _reg(dut, "wgray")
    full_hold = True
    ptr_hold = True
    for s in sentinels:
        dut.wdata.value = s
        dut.wpush.value = 1
        if int(dut.wfull.value) != 1:
            full_hold = False
        await RisingEdge(dut.wclk)
        await Timer(1, unit="ns")
        if int(dut.wfull.value) != 1:
            full_hold = False
        if _reg(dut, "wbin") != wbin_before or _reg(dut, "wgray") != wgray_before:
            ptr_hold = False
        await FallingEdge(dut.wclk)
    dut.wpush.value = 0
    check(f"{TAG}.full_holds_and_rejects_writes",
          full_hold and ptr_hold and wbin_before == DEPTH,
          f"full_hold={full_hold} ptr_hold={ptr_hold} wbin={wbin_before} expect={DEPTH}")

    # --- read side: drain everything; data order must equal write order ----
    became_nonempty = await wait_sig(dut.rempty, 0, dut.rclk, 20)
    check(f"{TAG}.rempty_deasserts_after_write_sync", became_nonempty,
          f"rempty={int(dut.rempty.value)}")
    got = []
    read_ok = True
    read_err = ""
    dut.rpop.value = 1
    for i in range(DEPTH):
        pre_empty = int(dut.rempty.value)
        snap = int(dut.rdata.value)
        if pre_empty != 0:
            read_ok = False
            read_err = f"rempty=1 before pop {i}"
        got.append(snap)
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        post_empty = int(dut.rempty.value)
        if i < DEPTH - 1 and post_empty != 0:
            read_ok = False
            read_err = f"rempty asserted early after pop {i}"
        if i == DEPTH - 1 and post_empty != 1:
            read_ok = False
            read_err = f"rempty not asserted after last pop {i}"
        await FallingEdge(dut.rclk)
    check(f"{TAG}.full_to_empty_read_order",
          read_ok and got == vals,
          read_err if read_err else ("data mismatch" if got != vals else ""))
    check(f"{TAG}.empty_threshold_after_last_pop", int(dut.rempty.value) == 1,
          f"rempty={int(dut.rempty.value)}")

    # --- empty: holding rpop=1 must not advance the pointer or change rdata --
    rbin_before = _reg(dut, "rbin")
    rgray_before = _reg(dut, "rgray")
    hold_val = int(dut.rdata.value)
    empty_stays = True
    ptr_stays = True
    data_stays = True
    for _ in range(8):
        if int(dut.rempty.value) != 1:
            empty_stays = False
        if _reg(dut, "rbin") != rbin_before or _reg(dut, "rgray") != rgray_before:
            ptr_stays = False
        if int(dut.rdata.value) != hold_val:
            data_stays = False
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        if int(dut.rempty.value) != 1:
            empty_stays = False
        await FallingEdge(dut.rclk)
    dut.rpop.value = 0
    check(f"{TAG}.empty_holds_ignores_rpop", empty_stays and ptr_stays and rbin_before == DEPTH,
          f"empty_stays={empty_stays} ptr_stays={ptr_stays} rbin={rbin_before} expect={DEPTH}")
    check(f"{TAG}.empty_rdata_holds", data_stays and hold_val == vals[0],
          f"hold_val={hold_val:#x} vals[0]={vals[0]:#x} data_stays={data_stays}")

    # --- fresh traffic after the empty attempts: full must release, and no
    #     sentinel value may ever appear --------------------------------------
    wclear = await wait_sig(dut.wfull, 0, dut.wclk, 20)
    check(f"{TAG}.wfull_deasserts_after_read_sync", wclear, f"wfull={int(dut.wfull.value)}")
    n2 = min(DEPTH - 1, 7)
    vals2 = [rng.getrandbits(W) for _ in range(n2)]
    wfull_stays_low = True
    for i, v in enumerate(vals2):
        dut.wdata.value = v
        dut.wpush.value = 1
        if int(dut.wfull.value) != 0:
            wfull_stays_low = False
        await RisingEdge(dut.wclk)
        await Timer(1, unit="ns")
        if int(dut.wfull.value) != 0:
            wfull_stays_low = False
        await FallingEdge(dut.wclk)
    dut.wpush.value = 0
    got2 = []
    nonempty2 = await wait_sig(dut.rempty, 0, dut.rclk, 20)
    dut.rpop.value = 1
    for _ in range(n2):
        got2.append(int(dut.rdata.value))
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        await FallingEdge(dut.rclk)
    dut.rpop.value = 0
    check(f"{TAG}.fresh_data_after_full_empty_cycles",
          nonempty2 and wfull_stays_low and got2 == vals2,
          f"nonempty2={nonempty2} wfull_stays_low={wfull_stays_low} got2={got2} vals2={vals2}")
    report_sim_ns()


# ---------------------------------------------------------------------------
# 3. Empty backpressure: reads while empty are ignored, never consume data
# ---------------------------------------------------------------------------
@cocotb.test()
async def test_fifo_empty_backpressure(dut):
    rng = random.Random(SEED ^ 0xE111 ^ (W << 3) ^ A)
    await init_reset(dut)

    # Hold rpop=1 on an empty FIFO for 12 read cycles: nothing may move.
    await FallingEdge(dut.rclk)
    dut.rpop.value = 1
    ok = True
    for _ in range(12):
        if int(dut.rempty.value) != 1:
            ok = False
        if _reg(dut, "rbin") != 0 or _reg(dut, "rgray") != 0:
            ok = False
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        if int(dut.rempty.value) != 1 or _reg(dut, "rbin") != 0:
            ok = False
        await FallingEdge(dut.rclk)
    check(f"{TAG}.empty_ignores_rpop", ok,
          f"rempty={int(dut.rempty.value)} rbin={_reg(dut, 'rbin')}")

    # Keep rpop=1 while the writer pushes n items back-to-back.  The reader
    # must receive each item exactly once, in order, only after rempty falls.
    n = min(4, DEPTH)
    vals = [rng.getrandbits(W) for _ in range(n)]

    async def writer():
        await FallingEdge(dut.wclk)
        dut.wpush.value = 1
        for v in vals:
            dut.wdata.value = v
            await RisingEdge(dut.wclk)
            await Timer(1, unit="ns")
            await FallingEdge(dut.wclk)
        dut.wpush.value = 0

    w = cocotb.start_soon(writer())
    got = []
    extra = []
    cycles = 0
    while cycles < 40:
        if int(dut.rempty.value) == 0:
            got.append(int(dut.rdata.value))
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        await FallingEdge(dut.rclk)
        cycles += 1
        if len(got) == n and cycles > 8:
            break
    # Further cycles with rpop still held high on the now-empty FIFO: nothing
    # more may be consumed.
    for _ in range(8):
        if int(dut.rempty.value) == 0:
            extra.append(int(dut.rdata.value))
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        await FallingEdge(dut.rclk)
    await w
    dut.rpop.value = 0
    check(f"{TAG}.empty_read_attempts_never_consume", got == vals and not extra and _reg(dut, "rbin") == n,
          f"got={got} vals={vals} extra={extra} rbin={_reg(dut, 'rbin')} n={n}")
    check(f"{TAG}.empty_flag_returns_after_last_item",
          int(dut.rempty.value) == 1 and _reg(dut, "rgray") == (n ^ (n >> 1)),
          f"rempty={int(dut.rempty.value)} rgray={_reg(dut, 'rgray')}")
    report_sim_ns()


# ---------------------------------------------------------------------------
# 4. Asynchronous reset clears pointers and flags without a clock edge
# ---------------------------------------------------------------------------
@cocotb.test()
async def test_fifo_async_reset(dut):
    rng = random.Random(SEED ^ 0xAE5E7 ^ (W << 2) ^ A)
    await init_reset(dut)

    # Put some traffic through, then leave the FIFO partially filled and
    # pointers mid-range (wbin = n_pre, rbin = 1).
    n_pre = min(DEPTH, max(4, DEPTH // 2))
    vals = [rng.getrandbits(W) for _ in range(n_pre)]
    await FallingEdge(dut.wclk)
    dut.wpush.value = 1
    for v in vals:
        dut.wdata.value = v
        await RisingEdge(dut.wclk)
        await Timer(1, unit="ns")
        await FallingEdge(dut.wclk)
    dut.wpush.value = 0
    ok = await wait_sig(dut.rempty, 0, dut.rclk, 30)
    check(f"{TAG}.pre_reset_data_visible", ok, f"rempty={int(dut.rempty.value)}")
    await FallingEdge(dut.rclk)
    dut.rpop.value = 1
    first = int(dut.rdata.value)
    await RisingEdge(dut.rclk)
    await Timer(1, unit="ns")
    await FallingEdge(dut.rclk)
    dut.rpop.value = 0
    wbin_mid = _reg(dut, "wbin")
    rbin_mid = _reg(dut, "rbin")
    check(f"{TAG}.pre_reset_pointers_mid_range",
          first == vals[0] and wbin_mid == n_pre and rbin_mid == 1,
          f"first={first} exp={vals[0]} wbin={wbin_mid} rbin={rbin_mid}")

    # Pick a time strictly between clock edges: rclk falling edge + 1 ns.
    await FallingEdge(dut.rclk)
    await Timer(1, unit="ns")
    dut.wrst_n.value = 0
    await Timer(1, unit="ps")
    check(f"{TAG}.wrst_async_clears_write_domain",
          int(dut.wfull.value) == 0 and _reg(dut, "wbin") == 0 and _reg(dut, "wgray") == 0
          and _reg(dut, "rgray_w1") == 0 and _reg(dut, "rgray_w2") == 0,
          f"wfull={int(dut.wfull.value)} wbin={_reg(dut, 'wbin')} wgray={_reg(dut, 'wgray')} "
          f"rgray_w1={_reg(dut, 'rgray_w1')} rgray_w2={_reg(dut, 'rgray_w2')}")

    # Write domain is held in reset across at least one wclk edge: still clear.
    await RisingEdge(dut.wclk)
    await Timer(1, unit="ns")
    wr_hold_ok = (int(dut.wfull.value) == 0 and _reg(dut, "wbin") == 0 and _reg(dut, "wgray") == 0)
    # Position strictly between rclk edges (rclk falling edge + 1 ns; this is
    # also never a wclk edge because 15+14k mod 4 is 1 or 3) and assert the
    # read-domain reset asynchronously: no clock edge in the observation window.
    await FallingEdge(dut.rclk)
    await Timer(1, unit="ns")
    dut.rrst_n.value = 0
    await Timer(1, unit="ps")
    check(f"{TAG}.rrst_async_clears_read_domain",
          int(dut.rempty.value) == 1 and _reg(dut, "rbin") == 0 and _reg(dut, "rgray") == 0
          and _reg(dut, "wgray_r1") == 0 and _reg(dut, "wgray_r2") == 0,
          f"rempty={int(dut.rempty.value)} rbin={_reg(dut, 'rbin')} rgray={_reg(dut, 'rgray')} "
          f"wgray_r1={_reg(dut, 'wgray_r1')} wgray_r2={_reg(dut, 'wgray_r2')}")

    # Hold both resets low across several edges; outputs stay at reset values.
    hold_ok = wr_hold_ok
    for _ in range(4):
        await RisingEdge(dut.wclk)
        await Timer(1, unit="ns")
        if int(dut.wfull.value) != 0 or _reg(dut, "wbin") != 0 or _reg(dut, "wgray") != 0:
            hold_ok = False
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        if int(dut.rempty.value) != 1 or _reg(dut, "rbin") != 0 or _reg(dut, "rgray") != 0:
            hold_ok = False
    check(f"{TAG}.reset_held_outputs_stay_reset", hold_ok, "write or read side left reset value while held")

    # Release resets asynchronously at arbitrary phase, then run fresh traffic.
    await FallingEdge(dut.wclk)
    await Timer(1, unit="ns")
    dut.wrst_n.value = 1
    dut.rrst_n.value = 1
    await Timer(2, unit="ns")
    check(f"{TAG}.flags_zero_after_reset_release",
          int(dut.wfull.value) == 0 and int(dut.rempty.value) == 1
          and _reg(dut, "wbin") == 0 and _reg(dut, "rbin") == 0,
          f"wfull={int(dut.wfull.value)} rempty={int(dut.rempty.value)} "
          f"wbin={_reg(dut, 'wbin')} rbin={_reg(dut, 'rbin')}")

    n2 = min(DEPTH, 5)
    vals2 = [rng.getrandbits(W) for _ in range(n2)]
    await FallingEdge(dut.wclk)
    dut.wpush.value = 1
    for v in vals2:
        dut.wdata.value = v
        await RisingEdge(dut.wclk)
        await Timer(1, unit="ns")
        await FallingEdge(dut.wclk)
    dut.wpush.value = 0
    ok2 = await wait_sig(dut.rempty, 0, dut.rclk, 30)
    got2 = []
    dut.rpop.value = 1
    for _ in range(n2):
        got2.append(int(dut.rdata.value))
        await RisingEdge(dut.rclk)
        await Timer(1, unit="ns")
        await FallingEdge(dut.rclk)
    dut.rpop.value = 0
    check(f"{TAG}.post_reset_fresh_order", ok2 and got2 == vals2,
          f"ok2={ok2} got2={got2} vals2={vals2}")
    report_sim_ns()
