"""P1-08 en=0 / hold_valid=0 test, full frame.

hold_slot = (0,0,0); hold_valid_l=0, hold_valid_r=1, hold_valid_p=0.
After vcnt==68: en_l=0, en_r=1, en_p=0.
Checks for the whole 2,475,000-cycle frame:
  * left raw region 640x480 = all black, no RAW_L AXI fetch (en_l/hold_valid_l=0)
  * pseudo region 640x480 = all black, no PSEUDO AXI fetch (hold_valid_p=0)
  * right raw region 640x480 = correct golden pattern from slot 0 (en_r=1)
  * all pixels outside regions black; rsel still decodes the 3 regions; timing/TMDS ok
  * disp_en latches (0,1,0) at vcnt==68 (before: 0,0,0)
"""
import os

import cocotb

from tb_common import (AxiSlave, DisplayTracker, FrameConfig, PatternMemory,
                       Sampler, analyze_axi_log, check, setup_reset,
                       get_sim_time_ns)


@cocotb.test()
async def p1_display_disabled_regions(dut):
    log = dut._log
    seed = int(os.environ.get("SEED", "20261222"))
    log.info("P1-08 disabled_regions: seed=%d sim_ns=%d" % (seed, get_sim_time_ns()))
    all_ok = True

    mem = PatternMemory(seed)
    cfg0 = FrameConfig((0, 0, 0), (0, 1, 0))
    tracker = DisplayTracker(mem, lambda k: cfg0)
    slave = AxiSlave(dut, mem)

    await setup_reset(dut, slave, hold_slots=(0, 0, 0), hold_valids=(0, 1, 0))
    sampler = Sampler(dut, tracker)

    await sampler.run_until(lambda t: t.last_v == 69 and t.last_h == 5)
    ens = (int(dut.u_out.disp_en_l.value), int(dut.u_out.disp_en_r.value),
           int(dut.u_out.disp_en_p.value))
    bases = (int(dut.u_out.disp_raw_l_base.value), int(dut.u_out.disp_raw_r_base.value),
             int(dut.u_out.disp_pseudo_base.value))

    await sampler.run_until(lambda t: t.last_v == 1124 and t.last_h == 2199)
    n_samples = sampler.n
    ar_total = len(slave.ar_log)
    beats_total = slave.n_beats
    slave.stop()

    all_ok &= tracker.finalize(log, {
        "timing": "timing_sync_de_positions",
        "timing_dbg": "timing_dbg_x_y_de_sync_line_start",
        "frame_tog": "frame_tog_toggles_at_frame_start",
        "disp_en": "disp_en_latched_at_vcnt68_0_1_0",
        "fetch_err": "fetch_err_zero",
        "no_x": "no_x_on_probes",
        "region_sel": "region_select_rsel_and_ra",
        "pixel_pipe": "pixel_pipeline_de_rsel_bank_parity_read_timing",
        "pixel_data": "pixel_rgb565_vs_expected_black_or_golden",
        "rgb888": "rgb888_zero_extension",
        "ready_toggle": "ready_toggle_availability_matches_enables",
        "tmds": "tmds_10bit_symbols_vs_reference",
    })
    st = tracker.stats
    log.info("INFO disabled stats: %s" % dict(st))

    all_ok &= check(log, "disp_en_latched_0_1_0_at_vcnt68_and_bases_slot0",
                    ens == (0, 1, 0) and bases == (0x000000, 0x400000, 0xB00000),
                    "en=%s bases=%s" % (ens, [hex(x) for x in bases]))
    all_ok &= check(log, "left_en0_black_640x480_307200px",
                    st.get("black_L_f0") == 307200 and st.get("good_L_f0", 0) == 0 and
                    tracker.lines_seen[1] == set(range(73, 553)),
                    "black L=%s good L=%s lines=%d" %
                    (st.get("black_L_f0"), st.get("good_L_f0", 0), len(tracker.lines_seen[1])))
    all_ok &= check(log, "pseudo_hold_valid_p0_black_640x480_307200px",
                    st.get("black_P_f0") == 307200 and st.get("good_P_f0", 0) == 0 and
                    tracker.lines_seen[3] == set(range(603, 1083)),
                    "black P=%s good P=%s lines=%d" %
                    (st.get("black_P_f0"), st.get("good_P_f0", 0), len(tracker.lines_seen[3])))
    all_ok &= check(log, "right_en1_correct_640x480_307200px",
                    st.get("good_R_f0") == 307200 and st.get("black_R", 0) == 0 and
                    tracker.lines_seen[2] == set(range(73, 553)),
                    "good R=%s black R=%s lines=%d" %
                    (st.get("good_R_f0"), st.get("black_R", 0), len(tracker.lines_seen[2])))
    all_ok &= check(log, "outside_regions_black_1152000_full_frame",
                    st.get("black_other") == 1152000 and n_samples == 2475000,
                    "black_other=%s samples=%d" % (st.get("black_other"), n_samples))

    # AXI: only RAW_R (base 0x400000, slot 0) is fetched, full 480 rows
    ok, info, errs = analyze_axi_log(slave.ar_log, {"R": 0})
    all_ok &= check(log, "axi_only_enabled_region_R_fetched_480rows",
                    ok and not slave.proto_errors and info["region_counts"] == {"R": 2400}
                    and info["cross4k_count"] == 0,
                    "ar=%d counts=%s errors=%s proto=%s cross4k=%d" %
                    (info["ar_total"], info["region_counts"], errs[:4],
                     slave.proto_errors[:3], info["cross4k_count"]))
    all_ok &= check(log, "axi_beats_rlast_match_only_R",
                    ar_total == 2400 and beats_total == 19200 and slave.n_rlast == 2400,
                    "ar=%d beats=%d rlast=%d" % (ar_total, beats_total, slave.n_rlast))

    log.info("P1-08 disabled_regions DONE ok=%s sim_ns=%d" % (all_ok, get_sim_time_ns()))
    assert all_ok, "P1-08 disabled_regions FAILED - see CHECK lines above"
