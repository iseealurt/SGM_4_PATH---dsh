#!/usr/bin/env bash
# SoC Link Bench — Verilator build for profile raw_axiram (v1 basic data link).
# Usage: bash build_verilator.sh <OUT_DIR>
#   OUT_DIR is inside WSL (default /root/sgm_sim/link/build/<hash>); the binary lands at
#   $OUT_DIR/obj/Vtb_soc_link.
# hwsim replacements (same module names, original RTL untouched):
#   ddr3_std, soc_pll_sys, soc_pll_disp, outputserdes, sgm_axil_top, GTP_INBUFDS, GTP_CLKBUFG
#   soc_ov5640_init : fast-init shim (v1; real SCCB init covered by P1 unit test)
set -euo pipefail
OUT_DIR="${1:-/root/sgm_sim/link/build/default}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$OUT_DIR"
cd "$SCRIPT_DIR"

# all soc RTL SystemVerilog EXCEPT the camera init controller (replaced by hwsim fast shim)
SOC_SV=()
for f in ../../../rtl/*.sv; do
  b="$(basename "$f")"
  case "$b" in
    soc_ov5640_init.sv|soc_ov5640_table.sv) ;;
    *) SOC_SV+=("$f") ;;
  esac
done

verilator --binary --timing --top-module tb_soc_link -Wno-fatal -Wno-lint -Wno-style -j 4 \
  --Mdir "$OUT_DIR/obj" --timescale 1ns/1ps \
  "${SOC_SV[@]}" ../../../rtl/rgb2tmds.v ../../../rtl/tmds_encoder.v \
  ../../../../../third_party/verilog-axi/rtl/axi_interconnect.v \
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar.v \
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar_addr.v \
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar_rd.v \
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar_wr.v \
  ../../../../../third_party/verilog-axi/rtl/axi_register.v \
  ../../../../../third_party/verilog-axi/rtl/arbiter.v \
  ../../../../../third_party/verilog-axi/rtl/priority_encoder.v \
  ../../../../../third_party/verilog-axi/rtl/axi_ram.v \
  hwsim/gtp_prims_sim.sv hwsim/soc_pll_sim.sv hwsim/outputserdes_sim.sv \
  hwsim/sgm_axil_top_stub.sv hwsim/ddr3_std_sim.sv hwsim/soc_ov5640_init_sim.sv \
  tb_soc_link.sv
