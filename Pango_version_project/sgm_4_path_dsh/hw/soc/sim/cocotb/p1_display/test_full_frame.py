"""P1-08 full-frame golden test (frame 0, all three regions enabled, slot 0).

Runs every one of the 2,475,000 pixel-clock cycles of one 1080p60 frame
(vcnt 0..1124, hcnt 0..2199) and checks per cycle:
  (a) timing counters / HSYNC / VSYNC / DE / dbg_* copies / no-X
  (b) left (160,32) 640x480, right (1120,32) 640x480, pseudo (160,562) 640x480,
      every other active pixel black
  (c) RGB565->RGB888 zero-extension, region select, ra/pixidx/word read latency,
      bank parity, ready-toggle availability for every region pixel
  (d) TMDS 10-bit symbols for every cycle (data + control tokens, disparity)
  (e) frame_tog at frame start, disp_en latch at vcnt==68
plus AXI4 burst/address/beat accounting for the whole frame.
"""
import os

import cocotb

from tb_common import (AxiSlave, DisplayTracker, FrameConfig, PatternMemory,
                       Sampler, analyze_axi_log, check, setup_reset,
                       crosscheck_with_lib_tmds, get_sim_time_ns)


@cocotb.test()
async def p1_display_full_frame(dut):
    log = dut._log
    seed = int(os.environ.get("SEED", "20261222"))
    log.info("P1-08 full_frame: seed=%d sim_ns=%d" % (seed, get_sim_time_ns()))
    all_ok = True

    all_ok &= check(log, "tmds_ref_crosscheck_with_cocotb_lib",
                    crosscheck_with_lib_tmds(log))

    mem = PatternMemory(seed)
    cfg0 = FrameConfig((0, 0, 0), (1, 1, 1))
    tracker = DisplayTracker(mem, lambda k: cfg0)
    slave = AxiSlave(dut, mem)

    await setup_reset(dut, slave, hold_slots=(0, 0, 0), hold_valids=(1, 1, 1))
    sampler = Sampler(dut, tracker)

    # at vcnt==69 the disp_* bases/enables have just been latched (vcnt 68)
    await sampler.run_until(lambda t: t.last_v == 69 and t.last_h == 5)
    bases0 = (int(dut.u_out.disp_raw_l_base.value), int(dut.u_out.disp_raw_r_base.value),
              int(dut.u_out.disp_pseudo_base.value))
    ens0 = (int(dut.u_out.disp_en_l.value), int(dut.u_out.disp_en_r.value),
            int(dut.u_out.disp_en_p.value))
    latch_ok = (bases0 == (0x000000, 0x400000, 0xB00000) and ens0 == (1, 1, 1))

    await sampler.run_until(lambda t: t.last_v == 1000 and t.last_h == 5)
    bases1 = (int(dut.u_out.disp_raw_l_base.value), int(dut.u_out.disp_raw_r_base.value),
              int(dut.u_out.disp_pseudo_base.value))
    ens1 = (int(dut.u_out.disp_en_l.value), int(dut.u_out.disp_en_r.value),
            int(dut.u_out.disp_en_p.value))
    latch_ok &= (bases1 == bases0 and ens1 == (1, 1, 1))

    # run through the last cycle of the frame: (hcnt=2199, vcnt=1124)
    await sampler.run_until(lambda t: t.last_v == 1124 and t.last_h == 2199)
    n_samples = sampler.n
    ar_total = len(slave.ar_log)
    beats_total = slave.n_beats
    rlast_total = slave.n_rlast
    slave.stop()

    # pin-level note: stub_serdes.v -> serial pins are constant 0
    log.info("INFO STUB serdes pins: tmds_data_p=%d tmds_clk_p=%d (stub_serdes.v; "
             "TMDS verified at tmds_encoder pdataoutraw)" %
             (int(dut.tmds_data_p.value), int(dut.tmds_clk_p.value)))

    all_ok &= tracker.finalize(log, {
        "timing": "timing_htotal_vtotal_sync_de_positions",
        "timing_dbg": "timing_dbg_x_y_de_sync_line_start",
        "frame_tog": "frame_tog_toggles_at_frame_start",
        "disp_en": "disp_en_latched_at_vcnt68",
        "fetch_err": "fetch_err_zero",
        "no_x": "no_x_on_probes",
        "region_sel": "region_select_rsel_and_ra",
        "pixel_pipe": "pixel_pipeline_de_rsel_bank_parity_read_timing",
        "pixel_data": "pixel_rgb565_vs_golden_patterns",
        "rgb888": "rgb888_zero_extension",
        "ready_toggle": "ready_toggle_availability_in_regions",
        "tmds": "tmds_10bit_symbols_vs_reference",
    })
    st = tracker.stats
    log.info("INFO full_frame stats: %s" % dict(st))

    all_ok &= check(log, "timing_full_frame_2475000_cycles",
                    n_samples == 2475000 and st["h_wrap"] == 1125 and st["v_wrap"] == 1,
                    "samples=%d h_wraps=%d v_wraps=%d" %
                    (n_samples, st["h_wrap"], st["v_wrap"]))
    all_ok &= check(log, "region_boundaries_vcnt_rows",
                    tracker.lines_seen[1] == set(range(73, 553)) and
                    tracker.lines_seen[2] == set(range(73, 553)) and
                    tracker.lines_seen[3] == set(range(603, 1083)),
                    "L lines=%d R lines=%d P lines=%d" %
                    (len(tracker.lines_seen[1]), len(tracker.lines_seen[2]),
                     len(tracker.lines_seen[3])))
    all_ok &= check(log, "regions_each_307200_pattern_pixels",
                    st["good_L_f0"] == 307200 and st["good_R_f0"] == 307200 and
                    st["good_P_f0"] == 307200 and
                    st["black_L"] == 0 and st["black_R"] == 0 and st["black_P"] == 0,
                    "good L/R/P=%d/%d/%d black_in_region=%d/%d/%d" %
                    (st["good_L_f0"], st["good_R_f0"], st["good_P_f0"],
                     st["black_L"], st["black_R"], st["black_P"]))
    all_ok &= check(log, "black_outside_regions_1152000_pixels",
                    st["black_other"] == 1152000 and st["pix_checked"] == 2073600,
                    "black_other=%d active_pixels=%d" % (st["black_other"], st["pix_checked"]))
    all_ok &= check(log, "disp_bases_latched_vcnt68_static_frame",
                    latch_ok, "bases=%s en=%s" % ([hex(x) for x in bases0], ens0))
    all_ok &= check(log, "tmds_counts_data_6220800_ctrl_1204191",
                    st["tmds_data_syms"] == 6220800 and st["tmds_ctrl_syms"] == 1204191 and
                    st["tmds_checked"] == 7424976,
                    "data=%d ctrl=%d checked=%d" %
                    (st["tmds_data_syms"], st["tmds_ctrl_syms"], st["tmds_checked"]))
    all_ok &= check(log, "tmds_all_four_control_tokens_observed",
                    all(st.get("ctrl_tok%d" % i, 0) > 0 for i in range(4)) and
                    st.get("ctrl_tok0", 0) + st.get("ctrl_tok1", 0) +
                    st.get("ctrl_tok2", 0) + st.get("ctrl_tok3", 0) == 401397,
                    "ctrl tokens 0..3 = %d/%d/%d/%d" %
                    tuple(st.get("ctrl_tok%d" % i, 0) for i in range(4)))

    # ---- AXI4 fetch accounting for the full frame (5 x 8-beat / 256B bursts per row) ----
    ok, info, errs = analyze_axi_log(slave.ar_log, {"L": 0, "R": 0, "P": 0})
    all_ok &= check(log, "axi_bursts_arlen7_addr_4kb_clean",
                    ok and not slave.proto_errors and info["cross4k_count"] == 0,
                    "ar=%d counts=%s errors=%s proto=%s cross4k=%d" %
                    (info["ar_total"], info["region_counts"], errs[:4],
                     slave.proto_errors[:3], info["cross4k_count"]))
    all_ok &= check(log, "axi_beats_and_rlast_full_frame",
                    ar_total == 7200 and beats_total == 57600 and rlast_total == 7200,
                    "ar=%d beats=%d rlast=%d (expect 7200/57600/7200)" %
                    (ar_total, beats_total, rlast_total))
    all_ok &= check(log, "axi_no_4kb_boundary_crossing_0_of_7200",
                    info["cross4k_count"] == 0,
                    "cross4k=%d of %d bursts" % (info["cross4k_count"], len(slave.ar_log)))
    log.info("INFO AXI 4KB-boundary: %d of %d bursts cross a 4KB boundary (first: %s)" %
             (info["cross4k_count"], len(slave.ar_log),
              [hex(a) for a in info["cross4k_first"]]))

    log.info("P1-08 full_frame DONE ok=%s sim_ns=%d" % (all_ok, get_sim_time_ns()))
    assert all_ok, "P1-08 full_frame FAILED - see CHECK lines above"
