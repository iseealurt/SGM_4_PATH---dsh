#!/bin/bash
# P2 Verilator migration probe on the SIMULATION version (sim_lib) of the Pango HMIC_S IP.
# Result (2026-12-22): Verilator 5.020 skips all encrypted .vp blocks -> no top module.
# The sim_lib version is what ModelSim `vlog -sv` compiles (0 errors); Verilator cannot decrypt it.
# See ../../reports/p2_s0/VERILATOR_MIGRATION_ATTEMPT.md
set +e
SIMLIB="${1:-/mnt/d/pango/PDS_2025.2-ads/ip/system_ip/ips2l_hmic_s/ips2l_hmic_eval/ips2l_hmic_s/sim_lib}"
echo "sim_lib path: $SIMLIB"
echo "vp count: $(find "$SIMLIB" -name '*.vp' | wc -l)"
find "$SIMLIB" -name '*.vp' | sort > /tmp/simlib_vp.f
echo "=== single file ==="
verilator --lint-only -Wno-fatal "$SIMLIB/ddrphy/ips2l_ddrphy_calib_mux_v1_0.vp" 2>&1 | head -6
echo "rc=${PIPESTATUS[0]}"
echo "=== whole sim_lib tree ==="
verilator --lint-only -Wno-fatal -f /tmp/simlib_vp.f --top-module ips2l_ddrphy_calib_mux_v1_0 > /tmp/vl_simlib_full.log 2>&1
echo "rc=$?"
echo "PROTECTED warnings: $(grep -c 'Warning-PROTECTED' /tmp/vl_simlib_full.log)"
grep -E '%Error' /tmp/vl_simlib_full.log | tail -4
