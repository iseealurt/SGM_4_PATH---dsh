"""P1-02: full 640x480 frame with the RTL default WARMUP_FRAMES=10.

This module runs on an elaboration of dvp_fifo_top with NO parameter override:
WARMUP_FRAMES keeps its RTL default (10), FIFO depth 32 (ADDR_BITS=5).
Ten warm-up frames are sent as vref pulses only (their pixels are discarded by
the RTL, so no data is driven); frame index 10 is the first captured frame and
is driven as a complete 640x480 random RGB565 frame (614,400 pixel bytes).
The next vref edge (start of frame 11) flushes EOF(10) and SOF(11).
The whole 19,203-entry stream is checked bit-exact against the Python golden.
"""

from __future__ import annotations

import json
import os
import random

import cocotb
from cocotb.triggers import Timer

from dvp_model import (
    Checker,
    DvpEnv,
    beat_pack,
    check_beats,
    check_eof,
    mk_eof,
    mk_sof,
    sim_ns,
)

WIDTH = 640
HEIGHT = 480
PIXELS = WIDTH * HEIGHT          # 307200
BEATS = PIXELS // 16             # 19200


def write_meta():
    p = os.environ.get("A2_META")
    if p:
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"sim_time_ns": sim_ns()}, f)


@cocotb.test()
async def test_full_frame_640x480_default_warmup10(dut):
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} full frame 640x480, WARMUP_FRAMES=10 (RTL default), FIFO depth 32")
    rng = random.Random(seed ^ 0xD0F0)

    env = DvpEnv(dut, seed=seed)
    await env.reset(enable_after=True)
    env.set_pop(True)
    await Timer(500, unit="ns")

    # ten warm-up frames (seq 0..9): vref pulses only; no SOF/beats/EOF must be produced
    t_w0 = sim_ns()
    for _ in range(10):
        await env.vref_pulse()
    await Timer(2, unit="us")
    ck("warmup_10_frames_no_entries", len(env.got) == 0, f"got={len(env.got)}")
    log.info(f"10 warm-up vref pulses took {sim_ns() - t_w0} ns, entries={len(env.got)}")

    # frame 10: the first captured frame
    pixels = [rng.getrandbits(16) for _ in range(PIXELS)]
    golden = beat_pack(pixels)
    ck("golden_19200_beats_for_307200_px", len(golden) == BEATS, f"n={len(golden)}")

    await env.vref_pulse()                 # vref rise -> SOF(seq=10)
    t_body0 = sim_ns()
    await env.drive_lines(pixels, WIDTH, HEIGHT)
    t_body1 = sim_ns()
    log.info(f"640x480 body driven in {t_body1 - t_body0} ns sim time, {env.got and len(env.got)} entries so far")
    ck("all_19200_beats_arrived_before_next_vref", len(env.got) == 1 + BEATS, f"got={len(env.got)}")

    await env.vref_pulse()                 # vref rise (frame 11) -> EOF(10) + SOF(11)
    await env.wait_entries(1 + BEATS + 1 + 1, timeout_ns=30_000_000)
    await Timer(5, unit="us")
    got = env.got
    log.info(f"total entries={len(got)} after full frame")

    ck("stream_total_19203_entries", len(got) == 1 + BEATS + 1 + 1, f"len={len(got)}")
    ck("entry0_sof_seq10", got[0] == mk_sof(10), f"got={got[0]:#x}")
    check_beats(ck, "19200_beats_bit_exact_golden_640x480", got[1:1 + BEATS], golden)
    eof = got[1 + BEATS]
    check_eof(ck, "eof_pix307200_lines480_beats19200_err0", eof, PIXELS, HEIGHT, BEATS, 0x00)
    ck("eof_tag2", (eof >> 256) == 0x02, f"tag={eof >> 256}")
    ck("trailing_sof_seq11", got[1 + BEATS + 1] == mk_sof(11), f"got={got[-1]:#x}")

    # boundary pixels of the frame: first pixel of beat 0 and last pixel (x=639,y=479) of beat 19199
    b0 = got[1]
    bl = got[BEATS]
    ck("beat0_pixel0_and_pixel15_match_golden",
       (b0 & 0xFFFF) == pixels[0] and ((b0 >> 240) & 0xFFFF) == pixels[15])
    ck("last_beat_pixel15_is_frame_last_pixel",
       ((bl >> 240) & 0xFFFF) == pixels[PIXELS - 1]
       and ((bl >> 224) & 0xFFFF) == pixels[PIXELS - 2]
       and (bl & 0xFFFF) == pixels[PIXELS - 16])
    # line boundary: first pixel of line 1 (x=0,y=1) is pixel 640 = beat 40 pixel 0 (bits [15:0])
    b40 = got[1 + 40]
    ck("line1_pixel0_at_beat40_bits_15_0", (b40 & 0xFFFF) == pixels[640], f"{b40 & 0xFFFF:#06x} vs {pixels[640]:#06x}")
    # count of tag-0 entries
    n_data = sum(1 for g in got if (g >> 256) == 0)
    ck("exactly_19200_tag0_data_entries", n_data == BEATS, f"n_data={n_data}")
    n_sof = sum(1 for g in got if (g >> 256) == 1)
    n_eof = sum(1 for g in got if (g >> 256) == 2)
    ck("tag_counts_sof2_data19200_eof1", n_sof == 2 and n_eof == 1, f"sof={n_sof} eof={n_eof}")
    write_meta()
    ck.finish()
