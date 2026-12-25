# SGM_4_PATH — 自动化开发方案（合并版 v1.0）

日期：2026-12-24
依据：前端设计 agent 的 [AUTOMATION_OPPORTUNITIES.md](AUTOMATION_OPPORTUNITIES.md)、主 agent 的自动化审计与本轮实际开发记录、最新报告/代码。
目标：把 **PDS 长构建 → 结构化解签 → 对比 → 产物新鲜度审计** 做成可靠受控的 MCP；补齐回归/波形/板级开发的高频知识；在不分散 RTL/时序/硬件验收精力的前提下减少重复劳动与误判。

## 0. 已确认的现状（不要再重造）

| 项 | 状态 | 说明 |
|---|---|---|
| `soclink` MCP | **已安装生效** | server `soclink`（`@local/soclink-mcp`）；工具 `link_health/list_profiles/list_scenarios/list_jobs/run/wait/status/result/log/cancel`；profile `raw_axiram` 已缓存；场景 `boot_check`、`e2e_raw_3pairs`；最新 e2e 为 PASS（`20261223-203647-46a5`） |
| `soclink` 边界 | 必须写清 | AXI_RAM + 延迟 profile、idle SGM stub、fast SCCB shim、TMDS 10-bit 符号级抓取；**不证明**真实 DDR3 并发、SGM/伪彩算法、pin 级串行或上boards时序 |
| 最新 PDS 时序 | `v0.15-CLK4` | `hw/soc/build/soc_top/report_timing_v0p15_clk4.rtr`：**All Constraints Met.**，skew 全过；sbit SHA `C1C7C98C…851F`；GPLL 4/10（余 6）、PPLL 2/10、HSSTLP_PLL 0/4。旧 v0.13/v0.14 的 skew −0.274/−0.198 是历史 |
| 已有 Skills | 10 个目录 | 既有 6 个 + 本轮前端 agent 新增 `pds-gui-rebuild-audit`、`soclink-mcp-verification`、`fpga-clock-skew-closure`、`remote-upgrade-flash-provisioning`；README 已更新 |
| 需要清理的 skill | `pds-pg2l200h-build`、`soc-project-handoff` | `pds-pg2l200h-build` 正文停在 v0.13（232 行），仍写有“OSERDES skew 残差”“ModelSim vsim 无 license”等过时结论；ModelSim license 实际已恢复（P2 BFM 已实测），最新时钟树已收敛。**经检查所有 SKILL.md 均为合法 UTF-8**（PowerShell 默认控制台显示乱码 ≠ 文件损坏），只需内容更新，不需要按编码重写 |
| 已有可包装脚本 | 全部保留 | `hw/soc/sim/cocotb/Makefile`（`make p1` 9 组约 1065 s、`make p1-dir DIR=p1_display` 约 186 s、`rtlcheck`、`selftest`）；`cam_tb/run_all.sh`（9 个 iverilog TB）；soclink CLI/YAML/JSON；`hw/soc/tools/gen_*.py`；P2 ModelSim BFM/延迟脚本；`bench/wave_gui.sh`（WSL bash 单入口）+ `bench/wave.do.tpl`；PDS 工程/历史位流/GUI 重建审计 |
| 未做 | 本次要补 | `pdsflow` MCP；`unitreg` 回归接口；旧 skill 更新与 `verilator-modelsim-waveform`/`regression-triage`/`pin-fdc-validator`；soclink 帧图/artifacts/cleanup 扩展；`e2e_full` 全链路（等 SGM/伪彩集成后） |

## 1. 决策与原则

1. **优先做 `pdsflow` MCP 的最小可用闭环**：受控启动全流程 → 等待 → 解析 timing/resources → 对比基线 → 审计产物新鲜度。它耗时最长（20–25 min/次）、重复最多、误判代价最大（已实际遇到 GUI 只 Generate 造成“SHA 变了但逻辑没变”）。
2. **复用 `soclink`，不另造链路 MCP**；只在现有 `mcp_server.py`/`jobs.py` 上做低风险增量。
3. **MCP 只封装长任务、队列、结构化解析**；知识/清单放 skills；纯校验放 Python 脚本（如 `pds_audit.py`、`pin-fdc-validator`）。不先抽大而全的公共库。
4. **安全边界**：不自动 JTAG/SPI/烧录/eFuse/Flash；不运行来历不明的 PDS 命令；`pdsflow_build_start` 只能启动需要重跑前置阶段的流程，**不提供“只跑 Generate Bitstream 当重建”**（如确有需要，命名 `package_existing` 并显式标注 `rebuild=false, risk=header_only`）。取消只杀本 MCP 拥有的进程树，并记录“PDS 数据库可能不干净”。
5. **事实来源优先级**：最新报告/日志 > 代码/脚本 > skill/文档；`v0.15-CLK4` 之后不要再用旧 v0.13/v0.14 时序数字下结论；解析失败返回 `parse_warnings`，不能当通过。
6. **不抢跑后续阶段**：先 PDS 闭环 → skills/低风险 soclink 只读扩展 → 回归/全链路/板级按真实需求与用户授权推进。

## 2. 工作包与优先级

| 迭代 | 优先级 | 交付物 | 预估 |
|---|---|---|---|
| **A. `pdsflow` MCP** | P0 | 纯 Python parser/audit/jobs + stdio MCP + bundle；离线 fixtures 回归；一次实际受控调用 | 2–3 人日 |
| **B. Skills 修复 + soclink 只读扩展** | P1 | 更新旧 skills；新增 waveform/regression-triage/pin-fdc-validator；soclink 加 artifacts/frame image/validate（+低风险 cleanup） | 1–2 人日 |
| **C. `unitreg` 回归接口** | P1/P2 | 标准库 CLI `regressctl.py`，按需包 `unitreg` MCP；P1/cam_tb/p0/selftest/rtlcheck | 1–2 人日 |
| **D. 后续触发项** | P2+ | `e2e_full_chain_3pairs`（等 SGM/rect/伪彩集成）；波形导出只读工具（按需）；board UART MCP（上板授权后） | 按需 |

---

## 3. 迭代 A（P0）：`pdsflow` — PDS 工程/位流事实与受控构建 MCP

**位置（建议）**：`hw/soc/tools/pdsflow/`（Python 3.9 标准库，版本化）；harness bundle 同目录 `harness_bundle/`，沿用 `@deepseek-ai/dsh-mcp-client` 的 stdio/config-only 模式。
**运行产物**：`hw/soc/build/pdsflow_jobs/<job_id>/`（日志、元数据；在已忽略的 `hw/soc/build/` 下，不进 Git）。
**不写 RTL、不启 GUI、不烧录。**

### 3.1 分层

- `pdsflow/report.py`：纯解析库。
  - `.rtr` → `Design Summary`、Performance Summary、Setup/Hold/Recovery/Removal/MPW/Skew（Slow/Fast）各 summary 的 WNS/TNS/failing endpoints，及 violated path 列表。
  - PnR log → 资源表（CLMA/FF/LUT/DRM/APM/IO/GPLL/PPLL/HSSTLP）及错误/警告。
  - 解析失败/缺项 → `parse_warnings`，不返回猜测值。
- `pdsflow/audit.py`：位流/RTL 新鲜度。
  - RTL 最新 mtime、各阶段 `prj_tasks/**/run.log` mtime、sbit 长度/SHA、diff offsets（判断是否只有头部 ASCII 时间变化）、SCBV 警告。
  - 输出状态：`fresh | header_only | content_changed | stale_source | failed` + 证据（mtime 表、差异字节数/偏移、payload 是否变）。
- `pdsflow/jobs.py`：单活动构建队列（一个工程同一时间只允许一个 PDS 进程；启动前检查运行进程/锁）；`subprocess` 直接调 `pds_shell.exe`；stdout/stderr 日志同时落盘、GBK/UTF-8 容错；超时与进程树取消；事件驱动等待。
- `pdsflow/server.py`：薄 JSON-RPC stdio 映射，返回摘要 + 文件路径（完整报告不塞响应正文）。

### 3.2 工具集

**P0 最小集**

| 工具 | 说明 |
|---|---|
| `pdsflow_health` | `pds_shell` 路径/版本、活动 job、锁、工程根 |
| `pdsflow_list_projects` / `pdsflow_project_info` | 发现 `.pds`、器件/top、输出 sbit/报告/日志路径与 mtime |
| `pdsflow_status(project)` | 各阶段 mtime/阶段、是否有进程运行、锁、最近一次 job/退出码 |
| `pdsflow_build_start(project, flow="synthesize"\|"pnr", wait=true, timeout_s=...)` | 启动受控构建（`pnr` 会从 compile 起完整流程，默认超时 ≥1800 s；`synthesize` 约 7 min）；返回 job_id/状态 |
| `pdsflow_wait(job_id, timeout_s)` / `pdsflow_status(job_id)` / `pdsflow_log(job_id,max_bytes)` / `pdsflow_cancel(job_id)` / `pdsflow_list_jobs(limit)` | 与 soclink 同风格；事件驱动等待，禁止 shell sleep |
| `pdsflow_timing_summary(job_id\|report_path)` | JSON + 摘要：Design Summary、各 corner 各 summary 的 WNS/TNS/failing endpoints、violated paths；必须逐项检查，不能只看 `Design Summary` 一行 |
| `pdsflow_resources(job_id\|log_path)` | CLMA/FF/LUT/DRM/APM/IO/GPLL/PPLL/HSSTLP 已用/总数/百分比；剩余 PLL 数 |
| `pdsflow_compare_runs(base_job,new_job)` | WNS/TNS/failing endpoints/skew/资源/sbit SHA/payload 对比，输出 改善/退化/仅头时间不同/不可比 |
| `pdsflow_audit(job_id\|project)` | 复用 `pds-gui-rebuild-audit` 规则，输出 freshness 状态与证据；防止把旧位流报成新构建 |

**P1 增强**：`pdsflow_skew_detail(report, clock_pair?)`（Required/Actual/Slack slow+fast、buffer 链）；`pdsflow_bitstream_info`；`pdsflow_publish_release(project, version)`（显式调用才复制 sbit/rtr 到 `hw/soc/release/<ver>/` 并生成 manifest，不自动删除/覆盖历史）。

### 3.3 验收

- **离线 fixtures（先做，不依赖 PDS 运行）**：
  - `report_timing_v0p13.rtr` → 必须识别 `Some Constraints Violated`、Skew `soc_pix→soc_tmds` slow −0.274 / fast −0.198（8 endpoints）。
  - `report_timing_v0p15_clk4.rtr` → `All Constraints Met.`，Setup/Hold/Recovery/Removal/MPW/Skew 全部 failing=0；提取资源：CLMA 11,284/30,075、GPLL 4/10、PPLL 2/10、HSSTLP_PLL 0/4（与实际一致）。
  - `latency`/GUI 重建样本：验证 `pdsflow_audit` 能区分 `header_only`（仅日期时间头变化）与 `content_changed`；旧 v0.13 sbit/新重建 sbit 样本可用于回归（使用本地已有样本，不额外跑 PnR）。
  - 解析异常样本必须给 `parse_warnings` 而不是 PASS/猜测。
- **实际调用**：至少用 `pdsflow_build_start(flow="synthesize")` 或下一次计划内的 PnR 跑一次完整 job 生命周期（start→wait→log→timing/resources→cancel 测试用短任务/模拟），并记录 MCP 安装/重载证据。**不为验收额外跑一次 25 min PnR**，除非与下一次真实构建合并。
- **MCP 接入**：bundle 安装到当前 profile；`pdsflow_*` 工具可在 DSH 调用；修改 server 代码后按既定方式重启 MCP 进程。

---

## 4. 迭代 B（P1）：Skills 修复与低风险 soclink 扩展

### 4.1 Skills（可立即并行，不与迭代 A 改同一文件）

| 动作 | Skill | 内容 |
|---|---|---|
| **重写** | `pds-pg2l200h-build` | 开头只放当前基线：`v0.15-CLK4 All Constraints Met`、最新 sbit SHA/报告/资源/耗时（`pnr` 约 25 min），链接 `CLOCK_TREE_GUIDE.md`/M1 §7/`pdsflow`；删除过时的“vsim 无 license”“skew 仍残差”；v0.2–v0.13 详细历史移入附录或归档；明确“所有 SKILL.md 为合法 UTF-8” |
| **更新** | `soc-project-handoff` | 当前状态：M0a/M0b(Gate E 范围)/M1 完成、v0.15-CLK4 收敛；下一阶段 SGM/rect/伪彩全链路；边界（AXI_RAM/idle SGM/fast SCCB/TMDS 符号级）；指向新 skills/plan |
| **新增** | `verilator-modelsim-waveform` | `wave_gui.sh` 单入口 bash 用法（`--mode e2e|boot`、`--start-ns/--end-ns/--no-build/--keep/--capture-only`），WSL bash 经 Windows interop 调 `vcd2wlf.exe`/`vsim.exe`；默认 e2e 窗口 17.65–17.95 ms；GTKWave 在 WSLg 下空白的现象与规避；FST→VCD 清洗（`$var` 类型归一、去 `UART_BIT_NS` real 值）→ `vcd2wlf` → `vsim -view` 的流程；常用信号（DVP/DMA/display_fetch/disp_out/rgb2tmds）；临时文件清理与默认不改 RTL |
| **新增**（或补入 `soclink-mcp-verification`） | `regression-triage` | 分层回归矩阵：RTL 逻辑改→受影响 P1 + cam_tb 对应 TB；显示路径→`p1_display` + `cam_tb tb_display`；时钟/缓冲/约束→Verilator `boot_check`+`e2e_raw_3pairs`+PDS PnR；纯文档→不跑；记录 `make p1` 约 1065 s、`p1_display` 约 186 s、9 个 iverilog TB、boot 约 20 s、e2e 约 260 s；baseline 文件在 `results_cocotb_p1.txt`/`results_iverilog.txt`/M1 报告；失败先看 results.xml/构建缓存/桩差异 |
| **新增** | `pin-fdc-validator`（脚本+skill） | 低风险纯 Python：检查 `constraints/*.fdc`、`camera_j26_*`、`pango/constraint/*` 与 top 端口：LOC 重复/缺失、VCCIO/电平、28 相机脚、未约束/不存在端口；输出报告，不改 RTL/约束 |
| **不做** | `soc-link-bench-mcp` / `fpga-clock-skew-closure` 副本 | 已有 `soclink-mcp-verification` 与 `fpga-clock-skew-closure`；最多给后者补 PLL 资源剩余表/最新报告链接 |

更新 `skills/README.md`（已由前端 agent 更新，需把“旧技能乱码”一句改为“UTF-8 正常、内容过时”，加入本方案链接）。`AUTOMATION_OPPORTUNITIES.md` 保留为盘点依据。

### 4.2 `soclink` 扩展（只动 runner，单独 writer，避免与 pdsflow 文件重叠）

在现有 `mcp_server.py`/`jobs.py` 上增量；**不重构、不换协议**；每次改完重启 MCP 进程并实际调用验证。

- **P1a 只读**：
  - `link_list_artifacts(job_id)` → 列出 job artifacts（名称/大小/类型）。
  - `link_read_artifact(job_id, name, max_bytes=65536)` → 有大小限制地读文本（拒绝路径穿越；大文件只给头/尾）。
  - `link_validate_scenario(scenario)` → 校验 YAML/images（640×480、RGB565 可用、golden CRC、场景字段）与 build cache 状态，不启动仿真。
- **P1b 看图**：
  - `link_get_frame_image(job_id, pair, side, mode="golden"|"captured"|"diff")` → 生成 PNG 到 job artifacts（文件名带模式/ pair/ side，不覆盖旧证据；返回路径、尺寸、mismatch 统计）；用现有已通过 jobs（如 `20261223-203647-46a5`）验证，**不为工具测试新增仿真**。
  - 可选：`link_get_frame_diff` 若与上面合并则不需要独立工具。
- **P1c 清理**：
  - `link_cleanup_jobs(keep=5, dry_run=true, apply=false)`：默认 dry-run，列出将删 job/释放空间；仅显式 apply 才删除，保留最近 PASS/重要 job（当前 `artifacts/jobs` 约 82 MB 且会增长）。
- **暂不做**：`overrides`、`e2e_full` kind 等 SGM/rect/伪彩集成后再按真实需求设计；不重复建链路 server。

---

## 5. 迭代 C（P1/P2）：`unitreg` — 统一单元回归（先 CLI，MCP 按使用频率）

**位置**：`hw/soc/tools/regressctl.py`（纯标准库），稳定后再包 `unitreg` MCP（同 soclink stdio 风格）。
**原因**：`soclink` 只管链路场景，P1 9 组 cocotb（约 1065 s）与 cam_tb 9 个 iverilog TB 仍靠 shell 手工；需要只跑受影响的小 suite、结构化失败信息。

- 工具/子命令：`list_suites`（扫描 `hw/soc/sim/cocotb/p1_*`、`p0_smoke`、`rtlcheck`、`selftest`、`cam_tb` 列表）；`run(kind="cocotb"|"iverilog", suite="p1"|"p1_display"|"cam_tb"|..., tests?, seed?, timeout_s?, wait?)`；`wait/status/log/cancel/result(job_id)`。
- 结果解析：`results.xml`、`results_cocotb_p1.txt`、iverilog stdout、exit code；返回 tests/checks/failures/wall_s/log 路径；不硬编码 PASS；失败项逐条列出。
- `run_modelsim_bfm(preset="latency"|...)` 仅在明确需要真实 DDR3 IP 时调用（正确源列表/license/工作副本/长日志保留）；默认不跑半小时全套。
- 不重复 `run_link`（交给 soclink）。
- 验收：通过 `regressctl` 跑 `p1_display` 并对照当前 baseline PASS（约 186 s）；解析 `results_cocotb_p1.txt` 的 9 行结果；人为失败样本能返回 fail；记录是否包装 MCP。

---

## 6. 迭代 D（P2+，按真实需求触发）

- **`e2e_full_chain_3pairs`**：等 rect/SGM/伪彩真实集成后再设计；复用 `cocotb/lib/golden.py`/`tmds_ref.py`/D64 baseline；检查 RAW 逐像素、伪彩区域 vs D64 golden、invalid/mask 黑、pair 顺序/坏帧；先定义 golden 与采样点，再扩展 jobs kind；当前 idle SGM stub 下 `e2e_raw` PASS 不代表全链路。
- **波形**：已有 `wave_gui.sh`（单入口 WSL bash）+ `wave.do.tpl` + skill；若后续频繁需要“按 job 输出某时间窗 PNG/VCD”，给 `soclink` 加只读 `link_export_waveform(job_id, start_ns, end_ns)` 比独立 GUI MCP 更合适（可选，不优先）。
- **board / UART MCP**：仅在 P4 上板/用户明确授权后，串口 115200 的 `PING/STATUS/THRESH/START/STOP/ABORT`；优先只读；**不自动 ISP/Flash 擦写/eFuse**。Flash/双片 W25Q128/SCBV 约束见 `remote-upgrade-flash-provisioning`。
- **memlat / Gate E 刷新**：低频；保留 skill/CLI（`tb_p2_ddr3_lat.sv`/`analyze_latency.py`/`make_lat_profile.py`/`compare_latency.py`），不单造 MCP。
- **soc-release-git / 发布规则**：规则稳定后做 skill（本次已总结 release 目录/ignore/提交方式）；不做自动推送工具。

## 7. 分工、写作用域与顺序

| 阶段 | 负责 | 写作用域（避免冲突） | 交付/依赖 |
|---|---|---|---|
| 迭代 A | 前端/pdsflow writer + 审阅者 | `hw/soc/tools/pdsflow/**`（bundle/jobs/fixtures）；不改 soclink/RTL | parser fixtures 通过 + 实际一次受控调用证据；MCP 安装说明 |
| 迭代 B1（可并行） | skills writer | `skills/**`（与前端 agent 已写入的新 skills 不冲突；只改 pds-pg2l200h-build/soc-project-handoff/README + 新 waveform/regression-triage/pin-fdc-validator） | 文档审阅通过；引用最新报告/工具名 |
| 迭代 B2（可并行） | soclink writer | `hw/soc/sim/link/runner/soclink/{jobs,mcp_server}.py`、`harness_bundle`（如需） | 用已有 jobs 验证新工具；重启 MCP 并实际调用；不改 PDS 部分 |
| 迭代 C | 回归 writer | `hw/soc/tools/regressctl.py`（+后续 unitreg bundle） | 依赖 A/B 稳定后；先 CLI 后 MCP |
| 迭代 D | 按需 | 对应模块；不提前改 RTL/约束 | 等 SGM/伪彩集成或上板授权 |

**推荐顺序**：先 A 的 `pdsflow/report.py` + `audit.py` + fixtures（最快拿到可验证的只读价值）→ A 的 jobs/server/bundle 安装 → 并行 B1/B2 → C（按频率决定 CLI/MCP）→ D。**不要先做大而全公共库/board/eFuse/烧录/`e2e_full`。**

## 8. 全局完成标准（Definition of Done）

1. 任一 agent 用 1–2 次 MCP 调用即可：启动/等待受控 PDS 构建 → 得到结构化 timing/resources → 与基线对比 → 得到 `fresh/header_only/content_changed/stale_source/failed` 审计结论；不会把旧位流/仅头时间变化误报为新结果。
2. 能按“改动类型”选最小回归集合并拿到 pass/fail/失败项/日志路径，而不是每次全量或全手工。
3. `soclink` 结果可继续看图/查 artifacts；清理默认 dry-run 不误删证据。
4. Skills 索引与当前工具/报告一致；所有新工具以离线 fixtures + 真实调用验证；解析失败不静默通过。
5. 不引入自动硬件写操作；工具建设不阻塞 RTL/时序/上板验收主线。

## 9. 执行状态（2026-12-24）

- **迭代 A 已交付并安装**：`pdsflow` 0.1.0 MCP（`@local/pdsflow-mcp`，`mcp__pdsflow__pdsflow_*` 15 工具）已安装到 desktop profile；`selftest_offline.py` 69/69 PASS（v0.13/v0.14/v0.15-CLK1..4 报告、资源表、header-only/content-changed 位流样本、audit 状态优先级），`selftest_mcp.py` 13/13 PASS。真实受控调用：`pdsflow_build_start(project=soc_top, flow=synthesize, wait=false)` → job `20261224-120511-d9c3` → `passed`，exit 0，wall 330.0 s，`Process "Synthesize" done.`。
- **注意**：在已有 PnR 产物的 `soc_top` 工程上执行 `-run synthesize` 会使下游 `prj_tasks/pnr_1` 产物被 PDS 视作过期并清理/移入 `bak`（实测 2026-12-24；顶层 `report_timing_v0p15_clk4.rtr`/`soc_top_v0p15_clk4.sbit` 与 release 副本仍在）。下一次 `pnr` 会从 compile 起完整重跑；不要仅凭 `prj_tasks` 目录缺失判断 v0.15 位流丢失。
- **迭代 B 已交付**：`soclink` MCP 升级为 15 工具（新增 `link_list_artifacts`/`link_read_artifact`/`link_validate_scenario`/`link_get_frame_image`/`link_cleanup_jobs`），已重启 MCP 并实测（`e2e_raw_3pairs` 校验 ok、PASS job pair0 left diff `0/307200`、dry-run keep=5 列出 7 个旧 job/约 27.8 MB）。Skills：`pds-pg2l200h-build` 重写、`soc-project-handoff` 更新、新增 `verilator-modelsim-waveform`/`regression-triage`/`pin-fdc-validator` + `pin_fdc_validator.py`（实测 PASS errors=0）、README 与 soclink skill 更新。
- **迭代 C CLI 已交付**：`hw/soc/tools/regressctl.py` + `REGRESSCTL.md`（纯 stdlib CLI，后台队列/事件等待/超时取消；`list-suites`、`run --kind cocotb|iverilog`、`status/wait/log/result/list-jobs/cancel/parse-existing`）。实测 `p1_display` job `20261224-121749-c7dbe0` PASS 158.41 s / 4 testcases / 80 checks；`cam_tb` job `20261224-122050-83e1b5` PASS 9/9 130.06 s；`p1_frame_mgr` PASS 7/7；现有 P1 9/9 与 cam_tb 9/9 基线经 `parse-existing` 解析通过；超时/取消/队列合成测试通过。`unitreg` MCP 包装与 `cam_tb` 单 TB 选择未做（CLI-only 按计划）。
- **未做/待后续**：迭代 D（`e2e_full_chain_3pairs`、可选波形导出、board UART MCP）；`pdsflow_publish_release`（P1 增强）；`unitreg` MCP 包装；真实 PnR 经 `pdsflow_build_start(flow="pnr")` 的完整 job 快照/compare 未在本次额外重跑（已有离线报告/sbit 覆盖解析与审计）。

### 2026-12-25 更新 — M2/M3 全链路与 PnR

- **真实摄像对**：从用户 prototype HDMI 采集照片提取 `assets/real_left_640x480.png`/`real_right_640x480.png`；identity-LUT rect golden + stub/D64 golden 在 `assets/real_pair_golden.json`、`assets/real_pair_d64/`、`tools/real_pair_golden.py`。
- **RTL 修复**：`soc_sgm_bridge.sv` boot-time auto-init 修复 `seq_busy` 含 `~sgm_ready` 的首帧 deadlock；raw_axiram idle stub 仍 init 失败、compute 保持 blocked；`boot_check`/`e2e_raw_3pairs`/`e2e_raw_real_1pair` 回归 PASS。
- **迭代 D（提前完成核心）**：`full_stub` + `full_rtl` profiles；`e2e_full_stub_real_1pair` PASS（624.9s）、`e2e_full_stub_2pairs` PASS（1049.0s）、`e2e_full_rtl_1pair` 真实 D64 数值 PASS（1062.4s，PSEUDO CRC `7844cafb` 对上参考 golden）；报告 `hw/soc/sim/reports/M2_M3_FULL_CHAIN_REPORT.md`。
- **新 PnR/位流**：`pdsflow` job `20261225-161243-f215` passed 1128.71s，`report_timing_v0p16_full.rtr` All Constraints Met、0 violated paths；sbit SHA `0C1FFDF39EFD78CC5F5B3EBD37593C6008F180177BCB44B654EAA5CDC19C8164`，release `hw/soc/release/v0p16_full/`。
- **性能诊断与优化（2026-12-25/26）**：TB 增加 `DDRSTAT`/`DDR_STATS` 流量统计 + runner `result.json.perf.ddr`；诊断结论：**非带宽不足（约223 MB/s ≈5.6% 峰值），为 RTL 单 beat 事务 + 单事务串行 `axi_interconnect` 仲裁/延迟**。按要求未改 `axi_interconnect`，已优化 `soc_rect_engine` LUT/source row 读取→5×8-beat burst、`soc_sgm_in_dma`→每256px左右各8-beat、`soc_pseudo_writer` mask 读取→4KB 安全门控 3-beat burst（边界行回退单 beat）；4KB 核查 12,000 burst 0 violation。full_stub job `20261226-010651-d0c0` PASS、0 incomplete frames、432.58s wall / 174.87ms sim（之前 624.9s/258.13ms、8 incomplete）。报告 `hw/soc/sim/reports/PERF_DDR_BANDWIDTH_DIAGNOSIS.md` §6；full_rtl job `20261226-021256-b427` PASS（0 incomplete，866.2s / 191.52ms，PSEUDO CRC `7844cafb`）；PDS PnR job `20261226-021256-518a` passed（All Constraints Met，0 violated，CLMA 14,886/30,075=50%，wall 1642.62s），已冻结 **v0.17-BURST**（sbit SHA `49153686ae85883e58348dc0a96d6c295c6f07bb3035fdbc3493f5558aee1d0b`，`hw/soc/release/v0p17_burst/`）。`axi_interconnect` 未改。真实 DDR3 并发/pin级 TMDS/实板/QSPI 未做。
