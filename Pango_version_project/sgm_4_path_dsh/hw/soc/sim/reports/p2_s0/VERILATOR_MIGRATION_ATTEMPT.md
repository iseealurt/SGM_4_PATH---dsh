# P2 / Verilator 迁移尝试 + `sim_lib`（仿真版 IP）核对记录

> **2026-12-22 晚更新**：ModelSim license 恢复后，P2 已用 ModelSim 路径实测通过（见 `../DDR3_AXI4_REPORT.md`、`../../p2_ddr3/modelsim/README.md`）。本文件 §2.1 关于 ModelSim 的记录（`vlog -sv` 可编译、`vsim` 当时 license 过期）中，“license 过期”已不成立；**关于 Verilator 不可行（§2.3）与 `sim_lib`/PDS 库的结论不变**。


> 触发：用户指出（1）DDR3 IP 单独仿真应当使用 **`sim_lib` 里的同名 IP 核仿真版本**，而不是 `rtl/`（综合版）；（2）PDS `Compile Simulation Libraries` 需要先编译/输出 **usim/ddrc/ddrphy…** 仿真库（参考 `Reference_project/PGL50H/Behave_simulation` 的 `vmap usim ... /PDS_sim_library/usim` 流程）；（3）ModelSim license 已过期，**尝试迁移到 Verilator**。

## 1. 参考流程（PGL50H `Behave_simulation`）说明了什么

`Reference_project/PGL50H/Behave_simulation/run_behav_compile.tcl` + `run_behav_simulate.tcl`（+`sim_log/sgm/*`）：

- `vmap usim "/PDS_sim_library/usim"`、`vmap adc`、`vmap ddrc`、`vmap ddrphy`、`vmap hsst_e2`、`vmap iolhr_dft`、`vmap ipal_e1`、`vmap pciegen2` —— 这些是 PDS `Compile Simulation Libraries` 输出的 **ModelSim 编译库**（UG990003 §2.1/§3.1；库名 `usim`（GTP 前仿）、`vsim`（VOP 后仿）及 hsst/adc/ddrc/ddrphy 等复杂模块库；Simulator 仅支持 ModelSim / QuestaSim / Univista，无 Verilator 选项）。
- `vlog -sv -f define.f -work work ...` 的源文件列表包含：`ddr3_50h.v`、`ddr3_50h_ddrphy_top.v` 等顶层 wrapper；`.../sim_lib/rtl/ddrphy/*.vp` 与 `.../sim_lib/rtl/mcdq_ctrl/*.vp`（**同一 IP 的仿真版本**，不是 `rtl/`）；少量明文 `.v`（`rtl/mcdq_ctrl/distributed_fifo/*.v`、`rtl/ddrphy/ipsxb_ddrphy_slice_top_v1_5.v` 等）；Micron 模型 `example_design/bench/mem/ddr3.sv`；`Verification_model/tb_DUT.v`。
- `run_behav_simulate.tcl`：`vsim -vopt -L work -L usim -L adc -L ddrc -L ddrphy -L hsst_e2 ... work.tb_OV_DDR_HDMI_v_2_0 usim.GTP_GRS`。

⇒ 确认用户指出的要点：**行为仿真须用 `sim_lib`（仿真版）文件 + PDS 编译好的仿真库（usim/ddrc/ddrphy），用 ModelSim/Questa 跑**；`rtl/` 是综合版。

## 2. 本轮实际核对结果（真实执行，Windows + WSL）

### 2.1 ModelSim 编译加密 `.vp`：用 `-sv` 后 rtl 与 sim_lib 都能成功 —— 更正上一版报告

| 命令 | 结果 |
|---|---|
| `vlog -sv -work work ipcore/ddr3_std/rtl/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp` | **Errors: 0, Warnings: 0** |
| `vlog -sv -work work ipcore/ddr3_std/rtl/ddrphy/ips2l_ddrphy_calib_mux_v1_0.vp` | **Errors: 0, Warnings: 0** |
| `vlog -sv -work work .../PDS_2025.2-ads/.../ips2l_hmic_s/sim_lib/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp` | **Errors: 0, Warnings: 0** |
| 早先 `vlog -work work <rtl .vp>`（**未加 `-sv`**） | `vlog-13069 syntax error in protected region` — 是调用选项问题，**不是“无解密密钥”**；上一版 `S0_FEASIBILITY.md` 的这个判断错误，此处更正 |
| `vsim -c -do "run; quit -f" work.tiny`（最小明文设计） | `Failure to obtain a Verilog simulation license. Unable to checkout … 'qhsimvl' or 'msimhdlsim'`；`lmutil lmhostid` = `04421ad2f9e5 50338636b8a1`，`LICENSE.TXT` 的 `HOSTID=f4a80da47d72` 不匹配、`SERVER/VENDOR` 行亦被注释 → **license 确实过期/不匹配（用户确认）** |

⇒ “仿真库问题”：`vlog` 编译（含加密 `.vp`）本身可用；缺的是 **ModelSim 运行 license** 以及 **PDS 编译出的 usim/ddrc/ddrphy 库**。没有 license 时 `vsim` 无法运行。

### 2.2 PDS `Compile Simulation Libraries` 能否帮 Verilator？

- UG990003（Simulation User Guide）§2.1/§3.1：`Simulator` 只支持 ModelSim / QuestaSim / Univista（仅 Linux）；`Library` = usim / vsim / ALL；输出为第三方仿真器 **编译库**（脚本 + 库文件），无 Verilator 选项。全篇未出现 Verilator/Icarus。
- 本机已有 2025-09 生成的 `E:\FPGA OBJ\20250910FPGACHINA\20250910\PDS_sim_library\`（`usim, adc, ddrc, ddrphy, …`，每个为 ModelSim `_lib*.qdb`/`_info` 等 6 个文件 + `modelsim.ini`/`msim_pango.tcl`）——是 **ModelSim 专用**编译库，只能给 `vsim -L usim -L ddrc -L ddrphy …` 用，**Verilator 不能读**。
- PDS 安装的 `arch/vendor/pango/verilog/simulation/*.v`（GTP 原语仿真源，明文 409 个）Verilator 可以直接用（实测 `verilator --lint-only GTP_CLKBUFG.v --top-module GTP_CLKBUFG` rc=0）→ **GTP/`usim` 这一层对 Verilator 不是障碍**。

### 2.3 Verilator 5.020 对 `sim_lib`（仿真版）的实测结果

- 取 PDS 安装目录下 HMIC_S 的仿真版 `…/ips2l_hmic_s/sim_lib/`（86 个 `.vp` + 3 个 `.v`；`.vp` 内容整文件是 IEEE-1735 `pragma protect begin_protected ... data_block ... end_protected`，**没有明文 module 头**）。
- `verilator --lint-only -Wno-fatal -f <86 个 sim_lib .vp> --top-module ips2l_ddrphy_calib_mux_v1_0`：
  - 对 **86/86 个** `.vp` 输出 `%Warning-PROTECTED: ... A '`pragma protected data_block' encrypted section was detected and will be skipped.`
  - `%Error: Specified --top-module 'ips2l_ddrphy_calib_mux_v1_0' was not found in design.`、`%Error: Exiting due to 1 error(s)`；**rc=1**。
  - 单文件同样：`%Warning-PROTECTED ... will be skipped` → `%Error: No top level module found`。
  - 日志：`hw/soc/sim/reports/p2_s0/s0_verilator_simlib_probe.log`。
- Verilator 没有 IEEE-1735 解密支持（`verilator --help` 只有输出侧 `--protect-key/--protect-lib`，没有解密/读取受保护源码的选项）。它只能跳过加密块 → 所有加密模块“不存在” → 设计无法例化。
- 结论：**Verilator 迁移被 IP 核心的加密本身挡住，不是仿真库路径问题**；需要厂商提供**不加密的仿真模型**（或针对 Verilator 的 model）才能迁。也不存在 PDS 的 “Verilator 仿真库” 可编。

### 2.4 版本/可获得性备注（重要）

- PDS 安装目录 `…/ips2l_hmic_s/sim_lib` 的 ddrphy 文件名是 `…_v1_14 / …_v1_15`；`…/sim_lib/mcdq/…` 为 v1_2 系列——是 **IP v1.15 及更早**的仿真版；本工程 `ipcore/ddr3_std` 是 **v1.16a**（rtl 里是 `ips2l_ddrphy_*_v1_16.vp` 等），
- 本工程的 `ipcore/ddr3_std/` 下**没有 `sim_lib` 目录**（只有 `rtl/`、`sim/`、`example_design/`、`pnr/`）；`Reference_project/PG2L200H/demo_sim_DDR3`（DDR3_v15）与 `C:\pangu200_mini_example_port\ipcore\ddr3_test\sim_lib`（v1.10）有旧版 sim_lib；`C:\pangu200_mini_example_port\ip\…\ips2l_hmic_s`（1.16a 模板）也没有 sim_lib。
- 因此：**严格意义上的 v1.16a `sim_lib` 本机未见**；需要从厂商获取/由 PDS IP 生成器导出（如可选）。上面 Verilator 的 PROTECTED 结论与版本无关（所有 sim_lib `.vp` 都是加密的）。

## 3. 结论

1. **用户指出的方法正确**：行为仿真应使用 `sim_lib`（同名仿真版文件）+ PDS 编译的 `usim/ddrc/ddrphy` 库 + ModelSim/Questa。ModelSim `vlog -sv` 编译 `rtl` 与 `sim_lib` 的 `.vp` 都成功（上一版“vlog 无法解密”不准确，已更正）。
2. **ModelSim 不可用**是因为 `vsim` license 过期（`lmutil lmhostid` 与 license HOSTID 不匹配），且本机没有其他许可仿真器。
3. **迁移 Verilator：不可行（当前资料下）**——Verilator 5.020 无法解密 IEEE-1735 `.vp`（86/86 被 skip → 无 top module）；PDS Compile Simulation Libraries 只产出 ModelSim/Questa/Univista 库，没有 Verilator 选项；已有 `PDS_sim_library` 是 ModelSim `.qdb`。能迁移的部分（GTP 明文仿真源、Micron `ddr3.v`、`ddr3_std` 明文 wrapper、`ips2l_rst_sync_v1_3`、pll）可编译，但**加密的 mcdq 控制器/AXI 与 ddrphy 核心**无法进入 Verilator。
4. **要推进的选择**：① 向 Pango 要 **v1.16a 的未加密仿真模型 / Verilator 版**；② 延长/更换 **ModelSim/Questa license**（用 `sim_lib` + PDS 编译库跑）；③ 上板。若拿到未加密源，现有 `cocotb/p2_ddr3/` 的 Verilator runner/TB 骨架可作为起点（把 sources 换成未加密的仿真版即可）。
