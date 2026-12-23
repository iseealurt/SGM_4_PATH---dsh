"""Cross-check: dvp.DvpSource + decode_dvp_samples vs real hw/soc/rtl/soc_dvp_capture.sv.

Drives two random 32x4 RGB565 frames after 10 warm-up empty frames through the
real RTL capture module and compares every pushed 264-bit FIFO entry against
the Python reference decoder fed with the exact same sample stream.
"""

from __future__ import annotations

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer
from cocotb.utils import get_sim_time

import dvp as D


@cocotb.test()
async def test_dvp_capture_matches_decoder(dut):
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "1"))
    rng = random.Random(seed ^ 0xD7B)
    cocotb.start_soon(Clock(dut.pclk, 14, unit="ns").start())
    dut.rst_n.value = 0
    dut.enable.value = 0
    dut.wfull.value = 0
    dut.din.value = 0
    dut.href.value = 0
    dut.vref.value = 0

    entries: list[int] = []

    async def monitor():
        while True:
            await RisingEdge(dut.pclk)
            await Timer(1, unit="ns")
            if int(dut.wpush.value) == 1:
                entries.append(int(dut.wdata.value))

    cocotb.start_soon(monitor())
    for _ in range(6):
        await RisingEdge(dut.pclk)
    dut.rst_n.value = 1
    for _ in range(3):
        await RisingEdge(dut.pclk)
    dut.enable.value = 1
    for _ in range(4):
        await RisingEdge(dut.pclk)

    width, height = 32, 4
    frames = [D.make_frame("random", seed=rng.randrange(1 << 30), width=width, height=height)
              for _ in range(2)]
    src = D.DvpSource(dut.pclk, dut.vref, dut.href, dut.din)
    warmup = 10
    plan = [None] * warmup + frames
    await src.send_frames(plan, trailing_vref=True)

    # the exact per-pclk sample stream the source drove
    samples: list[tuple[int, int, int]] = []
    for f in plan:
        samples += D.pulse_samples(4, 4)
        if f is not None:
            samples += D.frame_line_samples(f, hblank_cycles=2)
    samples += D.pulse_samples(4, 4)
    exp_entries = D.decode_dvp_samples(samples, warmup_frames=warmup)
    exp_words = D.entries_to_words(exp_entries)

    for _ in range(40):
        await RisingEdge(dut.pclk)
    await Timer(1, unit="ns")

    got = entries
    assert len(got) == len(exp_words), (
        f"entry count mismatch: RTL {len(got)} vs reference {len(exp_words)}; "
        f"tags got={[hex(x >> 256) for x in got[:8]]} exp={[hex(x >> 256) for x in exp_words[:8]]}")
    for i, (g, e) in enumerate(zip(got, exp_words)):
        assert g == e, (f"entry {i} mismatch: RTL tag={g >> 256:x} ref tag={e >> 256:x}\n"
                        f" got={g:066x}\n exp={e:066x}")
    # expected structure: SOF(10), 16 beats (2 frames x 4 lines x 2 beats), EOF(10), SOF(11), 16 beats, EOF(11), SOF(12)
    tags = [e["type"] for e in exp_entries]
    assert tags.count("sof") == 3 and tags.count("eof") == 2 and tags.count("beat") == 16, tags
    eofs = [e for e in exp_entries if e["type"] == "eof"]
    assert all((e["pix"], e["lines"], e["beats"], e["err"]) == (128, 4, 8, 0) for e in eofs), eofs
    cocotb.log.info("dvp ref vs RTL: %d FIFO entries identical over %d frames (SOF/beats/EOF)",
                    len(got), len(frames))
