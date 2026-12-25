#!/usr/bin/env bash
# SoC Link Bench — temporary waveform viewer launcher (ModelSim WLF View).
#
# Single bash entry point for the whole pipeline (replaces the old PowerShell wrapper):
#   1) WSL: trace-enabled Verilator sim -> FST in /dev/shm (RAM)
#           -> fst2vcd + sanitize -> VCD (WSL temp, deleted after vcd2wlf)
#   2) WSL bash -> Windows vcd2wlf.exe (via WSL interop) -> WLF in Windows
#      %TEMP%\soclink_wave.XXXXXX (deleted when ModelSim closes unless --keep)
#   3) vsim.exe -view <wlf> -do wave.do -> ModelSim "Wave" window with the key
#      signals preloaded from wave.do.tpl. Nothing permanent is left in the repo.
#
# Why ModelSim: GTKWave 3.3.116 (GTK3) opens as a blank white window under this
# machine's WSLg, so this script uses ModelSim's native Windows WLF viewer.
#
# Usage (bare `bash` in PowerShell is WSL Ubuntu bash; Linux path is required):
#   bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/bench/wave_gui.sh"
# Or from inside WSL / Git Bash:
#   ./wave_gui.sh [options]
# Options:
#   --mode e2e|boot   default e2e (first RAW display window, 300 us at 17.65-17.95 ms)
#   --start-ns N      absolute sim time in ns to start tracing
#   --end-ns N        absolute sim time in ns to stop simulation (0 = natural end)
#   --no-build        reuse the trace-enabled Verilator binary in WSL
#   --keep            keep temp WLF/%TEMP% dir after closing ModelSim
#   --capture-only    stop after writing the sanitized VCD (no vcd2wlf/vsim)
set -euo pipefail

MODE="e2e"
START_NS=""
END_NS=""
NO_BUILD=0
KEEP=0
CAPTURE_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:-}"; shift 2;;
    --start-ns) START_NS="${2:-}"; shift 2;;
    --end-ns) END_NS="${2:-}"; shift 2;;
    --no-build) NO_BUILD=1; shift;;
    --keep) KEEP=1; shift;;
    --capture-only) CAPTURE_ONLY=1; shift;;
    -h|--help) sed -n '1,25p' "$0"; exit 0;;
    *) echo "unknown argument: $1 (use --help)"; exit 2;;
  esac
done
if [ "$MODE" != "e2e" ] && [ "$MODE" != "boot" ]; then echo "--mode must be e2e or boot"; exit 2; fi
if [ "$MODE" = "e2e" ]; then
  [ -n "$START_NS" ] || START_NS=17650000
  [ -n "$END_NS" ] || END_NS=17950000
else
  [ -n "$START_NS" ] || START_NS=0
  [ -n "$END_NS" ] || END_NS=1000000
fi
case "$START_NS" in ''|*[!0-9]*) echo "--start-ns must be a non-negative integer"; exit 2;; esac
case "$END_NS" in ''|*[!0-9]*) echo "--end-ns must be a non-negative integer"; exit 2;; esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINK="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCH="$SCRIPT_DIR"
WB="/root/sgm_sim/link/wave_build"
OUT="/dev/shm/soclink_wave_$$.fst"
VCD="/root/sgm_sim/link/wave_build/soclink_wave.vcd"
LOG="$WB/wave_run.log"
MODELSIM_DIR="${MODELSIM_DIR:-/mnt/c/modeltech64_2020.4/win64}"
VCD2WLF="${VCD2WLF:-$MODELSIM_DIR/vcd2wlf.exe}"
VSIM="${VSIM:-$MODELSIM_DIR/vsim.exe}"
DO_TEMPLATE="$BENCH/wave.do.tpl"
TMP_LINUX=""
mkdir -p "$WB"
cleanup() {
  rm -f "$OUT"
  if [ "$KEEP" -eq 0 ] && [ -n "${TMP_LINUX:-}" ]; then
    rm -rf "$TMP_LINUX"
  fi
}
trap cleanup EXIT

# WSL2 normally registers WSLInterop automatically. Some systemd-booted
# sessions lose the binfmt entry; restore the standard entry when writable.
ensure_wsl_interop() {
  if [ ! -e /proc/sys/fs/binfmt_misc/WSLInterop ] && [ -w /proc/sys/fs/binfmt_misc/register ]; then
    printf '%s\n' ':WSLInterop:M::MZ::/init:PF' > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
  fi
}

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
  ARGS=()
fi
ARGS+=(+WAVE_FILE="$OUT" +WAVE_START_NS="$START_NS")
if [ "$END_NS" -gt 0 ]; then ARGS+=(+WAVE_END_NS="$END_NS"); fi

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
if [ "$CAPTURE_ONLY" -eq 1 ]; then exit 0; fi

# ---- Windows-side steps (ModelSim vcd2wlf + WLF View) from WSL bash ----
ensure_wsl_interop
if [ ! -r "$VCD2WLF" ] || [ ! -r "$VSIM" ]; then
  echo "[wave] ModelSim not found: $VCD2WLF / $VSIM"; exit 1
fi
TEMP_WIN="$(cmd.exe /c 'echo %TEMP%' 2>/dev/null | tr -d '\r\n' || true)"
if [ -z "$TEMP_WIN" ]; then
  echo "[wave] cannot query Windows %TEMP% (WSL interop unavailable)."
  echo "       Check /proc/sys/fs/binfmt_misc/WSLInterop or run: printf '%s\\n' ':WSLInterop:M::MZ::/init:PF' > /proc/sys/fs/binfmt_misc/register"
  exit 1
fi
TEMP_LINUX="$(wslpath -u "$TEMP_WIN")"
mkdir -p "$TEMP_LINUX"
TMP_LINUX="$(mktemp -d "$TEMP_LINUX/soclink_wave.XXXXXX")"
TMP_WIN="$(wslpath -w "$TMP_LINUX")"
WLF_LINUX="$TMP_LINUX/wave.wlf"
WLF_WIN="$(wslpath -w "$WLF_LINUX")"
DO_LINUX="$TMP_LINUX/wave.do"
DO_WIN="$(wslpath -w "$DO_LINUX")"
VCD_WIN="$(wslpath -w "$VCD")"

START_US="$(awk -v v="$START_NS" 'BEGIN { printf "%.3f", v/1000.0 }')"
END_US="$(awk -v v="$END_NS" 'BEGIN { printf "%.3f", v/1000.0 }')"
if [ ! -r "$DO_TEMPLATE" ]; then echo "[wave] missing template: $DO_TEMPLATE"; exit 1; fi
sed -e "s/__START_US__/${START_US}/g" -e "s/__END_US__/${END_US}/g" "$DO_TEMPLATE" > "$DO_LINUX"

echo "[wave] vcd2wlf: VCD(49MB-class) -> WLF ..."
VCD2WLF_LOG="$TMP_LINUX/vcd2wlf.log"
set +e
"$VCD2WLF" "$VCD_WIN" "$WLF_WIN" > "$VCD2WLF_LOG" 2>&1
RC=$?
set -e
if [ "$RC" -ne 0 ] || grep -q 'Error' "$VCD2WLF_LOG"; then
  echo "[wave] vcd2wlf failed (rc=$RC):"; tail -40 "$VCD2WLF_LOG"; exit 1
fi
if [ ! -s "$WLF_LINUX" ]; then echo "[wave] WLF missing/too small: $WLF_LINUX"; exit 1; fi
WLF_BYTES="$(stat -c%s "$WLF_LINUX")"
if [ "$WLF_BYTES" -lt 100000 ]; then echo "[wave] WLF too small ($WLF_BYTES bytes)"; exit 1; fi
echo "[wave] WLF: $(awk -v n="$WLF_BYTES" 'BEGIN { printf "%.1f", n/1048576 }') MB"
rm -f "$VCD"   # delete intermediate VCD right away

echo "[wave] opening ModelSim (WLF View) ..."
echo "[wave] A 'Wave' window with key signals will appear. Close ModelSim (File -> Exit) to finish and delete temp files."
set +e
( cd "$TMP_LINUX" && "$VSIM" -view "$WLF_WIN" -do "$DO_WIN" )
RC=$?
set -e
if [ "$RC" -ne 0 ]; then echo "[wave] vsim failed (rc=$RC)"; exit 1; fi
sleep 0.5

if [ "$KEEP" -eq 1 ]; then
  echo "[wave] ModelSim closed; temp files kept in $TMP_WIN (use --keep)."
else
  echo "[wave] ModelSim closed; temp WLF removed ($TMP_WIN, not kept)."
  rm -rf "$TMP_LINUX"
  TMP_LINUX=""
fi
exit 0
