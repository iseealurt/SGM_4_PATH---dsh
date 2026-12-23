"""P0 cocotb smoke tests: clock/reset/Timer, 256-bit AXI4 VIP both directions,
AXI-Lite master, and cocotbext-axi import/version checks.

Run via `python3 p0_smoke/run.py` from hw/soc/sim/cocotb (or `make p0`).
"""

from __future__ import annotations

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer
from cocotb.utils import get_sim_time

import cocotbext.axi
from cocotbext.axi import AxiBus, AxiLiteMaster, AxiMaster, AxiRam

import axi_vip

CLK_NS = 10  # 100 MHz
RST_CYCLES = 5


def _i32(sig) -> int:
    return int(sig.value)


async def _start(dut):
    """Start clock, assert reset low, wait for the reset state to settle."""
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    dut.rst_n.value = 0
    for _ in range(RST_CYCLES):
        await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


async def _release(dut):
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


async def _cycles(dut, n: int):
    for _ in range(n):
        await RisingEdge(dut.clk)
    await Timer(1, unit="ns")


def _lane_word(k: int) -> int:
    return 0xA500_0000 | (k & 0xF)


def _beat(k: int) -> int:
    return sum(_lane_word(k) << (32 * j) for j in range(8))


def _expected_bfm_bytes() -> bytes:
    out = bytearray()
    for k in range(8):
        out += _lane_word(k).to_bytes(4, "little") * 8
    return bytes(out)


@cocotb.test()
async def test_env_versions_and_import(dut):
    """cocotb 2.1.0 + cocotbext-axi 0.1.28 imports and factory surface."""
    assert cocotb.__version__ == "2.1.0", cocotb.__version__
    assert cocotbext.axi.__version__ == "0.1.28", cocotbext.axi.__version__
    for obj in (AxiBus, AxiMaster, AxiRam, AxiLiteMaster):
        assert obj is not None
    for name in ("attach_axi_ram", "attach_axi_master", "attach_axil_master", "AxiMonitor"):
        assert callable(getattr(axi_vip, name)), name
    # rst_n is still undriven ('Z') before the other tests assign it
    assert not dut.rst_n.value.is_resolvable
    cocotb.log.info("P0 env: cocotb=%s cocotbext-axi=%s", cocotb.__version__,
                    cocotbext.axi.__version__)


@cocotb.test()
async def test_clock_reset_counter(dut):
    """Clock (10 ns period), async active-low reset, free-running counter, Timer."""
    await _start(dut)
    assert _i32(dut.counter) == 0
    assert dut.counter.value.is_resolvable
    assert all(b in "01" for b in str(dut.counter.value))  # no X/Z bits
    # counter stays 0 while reset is asserted
    for _ in range(3):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        assert _i32(dut.counter) == 0

    # release reset: counter must increment by exactly 1 per rising clock edge
    t0 = float(get_sim_time("ns"))
    await _release(dut)
    assert _i32(dut.counter) == 1, _i32(dut.counter)
    for i in range(2, 22):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        c = _i32(dut.counter)
        assert c == i, f"counter expected {i}, got {c}"
    t1 = float(get_sim_time("ns"))
    delta = t1 - t0
    assert 200.0 <= delta <= 211.0, f"20 clocks should take ~200 ns, measured {delta} ns"
    # Timer accuracy at 1 ps precision
    ta = float(get_sim_time("ns"))
    await Timer(123.456, unit="ns")
    tb = float(get_sim_time("ns"))
    assert abs((tb - ta) - 123.456) < 1e-3, (tb - ta)
    # async reset mid-count clears the counter immediately
    dut.rst_n.value = 0
    await Timer(1, unit="ns")
    assert _i32(dut.counter) == 0
    # ... and it stays 0 across more clocks
    await _cycles(dut, 3)
    assert _i32(dut.counter) == 0
    cocotb.log.info("clock/reset/counter OK: 20 clocks = %.0f ns, 123.456 ns Timer exact", delta)


@cocotb.test()
async def test_axi_ram_256bit_dut_master(dut):
    """DUT 256-bit/30-bit AXI4 master -> cocotbext-axi AxiRam + AxiMonitor."""
    await _start(dut)
    ram = axi_vip.attach_axi_ram(dut, dut.clk, "m_axi", reset=dut.rst_n, monitor=True)
    mon = ram.axi_monitor
    await _cycles(dut, 2)
    await _release(dut)

    done = False
    for _ in range(3000):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        if _i32(dut.axi_rd_done) == 1:
            done = True
            break
    assert done, "AXI master BFM did not finish its write+read bursts"
    assert _i32(dut.axi_err) == 0, "DUT BFM reported AXI error (see monitor errors: %r)" % (mon.errors,)
    assert _i32(dut.axi_wr_done) == 1
    assert mon.errors == [], mon.errors

    # 1) memory content seen by AxiRam: 8 beats * 32 bytes at 0x100
    exp_bytes = _expected_bfm_bytes()
    got = bytes(ram.read(0x100, 256))
    assert got == exp_bytes, f"AxiRam content mismatch:\n got={got[:32].hex()}\n exp={exp_bytes[:32].hex()}"
    # untouched neighbour words stay zero
    assert bytes(ram.read(0x000, 32)) == bytes(32)
    assert bytes(ram.read(0x300, 32)) == bytes(32)

    # 2) monitor records (AWLEN=7, AWSIZE=5, INCR, ID 0x11, WSTRB all ones)
    assert len(mon.write_bursts) == 1, mon.write_bursts
    wb = mon.write_bursts[0]
    assert wb["addr"] == 0x100 and wb["len"] == 7 and wb["size"] == 5
    assert wb["burst"] == 1 and wb["id"] == 0x11
    assert wb["beats"] == [_beat(k) for k in range(8)]
    assert wb["strb"] == [0xFFFF_FFFF] * 8
    assert wb["bid"] == 0x11 and wb["bresp"] == 0
    assert len(mon.read_bursts) == 1, mon.read_bursts
    rb = mon.read_bursts[0]
    assert rb["addr"] == 0x100 and rb["len"] == 7 and rb["size"] == 5
    assert rb["burst"] == 1 and rb["id"] == 0x22
    assert rb["beats"] == [_beat(k) for k in range(8)]
    assert rb["rid"] == 0x22 and rb["rresp"] == 0
    assert mon.aw_count == 1 and mon.wbeat_count == 8 and mon.b_count == 1
    assert mon.ar_count == 1 and mon.rbeat_count == 8

    # 3) AxiRam host-side write/read API (byte addressed) still independent
    pat = bytes((i * 7 + 1) & 0xFF for i in range(64))
    ram.write(0x200, pat)
    assert bytes(ram.read(0x200, 64)) == pat
    cocotb.log.info("AxiRam 256-bit: 1 AW burst (len=7) + 1 AR burst (len=7) verified, "
                    "%d bytes at 0x100 match", len(exp_bytes))


@cocotb.test()
async def test_axi_master_and_axil_master(dut):
    """cocotbext AxiMaster (256-bit) -> DUT AXI4 slave RAM; AxiLiteMaster -> DUT CSRs."""
    await _start(dut)
    master = axi_vip.attach_axi_master(dut, dut.clk, "s_axi", reset=dut.rst_n)
    axil = axi_vip.attach_axil_master(dut, dut.clk, "s_axil", reset=dut.rst_n)
    mon = axi_vip.AxiMonitor(dut, dut.clk, "s_axi", reset=dut.rst_n)
    cocotb.start_soon(mon.run())
    await _cycles(dut, 2)
    await _release(dut)
    await _cycles(dut, 3)

    rng = random.Random(0xC0FFEE)
    # 2-beat burst write (64 B = 2 x 256-bit beats) + read back
    data = rng.randbytes(64)
    await master.write(0x40, data)
    got = bytes(await master.read(0x40, 64))
    assert got == data, f"AxiMaster 256-bit write/read mismatch: {got[:32].hex()} vs {data[:32].hex()}"
    # 1-beat burst at a different address (no overlap)
    data2 = rng.randbytes(32)
    await master.write(0x80, data2)
    assert bytes(await master.read(0x80, 32)) == data2
    # the first 64 B block is unchanged by the second write
    assert bytes(await master.read(0x40, 64)) == data
    # single beat partial wr (byte read API) roundtrip
    await master.write(0x120, b"hello p0")
    assert bytes(await master.read(0x120, 8)) == b"hello p0"

    # AXI-Lite CSR access
    await axil.write(0x00, (0xDEADBEEF).to_bytes(4, "little"))
    v = int.from_bytes(await axil.read(0x00, 4), "little")
    assert v == 0xDEADBEEF, hex(v)
    await axil.write(0x00, (0x11223344).to_bytes(4, "little"))
    assert int.from_bytes(await axil.read(0x00, 4), "little") == 0x11223344
    magic = int.from_bytes(await axil.read(0x08, 4), "little")
    assert magic == 0x5A5A1234, hex(magic)
    # RO counter register advances (free-running) and ignores writes
    c1 = int.from_bytes(await axil.read(0x04, 4), "little")
    await axil.write(0x04, (0).to_bytes(4, "little"))
    c2 = int.from_bytes(await axil.read(0x04, 4), "little")
    assert c2 > c1, (c1, c2)
    # unmapped read returns the DEAD_0000 | addr pattern
    un = int.from_bytes(await axil.read(0x24, 4), "little")
    assert un == 0xDEAD0024, hex(un)

    await _cycles(dut, 5)
    assert mon.errors == [], mon.errors
    # write bursts: 64B (len=1), 32B (len=0), 8B (len=0); read bursts: 64B, 32B, 64B, 8B
    assert len(mon.write_bursts) >= 3, len(mon.write_bursts)
    assert len(mon.read_bursts) >= 4, len(mon.read_bursts)
    assert mon.write_bursts[0]["len"] == 1 and mon.write_bursts[0]["addr"] == 0x40
    assert mon.write_bursts[0]["beats"][0] == int.from_bytes(data[:32], "little")
    assert mon.write_bursts[0]["beats"][1] == int.from_bytes(data[32:], "little")
    assert mon.read_bursts[0]["len"] == 1 and mon.read_bursts[0]["beats"][0] == int.from_bytes(data[:32], "little")

    # synchronous reset clears the free-running counter and keeps working afterwards
    dut.rst_n.value = 0
    await Timer(1, unit="ns")
    assert _i32(dut.counter) == 0
    dut.rst_n.value = 1
    await _cycles(dut, 3)
    assert _i32(dut.counter) >= 1
    cocotb.log.info("AxiMaster 256-bit: 3 writes / 4 reads OK; AxiLiteMaster CSRs OK; monitor errors=0")


@cocotb.test()
async def test_explicit_mapping_wiring(dut):
    """Explicit signal mapping (canonical -> DUT attribute names) for AXI4 and AXI-Lite."""
    await _start(dut)
    axi_map = {k: f"s_axi_{k}" for k in axi_vip._AXI_MAPPING_KEYS}
    axil_map = {k: f"s_axil_{k}" for k in axi_vip._AXIL_MAPPING_KEYS}
    master = axi_vip.attach_axi_master(dut, dut.clk, mapping=axi_map, reset=dut.rst_n)
    axil = axi_vip.attach_axil_master(dut, dut.clk, mapping=axil_map, reset=dut.rst_n)
    await _cycles(dut, 2)
    await _release(dut)
    await _cycles(dut, 2)

    data = bytes((i * 13 + 5) & 0xFF for i in range(32))
    await master.write(0x140, data)
    assert bytes(await master.read(0x140, 32)) == data
    await axil.write(0x00, (0xCAFEBABE).to_bytes(4, "little"))
    assert int.from_bytes(await axil.read(0x00, 4), "little") == 0xCAFEBABE
    cocotb.log.info("explicit mapping wiring OK (AXI4 256-bit write/read + AXI-Lite CSR)")
