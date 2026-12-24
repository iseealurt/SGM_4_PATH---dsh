---
name: fpga-clock-skew-closure
description: 在PG2L200H SoC新增/修复时钟域时按实证指南做PLL/FDC/缓冲与时序签核，重点处理OSERDES OCLKDIV↔SERCLK skew，避免只改约束的假收敛。
---

# PG2L200H时钟/OSERDES skew收敛

权威：[CLOCK_TREE_GUIDE.md](E:/FPGA%20OBJ/SGM_4_PATH%20-%20dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/reports/CLOCK_TREE_GUIDE.md)，基线报告 `hw/soc/build/soc_top/report_timing_v0p15_clk4.rtr` 为 `All Constraints Met.`。不要假设旧版本报告结论仍适用，重跑后看最新文件。

## 经验
- PLL输出频率/FDC generated clock关系必须与PDS inference和RTL实际连线匹配；不同PLL/外设异步组用`set_clock_groups -asynchronous`，同PLL相关pix148.5与tmds742.5不能误分异步；跨组用异步FIFO/toggle2FF握手。
- PDS的`Skew Summary`检查器件时钟端口插入延迟（OSERDES OCLKDIV↔SERCLK），不等于普通setup/hold的PLL静态相移。`set_clock_latency`或PLL `STATIC_PHASE0`不能真正修复该物理skew；不要靠改约束伪造通过。
- v0.15最终方法：在高频742.5MHz SERCLK树和148.5MHz OCLKDIV树已有不平衡下，在较快的OCLKDIV支路串**3级`GTP_CLKBUFG`**（u_disp_oclk_buf→_dly→_dly2）补插入延迟。2级不够；把SERCLK拆两buffer无效；PLL相移无效。
- 最终v0.15-CLK4：Skew Summary 0 failing，Setup/Hold/Recovery/Removal/MPW均过，All Constraints Met；但增加缓冲资源/改动RTL布局后需重验，不保证未来版本。
- 签核不只抓`Design Summary`一行：逐项看Setup/Hold/Recovery/Removal/MPW和Skew slow+fast的failing endpoints，以及PLL资源是否新增/超限。

## 验证联动
- 改时钟/新增原语：跑PDS PnR+报告；P1 cocotb `make p1-dir DIR=p1_display`等受影响单元；soclink `boot_check`和`e2e_raw_3pairs`。新增器件原语需同步 `sim/cam_tb/stub_serdes.v`、`sim/link/bench/hwsim/` 的仿真桩，不能只改真实RTL。
- 记录新报告路径、位流SHA与真正通过的类别。旧v0.13残留−0.274/−0.198ns，不要拿v0.15结论覆盖旧报告。
