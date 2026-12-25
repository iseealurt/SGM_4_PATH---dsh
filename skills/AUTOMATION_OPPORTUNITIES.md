# 项目开发自动化盘点与可构建的 Skills / MCP

盘点时间：2026-12-24。范围：工作区已有代码、工具、报告、DSH可调用接口、参考手册；没有改RTL、没有烧录/操作实物。以下“建议”与“已存在”明确区分。

## 1. 已经存在、可以直接用

### 1.1 已激活的 MCP：`soclink`（SoC Link Bench）

不是待建设想，是**已在当前DSH会话注册并可用**的项目MCP，位置 [hw/soc/sim/link](E:/FPGA%20OBJ/SGM_4_PATH%20-%20dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link)。本次`link_health`实测：版本0.1.0-m0a，WSL可用，Verilator 5.020；profiles=`raw_axiram (built=True)`；scenarios=`boot_check`、`e2e_raw_3pairs`；最近历史job均PASS。

已有10工具：`link_health/list_profiles/list_scenarios/list_jobs/run/wait/status/result/log/cancel`。stdio入口Windows Python3.9 `-m soclink.mcp_server`，cwd=`sim/link/runner`；配置在`sim/link/harness_bundle/cordis.patch.yml`（`@deepseek-ai/dsh-mcp-client`、`serverName=soclink`、toolCallTimeout1h）。`link_run`是server端长阻塞/返回job_id再`link_wait`，不需要shell sleep。

用途/边界：自动构建带同端口仿真桩的真实`soc_top`链路，快速验证双路DVP→RAW→frame_mgr→HDMI逐像素；已有M1修复了`soc_cam_dma` AW早发卡死互连缺陷。它使用AXI_RAM+可调延迟、idle SGM stub、fast SCCB、TMDS符号级抓取，不代表SGM算法、真实DDR3 PHY并发、pin级串行/上板。详细用法见`skills/soclink-mcp-verification/SKILL.md`、`sim/reports/M1_RAW_E2E_REPORT.md`。

### 1.2 项目Skills

工作区`skills/`已有：handoff、PDS构建、IP Compiler GUI、相机IO、SGM D64、AXI集成；另新增本轮的`pds-gui-rebuild-audit`、`soclink-mcp-verification`、`fpga-clock-skew-closure`、`remote-upgrade-flash-provisioning`。这些是agent操作流程，不替代规格/证据。

### 1.3 已有可包装的脚本资产

- `hw/soc/sim/cocotb/Makefile`：`make p1`、`make p1-dir DIR=...`、`rtlcheck`、`selftest`；9个P1模块回归，结果XML/日志/`results_cocotb_p1.txt`。适合做结构化回归接口。
- `hw/soc/sim/link`：soclink MCP+CLI、场景YAML、Verilator WSL构建、结果JSON、`bench/wave_gui.sh`（WSL bash 单入口）波形查看。
- `hw/soc/tools/gen_*.py`：OV5640表、LUT预装、命令壳源码生成；改生成器后必须重生成RTL并回归。
- `hw/soc/build/soc_top`：PDS工程/历史位流/时序日志，以及`gui_rebuild_20261223/REBUILD_DIAGNOSIS.md`（本轮GUI重建审计方法）。
- `hw/soc/sim/p2_ddr3/modelsim`：真实DDR3 IP ModelSim BFM/latency基线；`mem_equiv`有Gate E范围报告。可做回归包装但不是灵活快速单测首选。
- 规格/迁移/报告均为本地Markdown/PDF，内置read/grep已够，不需要专门的文档RAG MCP。

## 2. 最值得构建的 MCP：`pdsflow`（PDS工程/位流事实接口）

### 痛点（真实发生）
PDS GUI CLI工程初始状态显示Outdated；只Run Generate Bitstream只换头部时间，SHA变化但逻辑未更新；真正Rerun All后要单独Generate；最终还有SCBV警告/OSERDES skew需从报告中提取。人工/GUI操作耗时20分钟，agent容易误把hash/mtime当新鲜证据。

### 建议只读/受控接口（写操作有审计，不含硬件烧录）
| 工具 | 功能 |
|---|---|
| `pdsflow_list_projects()` | 发现`.pds`工程、器件、最后产物/日志 |
| `pdsflow_status(project)` | 最近compile/synth/devmap/place/route/timing/bitstream日志mtime、run状态、锁、当前阶段 |
| `pdsflow_build_start(project, from_stage="compile", to_stage="bitstream")` | 后台启动受控PDS shell流程（明确命令和日志），返回job_id；不能悄悄只生成位流冒充全编译 |
| `pdsflow_wait/status/log/cancel(job_id)` | 与soclink同风格事件驱动等待，有wall timeout |
| `pdsflow_report(project, kind="timing"|"resources"|"errors")` | 返回JSON+摘要：Design Summary、Setup/Hold/Recovery/Removal/MPW/Skew failing endpoints、资源LUT/FF/DRM/APM/PLL、错误/警告 |
| `pdsflow_audit(project, reference_sbit)` | 对比RTL最新mtime/阶段时间线；新旧sbit长度/SHA/diff offsets并标注是否仅ASCII头元数据；检查SCBV/约束警告；输出`fresh|header_only|content_changed|stale_source|failed`证据 |

实现建议：先写独立标准库Python `tools/pds_audit.py`（无第三方依赖）做report parser+bitstream差分+temperature;用已保存v0.13/新重建样本加回归测试，再以与soclink相同stdio/JSON-RPC模式封装。启动长构建用独立子进程/日志，MCP不长时间阻塞。**默认不增加JTAG/SPI/烧录/eFuse工具**；将来硬件操作另行人工授权。

## 3. 第二优先：`unitreg`（P1/ModelSim回归MCP）或先做CLI

`soclink`只管链路场景，不能代替P1模块回归。建议先做`tools/regressctl.py`：
- `list_suites`：扫描cocotb目录/场景；
- `run(kind="cocotb", suite="p1"|"p1_dir", dir=..., seed=...)`：经WSL/bash调用既有Makefile，保留原始日志，返回job_id；
- `result(job_id)`：解析`results.xml`/stdout/退出码，汇总tests/checks/failures/wall；不硬编码PASS；
- `run(kind="modelsim_bfm", preset="latency"...)`：只在明确需要真实DDR3 IP时调用，正确源列表/license/日志，不默认运行半小时全套；
- 可选`run_link`仍交给soclink，避免重复两套链路入口。

适合MCP的理由：agent要反复选择小suite跑、等WSL/结果并读失败项；结构化工具能防shell引号/WSL路径/超时坑。若不常交互，仅CLI+现有soclink已足，不必为每脚本造MCP。

## 4. Skills层面的下一步（优先低风险、直接可执行）

1. **已新增** `pds-gui-rebuild-audit`：Rerun All/单独Generate、payload-vs-header、SCBV、GUI证据。
2. **已新增** `soclink-mcp-verification`：工具、等待方式、scope边界。
3. **已新增** `fpga-clock-skew-closure`：PLL/FDC/OSERDES skew实证，最新v0.15-CLK4全约束通过但须按新PnR复核。
4. **已新增** `remote-upgrade-flash-provisioning`：双片W25Q128 X8配置、32MiB打包、SCBV/黄金应用、单SPI远程升级不能直接用。
5. 可补`regression-triage`：P1/cocotb、cam_tb、soclink、ModelSim分别验证什么，失败先从结果XML/构建缓存/桩差异定位；等`unitreg`落地再写具体工具名。
6. 可补`pin-fdc-validator` skill+脚本：从`constraints/*.csv/.fdc`、top端口列表查28相机脚/VCCIO/LOC重复/未约束；目前多为一次性人工核对，低风险高复用。比MCP更适合作纯脚本skill。

## 5. 不建议优先投入

- 重新造通用shell执行/文件读写MCP：已有内置工具。
- 文档向量数据库/RAG MCP：资料不到几MB，grep/read+明确索引足够。
- IP Compiler全自动MCP：GUI/许可/新父目录陷阱多，生成IP是一次性低频；已有skill+computer-use。
- 自动化烧录/读Flash/串口实物MCP：硬件路径/CS/电压仍待确认，误操作风险高；保持人工确认。
- 独立波形MCP先不急：已有`bench/wave_gui.sh`（WSL bash），若后续调试频繁可让soclink增加“导出某job某窗口波形PNG”只读工具，而不是启动GUI MCP。

## 6. 推荐顺序
1) 已交付4个新skills，团队可立即使用；2) 开发并测试`pds_audit.py`及`pdsflow`只读审计/报告工具；3) 视PDS构建频率加后台启动/等待；4) 再封装P1回归`unitreg`；5) 最后按真实需求扩展soclink scenarios/波形导出。不要把工具构建优先于待验收的RTL/时序/硬件功能工作。
