#!/usr/bin/env bash
#============================================================================
# run_backend_full.sh - bit-exact comparison of RTL/sgm_backend_fpga.sv
# against the behavioural reference RTL/sgm_backend.sv over seven configs
# (default, fill off, subpixel off, linear fallback, fill_max_dist, and two
# backpressure variants).  Frames: 16x8, 64x24 and 640x480.
#============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD="${SGM_BACKEND_BUILD:-$HOME/work/sgm_backend_full}"

rm -rf "$BUILD"
mkdir -p "$BUILD/RTL" "$BUILD/logs"
for f in sgm_pkg.sv sdp_ram.sv sgm_backend.sv sgm_backend_fpga.sv \
         sgm_pango_ram_sim.sv; do
    cp "$ROOT/RTL/$f" "$BUILD/RTL/$f"
done
cp "$ROOT/Bench/fpga/tb_backend_full.sv" "$BUILD/"

for wh in "16 8" "64 24" "640 480"; do
    read -r w h <<< "$wh"
    name="${w}x${h}"
    (cd "$BUILD" && verilator --binary --timing -O3 -Wno-fatal -Wno-DECLFILENAME \
        --Mdir "obj_$name" --top-module tb_backend_full \
        -GW="$w" -GH="$h" tb_backend_full.sv \
        RTL/sgm_pango_ram_sim.sv RTL/sgm_backend.sv RTL/sgm_backend_fpga.sv \
        > "logs/build_$name.log" 2>&1)
    (cd "$BUILD" && "./obj_$name/Vtb_backend_full" > "logs/final_$name.log" 2>&1)
    echo "=== $name ==="
    grep -E "CFG[0-9] (PASS|FAIL|TIMEOUT)|MISMATCH" "$BUILD/logs/final_$name.log" || true
    if grep -q "FAIL\|TIMEOUT" "$BUILD/logs/final_$name.log"; then
        echo "backend comparison FAILED for $name"
        exit 1
    fi
done
echo "logs kept in $BUILD/logs"
