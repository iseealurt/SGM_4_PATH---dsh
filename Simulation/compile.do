# =============================================================================
# compile.do - Modelsim 编译脚本
# 功能: 创建 work 库, 编译全部 RTL 与基准仿真测试
# 默认加载: tb_sgm_new_4 (控制信号/状态机回归)
# 算法验收: 使用 compile_algo.do, 与 MATLAB 原型生成的文件逐像素比对
# =============================================================================

# 删除旧的工作库 (如果存在则删除重建以确保干净编译)
if {[file exists work]} {
    vdel -lib work -all
}
vlib work
vmap work work

# ======================== RTL 文件编译 ========================
# 基础 IP 替代模块 (自编, 不依赖厂商 IP)
vlog +acc -work work "../RTL/sdp_ram.v"
vlog +acc -work work "../RTL/signal_sync.v"

# 基础图像处理模块
vlog +acc -work work "../RTL/rgb2gray.v"
vlog +acc -work work "../RTL/matrix_5x5.v"
vlog +acc -work work "../RTL/census_5x5.v"

# 数据引擎
vlog +acc -work work "../RTL/sgm_data_engine.v"

# SGM 核心模块 (sgm_new_3 / sgm_new_5 为 sgm_new_4 的兼容封装)
vlog +acc -work work "../RTL/sgm_new_4.v"
vlog +acc -work work "../RTL/sgm_new_3.v"
vlog +acc -work work "../RTL/sgm_new_5.v"

# ======================== Bench 文件编译 ========================
vlog +acc -work work "../Bench/tb_sgm_new_4.v"
vlog +acc -work work "../Bench/tb_sgm_new_4_algo.v"
vlog +acc -work work "../Bench/tb_sgm_data_engine_func.v"

# ======================== 仿真模型文件编译 (可选) ========================
# 若需使用 AXI Memory 验证模型, 取消下面注释
# vlog +acc -work work "../Verification_model/axi_mem_test_model.v"

# 编译完成, 启动仿真
echo "============================================"
echo "  Compilation completed successfully!"
echo "  Loading tb_sgm_new_4 (control regression)..."
echo "============================================"

# 加载控制回归 Testbench 顶层
vsim -voptargs="+acc" -t 1ps work.tb_sgm_new_4
