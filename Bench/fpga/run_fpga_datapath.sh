#!/usr/bin/env bash
#============================================================================
# run_fpga_datapath.sh - run the deployment data path (FPGA census + FPGA
# backend + SGM core) in Verilator against the small and full-image goldens,
# and print the measured cycles/pixel.
#
# The repository path contains spaces, so all sources are copied to a WSL
# scratch directory first.  Usage (from Windows):
#   wsl.exe -d Ubuntu -- bash /mnt/e/FPGA\ OBJ/SGM_4_PATH\ -\ dsh/Bench/fpga/run_fpga_datapath.sh
#============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD="${SGM_FPGA_BUILD:-$HOME/work/sgm_fpga_dp}"

rm -rf "$BUILD"
mkdir -p "$BUILD/RTL" "$BUILD/Bench" "$BUILD/Verification_model" "$BUILD/logs"
for f in sgm_pkg.sv sdp_ram.sv census_5x5_stream.sv census_5x5_stream_fpga.sv \
         sgm_core.sv sgm_backend.sv sgm_backend_fpga.sv sgm_pango_ram_sim.sv \
         sgm_datapath.sv; do
    cp "$ROOT/RTL/$f" "$BUILD/RTL/$f"
done
cp "$ROOT/Bench/datapath/sim_datapath.cpp" "$BUILD/Bench/"
for f in small_pix.hex small_exp_out.hex img_pix.hex img_exp_out.hex; do
    cp "$ROOT/Verification_model/$f" "$BUILD/Verification_model/$f"
done

build_case() {
    local name="$1" w="$2" h="$3"
    (cd "$BUILD" && verilator --cc -O3 -Wno-fatal -Wno-DECLFILENAME \
        --Mdir "obj_$name" --top-module sgm_datapath \
        -GIMG_WIDTH="$w" -GIMG_HEIGHT="$h" \
        -GUSE_FPGA_BACKEND=1 -GUSE_FPGA_CENSUS=1 \
        -CFLAGS "-O3 -DDP_W=$w -DDP_H=$h" --exe --build -j "$(nproc)" \
        Bench/sim_datapath.cpp \
        RTL/sdp_ram.sv RTL/sgm_core.sv RTL/census_5x5_stream.sv \
        RTL/census_5x5_stream_fpga.sv RTL/sgm_backend.sv \
        RTL/sgm_backend_fpga.sv RTL/sgm_pango_ram_sim.sv RTL/sgm_datapath.sv \
        > "logs/build_$name.log" 2>&1)
}

run_case() {
    local name="$1" w="$2" h="$3" maxc="$4"
    (cd "$BUILD" && "./obj_$name/Vsgm_datapath" \
        --pix "Verification_model/${name}_pix.hex" \
        --exp "Verification_model/${name}_exp_out.hex" \
        --max-cycles "$maxc" > "logs/run_$name.log" 2>&1) || {
            echo "FAIL: $name"
            tail -n 20 "$BUILD/logs/run_$name.log"
            return 1
        }
    echo "=== $name ==="
    grep -E "compare:|cycles:|disp_final:|input:|result:" "$BUILD/logs/run_$name.log" || true
}

build_case small 32 12
run_case small 32 12 5000000
build_case img 640 480
run_case img 640 480 5000000

echo "logs kept in $BUILD/logs"
