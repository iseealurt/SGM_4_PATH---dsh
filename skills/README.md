# SGM SoC Agent Team — 项目技能包

本目录是后续agent的**工作流技能**，不是功能规格。权威顺序：用户最新指令 > `Pango_version_project/sgm_4_path_dsh/SOC_SPEC.md` v2.0 > `MIGRATION_PG2L200H.md`及最新报告/日志 > 技能包（操作经验）。状态变化快，先读当前文件/报告，不把本索引当签核。

## 加载顺序

先读 [soc-project-handoff](soc-project-handoff/SKILL.md)，再按任务加载：

| 任务 | 技能 |
|---|---|
| PDS构建/工程/时序资源/定位失败 | [pds-pg2l200h-build](pds-pg2l200h-build/SKILL.md) |
| 用 pdsflow MCP 受控启动 PDS 构建、解析时序/资源、对比基线和审计位流新鲜度 | [pdsflow README](../Pango_version_project/sgm_4_path_dsh/hw/soc/tools/pdsflow/README.md) |
| 判断改过的RTL是否真进入位流、GUI Outdated、Rerun All | [pds-gui-rebuild-audit](pds-gui-rebuild-audit/SKILL.md) |
| 生成/重生成Pango IP（DDR、PLL等） | [pango-ip-compiler-gui](pango-ip-compiler-gui/SKILL.md) |
| J26相机、Bank电压/电气/活动FDC | [pangu200kmini-camera-io](pangu200kmini-camera-io/SKILL.md) |
| D64四路径算法/接口/既有评估 | [sgm-d64-baseline](sgm-d64-baseline/SKILL.md) |
| AXI4标准DDR、verilog-axi、DMA/仲裁集成 | [soc-axi-integration](soc-axi-integration/SKILL.md) |
| 用soclink MCP做双摄→RAW→HDMI链路回归/读结果 | [soclink-mcp-verification](soclink-mcp-verification/SKILL.md) |
| PG2L200H时钟域/PLL/FDC/OSERDES skew闭合 | [fpga-clock-skew-closure](fpga-clock-skew-closure/SKILL.md) |
| QSPI位流固化、SCBV、黄金回退/远程升级约束 | [remote-upgrade-flash-provisioning](remote-upgrade-flash-provisioning/SKILL.md) |
| 抓短时间窗波形并用ModelSim WLF View查看（GTKWave在WSLg下空白） | [verilator-modelsim-waveform](verilator-modelsim-waveform/SKILL.md) |
| 按改动类型选回归层、读结果、排查桩/缓存/MCP重载等假失败 | [regression-triage](regression-triage/SKILL.md) |
| 改FDC/引脚后只读自查重复LOC、缺失LOC/VCCIO、CSV不一致、顶层端口覆盖 | [pin-fdc-validator](pin-fdc-validator/SKILL.md) |

工具与待建设自动化清单：[AUTOMATION_OPPORTUNITIES.md](AUTOMATION_OPPORTUNITIES.md)；合并开发方案：[DEVELOPMENT_PLAN.md](DEVELOPMENT_PLAN.md)；历史交接文本：[HANDOFF_PROMPT.md](../HANDOFF_PROMPT.md)（可能落后于最新代码，以当前报告为准）。

## 固定口径

- 器件 `Logos2 / PG2L200H / -6 / FBB676`，盘古200K MINI，PDS2025.2。
- SGM **四路径D=64原版，`MAX_MATCH_DEPTH_WIDTH=6`**；不要恢复D32/两路径/新两路径黄金。
- DDR **HMIC_S v1.16a Standard AXI4**，不是旧v1.10 Simplified。
- HDMI最终 **1080p60 FPGA直接TMDS/OSERDES**，不是MS7210并行RGB或旧720p；用户验收当前仍是工程/时序/资源报告，功能验证可后置，不烧录实物除非明确授权。
- 相机J26全部L7/3.3V Bank、LVCMOS33；活动约束 `constraints/camera_j26_pg2l200h.fdc`。模组DOVDD2.8/DVDD1.5，2.8进3.3 Bank仍有上板电气项。
- 两片W25Q128 U15/U9按官方Master SPI X8证据是共同配置组，不能任意当独立用户盘；见remote-upgrade技能。

## 当前已存在的东西（先验证再引用）

- **`soclink` MCP已安装并生效**：`mcp__soclink__link_*` 15工具（原10 + `link_list_artifacts`/`link_read_artifact`/`link_validate_scenario`/`link_get_frame_image`/`link_cleanup_jobs`），支持`boot_check`/`e2e_raw_3pairs`，使用AXI_RAM+延迟profile、idle SGM stub、符号级TMDS桩；它是有明确边界的验证模型，不是全芯片上板证明。帧图/清理用法见 [soclink-mcp-verification](soclink-mcp-verification/SKILL.md)。
- **`pdsflow` MCP已安装并生效**：`mcp__pdsflow__pdsflow_*` 15工具（`pdsflow_health/list_projects/project_info/status/build_start/wait/log/cancel/list_jobs/timing_summary/resources/compare_runs/skew_detail/bitstream_info/audit`）；只读解析 + 受控 `synthesize`/`pnr` 构建；不自动烧录。用法见 [pdsflow README](../Pango_version_project/sgm_4_path_dsh/hw/soc/tools/pdsflow/README.md)。
- `hw/soc/sim/cocotb`：P1 9目录/71 testcase，`make p1`、`make p1-dir DIR=...`。
- `hw/soc/tools/pin_fdc_validator.py`：只读约束自查（重复LOC/缺LOC/VCCIO/IOSTANDARD/CSV/顶层端口覆盖），用法见 [pin-fdc-validator](pin-fdc-validator/SKILL.md)；不替代 PDS ConstraintEditor。
- `hw/soc/tools/regressctl.py`：统一回归 CLI（P1 `p1`/`p1_dir`、`cam_tb`、`p0_smoke`/`rtlcheck`/`selftest`；后台 job + 结构化 result，不硬编码 PASS），用法见 [regression-triage](regression-triage/SKILL.md) 与 `hw/soc/tools/REGRESSCTL.md`。
- 最新时序以 `hw/soc/build/soc_top` 下最新报告为准；截至2026-12-23晚已有 `report_timing_v0p15_clk4.rtr` 显示 `All Constraints Met.`（时钟树GTP_CLKBUFG优化后）；旧v0.13/v0.14的skew违例是历史，不是当前最终状态。不要把任何旧资源/时序数字写成当前结论。
- 事实入口：[功能规格v2.0](../Pango_version_project/sgm_4_path_dsh/SOC_SPEC.md)、[迁移记录](../Pango_version_project/sgm_4_path_dsh/MIGRATION_PG2L200H.md)、[相机电气](../Pango_version_project/sgm_4_path_dsh/CAMERA_MODULE_INTERFACE.md)、[远端升级/PFlash分析](../Pango_version_project/sgm_4_path_dsh/REMOTE_UPGRADE_REVIEW.md)、[M1链路报告](../Pango_version_project/sgm_4_path_dsh/hw/soc/sim/reports/M1_RAW_E2E_REPORT.md)、[时钟树指南](../Pango_version_project/sgm_4_path_dsh/hw/soc/sim/reports/CLOCK_TREE_GUIDE.md)、[soclink](../Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/README.md)。

## 注意
所有 `SKILL.md` 均为合法 UTF-8 无 BOM（PowerShell 默认控制台读出乱码只是显示编码问题，不是文件损坏）。`pds-pg2l200h-build` 与 `soc-project-handoff` 已按 v0.15-CLK4 / M1 基线重写（旧版本细节仅见 `pds-pg2l200h-build` 文末“历史版本记录（仅参考）”，不是当前状态）。执行前以最新报告/代码与 [DEVELOPMENT_PLAN.md](DEVELOPMENT_PLAN.md) 为准，不要重复未经验证的旧结论。
