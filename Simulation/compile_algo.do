# =============================================================================
# compile_algo.do - SGM 算法验收仿真脚本
# 前置: 先运行 Verification_model/sgm_4path_prototype.m 生成
#        test_l_census.hex / test_r_census.hex / test_exp_disp.hex
# 功能: 编译 RTL, 运行 tb_sgm_new_4_algo, 与 MATLAB 原型逐像素比对
# 运行: 在 Simulation 目录下执行  vsim -do compile_algo.do
# =============================================================================

if {[file exists work]} {
    vdel -lib work -all
}
vlib work
vmap work work

vlog -sv +acc -work work "../RTL/sdp_ram.sv"
vlog -sv +acc -work work "../RTL/sgm_fifo_legacy.sv"
vlog -sv +acc -work work "../RTL/sgm_core.sv"
vlog -sv +acc -work work "../RTL/sgm_new_4.sv"
vlog +acc -work work "../Bench/tb_sgm_new_4_algo.v"

vsim -voptargs="+acc" -t 1ns work.tb_sgm_new_4_algo

run -all
