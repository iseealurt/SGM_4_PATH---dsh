#!/usr/bin/env bash
#============================================================================
# run_fpga_datapath_d64.sh - run the deployment data path at D=64
# (MAX_MATCH_DEPTH_WIDTH=6, compressed-q sgm_core) on the 640x480 image
# against the img_d64_* MATLAB golden vectors.
#============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD="${SGM_FPGA_D64_BUILD:-$HOME/work/sgm_fpga_dp_d64}"

rm -rf "$BUILD"
mkdir -p "$BUILD/RTL" "$BUILD/Bench" "$BUILD/Verification_model" "$BUILD/logs"
for f in sgm_pkg.sv sdp_ram.sv census_5x5_stream.sv census_5x5_stream_fpga.sv \
         sgm_core.sv sgm_backend.sv sgm_backend_fpga.sv sgm_pango_ram_sim.sv \
         sgm_datapath.sv; do
    cp "$ROOT/RTL/$f" "$BUILD/RTL/$f"
done
cp "$ROOT/Bench/datapath/sim_datapath.cpp" "$BUILD/Bench/"
cp "$ROOT/Verification_model/img_d64_pix.hex" "$BUILD/Verification_model/"
cp "$ROOT/Verification_model/img_d64_exp_out.hex" "$BUILD/Verification_model/"

(cd "$BUILD" && verilator --cc -O3 -Wno-fatal -Wno-DECLFILENAME \
    --Mdir obj_img_d64 --top-module sgm_datapath \
    -GIMG_WIDTH=640 -GIMG_HEIGHT=480 -GMAX_MATCH_DEPTH_WIDTH=6 \
    -GUSE_FPGA_BACKEND=1 -GUSE_FPGA_CENSUS=1 \
    -CFLAGS "-O3 -DDP_W=640 -DDP_H=480" --exe --build -j "$(nproc)" \
    Bench/sim_datapath.cpp \
    RTL/sdp_ram.sv RTL/sgm_core.sv RTL/census_5x5_stream.sv \
    RTL/census_5x5_stream_fpga.sv RTL/sgm_backend.sv \
    RTL/sgm_backend_fpga.sv RTL/sgm_pango_ram_sim.sv RTL/sgm_datapath.sv \
    > logs/build_img_d64.log 2>&1)

(cd "$BUILD" && ./obj_img_d64/Vsgm_datapath \
    --pix Verification_model/img_d64_pix.hex \
    --exp Verification_model/img_d64_exp_out.hex \
    --max-cycles 5000000 > logs/run_img_d64.log 2>&1) || {
        echo "FAIL: img_d64"; tail -n 20 "$BUILD/logs/run_img_d64.log"; exit 1; }

echo "=== img_d64 ==="
grep -E "compare:|cycles:|disp_final:|input:|result:" "$BUILD/logs/run_img_d64.log" || true
echo "logs kept in $BUILD/logs"
