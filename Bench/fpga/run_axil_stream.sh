#!/usr/bin/env bash
#============================================================================
# run_axil_stream.sh [d32|d64] - end-to-end AXI4-Lite streaming throughput
# bench for sgm_axil_top at 100 MHz AXI / 62.5 MHz SGM (640x480, D=32/64).
#============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MODE="${1:-d32}"
DW=5
if [ "$MODE" = "d64" ]; then DW=6; fi
BUILD="${SGM_AXIL_STREAM_BUILD:-$HOME/work/sgm_axil_stream_$MODE}"

rm -rf "$BUILD"
mkdir -p "$BUILD"
for f in sgm_pkg.sv sdp_ram.sv census_5x5_stream.sv census_5x5_stream_fpga.sv \
         sgm_core.sv sgm_backend.sv sgm_backend_fpga.sv sgm_pango_ram_sim.sv \
         sgm_datapath.sv sgm_async_fifo.sv sgm_pango_ram_2clk_sim.sv \
         sgm_axil_ctrl.sv sgm_axil_top.sv; do
    cp "$ROOT/RTL/$f" "$BUILD/$f"
done
cp "$ROOT/Bench/fpga/tb_axil_stream.sv" "$BUILD/"
(
    cd "$BUILD"
    verilator --binary --timing -O3 -Wno-fatal -Wno-DECLFILENAME \
        --Mdir obj --top-module tb_axil_stream \
        -GDW="$DW" \
        tb_axil_stream.sv sgm_pkg.sv sdp_ram.sv census_5x5_stream_fpga.sv \
        sgm_core.sv sgm_backend_fpga.sv sgm_pango_ram_sim.sv sgm_datapath.sv \
        sgm_async_fifo.sv sgm_pango_ram_2clk_sim.sv sgm_axil_ctrl.sv \
        sgm_axil_top.sv > build.log 2>&1
    ./obj/Vtb_axil_stream | tee run.log
)
