#!/usr/bin/env bash
# =============================================================================
# run_axi.sh - Verilator BFM regression for the AXI4-Full / AXI4-Lite backend
#
# Usage (from WSL or any bash; paths may contain spaces):
#   ./run_axi.sh lint    # Verilator -Wall lint of the AXI/top RTL (+ stub)
#   ./run_axi.sh stub    # stub datapath: full protocol / error / stub-data suite
#   ./run_axi.sh small   # real datapath, 32x12 D=32: protocol + small golden hex
#   ./run_axi.sh img     # real datapath, 640x480 D=32: img golden hex
#   ./run_axi.sh img128  # real datapath, 640x480 D=128: img_d128 golden hex
#   ./run_axi.sh icarus  # 4-state Icarus smoke test (no-X checks; real datapath if present)
#   ./run_axi.sh all     # lint + stub + small + img (+ icarus)
#   ./run_axi.sh release # all + img128 (full release regression)
#
# Environment:
#   KEEP_WORK=1   keep the temporary build directory (printed at start)
#   BUILD_ONLY=1  build binaries but do not run them
#
# The repository path contains spaces, so all sources are copied into a scratch
# directory under $TMPDIR and built there (see ~/.dsh/AGENTS.md).  Golden data
# files are copied to $WORK/data (large /mnt/e 9p reads are slow).
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MODE="${1:-all}"
VERILATOR="${VERILATOR:-verilator}"
JOBS="$(nproc)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sgm_axi.XXXXXX")"
if [ "${KEEP_WORK:-0}" = "1" ]; then
    trap 'echo "build dir kept: $WORK"' EXIT
else
    trap 'rm -rf "$WORK"' EXIT
fi
echo "== SGM AXI regression ==  mode=$MODE  root=$ROOT"
echo "== work dir: $WORK"

mkdir -p "$WORK/rtl" "$WORK/bench" "$WORK/data"
cp "$ROOT/RTL/sgm_fifo_axi.sv"   "$WORK/rtl/"
cp "$ROOT/RTL/sgm_axil_slave.sv" "$WORK/rtl/"
cp "$ROOT/RTL/sgm_axi_slave.sv"  "$WORK/rtl/"
cp "$ROOT/RTL/sgm_top.sv"        "$WORK/rtl/"
cp "$ROOT/RTL/sgm_datapath_dualclk.sv" "$WORK/rtl/"
cp "$ROOT/RTL/sgm_async_fifo.sv" "$WORK/rtl/"
cp "$ROOT/RTL/sgm_pango_ram_2clk_sim.sv" "$WORK/rtl/"
cp "$ROOT/Bench/axi/sgm_datapath_stub.sv" "$WORK/bench/"
cp "$ROOT/Bench/axi/axi_bfm.cpp" "$WORK/bench/"

# real datapath sources (owned by rtl-datapath)
REAL_RTL_FILES=()
for f in sgm_pkg.sv census_5x5_stream.sv census_5x5_stream_fpga.sv sgm_core.sv sgm_backend.sv sgm_backend_fpga.sv sgm_pango_ram_sim.sv sgm_datapath.sv sdp_ram.sv; do
    if [ -f "$ROOT/RTL/$f" ]; then
        cp "$ROOT/RTL/$f" "$WORK/rtl/"
        REAL_RTL_FILES+=("$WORK/rtl/$f")
    fi
done

AXI_RTL=("$WORK/rtl/sgm_fifo_axi.sv" "$WORK/rtl/sgm_axil_slave.sv"
         "$WORK/rtl/sgm_axi_slave.sv" "$WORK/rtl/sgm_top.sv"
         "$WORK/rtl/sgm_datapath_dualclk.sv" "$WORK/rtl/sgm_async_fifo.sv"
         "$WORK/rtl/sgm_pango_ram_2clk_sim.sv")

lint_axi() {
    echo "-- Verilator lint (AXI/top + stub, -Wall) --"
    (
        cd "$WORK"
        "$VERILATOR" --lint-only -Wall --top-module sgm_top \
            "${AXI_RTL[@]}" "$WORK/bench/sgm_datapath_stub.sv"
    )
    echo "LINT (AXI/top + stub): PASS"
    if [ -f "$WORK/rtl/sgm_datapath.sv" ]; then
        echo "-- Verilator lint (integrated with real datapath, -Wall -Wno-fatal) --"
        (
            cd "$WORK"
            "$VERILATOR" --lint-only -Wall -Wno-fatal --top-module sgm_top \
                "${AXI_RTL[@]}" "${REAL_RTL_FILES[@]}" 2>&1 | tail -n 30
        )
    fi
}

# build_top <name> <W> <H> <stub|real> [max_match_depth_width=5]
build_top() {
    local name="$1" W="$2" H="$3" kind="$4" DW="${5:-5}"
    local mdir="$WORK/obj_$name"
    local srcs=("${AXI_RTL[@]}")
    local cflags="-O2 -DSGM_IMG_W=$W -DSGM_IMG_H=$H -DSGM_MAX_DEPTH_W=$DW"
    if [ "$kind" = "stub" ]; then
        srcs+=("$WORK/bench/sgm_datapath_stub.sv")
        cflags="$cflags -DSTUB_DATAPATH"
    else
        if [ ! -f "$WORK/rtl/sgm_datapath.sv" ]; then
            echo "ERROR: RTL/sgm_datapath.sv not found (real datapath not ready)" >&2
            return 1
        fi
        srcs+=("${REAL_RTL_FILES[@]}")
    fi
    echo "-- building $name (W=$W H=$H $kind) --"
    (
        cd "$WORK"
        "$VERILATOR" --cc --exe --build -j "$JOBS" -O3 \
            -Wno-fatal -Wno-UNOPTFLAT \
            --top-module sgm_top \
            -GIMG_WIDTH="$W" -GIMG_HEIGHT="$H" \
            -GMAX_MATCH_DEPTH_WIDTH="$DW" -GSGM_P1=3 -GSGM_P2=24 -GSGM_INVALID_COST=48 \
            -GAXI_ADDR_WIDTH=32 -GAXI_DATA_WIDTH=64 -GAXI_ID_WIDTH=4 \
            -GAXIL_ADDR_WIDTH=8 -GCONF_THRESH_DEFAULT=8 \
            --x-initial unique --x-assign unique \
            --Mdir "$mdir" \
            -CFLAGS "$cflags" \
            "${srcs[@]}" "$WORK/bench/axi_bfm.cpp" \
            > "$WORK/build_$name.log" 2>&1 || { tail -n 60 "$WORK/build_$name.log"; return 1; }
    )
    echo "   built $mdir/Vsgm_top"
}

copy_data() {
    for f in small_pix.hex small_exp_out.hex img_pix.hex img_exp_out.hex \
             img_d128_pix.hex img_d128_exp_out.hex; do
        if [ -f "$ROOT/Verification_model/$f" ]; then
            cp "$ROOT/Verification_model/$f" "$WORK/data/"
        fi
    done
}

run_stub() {
    build_top stub 32 12 stub
    if [ "${BUILD_ONLY:-0}" = "1" ]; then return 0; fi
    echo "-- running stub suite --"
    "$WORK/obj_stub/Vsgm_top" --seed 1
}

run_small() {
    build_top small 32 12 real
    if [ "${BUILD_ONLY:-0}" = "1" ]; then return 0; fi
    copy_data
    if [ ! -f "$WORK/data/small_pix.hex" ] || [ ! -f "$WORK/data/small_exp_out.hex" ]; then
        echo "ERROR: small golden vectors missing in Verification_model/" >&2
        return 1
    fi
    echo "-- running small (32x12) real-datapath regression --"
    "$WORK/obj_small/Vsgm_top" --seed 11 --maxcycles 10000000 \
        --label small --maxburst 64 --wbefore 30 --wgap 20 --bready 70 --rready 60 \
        --awdelay 2 --ardelay 2 \
        --pix "$WORK/data/small_pix.hex" --exp "$WORK/data/small_exp_out.hex"
}

run_img() {
    build_top img 640 480 real
    if [ "${BUILD_ONLY:-0}" = "1" ]; then return 0; fi
    copy_data
    if [ ! -f "$WORK/data/img_pix.hex" ] || [ ! -f "$WORK/data/img_exp_out.hex" ]; then
        echo "ERROR: img golden vectors missing in Verification_model/" >&2
        return 1
    fi
    echo "-- running img (640x480) real-datapath regression --"
    "$WORK/obj_img/Vsgm_top" --seed 7 --maxcycles 30000000 \
        --label img --maxburst 256 --wbefore 5 --wgap 0 --bready 100 --rready 100 \
        --pix "$WORK/data/img_pix.hex" --exp "$WORK/data/img_exp_out.hex"
}

run_img128() {
    build_top img128 640 480 real 7
    if [ "${BUILD_ONLY:-0}" = "1" ]; then return 0; fi
    copy_data
    if [ ! -f "$WORK/data/img_d128_pix.hex" ] || [ ! -f "$WORK/data/img_d128_exp_out.hex" ]; then
        echo "ERROR: img_d128 golden vectors missing in Verification_model/ (run run_golden_d128 in MATLAB)" >&2
        return 1
    fi
    echo "-- running img128 (640x480, D=128) real-datapath regression --"
    "$WORK/obj_img128/Vsgm_top" --seed 7 --maxcycles 30000000 \
        --label img_d128 --maxburst 256 --wbefore 5 --wgap 0 --bready 100 --rready 100 \
        --pix "$WORK/data/img_d128_pix.hex" --exp "$WORK/data/img_d128_exp_out.hex"
}

run_icarus() {
    local work="$WORK/iverilog"
    mkdir -p "$work"
    local srcs=("${AXI_RTL[@]}")
    if [ -f "$WORK/rtl/sgm_datapath.sv" ]; then
        srcs+=("${REAL_RTL_FILES[@]}")
        echo "-- Icarus 4-state smoke (real datapath) --"
    else
        srcs+=("$WORK/bench/sgm_datapath_stub.sv")
        echo "-- Icarus 4-state smoke (stub datapath) --"
    fi
    cp "$ROOT/Bench/axi/tb_axi_smoke.v" "$work/"
    (
        cd "$work"
        iverilog -g2012 -o axi_smoke.vvp -s tb_axi_smoke "${srcs[@]}" tb_axi_smoke.v \
            2> "$work/iv_compile.log" || { cat "$work/iv_compile.log"; return 1; }
        vvp axi_smoke.vvp
    ) | tee "$work/smoke.log"
    grep -q "SMOKE: PASS" "$work/smoke.log"
}

case "$MODE" in
    lint)  lint_axi ;;
    stub)  run_stub ;;
    small) run_small ;;
    img)   run_img ;;
    img128) run_img128 ;;
    icarus) run_icarus ;;
    all)
        lint_axi
        run_stub
        if [ -f "$ROOT/RTL/sgm_datapath.sv" ]; then
            run_small
            run_img
            run_icarus
        else
            echo "NOTE: RTL/sgm_datapath.sv not present; skipped real-datapath runs"
        fi
        ;;
    release)
        lint_axi
        run_stub
        run_small
        run_img
        run_img128
        run_icarus
        ;;
    *)
        echo "usage: $0 [lint|stub|small|img|img128|icarus|all|release]" >&2
        exit 2
        ;;
esac
