vlog -quiet -sv {E:/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cam_tb/tb_sccb.sv} {E:/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/rtl/soc_sccb_wr.sv}
vsim -c tb_sccb -do "run -all; quit -f"
