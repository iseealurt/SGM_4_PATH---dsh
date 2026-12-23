# P2 / 形式化验证尝试报告（Yosys 0.33 + yosys-smtbmc + z3 4.8.12）

> 用户提示"可以使用形式化验证"。本报告如实记录：**对加密的 IP 内部（mcdq 控制器/AXI 行为）无法做形式化**（Yosys 读不了 IEEE-1735 加密 `.vp`）；但**可以且已经**对明文顶层 wrapper 的连接与明文复位同步器做形式化证明。**这些证明不构成 IP AXI 行为验证通过，也不替代 A1–A15 动态测试。**

## 1. 工具与环境

| 项 | 值 |
|---|---|
| 平台 | WSL Ubuntu 24.04（root） |
| Yosys | 0.33（git sha1 `2584903a060`） |
| yosys-smtbmc | `/usr/bin/yosys-smtbmc`（Yosys 自带后端脚本） |
| SMT 求解器 | z3 4.8.12（`apt-get install -y z3`，本轮新装；`/usr/bin/z3`） |
| 脚本/证据 | `hw/soc/sim/cocotb/p2_ddr3/formal/{elab.ys,conn_props.txt,conn_negative.txt,stubs/,run_conn_proofs.py,rst_sync_harness.sv}`；日志 `hw/soc/sim/reports/p2_s0/formal_conn_proof.log`、`formal_rst_sync.log`、`formal_yosys_encrypted_probe.log` |

## 2. 对加密 IP 核心：无法形式化（实测）

`formal_yosys_encrypted_probe.log`（2026-12-22T05:53Z）记录了 5 个探针：对 `rtl/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp`、`rtl/mcdq/ips2l_mcdq_wrapper_v1_9.vp` 等直接 `read_verilog -sv` 均得到：

```
rtl/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp:1: ERROR: Unimplemented compiler directive or undefined macro `pragma.
EXIT_CODE_P1=1
```
（wrapper 探针同错，`EXIT_CODE_P2=1`；批量读到 `rtl/ddrphy/ips2l_ddrphy_calib_mux_v1_0.vp` 同样失败 `EXIT_CODE_P5=1`。）

结论：**`ips2l_mcdq_wrapper_v1_9`（含 AXI4 从接口的全部实现）对 Yosys 是加密黑盒；因此无法对 IP 内部 AXI4 协议性质（握手稳定、burst 行为、ID/响应、WSTRB、乱序/outstanding 等）做任何形式化证明。** 与 iverilog/Verilator 的失败原因相同（见 `S0_FEASIBILITY.md`）。

## 3. 可以形式化的部分（真实执行结果）

### 3.1 `ddr3_std.v` 明文 wrapper 的连接性质（SAT 证明，125/125）

- **方法**：用 `formal/stubs/` 的 `(* blackbox *)` stub 替换两个加密子模块 `ips2l_mcdq_wrapper_v1_9`、`ddr3_std_ddrphy_top`（stub 的输出为无约束变量，输入被忽略——即对子模块内部行为**不做任何假设**）；`elab.ys` 做 `read_verilog -formal -sv → hierarchy -check -top ddr3_std → proc → async2sync → dffunmap → flatten → write_rtlil elab3.il`；对 `formal/conn_props.txt` 中每对 `<lhs> <rhs>` 执行 `yosys sat -seq 1 -prove <lhs> <rhs> -verify`（Yosys 内建 SAT，组合等价）。
- **正向结果**：**125 / 125 条性质 PROVEN**（`SAT proof finished - no model found: SUCCESS!`，rc=0）。覆盖：
  - 时钟/复位/状态布线：`core_clk == u_ddrphy_top.ddrphy_sysclk`；`u_ips_ddrc_top.clk == ddrphy_sysclk`；`u_ddrc_rstn_sync.clk == ddrphy_sysclk`；`u_ddrphy_top.ref_clk == ref_clk`；`u_ddrphy_top.ddr_rstn == resetn`（PHY 复位直连）；`u_ips_ddrc_top.rst_n == u_ddrc_rstn_sync.sig_synced`；`u_ddrc_rstn_sync.sig_async == 1'b1`；6 个 lock 与 `ddr_init_done` 的连接；
  - **Standard AXI4 的 5 个通道**：`axi_awaddr/awid/awlen/awsize/awburst → u_ips_ddrc_top`、`axi_awready ← core`；W 通道（`wdata/wstrb/wlast/wvalid/wready`）、B 通道（`bready/bid/bresp/bvalid`）、AR 通道（`araddr/arid/arlen/arsize/arburst/arvalid/arready`）、R 通道（`rready/rdata/rvalid/rlast/rid/rresp`）——每一根线都确认是**同名直连、未反相、未错位、未被 tie 到常量**；
  - APB 配置口全部信号、DFI 全部信号、DRAM 引脚（`mem_cs_n/mem_rst_n/mem_ck/mem_ck_n/mem_cke/mem_ras_n/mem_cas_n/mem_we_n/mem_odt/mem_a/mem_ba/mem_dqs/mem_dqs_n/mem_dq/mem_dm`）、debug/校准信号与常量 tie（`ddr_zqcs_req=0`、`dfi_reset_n=1`、`force_samp_position=0`、`wrlvl_en=1`、`init_wrlvl_step=0`）。
- **负向对照（证明流程非空洞）**：`formal/conn_negative.txt` 的 5 对故意错误的关系（如 `axi_awready == u_ips_ddrc_top.axi_arready`、`core_clk == u_ips_ddrc_top.rst_n`、`axi_wdata == u_ips_ddrc_top.axi_rdata`、`mem_ck == u_ddrphy_top.mem_ck_n`、`u_ddrphy_top.dfi_reset_n == 1'b0`）**全部被 SAT 找到反例、rc=1**（`REJECTED(as expected)` 5/5）。
- 日志：`formal_conn_proof.log`（含 125 行 PROVEN、5 行 REJECTED 与汇总 `# POSITIVE_SUMMARY total=125 proven=125 failed=0`、`# NEGATIVE_SUMMARY total=5 correctly_rejected=5`）。复现：`run_conn_proofs.py --work <stage> --props conn_props.txt --negative conn_negative.txt --out ...`。

**它证明了什么/没证明什么**：证明了 `ddr3_std.v` 顶层端口到 `u_ips_ddrc_top`/`u_ddrphy_top` 的**接线正确**（无错连/反相/tie 错，含标准 AXI4 全部五通道与 APB/DFI/DRAM 引脚）。**没有**证明 AXI 行为（协议合规、数据完整性、时序、响应）；加密黑盒的输出是完全自由的，所以任何关于 IP 内部行为的性质都不在此证明范围内。

### 3.2 `ips2l_rst_sync_v1_3`（明文复位同步器，`sig_async=1`）—— BMC + 时序归纳 PASS

- **DUT**：`ipcore/ddr3_std/rtl/ips2l_rst_sync_v1_3.v`（明文 2 级 FF：`always @(posedge clk or negedge rst_n)`，`sig_async=1'b1` 时相当于复位同步器：`rst_n=0` 异步清 0，释放后经 2 个上升沿 `sig_synced` 才变 1）。
- **Harness**：`formal/rst_sync_harness.sv` 例化同参数 DUT（`DATA_WIDTH=1, DFT_VALUE=0`）并加参考计数器 `age`（连续 `rst_n=1` 的上升沿数，饱和到 2）；性质：
  - `P1`：任一时钟沿 `rst_n=0` ⇒ `sig_synced==0` 且 `age==0`（复位清 0）；
  - `P2`：`rst_n=1` ⇒ `sig_synced == (age==2)`（第 1 个上升沿后仍 0，第 2 个上升沿后才置 1）。
  - 初始（cyc=0）强制 `assume(!rst_n)` 从复位态开始。
- **结果**（`formal_rst_sync.log`）：
  - `yosys -p "read_verilog -formal -sv rtl/ips2l_rst_sync_v1_3.v rst_sync_harness.sv; prep -top formal_rst_sync_top; async2sync; dffunmap; write_smt2 -wires rst_sync.smt2"` → rc=0；
  - `yosys-smtbmc -s z3 -t 16 rst_sync.smt2`（BMC 16 步）→ **rc=0, `Status: PASSED`**；
  - `yosys-smtbmc -s z3 -i -t 8 rst_sync.smt2`（时序归纳）→ **rc=0, `Temporal induction successful.` / `Status: PASSED`**。
- **范围**：仅证明该明文 2FF 模块的时钟化行为（异步复位的时钟化抽象由 Yosys `async2sync` 处理）；不涉及控制器/PHY 逻辑。结构上 `always @(posedge clk or negedge rst_n)` 的直接异步清零未单独做无时钟模型检验（BMC 覆盖了时钟沿；异步断言在 RTL 结构上显而易见）。

## 4. 没能做的形式化 / 局限

- 无法对加密的 `ips2l_mcdq_wrapper_v1_9`、`ips2l_ddrphy_*` 做任何证明/假设推理；`axi_interconnect`（verilog-axi）与 IP 联合的 A15 形式化也未做（无可用 IP 模型）。
- 未对 vendor `example_design` 的 BIST 逻辑做形式化（可行但与本 IP 行为无关，未做）。
- 工具局限：Yosys 0.33 对 `ddr3_std_ddrphy_top.v` 有浮点参数转字符串警告等（仅用于 wrapper 连接证明时用 stub 绕开）；z3 是本轮 apt 安装的 4.8.12。
- **不要把这 125 条连接证明 + 复位同步证明解读为"IP 已通过形式化验证"。** 它们是被加密文件挡住后能做的边界内证明；IP 的 AXI4 行为结论仍为 **未验证（BLOCKED）**。
