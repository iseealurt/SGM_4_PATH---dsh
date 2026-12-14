# =============================================================================
# compile_img.do - real-image DUT run (sgm_new_4, 640x480, D=32)
#
# PREREQUISITE: run Verification_model/sgm_img_flow.m once to generate
#   ../Verification_model/img_l_census.hex
#   ../Verification_model/img_r_census.hex
#   ../Verification_model/img_exp_disp.hex
# These stimulus / reference files are large, so they are generated on demand
# instead of being stored in the repository.
#
# DUT default frame size / disparity depth.
# Stimulus : ../Verification_model/img_l_census.hex / img_r_census.hex
# Reference: ../Verification_model/img_exp_disp.hex   (MATLAB reference)
# Output   : ../Verification_model/img_got_disp.hex
#
# Run from the Simulation directory:  vsim -do compile_img.do
# =============================================================================

if {[file exists work_img]} {
    vdel -lib work_img -all
}
vlib work_img
vmap work work_img

vlog -sv -work work_img "../RTL/sdp_ram.sv"
vlog -sv -work work_img "../RTL/sgm_fifo_legacy.sv"
vlog -sv -work work_img "../RTL/sgm_core.sv"
vlog -sv -work work_img "../RTL/sgm_new_4.sv"
vlog -work work_img "../Bench/tb_sgm_new_4_img.v"

vsim -t 1ns work_img.tb_sgm_new_4_img

run -all
quit -f
