"""P1-06 preload-source path: soc_lut_loader + soc_lut_preload_src (wired in
preload_tb_top.sv).  The preload image is the identity LUT (all zero bytes) with
the fixed header from soc_lut_preload_src; the test checks the complete memory
image, AXI burst pattern and header/CRC status.
"""
import os
import time

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge
from cocotb.utils import get_sim_time

from lut_common import (AXI_ID, BURSTS_PER_EYE, HDR_ADDR, HDR_SIZE, LUT_BYTES,
                        LUT_L_BASE, LUT_L_FLASH, LUT_R_BASE, LUT_R_FLASH,
                        LUT_WORDS, AxiWriteSlave, FlashModel, build_header,
                        crc32_std)

CLK_NS = 8
MAX_GOOD_CYCLES = 1500000

# 64-byte preload header copied from soc_lut_preload_src.hdr_byte (golden)
PRELOAD_HDR = bytes([
    0x53, 0x47, 0x4C, 0x54, 0x01, 0x00, 0x40, 0x00, 0x80, 0x02, 0xE0, 0x01,
    0x01, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x01, 0x00, 0x60, 0x09, 0x00,
    0x50, 0xB3, 0x56, 0xC6, 0x00, 0x70, 0x09, 0x01, 0x00, 0x60, 0x09, 0x00,
    0x50, 0xB3, 0x56, 0xC6, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x76, 0xC8, 0xD5, 0x80,
])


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


@cocotb.test()
async def test_preload_identity_lut(dut):
    """Full preload path: identity LUT, header from soc_lut_preload_src."""
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    errors = []
    zeros = bytes(LUT_BYTES)
    zcrc = crc32_std(zeros)
    golden_hdr = build_header(zcrc, zcrc)
    log_check(dut, errors, "preload_header_golden_match", golden_hdr == PRELOAD_HDR,
              "crc32(zeros)=0x%08x hdr_crc=0x%08x" % (zcrc, zcrc))

    await reset_dut(dut)
    slave = AxiWriteSlave()
    flash = FlashModel(None)        # sequence tracker only (data comes from RTL preload src)
    cycles = 0
    first = True
    while cycles < MAX_GOOD_CYCLES:
        if first:
            dut.start.value = 1
            first = False
        elif cycles == 1:
            dut.start.value = 0
        # record the flash address sequence driven by the loader
        flash.step(int(dut.fl_req.value), int(dut.fl_addr.value))
        slave.tick(dut)
        await FallingEdge(dut.clk)
        cycles += 1
        if int(dut.done.value) == 1:
            break
    dut.start.value = 0
    for _ in range(6):
        slave.tick(dut)
        if int(dut.m_axi_awvalid.value) or int(dut.m_axi_wvalid.value):
            slave.protocol_errors.append("AXI activity after done")
        await FallingEdge(dut.clk)

    dut._log.info("preload load finished in %d cycles, bytes=%d", cycles, flash.bytes_served)
    log_check(dut, errors, "preload_done", int(dut.done.value) == 1 and cycles < MAX_GOOD_CYCLES,
              "cycles=%d" % cycles)
    log_check(dut, errors, "preload_lut_valid", int(dut.lut_valid.value) == 1)
    log_check(dut, errors, "preload_no_hdr_err", int(dut.lut_err_hdr.value) == 0)
    log_check(dut, errors, "preload_no_crc_err", int(dut.lut_err_crc.value) == 0)
    log_check(dut, errors, "preload_busy_low", int(dut.busy.value) == 0)
    log_check(dut, errors, "preload_flash_seq",
              flash.addr_errors == 0 and flash.bytes_served == HDR_SIZE + 2 * LUT_BYTES,
              "addr_errors=%d bytes=%d exp=%d first_bad=%s" %
              (flash.addr_errors, flash.bytes_served, HDR_SIZE + 2 * LUT_BYTES, flash.first_bad))

    bursts = slave.bursts
    exp_addrs = ([LUT_L_BASE + i * 512 for i in range(BURSTS_PER_EYE)] +
                 [LUT_R_BASE + i * 512 for i in range(BURSTS_PER_EYE)])
    log_check(dut, errors, "preload_burst_count", len(bursts) == 2400, "got=%d" % len(bursts))
    log_check(dut, errors, "preload_wbeat_count", slave.wbeats == 38400, "got=%d" % slave.wbeats)
    bad = {
        "len": sum(1 for b in bursts if b["len"] != 15),
        "size": sum(1 for b in bursts if b["size"] != 5),
        "burst": sum(1 for b in bursts if b["burst"] != 1),
        "id": sum(1 for b in bursts if b["id"] != AXI_ID),
        "addr": sum(1 for i, b in enumerate(bursts) if i >= len(exp_addrs) or b["addr"] != exp_addrs[i]),
        "strb": sum(b["wstrb_bad"] for b in bursts),
        "wlast": sum(b["wlast_bad"] for b in bursts),
    }
    log_check(dut, errors, "preload_axi_format", all(v == 0 for v in bad.values()), str(bad))

    # memory: every written word must be zero and cover exactly both LUT regions
    nz = 0
    missing = 0
    for base in (LUT_L_BASE, LUT_R_BASE):
        for w in range(LUT_WORDS):
            got = slave.mem.get((base >> 5) + w)
            if got is None:
                missing += 1
            elif got != 0:
                nz += 1
    allowed = set()
    for base in (LUT_L_BASE, LUT_R_BASE):
        allowed.update(range(base >> 5, (base >> 5) + LUT_WORDS))
    stray = len(set(slave.written_words) - allowed)
    log_check(dut, errors, "preload_memory_identity", nz == 0 and missing == 0 and stray == 0,
              "nonzero=%d missing=%d stray=%d" % (nz, missing, stray))
    dut._log.info("SIM_END_NS %d", int(get_sim_time(unit="ns")))
    assert not errors, "; ".join(errors)
