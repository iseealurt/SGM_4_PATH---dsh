#!/usr/bin/env bash
# =============================================================================
# run_iverilog.sh - real-image regression with Icarus Verilog
#
# Icarus is open source and needs no licence, so this is the easiest way to
# reproduce the verification on any machine.
#
# Usage:
#   ./run_iverilog.sh [MAX_MATCH_DEPTH_WIDTH] [IMG_WIDTH] [IMG_HEIGHT]
#   defaults: 5  ->  D = 32, 640x480
#
# Prerequisites:
#   - iverilog installed        (Ubuntu/Debian: sudo apt install iverilog)
#   - stimulus and reference generated first, see the README section
#     "Regenerating the reference and stimulus data"
#
# Output: ../Verification_model/img_got_disp.hex (same format as the other flows)
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"

DW=${1:-5}
W=${2:-640}
H=${3:-480}
D=$((1 << DW))

echo "== Icarus Verilog : W=$W H=$H D=$D (MAX_MATCH_DEPTH_WIDTH=$DW) =="

iverilog -g2012 \
    -Ptb_sgm_new_4_img.MAX_MATCH_DEPTH_W="$DW" \
    -Ptb_sgm_new_4_img.IMG_WIDTH="$W" \
    -Ptb_sgm_new_4_img.IMG_HEIGHT="$H" \
    -o "tb_img_d${D}.vvp" \
    ../RTL/sdp_ram.sv ../RTL/sgm_fifo_legacy.sv ../RTL/sgm_core.sv ../RTL/sgm_new_4.sv ../Bench/tb_sgm_new_4_img.v

vvp "tb_img_d${D}.vvp"
