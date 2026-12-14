#!/usr/bin/env bash
# =============================================================================
# run_verilator.sh - real-image regression with Verilator
#
# Verilator compiles the RTL to C++, which makes it roughly two orders of
# magnitude faster than an interpreted simulator on this design.
#
# Usage:
#   ./run_verilator.sh [MAX_MATCH_DEPTH_WIDTH] [IMG_WIDTH] [IMG_HEIGHT]
#   defaults: 5  ->  D = 32, 640x480
#
# Prerequisites:
#   - verilator 5.x, a C++ compiler and GNU make
#     (Ubuntu/Debian: sudo apt install verilator g++)
#   - stimulus and reference generated first, see the README section
#     "Regenerating the reference and stimulus data"
#
# Notes:
#   - GNU make cannot build in a path containing spaces, and Verilator writes
#     the C++ source name into its generated makefile unquoted. The harness is
#     therefore copied into a scratch directory under $TMPDIR and built there,
#     so a checkout like "E:\FPGA OBJ\SGM_4_PATH - dsh" still works.
#   - UNOPTFLAT is suppressed: the WTA pairwise tree is reported as circular
#     combinational logic, which is a known property of that tree and does not
#     affect correctness (results are bit-exact against MATLAB).
#
# Output: ../Verification_model/img_got_disp.hex (same format as the other flows)
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

DW=${1:-5}
W=${2:-640}
H=${3:-480}
D=$((1 << DW))

echo "== Verilator : W=$W H=$H D=$D (MAX_MATCH_DEPTH_WIDTH=$DW) =="

BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sgm_verilator.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

cp "$HERE/verilator/sim_main.cpp" "$BUILD_DIR/sim_main.cpp"

(
    cd "$BUILD_DIR"
    verilator --cc -O3 -Wno-fatal -Wno-UNOPTFLAT \
        --Mdir "$BUILD_DIR" \
        --top-module sgm_new_4 \
        -GMAX_MATCH_DEPTH_WIDTH="$DW" \
        -GIMG_WIDTH="$W" \
        -GIMG_HEIGHT="$H" \
        --exe --build -j "$(nproc)" -CFLAGS "-O3" \
        sim_main.cpp \
        "$HERE/../RTL/sdp_ram.sv" \
        "$HERE/../RTL/sgm_fifo_legacy.sv" \
        "$HERE/../RTL/sgm_core.sv" \
        "$HERE/../RTL/sgm_new_4.sv"
)

# run from this directory: the harness reads ../Verification_model/*.hex
"$BUILD_DIR/Vsgm_new_4" "$W" "$H"
