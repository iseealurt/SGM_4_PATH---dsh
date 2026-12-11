# =============================================================================
# run_img_640x480.do - re-run the compiled real-image DUT test
# (compile with compile_img.do first; 640x480, D=32)
# =============================================================================
vsim -t 1ns work_img.tb_sgm_new_4_img
run -all
quit -f
