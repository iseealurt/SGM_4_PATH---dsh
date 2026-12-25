---
name: regression-triage
description: 按改动类型为SGM PG2L200H SoC选最小回归层（P1 cocotb / cam_tb iverilog / soclink boot_check+e2e / PDS PnR），读 results.xml/汇总/TB PASS，定位桩、缓存、MCP 重载等常见假失败。
---

# 回归分层与失败排查（regression-triage）

## 何时使用
改完 RTL/约束/脚本后决定“要跑哪些测试”；或回归失败后先判断是 RTL 缺陷、桩差异、缓存/环境问题还是误读结果。

## 分层矩阵（按改动类型选最小集合）
| 改动类型 | 最少要跑 | 备注 / 量级（2026-12-23） |
|---|---|---|
| 纯文档/注释（无 RTL/脚本语义变化） | 不跑仿真 | 改约束/端口文档时另用 `pin_fdc_validator.py` 自查 |
| 某 RTL 模块逻辑 | 对应 `p1_*`：WSL cocotb `make p1-dir DIR=p1_xxx`；对应 `cam_tb` TB | 9 个 P1 目录；cam_tb 共 9 个 TB（见下） |
| 显示路径（display out/fetch/linebuf/timing/TMDS） | `make p1-dir DIR=p1_display`（~166–186 s）+ cam_tb `tb_display.sv` | 只改显示相关；若同时改 `soc_top.sv`/时钟则升级到下一行 |
| 时钟/缓冲/约束（PLL、FDC、GTP_CLKBUFG、soc_top 时钟树） | Verilator `boot_check`（~20 s）+ `e2e_raw_3pairs`（~260 s）+ **PDS PnR**（~25 min） | 另跑 `p1_display`、cam_tb `tb_display`（CLOCK_TREE_GUIDE §4/6）；逐项看新报告的 Setup/Hold/Recovery/Removal/MPW/Skew 与 PLL 资源 |
| 相机/初始化/命令（DVP、SCCB、UART、命令壳、统计） | 对应 `p1_dvp_capture` / `p1_sccb_init` / `p1_uart_cmd` 等 + cam_tb 对应 TB（`tb_dvp_capture`/`tb_ov5640_init`/`tb_sccb`） | 相机 28 脚约束改动同时跑 pin validator |
| 全量确认 / 合并前 / 跨模块改动 | `make p1`（9 项，约 1013–1065 s）+ cam_tb `run_all.sh`（9 TB）+ soclink `boot_check` + `e2e_raw_3pairs` | 发布前另跑 PDS PnR 并冻结 release 目录 |

**P1/cam_tb 对应关系**（`hw/soc/sim/cocotb` / `hw/soc/sim/cam_tb`）：
| P1 目录（id） | 被测 RTL | cam_tb |
|---|---|---|
| `p1_sccb_init`（P1-01） | `soc_sccb_wr` + `soc_ov5640_init` + 表 | `tb_sccb.sv`、`tb_ov5640_init.sv` |
| `p1_dvp_capture`（P1-02） | `soc_dvp_capture`（+`soc_async_fifo`） | `tb_dvp_capture.sv` |
| `p1_cam_dma`（P1-03） | `soc_cam_dma` | `tb_cam_dma.sv` |
| `p1_frame_mgr`（P1-04） | `soc_frame_mgr` | `tb_frame_mgr.sv` |
| `p1_pseudo_writer`（P1-05） | `soc_pseudo_writer` | `tb_pseudo_writer.sv` |
| `p1_lut_loader`（P1-06） | `soc_lut_loader` + `soc_lut_preload_src` | `tb_lut_loader.sv` |
| `p1_uart_cmd`（P1-07） | UART/命令壳/统计/ms_tick | —（由 P1 覆盖） |
| `p1_display`（P1-08） | `soc_hdmi_timing`/`display_out`/`display_fetch`/`display_linebuf`/`rgb2tmds`/`tmds_encoder`/`outputserdes` | `tb_display.sv`（+`stub_serdes.v`） |
| `p1_misc`（P1-09） | `soc_async_fifo`/`soc_event_sync`/`soc_reset_sync`/`ms_tick` | — |
| —（无 P1 目录） | `soc_rect_engine` | `tb_rect_engine.sv`（**rect 只有 cam_tb**） |

## 命令（在 WSL Ubuntu 里跑单元仿真）
```bash
cd "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cocotb"
make p1-dir DIR=p1_display SEED=20261222   # 单目录；SEED 默认 20261222
make p1                                    # 9 项全量，写 results_cocotb_p1.txt
make p0           # cocotb 环境冒烟
make selftest     # 纯 Python 公共库自检
make rtlcheck     # 参考模型 vs 真实 RTL（tmds/dvp/sccb）
```
- 必须在 `cocotb/` 目录下用 `make`（Makefile 用 `CURDIR` 保留空格路径，不能用 `$(abspath)`）；构建目录在 WSL 内部 `~/sgm_sim/p1/<dir>/sim_build`（不在 `/mnt/e`）。
- 单个 `run.py` 等价：`python3 p1_xxx/run.py --seed 20261222`（`p1_display` 可加 `--jobs 1`）。目录/全部耗时参考：`p1_display` 166–186 s；2026-12-23 全量 `make p1` wall_s=1013.1（更早 1064.8 s，按 ~1013–1065 s 预算）。

## `regressctl.py`（统一回归 CLI，推荐优先用）
`hw/soc/tools/regressctl.py` 在 Windows Python 3.9 下封装上述命令（WSL 内部执行），保留 `run.log` 并解析真实结果，**不硬编码 PASS**；job 运行在后台、事件驱动等待，产物在 `hw/soc/build/regress_jobs/<job_id>/`（不进 Git）。用法详见 `hw/soc/tools/REGRESSCTL.md`。
```powershell
$py='C:\Users\iseealurt\AppData\Local\Programs\Python\Python39\python.exe'
& $py hw\soc\tools\regressctl.py list-suites --json
& $py hw\soc\tools\regressctl.py run --kind cocotb --suite p1_dir --dir p1_display --seed 20261222 --wait --json
& $py hw\soc\tools\regressctl.py run --kind iverilog --suite cam_tb --wait --json
& $py hw\soc\tools\regressctl.py result <job_id> --json
& $py hw\soc\tools\regressctl.py parse-existing --kind cocotb_p1 --path hw\soc\sim\cocotb\results_cocotb_p1.txt --json
```
- 实测（2026-12-24）：`p1_display` job `20261224-121749-c7dbe0` PASS wall 158.41 s / 4 testcases / 80 checks；`cam_tb` job `20261224-122050-83e1b5` PASS 9/9 wall 130.06 s；`p1_frame_mgr` PASS 7/7；`parse-existing` 对现有 `results_cocotb_p1.txt`（9/9）与 `cam_tb/results_iverilog.txt`（9/9）解析通过；超时/取消/队列合成测试通过。单 TB 选择尚未实现（`cam_tb` 总是 9 个）；全量 `p1`（~17 min）本次未重跑，解析器已用基线 + 失败样本验证。
- 注意：实际运行会把 runner 自己的 `sim/cocotb/p1_*/run.log` 重写（Git 中为基线日志，跑完若要提交代码请避免误提交 generated log 差异）。

**cam_tb（9 个 iverilog TB）**：`hw/soc/sim/cam_tb/run_all.sh` 把 RTL+TB 拷到 `~/sgm_sim/<t>/` 编译（`iverilog -g2012`）并 `vvp`。WSL 直接：
```bash
bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cam_tb/run_all.sh" | tee results_iverilog.txt
```
（PowerShell 下若路径引号被拆，按 `cam_tb/README.md` 拷脚本到 `%TEMP%` 转 WSL 路径再 `wsl.exe -d Ubuntu -- bash ...`。）脚本没有单 TB 参数；单跑时按脚本同一行把所需 RTL+TB 拷到 `~/sgm_sim/<t>/` 后执行对应 `iverilog`/`vvp`（不要改仓库里的 `run_all.sh`）。

**Verilator / soclink 链路（MCP）**：`mcp__soclink__link_run({"scenario":"boot_check"})`（~20 s）、`{"scenario":"e2e_raw_3pairs","timeout_s":900}`（~260 s）。默认 server 端阻塞到终态/超时；超时返回 job_id 用 `link_wait`，**不要 shell sleep/轮询**。CLI 等价：在 `hw/soc/sim/link/runner` 下 `python -m soclink.cli run e2e_raw_3pairs`。详见 `skills/soclink-mcp-verification/SKILL.md`。

**PDS**：`hw/soc/build/soc_top` 下 `pds_shell.exe -project soc_top.pds -run pnr`（~25 min，从 compile 起全流程；不要 `-file`）。详见 `skills/pds-pg2l200h-build/SKILL.md`。

**约束自查**：`python hw/soc/tools/pin_fdc_validator.py [--json]`（只读；见 `skills/pin-fdc-validator/SKILL.md`），不能替代 PDS ConstraintEditor。

## 当前基线（2026-12-23，先对比时间戳再用）
- `hw/soc/sim/cocotb/results_cocotb_p1.txt`：**9/9 PASS**，seed 20261222，wall_s=1013.1；`# gate_p1: PASS`（`p1_display` 166.40 s）。
- `hw/soc/sim/cam_tb/results_iverilog.txt`：9 个 TB 全部 `TB_*_PASS`（sccb、ov5640_init、dvp_capture、cam_dma、frame_mgr、rect_engine、pseudo_writer、display、lut_loader）。
- soclink：`e2e_raw_3pairs` PASS（最新 job `20261223-203647-46a5`，最终 CLK4 RTL；4.5 分钟量级）；`boot_check` PASS。
- PDS：`report_timing_v0p15_clk4.rtr` = All Constraints Met；sbit SHA `C1C7C98C…851F`。
- 历史：`P1_UNIT_REPORT.md` 记录 9 目录 / 71 testcase / 1054 CHECK / 1064.8 s（2026-12-22）；数值差异是不同次运行，不矛盾。

## 怎么读结果（不要只看一行）
- **P1**：每个 `p1_xxx/run.py` 在 stdout 最后打印唯一一行 `TEST_RESULT P1-0x PASS|FAIL seed=... cycles=... wall_s=... test=...` 并 exit 0/1；`lib/run_p1.py`（`make p1`）校验 id/退出码/缺目录后汇总写 `results_cocotb_p1.txt`（`TEST_RESULT` 行 + `# summary:` + `# gate_p1:`），只有 9 项全 PASS 且退出 0 才 gate PASS。`run.log`（`p1_xxx/run.log`）里有 `CHECK <name> PASS|FAIL` 与 `===== results summary =====`（各 test module 的 `tests/failures/sim_ns/rc`）。
- **results.xml**：cocotb 的 `results*.xml` 位置随 runner 不同——多在 `~/sgm_sim/p1/<dir>/sim_build/`（`p1_display` 是 `results_<module>.xml`，并行 4 module），部分在 `p1_xxx/results_<module>.xml`；以 `run.log` 为准。PASS 条件：`tests>0`、`failures==0`、`errors==0`、`skipped==0`、模拟器退出码 0，且日志无 `CHECK ... FAIL`。
- **cam_tb**：每个 TB 打印 `TB_<NAME>_PASS`（如 `TB_DISPLAY_PASS`、`TB_PSEUDO_WRITER_PASS`）；检查 9 个 section 都在、每个 `*_PASS` 都有、`vvp` 返回 0。`results_iverilog.txt` 是上次 `run_all.sh` 的 console 记录。
- **soclink**：读 `link/artifacts/jobs/<job_id>/result.json` 的 `status`/`verdict`/`checks[{id,ok,detail}]`/`mem.equiv`/`sim.wall_s`；MCP `link_result` 返回同样结构。`verdict=PASS` 也要看具体 `checks` 与范围（v1 不覆盖 SGM/伪彩）。
- **PDS**：`.rtr` 的 `Design Summary` + Setup/Hold/Recovery/Removal/MPW + Skew Summary 的 failing endpoints；log 末尾 `Process "Generate Bitstream" done.`；不要拿旧报告或综合数字代替。

## 常见失败原因（先排查这些再怀疑 RTL）
1. **桩 vs 真实原语**：iverilog/Verilator 没有 `GTP_OSERDES/GTP_OUTBUFDS/GTP_CLKBUFG` 等真实原语，用 `cam_tb/stub_serdes.v`、`hw/soc/sim/link/bench/hwsim/` 的行为桩；新增原语忘加桩 → 编译失败或行为不符；P1/cam_tb 通过不代表真实器件时序（需 PnR）；反之 PnR 的 OSERDES 时序也不代表仿真桩行为。
2. **构建缓存/源列表**：P1 构建在 `~/sgm_sim/p1/<dir>/sim_build`；若怀疑旧 build，删该目录后重跑并看 `run.log` 的 source 列表/时间。soclink `raw_axiram` 由源 hash 决定是否重编（看 `build` 日志/结果里的 hash）；`--no-build` 波形复用 `/root/sgm_sim/link/wave_build` 旧二进制时也可能过期，删掉重编。
3. **cocotb 结果不是硬编码 PASS**：`results.xml` 的 `failure/error`、`testcase` 数、退出码、`CHECK ... FAIL` 行都要查；只看到 `TEST_RESULT ... PASS` 而 exit 非 0 / 缺失 testcase 时要判 FAIL（`run_p1.py` 已强制加规则）。不要手改结果文件。
4. **MCP server 重载**：soclink MCP 是常驻进程；改了 `hw/soc/sim/link/runner/soclink/{jobs,mcp_server,...}.py` 后旧进程仍跑旧代码——重启 MCP/按 DSH 方式重连后再验证（升级后第一次调用看 tool 返回/job 产物是否是新格式）；同一场景勿并发重复启动。
5. **读错结果/范围**：`e2e_raw_3pairs` 的 `cam_init=fast_shim`、SGM idle stub、伪彩区期望黑、TMDS 符号级——不是全链路失败；M1 的范围见 `link/README.md`/`MEM_EQUIVALENCE.md`。`boot_check` 只看启动+UART ping/状态前缀，不覆盖图像。
6. **环境/WSL**：P1/cam_tb 的 `make`/`iverilog`/cocotb 在 WSL Ubuntu（Windows 无 make/iverilog/verilator）；Windows `python` 用于 soclink CLI；ModelSim 只在真实 DDR3 P2/BFM 或波形查看时用，P1 不需要 ModelSim license。路径带空格用 `CURDIR`/引号，不要直接 `/mnt/e` 下编译。
7. **超时/重复运行**：`e2e_raw_3pairs` 用 `timeout_s: 900` 并让 server 阻塞等待；失败先看 `sim.log` 的 TB `CHECK`/`FRAME`/`E2E_DONE` 行和 `result.json` 的 detail。
8. **约束类失败**：先跑 `pin_fdc_validator.py` 查重复 LOC/缺 LOC/VCCIO/CSV 不一致（仅警告），再以 PDS `ConstraintEditor`/PnR 日志为准（`ConstraintEditor-0046/0099` 等见 `pds-pg2l200h-build`）。

## 相关技能
- 链路场景/边界：`skills/soclink-mcp-verification/SKILL.md`
- 时钟/OSERDES skew 与 PnR 签核：`skills/fpga-clock-skew-closure/SKILL.md`、`skills/pds-pg2l200h-build/SKILL.md`
- 波形定位：`skills/verilator-modelsim-waveform/SKILL.md`
- 约束校验：`skills/pin-fdc-validator/SKILL.md`
- 位流新鲜度：`skills/pds-gui-rebuild-audit/SKILL.md`
