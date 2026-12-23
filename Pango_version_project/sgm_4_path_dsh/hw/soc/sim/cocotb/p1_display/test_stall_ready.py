"""P1-08 ready-toggle handshake test: artificially delay fetch for one row.

All three hold regions enabled (valid=1, slots 0).  The AXI slave inserts a
2200-aclk-cycle stall (17.6 us > 2.6 display lines) before accepting the AR of
RAW_L row 7 burst 0 (addr = 0x2300, displayed on vcnt=80 / ypos=39).

Expected:
  * vcnt 73..79 (raw rows 0..6): L/R lines fully correct (before the stall)
  * vcnt 80 (raw row 7, the stalled row): L and R lines completely black
    (no fresh ready toggle at line start -> avail=0 for the whole line)
  * fetch catches up; every later line (tested 83..140) is again fully correct
    for L and R.  Lines 81/82 (skipped during catch-up, timing-dependent) must
    each be either fully correct or fully black (line granular, no tearing).
  * AXI AR held stable with valid=1 during the stall; remaining beats/bursts of
    row 7 are served after release; cannot have been displayed on time.
  * TMDS symbols (data+control, disparity) still match the reference for the
    actual pixel stream (pattern or black).
"""
import os

import cocotb

from tb_common import (AxiSlave, DisplayTracker, FrameConfig, PatternMemory,
                       Sampler, check, setup_reset, get_sim_time_ns, decode_axi_addr)

STALL_ADDR = 7 * 1280          # RAW_L slot 0, row 7, burst 0 = 0x2300
STALL_CYCLES = 2200            # 17.6 us at 125 MHz


@cocotb.test()
async def p1_display_stall_ready_toggle(dut):
    log = dut._log
    seed = int(os.environ.get("SEED", "20261222"))
    log.info("P1-08 stall_ready_toggle: seed=%d sim_ns=%d" % (seed, get_sim_time_ns()))
    all_ok = True

    mem = PatternMemory(seed)
    cfg0 = FrameConfig((0, 0, 0), (1, 1, 1))
    tracker = DisplayTracker(mem, lambda k: cfg0, relaxed_ok=True)
    stall_state = {"done": False}

    def stall_fn(addr):
        if not stall_state["done"] and addr == STALL_ADDR:
            stall_state["done"] = True
            return STALL_CYCLES
        return 0

    slave = AxiSlave(dut, mem, stall_fn=stall_fn)
    await setup_reset(dut, slave, hold_slots=(0, 0, 0), hold_valids=(1, 1, 1))
    sampler = Sampler(dut, tracker)

    await sampler.run_until(lambda t: t.last_v == 140 and t.last_h == 2199)
    n_samples = sampler.n
    slave.stop()

    all_ok &= tracker.finalize(log, {
        "timing": "timing_sync_de_positions",
        "timing_dbg": "timing_dbg_x_y_de_sync_line_start",
        "frame_tog": "frame_tog_toggles_at_frame_start",
        "disp_en": "disp_en_latched_at_vcnt68",
        "fetch_err": "fetch_err_zero",
        "no_x": "no_x_on_probes",
        "region_sel": "region_select_rsel_and_ra",
        "pixel_pipe": "pixel_pipeline_ok_handshake_and_bank_parity",
        "pixel_data": "pixel_rgb565_pattern_or_black_consistent_with_ok",
        "rgb888": "rgb888_zero_extension",
        "tmds": "tmds_10bit_symbols_vs_reference_actual_stream",
    })
    st = tracker.stats
    log.info("INFO stall stats: %s" % dict(st))

    all_ok &= check(log, "axi_stall_injected_on_L_row7_burst0_2200_cycles",
                    slave.stall_events == [(STALL_ADDR, STALL_CYCLES)] and
                    not slave.proto_errors,
                    "stall_events=%s proto=%s" %
                    (slave.stall_events, slave.proto_errors[:3]))

    # helper: per-line region stats -> (ok_pixels, black_pixels)
    def ls(v, r):
        return tuple(tracker.line_stats[v][r])

    pre_ok = all(ls(v, 1) == (640, 0) and ls(v, 2) == (640, 0) for v in range(73, 80))
    all_ok &= check(log, "lines_73_79_before_stall_LR_correct_640px_each", pre_ok,
                    "sample line 79: L=%s R=%s" % (ls(79, 1), ls(79, 2)))
    all_ok &= check(log, "line_80_stalled_row7_LR_fully_black_640px_each",
                    ls(80, 1) == (0, 640) and ls(80, 2) == (0, 640),
                    "line 80: L=%s R=%s" % (ls(80, 1), ls(80, 2)))
    rec_ok = all(ls(v, 1) == (640, 0) and ls(v, 2) == (640, 0) for v in range(83, 141))
    all_ok &= check(log, "lines_83_140_after_catchup_LR_correct_640px_each", rec_ok,
                    "line 83: L=%s R=%s line 140: L=%s R=%s" %
                    (ls(83, 1), ls(83, 2), ls(140, 1), ls(140, 2)))
    granular = all(ls(v, r) in ((640, 0), (0, 640))
                   for v in range(73, 141) for r in (1, 2))
    black_lines = sorted({v for v in range(73, 141) for r in (1, 2)
                          if ls(v, r) == (0, 640)})
    all_ok &= check(log, "all_raw_lines_line_granular_black_or_correct_no_tearing",
                    granular and set(black_lines) >= {80},
                    "black lines=%s" % black_lines)

    # ---- AXI analysis (partial rows, slots 0, no pseudo) ----
    rows = {"L": set(), "R": set()}
    bad = []
    for addr, arlen, arsize, arburst, arid in slave.ar_log:
        if arlen != 7 or arsize != 5 or arburst != 1 or arid != 0x51:
            bad.append("fields %#x" % addr)
            continue
        if (addr & 0xFFF) + (arlen + 1) * 32 > 4096:
            bad.append("4KB crossing %#x" % addr)
        try:
            region, slot, row, burst = decode_axi_addr(addr)
        except ValueError as exc:
            bad.append(str(exc))
            continue
        if region in ("L", "R") and slot == 0:
            rows[region].add((row, burst))
        else:
            bad.append("unexpected %s slot%d row%d b%d addr=%#x" %
                       (region, slot, row, burst, addr))
    row7_seen = all((7, b) in rows["L"] for b in range(5)) and \
        all((7, b) in rows["R"] for b in range(5))
    l_rows = {r for r, _ in rows["L"]}
    r_rows = {r for r, _ in rows["R"]}
    missing_l = sorted(set(range(0, 68)) - l_rows)
    all_ok &= check(log, "axi_row7_stall_released_all_bursts_served_fields_ok",
                    row7_seen and not bad and not slave.proto_errors,
                    "row7_seen=%s bad=%s proto=%s L_rows=%d R_rows=%d missing_L_rows=%s" %
                    (row7_seen, bad[:4], slave.proto_errors[:3],
                     len(l_rows), len(r_rows), missing_l))

    all_ok &= check(log, "frame_prefix_samples_310200_and_tmds_counts",
                    n_samples == 141 * 2200 and
                    st["tmds_checked"] == (141 * 2200 - 8) * 3 and
                    st["tmds_data_syms"] + st["tmds_ctrl_syms"] == (141 * 2200 - 3) * 3,
                    "samples=%d tmds_checked=%s data+ctrl=%s" %
                    (n_samples, st["tmds_checked"],
                     st["tmds_data_syms"] + st["tmds_ctrl_syms"]))

    log.info("P1-08 stall_ready_toggle DONE ok=%s sim_ns=%d" % (all_ok, get_sim_time_ns()))
    assert all_ok, "P1-08 stall_ready_toggle FAILED - see CHECK lines above"
