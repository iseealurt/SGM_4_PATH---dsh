#!/usr/bin/env bash
# SoC Link Bench — Verilator build.  Usage: bash build_verilator.sh <OUT_DIR> [PROFILE]
#   PROFILE = raw_axiram (default, v1 basic data link) | full_stub (M2 full chain with
#             compliant deterministic SGM stub) | full_rtl (M3 full chain with the real
#             D64 sgm_axil_top RTL + behavioural Pango RAM wrappers).
#   OUT_DIR is inside WSL (default /root/sgm_sim/link/build/<hash>); the binary lands at
#   $OUT_DIR/obj/Vtb_soc_link.
# hwsim replacements (same module names, original RTL untouched):
#   ddr3_std, soc_pll_sys, soc_pll_disp, outputserdes, sgm_axil_top, GTP_INBUFDS, GTP_CLKBUFG
#   soc_ov5640_init : fast-init shim (v1; real SCCB init covered by P1 unit test)
# The SGM core is the ONLY difference between the profiles:
#   raw_axiram -> hwsim/sgm_axil_top_stub.sv       (idle stub: init probe fails, no compute)
#   full_stub  -> hwsim/sgm_axil_top_full_stub.sv  (compliant CSR/stream stub)
#   full_rtl   -> hw/sgm_d64/rtl/{sgm_pkg,sdp_ram,census_5x5_stream,census_5x5_stream_fpga,
#                 sgm_async_fifo,sgm_backend,sgm_backend_fpga,sgm_core,sgm_datapath,
#                 sgm_axil_ctrl,sgm_axil_top}.sv + <workspace>/RTL/sgm_pango_ram_sim.sv and
#                 sgm_pango_ram_2clk_sim.sv (no stub; no *_pango.sv, no hw/sgm_d64/ip/**,
#                 no sgm_datapath_dualclk.sv)
set -euo pipefail
OUT_DIR="${1:-/root/sgm_sim/link/build/default}"
PROFILE="${2:-raw_axiram}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$OUT_DIR"
cd "$SCRIPT_DIR"

SGM_CORE_FILES=()
CALIB_LUT_SRC=()
case "$PROFILE" in
  raw_axiram) SGM_CORE_FILES=("hwsim/sgm_axil_top_stub.sv") ;;
  full_stub)  SGM_CORE_FILES=("hwsim/sgm_axil_top_full_stub.sv") ;;
  full_rtl|full_rtl_calib)
    PROJ_ROOT="$(cd ../../../../.. && pwd)"
    WS_ROOT="$(cd ../../../../../../.. && pwd)"
    SGM_CORE_FILES=(
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_pkg.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sdp_ram.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/census_5x5_stream.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/census_5x5_stream_fpga.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_async_fifo.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_backend.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_backend_fpga.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_core.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_datapath.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_axil_ctrl.sv"
      "$PROJ_ROOT/hw/sgm_d64/rtl/sgm_axil_top.sv"
      "$WS_ROOT/RTL/sgm_pango_ram_sim.sv"
      "$WS_ROOT/RTL/sgm_pango_ram_2clk_sim.sv"
    ) ;;
  *) echo "build_verilator.sh: unknown profile '$PROFILE'" >&2; exit 2 ;;
esac

# all soc RTL SystemVerilog EXCEPT the camera init controller (replaced by hwsim fast shim)
SOC_SV=()
for f in ../../../rtl/*.sv; do
  b="$(basename "$f")"
  case "$b" in
    soc_ov5640_init.sv|soc_ov5640_table.sv) ;;
    soc_lut_preload_src.sv)
      if [ "$PROFILE" = "full_rtl_calib" ]; then
        CALIB_LUT_SRC=("hwsim/soc_lut_preload_calib.sv")
      else
        SOC_SV+=("$f")
      fi ;;
    *) SOC_SV+=("$f") ;;
  esac
done

verilator --binary --timing --top-module tb_soc_link -Wno-fatal -Wno-lint -Wno-style -j 4 \
  --Mdir "$OUT_DIR/obj" --timescale 1ns/1ps \
  "${SOC_SV[@]}" ../../../rtl/rgb2tmds.v ../../../rtl/tmds_encoder.v \
  "${CALIB_LUT_SRC[@]}" \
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
  hwsim/ddr3_std_sim.sv hwsim/soc_ov5640_init_sim.sv \
  "${SGM_CORE_FILES[@]}" \
  tb_soc_link.sv

if [ "$PROFILE" = "full_rtl_calib" ]; then
  cp hwsim/lut_calib/lut_left.hex hwsim/lut_calib/lut_right.hex "$OUT_DIR/obj/"
fi
