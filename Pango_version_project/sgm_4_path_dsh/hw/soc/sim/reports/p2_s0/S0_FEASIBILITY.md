# P2 / S0 可行性试探报告 — DDR3 控制器 IP（HMIC_S v1.16a `ddr3_std`）

> **2026-12-22 晚更新（重要）**：ModelSim license 已恢复，P2 已改用 ModelSim 路径**跑通**（真实 `ddr3_std` + 2×Micron 模型，init @240.681 µs，26 条 CHECK 全 PASS，见 `../DDR3_AXI4_REPORT.md` 实测版、`../../p2_ddr3/modelsim/README.md`）。S0 中“ModelSim vlog 不能解密”系未加 `-sv` 的误判（`vlog -sv` 对 rtl/sim_lib `.vp` 均 0 errors）；“vsim 无 license”已随 license 恢复解除。**下面 S0 NO-GO 结论仅对开源路径（iverilog/Verilator/Yosys）及 12-22 下午 license 过期时成立**，保留为历史记录；Verilator 仍不可行。


> 结论：**S0 = NO-GO（本机现有工具无法编译/仿真真实 HMIC_S v1.16a IP）**。
> 原因不是测试代码问题，而是 **IP 源码 88/92 文件为 IEEE-1735 加密 `.vp`**：开源仿真器（Icarus 12.0 / Verilator 5.020）无法解析；本机唯一商业仿真器 ModelSim 2020.4 的 `vlog -sv` **可以编译**加密 `.vp`（`rtl` 与 `sim_lib` 均 0 errors；早先未加 `-sv` 的 syntax error 属调用错误），但**仿真 license 过期**（`vsim` 报无 `qhsimvl`/`msimhdlsim`）。**行为仿真应使用 `sim_lib` 仿真版同名文件**（用户提示；PGL50H `Behave_simulation` 流程）；本机未见 v1.16a 的 `sim_lib`。**Verilator 迁移尝试亦失败**：Verilator 5.020 跳过全部 86/86 个 `sim_lib` 加密块 → 无 top 模块；PDS Compile Simulation Libraries 只产 ModelSim/Questa/Univista 库。详见 `VERILATOR_MIGRATION_ATTEMPT.md`。PDS 后综合网表仍保留加密的 mcdq/ddrphy 黑盒，也不能门级仿真。
> **未运行任何 S0 测试；没有任何 P2 实测数据；不声称 PASS。** 依 SIM_PLAN §6.2 S0-4：P3/P4 降级用 `MEM=AXI_RAM`；DDR3 IP 行为验证顺延到有授权仿真器（解密源/许可）或上板。
> 本报告所有结论来自实际执行过的命令与日志（见各节证据路径）。

## 1. 输入与配置（静态事实）

- 工程 IP：`ipcore/ddr3_std/`，`ddr3_std.idf` header：`vendor=Pango, id=042003, display_name=DDR3 Interface, version=1.16a, instance=ddr3_std, family=Logos2, device=PG2L200H, package=FBB676, speedgrade=-6, generator=PDS 2025.2 build 211867`。
- 生效宏（`ipcore/ddr3_std/define.vh`）：`CONTROLLER_PHY_MODE`、`AXI_STANDARD_EN`、`CS_N_EN`、`DQ0_EN..DQ3_EN`、`CKE_DQS_EN`、`CK_DQS_EN`、`BA2_EN`、`A5_DQS_EN`、`A11_DQS_EN`、`A12_EN`、`A13_EN`、`A14_EN`、`A14_DQS_EN`。
- 关键参数（idf + `ddr3_std.v`）：DDR3，`CLKIN_FREQ=125.000`，`ACTUAL_RATE=DESIRED_DDR3_RATE=1000.000` Mbps，`DFI_CLK_PERIOD=8000` ps，`MEM_ROW_WIDTH=15`、`MEM_COLUMN_WIDTH=10`、`MEM_BANK_WIDTH=3`、`MEM_DQ_WIDTH=32`、`MEM_DM_WIDTH=4`、`MEM_DQS_WIDTH=4`、`CTRL_ADDR_WIDTH=28`、`AXI_ADDR_SHIFT=2` ⇒ `AXI_ADDR_WIDTH=30`、`AXI_DATA_WIDTH=256`；`AXI_STANDARD_EN=true`、`AXI_REDUCED_EN=false`、`ADDRESS_MAPPING_SEL/AXIADDR_MAPPING_SEL=0`（ROW+BANK+COLUMN）；参考器件 `MT41K256M16XX`、`DDR3_CL_VALUE=6`、`DDR3_CWL=6`、`DDR3_AL=2`、`WR=4`、`RTT_NOM=001`。
- 目标板/SoC 接法同 `hw/soc/rtl/soc_top.sv` 的 `I_ips_ddr_top`（params 同上；`ref_clk=ref_clk125`，`resetn=rst_board`，`core_clk` 为 IP 输出）。

## 2. 源码加密实际情况（真实文件扫描）

`hw/soc/sim/reports/p2_s0/s0_inventory.log`（由 `cocotb/p2_ddr3/run.py` 扫描 `ipcore/ddr3_std/rtl` 产生，实测）：

- `rtl/` 源文件合计 92：**`.vp` 88 个，全部带 `pragma protect begin_protected`**；明文 `.v` 5 个：`rtl/ips2l_rst_sync_v1_3.v`、`rtl/pll/ips2l_ddrphy_gpll_v1_3.v`、`rtl/pll/ips2l_ddrphy_ppll_v1_0.v`（+ 顶层明文 wrapper `ddr3_std.v`、`ddr3_std_ddrphy_top.v`）+ `rtl/ddrphy/localparam.vh`。
- 加密文件示例（sha256）：`rtl/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp` `d558dd06…cc1a3`、`rtl/mcdq/ips2l_mcdq_wrapper_v1_9.vp` `7662769f…9451f`（见 `formal_yosys_encrypted_probe.log`）。
- **mcdq controller（含 AXI4 从接口、命令调度、DFI 主控）全部加密**；`ddrphy` 软逻辑也全部加密。**能看懂的只有两个顶层 wrapper 和 PLL/复位同步**。
- PDS 安装目录 `D:\pango\PDS_2025.2-ads\ip\system_ip\ips2l_hmic_s\...` 里的旧版本 1.3/1.5/1.6/1.6b/1.7/1.8/1.9 同样把 `mcdq_ctrl` 全部加密（1.7–1.9 只把 ddrphy 换成了明文 `.v`）；`sim_lib` 下的"仿真库"也仍是 `.vp`，无解密/预编译行为模型。→ 不能拿旧版或 sim_lib 代替本 IP 做行为仿真。

## 3. S0 尝试记录（均为真实命令与日志）

| # | 工具/路径 | 命令/方式 | 实际结果 | 证据 |
|---|---|---|---|---|
| 1 | Icarus Verilog 12.0 直接编译加密文件 | `iverilog -g2012 -o enc.vvp rtl/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp` | `...vp:11: syntax error` / `I give up.`，**rc=2** | `s0_compile_probe.log`；`s0_icarus_build.log`（cocotb runner 走同一 iverilog 的报错：`...ips2l_ddrphy_calib_mux_v1_0.vp:11: syntax error`） |
| 2 | Icarus 只编译明文 wrapper | `iverilog -g2012 -I . -o top.vvp ddr3_std.v ddr3_std_ddrphy_top.v rtl/ips2l_rst_sync_v1_3.v rtl/pll/...` | `Unknown module type: ips2l_mcdq_wrapper_v1_9`（406 行）、`... ips2l_ddrphy_rst_clk_phase_adj_v1_14`、`GTP_GPLL`、`GTP_CLKBUFM` 等，**rc=23** | `s0_compile_probe.log` |
| 3 | Verilator 5.020 lint 加密文件 | `verilator --lint-only -Wno-fatal rtl/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp` | `%Error-BADSTDPRAGMA ... Unknown '`pragma protect'`、`%Warning-PROTECTED: encrypted section ... will be skipped`、`Exiting due to 2 error(s)`，**rc=1** | `s0_compile_probe.log`；`s0_verilator_build.log`（同样 BADSTDPRAGMA，从 `ips2l_ddrphy_calib_mux_v1_0.vp:3` 开始） |
| 4 | Verilator 只编译明文 wrapper | `verilator --lint-only -Wno-fatal -I. --top-module ddr3_std ddr3_std.v ddr3_std_ddrphy_top.v rtl/pll/*.v rtl/ips2l_rst_sync_v1_3.v` | `Cannot find file containing module: 'ips2l_mcdq_wrapper_v1_9'` / `'ips2l_ddrphy_*'` / `'GTP_GPLL'` 等，**rc=1**（另有 MR1_DDR3 等 width 告警，见行为特征文档） | `s0_compile_probe.log`（D 段） |
| 5 | **cocotb 2.1.0 + Icarus runner**（SIM_PLAN §6.1 主路径） | `python3 p2_ddr3/run.py --backend icarus`（118 sources：DDL ddr3_std + Micron `ddr3.v` + `tb_ddr3_top.sv` + GTP 仿真源；`-g2012`、`defines={den4096Mb,x16,sg187E}`） | `runner.build` 调 iverilog 后 `RuntimeError: Command failed with return code: 2` → 归因 `ENCRYPTED_IP`；**tests_run=0** | `s0_icarus_build.log`、`s0_icarus_runner.log`、`S0_RESULT.txt` |
| 6 | **cocotb 2.1.0 + Verilator 后端**（S0-3） | `python3 p2_ddr3/run.py --backend verilator`（同上，`--timing`） | `runner.build` 调 verilator 后 `RuntimeError: Command failed with return code: 1` → `ENCRYPTED_IP`；**tests_run=0** | `s0_verilator_build.log`（20 KB 的 BADSTDPRAGMA 列表）、`s0_verilator_runner.log` |
| 7 | **ModelSim 2020.4**（厂商 UG 指定的仿真器） | `vlog -sv -work work ...ips2l_mcdq_axi_mc_v1_6.vp`（`rtl` 与 `sim_lib` 两个版本都测）；`vsim -c -do "run; quit -f" work.tiny`（最小明文设计） | `vlog -sv`：**Errors 0 / Warnings 0（可编译加密 .vp；早先未加 `-sv` 的 `vlog-13069 syntax error in protected region` 是选项问题，不是解密能力问题——更正）**；`vsim`：**`Failure to obtain a Verilog simulation license. Unable to checkout any of these license features: 'qhsimvl' or 'msimhdlsim'`**（LICENSE HOSTID 不匹配/过期） | A0 在 Windows 侧实测（见 §5、`VERILATOR_MIGRATION_ATTEMPT.md` §2.1） |
| 8 | 其它仿真器 | `where vcs/vlogan/questa/xrun/irun/riviera/ghdl`；WSL `command -v` 同项 | 仅 `vsim/modelsim`（即上面无 license 的 ModelSim）与 WSL 的 `verilator/iverilog`；**无 VCS/Questa/Xcelium/Riviera/GHDL** | `s0_inventory.log`（环境清单部分）/A0 检索 |
| 9 | PDS 后综合门级仿真可行性 | 检查 `ipcore/ddr3_std/pnr/prj_tasks/syn_1/synthesize/test_ddr_syn.vm`（19.7 MB，`test_ddr` 顶层 = 官方 Example Design） | 网表里 `ddr3_std` **仍实例化加密/保护模块** `ips2l_mcdq_wrapper_v1_9`、`ips2l_ddrphy_calib_top_v1_16`、`ips2l_ddrphy_slice_top_v1_16` 等（`PAP_HIER="hard"` + `pragma protect` 区块，46 个明文 module 中不含 mcdq）；**没有解密的门级网表** → 无法用开源仿真器做门级仿真 | `ipcore/ddr3_std/pnr/prj_tasks/syn_1/synthesize/test_ddr_syn.vm`（A0 静态分析）；PDS 构建记录 `ipcore/ddr3_std/pnr/pds2025_std_ip_full_build.log` |
| 10 | Yosys 0.33 形式化读取 | `read_verilog -sv rtl/mcdq/axi/ips2l_mcdq_axi_mc_v1_6.vp` / `...ips2l_mcdq_wrapper_v1_9.vp` | `ERROR: Unimplemented compiler directive or undefined macro 'pragma`（exit 1）→ **形式化也拿不到加密核心**；只能做明文 wrapper 层面的形式化（见 `FORMAL_REPORT.md`） | `formal_yosys_encrypted_probe.log` |

> 说明：cocotb runner 首次尝试因 `.vp` 扩展名无法推断文件类型（`ValueError: Can't determine source file type ...`）而没走到编译器；A0 把源文件显式包成 `Verilog(...)` 后重新实跑（`p2_ddr3/run.py` 已更新），才有上表 #5/#6 的**真实编译器**错误。失败日志已覆盖刷新为最终版；`S0_RESULT.txt` 记录 `S0_RESULT NO-GO reason=ENCRYPTED_IP backends=icarus:ENCRYPTED_IP,verilator:ENCRYPTED_IP tests_run=0 encrypted_vp=88/88 wall_s=5.18`。

> **更正/补充（按用户提示复核 `sim_lib` + Verilator 迁移）**：见 `VERILATOR_MIGRATION_ATTEMPT.md` —— 行为仿真应使用 `sim_lib` 仿真版同名文件；`vlog -sv` 对 rtl/sim_lib 的 `.vp` 均成功（0 errors）；`vsim` license 过期；**Verilator 5.020 不能读加密 `.vp`**（86/86 sim_lib `.vp` 被 `PROTECTED` skip → `--top-module not found`，rc=1）；PDS Compile Simulation Libraries 仅 ModelSim/Questa/Univista，无 Verilator 选项。

### S0 逐项判定（按 SIM_PLAN §6.2）

| 步骤 | 判定 | 依据 |
|---|---|---|
| S0-1 编译 ddr3_std + Micron 模型（icarus） | **FAIL** | 加密 `.vp` 语法错误（#1/#5） |
| S0-2 上电复位到 `ddr_init_done` + 1 笔写读 | **未执行**（编译未过，无 DUT 可跑） | tests_run=0 |
| S0-3 同一 cocotb TB 换 Verilator 后端 | **FAIL** | BADSTDPRAGMA / 模块无法解析（#3/#6） |
| S0-4 降级 | **生效** | P3/P4 用 `MEM=AXI_RAM`；IP 行为验证后置（需授权仿真器或上板） |

## 4. 仍然有效的工作（不是仿真）

- **明文 wrapper 的形式化**：`FORMAL_REPORT.md` —— 125 条 wrapper 连接性质全部 SAT 证明、5 条负向对照全部被拒；`ips2l_rst_sync_v1_3` 复位同步器经 Yosys/SMTBMC+z3 时序归纳证明。**仅覆盖 wrapper 连接与复位同步，不覆盖 IP 内部 AXI 行为**。
- **文档/静态行为特征**：`DDR3_IP_BEHAVIOR_DOC.md` —— 基于 `UG042003_HMIC_S_IP`（V1.15 用户指南）+ `ddr3_std.idf` + `ddr3_std.v`/`ddr3_std_ddrphy_top.v` + vendor example design 的行为特征、接口事实、限制/疑点清单。
- **仿真环境骨架**（未执行、不可当结果）：`hw/soc/sim/cocotb/p2_ddr3/{tb_ddr3_top.sv,test_ddr3_axi.py,run.py}` —— `run.py` 真实执行 S0 并输出 NO-GO；若将来换成已授权/解密的 IP 源（`--ip-dir`）或可解密的仿真器，`tb_ddr3_top.sv` + `test_ddr3_axi.py` 可继续用于 A1–A15。**当前这些 testcase 从未运行过（S0 未过），测试骨架中标 skip 的 A2–A15 是待实现占位。**

## 5. 复现命令

```bash
# WSL Ubuntu
SIM="/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim"
cd "$SIM/cocotb"
python3 p2_ddr3/run.py                 # 真实尝试 icarus + verilator，exit=2，末行 S0_RESULT NO-GO reason=ENCRYPTED_IP ...
cat ../reports/p2_s0/S0_RESULT.txt
cat ../reports/p2_s0/s0_icarus_build.log       # iverilog: syntax error in the encrypted .vp
head -5 ../reports/p2_s0/s0_verilator_build.log # verilator: %Error-BADSTDPRAGMA
```
ModelSim 复现（Windows PowerShell，工具目录按本机安装）：
```powershell
$ms='C:\modeltech64_2020.4\win64'; Set-Location $env:TEMP
& "$ms\vlog.exe" -sv -work work "<...>\ipcore\ddr3_std\rtl\mcdq\axi\ips2l_mcdq_axi_mc_v1_6.vp"  # Errors: 0, Warnings: 0（-sv 必须；早先未加 -sv 的报错是调用错误）
& "$ms\vsim.exe" -c -do "run; quit -f" work.tiny  # Failure to obtain a Verilog simulation license
```

## 6. 结论与后续

1. 本机 **S0 = NO-GO**；P2 的 A1–A15 动态验证**全部未执行**（状态 BLOCKED，不是 PASS/FAIL）。P3/P4 按计划使用 `MEM=AXI_RAM` 或行为内存模型。
2. 要得到真实的 AXI4 行为实测，需要以下任一条件：
   - 有有效 license 的 ModelSim/Questa（`vlog -sv` 已证明能编译加密 `.vp`）。按参考 `Reference_project/PGL50H/Behave_simulation`：用 **`sim_lib`（仿真版同名文件）** + PDS `Compile Simulation Libraries` 输出的 `usim/adc/ddrc/ddrphy/...` 库（`vmap ... /PDS_sim_library/...`）+ `vsim -L ...`；另需 **v1.16a 的 `sim_lib`**（本机未见）并把 GTP 仿真源路径指到本机安装；或
   - 厂商提供**不加密的仿真模型**（如 `ips2l_hmic_s` sim 模型库）或**预编译仿真库**；或
   - 上板测试（真实 DDR3 颗粒 + 逻辑分析/NDR/UART 统计）或厂商已在这些器件上验证的 demo 产物。
3. 在获得上述条件前，**不能对 IP 的 AXI4 兼容性（A1–A15）给出 PASS 或缺陷实测结论**。本报告不把文档推断写成实测结果。
