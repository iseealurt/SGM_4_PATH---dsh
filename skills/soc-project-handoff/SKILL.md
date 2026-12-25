---
name: soc-project-handoff
description: 接手SGM PG2L200H整机SoC开发时先恢复事实、判断完成边界并选择下一步；防止沿用旧D32/PGL50H口径或把评估工程/模型通过当整机交付。
---

# SoC Project Handoff

## 何时使用
新 agent 接手、上下文压缩后恢复、或多个 agent 并行开发前。先读对“已完成 / 边界 / 下一步”，再动手。

## 快速事实（2026-12-25 基线）
路径如无特别说明均相对项目根 `Pango_version_project/sgm_4_path_dsh/`。

- **设计/时序**：soc_top **v0.17-BURST**（2026-12-26，含 boot-auto-init 修复 + AXI 事务 burst 优化，未改 `axi_interconnect`）；`hw/soc/build/soc_top/report_timing_v0p17_burst.rtr` = **`Design Summary : All Constraints Met.`**，0 violated paths；位流 `soc_top_v0p17_burst.sbit`（SHA-256 `49153686ae85883e58348dc0a96d6c295c6f07bb3035fdbc3493f5558aee1d0b`）；资源 CLMA 14,886/30,075（50%）、FF 48,509/240,600（21%）、LUT 45,419/120,300（38%）、DRM 118/415、GPLL 4/10（余 6）、PPLL 2/10、HSSTLP_PLL 0/4；发布副本 `hw/soc/release/v0p17_burst/`。`v0p16_full` / `v0p15_clk4` 是历史版本。
- **时钟树**：OCLKDIV 支路 3 级 `GTP_CLKBUFG`（`u_disp_oclk_buf → _dly → _dly2`）使 OSERDES OCLKDIV/SERCLK skew 收敛；架构/新增时钟域清单见 `hw/soc/sim/reports/CLOCK_TREE_GUIDE.md`。旧 v0.13/v0.14 的 skew −0.274/−0.198 是历史。
- **M0a**：soclink `boot_check` PASS（Verilator + `hwsim/`，profile `raw_axiram`）：PLL/DDR lock、`led=0111`、UART `PING→OK PONG`、`STATUS?` 前缀。
- **M0b / Gate E**：PASS（**测量范围内**）。`ddr3_std_sim` = AXI_RAM + 可调延迟层（按 class 的 `lat_profile_v1`，`+MEM_LAT_HEX=`）；对真实 DDR3 IP + 2×Micron 模型的 ModelSim 单 master BFM 延迟统计，16/16 行在容差内；`result.mem.equiv="verified"`。范围/残差（aw_to_w0 0→1 clk、rd len255 无 burst 内 stall、无 8-master 并发）见 `hw/soc/sim/link/mem_equiv/MEM_EQUIVALENCE.md` 与 `GATE_E_STATUS.json`。
- **M1**：`e2e_raw_3pairs` **PASS**，最新 job `20261223-203647-46a5`（最终 CLK4 RTL；此前修复后首跑 `20261223-171226-c711`）：3 对图 A/B/C；左右 RAW 区域 RGB565 逐像素 **0 mismatch**（6/6 区域帧，各 307,200 px）；observed `[0,0,1,1,2]` → normalized `[0,1,2]`；每帧 active_pixels=2,073,600、lowbit_err=0、伪彩/其它区非黑=0、bad_frames=0。报告 `hw/soc/sim/reports/M1_RAW_E2E_REPORT.md`。
- **M2 全链路（2026-12-25）**：新增 `full_stub` profile / `e2e_full_stub_real_1pair`；真实摄像对 `assets/real_left_640x480.png`/`real_right_640x480.png`（用户 PGL50 prototype 采集）经真实 rect(identity LUT)→sgm_in_dma→bridge→确定性合规 stub→pseudo_writer→HDMI。**PASS** 1pair job `20261225-160032-f4ec`（624.9s wall / 258.13ms sim）、**2pairs PASS** job `20261225-161220-f59d`（1049.0s / 424.67ms）；**AXI burst 优化后复跑** `20261226-010651-d0c0` PASS（0 incomplete frames，432.58s / 174.87ms）：RECT CORR CRCs `daa69f98/210d6a19/da9318ce/210d6a19`；PSEUDO CRC `d7e828e7`、valid 298595 == golden；pseudo lag/收敛、stats/error 检查通过（`err_flags=0x0008` 仅 RAW_STARVE）。
- **M3 真实 D64 SGM 全链路（2026-12-25/26）**：`full_rtl` profile（真实 11 个 `hw/sgm_d64/rtl` 文件 + `RTL/sgm_pango_ram*_sim.sv`）`e2e_full_rtl_1pair` 数值 **PASS** job `20261225-155110-d658`（1062.4s wall / 274.79ms sim）；**AXI burst 优化后复跑** job `20261226-021256-b427` PASS（0 incomplete frames，866.2s / 191.52ms）：PSEUDO CRC `7844cafb`、valid 301626 == 独立 D64 参考模型 golden（`Bench/datapath/ref_model.py`，已对固定 Adirondack golden bit-exact 校验；真实对输出在 `assets/real_pair_d64/`）。报告 `hw/soc/sim/reports/M2_M3_FULL_CHAIN_REPORT.md`、`PERF_DDR_BANDWIDTH_DIAGNOSIS.md`。
- **RTL 修复 v0.15→后续**：`soc_sgm_bridge.sv` 增加 boot-time auto-init（修复 `seq_busy` 含 `~sgm_ready` 导致真实 SGM 永不启动的 deadlock）；raw_axiram idle stub 仍 init 失败→compute 保持 blocked，M1 不变；`boot_check`/`e2e_raw_3pairs`/`e2e_raw_real_1pair` 修复后均 PASS。**已用 `pdsflow_build_start(flow="pnr")` 重跑签核**（job `20261225-161243-f215`，passed 1128.71s，All Constraints Met；新位流 `0C1FFDF3…C8164` 见 release `v0p16_full`）；旧 v0.15-CLK4 位流不含该修复。
- **RTL 修复**：`soc_cam_dma` **v0.14-LINK** 增加 `D_FILL` + 8-beat prefill（`bbuf[0:7]`/`bcnt`），先收满 8 beat 再发 AW，避免单事务 `axi_interconnect` 被长期占写而饿死 `display_fetch`（修复前仅 ~205/480 行显示）。备份 `hw/soc/sim/link/artifacts/rtl_backup/soc_cam_dma.sv.orig_M0a`。
- **回归基线**：P1 9/9 PASS（`hw/soc/sim/cocotb/results_cocotb_p1.txt`，seed 20261222，2026-12-23 汇总 wall_s=1013.1）；cam_tb 9/9 PASS（`hw/soc/sim/cam_tb/results_iverilog.txt`）；时钟树改动后 `p1_display`/`cam_tb tb_display`/`boot_check` 已复测（M1 §7.3）。
- **工具**：`soclink` MCP 已安装（`mcp__soclink__link_*` 15 工具，含 artifacts/帧图/场景校验/清理），运行方式见 `skills/soclink-mcp-verification/SKILL.md`；`pdsflow` MCP 已安装（`mcp__pdsflow__pdsflow_*` 15 工具：受控构建/时序资源解析/对比/位流审计），见 `hw/soc/tools/pdsflow/README.md`；ModelSim license 已恢复（P2 BFM/延迟可用）；开源 Icarus/Verilator 编译不了加密 DDR3 `.vp`。

## 完成边界（不要把模型 PASS 说成整机通过）
M1 PASS 的准确表述：**在 AXI_RAM + latency profile 模型下，camera → RAW → HDMI 基础链路逐像素/顺序通过**。尚未覆盖：
- **真实 DDR3**：AXI_RAM 不是 HMIC_S 真实 IP；Gate E 只覆盖单 master、无并发、顺序 BFM（无 8-master 行/刷新调度差异；初始化时延不模拟）。
- **SGM/rect/伪彩算法**：soclink v1 中 SGM 是 idle 同端口 stub，伪彩区域期望全黑；`e2e_raw` 通过 ≠ SGM/rect/伪彩正确。
- **M2/M3 边界**：`full_stub` 验证控制/rect/pseudo 链路，`full_rtl` 验证真实 D64 数值；两者在当前仿真中发现 **display fetch 在计算负载下有 underrun**（部分帧右 RAW 约 56 行全零，记为 incomplete display frame；golden 只在完整帧上检查、最终收敛帧完整）。这仍是真实性能/仲裁缺口，尚未修复。LUT 为 identity（未做畸变校正）；ModelSim/实板 DDR3 并发、pin级 TMDS 未覆盖。
- **相机初始化**：link bench 用 `soc_ov5640_init_sim.sv` fast SCCB shim；真实 254 项 SCCB 由 P1 `p1_sccb_init` 单独覆盖；相机物理/DVP 电气未上板。
- **TMDS**：符号级抓取在 OSERDES 前 10-bit（经过真实 `rgb2tmds`/`tmds_encoder`），`outputserdes` 为桩，pin 级 742.5 MHz 串行未模拟/未测。
- **板上**：最终位流**未烧录、未上板验证**；SCBV 等烧录前项未签；不要声称硬件验收通过。

## 下一步
1. **全链路后续**：M2/M3 已在真实对 1pair 上通过；待做 2pair 扩展、display fetch underrun 修复（burst/仲裁/行缓冲）、用新 RTL 重新 PnR 并生成新位流/时序报告，再考虑真实 DDR3 并发与上板。
2. **真实 DDR3 / 时序**：按需跑 `hw/soc/sim/p2_ddr3/modelsim/` 的 P2 BFM/延迟回归、memlat 刷新；每次 PDS PnR 后逐项看 Setup/Hold/Recovery/Removal/MPW/Skew 与 PLL 资源（见 `skills/fpga-clock-skew-closure/SKILL.md`）。
3. **上板 / P4**：需用户明确授权才烧录/JTAG/SPI/Flash；验证真实 DDR3、pin 级 TMDS、相机电气、UART 命令壳。工具建设不阻塞 RTL/时序/上板主线。
4. **自动化**：`skills/DEVELOPMENT_PLAN.md` 的 A/B 已交付（pdsflow MCP、soclink artifacts/帧图/校验/清理、更新后的 PDS/handoff skills 与 waveform/regression/pin-fdc 新 skills）；迭代 C 的 `regressctl.py` CLI 已交付（P1/cam_tb/p0/rtlcheck/selftest；`unitreg` MCP 包装尚未做）。按任务加载 `skills/README.md` 中的技能（回归选 `regression-triage`，看波形选 `verilator-modelsim-waveform`，改约束选 `pin-fdc-validator`）。

## 接手步骤
1. 读 `SOC_SPEC.md`（当前 v2.0）与 `MIGRATION_PG2L200H.md` 最新状态；再看最新报告/日志/代码。**事实优先级：最新报告/日志 > 代码/脚本 > skill/文档/会话叙述**。
2. 确认当前目标口径：整机工程可被 PDS 打开看时序/资源；功能验证与上板是独立阶段、各有授权与边界。不要只交独立算法核或评估工程。
3. 快速核实现状：`skills/README.md`、`hw/soc/release/v0p15_clk4/README.md`、最新 `report_timing_v*.rtr`、最新 `link/artifacts/jobs/*/result.json`、`results_cocotb_p1.txt`、`results_iverilog.txt` 的时间戳；不要引用过时数字。
4. 修改前找最新文件/报告时间，避免覆盖其他并行 agent 的工作；写模块放清晰子目录，保留参考/评估工程；按任务类型选技能与回归层。
5. 每完成一项记录命令、退出码、报告路径、真实通过/失败原因（写入 `MIGRATION_PG2L200H.md` 或对应报告）；结论只从当次日志/报告确认，不硬编码 PASS。
6. 长任务用托管后台 job / MCP 阻塞等待，不 shell sleep 轮询：PDS PnR ~25 min、`e2e_raw_3pairs` ~260 s、`make p1` 约 1013–1065 s、`boot_check` ~20 s。

## 权威入口
- 规格/迁移：`SOC_SPEC.md`、`MIGRATION_PG2L200H.md`、`CAMERA_MODULE_INTERFACE.md`
- 报告：`hw/soc/sim/reports/M1_RAW_E2E_REPORT.md`、`CLOCK_TREE_GUIDE.md`、`P1_UNIT_REPORT.md`、`P0_ENV_REPORT.md`；`hw/soc/sim/link/README.md`、`hw/soc/sim/link/mem_equiv/MEM_EQUIVALENCE.md`
- 计划/索引：`skills/README.md`、`skills/DEVELOPMENT_PLAN.md`、`skills/AUTOMATION_OPPORTUNITIES.md`（盘点依据）

## 硬性禁止 / 易错
- 不要恢复 D=32 两路径 / `sgm_2path_ref`；用户选原版四路径 D=64，`MAX_MATCH_DEPTH_WIDTH=6`。
- 不要把旧 HMIC v1.10 Simplified 或旧 720p/MS7210 当最终规格：DDR 为 HMIC_S v1.16a Standard AXI4，HDMI 为 1080p60 FPGA 直接 TMDS/OSERDES。
- 不要把 FZ/200Pro+ 的 LOC 复制到盘古 MINI；电气可借鉴，LOC 只来自 MINI 官方映射。活动相机约束 `constraints/camera_j26_pg2l200h.fdc` + `camera_j26_pinmap.csv`；改约束先用 `pin_fdc_validator.py` 自查（不替代 PDS ConstraintEditor）。
- PDS 已有工程用 `pds_shell -project soc_top.pds -run pnr`（从 compile 起全流程）；**不要用 `-file` 改已有工程**（会 `create_project -force` 新建/覆盖）；不要把 `soc_top.pds` 传给 `-project_name`（得到 `.pds.pds`）。只做 GUI “Generate Bitstream” 不重编前置阶段，属假更新（见 `skills/pds-gui-rebuild-audit/SKILL.md`）。
- PDS `gen_bit_stream` 要求所有顶层 I/O 有 LOC；独立评估工程缺板级约束时 bitstream 失败要如实报告。签核逐项看 `Design Summary`、Setup/Hold/Recovery/Removal/MPW、Skew Slow/Fast。
- 仿真 PASS 必须由 `results.xml` failures/退出码/CHECK 行/TB 的 `*_PASS` 推导，不能硬编码；升级 soclink runner 后重启/确认 MCP server 进程；改 RTL 关注构建缓存 hash；`stub_serdes.v`/`hwsim` 桩与真实原语要同步。
- 不要再把旧 v0.13/v0.14 的 skew −0.274/−0.198 当当前状态，不要再写“ModelSim 无 license”。
- 仅当整机工程、真实时序/资源报告、未完成清单都核实后才可标记目标完成；烧录/Flash/JTAG/SPI/eFuse 操作先获用户明确授权。
