#!/bin/bash
# Camera-path unit tests with Icarus Verilog (WSL Ubuntu, iverilog -g2012).
# Usage: wsl.exe -d Ubuntu -- bash <this file>   (or copy to ~ and run)
# The Windows workspace with spaces is only read here; builds run in ~/sgm_sim.
set -e
R="/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh"
W="$HOME/sgm_sim"
mkdir -p $W/sccb $W/init $W/dvp $W/dma $W/fm

echo "===== tb_sccb ====="
cp "$R/hw/soc/rtl/soc_sccb_wr.sv" $W/sccb/
cp "$R/hw/soc/sim/cam_tb/tb_sccb.sv" $W/sccb/
(cd $W/sccb && iverilog -g2012 -o tb.vvp tb_sccb.sv soc_sccb_wr.sv && vvp tb.vvp)

echo "===== tb_ov5640_init ====="
cp "$R/hw/soc/rtl/soc_ov5640_init.sv" "$R/hw/soc/rtl/soc_ov5640_table.sv" "$R/hw/soc/rtl/soc_sccb_wr.sv" $W/init/
cp "$R/hw/soc/sim/cam_tb/tb_ov5640_init.sv" $W/init/
(cd $W/init && iverilog -g2012 -o tb.vvp tb_ov5640_init.sv soc_ov5640_init.sv soc_ov5640_table.sv soc_sccb_wr.sv && vvp tb.vvp)

echo "===== tb_dvp_capture ====="
cp "$R/hw/soc/rtl/soc_dvp_capture.sv" "$R/hw/soc/rtl/soc_async_fifo.sv" $W/dvp/
cp "$R/hw/soc/sim/cam_tb/tb_dvp_capture.sv" $W/dvp/
(cd $W/dvp && iverilog -g2012 -o tb.vvp tb_dvp_capture.sv soc_dvp_capture.sv soc_async_fifo.sv && vvp tb.vvp)

echo "===== tb_cam_dma ====="
cp "$R/hw/soc/rtl/soc_cam_dma.sv" $W/dma/
cp "$R/hw/soc/sim/cam_tb/tb_cam_dma.sv" $W/dma/
(cd $W/dma && iverilog -g2012 -o tb.vvp tb_cam_dma.sv soc_cam_dma.sv && vvp tb.vvp)

echo "===== tb_frame_mgr ====="
cp "$R/hw/soc/rtl/soc_frame_mgr.sv" $W/fm/
cp "$R/hw/soc/sim/cam_tb/tb_frame_mgr.sv" $W/fm/
(cd $W/fm && iverilog -g2012 -o tb.vvp tb_frame_mgr.sv soc_frame_mgr.sv && vvp tb.vvp)

echo "===== tb_rect_engine ====="
mkdir -p $W/rect
cp "$R/hw/soc/rtl/soc_rect_engine.sv" $W/rect/
cp "$R/hw/soc/sim/cam_tb/tb_rect_engine.sv" $W/rect/
(cd $W/rect && iverilog -g2012 -o tb.vvp tb_rect_engine.sv soc_rect_engine.sv 2>/dev/null && vvp tb.vvp)

echo "===== tb_pseudo_writer ====="
mkdir -p $W/pw
cp "$R/hw/soc/rtl/soc_pseudo_writer.sv" $W/pw/
cp "$R/hw/soc/sim/cam_tb/tb_pseudo_writer.sv" $W/pw/
(cd $W/pw && iverilog -g2012 -o tb.vvp tb_pseudo_writer.sv soc_pseudo_writer.sv 2>/dev/null && vvp tb.vvp)

echo "===== tb_display ====="
mkdir -p $W/disp
for f in soc_display_out.sv soc_display_fetch.sv soc_display_linebuf.sv soc_hdmi_timing.sv rgb2tmds.v tmds_encoder.v outputserdes.v; do cp "$R/hw/soc/rtl/$f" $W/disp/; done
cp "$R/hw/soc/sim/cam_tb/tb_display.sv" $W/disp/
cp "$R/hw/soc/sim/cam_tb/stub_serdes.v" $W/disp/
(cd $W/disp && iverilog -g2012 -o tb.vvp tb_display.sv soc_display_out.sv soc_display_fetch.sv soc_display_linebuf.sv soc_hdmi_timing.sv rgb2tmds.v tmds_encoder.v outputserdes.v stub_serdes.v 2>/dev/null && vvp tb.vvp)

echo "===== tb_lut_loader ====="
mkdir -p $W/lut
cp "$R/hw/soc/rtl/soc_lut_loader.sv" "$R/hw/soc/rtl/soc_lut_preload_src.sv" $W/lut/
cp "$R/hw/soc/sim/cam_tb/tb_lut_loader.sv" $W/lut/
(cd $W/lut && iverilog -g2012 -o tb.vvp tb_lut_loader.sv soc_lut_loader.sv soc_lut_preload_src.sv 2>/dev/null && vvp tb.vvp)
