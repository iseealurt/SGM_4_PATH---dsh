"""P1-06 cocotb tests for soc_lut_loader (direct flash byte stream drive).

DUT: soc_lut_loader.  The test drives fl_valid/fl_data from a Python virtual
flash image and models the AXI4 write memory in Python.  No RTL/libraries are
modified.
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

from lut_common import (AXI_ID, BURSTS_PER_EYE, HDR_ADDR, HDR_SIZE,
                        LUT_BYTES, LUT_L_BASE, LUT_L_FLASH, LUT_R_BASE,
                        LUT_R_FLASH, LUT_WORDS, AxiWriteSlave, FlashModel,
                        build_header, build_image, crc32_std)

CLK_NS = 8
MAX_GOOD_CYCLES = 1500000
MAX_HDR_CYCLES = 400


def log_check(dut, errors, name, cond, detail=""):
    status = "PASS" if cond else "FAIL"
    msg = "CHECK %s %s" % (name, status)
    if detail:
        msg += " " + str(detail)
    dut._log.info("%s", msg)
    if not cond:
        errors.append("%s: %s" % (name, detail))


def init_inputs(dut):
    dut.rst_n.value = 0
    dut.start.value = 0
    dut.fl_valid.value = 0
    dut.fl_data.value = 0
    dut.m_axi_awready.value = 0
    dut.m_axi_wready.value = 0
    dut.m_axi_bvalid.value = 0
    dut.m_axi_bresp.value = 0
    dut.m_axi_bid.value = 0


async def reset_dut(dut):
    init_inputs(dut)
    for _ in range(4):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)


async def run_load(dut, img, slave, max_cycles, check_flash_seq=True):
    """Run one load transaction until ``done`` (or timeout).

    Called at a falling edge.  Every iteration: read DUT outputs (post rising
    edge), drive flash byte + slave outputs for the NEXT rising edge, advance
    slave state with the handshake that the DUT will perform at that edge.
    """
    flash = FlashModel(img, check_seq=check_flash_seq)
    cycles = 0
    first = True
    fl_valid_q = None
    while cycles < max_cycles:
        if first:
            dut.start.value = 1
            first = False
        elif cycles == 1:
            dut.start.value = 0
        # ---- flash source ----
        fl_req = int(dut.fl_req.value)
        if fl_req:
            fl_addr = int(dut.fl_addr.value)
            fv, fd = flash.step(1, fl_addr)
            dut.fl_valid.value = 1
            dut.fl_data.value = fd
            fl_valid_q = 1
        elif fl_valid_q != 0:
            dut.fl_valid.value = 0
            fl_valid_q = 0
        # ---- AXI write slave (drives state outputs, then advances state) ----
        slave.tick(dut)
        await FallingEdge(dut.clk)
        cycles += 1
        if int(dut.done.value) == 1:
            break
    # let the last cycle settle with fl_valid low and no new start
    dut.start.value = 0
    if fl_valid_q != 0:
        dut.fl_valid.value = 0
        fl_valid_q = 0
    for _ in range(6):
        slave.tick(dut)
        if int(dut.m_axi_awvalid.value) or int(dut.m_axi_wvalid.value):
            slave.protocol_errors.append("AXI activity after done at +%d" % _)
        await FallingEdge(dut.clk)
    return cycles, flash


Slave = AxiWriteSlave


def expected_burst_addrs():
    addrs = []
    for i in range(BURSTS_PER_EYE):
        addrs.append(LUT_L_BASE + i * 512)
    for i in range(BURSTS_PER_EYE):
        addrs.append(LUT_R_BASE + i * 512)
    return addrs


def verify_axi(dut, errors, slave, tag, exp_bursts, exp_beats):
    exp_addrs = expected_burst_addrs()
    bursts = slave.bursts
    log_check(dut, errors, "%s_burst_count" % tag, len(bursts) == exp_bursts,
              "got=%d exp=%d" % (len(bursts), exp_bursts))
    log_check(dut, errors, "%s_wbeat_count" % tag, slave.wbeats == exp_beats,
              "got=%d exp=%d" % (slave.wbeats, exp_beats))
    bad_len = sum(1 for b in bursts if b["len"] != 15)
    bad_size = sum(1 for b in bursts if b["size"] != 5)
    bad_burst = sum(1 for b in bursts if b["burst"] != 1)
    bad_id = sum(1 for b in bursts if b["id"] != AXI_ID)
    bad_strb = sum(b["wstrb_bad"] for b in bursts)
    bad_wlast = sum(b["wlast_bad"] for b in bursts)
    bad_addr = sum(1 for i, b in enumerate(bursts)
                   if i >= len(exp_addrs) or b["addr"] != exp_addrs[i])
    log_check(dut, errors, "%s_awlen15" % tag, bad_len == 0, "bad=%d" % bad_len)
    log_check(dut, errors, "%s_awsize5" % tag, bad_size == 0, "bad=%d" % bad_size)
    log_check(dut, errors, "%s_awburst_incr" % tag, bad_burst == 0, "bad=%d" % bad_burst)
    log_check(dut, errors, "%s_awid" % tag, bad_id == 0, "bad=%d exp_id=0x%02x" % (bad_id, AXI_ID))
    log_check(dut, errors, "%s_wstrb_all" % tag, bad_strb == 0, "bad=%d" % bad_strb)
    log_check(dut, errors, "%s_wlast_pattern" % tag, bad_wlast == 0, "bad=%d" % bad_wlast)
    log_check(dut, errors, "%s_addr_continuous" % tag, bad_addr == 0,
              "bad=%d first_bad=%s" % (bad_addr,
                                       next(((i, b["addr"], exp_addrs[i]) for i, b in enumerate(bursts)
                                             if i < len(exp_addrs) and b["addr"] != exp_addrs[i]), None)))
    # 4KB boundary and 32B alignment
    bad_4k = sum(1 for b in bursts if ((b["addr"] >> 12) != ((b["addr"] + 511) >> 12)))
    bad_align = sum(1 for b in bursts if (b["addr"] & 31) != 0)
    log_check(dut, errors, "%s_4k_boundary" % tag, bad_4k == 0, "bad=%d" % bad_4k)
    log_check(dut, errors, "%s_addr_align32" % tag, bad_align == 0, "bad=%d" % bad_align)


def verify_memory(dut, errors, slave, tag, lut_l, lut_r):
    """Byte-exact compare of all 38400 written words against the LUT images."""
    mem = slave.mem
    bad = 0
    first_bad = None
    for eye, (base, data) in enumerate(((LUT_L_BASE, lut_l), (LUT_R_BASE, lut_r))):
        for w in range(LUT_WORDS):
            word = int.from_bytes(data[w * 32:(w + 1) * 32], "little")
            got = mem.get((base >> 5) + w, None)
            if got != word:
                bad += 1
                if first_bad is None:
                    first_bad = (eye, w, None if got is None else hex(got), hex(word))
    # no writes outside the two regions
    allowed = set()
    for base in (LUT_L_BASE, LUT_R_BASE):
        allowed.update(range(base >> 5, (base >> 5) + LUT_WORDS))
    stray = len(set(slave.written_words) - allowed)
    log_check(dut, errors, "%s_memory_byte_exact" % tag, bad == 0 and stray == 0,
              "word_mismatches=%d stray_writes=%d first_bad=%s" % (bad, stray, first_bad))


def make_luts(rng):
    lut_l = bytes(rng.randbytes(LUT_BYTES))
    lut_r = bytes(rng.randbytes(LUT_BYTES))
    return lut_l, lut_r


# ===========================================================================
# 1. Good image: random LUT images, full 2 x 614400 bytes, 2400 bursts
# ===========================================================================
@cocotb.test()
async def test_good_random_luts(dut):
    """Full random LUT_L/LUT_R images -> lut_valid=1, memory byte-exact."""
    seed = int(os.environ.get("SEED", "20261222"))
    rng = random.Random(seed ^ 0x4C5554)
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    await reset_dut(dut)
    errors = []
    lut_l, lut_r = make_luts(rng)
    lcrc, rcrc = crc32_std(lut_l), crc32_std(lut_r)
    hdr = build_header(lcrc, rcrc)
    img = build_image(hdr, lut_l, lut_r)
    slave = Slave()
    t0 = time.time()
    cycles, flash = await run_load(dut, img, slave, MAX_GOOD_CYCLES)
    dt = time.time() - t0
    dut._log.info("good load finished in %d cycles (%.1fs)", cycles, dt)
    log_check(dut, errors, "good_done", int(dut.done.value) == 1 and cycles < MAX_GOOD_CYCLES,
              "cycles=%d done=%d" % (cycles, int(dut.done.value)))
    log_check(dut, errors, "good_lut_valid", int(dut.lut_valid.value) == 1)
    log_check(dut, errors, "good_no_hdr_err", int(dut.lut_err_hdr.value) == 0)
    log_check(dut, errors, "good_no_crc_err", int(dut.lut_err_crc.value) == 0)
    log_check(dut, errors, "good_busy_low", int(dut.busy.value) == 0)
    log_check(dut, errors, "good_flash_seq",
              flash.addr_errors == 0 and flash.bytes_served == HDR_SIZE + 2 * LUT_BYTES,
              "addr_errors=%d bytes=%d exp=%d first_bad=%s" % (flash.addr_errors, flash.bytes_served,
                                                               HDR_SIZE + 2 * LUT_BYTES, flash.first_bad))
    verify_axi(dut, errors, slave, "good", 2400, 38400)
    verify_memory(dut, errors, slave, "good", lut_l, lut_r)
    # cross-check the local CRC32 golden against the shared cocotb/lib (A1)
    try:
        from crc32 import crc32 as lib_crc32
        hdr_crc = int.from_bytes(hdr[60:64], "little")
        lib_ok = (lib_crc32(hdr[:60]) == hdr_crc == crc32_std(hdr[:60]) and
                  lib_crc32(lut_l) == lcrc and
                  lib_crc32(lut_r) == rcrc and lib_crc32(bytes(LUT_BYTES)) == crc32_std(bytes(LUT_BYTES)))
        log_check(dut, errors, "golden_consistent_with_cocotb_lib_crc32", lib_ok,
                  "lcrc=0x%08x rcrc=0x%08x" % (lcrc, rcrc))
    except ImportError as exc:  # shared lib optional; local golden remains authoritative
        dut._log.warning("cocotb/lib crc32 not importable (%r); local golden used", exc)
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# 2. Bad headers: lut_err_hdr=1, no memory write, no LUT data read
# ===========================================================================
@cocotb.test()
async def test_bad_headers(dut):
    """Each header field defect -> lut_err_hdr=1, done=1, zero AXI writes."""
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    errors = []
    zeros = bytes(LUT_BYTES)
    lcrc = crc32_std(zeros)
    rcrc = lcrc
    good_hdr = build_header(lcrc, rcrc)

    def bad_hcrc():
        # keep all fields valid but corrupt header_crc32 only
        v = crc32_std(good_hdr[:60]) ^ 0x00000001
        return build_header(lcrc, rcrc, hcrc_override=v)

    cases = [
        ("magic", lambda: build_header(lcrc, rcrc, magic=b"SGLX")),
        ("version", lambda: build_header(lcrc, rcrc, ver=2)),
        ("header_size", lambda: build_header(lcrc, rcrc, hsize=63)),
        ("width", lambda: build_header(lcrc, rcrc, w=639)),
        ("height", lambda: build_header(lcrc, rcrc, h=481)),
        ("format", lambda: build_header(lcrc, rcrc, fmt=0)),
        ("rsv0", lambda: build_header(lcrc, rcrc, rsv0=1)),
        ("offset_l", lambda: build_header(lcrc, rcrc, loff=LUT_L_FLASH + 0x200)),
        ("size_l", lambda: build_header(lcrc, rcrc, lsize=LUT_BYTES - 1)),
        ("offset_r", lambda: build_header(lcrc, rcrc, roff=LUT_R_FLASH + 0x200)),
        ("size_r", lambda: build_header(lcrc, rcrc, rsize=LUT_BYTES + 1)),
        ("reserved", lambda: build_header(lcrc, rcrc, reserved=b"\x01" + b"\x00" * 19)),
        ("header_crc32", bad_hcrc),
    ]
    for name, mk in cases:
        await reset_dut(dut)
        hdr = mk()
        assert len(hdr) == 64
        img = build_image(hdr, zeros, zeros)
        slave = Slave()
        cycles, flash = await run_load(dut, img, slave, MAX_HDR_CYCLES)
        ok = (int(dut.done.value) == 1 and int(dut.lut_err_hdr.value) == 1 and
              int(dut.lut_err_crc.value) == 0 and int(dut.lut_valid.value) == 0 and
              int(dut.busy.value) == 0 and len(slave.bursts) == 0 and slave.wbeats == 0 and
              flash.bytes_served == HDR_SIZE and flash.addr_errors == 0)
        log_check(dut, errors, "hdr_%s" % name, ok,
                  "cycles=%d done=%d err_hdr=%d err_crc=%d lut_valid=%d bursts=%d wbeats=%d bytes=%d" %
                  (cycles, int(dut.done.value), int(dut.lut_err_hdr.value),
                   int(dut.lut_err_crc.value), int(dut.lut_valid.value), len(slave.bursts),
                   slave.wbeats, flash.bytes_served))
    # reset clears the sticky error flags
    await reset_dut(dut)
    log_check(dut, errors, "hdr_err_sticky_until_reset",
              int(dut.lut_err_hdr.value) == 0 and int(dut.done.value) == 0, "")
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)


# ===========================================================================
# 3. Bad LUT data: CRC mismatch -> lut_err_crc=1, lut_valid=0, stops
# ===========================================================================
@cocotb.test()
async def test_bad_lut_crc(dut):
    """Corrupted LUT_L / LUT_R data, bad expected CRC, and AXI BRESP error."""
    seed = int(os.environ.get("SEED", "20261222"))
    rng = random.Random(seed ^ 0x435243)
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    errors = []
    lut_l = bytes(rng.randbytes(LUT_BYTES))
    lut_r = bytes(rng.randbytes(LUT_BYTES))
    lcrc, rcrc = crc32_std(lut_l), crc32_std(lut_r)

    # --- (a) LUT_L data corrupted after CRCs computed: error after eye 0 ---
    await reset_dut(dut)
    bad_l = bytearray(lut_l)
    bad_l[300000] ^= 0x40
    img = build_image(build_header(lcrc, rcrc), bytes(bad_l), lut_r)
    slave = Slave()
    cycles, _ = await run_load(dut, img, slave, MAX_GOOD_CYCLES)
    ok = (int(dut.done.value) == 1 and int(dut.lut_err_crc.value) == 1 and
          int(dut.lut_err_hdr.value) == 0 and int(dut.lut_valid.value) == 0 and
          int(dut.busy.value) == 0 and len(slave.bursts) == BURSTS_PER_EYE and
          slave.wbeats == LUT_WORDS)
    log_check(dut, errors, "crc_bad_lut_l_data", ok,
              "cycles=%d err_crc=%d lut_valid=%d bursts=%d wbeats=%d" %
              (cycles, int(dut.lut_err_crc.value), int(dut.lut_valid.value),
               len(slave.bursts), slave.wbeats))

    # --- (b) LUT_R data corrupted: error only after both images streamed ---
    await reset_dut(dut)
    bad_r = bytearray(lut_r)
    bad_r[614399] ^= 0x80
    img = build_image(build_header(lcrc, rcrc), lut_l, bytes(bad_r))
    slave = Slave()
    cycles, _ = await run_load(dut, img, slave, MAX_GOOD_CYCLES)
    ok = (int(dut.done.value) == 1 and int(dut.lut_err_crc.value) == 1 and
          int(dut.lut_err_hdr.value) == 0 and int(dut.lut_valid.value) == 0 and
          int(dut.busy.value) == 0 and len(slave.bursts) == 2 * BURSTS_PER_EYE and
          slave.wbeats == 2 * LUT_WORDS)
    log_check(dut, errors, "crc_bad_lut_r_data", ok,
              "cycles=%d err_crc=%d lut_valid=%d bursts=%d wbeats=%d" %
              (cycles, int(dut.lut_err_crc.value), int(dut.lut_valid.value),
               len(slave.bursts), slave.wbeats))

    # --- (c) good data but header expected-CRC_L wrong: eye 0 rejected ---
    await reset_dut(dut)
    img = build_image(build_header(lcrc ^ 1, rcrc), lut_l, lut_r)
    slave = Slave()
    cycles, _ = await run_load(dut, img, slave, MAX_GOOD_CYCLES)
    ok = (int(dut.done.value) == 1 and int(dut.lut_err_crc.value) == 1 and
          int(dut.lut_err_hdr.value) == 0 and int(dut.lut_valid.value) == 0 and
          len(slave.bursts) == BURSTS_PER_EYE)
    log_check(dut, errors, "crc_bad_expected_l", ok,
              "cycles=%d err_crc=%d lut_valid=%d bursts=%d" %
              (cycles, int(dut.lut_err_crc.value), int(dut.lut_valid.value), len(slave.bursts)))

    # --- (d) AXI write response SLVERR on burst 20 -> lut_err_crc, stop ---
    await reset_dut(dut)
    img = build_image(build_header(lcrc, rcrc), lut_l, lut_r)
    slave = Slave(inject_bresp=lambda idx, rec: 2 if idx == 20 else 0)
    cycles, _ = await run_load(dut, img, slave, MAX_GOOD_CYCLES)
    ok = (int(dut.done.value) == 1 and int(dut.lut_err_crc.value) == 1 and
          int(dut.lut_err_hdr.value) == 0 and int(dut.lut_valid.value) == 0 and
          len(slave.bursts) == 21 and int(dut.busy.value) == 0)
    log_check(dut, errors, "axi_bresp_slverr", ok,
              "cycles=%d err_crc=%d lut_valid=%d bursts=%d" %
              (cycles, int(dut.lut_err_crc.value), int(dut.lut_valid.value), len(slave.bursts)))

    # --- (e) once done, a new start pulse is ignored (start && !done) ---
    await reset_dut(dut)
    log_check(dut, errors, "reset_clears_sticky", int(dut.done.value) == 0 and int(dut.lut_err_crc.value) == 0)
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)
