#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# M3 full_rtl feasibility probe (isolated from build_verilator.sh/build.py).
#
# Same SoC as the raw_axiram profile, except:
#   * hwsim/sgm_axil_top_stub.sv is NOT compiled;
#   * the frozen D64 SGM core (hw/sgm_d64/rtl) is compiled, with
#     USE_FPGA_BACKEND=1 / MAX_MATCH_DEPTH_WIDTH=6 as instantiated by soc_top;
#   * the two Pango RAM wrapper .sv files and hw/sgm_d64/ip/*.v are NOT
#     compiled.  They are replaced by the behavioral stand-ins
#     <workspace>/RTL/sgm_pango_ram_sim.sv (module sgm_pango_ram) and
#     <workspace>/RTL/sgm_pango_ram_2clk_sim.sv (module sgm_pango_ram_2clk),
#     which keep the same module names / ports / parameters.
#
# Usage (inside WSL, sources live on /mnt/e):
#   bash build_full_rtl_probe.sh [OUT_DIR]
# Env:
#   JOBS=4            verilator -j value
#   EXTRA_FLAGS=""    extra verilator flags appended to the command
#   LINT_ONLY=1       run verilator --lint-only (no C++ compile, no binary)
#   KEEP=1            keep an existing OUT_DIR/obj (default: fresh obj dir)
# Outputs (in OUT_DIR, default /root/sgm_sim/link/build/full_rtl_probe):
#   obj/Vtb_soc_link, build_full_rtl_probe.log, sources.txt, timing.txt
# ---------------------------------------------------------------------------
set -euo pipefail

OUT_DIR="${1:-/root/sgm_sim/link/build/full_rtl_probe}"
JOBS="${JOBS:-4}"
LINT_ONLY="${LINT_ONLY:-0}"
KEEP="${KEEP:-0}"
EXTRA_FLAGS="${EXTRA_FLAGS:-}"

case "$OUT_DIR" in
  ""|"/"|"."|"..") echo "refusing unsafe OUT_DIR: '$OUT_DIR'" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCH_DIR="$SCRIPT_DIR"
# bench = <proj>/hw/soc/sim/link/bench
PROJ_DIR="$(cd "$BENCH_DIR/../../../../.." && pwd)"
# workspace holds the frozen D64 project (Pango_version_project/sgm_4_path_dsh)
# and the shared behavioral SIM wrappers under <workspace>/RTL.
WORKSPACE_DIR="$(cd "$PROJ_DIR/../.." && pwd)"
SGM_RTL="$PROJ_DIR/hw/sgm_d64/rtl"
SIM_WRAPPER_DIR="$WORKSPACE_DIR/RTL"

for f in \
  "$SIM_WRAPPER_DIR/sgm_pango_ram_sim.sv" \
  "$SIM_WRAPPER_DIR/sgm_pango_ram_2clk_sim.sv" \
  "$SGM_RTL/sgm_axil_top.sv" \
  "$SGM_RTL/sgm_pkg.sv"; do
  [[ -f "$f" ]] || { echo "missing required file: $f" >&2; exit 2; }
done

mkdir -p "$OUT_DIR"
cd "$BENCH_DIR"

if [[ "$KEEP" != "1" ]]; then
  rm -rf -- "$OUT_DIR/obj"
fi

# --- SoC RTL: same selection as build_verilator.sh -----------------------
SOC_SV=()
for f in ../../../rtl/*.sv; do
  b="$(basename "$f")"
  case "$b" in
    soc_ov5640_init.sv|soc_ov5640_table.sv) ;;
    *) SOC_SV+=("$f") ;;
  esac
done

# --- Frozen D64 SGM RTL (real core) --------------------------------------
# Real FPGA datapath + core + AXI-Lite front-end.  Modules from the
# non-FPGA generate branches (sdp_ram, census_5x5_stream, sgm_backend) are
# listed too; they are not elaborated while USE_FPGA_BACKEND=1, but keeping
# the whole frozen rtl directory's functional set avoids "cannot find file
# containing module" if a branch is ever selected.  hw/sgm_d64/ip/*.v and
# sgm_pango_ram*_pango.sv are intentionally NOT compiled.
SGM_SV=(
  "$SGM_RTL/sgm_pkg.sv"
  "$SGM_RTL/sdp_ram.sv"
  "$SGM_RTL/census_5x5_stream.sv"
  "$SGM_RTL/census_5x5_stream_fpga.sv"
  "$SGM_RTL/sgm_async_fifo.sv"
  "$SGM_RTL/sgm_backend.sv"
  "$SGM_RTL/sgm_backend_fpga.sv"
  "$SGM_RTL/sgm_core.sv"
  "$SGM_RTL/sgm_datapath.sv"
  "$SGM_RTL/sgm_axil_ctrl.sv"
  "$SGM_RTL/sgm_axil_top.sv"
)

# Behavioral Pango RAM stand-ins (module sgm_pango_ram / sgm_pango_ram_2clk).
SGM_RAM_SIM=(
  "$SIM_WRAPPER_DIR/sgm_pango_ram_sim.sv"
  "$SIM_WRAPPER_DIR/sgm_pango_ram_2clk_sim.sv"
)

VFLAGS=(--timing --top-module tb_soc_link -Wno-fatal -Wno-lint -Wno-style
        -j "$JOBS" --Mdir "$OUT_DIR/obj" --timescale 1ns/1ps)
if [[ "$LINT_ONLY" == "1" ]]; then
  VFLAGS=(--lint-only --top-module tb_soc_link -Wno-fatal -Wno-lint -Wno-style
          --timescale 1ns/1ps)
else
  VFLAGS=(--binary "${VFLAGS[@]}")
fi

CMD=(
  verilator "${VFLAGS[@]}"
  "${SOC_SV[@]}" ../../../rtl/rgb2tmds.v ../../../rtl/tmds_encoder.v
  ../../../../../third_party/verilog-axi/rtl/axi_interconnect.v
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar.v
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar_addr.v
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar_rd.v
  ../../../../../third_party/verilog-axi/rtl/axi_crossbar_wr.v
  ../../../../../third_party/verilog-axi/rtl/axi_register.v
  ../../../../../third_party/verilog-axi/rtl/arbiter.v
  ../../../../../third_party/verilog-axi/rtl/priority_encoder.v
  ../../../../../third_party/verilog-axi/rtl/axi_ram.v
  hwsim/gtp_prims_sim.sv hwsim/soc_pll_sim.sv hwsim/outputserdes_sim.sv
  hwsim/ddr3_std_sim.sv hwsim/soc_ov5640_init_sim.sv
  "${SGM_SV[@]}" "${SGM_RAM_SIM[@]}"
  tb_soc_link.sv
)
# shellcheck disable=SC2206
if [[ -n "$EXTRA_FLAGS" ]]; then CMD+=($EXTRA_FLAGS); fi

# Guard: the SGM stub must never enter a full_rtl build.
if printf '%s\n' "${CMD[@]}" | grep -q 'sgm_axil_top_stub.sv'; then
  echo "internal error: SGM stub present in full_rtl source list" >&2; exit 2
fi

LOG="$OUT_DIR/build_full_rtl_probe.log"
{
  echo "# M3 full_rtl probe"
  echo "# date: $(date -Iseconds)"
  echo "# host: $(uname -a)"
  echo "# verilator: $(verilator --version)"
  echo "# cpus: $(nproc)"
  echo "# cmd:"
  printf '  %q \\\n' "${CMD[@]}"
  echo "# ---------------------------- output ----------------------------"
} > "$LOG"

# Machine-readable source manifest (order is significant only for sgm_pkg).
{
  echo "# verilator invocation:"
  printf '%q ' "${CMD[@]}"; echo
  echo "# source list:"
  for f in "${SOC_SV[@]}" ../../../rtl/rgb2tmds.v ../../../rtl/tmds_encoder.v \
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
    "${SGM_SV[@]}" "${SGM_RAM_SIM[@]}" tb_soc_link.sv; do
    printf '%s\n' "$f"
  done
} > "$OUT_DIR/sources.txt"

# Exact bytes of the full_rtl-specific inputs for this build (hash evidence).
{
  sha256sum "${SGM_SV[@]}" "${SGM_RAM_SIM[@]}" \
    "$BENCH_DIR/tb_soc_link.sv" "$BENCH_DIR/build_full_rtl_probe.sh" \
    "$PROJ_DIR/hw/soc/rtl/soc_top.sv" "$PROJ_DIR/hw/soc/rtl/soc_sgm_bridge.sv"
} > "$OUT_DIR/source_sha256.txt"

T0=$(date +%s%N)
set +e
"${CMD[@]}" 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}
set -e
T1=$(date +%s%N)
WALL_MS=$(( (T1 - T0) / 1000000 ))
{
  echo "rc=$rc"
  echo "wall_ms=$WALL_MS"
  echo "wall_s=$(awk "BEGIN{printf \"%.2f\", $WALL_MS/1000}")"
  if [[ "$LINT_ONLY" != "1" && $rc -eq 0 ]]; then
    ls -l --time-style=full-iso "$OUT_DIR/obj/Vtb_soc_link"
    file "$OUT_DIR/obj/Vtb_soc_link"
  fi
} | tee "$OUT_DIR/timing.txt" | tee -a "$LOG"
exit "$rc"
