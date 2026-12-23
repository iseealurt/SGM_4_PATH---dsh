# `cocotb/p2_ddr3` — P2 DDR3 控制器 IP（HMIC_S v1.16a `ddr3_std`）仿真环境（S0 NO-GO）

> **2026-12-22 晚更新**：ModelSim license 恢复后，P2 的 **ModelSim 路径已实测通过**（自有 SV TB：`hw/soc/sim/p2_ddr3/modelsim/tb_p2_ddr3.sv`，结果见 `../../reports/DDR3_AXI4_REPORT.md`）。本目录仅保留 **iverilog/Verilator cocotb 路径的 S0 NO-GO 记录**（未运行 testcase）；实际仿真请见 `../modelsim/README.md`。


> **当前状态（2026-12-22）**：**S0 = NO-GO / ENCRYPTED_IP**。IP 核心 `ipcore/ddr3_std/rtl` 的 88/92
> 源文件是 IEEE-1735 加密的 `.vp`；本机 iverilog 12.0 / Verilator 5.020 / Yosys 不能解析，
> ModelSim 2020.4 的 `vlog -sv` 能编译加密 `.vp`（0 errors；早先未加 `-sv` 的报错属调用错误），但 `vsim` license 过期；**Verilator 5.020 不能读 IEEE-1735 加密的 `sim_lib` `.vp`**（86/86 `PROTECTED` skipped → 无 top 模块）。**tests_run = 0**：本目录下的 testcase
> **从未运行过**，不得直接引用任何“结果”。详见 `../../reports/p2_s0/S0_FEASIBILITY.md` 与
> `../../reports/DDR3_AXI4_REPORT.md`。

## 文件

| 文件 | 说明 |
|---|---|
| `run.py` | S0 可行性 runner。扫描 IP 源（`ENCRYPTED(vp,pragma protect,...)` 清单），用 cocotb 2.1.0 `get_runner("icarus")` / `get_runner("verilator")` 真实构建 `tb_ddr3_top`（sources=118，含 `ddr3_std` + `rtl/**` + Micron `ddr3.v` + GTP 仿真源 + 本 TB），失败时按真实编译器日志归因；只有构建**真正成功**且 testcase 真正跑过 0 failure 才输出 `S0_RESULT GO`。输出 `../../reports/p2_s0/S0_RESULT.txt` 等。 |
| `tb_ddr3_top.sv` | 仿真 TB 顶层（**SCAFFOLD / 未通过编译**）：例化 `ddr3_std`（参数/tie 同 `soc_top.I_ips_ddr_top`）+ 2×Micron `ddr3` x16 模型（`hw/soc/sim/ddr3_model/ddr3.v`，device0=`mem_dq[15:0]`/device1=`[31:16]`）+ AXI4/输出端口引出给 cocotb。参考 `ipcore/ddr3_std/example_design/bench/ddr3_tb/ddr3_test_top_tb.v` 的 CA skew / `force disable_tdstdh/disable_trfc_max` 等写法。 |
| `test_ddr3_axi.py` | 预留 cocotb testcase 骨架（`@cocotb.test()` A12/A1 基础路径 + A2–A15 为 `skip=True` 占位；**从未执行**）。需要 `cocotbext-axi`（0.1.28，已装）。 |
| `formal/` | 形式化（Yosys/z3）的可做部分：`conn_props.txt`（125 条 wrapper 连接性质）、`conn_negative.txt`（5 条负向对照）、`stubs/`（加密子模块的黑盒 stub）、`run_conn_proofs.py`、`elab.ys`、`rst_sync_harness.sv`。见 `../../reports/p2_s0/FORMAL_REPORT.md`。 |

## 运行

```bash
# WSL Ubuntu；工作目录任意（脚本用 __file__ 定位）
cd "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cocotb"
python3 p2_ddr3/run.py                      # both backends；真实构建尝试；exit 2
python3 p2_ddr3/run.py --backend icarus
python3 p2_ddr3/run.py --backend verilator
python3 p2_ddr3/run.py --ip-dir /path/to/decrypted/ddr3_std   # 若将来拿到解密源/授权仿真器
```
- 构建目录：`~/sgm_sim/p2_ddr3/{icarus_build,verilator_build}/`（WSL ext4，不在 `/mnt/e` 构建）；日志/结果写 `../../reports/p2_s0/`（`s0_<backend>_{build,runner,sim}.log`、`s0_backend_results.json`、`S0_RESULT.txt`、`s0_inventory.log`）。
- 输出最后一行：`S0_RESULT NO-GO reason=ENCRYPTED_IP backends=icarus:ENCRYPTED_IP,verilator:ENCRYPTED_IP tests_run=0 encrypted_vp=88/88 wall_s=... log_dir=...`（exit 2）；若未来成功：`S0_RESULT GO backend=... tests={...} ...`（exit 0）。
- 依赖：`cocotb 2.1.0`、`cocotbext-axi 0.1.28`（`python3 -m pip install --break-system-packages cocotbext-axi==0.1.28`）、WSL 的 `iverilog 12.0` / `verilator 5.020`；GTP 原语仿真源目录默认 `/mnt/d/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation`（`--gtp-dir ''` 可禁用）。

## 为什么是 NO-GO（摘要；完整证据见 S0_FEASIBILITY.md）

1. `ipcore/ddr3_std/rtl`：88/88 `.vp` 带 `pragma protect`（IEEE-1735 加密），含整个 `mcdq`（AXI4 控制器）与 ddrphy 软逻辑。iverilog 在 `.vp:11` 语法错误；Verilator 报 `BADSTDPRAGMA`、`PROTECTED ... skipped`。Yosys 报 `Unimplemented compiler directive or undefined macro 'pragma`。
2. ModelSim 2020.4：`vlog -sv` 可编译加密 `.vp`（`rtl` 与 `sim_lib` 均 0 errors；早先未加 `-sv` 的报错属调用错误，已更正）；`vsim` 报无 `qhsimvl/msimhdlsim` license（过期）。本机无 VCS/Questa/Xcelium 等。行为仿真应使用 `sim_lib` 仿真版 + PDS `Compile Simulation Libraries` 输出的 usim/ddrc/ddrphy 库（参考 `Reference_project/PGL50H/Behave_simulation`）；本机未见 v1.16a 的 sim_lib。**Verilator 迁移尝试失败**：`sim_lib` 86/86 `.vp` 被 `%Warning-PROTECTED ... skipped` → `--top-module not found`（详见 `../../reports/p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`）；PDS Compile Simulation Libraries 只有 ModelSim/Questa/Univista 库。
3. PDS 后综合网表 `ipcore/ddr3_std/pnr/.../test_ddr_syn.vm` 中 `ddr3_std` 仍实例化保护的 `ips2l_mcdq_wrapper_v1_9` / `ips2l_ddrphy_*`（未展开为明文门级）→ 不能门级仿真。
4. vendor UG §2.3.3 的官方仿真仅支持 ModelSim / VCS 流程（在 Example Design 上）。

## 如果将来有“授权仿真器/解密源/预编译模型”

1. 准备能真正编译 `.vp` 的仿真器；或把解密后的 `ddr3_std` 源放在 `--ip-dir` 目录（结构与 `ipcore/ddr3_std` 相同：`ddr3_std.v`、`ddr3_std_ddrphy_top.v`、`rtl/**`、`define.vh`），并确保 GTP 原语仿真源可用（`--gtp-dir`）。
2. 先跑 `python3 p2_ddr3/run.py` 看是否 `S0_RESULT GO`；再按 SIM_PLAN §6.3 完成 `test_ddr3_axi.py` 的 A1–A15（当前仅 A12/A1 基础骨架；A2–A15 为 skip 占位，需要实现），把结果回写 `../../reports/DDR3_AXI4_REPORT.md`。
3. 本目录的 `tb_ddr3_top.sv` 从未与真实 IP 编译过，可能需要修正（端口/参数/时序/`ddr3.v` include 路径等）才能用。

## 与 P1 的关系

P1（外设单模块 cocotb 回归）已完成、与 P2 共用 `cocotb/lib/`、`Makefile`（`Makefile` 目前只有 p0/p1 目标；P2 尚未接入）。P2 的 NO-GO 不改变 P1 结果；P3/P4 按 SIM_PLAN §6.2 S0-4 使用 `MEM=AXI_RAM`。
