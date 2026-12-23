"""Cycle-accurate cross-check: cocotb/lib/tmds_ref.py vs real hw/soc/rtl/tmds_encoder.v.

Drives random (din, c0, c1, de, rstn) samples through the RTL and compares the
Python TmdsEncoder.step() output with dut.dout after every rising pixel clock.
This validates the golden model used by P1-08 (display) against the real RTL.
"""

from __future__ import annotations

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer
from cocotb.utils import get_sim_time

import tmds_ref


def _drive(dut, din, c0, c1, de, rstn):
    dut.din.value = din & 0xFF
    dut.c0.value = c0 & 1
    dut.c1.value = c1 & 1
    dut.de.value = de & 1
    dut.rstn.value = rstn & 1


@cocotb.test()
async def test_tmds_encoder_matches_reference(dut):
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "1"))
    rng = random.Random(seed ^ 0x7A3D)
    cocotb.start_soon(Clock(dut.pix_clk, 10, unit="ns").start())
    await Timer(1, unit="ns")

    model = tmds_ref.TmdsEncoder()
    samples = []
    # reset with idle inputs (also flushes the RTL's un-reset pipeline registers)
    samples += [(0, 0, 0, 0, 0)] * 4
    # control period: each {c1,c0} token must come out
    for c1, c0 in ((0, 0), (0, 1), (1, 0), (1, 1)):
        samples += [(rng.randrange(256), c0, c1, 0, 1)] * 3
    # random data + blanking + occasional reset bursts
    in_reset = 0
    for _ in range(20000):
        if in_reset > 0:
            in_reset -= 1
            samples.append((rng.randrange(256), rng.randrange(2), rng.randrange(2), 0, 0))
            continue
        r = rng.random()
        if r < 0.006:
            in_reset = rng.randrange(1, 3)
            samples.append((rng.randrange(256), rng.randrange(2), rng.randrange(2), 0, 0))
            continue
        de = 1 if rng.random() < 0.85 else 0
        samples.append((rng.randrange(256), rng.randrange(2), rng.randrange(2), de, 1))

    n_cmp = 0
    n_data = 0
    n_blank = 0
    cnt_min = cnt_max = model.cnt
    for idx, (din, c0, c1, de, rstn) in enumerate(samples):
        _drive(dut, din, c0, c1, de, rstn)
        await RisingEdge(dut.pix_clk)
        await Timer(2, unit="ns")  # tmds_encoder.v uses `define UD #1
        exp = model.step(din, c0, c1, de, rstn)
        got = int(dut.dout.value)
        assert got == exp, (f"TMDS mismatch at sample {idx} t={float(get_sim_time('ns')):.0f}ns "
                            f"din=0x{din:02x} c0={c0} c1={c1} de={de} rstn={rstn} "
                            f"got=0x{got:03x} exp=0x{exp:03x} cnt={model.cnt}")
        n_cmp += 1
        if exp in tmds_ref.CTRL_TOKENS:
            n_blank += 1
        else:
            n_data += 1
        cnt_min = min(cnt_min, model.cnt)
        cnt_max = max(cnt_max, model.cnt)

    # sanity on coverage (do not over-constrain: data/blank both must occur)
    assert n_cmp == len(samples) and n_data > 10000 and n_blank > 1000, (n_cmp, n_data, n_blank)
    # every control token was produced
    seen = set()
    m = tmds_ref.TmdsEncoder()
    for c1, c0 in ((0, 0), (0, 1), (1, 0), (1, 1)):
        for _ in range(4):
            m.step(0, c0, c1, 0)
        seen.add(m.dout)
    assert seen == set(tmds_ref.CTRL_TOKENS)
    cocotb.log.info("tmds_ref vs RTL: %d pixels clock-by-clock identical "
                    "(data=%d blank=%d cnt_range=[%d,%d])",
                    n_cmp, n_data, n_blank, cnt_min, cnt_max)
