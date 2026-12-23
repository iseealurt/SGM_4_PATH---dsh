#!/usr/bin/env bash
# SoC Link Bench — temporary waveform script, WSL side (used by wave_gui.ps1).
# Builds a trace-enabled Verilator model, runs a short simulation window, and converts
# the FST waveform to a VCD that ModelSim's vcd2wlf / WLF View can read.
# The FST lives in /dev/shm (RAM); the intermediate VCD is removed by wave_gui.ps1
# after vcd2wlf completes. Nothing is kept permanently.
#
# Usage (normally called by wave_gui.ps1):
#   bash wave_gui.sh [--mode e2e|boot] [--start-ns N] [--end-ns N] [--no-build]
# Defaults: e2e -> 17,650,000..17,950,000 ns (300 us at the start of the RAW display
#          region of display frame 1); boot -> 0..1,000,000 ns (1 ms).
set -euo pipefail

MODE="e2e"
START_NS=""
END_NS=""
NO_BUILD=0
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:-}"; shift 2;;
    --start-ns) START_NS="${2:-}"; shift 2;;
    --end-ns) END_NS="${2:-}"; shift 2;;
    --no-build) NO_BUILD=1; shift;;
    -h|--help) sed -n '1,18p' "$0"; exit 0;;
    *) echo "unknown argument: $1 (use --help)"; exit 2;;
  esac
done
if [ "$MODE" != "e2e" ] && [ "$MODE" != "boot" ]; then echo "--mode must be e2e or boot"; exit 2; fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINK="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCH="$SCRIPT_DIR"
WB="/root/sgm_sim/link/wave_build"
OUT="/dev/shm/soclink_wave_$$.fst"
VCD="/root/sgm_sim/link/wave_build/soclink_wave.vcd"
LOG="$WB/wave_run.log"
mkdir -p "$WB"
cleanup() { rm -f "$OUT"; }
trap cleanup EXIT

if [ "$NO_BUILD" -eq 0 ] || [ ! -x "$WB/obj/Vtb_soc_link" ]; then
  echo "[wave] building trace-enabled Verilator model (-DWAVE_TRACE --trace-fst --trace-depth 5) ..."
  cd "$BENCH"
  SOC_SV=()
  for f in ../../../rtl/*.sv; do
    b="$(basename "$f")"
    case "$b" in
      soc_ov5640_init.sv|soc_ov5640_table.sv) ;;
      *) SOC_SV+=("$f") ;;
    esac
  done
  if ! verilator --binary --timing --trace-fst --trace-depth 5 -DWAVE_TRACE \
      --top-module tb_soc_link -Wno-fatal -Wno-lint -Wno-style -j 4 \
      --Mdir "$WB/obj" --timescale 1ns/1ps \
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
      tb_soc_link.sv > "$WB/build.log" 2>&1; then
    echo "[wave] Verilator build failed; tail of $WB/build.log:"; tail -20 "$WB/build.log"; exit 1
  fi
fi
cd "$WB/obj"

if [ "$MODE" = "e2e" ]; then
  [ -n "$START_NS" ] || START_NS=17650000
  [ -n "$END_NS" ] || END_NS=17950000
  # latest job dir that has generated frame hex files
  JOB="$(ls -td "$LINK"/artifacts/jobs/*/ 2>/dev/null | while read -r d; do
           if [ -f "$d/frames_left.hex" ] && [ -f "$d/frames_right.hex" ] && [ -f "$d/golden_crc.hex" ]; then echo "$d"; break; fi
         done)"
  if [ -z "${JOB:-}" ]; then
    echo "[wave] no job directory with frames_left/right.hex+golden_crc.hex under $LINK/artifacts/jobs."
    echo "       Run the e2e scenario once first (python -m soclink.cli run e2e_raw_3pairs)."
    exit 1
  fi
  WJ="/root/sgm_sim/link/wave_job"
  mkdir -p "$WJ"
  cp "$JOB/frames_left.hex" "$JOB/frames_right.hex" "$JOB/golden_crc.hex" "$JOB/meta.json" "$WJ/"
  mkdir -p /root/sgm_sim/link/mem_equiv
  cp "$LINK/mem_equiv/lat_profile_v1.hex" /root/sgm_sim/link/mem_equiv/lat_profile_v1.hex 2>/dev/null || true
  ARGS=(+E2E +NPAIRS=1 +EARLY_STOP +NO_DUMP +JOB_DIR="$WJ" +MEM_LAT_HEX=/root/sgm_sim/link/mem_equiv/lat_profile_v1.hex)
else
  [ -n "$START_NS" ] || START_NS=0
  [ -n "$END_NS" ] || END_NS=1000000
  ARGS=()
fi
ARGS+=(+WAVE_FILE="$OUT" +WAVE_START_NS="$START_NS")
if [ "$END_NS" -gt 0 ] 2>/dev/null; then ARGS+=(+WAVE_END_NS="$END_NS"); fi

echo "[wave] running Verilator sim (mode=$MODE window=${START_NS}..${END_NS} ns); log: $LOG"
echo "[wave] ($(date +%H:%M:%S)) simulating with tracing enabled, please wait ..."
set +e
stdbuf -oL -eL timeout 1800 ./Vtb_soc_link "${ARGS[@]}" > "$LOG" 2>&1
RC=$?
set -e
if [ ! -s "$OUT" ]; then
  echo "[wave] no waveform produced (rc=$RC); tail of $LOG:"; tail -25 "$LOG"; exit 1
fi
echo "[wave] FST: $(ls -lh "$OUT" | awk '{print $5}') (in /dev/shm RAM)"

# FST -> VCD, then make it palatable for ModelSim 2020.4 vcd2wlf:
#   * fst2vcd emits $var types logic/int/longint/parameter/real_parameter; vcd2wlf only
#     understands wire/reg, so normalize all $var kinds to wire.
#   * the real parameter UART_BIT_NS emits an illegal 'r...' value line for vcd2wlf;
#     drop that one variable and all real-valued change lines.
echo "[wave] converting FST -> VCD (ModelSim-compatible) ..."
rm -f "$VCD"
fst2vcd "$OUT" \
  | sed -E 's/^\$var [A-Za-z_]+ /$var wire /' \
  | grep -v 'UART_BIT_NS' \
  | grep -v '^r' > "$VCD"
if [ ! -s "$VCD" ]; then echo "[wave] VCD conversion produced no data"; exit 1; fi
echo "[wave] VCD: $(ls -lh "$VCD" | awk '{print $5}') at $VCD"
rm -f "$OUT"
echo "WAVE_VCD=$VCD"
echo "WAVE_START_NS=$START_NS WAVE_END_NS=$END_NS"
