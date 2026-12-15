#!/usr/bin/env bash
#============================================================================
# run_all.sh - datapath / wrapper regression runner (run inside WSL Ubuntu)
#
# Backend reference: SPEC_backend_axi_sv.md v0.3 section 2.5 (2 global
# synchronous 3x3 distance-weighted hole-fill passes, then in-row
# nearest/linear fallback for the residual holes; FILL_MODE/FILL_MAX_DIST
# only affect the residual fallback; MEDIAN_EN stays after filling).
#
# Builds Verilator models in a scratch directory (no build inside the repo
# path, which contains spaces) and runs:
#   * small configuration (32x12, D=32) golden compare against MATLAB vectors
#   * random in_valid bubble / out_ready backpressure stress (small + image)
#   * abort + restart, mid-frame configuration change
#   * backend configuration switches (no-backend / subpix-off / fill-off /
#     residual-linear / median / threshold / FILL_MAX_DIST / linear+median)
#   * full image 640x480 golden compare (img_exp_out.hex)
#   * legacy wrapper sgm_new_4 regressions (algo 0/384, img 0/307200)
#   * Icarus Verilog -g2012 compile + algo regression
#   * Verilator lint (-Wall -Wno-fatal) for the datapath and wrapper
#
# All logs are copied back to Bench/datapath/logs/.
# Usage:  wsl.exe -d Ubuntu -- bash /mnt/e/.../Bench/datapath/run_all.sh
#============================================================================
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../.." && pwd)"
BUILD="${SGM_BUILD_DIR:-$HOME/work/sgm_dp_build}"
LOGS="$BUILD/logs"
VEC="$BUILD/vectors"

mkdir -p "$BUILD/RTL" "$BUILD/Bench/datapath" "$BUILD/Verification_model" "$BUILD/Simulation" "$LOGS" "$VEC"
rm -f "$LOGS"/*.log

# ---------------------------------------------------------------------------
# stage sources (our files only) and needed vectors into the scratch dir
# ---------------------------------------------------------------------------
for f in sgm_pkg.sv sdp_ram.sv census_5x5_stream.sv census_5x5_stream_fpga.sv sgm_core.sv sgm_backend.sv sgm_backend_fpga.sv sgm_pango_ram_sim.sv sgm_datapath.sv sgm_new_4.sv; do
    cp "$SRC/RTL/$f" "$BUILD/RTL/$f"
done
cp "$HERE/sim_datapath.cpp" "$HERE/sim_new4.cpp" "$HERE/sim_census.cpp" "$HERE/ref_model.py" "$BUILD/Bench/datapath/"
cp "$SRC/Bench/tb_sgm_new_4_algo.v" "$BUILD/Bench/tb_sgm_new_4_algo.v"
cp "$SRC/Bench/tb_sgm_new_4.v" "$BUILD/Bench/tb_sgm_new_4.v"
for f in small_pix.hex small_exp_out.hex small_exp_disp_int.hex small_exp_conf.hex \
         small_exp_disp_sub.hex small_exp_disp_final.hex small_exp_valid_raw.hex \
         small_exp_valid_filled.hex img_pix.hex img_exp_out.hex img_exp_disp.hex \
         img_l_census.hex img_r_census.hex test_l_census.hex test_r_census.hex test_exp_disp.hex; do
    if [ -f "$SRC/Verification_model/$f" ]; then
        cp "$SRC/Verification_model/$f" "$BUILD/Verification_model/$f"
    else
        echo "WARNING: missing golden file Verification_model/$f" | tee -a "$LOGS/summary.log"
    fi
done

cd "$BUILD" || exit 1
ROOT="$(pwd)"
PASS=0
FAIL=0
: > "$LOGS/summary.log"

run_case() {
    # run_case <name> <cmd...>
    local name="$1"; shift
    echo "--- $name" >> "$LOGS/summary.log"
    if "$@" > "$LOGS/$name.log" 2>&1; then
        PASS=$((PASS + 1))
        echo "PASS  $name" | tee -a "$LOGS/summary.log"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL  $name" | tee -a "$LOGS/summary.log"
    fi
    grep -E "result|compare:|disp_sub|disp_final|result:" "$LOGS/$name.log" | sed 's/^/      /' >> "$LOGS/summary.log" || true
}

build_dp() {
    local name="$1" w="$2" h="$3" dw="${4:-5}"
    local attempt
    for attempt in 1 2 3; do
        rm -rf "$ROOT/obj_dp_$name"
        if verilator --cc -O3 -Wno-fatal -Wno-DECLFILENAME \
            --Mdir "$ROOT/obj_dp_$name" --top-module sgm_datapath \
            -GIMG_WIDTH="$w" -GIMG_HEIGHT="$h" \
            -GMAX_MATCH_DEPTH_WIDTH="$dw" \
            -CFLAGS "-O3 -DDP_W=$w -DDP_H=$h" \
            --exe --build -j 4 \
            "$ROOT/Bench/datapath/sim_datapath.cpp" \
            "$ROOT/RTL/sdp_ram.sv" "$ROOT/RTL/sgm_core.sv" \
            "$ROOT/RTL/census_5x5_stream.sv" "$ROOT/RTL/census_5x5_stream_fpga.sv" \
            "$ROOT/RTL/sgm_backend.sv" "$ROOT/RTL/sgm_backend_fpga.sv" \
            "$ROOT/RTL/sgm_pango_ram_sim.sv" "$ROOT/RTL/sgm_datapath.sv" > "$LOGS/build_dp_$name.log" 2>&1; then
            return 0
        fi
    done
    echo "BUILD FAILED: datapath $name" | tee -a "$LOGS/summary.log"
    tail -20 "$LOGS/build_dp_$name.log"
    exit 1
}

build_new4() {
    local name="$1" w="$2" h="$3"
    local attempt
    for attempt in 1 2 3; do
        rm -rf "$ROOT/obj_new4_$name"
        if verilator --cc -O3 -Wno-fatal -Wno-DECLFILENAME \
            --Mdir "$ROOT/obj_new4_$name" --top-module sgm_new_4 \
            -GIMG_WIDTH="$w" -GIMG_HEIGHT="$h" \
            -CFLAGS "-O3 -DDP_W=$w -DDP_H=$h" \
            --exe --build -j 4 \
            "$ROOT/Bench/datapath/sim_new4.cpp" \
            "$ROOT/RTL/sdp_ram.sv" "$ROOT/RTL/sgm_core.sv" \
            "$ROOT/RTL/sgm_new_4.sv" > "$LOGS/build_new4_$name.log" 2>&1; then
            return 0
        fi
    done
    echo "BUILD FAILED: sgm_new_4 $name" | tee -a "$LOGS/summary.log"
    tail -20 "$LOGS/build_new4_$name.log"
    exit 1
}

build_census() {
    local name="$1" w="$2" h="$3"
    local attempt
    for attempt in 1 2 3; do
        rm -rf "$ROOT/obj_census_$name"
        if verilator --cc -O3 -Wno-fatal -Wno-DECLFILENAME \
            --Mdir "$ROOT/obj_census_$name" --top-module census_5x5_stream \
            -GIMG_WIDTH="$w" -GIMG_HEIGHT="$h" \
            -CFLAGS "-O3 -DDP_W=$w -DDP_H=$h" \
            --exe --build -j 4 \
            "$ROOT/Bench/datapath/sim_census.cpp" \
            "$ROOT/RTL/census_5x5_stream.sv" > "$LOGS/build_census_$name.log" 2>&1; then
            return 0
        fi
    done
    echo "BUILD FAILED: census $name" | tee -a "$LOGS/summary.log"
    tail -20 "$LOGS/build_census_$name.log"
    exit 1
}

gen_exp() {
    # gen_exp <name> <conf> <cfg> <fmd>
    python3 "$ROOT/Bench/datapath/ref_model.py" --pix "$ROOT/Verification_model/small_pix.hex" \
        --w 32 --h 12 --conf "$2" --cfg "$3" --fmd "$4" \
        --out "$VEC/exp_$1.hex" > "$LOGS/ref_$1.log" 2>&1
}

echo "=== Verilator builds ==="
build_dp small 32 12
build_dp img 640 480
build_dp d64 32 12 6
build_dp d128 32 12 7
build_new4 algo 32 12
build_new4 img 640 480
build_census small 32 12
build_census img 640 480

DP_SMALL="$ROOT/obj_dp_small/Vsgm_datapath"
DP_IMG="$ROOT/obj_dp_img/Vsgm_datapath"
DP_D64="$ROOT/obj_dp_d64/Vsgm_datapath"
DP_D128="$ROOT/obj_dp_d128/Vsgm_datapath"
NEW4_ALGO="$ROOT/obj_new4_algo/Vsgm_new_4"
NEW4_IMG="$ROOT/obj_new4_img/Vsgm_new_4"
CENSUS_SMALL="$ROOT/obj_census_small/Vcensus_5x5_stream"
CENSUS_IMG="$ROOT/obj_census_img/Vcensus_5x5_stream"

SMALL_PIX="$ROOT/Verification_model/small_pix.hex"
SMALL_EXP="$ROOT/Verification_model/small_exp_out.hex"
IMG_PIX="$ROOT/Verification_model/img_pix.hex"
IMG_EXP="$ROOT/Verification_model/img_exp_out.hex"

# ---------------------------------------------------------------------------
# 0) census front-end: compare directly against MATLAB Lc/Rc
# ---------------------------------------------------------------------------
echo "=== census tests ==="
python3 "$ROOT/Bench/datapath/ref_model.py" --pix "$SMALL_PIX" --w 32 --h 12 \
    --out /dev/null --census-out "$VEC/census_small" > "$LOGS/ref_census_small.log" 2>&1
run_case census_small "$CENSUS_SMALL" --pix "$SMALL_PIX" \
    --exp-l "$VEC/census_small_l.hex" --exp-r "$VEC/census_small_r.hex"
run_case census_small_stress "$CENSUS_SMALL" --pix "$SMALL_PIX" \
    --exp-l "$VEC/census_small_l.hex" --exp-r "$VEC/census_small_r.hex" \
    --bubble 0.3 --bp 0.5 --seed 41
run_case census_img "$CENSUS_IMG" --pix "$IMG_PIX" \
    --exp-l "$ROOT/Verification_model/img_l_census.hex" \
    --exp-r "$ROOT/Verification_model/img_r_census.hex"

# ---------------------------------------------------------------------------
# 1) small configuration: default golden + stress + abort + cfg change
# ---------------------------------------------------------------------------
echo "=== small datapath tests ==="
run_case small_default "$DP_SMALL" --pix "$SMALL_PIX" --exp "$SMALL_EXP" --got "$VEC/got_small_default.hex" --max-cycles 200000
run_case small_stress_a "$DP_SMALL" --pix "$SMALL_PIX" --exp "$SMALL_EXP" --bubble 0.3 --bp 0.3 --seed 11 --max-cycles 400000
run_case small_stress_b "$DP_SMALL" --pix "$SMALL_PIX" --exp "$SMALL_EXP" --bubble 0.7 --bp 0.8 --seed 12 --max-cycles 600000
run_case small_stress_heavy "$DP_SMALL" --pix "$SMALL_PIX" --exp "$SMALL_EXP" --bubble 0.2 --bp 0.9 --seed 13 --max-cycles 2000000
run_case small_abort "$DP_SMALL" --pix "$SMALL_PIX" --exp "$SMALL_EXP" --abort-test --max-cycles 300000
run_case small_change_cfg "$DP_SMALL" --pix "$SMALL_PIX" --exp "$SMALL_EXP" --change-cfg --max-cycles 300000

# ---------------------------------------------------------------------------
# 2) backend configuration switches (expected from independent Python model,
#    which implements SPEC 2.5: 2x 3x3 weighted passes + residual row fallback)
# ---------------------------------------------------------------------------
echo "=== configuration switch tests ==="
gen_exp nobackend 8 0 0
run_case cfg_nobackend "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_nobackend.hex" --conf 8 --cfg 0 --fmd 0 --got "$VEC/got_nobackend.hex" --max-cycles 200000
gen_exp subpix_off 8 2 0
run_case cfg_subpix_off "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_subpix_off.hex" --conf 8 --cfg 2 --fmd 0 --got "$VEC/got_subpix_off.hex" --max-cycles 200000
gen_exp fill_off 8 1 0
run_case cfg_fill_off "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_fill_off.hex" --conf 8 --cfg 1 --fmd 0 --got "$VEC/got_fill_off.hex" --max-cycles 200000
gen_exp linear 8 11 0
run_case cfg_linear "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_linear.hex" --conf 8 --cfg 11 --fmd 0 --got "$VEC/got_linear.hex" --max-cycles 200000
gen_exp median 8 7 0
run_case cfg_median "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_median.hex" --conf 8 --cfg 7 --fmd 0 --got "$VEC/got_median.hex" --max-cycles 250000
gen_exp threshold0 0 3 0
run_case cfg_threshold0 "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_threshold0.hex" --conf 0 --cfg 3 --fmd 0 --got "$VEC/got_threshold0.hex" --max-cycles 200000
gen_exp threshold20 20 3 0
run_case cfg_threshold20 "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_threshold20.hex" --conf 20 --cfg 3 --fmd 0 --got "$VEC/got_threshold20.hex" --max-cycles 200000
gen_exp fmd2 8 3 2
run_case cfg_fmd2 "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_fmd2.hex" --conf 8 --cfg 3 --fmd 2 --got "$VEC/got_fmd2.hex" --max-cycles 200000
gen_exp linear_median 8 15 0
run_case cfg_linear_median "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_linear_median.hex" --conf 8 --cfg 15 --fmd 0 --got "$VEC/got_linear_median.hex" --max-cycles 300000
run_case stress_median_bp "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_median.hex" --conf 8 --cfg 7 --fmd 0 --bubble 0.4 --bp 0.5 --seed 21 --max-cycles 800000
run_case stress_linear_bp "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_linear.hex" --conf 8 --cfg 11 --fmd 0 --bubble 0.5 --bp 0.6 --seed 22 --max-cycles 800000
run_case stress_fmd2_bp "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_fmd2.hex" --conf 8 --cfg 3 --fmd 2 --bubble 0.3 --bp 0.4 --seed 23 --max-cycles 800000
run_case stress_median_heavy "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_median.hex" --conf 8 --cfg 7 --fmd 0 --bubble 0.2 --bp 0.9 --seed 24 --max-cycles 2000000
run_case stress_linear_heavy "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_linear.hex" --conf 8 --cfg 11 --fmd 0 --bubble 0.2 --bp 0.9 --seed 25 --max-cycles 2000000
run_case stress_abort_median "$DP_SMALL" --pix "$SMALL_PIX" --exp "$VEC/exp_median.hex" --conf 8 --cfg 7 --fmd 0 --abort-test --max-cycles 400000

# parameterization: D=64 / D=128 (MAX_MATCH_DEPTH_WIDTH=6/7) on the small frame
echo "=== D=64 / D=128 parameterization ==="
python3 "$ROOT/Bench/datapath/ref_model.py" --pix "$SMALL_PIX" --w 32 --h 12 --d 64 \
    --out "$VEC/exp_d64.hex" > "$LOGS/ref_d64.log" 2>&1
run_case cfg_d64 "$DP_D64" --pix "$SMALL_PIX" --exp "$VEC/exp_d64.hex" --conf 8 --cfg 3 --fmd 0 --got "$VEC/got_d64.hex" --max-cycles 300000
python3 "$ROOT/Bench/datapath/ref_model.py" --pix "$SMALL_PIX" --w 32 --h 12 --d 128 \
    --out "$VEC/exp_d128.hex" > "$LOGS/ref_d128.log" 2>&1
run_case cfg_d128 "$DP_D128" --pix "$SMALL_PIX" --exp "$VEC/exp_d128.hex" --conf 8 --cfg 3 --fmd 0 --got "$VEC/got_d128.hex" --max-cycles 300000

# ---------------------------------------------------------------------------
# 3) full image 640x480
# ---------------------------------------------------------------------------
echo "=== image 640x480 datapath tests ==="
run_case img_default "$DP_IMG" --pix "$IMG_PIX" --exp "$IMG_EXP" --got "$VEC/got_img.hex" --max-cycles 4000000
run_case img_stress_bp "$DP_IMG" --pix "$IMG_PIX" --exp "$IMG_EXP" --bubble 0.2 --bp 0.4 --seed 31 --max-cycles 8000000
run_case img_stress_heavy "$DP_IMG" --pix "$IMG_PIX" --exp "$IMG_EXP" --bubble 0.3 --bp 0.85 --seed 32 --max-cycles 12000000

# ---------------------------------------------------------------------------
# 4) legacy wrapper regressions
# ---------------------------------------------------------------------------
echo "=== sgm_new_4 wrapper regressions ==="
run_case wrapper_algo "$NEW4_ALGO" "$ROOT/Verification_model/test_l_census.hex" \
    "$ROOT/Verification_model/test_r_census.hex" "$ROOT/Verification_model/test_exp_disp.hex" \
    "$VEC/got_algo.hex" 32 12
run_case wrapper_img "$NEW4_IMG" "$ROOT/Verification_model/img_l_census.hex" \
    "$ROOT/Verification_model/img_r_census.hex" "$ROOT/Verification_model/img_exp_disp.hex" \
    "$VEC/got_img_new4.hex" 640 480

# tb_sgm_new_4 (FSM / line-FIFO control test) under Verilator --binary --timing
if verilator --binary -j 4 --timing -Wno-fatal -Wno-DECLFILENAME \
    --Mdir "$ROOT/obj_tb4" --top-module tb_sgm_new_4 \
    "$ROOT/Bench/tb_sgm_new_4.v" "$ROOT/RTL/sdp_ram.sv" \
    "$ROOT/RTL/sgm_core.sv" "$ROOT/RTL/sgm_new_4.sv" > "$LOGS/build_tb_sgm_new_4.log" 2>&1 && \
   ( cd "$ROOT" && timeout 300 "$ROOT/obj_tb4/Vtb_sgm_new_4" ) > "$LOGS/tb_sgm_new_4.log" 2>&1; then
    if grep -q "ALL TESTS PASSED" "$LOGS/tb_sgm_new_4.log"; then
        PASS=$((PASS + 1)); echo "PASS  tb_sgm_new_4" >> "$LOGS/summary.log"
    else
        FAIL=$((FAIL + 1)); echo "FAIL  tb_sgm_new_4 (no ALL TESTS PASSED)" >> "$LOGS/summary.log"
    fi
else
    FAIL=$((FAIL + 1)); echo "FAIL  tb_sgm_new_4 (build/run)" >> "$LOGS/summary.log"
fi

# ---------------------------------------------------------------------------
# 5) Icarus Verilog -g2012 compile + algo regression
# ---------------------------------------------------------------------------
echo "=== Icarus Verilog ==="
if iverilog -g2012 -o "$ROOT/icarus_algo.vvp" \
    "$ROOT/RTL/sdp_ram.sv" "$ROOT/RTL/sgm_core.sv" "$ROOT/RTL/sgm_new_4.sv" \
    "$ROOT/Bench/tb_sgm_new_4_algo.v" > "$LOGS/icarus_compile.log" 2>&1; then
    PASS=$((PASS + 1)); echo "PASS  icarus_compile" >> "$LOGS/summary.log"
else
    FAIL=$((FAIL + 1)); echo "FAIL  icarus_compile" >> "$LOGS/summary.log"
fi
grep -v "sorry: constant selects" "$LOGS/icarus_compile.log" > "$LOGS/tmp.log" 2>/dev/null || true
mv "$LOGS/tmp.log" "$LOGS/icarus_compile.log"
if iverilog -g2012 -o "$ROOT/icarus_dp.vvp" \
    "$ROOT/RTL/sdp_ram.sv" "$ROOT/RTL/sgm_core.sv" "$ROOT/RTL/census_5x5_stream.sv" \
    "$ROOT/RTL/census_5x5_stream_fpga.sv" "$ROOT/RTL/sgm_backend_fpga.sv" \
    "$ROOT/RTL/sgm_pango_ram_sim.sv" "$ROOT/RTL/sgm_backend.sv" "$ROOT/RTL/sgm_datapath.sv" > "$LOGS/icarus_dp_compile.log" 2>&1; then
    PASS=$((PASS + 1)); echo "PASS  icarus_datapath_compile" >> "$LOGS/summary.log"
else
    FAIL=$((FAIL + 1)); echo "FAIL  icarus_datapath_compile" >> "$LOGS/summary.log"
fi
grep -v "sorry: constant selects" "$LOGS/icarus_dp_compile.log" > "$LOGS/tmp.log" 2>/dev/null || true
mv "$LOGS/tmp.log" "$LOGS/icarus_dp_compile.log"
# tb_sgm_new_4_algo expects to run from Simulation/ and reads ../Verification_model
( cd "$ROOT/Simulation" && vvp "$ROOT/icarus_algo.vvp" ) > "$LOGS/icarus_algo.log" 2>&1
if grep -q "RESULT: PASS" "$LOGS/icarus_algo.log"; then
    PASS=$((PASS + 1)); echo "PASS  icarus_algo" >> "$LOGS/summary.log"
else
    FAIL=$((FAIL + 1)); echo "FAIL  icarus_algo" >> "$LOGS/summary.log"
fi
grep -E "mismatching|pixels captured|RESULT" "$LOGS/icarus_algo.log" | sed 's/^/      /' >> "$LOGS/summary.log" || true

# ---------------------------------------------------------------------------
# 6) Verilator lint (-Wall -Wno-fatal)
# ---------------------------------------------------------------------------
echo "=== Verilator lint ==="
verilator --lint-only -Wall -Wno-fatal -Wno-DECLFILENAME \
    --top-module sgm_datapath RTL/sgm_pkg.sv RTL/sdp_ram.sv \
    RTL/census_5x5_stream.sv RTL/census_5x5_stream_fpga.sv RTL/sgm_core.sv RTL/sgm_backend.sv \
    RTL/sgm_backend_fpga.sv RTL/sgm_pango_ram_sim.sv RTL/sgm_datapath.sv > "$LOGS/lint_datapath.log" 2>&1 || true
verilator --lint-only -Wall -Wno-fatal -Wno-DECLFILENAME \
    --top-module sgm_new_4 RTL/sgm_pkg.sv RTL/sdp_ram.sv \
    RTL/sgm_core.sv RTL/sgm_new_4.sv > "$LOGS/lint_wrapper.log" 2>&1 || true
if grep -q "%Error" "$LOGS/lint_datapath.log"; then
    FAIL=$((FAIL + 1)); echo "FAIL  lint_datapath" >> "$LOGS/summary.log"
else
    PASS=$((PASS + 1)); echo "PASS  lint_datapath (warnings only)" >> "$LOGS/summary.log"
fi
if grep -q "%Error" "$LOGS/lint_wrapper.log"; then
    FAIL=$((FAIL + 1)); echo "FAIL  lint_wrapper" >> "$LOGS/summary.log"
else
    PASS=$((PASS + 1)); echo "PASS  lint_wrapper (warnings only)" >> "$LOGS/summary.log"
fi

echo "============================================================" | tee -a "$LOGS/summary.log"
echo "SUMMARY: PASS=$PASS FAIL=$FAIL" | tee -a "$LOGS/summary.log"
echo "============================================================" | tee -a "$LOGS/summary.log"

# ---------------------------------------------------------------------------
# copy logs back to the repository
# ---------------------------------------------------------------------------
if [ -d "$SRC/Bench/datapath" ]; then
    mkdir -p "$SRC/Bench/datapath/logs"
    cp "$LOGS"/*.log "$SRC/Bench/datapath/logs/" 2>/dev/null || true
fi

[ "$FAIL" -eq 0 ]
