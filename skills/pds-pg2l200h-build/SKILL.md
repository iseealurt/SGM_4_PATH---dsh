---
name: pds-pg2l200h-build
description: 用Pango PDS 2025.2命令行构建PG2L200H工程、检查编译/综合/布局布线/时序/资源，以及创建新批处理工程与诊断常见错误（当前基线 v0.17-BURST）。
---

# PDS PG2L200H Build

> 本文是操作经验，**不是签核**。路径如无特别说明均相对 `Pango_version_project/sgm_4_path_dsh/`；先用最新报告/日志核实再引用数字。所有 `skills/**/SKILL.md` 均为合法 UTF-8 无 BOM（PowerShell 默认控制台显示乱码只是编码显示问题）。
> 深度背景：`hw/soc/sim/reports/M1_RAW_E2E_REPORT.md`（§6 skew 根因、§7 时钟树迭代）、`hw/soc/sim/reports/CLOCK_TREE_GUIDE.md`、`skills/soclink-mcp-verification/SKILL.md`。

## 当前基线：v0.17-BURST（2026-12-26）——先看这里
- **最新**：`report_timing_v0p17_burst.rtr` = **All Constraints Met.**，0 violated paths；位流 `soc_top_v0p17_burst.sbit`（SHA-256 `49153686ae85883e58348dc0a96d6c295c6f07bb3035fdbc3493f5558aee1d0b`，PnR job `20261226-021256-518a`，1642.62s（与 full_rtl 并发跑；正常约 20–28min））；资源 CLMA 14,886/30,075（50%）、FF 48,509/240,600（21%）、LUT 45,419/120,300（38%）、DRM(grid) 118/415、GPLL 4/10（余 6）、PPLL 2/10、HSSTLP 0/4；Setup Slow worst +0.103 ns，Skew forward +0.232/+0.102、reverse +0.137/+0.723，全部 0 failing；发布副本 `hw/soc/release/v0p17_burst/`。
- v0.17 包含：`soc_sgm_bridge` boot-time auto-init 修复 + `soc_rect_engine` LUT/source row 5×8-beat burst + `soc_sgm_in_dma` 8-beat burst + `soc_pseudo_writer` 4KB-safe 3-beat mask burst；未改 `axi_interconnect`。全链路 full_stub/full_rtl 均 0 incomplete frames；详见 `hw/soc/sim/reports/PERF_DDR_BANDWIDTH_DIAGNOSIS.md` §6 与 `M2_M3_FULL_CHAIN_REPORT.md`。
- v0.16-FULL（`0C1FFDF3…`，2026-12-25）是上一版（仅 boot-init 修复，无 burst 优化），保留作历史；v0.15-CLK4 是时钟树历史基线，其位流不含 SGM auto-init 修复。

## 历史基线：v0.15-CLK4（2026-12-23）
- **时序**：`hw/soc/build/soc_top/report_timing_v0p15_clk4.rtr` = **`Design Summary : All Constraints Met.`**，0 violated paths。
- **OSERDES OCLKDIV/SERCLK skew 已收敛**：OCLKDIV 支路 3 级串联 `GTP_CLKBUFG`（`u_disp_oclk_buf → u_disp_oclk_buf_dly → u_disp_oclk_buf_dly2`，v0.15-CLK4，`hw/soc/rtl/soc_top.sv`）。
  - 正向 `soc_pix_clk148m5 → soc_tmds_clk742m5`：Slow actual 0.048 / req 0.280 / **slack +0.232**；Fast actual 0.061 / req 0.163 / **slack +0.102**。反向：Slow **+0.137**、Fast **+0.723**。Skew Summary 0 failing。
  - Setup / Hold / Recovery / Removal / MPW：**全部 0 failing**。
- **Setup Slow WNS (ns)**：rst +3.740；ddrphy_sysclk self +0.557；ddrphy→phy_dq_sysclk_0 +0.247、→phy_dq_sysclk_1 +0.193；soc_aclk100 +1.814；soc_sgm_clk +1.670；soc_pix_clk148m5 +0.648；soc_tmds_clk742m5 +0.359；cam1_pclk +1.397；cam2_pclk +1.262。
- **位流**：`soc_top_v0p15_clk4.sbit`（9,188,552 B），SHA-256 `C1C7C98CD470B960FD882E03A9B2646671FF62F3D9BEF5A41374DBC8A024851F`；PnR 2026-12-23 20:11:04→20:36:22（约 25m18s），rc=0，日志 `pds2025_pnr_v0p15_clk4.log`。
- **资源 (PnR)**：CLMA 11,284/30,075（38%）；DRM 113/415；GPLL 4/10（**余 6**）；PPLL 2/10；HSSTLP_PLL 0/4。
- **发布副本**：`hw/soc/release/v0p15_clk4/`（`soc_top_v0p15_clk4.sbit`、`report_timing_v0p15_clk4.rtr`、`README.md`）。
- **回归**：P1 9/9 PASS（`hw/soc/sim/cocotb/results_cocotb_p1.txt`）；`e2e_raw_3pairs` PASS（job `20261223-203647-46a5`，最终 CLK4 RTL）；P1-08/cam_tb display 通过（M1 §7.3）。

> 已过时、不要再当现状：~~“ModelSim vsim 无 license”~~（license 已恢复；P2 ModelSim BFM/延迟仿真可跑，只有开源 Icarus/Verilator 编译不了加密 DDR3 IP）；~~“OSERDES skew 残差 −0.274/−0.198”~~（v0.3–v0.14 历史，CLK4 已过）；~~`report_timing_v0p13.rtr` 是最新基线~~。

## 当前工程与构建流程（soc_top）
- 工程：`hw/soc/build/soc_top/soc_top.pds`（已含调优 PnR 选项如 `optimize_multi_corner_timing`；**不要用 `-file` 重建**）。
- 工具：`D:\pango\PDS_2025.2-ads\bin\pds_shell.exe`（2025.2 build211867）。
- 综合：`pds_shell.exe -project soc_top.pds -run synthesize` → 约 7 min（v0.14-LINK 实测 6m50s，rc=0）。
- 全流程：`pds_shell.exe -project soc_top.pds -run pnr` → compile→synthesize→device map→place→route→route optimize→report timing→generate bitstream，**约 25 min**（CLK4 25m18s；v0.13 约 21m30s、v0.14-LINK 约 19m21s，随版本波动），rc=0 且末尾有 `Process "Generate Bitstream" done.`。长任务放后台 job，不 busy-poll。
- 输出：按版本复制为 `hw/soc/build/soc_top/report_timing_v*.rtr` / `soc_top_v*.sbit`，日志 `pds2025_pnr_v*.log`；正式/候选发布放 `hw/soc/release/<ver>/`（见 `v0p15_clk4/README.md`）。原始报告 `prj_tasks/pnr_1/report_timing/soc_top.rtr`，原始位流 `prj_tasks/pnr_1/generate_bitstream/soc_top.sbit`。
- 读报告：`report_timing_v*.rtr` 要逐项看 `Design Summary`、Setup/Hold/Recovery/Removal/MPW 各 Summary 的 failing endpoints 和 **Skew Summary（Slow/Fast）**，不能只看 `Design Summary` 一行。资源看 PnR log 的 `Device Utilization Summary :`（或 `run_route_optimize.log`）。**综合 `soc_top.snr` 的 LUT/FF 口径 ≠ PnR 的 CLMA/LUT/FF**，不要混用。
- `pdsflow` MCP **已安装**（`mcp__pdsflow__pdsflow_*`，15 工具）：`pdsflow_health`/`pdsflow_list_projects`/`pdsflow_project_info`/`pdsflow_status`/`pdsflow_build_start`/`pdsflow_wait`/`pdsflow_log`/`pdsflow_cancel`/`pdsflow_list_jobs`/`pdsflow_timing_summary`/`pdsflow_resources`/`pdsflow_compare_runs`/`pdsflow_skew_detail`/`pdsflow_bitstream_info`/`pdsflow_audit`。优先用 `pdsflow_build_start(flow="synthesize"|"pnr")` 受控构建（只接受这两种 flow，不提供只 Generate 的“重建”模式），再用 `pdsflow_timing_summary` / `pdsflow_resources` / `pdsflow_compare_runs` / `pdsflow_audit` 取结构化事实；工具不可用或需自定义报告时再走上文 CLI 与手工解析。详见 `hw/soc/tools/pdsflow/README.md`。

## 时钟树与签核经验（当前有效）
- **只靠物理时钟树匹配 skew**：PDS `Skew Summary` 比较 OSERDES `OCLKDIV` ↔ `SERCLK` 引脚插入延迟（本器件 Slow ≤0.280 ns、Fast ≤0.163 ns），不是普通 setup/hold。已验证无效/已回退：`set_clock_latency -source`（替换式约束）、PLL `STATIC_PHASE0`（+0.3367 ns 并同步改 `edge_shift`，Skew Summary 不变）、把 742.5 MHz SERCLK 拆成 2 个并行 `GTP_CLKBUFG`（skew 不变且引入 DDR setup −0.005）。最终在 OCLKDIV 支路串 **3 级** `GTP_CLKBUFG`（2 级仍略差：−0.021/−0.048）。
- 新增/修改时钟域按 `CLOCK_TREE_GUIDE.md` §4：GPLL 预算（现余 6；PPLL/HSSTLP_PLL 是专用资源不要占）、FDC `create_clock`/`create_generated_clock` 的 `edges/edge_shift` 与 PDS `I: Infer clock:` 一致、显式 `GTP_CLKBUFG`、异步组、同步更新仿真桩（`cam_tb/stub_serdes.v`、`link/bench/hwsim/gtp_prims_sim.sv` 等）、重跑 PnR 再确认 Skew Summary。
- generated clock 写在 PLL 输出 pin 上：`[get_pins {u_pll_sys/u_gpll:CLKOUT0}]`（如 `-source [get_ports {ref_clk_p}] -master_clock [get_clocks {ref_clk}] -edges {1 2 3} -edge_shift {0 1 2} -add`）；先跑 synth 看 PDS 打印的 inferred 时钟再写入 FDC。同一 PLL 的 pix148.5/tmds742.5 保持同步、不要放进 async 组；不同 PLL/外设时钟 `set_clock_groups -asynchronous`；跨组一律异步 FIFO/toggle 2FF。
- 慢速异步输出 `led[*]`、`uart_txd` 用 `set_false_path -to [get_ports {...}]`，避免无意义的端口 setup 检查。
- 3 级缓冲是本器件/本版图的 deskew 结果；改 RTL/缓冲/布局后必须重跑 PnR 重新确认 Skew Summary。M1 §6.1：厂商参考同项检查的过约束程度/真实 742.5 MHz 串行时序仍需上板确认，不要把它说成已上板验证。
- 其它时序经验：125 MHz 上 DRM→APM→乘加链必须拆拍流水；512-bit 命令译码拆 2–3 拍；LUT-RAM FIFO 写地址路径加写寄存级；双时钟同步读 RAM（`always_ff @(posedge wclk) if(we) mem[wa]<=wd; always_ff @(posedge rclk) rd<=mem[ra];`）推断 1 个 `GTP_DRM36K`（256×64 probe：DRM 1, LUT 0, FF 0），可做行缓冲。

## 工程/脚本与常见错误
- 新建小工程：`set_arch -family Logos2 -device PG2L200H -speedgrade -6 -package FBB676`；源文件 `add_design {绝对正斜杠路径} -library work`；约束 `add_constraint {path}`（soc_top 另加相机 FDC 与主 FDC 的 `create_clock cam1_pclk/cam2_pclk -period 14.0` 等，见现有工程）。SystemVerilog（尤其开源 verilog-axi）compile 前设 `set_option -options { top_module {TOP} verilog_standard {SystemVerilog}} [get_filesets design_1]`；然后 `compile -top_module TOP`；批处理 `pds_shell -file script.tcl -project_name name.pds`。
- **`-project_name` 陷阱**：若把 `soc_top.pds` 传给 `-project_name` 会得到 `soc_top.pds.pds`，核实并规范重命名自己生成的。**`-file` 会 `create_project <脚本名>.pds -force` 新建工程并覆盖同目录 impl.tcl/run.log**，且不能与 `-project` 同时用；改已有工程不要用 `-file`，自定义流程可在脚本里 `open_project {…soc_top.pds}` 再 `launch_tasks`（`get_tasks` 需要参数，不能裸 `puts [get_tasks]`）。
- `vhdl_standard` 与 soc_top 无关。开源 verilog-axi 的 `axi_interconnect` 还依赖 `arbiter.v`/`priority_encoder.v`（漏了报 Verilog-4072 undefined module）；slave 侧 `s_axi_buser/ruser/...` 是 interconnect 输出，接 wire 或 `()`，不能接 `2'b00`（Verilog-4111 illegal lvalue）。
- **S_COUNT 打包**：`axi_interconnect` S 侧向量 = `{masterN-1,...,master0}`（低位 master0）；每个 AW/W/B/AR/R 通道都逐通道核对拼接总宽度。曾漏接 master2 的 AW/W → rect 永不写、DRM 不增，compile/synth 不报错，只能靠资源/功能发现。
- **UTF-8 无 BOM**：`Set-Content -Encoding utf8` 可能带 BOM 致 ADS 首行 syntax error；用 `[IO.File]::WriteAllText(path, text, [Text.UTF8Encoding]::new($false))`。`buf` 是 ADS 保留字，换名；`Verilog-4304 $error not supported` → 切 SystemVerilog 模式。
- 约束报错：`ConstraintEditor-0046 Object p:xxx not found` = FDC 引用不存在的顶层端口（复制例程/生成 IP 的 FDC 过宽；删专用端口时约束一起删，只保留真实顶层/时钟）；`ConstraintEditor-0099 Port ... unspecified I/O constraint` = 最终 bitstream 要求所有顶层 I/O 有 LOC（核心评估可不生成 bitstream，但报告要说明）。生成 IP 的 FDC 可能把整块板非 DDR 端口也复制进来，不要盲用。
- 旧参考例程虽能出 bitstream 但 `Some Constraints Violated`，不可称收敛；报告数字只属于对应工程/版本。
- 环境：PDS、ModelSim 在 Windows 原生跑；iverilog/Verilator/cocotb 在 WSL Ubuntu。WSL 访问 `/mnt/e`（带空格的路径）只读源文件，构建目录放 WSL 内部 `~/sgm_sim/`，不在 `/mnt/e` 下编译。

## 仿真工具分工（现状）
- **ModelSim SE-64 2020.4 可用（license 已恢复）**：P2 真实 HMIC_S DDR3 IP + 2×Micron 模型 BFM/延迟特征在 ModelSim 跑通；工作目录用无空格短路径（如 `C:\ddr3_p2_work\...`），`vsim` 带 `-voptargs="+acc"`（否则 GTP_GPLL 的 vopt 优化 Infinity/卡死）；见 `hw/soc/sim/p2_ddr3/modelsim/README.md`。
- 开源 Icarus/Verilator 无法编译加密 `.vp` DDR3 IP（Verilator 视为 `PROTECTED skipped`）；链路 bench 用 `hwsim/ddr3_std_sim.sv`（AXI_RAM+延迟层），单元仿真用 cocotb（P1）/iverilog cam_tb，P3/P4 用 Verilator+SV。
- 真实 RTL 新增器件原语时同步加仿真桩（`cam_tb/stub_serdes.v`、`hw/soc/sim/link/bench/hwsim/`），否则 iverilog/Verilator 编译失败。

## 相关文档与技能
- `hw/soc/sim/reports/M1_RAW_E2E_REPORT.md`（§6 OSERDES skew 根因、§7 CLK1–CLK4 迭代）；`hw/soc/sim/reports/CLOCK_TREE_GUIDE.md`
- `skills/DEVELOPMENT_PLAN.md`（pdsflow 等自动化计划）；`skills/pds-gui-rebuild-audit/SKILL.md`（Outdated / 只 Generate 的头部时间假更新）；`skills/fpga-clock-skew-closure/SKILL.md`；`skills/soclink-mcp-verification/SKILL.md`
- 新增：`skills/verilator-modelsim-waveform/SKILL.md`、`skills/regression-triage/SKILL.md`、`skills/pin-fdc-validator/SKILL.md`

## 历史版本记录（仅参考，不是当前状态）
> v0.1–v0.14 的详细过程/数字已被后续版本取代，只用于追溯旧报告或回归对比。OSERDES skew 违例（如 −0.274/−0.198）全部属于 v0.3–v0.14 历史；ModelSim “vsim 无 license” 是 v0.5–v0.7 时期的临时现象，之后已恢复。

| 版本（2026-12-22/23） | 主要改动 / 发现 | 当时结果（仅历史） |
|---|---|---|
| v0.1→v0.2 | UART 命令壳 + rect + 伪彩 writer + 4-master 互连；S_COUNT 打包 bug、125 MHz 流水线、LUT-RAM FIFO 写路径 | v0.2 All Constraints Met；CLMA 8,278；DRM 107/415 |
| v0.3 | HDMI 1080p60：display fetch/linebuf/out + 参考 TMDS；首次出现 OSERDES skew；`rstn_ser` 修 Recovery/Removal | Some Constraints Violated，唯一违例 skew slow −0.274 / fast −0.198（8 endpoints）；18m02s |
| v0.4/v0.5 | 双路 DVP 采集 + cam_dma + frame_mgr（异步 FIFO 264b 推断 LUT-RAM）；toggle 跨域 | v0.5 21m39s；setup 全过，仍仅 skew 违例 |
| v0.6 | 显示槽跟随 / PSEUDO 三缓冲；`disp_acq` 握手 | 20m07s；仍仅 skew 违例 |
| v0.7–v0.10 | iverilog 单元 TB：修 cam_dma D_NEXT、pair_pseudo_slot、rect 灰度移位、mr_win 截断、display linebuf bank | 8 个 TB PASS；v0.8 PnR 20m37s（v0.9/v0.10 只记录单元仿真）；仍仅 skew 违例 |
| v0.11 | LUT loader/CRC32（比较取反）/ABORT：8-master 互连 | 9 TB PASS；18m35s；仍仅 skew 违例 |
| v0.12 | STATUS / SGM-ready 门控补齐 | 19m11s；CLMA 10,747、DRM 112；仍仅 skew 违例；交付 `report_timing_v0p12_final.rtr` |
| v0.13 | P1 cocotb 9 目录（71 testcase / 1054 CHECK，1064.8 s）；修 frame_mgr refcnt 泄漏、cmd_shell THRESH 回绕、cam_dma 帧中 SOF、display_fetch 4KB 跨界 | PnR 21m30s；CLMA 10,825/FF 43,376/LUT 47,243/DRM 112；skew −0.274/−0.198；sbit `1b74b9b3…83602`、`report_timing_v0p13.rtr` |
| v0.14-LINK | `soc_cam_dma` 增加 D_FILL + 8-beat prefill（bbuf），避免单事务 axi_interconnect 被长期占写饿死显示取数；M1 `e2e_raw_3pairs` PASS、P1 9/9 | 综合 6m50s；PnR 19m21s；CLMA 等见报告；skew 仍 −0.274/−0.198（与 cam_dma 改动无关）；sbit `843314c9…adbf` |
| v0.15-CLK1..4 | CLK1 并行拆 SERCLK 无效；CLK2 PLL STATIC_PHASE0 无效回退；CLK3 OCLKDIV 2 级 buffer（−0.021/−0.048）；**CLK4 3 级 buffer → 收敛** | CLK4：All Constraints Met；25m18s；sbit `C1C7C98C…851F`；GPLL 4/10（余 6） |

旧 P0 遗留（PDS simlib、Verilator UVM 探针等）不在本技能范围；最新状态看 `hw/soc/sim/reports/` 与 `skills/README.md`。
