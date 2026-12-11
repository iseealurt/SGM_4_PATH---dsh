# =============================================================================
# wave.do - Modelsim 波形观察脚本 (适用于编译后加载 tb_sgm_new_4)
# 按 sgm_new_4 内部流水线分组添加有效信号并运行仿真
# =============================================================================

view wave

# ---------------- tb 顶层 ----------------
add wave -group "tb_top" -radix binary /tb_sgm_new_4/sgm_clk
add wave -group "tb_top" -radix binary /tb_sgm_new_4/rst_n
add wave -group "tb_top" -radix binary /tb_sgm_new_4/cmr_vsync_fifo_empty
add wave -group "tb_top" -radix binary /tb_sgm_new_4/cmr_vsync_fifo_rd_en
add wave -group "tb_top" -radix binary /tb_sgm_new_4/cmr1_line_fifo_empty
add wave -group "tb_top" -radix binary /tb_sgm_new_4/cmr2_line_fifo_empty
add wave -group "tb_top" -radix binary /tb_sgm_new_4/cmr_census_fifo_rd_en
add wave -group "tb_top" -radix hex     /tb_sgm_new_4/cmr1_census
add wave -group "tb_top" -radix hex     /tb_sgm_new_4/cmr2_census

# ---------------- 状态机与控制 ----------------
add wave -group "Ctrl_FSM" -radix binary  /tb_sgm_new_4/sgm_clk
add wave -group "Ctrl_FSM" -radix binary  /tb_sgm_new_4/u_dut/curr_state
add wave -group "Ctrl_FSM" -radix binary  /tb_sgm_new_4/u_dut/next_state
add wave -group "Ctrl_FSM" -radix unsigned /tb_sgm_new_4/u_dut/row_cnt
add wave -group "Ctrl_FSM" -radix unsigned /tb_sgm_new_4/u_dut/col_cnt
add wave -group "Ctrl_FSM" -radix unsigned /tb_sgm_new_4/u_dut/lr_num_cnt
add wave -group "Ctrl_FSM" -radix binary  /tb_sgm_new_4/u_dut/lr_num_cnt_en
add wave -group "Ctrl_FSM" -radix hex     /tb_sgm_new_4/u_dut/vsync_delay_chain
add wave -group "Ctrl_FSM" -radix hex     /tb_sgm_new_4/u_dut/hsync_delay_chain
add wave -group "Ctrl_FSM" -radix hex     /tb_sgm_new_4/u_dut/lr_en_delay_chain

# ---------------- Census 匹配代价 ----------------
add wave -group "Cost_Pipe" -radix binary /tb_sgm_new_4/sgm_clk
add wave -group "Cost_Pipe" -radix binary /tb_sgm_new_4/u_dut/lr_en_flag
add wave -group "Cost_Pipe" -radix hex    /tb_sgm_new_4/u_dut/xor_window
add wave -group "Cost_Pipe" -radix hex    /tb_sgm_new_4/u_dut/cmr1_census_reg
add wave -group "Cost_Pipe" -radix hex    /tb_sgm_new_4/u_dut/xor_outcome
add wave -group "Cost_Pipe" -radix unsigned /tb_sgm_new_4/u_dut/popcount_s1
add wave -group "Cost_Pipe" -radix unsigned /tb_sgm_new_4/u_dut/popcount_s2
add wave -group "Cost_Pipe" -radix unsigned /tb_sgm_new_4/u_dut/hamming_valid_mask_col_cnt
add wave -group "Cost_Pipe" -radix unsigned /tb_sgm_new_4/u_dut/hamming_dist

# ---------------- 代价聚合 ----------------
add wave -group "Aggregation" -radix binary /tb_sgm_new_4/sgm_clk
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/lr_aggregation_stg_4_row_cnt
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/lr_aggregation_stg_4_col_cnt
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/stage4_col_d1
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/stage4_col_d2
add wave -group "Aggregation" -radix binary  /tb_sgm_new_4/u_dut/ram_row_bank
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/path_prev
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/path_prev_min
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/Lr0_prev
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/Lr0_prev_min
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/Lr_curr_stg6
add wave -group "Aggregation" -radix unsigned /tb_sgm_new_4/u_dut/Lr_sum

# ---------------- 行缓冲 RAM ----------------
add wave -group "RAM_Ctrl" -radix binary /tb_sgm_new_4/sgm_clk
add wave -group "RAM_Ctrl" -radix unsigned /tb_sgm_new_4/u_dut/lr1_rd_addr
add wave -group "RAM_Ctrl" -radix binary  /tb_sgm_new_4/u_dut/lr1_rd_en
add wave -group "RAM_Ctrl" -radix unsigned /tb_sgm_new_4/u_dut/lr1_wr_addr
add wave -group "RAM_Ctrl" -radix binary  /tb_sgm_new_4/u_dut/lr1_wr_en
add wave -group "RAM_Ctrl" -radix unsigned /tb_sgm_new_4/u_dut/lr2_rd_addr
add wave -group "RAM_Ctrl" -radix binary  /tb_sgm_new_4/u_dut/lr2_rd_en
add wave -group "RAM_Ctrl" -radix unsigned /tb_sgm_new_4/u_dut/lr3_rd_addr
add wave -group "RAM_Ctrl" -radix binary  /tb_sgm_new_4/u_dut/lr3_rd_en

# ---------------- 输出 ----------------
add wave -group "Disparity_Out" -radix binary /tb_sgm_new_4/sgm_clk
add wave -group "Disparity_Out" -radix binary  /tb_sgm_new_4/u_dut/disparity_vsync
add wave -group "Disparity_Out" -radix binary  /tb_sgm_new_4/u_dut/disparity_hsync
add wave -group "Disparity_Out" -radix binary  /tb_sgm_new_4/u_dut/disparity_href
add wave -group "Disparity_Out" -radix unsigned /tb_sgm_new_4/u_dut/disparity

# ---------------- 运行 ----------------
run -all
