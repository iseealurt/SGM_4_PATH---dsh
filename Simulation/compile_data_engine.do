# =============================================================================
# compile_data_engine.do - sgm_data_engine 功能验证脚本
# =============================================================================

if {[file exists work]} {
    vdel -lib work -all
}
vlib work
vmap work work

vlog +acc -work work "../RTL/signal_sync.v"
vlog +acc -work work "../RTL/sgm_data_engine.v"
vlog +acc -work work "../Bench/tb_sgm_data_engine_func.v"

vsim -voptargs="+acc" -t 1ns work.tb_sgm_data_engine_func

run -all
