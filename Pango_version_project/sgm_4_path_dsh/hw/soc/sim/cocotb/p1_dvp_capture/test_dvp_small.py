"""P1-02: soc_dvp_capture + soc_async_fifo, small-geometry functional/exception tests.

This module runs on a build with WARMUP_FRAMES=1 (run.py passes the RTL
parameter) and FIFO_ADDR_BITS=5 (32 entries, same depth as soc_top).  Reducing
WARMUP_FRAMES and the frame geometry keeps iverilog fast while exercising the
identical RTL FSM, counters and beat packing; the full 640x480 frame with the
default WARMUP_FRAMES=10 is verified in test_dvp_full.py on a separate build.

Frames after the single warm-up frame are all captured (seq increments by 1 on
every vref rising edge once enabled).  EOF is emitted when the next vref rising
edge arrives; SOF is emitted right after the vref edge of the captured frame.
"""

from __future__ import annotations

import json
import os
import random

import cocotb
from cocotb.triggers import RisingEdge, Timer

from dvp_model import (
    Checker,
    DvpEnv,
    beat_pack,
    check_beats,
    check_eof,
    eof_fields,
    mk_eof,
    mk_sof,
    rand_pixels,
    sim_ns,
)

MASK256 = (1 << 256) - 1


def write_meta():
    p = os.environ.get("A2_META")
    if p:
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"sim_time_ns": sim_ns()}, f)


@cocotb.test()
async def test_warmup_and_packing(dut):
    """Enable gating, 1 warm-up frame skipped, bit-exact packing, SOF/EOF fields."""
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} WARMUP_FRAMES=1 small build: warmup + packing test")
    rng = random.Random(seed ^ 0x1001)

    env = DvpEnv(dut, seed=seed)
    await env.reset(enable_after=False)
    env.set_pop(True)

    # enable=0: a vref pulse / pixel activity must be ignored completely
    await env.vref_pulse()
    await env.idle_cycles(8)
    await Timer(1, unit="us")
    ck("disabled_no_entries", len(env.got) == 0, f"got={len(env.got)}")

    env.set_enable(True)
    await env.idle_cycles(8)

    # frame 0 = warm-up frame: vref pulse only (pixels are not captured anyway)
    await env.vref_pulse()
    await Timer(1, unit="us")
    ck("warmup_frame_not_captured", len(env.got) == 0, f"got={len(env.got)}")

    # ---------------- frame 1 captured: 2 lines x 32 pixels = 64 px = 4 beats ----------------
    pix1 = rand_pixels(rng, 2 * 32)
    beats1 = beat_pack(pix1)
    await env.vref_pulse()                 # vref rise -> SOF(seq=1)
    await env.drive_lines(pix1, 32, 2)
    await env.wait_entries(5)              # SOF + 4 beats (EOF waits for the next vref)
    await Timer(500, unit="ns")
    got = env.got
    ck("f1_sof_seq1", len(got) >= 1 and got[0] == mk_sof(1), f"got[0]={got[0]:#x}" if got else "empty")
    check_beats(ck, "f1_4_beats_bit_exact_golden", got[1:5], beats1)
    ck("f1_beat_packing_16px_pixel0_lsb",
       len(got) >= 5 and (got[1] & 0xFFFF) == pix1[0] and ((got[1] >> 16) & 0xFFFF) == pix1[1]
       and ((got[1] >> 240) & 0xFFFF) == pix1[15] and (got[1] & 0xFFFF0000) == (pix1[1] << 16),
       f"p0={pix1[0]:#06x} got_p0={got[1] & 0xFFFF:#06x}")
    ck("f1_first_byte_is_rgb565_high_byte",
       ((got[1] >> 8) & 0xFF) == (pix1[0] >> 8) and (got[1] & 0xFF) == (pix1[0] & 0xFF),
       f"pix0={pix1[0]:#06x} beat0[15:0]={got[1] & 0xFFFF:#06x}")

    # ---------------- frame 2 captured: 4 lines x 50 pixels = 200 px -> 12 full beats, 8 px leftover ----------------
    pix2 = rand_pixels(rng, 4 * 50)
    beats2 = beat_pack(pix2)
    ck("f2_golden_12_beats_from_200px", len(beats2) == 12)
    await env.vref_pulse()                 # vref rise: EOF(frame1) + SOF(seq=2)
    await env.wait_entries(7)
    await Timer(500, unit="ns")
    got = env.got
    check_eof(ck, "f1_eof_pix64_lines2_beats4_err0", got[5], 64, 2, 4, 0x00)
    ck("f2_sof_seq2", got[6] == mk_sof(2), f"got={got[6]:#x}")
    await env.drive_lines(pix2, 50, 4)
    await env.wait_entries(19)             # 7 + 12 beats (leftover 8 px never form a beat)
    await Timer(500, unit="ns")
    got = env.got
    check_beats(ck, "f2_12_beats_bit_exact_golden", got[7:19], beats2)

    await env.vref_pulse()                 # vref rise: EOF(frame2) + SOF(seq=3)
    await env.wait_entries(21)
    await Timer(1, unit="us")
    got = env.got
    ck("stream_total_21_entries", len(got) == 21, f"len={len(got)}")
    check_eof(ck, "f2_eof_pix200_lines4_beats12_err0", got[19], 200, 4, 12, 0x00)
    ck("f2_leftover_8px_not_emitted_but_counted", eof_fields(got[19])["pix"] == 200 and eof_fields(got[19])["beats"] == 12)
    ck("f3_sof_seq3", got[20] == mk_sof(3), f"got={got[20]:#x}")
    # every data entry must have tag 0; only SOF/EOF are non-zero tags
    tags = [g >> 256 for g in got]
    ck("tags_sequence_sof_data_eof_sof", tags[:1] == [1] and tags[1:5] == [0] * 4 and tags[5] == 2
       and tags[6] == 1 and tags[7:19] == [0] * 12 and tags[19] == 2 and tags[20] == 1,
       f"tags={tags}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_abnormal_line_lengths(dut):
    """Short line / long line / missing line / zero-pixel frame (RTL counter semantics).

    soc_dvp_capture has no line-length error flag: it reports the observed
    pixel/line/beat counts in the EOF entry with err=0.  Rejection of such
    frames happens downstream in soc_cam_dma by comparing the EOF counts with
    307200/480/19200 (covered by P1-03).
    """
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} abnormal line lengths: short/long/missing/zero-pixel")
    rng = random.Random(seed ^ 0x1002)
    env = DvpEnv(dut, seed=seed)
    await env.reset(enable_after=True)
    env.set_pop(True)
    await env.vref_pulse()                 # frame 0 = warm-up
    await Timer(1, unit="us")
    ck("warmup_frame_not_captured", len(env.got) == 0, f"got={len(env.got)}")

    # ---- frame 1: short line (30 px instead of nominal 32) x 3 lines = 90 px -> 5 beats ----
    pix1 = rand_pixels(rng, 3 * 30)
    beats1 = beat_pack(pix1)
    ck("short_golden_5_beats_80px_of_90", len(beats1) == 5)
    await env.vref_pulse()                 # SOF(1)
    await env.drive_lines(pix1, 30, 3)
    await env.wait_entries(6)              # SOF + 5 beats
    await Timer(500, unit="ns")
    got = env.got
    ck("short_sof_seq1", got[0] == mk_sof(1), f"{got[0]:#x}")
    check_beats(ck, "short_5_beats_bit_exact_golden", got[1:6], beats1)
    await env.vref_pulse()                 # EOF(1) + SOF(2)
    await env.wait_entries(8)
    await Timer(500, unit="ns")
    got = env.got
    check_eof(ck, "short_line_eof_pix90_lines3_beats5_err0", got[6], 90, 3, 5, 0x00)
    ck("short_sof_seq2", got[7] == mk_sof(2), f"{got[7]:#x}")

    # ---- frame 2: long line (40 px) x 2 lines = 80 px -> 5 beats ----
    pix2 = rand_pixels(rng, 2 * 40)
    beats2 = beat_pack(pix2)
    await env.drive_lines(pix2, 40, 2)
    await env.wait_entries(13)             # +5 beats
    await Timer(500, unit="ns")
    got = env.got
    check_beats(ck, "long_5_beats_bit_exact_golden", got[8:13], beats2)
    await env.vref_pulse()                 # EOF(2) + SOF(3)
    await env.wait_entries(15)
    await Timer(500, unit="ns")
    got = env.got
    check_eof(ck, "long_line_eof_pix80_lines2_beats5_err0", got[13], 80, 2, 5, 0x00)
    ck("long_sof_seq3", got[14] == mk_sof(3), f"{got[14]:#x}")

    # ---- frame 3: missing line (2 lines x 32 px sent instead of 3 lines) = 64 px -> 4 beats ----
    pix3 = rand_pixels(rng, 2 * 32)
    beats3 = beat_pack(pix3)
    await env.drive_lines(pix3, 32, 2)
    await env.wait_entries(19)             # +4 beats
    await Timer(500, unit="ns")
    got = env.got
    check_beats(ck, "missing_4_beats_bit_exact_golden", got[15:19], beats3)
    await env.vref_pulse()                 # EOF(3) + SOF(4)
    await env.wait_entries(21)
    await Timer(500, unit="ns")
    got = env.got
    check_eof(ck, "missing_line_eof_pix64_lines2_beats4_err0", got[19], 64, 2, 4, 0x00)
    ck("missing_line_reports_actual_lines_2", eof_fields(got[19])["lines"] == 2)
    ck("missing_sof_seq4", got[20] == mk_sof(4), f"{got[20]:#x}")

    # ---- frame 4: zero-pixel frame (started, immediately followed by next vref) ----
    await env.vref_pulse()                 # EOF(4) = 0/0/0/0 + SOF(5)
    await env.wait_entries(23)
    await Timer(1, unit="us")
    got = env.got
    ck("stream_total_23_entries", len(got) == 23, f"len={len(got)}")
    check_eof(ck, "zero_pixel_frame_eof_pix0_lines0_beats0_err0", got[21], 0, 0, 0, 0x00)
    ck("zero_pixel_sof_seq5", got[22] == mk_sof(5), f"{got[22]:#x}")
    # EOF entries must never claim error bits for short/long/missing line
    eof_entries = [got[i] for i in (6, 13, 19, 21)]
    ck("abnormal_frames_err_flags_zero",
       all(eof_fields(e)["flags"] == 0 and eof_fields(e)["flags_bit0"] == 0 and eof_fields(e)["flags_bit1"] == 0
           for e in eof_entries),
       f"flags={[eof_fields(e)['flags'] for e in eof_entries]}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_early_vref(dut):
    """Early vref in the middle of a frame cuts it short (EOF with partial counts), next frame clean."""
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} early vref test")
    rng = random.Random(seed ^ 0x1003)
    env = DvpEnv(dut, seed=seed)
    await env.reset(enable_after=True)
    env.set_pop(True)
    await env.vref_pulse()                 # frame 0 warm-up
    await Timer(1, unit="us")
    ck("warmup_frame_not_captured", len(env.got) == 0, f"got={len(env.got)}")

    # frame 1: only 1 line of 40 pixels (2 full beats, 8 px left in the packer), then vref early
    pix1 = rand_pixels(rng, 40)
    beats1 = beat_pack(pix1)
    await env.vref_pulse()                 # SOF(1)
    await env.drive_lines(pix1, 40, 1)
    await env.wait_entries(3)              # SOF + 2 beats
    await Timer(500, unit="ns")
    got = env.got
    ck("early_sof_seq1", got[0] == mk_sof(1), f"{got[0]:#x}")
    check_beats(ck, "early_partial_2_beats_bit_exact_golden", got[1:3], beats1)
    await env.vref_pulse()                 # early vref -> EOF(1) with partial counts + SOF(2)
    await env.wait_entries(5)
    await Timer(500, unit="ns")
    got = env.got
    check_eof(ck, "early_vref_eof_pix40_lines1_beats2_err0", got[3], 40, 1, 2, 0x00)
    ck("early_sof_seq2", got[4] == mk_sof(2), f"{got[4]:#x}")

    # frame 2 must start clean: 2 lines x 32 px = 64 px -> 4 beats; leftover pixels from frame 1 must not leak
    pix2 = rand_pixels(rng, 2 * 32)
    beats2 = beat_pack(pix2)
    await env.drive_lines(pix2, 32, 2)
    await env.wait_entries(9)              # 5 + 4 beats
    await Timer(500, unit="ns")
    got = env.got
    check_beats(ck, "post_early_frame_beats_clean_golden", got[5:9], beats2)
    await env.vref_pulse()                 # EOF(2) + SOF(3)
    await env.wait_entries(11)
    await Timer(500, unit="ns")
    got = env.got
    check_eof(ck, "frame2_after_early_eof_pix64_lines2_beats4_err0", got[9], 64, 2, 4, 0x00)
    ck("frame2_sof_seq3", got[10] == mk_sof(3), f"{got[10]:#x}")

    # frame 3: zero-pixel frame flushed immediately -> EOF(3)=0/0/0 + SOF(4)
    await env.vref_pulse()
    await env.wait_entries(13)
    await Timer(1, unit="us")
    got = env.got
    ck("stream_total_13_entries", len(got) == 13, f"len={len(got)}")
    check_eof(ck, "zero_pixel_frame_after_early_vref_eof_0_0_0", got[11], 0, 0, 0, 0x00)
    ck("final_sof_seq4", got[12] == mk_sof(4), f"{got[12]:#x}")
    write_meta()
    ck.finish()


@cocotb.test()
async def test_fifo_overflow_flag(dut):
    """FIFO overflow: stop popping -> wfull -> dropped beats set ovf -> EOF flags bit1 (0x02).

    6 lines x 160 px = 960 px = 60 full beats (+SOF+EOF = 62 entries) into a
    32-entry FIFO.  Popping is paused at the start of the frame, resumed shortly
    after wfull is seen (a couple of beats get dropped and set ovf), then the
    FIFO drains and the EOF entry reaches the read side with flags=0x02.
    """
    log = dut._log
    ck = Checker(log)
    seed = int(os.environ.get("COCOTB_RANDOM_SEED", "20261222"))
    log.info(f"seed={seed} FIFO overflow test (FIFO depth 32, 60-beat frame)")
    rng = random.Random(seed ^ 0x1004)
    env = DvpEnv(dut, seed=seed)
    await env.reset(enable_after=True)
    env.set_pop(False)
    await env.vref_pulse()                 # frame 0 warm-up
    await Timer(1, unit="us")
    ck("warmup_frame_not_captured", len(env.got) == 0, f"got={len(env.got)}")

    pix = rand_pixels(rng, 6 * 160)        # 960 px -> 60 beats
    golden = beat_pack(pix)
    ck("overflow_golden_60_beats", len(golden) == 60)

    state = {"full_seen": False, "resumed_at_ns": 0, "wfull_cycles": 0}

    async def resume_after_full():
        # observe wfull while driving is in progress; wait 70 pclk cycles while
        # full (>= 2 beat periods of 32 pclk) so at least one beat is dropped
        while int(dut.wfull.value) == 0:
            await RisingEdge(dut.pclk)
        state["full_seen"] = True
        state["resumed_at_ns"] = sim_ns()
        for _ in range(70):
            await RisingEdge(dut.pclk)
            if int(dut.wfull.value):
                state["wfull_cycles"] += 1
        env.set_pop(True)

    await env.vref_pulse()                 # SOF(1) enters the FIFO while popping is paused
    resumer = cocotb.start_soon(resume_after_full())
    await env.drive_lines(pix, 160, 6)

    # let the remaining beats and the FIFO drain, then start frame 2 -> EOF(1) + SOF(2)
    await Timer(3, unit="us")
    await env.vref_pulse()
    # wait until EOF + SOF(2) appear at the end of the stream
    t0 = sim_ns()
    while True:
        await Timer(2, unit="us")
        got = env.got
        if len(got) >= 3 and (got[-2] >> 256) == 2 and (got[-1] >> 256) == 1:
            break
        if sim_ns() - t0 > 5_000_000:
            raise AssertionError(f"timeout waiting for EOF after overflow: len(got)={len(env.got)} last={[hex(x >> 256) for x in env.got[-4:]]}")
    await Timer(2, unit="us")
    got = env.got

    ck("overflow_seen_wfull", state["full_seen"], f"state={state}")
    ck("overflow_wfull_seen_for_multiple_cycles", state["wfull_cycles"] > 0, f"wfull_cycles={state['wfull_cycles']}")
    ck("overflow_sof1", got[0] == mk_sof(1), f"{got[0]:#x}")
    eof = got[-2]
    sof2 = got[-1]
    beats = got[1:-2]
    check_eof(ck, "overflow_eof_counts_960_6_60", eof, 960, 6, 60, 0x02)
    f = eof_fields(eof)
    ck("overflow_err_flag_is_bit1_data53_as_RTL_codes",
       f["flags"] == 0x02 and f["flags_bit1"] == 1 and f["flags_bit0"] == 0, f"fields={f}")
    ck("overflow_sof2_seq2", sof2 == mk_sof(2), f"{sof2:#x}")
    ck("overflow_dropped_at_least_one_beat", len(beats) < 60, f"accepted_beats={len(beats)}")
    ck("overflow_at_least_fifo_depth_once", len(beats) >= 32, f"accepted_beats={len(beats)}")
    check_beats(ck, "overflow_first_31_beats_bit_exact_golden", beats[:31], golden[:31])
    # all accepted beats must be an in-order subsequence of the golden beats (no corruption)
    j = 0
    ok_sub = True
    for b in beats:
        found = -1
        for k in range(j, len(golden)):
            if b == golden[k]:
                found = k
                break
        if found < 0:
            ok_sub = False
            break
        j = found + 1
    ck("overflow_accepted_beats_are_in_order_subsequence_of_golden", ok_sub, f"accepted={len(beats)}")
    log.info(f"overflow: full_seen={state['full_seen']} wfull_cycles={state['wfull_cycles']} accepted_beats={len(beats)} of 60")
    write_meta()
    ck.finish()
