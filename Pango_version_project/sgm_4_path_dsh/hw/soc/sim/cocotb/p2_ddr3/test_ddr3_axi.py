"""P2 DDR3 controller IP (HMIC_S v1.16a ddr3_std) AXI4 tests -- cocotb 2.1.0.

===============================================================================
STATUS: SKELETON, NOT EXECUTED.  NOTHING IN THIS FILE HAS BEEN RUN AGAINST THE
REAL ddr3_std IP AND NO RESULT HERE IS A PASS.
===============================================================================
S0 on this machine was NO-GO: 88/92 IP sources are IEEE-1735 encrypted .vp
files and Icarus 12.0 / Verilator 5.020 reject them (see reports/p2_s0/
S0_FEASIBILITY.md and S0_RESULT.txt).  The only implemented tests are
``test_a12_reset_init_status`` and ``test_a01_single_beat_write_read``; they
are written for a future authorised run (licensed simulator that can decrypt
the vendor files, or decrypted sources).  A2-A11 and A13-A15 are explicit
``@cocotb.test(skip=True)`` placeholders that describe the planned checks from
SIM_PLAN.md v2.1 section 6.3.  They are skipped and must be implemented and
executed before any result column may be filled.

Tests only run when the runner sets P2_DDR3_S0_GO=1 after a successful build
of the real IP (run.py does that); a direct invocation without it fails
immediately with "UNEXECUTED" rather than pretending to pass.
===============================================================================
"""
from __future__ import annotations

import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
from cocotb.utils import get_sim_time

import axi_vip  # cocotb/lib/axi_vip.py (PYTHONPATH is set by run.py)

# Gate: set by run.py only when the real IP compiled and S0 smoke is allowed to run.
S0_GO_GATE = os.environ.get("P2_DDR3_S0_GO", "0") == "1"

REF_CLK_PERIOD_NS = 8.0            # 125 MHz
INIT_TIMEOUT_NS = float(os.environ.get("P2_DDR3_INIT_TIMEOUT_NS", "10000000"))
DATA_BYTES = 32                    # 256-bit AXI beat
DEFAULT_ADDR = 0x0000_0100         # 256-bit aligned, inside the lowest 4 KiB page
DEFAULT_PAYLOAD = bytes((0xA5 ^ (i * 7 + 3)) & 0xFF for i in range(DATA_BYTES))

# A1-A15 matrix (SIM_PLAN.md v2.1 section 6.3) and honest implementation state.
TEST_MATRIX = {
    "A1":  ("test_a01_single_beat_write_read", "IMPLEMENTED (not executed: S0 NO-GO)"),
    "A2":  ("test_a02_burst_length_sweep", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A3":  ("test_a03_burst_type", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A4":  ("test_a04_axsize", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A5":  ("test_a05_alignment_4kb", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A6":  ("test_a06_wstrb", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A7":  ("test_a07_aw_w_independence", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A8":  ("test_a08_b_channel", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A9":  ("test_a09_ar_r_channel", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A10": ("test_a10_id_semantics", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A11": ("test_a11_random_stress", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A12": ("test_a12_reset_init_status", "IMPLEMENTED (not executed: S0 NO-GO)"),
    "A13": ("test_a13_address_space_bounds", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A14": ("test_a14_throughput_latency", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
    "A15": ("test_a15_interconnect_arbitration", "PLACEHOLDER / NOT IMPLEMENTED / NOT EXECUTED"),
}


def _ival(sig):
    """Return int value or None when the signal has X/Z bits."""
    try:
        if not sig.value.is_resolvable:
            return None
        return int(sig.value)
    except (ValueError, AttributeError):
        return None


async def _start_ref_clk_and_release_reset(dut):
    """Drive ref_clk 125 MHz with cocotb Clock; assert then release resetn.

    core_clk is an OUTPUT of the IP and is never driven here.
    """
    cocotb.start_soon(Clock(dut.ref_clk, REF_CLK_PERIOD_NS, unit="ns").start())
    dut.resetn.value = 0
    for _ in range(8):
        await RisingEdge(dut.ref_clk)
    dut.resetn.value = 1
    cocotb.log.info("ref_clk started (125 MHz), resetn released at %.1f ns",
                    float(get_sim_time("ns")))


async def _wait_init_done(dut):
    """Poll on ref_clk until ddr_init_done==1 (or INIT_TIMEOUT_NS expires).

    Returns (init_done_seen, elapsed_ns, saw_core_clk_toggle, lock_vals).
    """
    t0_ns = float(get_sim_time("ns"))
    deadline_ns = t0_ns + INIT_TIMEOUT_NS
    prev_core = _ival(dut.core_clk)
    core_toggled = False
    while float(get_sim_time("ns")) < deadline_ns:
        await RisingEdge(dut.ref_clk)
        cur_core = _ival(dut.core_clk)
        if cur_core is not None and prev_core is not None and cur_core != prev_core:
            core_toggled = True
        prev_core = cur_core
        if _ival(dut.ddr_init_done) == 1:
            elapsed = float(get_sim_time("ns")) - t0_ns
            locks = {n: _ival(getattr(dut, n)) for n in
                     ("pll_lock", "phy_pll_lock", "gpll_lock", "rst_gpll_lock", "ddrphy_cpd_lock")}
            cocotb.log.info("ddr_init_done=1 after %.1f ns (%d ref_clk cycles); locks=%s",
                            elapsed, int(elapsed / REF_CLK_PERIOD_NS), locks)
            return True, elapsed, core_toggled, locks
    elapsed = float(get_sim_time("ns")) - t0_ns
    return False, elapsed, core_toggled, {}


@cocotb.test()
async def test_a12_reset_init_status(dut):
    """A12 (reset/init, implemented for future authorised run -- NOT EXECUTED).

    Planned checks: ref_clk 125 MHz from cocotb; resetn low->high; wait for
    ddr_init_done=1 within P2_DDR3_INIT_TIMEOUT_NS (default 10 ms sim time);
    pll_lock/gpll_lock asserted; core_clk toggles; record init timing.  A12's
    mem_rst_n/cke/ck power-up sequence checks and post-reset read/write are
    still TODO (see S0_FEASIBILITY.md open items).
    """
    assert S0_GO_GATE, (
        "UNEXECUTED: S0=NO-GO on this machine (encrypted IP, no licensed simulator). "
        "This test has never run; it only runs when run.py sets P2_DDR3_S0_GO=1 "
        "after a successful real-IP build.")
    await _start_ref_clk_and_release_reset(dut)
    ok, elapsed, core_toggled, locks = await _wait_init_done(dut)
    assert ok, f"ddr_init_done not seen within {INIT_TIMEOUT_NS} ns"
    assert core_toggled, "core_clk never toggled after reset release"
    assert locks.get("pll_lock") == 1, f"pll_lock={locks}"
    assert locks.get("gpll_lock") == 1, f"gpll_lock={locks}"


@cocotb.test()
async def test_a01_single_beat_write_read(dut):
    """A1 (1-beat 256-bit write + read, implemented for future run -- NOT EXECUTED).

    AWLEN=0/AWSIZE=5/INCR + WSTRB all ones + 1 W beat with WLAST, then ARLEN=0
    same address.  Checks read data == written data and BRESP/RRESP=OKAY,
    BID/RID=AWID/ARID through cocotbext-axi AxiMaster + AxiMonitor and a
    Python golden word.  SoC IDs 0..7 and larger lengths are covered by the
    unexecuted A2/A9/A10 placeholders.
    """
    assert S0_GO_GATE, (
        "UNEXECUTED: S0=NO-GO on this machine (encrypted IP, no licensed simulator). "
        "This test has never run; it only runs when run.py sets P2_DDR3_S0_GO=1 "
        "after a successful real-IP build.")
    await _start_ref_clk_and_release_reset(dut)
    ok, _elapsed, _core_toggled, _locks = await _wait_init_done(dut)
    assert ok, f"ddr_init_done not seen within {INIT_TIMEOUT_NS} ns"

    master = axi_vip.attach_axi_master(dut, dut.core_clk, prefix="axi", reset=dut.resetn)
    mon = axi_vip.AxiMonitor(dut, dut.core_clk, prefix="axi", reset=dut.resetn)
    cocotb.start_soon(mon.run())

    # Golden memory: one 256-bit word (little-endian byte -> 256-bit word, as
    # cocotbext-axi/AxiMonitor number beats).
    golden = {DEFAULT_ADDR: int.from_bytes(DEFAULT_PAYLOAD, "little")}

    await master.write(DEFAULT_ADDR, DEFAULT_PAYLOAD)
    got = bytes(await master.read(DEFAULT_ADDR, DATA_BYTES))

    assert got == DEFAULT_PAYLOAD, (
        f"A1 read mismatch at 0x{DEFAULT_ADDR:x}: got={got.hex()} exp={DEFAULT_PAYLOAD.hex()}")
    assert int.from_bytes(got, "little") == golden[DEFAULT_ADDR]
    assert mon.errors == [], mon.errors
    assert len(mon.write_bursts) == 1, mon.write_bursts
    wb = mon.write_bursts[0]
    assert wb["addr"] == DEFAULT_ADDR and wb["len"] == 0 and wb["size"] == 5
    assert wb["burst"] == 1 and wb["id"] == 0
    assert wb["beats"] == [golden[DEFAULT_ADDR]]
    assert wb["strb"] == [0xFFFF_FFFF]
    assert wb["bid"] == 0 and wb["bresp"] == 0
    assert len(mon.read_bursts) == 1, mon.read_bursts
    rb = mon.read_bursts[0]
    assert rb["addr"] == DEFAULT_ADDR and rb["len"] == 0 and rb["size"] == 5
    assert rb["burst"] == 1 and rb["id"] == 0
    assert rb["beats"] == [golden[DEFAULT_ADDR]]
    assert rb["rid"] == 0 and rb["rresp"] == 0
    cocotb.log.info("A1 1-beat write/read at 0x%x OK (this path only runs on a GO build)",
                    DEFAULT_ADDR)


def _placeholder(name: str):
    """Decorated placeholder: reported as skipped by cocotb, never as PASS."""
    raise NotImplementedError(
        f"{name}: PLACEHOLDER only -- NOT IMPLEMENTED and NOT EXECUTED. "
        "S0=NO-GO (encrypted ddr3_std IP); implement and run on an authorised simulator.")


@cocotb.test(skip=True)
async def test_a02_burst_length_sweep(dut):
    """A2 -- PLACEHOLDER / NOT EXECUTED. Planned: LEN in {0,1,2,3,4,7,8,15,16,31,32,63,64,127,128,255}; address increment within a burst; readback vs golden; RLAST position; record internal split/max support."""
    _placeholder("A2")


@cocotb.test(skip=True)
async def test_a03_burst_type(dut):
    """A3 -- PLACEHOLDER / NOT EXECUTED. Planned: INCR(01) normal; FIXED(00)/WRAP(10)/reserved(11) one transaction each; record response/behaviour and that existing data is not corrupted."""
    _placeholder("A3")


@cocotb.test(skip=True)
async def test_a04_axsize(dut):
    """A4 -- PLACEHOLDER / NOT EXECUTED. Planned: size=5 (32B) normal; size 0..4 tried; record narrow-transfer behaviour (SLVERR/alignment/unsupported)."""
    _placeholder("A4")


@cocotb.test(skip=True)
async def test_a05_alignment_4kb(dut):
    """A5 -- PLACEHOLDER / NOT EXECUTED. Planned: 32B-aligned normal; unaligned address; burst crossing 4 KiB (AXI4-illegal master request) -> record response/data; confirm SoC does not issue such bursts."""
    _placeholder("A5")


@cocotb.test(skip=True)
async def test_a06_wstrb(dut):
    """A6 -- PLACEHOLDER / NOT EXECUTED. Planned: WSTRB all-ones, all-zero, single-byte, half-word, random 32-bit masks; write then readback; only strobe=1 bytes change; readback matches golden."""
    _placeholder("A6")


@cocotb.test(skip=True)
async def test_a07_aw_w_independence(dut):
    """A7 -- PLACEHOLDER / NOT EXECUTED. Planned: AW before W; W before AW (if buffered); multiple AW then W in order; random awready/wready back-pressure; WLAST position check; no drop/duplicate, ordering kept."""
    _placeholder("A7")


@cocotb.test(skip=True)
async def test_a08_b_channel(dut):
    """A8 -- PLACEHOLDER / NOT EXECUTED. Planned: random/long bready delay with multiple writes; BID matches AWID; BRESP=OKAY; exactly one B per write; no loss under back-pressure."""
    _placeholder("A8")


@cocotb.test(skip=True)
async def test_a09_ar_r_channel(dut):
    """A9 -- PLACEHOLDER / NOT EXECUTED. Planned: multiple outstanding AR; random rready back-pressure; RLAST/RID/RRESP; different-ID return order; beats per AR == ARLEN+1; data matches write golden."""
    _placeholder("A9")


@cocotb.test(skip=True)
async def test_a10_id_semantics(dut):
    """A10 -- PLACEHOLDER / NOT EXECUTED. Planned: AWID/ARID in {0x00,0x01,0x7F,0xFF} and concurrent IDs (including SoC 0..7); same-ID ordering (write-then-read same address); read-then-write; verify data/ID matching."""
    _placeholder("A10")


@cocotb.test(skip=True)
async def test_a11_random_stress(dut):
    """A11 -- PLACEHOLDER / NOT EXECUTED. Planned: fixed-seed 5k-10k random read/write transactions (random LEN/SIZE=5/WSTRB/address/ID and valid/ready delays) against a Python golden memory; all data match, no protocol violations, no deadlock (timeout)."""
    _placeholder("A11")


@cocotb.test(skip=True)
async def test_a13_address_space_bounds(dut):
    """A13 -- PLACEHOLDER / NOT EXECUTED. Planned: lowest address 0x0, highest usable 1 GiB top (32B aligned), bursts across row/bank boundaries, out-of-range addresses -> record behaviour (DECERR/SLVERR/wrap) and verify legal region is not corrupted."""
    _placeholder("A13")


@cocotb.test(skip=True)
async def test_a14_throughput_latency(dut):
    """A14 -- PLACEHOLDER / NOT EXECUTED. Planned: back-to-back bulk reads (ARLEN=15/255, rready=1) and writes (AWLEN=15/255); measure words/cycle and MB/s plus single-read latency; compare with DDR3 1000 Mbps x 32 bit ~= 4 GB/s theoretical; record only, not sign-off."""
    _placeholder("A14")


@cocotb.test(skip=True)
async def test_a15_interconnect_arbitration(dut):
    """A15 -- PLACEHOLDER / NOT EXECUTED (optional; interconnect, not IP). Planned: axi_interconnect (8 masters, verilog-axi) + DDR model; concurrent different-ID reads/writes per-master golden memories; data integrity, RID routing, no starvation."""
    _placeholder("A15")
