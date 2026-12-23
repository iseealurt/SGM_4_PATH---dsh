"""P1-08 frame-follow / hold-slot test (2 frames: full frame 0 + raw lines of frame 1).

Scenario:
  frame 0: hold slots (0,0,0), hold_valid (1,1,1) -> full 3-region golden frame.
  mid frame 0 (after vcnt==68 latch, at vcnt=100): hold inputs change to
      slot_l=1, slot_r=2, slot_p=3, hold_valid_p=0.
  Checks:
    * disp_raw_*_base / disp_en_* do NOT change for the rest of frame 0 and
      pixels of frame 0 stay slot-0 data (incl. pseudo region 480 rows).
    * frame_tog toggles exactly at the frame boundary.
    * at frame 1 vcnt==68 (hcnt 1) the bases/enables update:
      L base=0x100000, R base=0x600000, P base=0xE00000, en=(1,1,0).
    * frame 1 raw lines display slot-1 (L) / slot-2 (R) data, fetched from the
      new bases (AXI address check); no pseudo fetch in frame 1.
"""
import os

import cocotb

from tb_common import (AxiSlave, DisplayTracker, FrameConfig, PatternMemory,
                       Sampler, analyze_axi_log, check, setup_reset,
                       get_sim_time_ns, decode_axi_addr, base_l, base_r)


def read_bases(dut):
    return (int(dut.u_out.disp_raw_l_base.value), int(dut.u_out.disp_raw_r_base.value),
            int(dut.u_out.disp_pseudo_base.value))


def read_ens(dut):
    return (int(dut.u_out.disp_en_l.value), int(dut.u_out.disp_en_r.value),
            int(dut.u_out.disp_en_p.value))


@cocotb.test()
async def p1_display_slots_frames(dut):
    log = dut._log
    seed = int(os.environ.get("SEED", "20261222"))
    log.info("P1-08 slots_frames: seed=%d sim_ns=%d" % (seed, get_sim_time_ns()))
    all_ok = True

    mem = PatternMemory(seed)
    cfg0 = FrameConfig((0, 0, 0), (1, 1, 1))
    cfg1 = FrameConfig((1, 2, 3), (1, 1, 0))
    tracker = DisplayTracker(mem, lambda k: cfg0 if k == 0 else cfg1)
    slave = AxiSlave(dut, mem)

    await setup_reset(dut, slave, hold_slots=(0, 0, 0), hold_valids=(1, 1, 1))
    sampler = Sampler(dut, tracker)

    # ---- frame 0: up to vcnt=100 (after the vcnt==68 latch) ----
    await sampler.run_until(lambda t: t.last_v == 100 and t.last_h == 10)
    b_before = read_bases(dut)
    en_before = read_ens(dut)
    log.info("INFO frame0 (vcnt=100) bases=%s en=%s" %
             ([hex(x) for x in b_before], en_before))

    # change hold inputs mid-frame (well after vcnt==68, pixels of frame 0 continue)
    dut.hold_slot_l.value = 1
    dut.hold_slot_r.value = 2
    dut.hold_slot_p.value = 3
    dut.hold_valid_p.value = 0

    await sampler.run_until(lambda t: t.last_v == 101 and t.last_h == 10)
    b_101, en_101 = read_bases(dut), read_ens(dut)
    mid_ok = (b_101 == b_before and en_101 == en_before)

    # through the pseudo region (ypos 562..1041 -> vcnt 603..1082), still slot 0
    await sampler.run_until(lambda t: t.last_v == 800 and t.last_h == 10)
    b_800, en_800 = read_bases(dut), read_ens(dut)
    mid_ok &= (b_800 == b_before and en_800 == en_before)

    await sampler.run_until(lambda t: t.last_v == 1124 and t.last_h == 2199)
    b_end0, en_end0 = read_bases(dut), read_ens(dut)
    mid_ok &= (b_end0 == b_before and en_end0 == en_before)
    n_ar_f0 = len(slave.ar_log)
    beats_f0 = slave.n_beats
    rlast_f0 = slave.n_rlast
    samples_f0 = sampler.n
    stats_after_f0 = dict(tracker.stats)

    # ---- frame 1: still old latched values until vcnt==68 ----
    await sampler.run_until(lambda t: t.last_v == 68 and t.last_h == 0)
    b_pre, en_pre = read_bases(dut), read_ens(dut)
    pre_latch_ok = (b_pre == b_before and en_pre == en_before)

    # after the latch edge (vcnt==68, hcnt==1): new slots/enables
    await sampler.run_until(lambda t: t.last_v == 68 and t.last_h == 1)
    b_new, en_new = read_bases(dut), read_ens(dut)
    exp_bases = (base_l(1), base_r(2), 0xB00000 + (3 << 20))
    latch_ok = (b_new == exp_bases and en_new == (1, 1, 0))
    log.info("INFO frame1 vcnt=68 hcnt=1 bases=%s en=%s exp_bases=%s" %
             ([hex(x) for x in b_new], en_new, [hex(x) for x in exp_bases]))

    # frame 1 raw lines 73..150 (rows 0..77) from the new slots
    await sampler.run_until(lambda t: t.last_v == 150 and t.last_h == 2199)
    n_samples = sampler.n
    ar_total = len(slave.ar_log)
    slave.stop()

    all_ok &= tracker.finalize(log, {
        "timing": "timing_sync_de_positions_2frames",
        "timing_dbg": "timing_dbg_x_y_de_sync_line_start",
        "frame_tog": "frame_tog_toggles_each_frame_start",
        "disp_en": "disp_en_latched_at_vcnt68_each_frame",
        "fetch_err": "fetch_err_zero",
        "no_x": "no_x_on_probes",
        "region_sel": "region_select_rsel_and_ra",
        "pixel_pipe": "pixel_pipeline_de_rsel_bank_parity_read_timing",
        "pixel_data": "pixel_rgb565_vs_golden_slots_per_frame",
        "rgb888": "rgb888_zero_extension",
        "ready_toggle": "ready_toggle_availability_in_regions",
        "tmds": "tmds_10bit_symbols_vs_reference",
    })
    st = tracker.stats
    log.info("INFO slots_frames stats: %s" % dict(st))

    all_ok &= check(log, "slots_hold_inputs_changed_midframe_bases_en_static", mid_ok,
                    "bases=%s en=%s after=%s/%s" %
                    ([hex(x) for x in b_before], en_before,
                     [hex(x) for x in b_end0], en_end0))
    all_ok &= check(log, "slots_pre_latch_frame1_still_old_values", pre_latch_ok,
                    "bases=%s en=%s" % ([hex(x) for x in b_pre], en_pre))
    all_ok &= check(log, "slots_next_frame_latch_at_vcnt68", latch_ok,
                    "bases=%s en=%s exp=%s" % ([hex(x) for x in b_new], en_new,
                                               [hex(x) for x in exp_bases]))

    # frame 0: full-frame golden (slot 0), frame 1: 78 raw lines from slot 1 / slot 2
    f0_ok = (stats_after_f0.get("good_L_f0") == 307200 and
             stats_after_f0.get("good_R_f0") == 307200 and
             stats_after_f0.get("good_P_f0") == 307200 and
             stats_after_f0.get("black_L_f0", 0) == 0 and stats_after_f0.get("black_R_f0", 0) == 0 and
             stats_after_f0.get("black_P_f0", 0) == 0 and
             stats_after_f0.get("black_other") == 1152000 and samples_f0 == 2475000)
    all_ok &= check(log, "frame0_full_golden_all_three_regions_slot0", f0_ok,
                    "good f0 L/R/P=%s/%s/%s black=%s/%s/%s other=%s samples=%d" %
                    (stats_after_f0.get("good_L_f0"), stats_after_f0.get("good_R_f0"),
                     stats_after_f0.get("good_P_f0"), stats_after_f0.get("black_L_f0", 0),
                     stats_after_f0.get("black_R_f0", 0), stats_after_f0.get("black_P_f0", 0),
                     stats_after_f0.get("black_other"), samples_f0))
    f1_expected = 78 * 640
    all_ok &= check(log, "frame1_raw_from_new_slots_slot1_slot2",
                    st.get("good_L_f1") == f1_expected and st.get("good_R_f1") == f1_expected and
                    st.get("black_L", 0) == 0 and st.get("black_R", 0) == 0 and
                    st.get("good_P_f1", 0) == 0 and st.get("black_P_f1", 0) == 0,
                    "f1 good L/R=%s/%s (expect %d) black_L/R=%s/%s" %
                    (st.get("good_L_f1"), st.get("good_R_f1"), f1_expected,
                     st.get("black_L", 0), st.get("black_R", 0)))

    # ---- AXI: frame 0 full 3 regions slot 0 ----
    ok0, info0, errs0 = analyze_axi_log(slave.ar_log[:n_ar_f0],
                                        {"L": 0, "R": 0, "P": 0})
    all_ok &= check(log, "axi_frame0_3regions_slot0_full480rows",
                    ok0 and not slave.proto_errors and info0["cross4k_count"] == 0,
                    "ar=%d counts=%s errors=%s cross4k=%d" %
                    (info0["ar_total"], info0["region_counts"], errs0[:4],
                     info0["cross4k_count"]))
    all_ok &= check(log, "axi_frame0_beats_57600_rlast_7200",
                    n_ar_f0 == 7200 and beats_f0 == 57600 and rlast_f0 == 7200,
                    "ar=%d beats=%d rlast=%d" % (n_ar_f0, beats_f0, rlast_f0))

    # ---- AXI: frame 1 raw rows from new bases (partial rows) ----
    f1 = slave.ar_log[n_ar_f0:]
    rows = {"L": set(), "R": set()}
    bad = []
    burst_sets = {"L": set(), "R": set()}
    for addr, arlen, arsize, arburst, arid in f1:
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
        if region == "L" and slot == 1:
            rows["L"].add(row)
            burst_sets["L"].add((row, burst))
        elif region == "R" and slot == 2:
            rows["R"].add(row)
            burst_sets["R"].add((row, burst))
        else:
            bad.append("unexpected %s slot%d row%d burst%d addr=%#x" %
                       (region, slot, row, burst, addr))
    lrows = rows["L"]
    expected_rows_ok = (lrows == rows["R"] and len(lrows) >= 78 and
                        lrows == set(range(len(lrows))))
    bursts_ok = all((r, b) in burst_sets["L"] for r in lrows for b in range(5)) and \
        all((r, b) in burst_sets["R"] for r in lrows for b in range(5)) and \
        len(burst_sets["L"]) == 5 * len(lrows) and len(burst_sets["R"]) == 5 * len(lrows)
    all_ok &= check(log, "axi_frame1_new_slot_bases_slot1_L_slot2_R_no_pseudo",
                    not bad and expected_rows_ok and bursts_ok,
                    "L rows=%d R rows=%d bad=%s ar_total=%d" %
                    (len(lrows), len(rows["R"]), bad[:4], ar_total))

    log.info("P1-08 slots_frames DONE ok=%s sim_ns=%d" % (all_ok, get_sim_time_ns()))
    assert all_ok, "P1-08 slots_frames FAILED - see CHECK lines above"
