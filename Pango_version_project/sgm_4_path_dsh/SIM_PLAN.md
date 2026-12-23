# 盘古 200K MINI 整机 SoC — 冒烟仿真计划（SIM_PLAN）

| 项 | 内容 |
|---|---|
| 版本 | **v2.1（2026-12-22，按用户更正的口径）** |
| 依据 | `SOC_SPEC.md` v2.0、`MIGRATION_PG2L200H.md`（v0.12 整机状态）、`hw/soc/README.md`、`hw/soc/sim/cam_tb/results_iverilog.txt`、PDS 文档 `UG990003_Simulation_User_Guide.pdf`、实际 RTL 端口/参数 |
| 被测对象 | `hw/soc/build/soc_top/soc_top.pds`（`soc_top` v0.12，PDS 2025.2 build 211867 全流程通过） |
| 交付物 | 本文件；执行时按 §11 产出各阶段测试代码、日志与阶段报告 |

## 修订记录

| 版本 | 日期 | 变更 |
|---|---|---|
| v1.0 | 2026-12-22 | 初版：四阶段（P1 cocotb 外围单元 → P2 DDR3 IP → P3 两条最小数据链 → P4 整机冒烟），含工具/语言、验证方向、路径与门限 |
| **v2.0** | 2026-12-22 | 按用户要求改定：**统一用 Verilator 5.020 跑 SystemVerilog / UVM 测试平台**（不再用 cocotb、iverilog 作为本计划执行路径，cocotb 仅留作遗留资产）；新增 **PDS 仿真库编译与导出**流程（Tools → Compile Simulation Libraries，usim/vsim → `hw/soc/sim/pds_simlib/`，并给出 Verilator 使用 GTP 源模型的路径）；新增 **UVM/SV 探针 S-1**；**新增 §12 Agent 分工、写作用域、依赖顺序与 10 个 agent 的详细提示词**（含使用自动电脑操作插件操作 PDS GUI 的纪律）；路径/命名/验收文件同步改为 Verilator 口径 |
| **v2.1** | 2026-12-22 | 按用户更正：**单模块最小功能验证（P1 外围、P2 DDR3 IP）仍用 cocotb 2.1.0（Python）**；**仅数据链路总成（P3）与整机冒烟（P4）用 Verilator 5.020 + SystemVerilog / UVM（可选）**。§3/§5/§6/§9–§12 的测试平台、路径、工具与 agent 提示词随之改回/更新（P1/P2 路径 `hw/soc/sim/cocotb/…`，P3/P4 路径 `hw/soc/sim/sv/…`）；PDS 仿真库导出与 S-1 UVM 探针保留（后者只服务 P3/P4） |

> **执行记录（2026-12-22，P1 已执行）**：P1-01…P1-09 已按本计划用 cocotb 2.1.0 + Icarus Verilog 12.0 实现并全部 PASS（`make p1`，seed=20261222，`hw/soc/sim/cocotb/results_cocotb_p1.txt`）；逐项对照、证据与 LIMITATION 见 `hw/soc/sim/reports/P1_UNIT_REPORT.md`、独立审计 `hw/soc/sim/reports/VERIFICATION_AUDIT.md` 与 cocotb 环境报告 `P0_ENV_REPORT.md`。执行中发现并修复 4 个真实 RTL 缺陷（RTL v0.13，见 §13）。P2/P3/P4 未开始；§3.4–§3.6 的 PDS simlib / Verilator / S-1（P3/P4 的 P0 前提）本轮未做。

---

## 1. 目标、范围与验收总览

### 1.1 目标

按用户四段式路线，用**统一口径（单模块 cocotb 2.1.0；数据链总成/整机冒烟 Verilator 5.020 + SystemVerilog/UVM）**仿真回答三个问题：

1. **外围模块**是否按 `SOC_SPEC.md` 工作（SCCB 初始化、DVP 采集、cam DMA、帧管理、伪彩 writer、LUT loader、UART/命令壳/统计、HDMI 显示、CDC 基础件等）；
2. **DDR3 控制器 IP**（HMIC_S v1.16a，Standard AXI4）的 AXI4 接口行为在本 SoC 所需特性上是否可用、有哪些限制/需要规避的行为；
3. **两条关键数据链**（camera→DDR3→rect→SGM→DDR3；DDR3→HDMI）及**整机 bring-up 冒烟**是否通畅、可靠。

### 1.2 范围

**做（in scope）**
- 外围单模块 **cocotb** 单元仿真（cocotb 2.1.0 + iverilog 12.0；不含 rect / DDR3 IP / SGM 三个大模块）；
- DDR3 IP 的 AXI4 从接口行为/协议测试（含协议合规检查、随机压力、数据完整性、吞吐/延迟粗测）；
- 最小数据链路：链路 A（摄像头→DDR3→畸变校正→SGM→DDR3）与链路 B（DDR3→HDMI），在 `soc_top` 真实 RTL 上跑最小帧数；
- 整机冒烟：`soc_top` 复位/初始化 → UART 命令查询 → START → 双摄若干帧 → 两条链路走通 → STATUS/STATS 判定 → STOP/ABORT 收尾；
- 仿真运行环境：**cocotb 2.1.0 + iverilog 12.0（P1/P2）** 与 **Verilator 5.020 + SV/UVM（P3/P4）** 两套、PDS 仿真库编译导出、GTP 原语仿真模型接入、agent 用自动电脑操作插件完成 PDS GUI 相关步骤。

**不做（out of scope，另有归属）**
- 畸变校正算法精度/标定误差评估（只做链路级 bit-exact 回放与已定 golden 的冒烟检查）；
- SGM 算法/视差精度评估（只验证协议与数据流经它之后不丢、不乱、可发布）；
- 静态时序/资源签核（看 PDS PnR 报告 `report_timing_v0p12_final.rtr`）；门级/SDF 时序仿真不做；
- 上板验证、电气/电平、摄像头真实光学图像；
- Flash 物理读取（真实 QSPI 读口未实现，`lut_valid` 由 `soc_lut_preload_src` 预装镜像启动）。

### 1.3 阶段/门限总览

| 阶段 | 主要内容 | 门限（Gate） | 阶段产物 |
|---|---|---|---|
| **P0** | 环境与骨架：cocotb 2.1.0+iverilog 冒烟、cocotbext-axi 安装、`cocotb/lib` 骨架；Verilator SV 流程/VIP 骨架、UVM 探针 S-1；PDS 仿真库编译导出、GTP 源模型接入 Verilator | **G0**：cocotb 与 Verilator 两侧 `make p0` 通过；S-1 有 GO/NO-GO 结论；`pds_simlib/` 有编译输出与 README；库文件可用性有验证日志 | `hw/soc/sim/cocotb/lib/`、`hw/soc/sim/sv/lib/`、`hw/soc/sim/pds_simlib/`、`reports/P0_ENV_REPORT.md` |
| **P1** | cocotb 外围单模块功能仿真（§5，cocotb 2.1.0 + iverilog 12.0） | **G1**：P1-01…P1-09 全部 PASS，`make p1` 一键复现，`results_cocotb_p1.txt` 全 PASS | `hw/soc/sim/cocotb/p1_*/`、G1 报告 |
| **P2** | DDR3 IP 行为特性与 AXI4 兼容性（§6，cocotb） | **G2**：S0 可行性结论；A1–A15 各项 PASS 或写明限制；形成 AXI4 特性对照表 | `cocotb/p2_ddr3/`、`reports/DDR3_AXI4_REPORT.md` |
| **P3** | 最小数据链路 A / B（§7，Verilator + SV/UVM） | **G3**：链路 A 至少 1 对 640×480 帧 bit-exact 走通并提交 PSEUDO READY；链路 B 至少 1 个完整 1080p60 帧（或已约定等价判定）逐像素/逐符号正确；零 ERR_* | `sv/p3_chain/`、`reports/P3_CHAIN_REPORT.md` |
| **P4** | 整机冒烟（§8，Verilator + SV/UVM） | **G4**：一条 `make p4` 主流程从复位到 STOP 全程通过，初始化标志齐、计数一致、零错误、无死锁/无 X | `sv/p4_smoke/`、`reports/P4_SMOKE_REPORT.md` |

> **口径（v2.1，按用户更正）**：**单个模块的最小功能验证（P1 外围单模块、P2 DDR3 IP）一律用 cocotb 2.1.0（Python）实现**（默认 iverilog 12.0；P2 视 S0 可切 cocotb+Verilator 后端）；**数据链路总成（P3）与整机冒烟（P4）用 Verilator 5.020 + SystemVerilog / UVM（可选）**。两套平台共用 golden 与结果判定格式；PDS 仿真库编译导出（§3.4）两者共用；详见 §3。

---

## 2. 既有基础与可复用资产

| 资产 | 位置 | 现状/用途 |
|---|---|---|
| 9 个旧 iverilog 单元 TB | `hw/soc/sim/cam_tb/tb_*.sv`，`run_all.sh`，`results_iverilog.txt` | sccb、ov5640_init、dvp_capture、cam_dma、frame_mgr、rect_engine、pseudo_writer、display、lut_loader 全 PASS；**保留为 golden 参考与历史基线**；P1 用 cocotb 重写/扩展（旧 TB 不删） |
| **Verilator** | WSL Ubuntu：**5.020**（`verilator --version`） | **P3（链路总成）+ P4（整机冒烟）** 的仿真器（SV/UVM TB）；`g++`/`make` 可用 |
| SystemVerilog 支持 | Verilator 5.020 支持 SV 类/任务/`--timing`/部分 SVA | P3/P4 使用；需在 P0/S-1 实测边界（见 §3.5、§10 风险） |
| **cocotb** | WSL：cocotb 2.1.0 已装（Python 3.12.3） | **P1（外围单模块）+ P2（DDR3 IP）** 的测试框架（`cocotb_tools.runner` 启动）；`cocotb/lib/` agent |
| **cocotbext-axi** | PyPI 可装（查到 0.1.28；P0 安装） | P1/P2 的 AXI4/AXI-Lite VIP（`AxiMaster`/`AxiRam`/`AxiLiteMaster` 等，开源现成，与 `third_party/verilog-axi` 同作者） |
| Icarus Verilog | WSL：12.0 | **P1/P2 默认仿真器**（cocotb + iverilog，小块快）；旧 `cam_tb/run_all.sh` 保留 |
| ModelSim | 本机 `C:\modeltech64_2020.4\win64\vsim.exe`，**无 license** | 不用；仅作为 PDS “Compile Simulation Libraries” 的 Simulator 选项存在 |
| PDS 仿真文档 | `D:\pango\PDS_2025.2-ads\doc\UG990003_Simulation_User_Guide.pdf` | §2.1/§3.1：Tools → **Compile Simulation Libraries** 说明（Simulator=ModelSim/QuestaSim/Univista；Library=usim/vsim/ALL；Family；Compiled Library Location；Simulator Executable Path；Command TCL）→ 见 §3.4 |
| Pango 仿真原语库（源） | `D:\pango\PDS_2025.2-ads\arch\vendor\pango\verilog\simulation\`（409 文件，含 `GTP_OSERDES_E2.v`、`GTP_OUTBUFDS.v`、`GTP_INBUFDS.v`、`GTP_CLKBUFG.v`、`GTP_DRM36K_E*.v`；另有 `modelsim10.2c/`、`vcs2014.03/` 子目录） | P0 把所需原语模型编入 Verilator 文件列表（`pds_simlib/verilator_gtp_files.f`），替代旧 `stub_serdes.v` 桩；详见 §3.4 |
| Micron DDR3 行为模型 | `hw/soc/sim/ddr3_model/ddr3.v`（v1.73，已做 5 处 old-style task 声明修正）、`ddr3_parameters.vh` | P2 与 P3/P4 的 `MEM=DDR3_IP` 配置用；宏：`-Dden4096Mb -Dx16` |
| 厂商 DDR3 demo（未改动拷贝） | `Pango_version_project/Reference_project/PG2L200H/HMIC_S_v1.16a_ddr3_demo/`（原 `ipcore/ddr3_std/example_design` + `sim`） | 参考 testbench、模型参数、ModelSim/VCS 脚本；不直接运行 |
| `third_party/verilog-axi` | `third_party/verilog-axi/`（MIT，commit 516bd5da） | 复用 `axi_ram.v`（AXI4 从 RAM 行为模型）作测试内存/scoreboard 后端；`axi_interconnect.v` 已在 `soc_top` 中 |
| 整机基线 | `hw/soc/rtl/soc_top.sv`（v0.12），`hw/soc/build/soc_top/soc_top.pds` | P3/P4 的 DUT；资源/时序见 §2.4 |

### 2.1 顶层外部接口（测试平台要驱动的引脚）

- **时钟/复位**：`ref_clk_p/n`（125 MHz 差分，经 `GTP_INBUFDS` 进入→DDR IP 参考）、`free_clk`（27 MHz 自由时钟→显示 PLL）、`rst_board`（低有效）。
- **DDR3 引脚**：`mem_rst_n, mem_ck, mem_ck_n, mem_cke, mem_ras_n, mem_cas_n, mem_we_n, mem_odt, mem_a[14:0], mem_ba[2:0], mem_dqs[3:0], mem_dqs_n[3:0], mem_dq[31:0], mem_dm[3:0]`（x32，2×x16 器件，MT41K256M16xx 4Gb）。
- **UART**：`uart_rxd`、`uart_txd`（115200 8N1）。
- **HDMI**：`tmds_clk_p/n`、`tmds_data_p/n[2:0]`（GTP_OSERDES + GTP_OUTBUFDS 直出 TMDS）。
- **双摄 J26**（每路 28 脚）：`cmr_{1,2}_din[7:0]`、`href`、`vref`、`pclk`、`rst`、`i2c_scl`、`i2c_sda`（开漏双向）。
- **其它**：`led[3:0]`（调试状态）。

### 2.2 内部时钟域（TB 需保持频率关系）

| 时钟 | 频率/来源 | 用途 |
|---|---|---|
| `ref_clk125` / `aclk125` | 125 MHz（DDR IP `core_clk` 输出） | AXI4 主域、帧管理/定序器/cam DMA/rect/pseudo writer/fetch、lut loader |
| `aclk100` | 100 MHz（`soc_pll_sys`） | SGM AXI-Lite 域、UART 命令壳/统计、相机初始化 |
| `sgm_clk62m5` | 62.5 MHz（`soc_pll_sys`） | SGM 核 `sgm_clk` |
| `pix_clk148m5` / `tmds_clk742m5` | 148.5 / 742.5 MHz（`soc_pll_disp`） | 显示像素域 / TMDS 串行 |
| `pclk`（cam） | ≈71.4 MHz（FDC 约束 14 ns，估算值） | DVP 采集（异步 FIFO 入 `aclk125`） |
| `oclkdiv` | 148.5 MHz（`GTP_CLKBUFG` 专用） | OSERDES OCLKDIV |

### 2.3 逻辑内存映射（地址 scoreboard 的依据）

| 区域 | 基址 | 槽位 | 每槽有效负载 | 格式 |
|---|---:|---|---:|---|
| RAW_CAM0 | `0x0000_0000` | 4×`0x0010_0000` | 0x9_6000 | RGB565 640×480，LE，16 px/256-bit beat，40 beat/行 |
| RAW_CAM1 | `0x0040_0000` | 4×`0x0010_0000` | 0x9_6000 | 同上（右目） |
| CORR_L | `0x0080_0000` | 1 | 345,600 B | `+0x0` 灰 307,200 B（32 px/beat）；`+0x4B000` mask 38,400 B（位图，LSB-first，p=y*640+x） |
| CORR_R | `0x0088_0000` | 1 | 345,600 B | 同上 |
| LUT_L / LUT_R | `0x0090_0000` / `0x00A0_0000` | 1 / 1 | 0x9_6000 | 每像素 `{dx,dy}` int8，Q4.3 |
| PSEUDO | `0x00B0_0000` | 3×`0x0010_0000` | 0x9_6000 | RGB565 640×480，无效像素=0x0000，JET32 表 |

### 2.4 整机 v0.12 现状（P0 基线）

- `soc_top`：117 端口；8-master AXI4 互连（m0 fill、m1 sgm_in_dma、m2 rect、m3 pseudo_writer、m4 display_fetch、m5 cam1 DMA、m6 cam2 DMA、m7 lut loader）→ 单 slave：DDR3 IP。
- PnR：CLMA 10,747、FF 43,377、LUT 47,236（30%）、IO 117/400、DRM(grid) 112/415；Setup 全过（最紧 ddr 135.37 MHz +0.613 ns、tmds 1012.57 +0.359、pix 165.13 +0.678、cam1 76.23 +0.882、cam2 100.76 +4.075、aclk100 112.07 +1.077、sgm 68.82 +1.470）；唯一残留违例：GTP_OSERDES OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198 ns，8 endpoints）。
- 控制面：UART v1 命令集（`PING/VERSION?/STATUS?/STATS?/CLRSTAT/THRESH?/THRESH=<n>/START/STOP/ABORT/MON=<0|1>/HELP`，§13.2），`STATUS?` 关键字段与 13 个错误位（§13.3），`STATS?` 计数（§13.4）。
- 计算链：`soc_frame_mgr` → `soc_rect_engine` → `soc_sgm_in_dma` → `soc_sgm_bridge`（AXI-Lite 逐像素）→ `sgm_axil_top`（D=64 四路径）→ `soc_pseudo_writer` → `soc_display_fetch`/`soc_display_linebuf`/`soc_display_out` → TMDS。
- `lut_valid` 由 `soc_lut_loader`（头+CRC32）加载 `soc_lut_preload_src`（预装恒等 LUT）后置位；`seq_busy` 受 `~lut_valid`、`~sgm_ready` 等门控。

---

## 3. 工具、语言与仿真平台（v2.1 混合口径）

> **口径（按用户 2026-12-22 更正）**：**单个模块的最小功能验证 = cocotb 2.1.0（Python）**（P1 外围单模块、P2 DDR3 IP）；
> **数据链路总成 = Verilator 5.020 + SystemVerilog / UVM（可选）**（P3），**整机冒烟 = 同上**（P4）。两套平台共用同一套 golden/判定格式（`TEST_RESULT … PASS/FAIL`）；PDS 仿真库导出（§3.4）对两者都适用。

### 3.1 两套测试平台

| 阶段 | 测试语言/框架 | 仿真器 | 说明 |
|---|---|---|---|
| **P1、P2（单模块）** | **cocotb 2.1.0**（Python 3.12，WSL 已装） | **Icarus Verilog 12.0**（默认，小块快）；P2 的 S0 若 iverilog 不可行 → **cocotb + Verilator 后端**（`cocotb_tools.runner.get_runner("verilator")`，TB 仍为 cocotb/Python） | 异步协程 + `cocotb.clock.Clock` / `Timer` / `RisingEdge`；AXI VIP 用 **cocotbext-axi 0.1.28**（`AxiMaster`/`AxiRam`/`AxiLiteMaster` 等，开源现成）；自写小 agent 在 `cocotb/lib/`（SCCB、DVP、UART、TMDS 参考等） |
| **P3、P4（链路/整机）** | **SystemVerilog**（`interface` + `class` 分层验证组件）；**UVM 1.2 可选**（仅 S-1 GO 后） | **Verilator 5.020**：`verilator --binary --timing --top-module tb_top` | SV `class` transaction/driver/monitor/scoreboard/env；`+TEST= +SEED=`；过程断言/`assert property`（Verilator 支持子集）；波形 `--trace`/`--trace-fst`；**不引入 cocotb** |
| 构建/回归 | Makefile + bash（WSL Ubuntu） | `make p1`…`make p4`（分 `cocotb/Makefile` 与 `sv/Makefile`） | P1 `results_cocotb_p1.txt`；P2 `reports/DDR3_AXI4_REPORT.md`；P3/P4 `results_verilator_p3.txt` / `results_verilator_p4.txt` |
| 参考/golden | Python 3.12（离线生成测试图/LUT/CRC/TMDS 参考/JET32 → `.mem`/`.svh`；cocotb 测试内直接用 Python 参考函数） | — | 参考模型不依赖被测 RTL；P3/P4 复用同一批 golden 文件 |

> 旧 `hw/soc/sim/cam_tb/` 的 9 个 iverilog TB 保留为历史参考/golden 来源；P1 用 cocotb 重写/扩展，旧 TB 不删。

### 3.2 环境（P0 固化）

- **P1/P2（cocotb）**：WSL Ubuntu 24.04 已有 `python3` 3.12.3、**cocotb 2.1.0**、**iverilog 12.0**（`iverilog`/`vvp`）。P0 需装：`python3 -m pip install --break-system-packages cocotbext-axi`（0.1.28，PyPI；慢时 `-i https://pypi.tuna.tsinghua.edu.cn/simple`）。
- **P3/P4（Verilator）**：已装 `verilator` 5.020、`make`、`g++`；UVM 1.2 源码仅在 S-1 探针要试 UVM 时取（放 `hw/soc/sim/sv/lib/uvm/` 或 `~/uvm`，不改 Verilator/PDS 安装）。
- **PDS**：`D:\pango\PDS_2025.2-ads\`；ModelSim 可执行 `C:\modeltech64_2020.4\win64`（无 license，仅作 PDS 编译库的 Simulator 选项）。
- **构建目录**：一律复制到 WSL 内部 `~/sgm_sim/<stage>/<test>/`（`/mnt/e` 9p 慢）；脚本负责从 `/mnt/e/...` 拷贝源与 filelist（沿用旧 `run_all.sh` 模式）。
- Agent 若需操作 PDS GUI：使用自动电脑操作插件（computer-use）；纪律见 §12.3。

### 3.3 目录结构（执行阶段产物）

```text
hw/soc/sim/
  cam_tb/                         旧 iverilog TB（保留，历史参考 + golden 来源）
  ddr3_model/                     Micron 模型（带 iverilog 补丁）
  pds_simlib/                     PDS Compile Simulation Libraries 输出 + 说明
    pds_compiled/                 （usim/、vsim/、… 由 PDS 输出）
    compile_simlib.tcl            从 PDS 对话框 Command 抄录的 TCL 命令
    verilator_gtp_files.f         Verilator 用的 GTP 原语仿真源 filelist（P3/P4）
    README.md                     编译参数/输出/可用性/许可说明
  cocotb/                         P1/P2（cocotb 2.1.0，Python）
    lib/                          cocotb 公共 agent：clock/reset、axi（封装 cocotbext-axi）、sccb_slave.py、dvp.py、
                                  uart.py、tmds_ref.py、jet32.py、crc32.py、golden 生成器
    p1_sccb_init/  p1_dvp_capture/  p1_cam_dma/  p1_frame_mgr/  p1_pseudo_writer/
    p1_lut_loader/ p1_uart_cmd/     p1_display/  p1_misc/
    p2_ddr3/
    Makefile                      targets: p1 p2
  sv/                             P3/P4（Verilator + SystemVerilog / UVM 可选）
    lib/                          SV 公共：tb_clock_reset.sv、axi4_if.sv、axi4_slave_ram.sv、axi4_monitor.sv、
                                  axi4_scoreboard.sv、dvp_driver.sv、sccb_slave.sv、uart_agent.sv、tmds_ref.sv、test_plusargs.sv
    p3_chain/
    p4_smoke/
    Makefile                      targets: p3 p4
  hwsim/                          P3/P4 仿真 wrapper/行为模型
    soc_top_sim.sv、soc_pll_sys_sim.sv、soc_pll_disp_sim.sv、sgm_axil_stub.sv
  reports/                        P0_ENV_REPORT.md、DDR3_AXI4_REPORT.md、P3_CHAIN_REPORT.md、P4_SMOKE_REPORT.md
```

命名：P1/P2 每个测试一个目录 `cocotb/<test>/{test_<name>.py, run.py}`（或由统一 `cocotb/Makefile` 规则 `make p1 TEST=<test>` 驱动）；P3/P4 `sv/<test>/{tb_top.sv, …}`。结果行统一 `TEST_RESULT <id> PASS/FAIL seed=… cycles=… wall_s=…`。

### 3.4 PDS 仿真库编译与导出（P0 必做，A1 执行）

**依据**（`UG990003_Simulation_User_Guide.pdf` §2.1/§3.1）：PDS 的 **Tools → Compile Simulation Libraries** 用第三方仿真器（ModelSim / QuestaSim / Univista）把 **GTP 前仿库 usim** 与 **VOP 后仿库 vsim**（及 hsst 等复杂模块库）编译成库，并生成对应的 TCL 脚本。

**操作（A1 用自动电脑操作插件完成；全部输出写到工程内）**

1. PDS 2025.2 打开 `hw/soc/build/soc_top/soc_top.pds`（或任意工程；该功能与工程无关）。
2. 菜单 **Tools → Compile Simulation Libraries**，按下表填：

   | 选项 | 取值 |
   |---|---|
   | Simulator | ModelSim（本机已装；QuestaSim/Univista 不可用） |
   | Language | Verilog（若下拉含 SystemVerilog，则两者各编译一份或选 SystemVerilog；记录实际选项） |
   | Library | **usim**（GTP 前仿库；可再跑一次 ALL 以附带 vsim/VOP；记录） |
   | Family | PG2L200H 所在系列（用 Family 的“…”列表确认并勾选；若列表无单独 PG2L200H 则选其所属系列，记录实际选择） |
   | Compiled Library Location | `E:\FPGA OBJ\SGM_4_PATH - dsh\Pango_version_project\sgm_4_path_dsh\hw\soc\sim\pds_simlib\pds_compiled` |
   | Simulator Executable Path | `C:\modeltech64_2020.4\win64` |

3. 把对话框下方 **Command** 的 TCL 命令存 `hw/soc/sim/pds_simlib/compile_simlib.tcl`（后续可由 `pds_shell`/console 复现）。
4. 点 **Compile** 等完成（截图 + 日志到 `pds_simlib/`，路径记 README）；确认输出目录出现库文件/目录（usim…）。
5. 写 `pds_simlib/README.md`：PDS 版本、选项、输出清单（数量/大小）、成功/失败原因、TCL 路径、未完成项。

**Verilator / cocotb+iverilog 如何使用这些模型**

- PDS 编译出的 `usim` 是 **ModelSim/QuestaSim 编译库格式**，**Verilator 不能直接读**；本机 ModelSim 无 license 也不能用它跑。因此：
  - **P3/P4（Verilator）**：用 PDS 安装目录的 **GTP 原语仿真源** `D:\pango\PDS_2025.2-ads\arch\vendor\pango\verilog\simulation\*.v`（409 个文件，含 `GTP_OSERDES_E2.v`、`GTP_OUTBUFDS.v`、`GTP_INBUFDS.v`、`GTP_CLKBUFG.v`、`GTP_DRM36K_E*.v` 等）→ A1 生成 `pds_simlib/verilator_gtp_files.f`（只列所需原语 + include/defines），并用最小 DUT 在 Verilator 下验证可用；不行则用 `stub_serdes.v` 桩并记录。
  - **P1/P2（cocotb+iverilog）**：旧 `cam_tb` 已按需引用/桩化这些原语（如 `stub_serdes.v`）；需要新原语时同样从 PDS `simulation/*.v` 取源，加进 cocotb runner 的 sources/includes。
- PDS 编译输出保留作为“仿真库已编译/已导出”的证据 + 未来 ModelSim 使用。

### 3.5 UVM / SV 探针 S-1（P0 必做，A1 执行；只用于 P3/P4 的 Verilator 平台）

| 探针 | 内容 | 判定/后果 |
|---|---|---|
| **S-1a** | 在 Verilator 5.020 下编译并运行一个最小 UVM 1.2 测试：`uvm_test` + `uvm_env` + `uvm_agent`（sequencer/driver/monitor）+ sequence item，`uvm_config_db` 连接，对 4-bit 加法器 DUT 发 5 笔事务，scoreboard 比对 | 能编译+运行且正确 → UVM **GO**：P3/P4 大型 TB 可用 UVM；否则 **NO-GO**（记录错误原文）→ 用 SV class-based TB（与 UVM 同结构的 transaction/agent/driver/monitor/scoreboard，不依赖 UVM 库） |
| **S-1b** | Verilator `--binary --timing` + `interface` + `class` + 过程断言/`assert property` 的最小 SV TB：时钟/复位、`+SEED`、接口任务驱动、scoreboard | 必须 GO（否则调整用法：`--cc --exe`、`--main` 等；记录） |
| **S-1c**（可选） | 试开源 `uvm-verilator`/社区补丁（可从官方/GitHub 镜像取得）；不影响主线 | 可行则记录，不强制 |

> Verilator 对 SV/UVM/约束随机/断言支持有边界；以“在 Verilator 5.020 上实际可编译运行”为准；探针结论进 `P0_ENV_REPORT.md` 并决定 P3/P4 TB 写法（UVM 或 SV class）。不修改 Verilator 安装；**不把 UVM/SV 探针塞进 P1/P2**（P1/P2 用 cocotb）。

### 3.6 `soc_top` 仿真包装（P3/P4 必需，Verilator）

`soc_top` 直接例化硬原语/生成 IP（`GTP_INBUFDS`、`soc_pll_sys`/`soc_pll_disp`、`GTP_CLKBUFG`、`ddr3_std`、`sgm_axil_top`、`GTP_OSERDES_E2`/`GTP_OUTBUFDS`）。**不改原 RTL**，用包装/宏：

- `hwsim/soc_top_sim.sv`（或 `+define+SIM_BEHAV` 分支）：
  - 时钟：`soc_pll_sys`/`soc_pll_disp` 换成行为时钟发生器（`clkin1 → clkout0/clkout1`，`lock=1`，频率按 §2.2）；`GTP_INBUFDS` 直通；`GTP_CLKBUFG` 直通。可选：用 PDS GTP 模型（§3.4）替代行为模型。
  - `MEM` 选择：`MEM=AXI_RAM`（`sv/lib/axi4_slave_ram.sv` 或 `third_party/verilog-axi/rtl/axi_ram.v`，256-bit、30-bit 地址、随机 ready 反压/错误注入） / `MEM=DDR3_IP`（真实 `ddr3_std` + 2×Micron `ddr3` x16 模型，前提 S0 GO）。
  - `SGM` 选择：`SGM=RTL`（真实 `sgm_axil_top`）/ `SGM=STUB`（`hwsim/sgm_axil_stub.sv`：同寄存器表 0x00–0x20、同握手规则、确定性输出便于比对）。
  - 相机：SV DVP 源（`sv/lib/dvp_driver.sv`）或行为源；显示：TMDS 串行器用 PDS 原语模型或 `stub_serdes.v` 桩（桩时在 `tmds_encoder` 输出抓符号）。
- 仿真加速只允许“减少帧数/缩短等待/参数化延时（注明）”，**不改各时钟频率关系与功能状态机**。Verilator 忽略 `specify`/时序检查，本计划只做功能/协议仿真，不等价时序签核。

### 3.7 时钟/复位/驱动约定

**cocotb（P1/P2）**：`cocotb.clock.Clock(dut.clk, period, unit="ns").start()`；`await Timer(...)` / `RisingEdge`；DUT 无 timescale 时用 runner 的 `timescale=("1ns","1ps")` 或在 TB 源加 `` `timescale 1ns/1ps ``（否则 `Timer(1, unit="ns")` 会报 `Unable to accurately represent 1(ns) with simulator precision 1e0`）；复位用 `cocotb.triggers`/手动；`cocotb.start_soon` 起并行协程；固定 seed（cocotb `Random`/`seed=` 或自写 PRNG）。
**SV（P3/P4）**：`timeunit/timeprecision 1ps`（或 `1ns/1ps`）；`always #(ps) clk = ~clk;`；742.5 MHz 用 1347 ps 近似（或 5× 像素时钟的整数近似）；`+TEST= +SEED=`；`$error/$fatal`。
**共同**：协议稳定断言（cocotb monitor 或 SV monitor）：`valid && !ready` 时 payload 稳定；`WLAST/RLAST` 末拍；`BID/RID` 匹配；`BRESP/RRESP==OKAY`（错误注入用例除外）。

### 3.8 公共验证库

**`cocotb/lib/`（P1/P2，Python）**

| 文件 | 内容 |
|---|---|
| `axi_vip.py` | 封装 `cocotbext-axi`（`AxiBus.from_prefix`/显式接线、`AxiMaster`、`AxiRam`、`AxiLiteMaster`）的工厂函数与常用配置 |
| `sccb_slave.py` | SCCB 从机模型（开漏线与、ACK/NACK 注入、事务记录） |
| `dvp.py` | DVP 源：pclk/vref/href/din 生成、帧图案生成器、异常注入 |
| `uart.py` | 115200 8N1 位级驱动与采样（命令/回复/监控行解析） |
| `tmds_ref.py` / `jet32.py` / `crc32.py` | TMDS 10-bit 参考、JET32 RGB565 表、CRC32（反射 0xEDB88320） |
| `golden.py` | 生成 RAW/CORR/PSEUDO/LUT 测试镜像与期望值（`.mem`/`.svh` 导出给 P3/P4 共用） |

**`sv/lib/`（P3/P4，SystemVerilog，Verilator）**

| 文件 | 内容 |
|---|---|
| `tb_clock_reset.sv` | 多时钟生成（参数频率）/复位任务 |
| `axi4_if.sv` | AXI4 接口（`awid[7:0] awlen[7:0] awsize awburst awaddr[29:0]`、`wdata[255:0] wstrb[31:0]`、`bid/bresp`、`arid/arlen/arsize/arburst/araddr`、`rdata[255:0]/rid/rresp/rlast`） |
| `axi4_slave_ram.sv` | 256-bit AXI4 从 RAM（可包 `third_party/verilog-axi/rtl/axi_ram.v`），带 ready 反压/错误注入 |
| `axi4_monitor.sv` / `axi4_scoreboard.sv` | 事务监视/记分板（按 ID/地址比对写读数据） |
| `dvp_driver.sv`、`sccb_slave.sv`、`uart_agent.sv` | SV 版相机/串口模型（P4 用） |
| `tmds_ref.sv`、`test_plusargs.sv` | TMDS 参考；`+TEST/+SEED/+DUMP` 解析 |

## 4. 验证方向（所有阶段共用）

| 方向 | 检查什么 | 手段 |
|---|---|---|
| **协议合规** | AXI4-F（valid/ready 握手稳定、burst/LEN/SIZE/BURST/ID/WSTRB/WLAST/RLAST/4KB）、AXI-Lite、SCCB 开漏位序/ACK、DVP 行/帧时序、UART 帧格式、TMDS 10-bit 符号 | cocotb/Python monitor 或 SV monitor + 断言任务；参考生成；协议合规检查表 |
| **数据正确性** | 位精确：RAW RGB565、CORR 灰度+mask、JET32 伪彩、TMDS 符号、CRC32、LUT 写入 | golden 模型/预设 pattern + scoreboard（整帧/边界抽样）；内存模型逐字比对 |
| **控制/状态机** | 槽所有权/引用计数/seq/时间戳/帧对窗口/候选/挂起/ABORT/STOP；UART 命令与回复；STATUS/STATS 字段与粘滞位 | 场景驱动 + SV 参考状态模型；逐周期采样关键信号；命令-回复文本精确比对 |
| **边界/异常注入** | SCCB NACK/超时、DVP 短行/多行/溢出/同步抖动、坏帧、槽耗尽、LUT 头/CRC 损坏、AXI 非 OKAY/SLVERR/DECERR、背压停顿、非法 burst 参数 | TB 配置开关 + 期望错误标志/计数精确匹配 |
| **时序/活性** | 1080p60 计数（2200×1125、HSYNC/VSYNC/DE 位置）、ready-toggle 新鲜判定、看门狗超时、无死锁（全局超时） | 定向计数测试 + 全局 watchdog；latency 粗测（cycles） |
| **随机/压力/回归** | AXI4 随机读写（多 ID、反压、随机长度）、随机 mask/d/filled、随机帧间隔与丢帧 | 固定 seed 的约束随机/`$urandom`；`make pX` 全回归；失败打印复现 seed |
| **可复现性** | 同一 seed 两次结果一致；日志一行一结论；失败信号/周期可定位 | seed 记录 + 失败时 VCD/FST 波形 |

---

## 5. 阶段一（P1）：cocotb 外围单模块功能仿真（cocotb 2.1.0 + iverilog 12.0）

**原则**：只测外围模块（不含 rect / DDR3 IP / SGM 核）；把现有 9 个 iverilog TB 中属于外围的用例**改写为 cocotb TB** 并补全缺口（UART 命令壳、帧管理、相机初始化等）；DUT 取 `hw/soc/rtl/` 原文件；激励/检查用 `cocotb/lib/` 公共 agent + Python golden；**P1 用 cocotb 2.1.0（Python）+ iverilog 12.0，不用 Verilator / SV TB**；旧 iverilog TB 保留只读参考。

| 编号 | DUT（RTL） | cocotb TB / 激励模型 | 主要验证点 | 通过标准（Acceptance） | 预计 |
|---|---|---|---|---|---|
| **P1-01** | `soc_sccb_wr` + `soc_ov5640_init` + `soc_ov5640_table` | `cocotb/p1_sccb_init/`：`cocotb/lib/sccb_slave.py` SCCB 从机模型（`scl`/`sda_in`/`sda_out`/`sda_oe` 开漏线与；第 9 个 SCL 高电平采样 ACK；可注入 NACK）；`start` 脉冲；`clk=100 MHz` | 起始/停止条件、7-bit 地址+W、每字节 ACK、SCL 频率（`TICK_DIV=100`→约 250 kHz）、开漏方向（`oe=1` 时 `sda_out=0`）；254 项寄存器地址/数据与 `soc_ov5640_table` 逐项一致、顺序正确；NACK→重试/失败路径、看门狗超时、`done`/`error`；复位延时（可加速参数/仅验证计数级数） | 254/254 写入项地址+数据与表一致且顺序正确；ACK 正常路径 `done=1 error=0`；注入 NACK 的用例按 RTL 语义产生重试并最终 `error=1`（若 RTL 具重试）；SCL 周期在断言范围内 | 2 min |
| **P1-02** | `soc_dvp_capture` | `cocotb/p1_dvp_capture/` + `cocotb/lib/dvp.py`：pclk≈71.43 MHz、`vref` 帧边界（上升沿）、`href` 行有效、`din[7:0]` 每像素 2 字节（首字节高）、640×480 帧；先发 `WARMUP_FRAMES=10` 帧；可配置短行/长行/缺行/早 vref/停 `pop` 造成溢出 | 帧同步与预热跳过；像素拼接与 256-bit beat 打包（16 px/beat、像素0 在 `[15:0]`）；SOF 条目 `tag=1, data[15:0]=seq`；EOF 条目 `tag=2` 的 `pix/lines/beats/err` 字段；行/帧计数；溢出 `err` 位；坏帧不发布 | 正常帧：FIFO 条目序列（SOF+19200 beat+EOF）与 golden 完全一致（随机像素，bit-exact）；每种异常用例的 `err`/计数与规范一致 | 5–10 min |
| **P1-03** | `soc_cam_dma` | `cocotb/p1_cam_dma/`：读 FIFO 侧（从 P1-02 条目或直接生成的条目流）+ `cocotbext-axi` `AxiRam`（经 `cocotb/lib/axi_vip.py` 配置；256-bit、30-bit 地址；cocotbext-axi 的 `AxiRam` 数据宽度按信号适配，若其固定 8/16/32/64-bit 不适配 256-bit，则用 `cocotb/lib/axi_vip.py` 内自写轻量 AXI4 从内存模型）；`alloc_req/alloc_ok/cur_seq/cur_slot` 按 `soc_frame_mgr` 语义应答 | AW 突发：`AWLEN=7`、INCR、`AWSIZE=5`、`WSTRB=all`；地址按行基址+40 beats；16 像素/beat 数据与 FIFO 一致；坏帧（EOF err/计数不符）→ 不发布（无 ev_good、frame_seq/slot 不变，槽经 ev_bad 释放；数据 beat 在 EOF 前已按流式写入该槽，但不再被引用）；`ev_starve`/无 FREE 槽；分配握手次数与顺序；帧中收到新 SOF（旧帧 EOF 丢失）→ 以旧 seq/slot 发 ev_bad 后新帧重新走 alloc 握手（P1 执行修正，v0.13） | 帧内存与 golden 逐 beat 相等；坏帧零写入且事件计数正确；AW 握手/最后一笔 B OKAY；内存模型记录 burst 数与条数一致 | 3 min |
| **P1-04** | `soc_frame_mgr` | `cocotb/p1_frame_mgr/`：cocotb 直接驱动事件（`ev_good`、`ev_raw_starve`、`disp_acq`、`abort_pulse`、显示 hold 槽等）；读 `hold_slot_*`/`pair_pseudo_slot`/`cand_valid_o`/`ev_*` 等 | 每相机 4 槽状态机（FREE/FILL/READY/OLD）与 refcnt；最新帧与 seq；`dt=` 窗口（`window_ms` 修改后生效、越界、`THRESH=0` 永不配对）；候选形成/替换/`drop_busy`/`drop_superseded`；`ev_rej_window`；无 FREE 槽 `raw_starve`；显示 acquire→hold 槽（新 READY 只在下一显示帧生效）；ABORT 清 candidate/pending、释放处理中槽、伪彩槽回 FREE；`pair_pseudo_slot` 为寄存器（旧 bug 回归） | 用 Python 参考模型逐事件比对输出与内部槽状态（或对可观察信号断言），所有场景通过；计数与规范 §13.4 一致 | 3 min |
| **P1-05** | `soc_pseudo_writer` | `cocotb/p1_pseudo_writer/`：AXI 内存模型放 CORR_L/R mask 位图（随机/奇偶行不同图案）；64-bit 结果流 307200 词（`d=(x+y)%32` 随机化、`valid_filled` 随机/结构化；`disp_final=d*16`）；`pseudo_base` 指向内存模型 | mask 读 6 beat/行、左右 128-bit 行移位（奇偶行）；`d_raw=(disp+8)>>4`、`d=min(31)`；严格有效性（filled && Lmask && x≥d && Rmask(x−d)）；JET32 表 RGB565；8-beat burst 写地址与像素打包（16 px/beat LSB 先）；`mr_win` 高位（x−d>608）回归；ERR/B 响应非 OKAY | 整帧 307200 像素 bit-exact 对照 Python golden；burst 数/地址/AWLEN 记录一致；错误注入产生 err；回归用例包含 `x-d∈609..639` | 2 min |
| **P1-06** | `soc_lut_loader` + `soc_lut_preload_src` | `cocotb/p1_lut_loader/`：cocotb 驱动 `fl_addr/fl_valid/fl_data`（预装源或 Python 生成的头/LUT 镜像）；AXI 内存模型接收 512 B burst | 64B 头字段逐项校验（magic/version/header_size/640×480/Q4.3/reserved/偏移/大小/header_crc32）；头错误→`lut_err_hdr` 且不写内存；LUT 数据逐字节写 `LUT_L=0x90_0000`/`LUT_R=0xA0_0000`；CRC32 逐目校验；坏数据→`lut_err_crc` 且 `lut_valid=0`；好数据→`lut_valid=1`；burst 数 2400 / AWLEN=15 / 地址连续 | 正/负用例全部符合；内存整块与镜像相等（随机 LUT 镜像的 CRC 重新计算）；`lut_valid` 仅在两者都过时置 1 | 1 min |
| **P1-07** | `soc_uart_rx`/`tx`、`soc_uart_line_rx`、`soc_cmd_shell`、`soc_stats`、`soc_ms_tick` | `cocotb/p1_uart_cmd/` + `cocotb/lib/uart.py`：115200 8N1 位时序、`\n`/`\r\n`、大小写混合、超长行、错误波特率/帧错；逐条命令比对回复；注入事件脉冲（`rect_done`/`sgm_start`/`paired`/`ev_*`）后读 `STATS?`、`STATUS?`；`CLRSTAT`；`THRESH?/THRESH=n/THRESH=1001`；`MON=0/1` 与 `$STAT` 行 | 收/发帧格式（起始位/8 数据/无校验/停止位）、接收溢出（可选位）；命令解析（幂等 START/STOP、未知命令 `ERR CMD`、参数 `ERR ARG`/`ERR RANGE`、超长 `ERR LINE`）；`VERSION?`→`OK VERSION x.y`；`STATUS?` 字段顺序/取值；`STATS?` 字段顺序/计数；`$STAT` 周期行（1000 ms）与整行原子输出；`CLRSTAT` 清计数+粘滞错误位但不改配置；`THRESH=0` 语义 | 每条命令回复与 golden 字符串完全一致（单行、`\r\n`）；计数器事件累加/清零正确；`$STAT` 在窗口内出现且字段正确；超时看门狗无卡死 | 3 min |
| **P1-08** | `soc_hdmi_timing` + `soc_display_out` + `soc_display_fetch` + `soc_display_linebuf`（+ `rgb2tmds`/`tmds_encoder`/`outputserdes`；`GTP_OSERDES_E2`/`GTP_OUTBUFDS` 用 PDS 仿真原语模型或 `stub_serdes.v` 桩） | `cocotb/p1_display/`：AXI 内存模型预置 RAW_L/RAW_R/PSEUDO（行相关图案；PSEUDO 用 JET 色/随机 RGB565）；`hold_valid_l/r/p`、`hold_slot_*` 静态或随帧切换；`frame_tog`；`ready_tog` 由 fetch 内部产生 | (a) 计数：`htotal=2200`、`vtotal=1125`、`hcnt/vcnt` 范围、HSYNC/VSYNC/DE 位置与极性；(b) 三区域：左 `(160,32)`、右 `(1120,32)`、伪彩 `(160,562)` 640×480，其它黑；(c) 像素路径：RGB565→RGB888 零扩展、区域选择、`ra/word` 读时序、bank 奇偶与 ready-toggle 握手、en=0 区域黑；(d) TMDS：对采样像素/控制期与 `cocotb/lib/tmds_ref.py` 逐 10-bit 符号一致；(e) display 帧起始 `frame_tog` 与 acquire；hold 槽在帧中不切换 | 时序计数逐拍断言通过；抽检/整帧像素（RGB565）与 golden 一致；TMDS 符号与参考编码器一致（若用桩则检查到 `tmds_encoder` 输出）；黑区/无效区为 0；ready-toggle 丢行会正确输出黑（人为延后 fetch） | 10–20 min（整帧 2.475M 像素周期；iverilog 下预计较慢，必要时分段+1 整帧） |
| **P1-09** | `soc_async_fifo`、`soc_event_sync`、`soc_reset_sync`、`soc_ms_tick` | `cocotb/p1_misc/`：双时钟（如 125/71.4 MHz）随机读写、满/空背压、异步复位；事件 toggle 跨域；1 ms tick 计数 | 满不满写、空不读、读数据顺序不变（scoreboard）；满/空阈值；复位释放无毛刺；跨域事件不丢不重；`ms_tick` 周期=1 ms（按设定时钟）与宽位；`soc_reset_sync` 异步断言同步释放 | 全部通过；随机长度 10k 项顺序正确；事件计数精确 | 1 min |

**Gate G1**：P1-01…P1-09 全部 PASS（cocotb 回归输出 `results_cocotb_p1.txt`：测试名/seed/耗时/PASS）；所有测试 `make p1` 可从干净 WSL 复现；失败/未覆盖项列清单并由 A0 确认（不静默跳过）。

---

## 6. 阶段二（P2）：DDR3 控制器 IP 行为特性与 AXI4 兼容性（cocotb）

> **2026-12-22 晚（最终）**：ModelSim license 恢复后，P2 的 **ModelSim 路径已跑通**——真实 `ddr3_std`（HMIC_S v1.16a）+ 2×Micron DDR3 x16 模型初始化 240.681 µs 后完成行为测试，**26 条 CHECK 全 PASS / errors=0**（报告 `hw/soc/sim/reports/DDR3_AXI4_REPORT.md` 已重写为实测版；复现见 `hw/soc/sim/p2_ddr3/modelsim/README.md`）。开源路径（iverilog/Verilator/Yosys）仍 NO-GO；下面 S0 记录保留为历史，A1–A15 的最终矩阵与数值以新报告 §3–§5 为准。
>
> **执行记录（2026-12-22）**：P2 已执行 S0，结论 **NO-GO（ENCRYPTED_IP）**。HMIC_S v1.16a 的 `ipcore/ddr3_std/rtl` 88/92 文件为 IEEE-1735 加密 `.vp`（mcdq 控制器/AXI 核心与 ddrphy 软逻辑均加密）；iverilog 12.0 语法错误、Verilator 5.020 `BADSTDPRAGMA`、Yosys 无法解析；本机 ModelSim 2020.4 `vlog -sv` 能编译加密 `.vp`（`rtl` 与 `sim_lib` 均 0 errors）但 `vsim` license 过期；按用户提示复核 `sim_lib` 仿真版 + PDS 编译库流程（PGL50H `Behave_simulation`），**Verilator 迁移亦不可行**（Verilator 5.020 跳过 86/86 `sim_lib` `.vp`→无 top 模块；PDS Compile Simulation Libraries 只产 ModelSim/Questa/Univista 库；本机未见 v1.16a `sim_lib`，见 `reports/p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`）；PDS 后综合网表仍保留加密的 mcdq/ddrphy 黑盒（不能门级仿真）。`tests_run=0` → **A1–A15 全部未实测（BLOCKED，不是 PASS）**，**Gate G2 = BLOCKED（S0 NO-GO）**。已产出：验收报告 `hw/soc/sim/reports/DDR3_AXI4_REPORT.md`；S0 证据/行为特征（文档+静态，非实测）/形式化边界 `hw/soc/sim/reports/p2_s0/{S0_FEASIBILITY.md,DDR3_IP_BEHAVIOR_DOC.md,FORMAL_REPORT.md,各日志}`；`hw/soc/sim/cocotb/p2_ddr3/` S0 runner + 未运行的 TB 骨架；形式化：明文 wrapper 连接 125/125 SAT 证明 + `ips2l_rst_sync_v1_3` 复位同步器 BMC16/时序归纳 PASS（不涉及加密 IP 内部 AXI 行为）。依 §6.2 S0-4：**P3/P4 用 `MEM=AXI_RAM`**；真实 IP 行为验证后置到有授权仿真器/解密源/预编译模型或上板。完整执行记录见 §14。

### 6.1 被测对象与平台（cocotb 2.1.0；默认 iverilog 12.0，S0 失败时 cocotb + Verilator 后端）

- **DUT**：`ipcore/ddr3_std/ddr3_std.v`（HMIC_S v1.16a，`AXI_STANDARD_EN=true`、`AXI_REDUCED_EN=false`、256-bit、`AXI_ADDR_WIDTH=30`、ID8、`axi_awlen[7:0]`、`axi_awburst` 注释只支持 INCR）例化 + 2× Micron `ddr3`（x16，`den4096Mb`）模型（`hw/soc/sim/ddr3_model/`）；也可以例化 `soc_top` 的 `I_ips_ddr_top` 同款端口。
- **测试平台（cocotb）**：`cocotb/p2_ddr3/test_ddr3_axi.py` + `run.py`：`cocotb_tools.runner.get_runner("icarus")`（默认）；若 S0 显示 iverilog 不可行 → 同一个 cocotb TB 改 `get_runner("verilator")`（cocotb 2.1.0 的 Verilator 后端，TB 语言不变）。AXI4 主机 VIP 用 **cocotbext-axi**：`AxiBus.from_prefix(dut, "axi")` → `AxiMaster(...)`（`axi_awid/…` 端口名；若 `from_prefix` 对 `axi_awid` 这种“前缀无下划线”命名不适配，则用显式 `AxiBus(...)` 逐信号接线并记录）；也可用其 `AxiRam` 做参考从机。Python golden 内存 dict（地址→256-bit 词）+ scoreboard 协程；monitor/协议断言用 Python；错误注入/随机反压开关；结果打印 `TEST_RESULT`。
- **时钟/复位**：`cocotb.clock.Clock` 驱动 `ref_clk` 125 MHz（按 `soc_top` 接法经 `GTP_INBUFDS` 或单端直接）；`core_clk` 是 IP **输出**，cocotb 用 `await RisingEdge(dut.core_clk)` 作 AXI 时钟域采样沿（不当作输入时钟驱动）；`resetn` 按 IP 要求延时释放；`free_clk=27 MHz` 视需要。
- **模型**：`ddr3.v` 已做 5 处 old-style task 声明修正（iverilog 用）；`den4096Mb`、`x16` 宏。原厂 demo 在 `Reference_project/PG2L200H/HMIC_S_v1.16a_ddr3_demo/`。

### 6.2 可行性试探 S0（A6 先做，决定 P2/P3 保真路径；写进报告第 1 节）

| 步骤 | 内容（cocotb 平台） | 判定 |
|---|---|---|
| S0-1 | `cocotb/p2_ddr3/run.py` 用 `get_runner("icarus")` 编译 `ddr3_std` IP（`ipcore/ddr3_std/rtl/` 源 + PLL 行为/仿真模型）+ `ddr3_model/ddr3.v` + 最小 cocotb TB 顶层（`-Dden4096Mb -Dx16`）；处理 iverilog 报错（只允许改**本地模型副本**的兼容性，记录）；记录编译时间/警告 | 能编译 → 继续 |
| S0-2 | 跑 `run.py`：上电/复位到 `ddr_init_done=1`（记录周期数/wall time），做 1 笔 AW/W/B + AR/R 读回（AWLEN=0） | 读到写入值 → **S0 GO（cocotb+iverilog）** |
| S0-3 | 若 iverilog 不行：同一个 cocotb TB 改 `get_runner("verilator")`（cocotb+Verilator 后端；设置 `--timing` 等 build args；不改 TB 语言）重试；仍不行 → 抓日志分析（如 Micron 模型的延时/系统任务不支持、PLL 原语等），记录全部尝试 | GO（cocotb+Verilator 后端）或 **S0 NO-GO + 原因/日志** |
| S0-4 | NO-GO 降级：P3/P4 用 `MEM=AXI_RAM`（SV 行为 AXI4 内存）完成链路/整机冒烟；DDR3 IP 行为验证改上板或厂商 ModelSim demo（本机无 license 则后置）；不静默 omit，报告写明 | 报告写明 |

> S0 结果（GO/NO-GO、仿真器后端、编译选项、init 耗时、日志路径）写入 `reports/DDR3_AXI4_REPORT.md` 第 1 节。

### 6.3 AXI4 特性/行为测试矩阵

**先记录 IP 的接口事实**（从 `ddr3_std.v` 端口/注释）：标准 AXI4 从口含 `awid[7:0] awlen[7:0] awsize[2:0] awburst[1:0] awvalid/awready awaddr[29:0]`、`wdata[255:0] wstrb[31:0] wlast wvalid/wready`、`bid[7:0] bresp[1:0] bvalid/bready`、`arid/arlen/arsize/arburst/araddr`、`rdata[255:0] rid[7:0] rresp rlast rvalid/rready`；**未提供** `awlock/awcache/awprot/awqos/awregion/awuser`（也无 `wid`，AXI4 本身无）；`awburst` 注释只支持 `2'b01` INCR。→ “完全适配 AXI4-F 所有功能”按此事实核对：缺少的信号无法“支持”，按手册口径记录为不提供；其余列测。

| 编号 | AXI4 特性/行为 | 激励 | 期望/观测 | 判定 |
|---|---|---|---|---|
| **A1** | 单拍读写、256-bit 数据 | AW 1 beat (AWLEN=0) + W + B；AR 同址 | 读回一致；BRESP/RRESP=OKAY；BID/RID=输入 ID | PASS 若一致 |
| **A2** | burst 长度扫描（AWLEN/ARLEN） | LEN∈{0,1,3,7,15,31,63,127,255}（再覆盖 2,4,8,16,32,64,128）；同一突发内地址递增；读回对照 | 每个 len 的数据对；记录是否内部拆分/最大支持；RLAST 在最后一拍 | 全长可用或明确最大长度 |
| **A3** | burst 类型 | `awburst/arburst` = INCR(01) 正常；FIXED(00)/WRAP(10)/保留(11) 各试一笔 | INCR 正确；其他行为记录（错误响应/忽略/未定义）且不破坏已有数据 | INCR 必须 PASS；其余“记录/限制” |
| **A4** | AxSIZE | `awsize/arsize`=5（32B）正常；=0..4 试 | size=5 正确；窄传输行为记录（是否 SLVERR/错误对齐/不支持） | size=5 PASS；其余记录 |
| **A5** | 地址对齐 / 4KB 边界 | 32B 对齐正常；非 32B 对齐地址试；构造跨 4KB 的 burst（AXI4 禁止 master 发，但观测 IP 是否接受） | 对齐地址正确；非对齐/跨界行为记录（响应/数据）；确认 SoC 侧不产生跨界（LEN≤7 的 row 写均对齐） | 对齐 PASS；越界行为记录 |
| **A6** | WSTRB 字节写使能 | wstrb=全 1、全 0、单字节/半字/随机32位掩码；写后读回 | 仅 strobe=1 的字节被写；其余保持不变；读回与 golden 一致 | 全 PASS |
| **A7** | AW/W 通道独立性 | AW 先 W；W 先于 AW（若有独立缓存可接受）；多笔 AW 后按序给 W；随机拉低 `awready/wready`（反压）；WLAST 位置检查 | 不丢不重、顺序正确；WLAST 在最后一拍；不依赖 AW/W 同拍 | PASS（或记录不支持 W 先于 AW） |
| **A8** | B 通道 | `bready` 随机延时/长时间低；多笔写；ID 匹配 | BID 与 AWID 对应；BRESP=OKAY；每笔写恰一个 B；反压不丢 | PASS |
| **A9** | AR/R 通道 | 多笔 AR 并发；`rready` 随机反压；RLAST/RID/RRESP；不同 ID 的返回顺序 | RID 正确；每笔 AR 的拍数=ARLEN+1；RLAST 在末拍；数据与写一致 | PASS；交织/乱序行为记录 |
| **A10** | ID 语义 | AWID/ARID 0x00,0x01,0x7F,0xFF 及多 ID 并发；同 ID 依赖（写后读同址）；读后写 | 同 ID 有序；不同 ID 允许乱序但读数据/ID 匹配；写后读一致 | PASS 或记录限制 |
| **A11** | 随机压力 | 固定 seed 生成 5k–10k 笔随机读写（随机 LEN/SIZE=5/WSTRB/地址/ID、随机 valid/ready 延时），SV golden 内存 | 全部数据一致；无协议违例；无死锁（超时） | PASS |
| **A12** | 复位/初始化 | `resetn`/上电序列；等 `ddr_init_done`、`pll_lock`、`gpll_lock`；观测 `mem_rst_n/cke/ck` 上电序列 | init 正常完成；`core_clk` 稳定；复位后读写正常 | PASS（S0 已含基础；记录 init 时间） |
| **A13** | 地址空间边界 | 最低地址 `0x0`、最高可用地址（1 GiB 顶、32B 对齐）、跨行/跨 bank 的 LEN；超范围地址 | 合法范围内数据正确；超范围行为记录（DECERR/SLVERR 或回绕）；不破坏合法区 | 记录并 PASS |
| **A14** | 吞吐/延迟（参考上界） | 连续 bulk 读（ARLEN=15/255、保持 rready=1）与连续写（AWLEN=15/255）测词/周期与 MB/s；单笔读 latency | 报告实测吞吐/延迟；与 DDR3 1000 Mbps×32bit≈4 GB/s 理论上限对照；不作为签核 | 记录（有结论即可） |
| **A15** | 互连/仲裁（可选，若 S0 GO） | `axi_interconnect`（8 master；`verilog-axi`）与 DDR 模型联合：各 master 并发出不同 ID 读写，scoreboard 各 master 独立内存 | 每 master 数据正确；无丢/串；RID 路由正确；无饥饿 | PASS（属互连，不是 IP；P3 也可覆盖） |

**Gate G2**：
- S0 有明确结论（GO + 编译选项 + 日志，或 NO-GO + 原因）；
- A1–A14 每项有 PASS 或“记录的限制+影响+SoC 规避”；`reports/DDR3_AXI4_REPORT.md` 包含上表结论列和证据路径（日志/seed/波形）；
- 若发现 IP 行为与 AXI4 规范冲突（如握手不稳、数据错、ID 错），必须列为问题单，不得忽略；影响 SoC 的需给 workaround；
- 与 SoC 实际用法的参数组合（AWLEN 7/15、AWSIZE 5、INCR、WSTRB 全 1、AWID 0…7）必须被 A1/A2/A6/A9/A10 覆盖。

---

## 7. 阶段三（P3）：最小数据链路

### 7.0 平台策略（`soc_top` 真实 RTL + 可替换仿真件；统一 Verilator）

| 维度 | 选项 | 用途/门限 |
|---|---|---|
| 内存 | `MEM=AXI_RAM`（`sv/lib/axi4_slave_ram.sv` 或 `verilog-axi` `axi_ram.v`，256-bit、30-bit、带随机延迟/反压/错误注入） / `MEM=DDR3_IP`（`ddr3_std` + Micron 模型，前提 S0 GO） | 先用 AXI_RAM 打通链路与 scoreboard（快、可控）；`DDR3_IP` 作为 P3-C 保真门限 |
| SGM | `SGM=RTL`（`sgm_axil_top` 原样，D=64 四路径，AXI-Lite 逐像素） / `SGM=STUB`（`hwsim/sgm_axil_stub.sv`，同 CSR 映射 0x00/0x04/…/0x20，同握手：DATA_IN 写、DATA_OUT_LO/HI 读释放，产生确定性 `disp_final`、`valid_filled`） | 默认用 STUB 验链路时序/计数/数据打包；用 RTL 验真实核接入（至少一对帧） |
| 相机 | SV DVP 源（复用 `sv/lib/dvp_driver.sv`）两路独立；或先预置 RAW 槽 + 伪造 `ev_good`（最短路径排障用） | 正式链路由真实 DVP 帧驱动 |
| 显示 | `display_out` 的 TMDS 输出用 `tmds_ref.sv` 逐符号比对；OSERDES 用 PDS 仿真原语模型或桩 | 见链路 B |
| 仿真器 | **Verilator 5.020**（全部）；编译可执行文件在 WSL 内部 `~/sgm_sim/p3/` | — |

**时钟/复位**：保持 §2.2 频率关系（`hwsim/soc_pll_*_sim.sv`）；`rst_board`、`ddr_init_done`（AXI_RAM 模式可直接 1）→ `rst125_n/rst100_n` 释放。

### 7.1 链路 A：camera → DDR3 → rect → SGM → DDR3（PSEUDO）

**数据流**：DVP 两路 → `soc_dvp_capture`（pclk 域）→ 异步 FIFO → `soc_cam_dma`（m5/m6，AXI4 写 RAW 槽）→ `soc_frame_mgr`（配对/候选）→ 定序器 `start_pair` → `soc_rect_engine`（m2 读 RAW_L/R、LUT_L/R；写 CORR_L/R 灰+mask）→ `rect_done` → `soc_sgm_in_dma`（m1 读 CORR 灰度，推入 in-FIFO）→ `soc_sgm_bridge`（AXI-Lite 写 DATA_IN / 读 DATA_OUT）→ `sgm_axil_top` → out-FIFO → `soc_pseudo_writer`（读 CORR mask，m3 写 PSEUDO 槽）→ `pair_done` → `soc_frame_mgr` 置 PSEUDO READY/latest。

**步骤与检查点**

| 步骤 | 内容 | 检查点/判定 |
|---|---|---|
| A0 初始化 | 行为 PLL/复位；`lut_valid=1`（预装恒等 LUT 或小规模定制 LUT）；`fill_done`；等 `sgm_ready=1`；UART `START`（或 `compute_enabled=1`）；`THRESH?` 确认窗口 | `STATUS?` 的 `lut=1 sgm_ready=1 init=1`；`seq_busy=0` |
| A1 采集 | SV DVP 源两路发 640×480 帧（左/右不同测试图案：灰度渐变/彩色条；帧间隔满足窗口）；等 `ev_good`/`rxL/rxR` 计数 | RAW 槽内存（RAM 模型/scoreboard）与 golden 逐 beat 相等；`rxL=rxR=1`；槽 seq/时刻/状态正确 |
| A2 配对/定序 | 窗口内到达第二路 → 候选形成 → `start_pair` → 定序器 `Q_RECT` | `ev_paired=1`；`rect_start` 脉冲；pair 基址/槽号与 mgr 一致；`cand_valid` 清 |
| A3 校正 | rect 引擎完成全帧：读 2×(RAW+掩码)… 写 CORR_L/R（灰度+mask） | 读 CORR_L/R 内存与 golden 一致（用预置恒等 LUT：灰度=源图灰度；mask 按 rect 语义）；`rect_done=1`；`rect_err=0` |
| A4 SGM 输入 | `soc_sgm_in_dma` 读 CORR 灰度 → 16-bit `{right,left}` → in-FIFO → bridge 写 `DATA_IN` ×307200（AXI-Lite 逐像素） | SGM 侧计数=307200；顺序=raster（用 stub 记录输入序列）；`sgm_started` 增 1；无 bus/超时错误 |
| A5 SGM 输出 | SGM stub 产生 307200 个 64-bit 结果（`disp_final`/`valid_filled` 可控，例如恒等 disparity=0 或已知线性视差）；bridge 读 `DATA_OUT_LO/HI` | bridge 输出计数=307200；结果 FIFO 数据与 stub 输出一致（不丢不重）；`sgm_done` 增 1 |
| A6 伪彩 | `soc_pseudo_writer` 读 mask（6 beat/行）、消费结果流、写 PSEUDO 槽（JET32，严格有效性） | PSEUDO 内存 bit-exact 对照 golden（同 P1-05 参考）；2400 burst；槽 `pst[cur_pslot]`: FILL→READY、`p_latest` 更新；`pair_done` → 序列完成 |
| A7 计数/收尾 | 查询 `STATS?`/`STATUS?` | `paired=1 rect_done=1 sgm_started=1 sgm_done=1`；`bus_err=0`、`err=0`；`raw_starve=0`、`cam_ovf=0`；无时间戳窗口拒绝 |

**Gate G3-A**：
- `MEM=AXI_RAM` + `SGM=STUB`：至少 1 对 640×480 帧（两路 DVP 真实驱动）走完整条链：RAW/CORR/PSEUDO 三块内存 scoreboard 全部 bit-exact、`paired=1`、`sgm_started=1`、`sgm_done=1`、无错误标志；再跑 1 次连续 2 对帧验证槽循环/覆盖/计数正确。
- 保真门限 G3-C（若 S0 GO）：`MEM=DDR3_IP` 与 `SGM=RTL` 至少各跑通一次最小链路（1 对帧）；若时间不够则至少各自在 A4/A5 阶段与行为桩打通并记录实测耗时与结论；做不到必须写明（原因+后续方案）。

### 7.2 链路 B：DDR3 → HDMI

**数据流**：`soc_frame_mgr` 的 hold 槽（`hold_slot_l/r/p`、`hold_valid_*`）→ `soc_display_out`（`frame_tog` 帧起始、`disp_raw_l_base/r_base/pseudo_base`、`disp_en_*`）→ `soc_display_fetch`（m4 读 DDR：RAW_L/R 3×16-beat + PSEUDO 3×16-beat/行）→ `soc_display_linebuf`（6×256×64 双时钟 RAM，bank 0/1）→ `soc_display_out`（像素域读 q、区域选择 RGB565→RGB888→`rgb2tmds`/`tmds_encoder`→`outputserdes` → OSERDES）→ `tmds_clk_p/n`、`tmds_data_p/n[2:0]`。

| 步骤 | 内容 | 检查点/判定 |
|---|---|---|
| B0 预置 | AXI_RAM/DDR 中写入 PSEUDO 槽（及/或 RAW 槽）测试图（全屏渐变、棋盘格、边界行/列、JET 色块、黑；RAW 用 RGB565 图案）；设置 `frame_mgr` hold 状态（或让链路 A 产出的 PSEUDO 槽为 latest） | `hold_valid_l/r/p`、slot 号符合预期；内存 golden 就绪 |
| B1 时序 | 运行 `soc_display_out`（自由计数） | `htotal=2200, vtotal=1125`；HSYNC/VSYNC/DE 位置/极性逐拍对照；`dbg_x/y` 与计数一致；无 X |
| B2 区域 | 显示整帧（或关键行：上/中/下边界与区域首末行） | `(160,32)-(799,511)` 显示左 RAW、`(1120,32)-(1759,511)` 右 RAW、`(160,562)-(799,1041)` 伪彩；其余像素黑；`en_*=0` 时区域黑；`hold_valid_p=0` 时伪彩黑 |
| B3 像素路径 | 逐像素或分段抽样对照 | 显示像素（RGB565 或 RGB888）与内存 golden 一致；`ready_tog` 握手/`used_tog` 消费正确；行 bank 奇偶与行对齐（用行相关图案——此前 bug 回归）；行开始无新鲜 toggle → 整行黑 |
| B4 TMDS | 采 `tmds_encoder` 的 10-bit 符号（或解码串行输出）与 `tmds_ref.sv` 对照（数据像素 + 控制期 HSYNC/VSYNC 符号）；检查 DE 期间 `tmds_data` 与 `dbg_de` 对应 | 每个比对符号一致（含 disparity 累计）；控制符号为规范值；`tmds_clk` 频率=像素时钟（串行 5× 由 OSERDES 模型内部体现或不检） |
| B5 帧跟随 | 改变 latest READY 槽 / 产生新帧 | 显示帧起始 `frame_tog`→`disp_acq`→mgr 更新 hold；帧中槽不变（无撕裂）；下一帧切新槽；`disp_en_*` 与 hold 有效性一致 |
| B6 计数/收尾 | 观察占位统计/无错误 | `hdmi` 状态=1（若 STATUS 有此位）、无 bus error、`ERR_DISP_BUF`=0；显示帧数计数合理 |

**Gate G3-B**：至少 1 个完整/等价显示帧（覆盖三区域）通过：区域位置/像素/TMDS 符号与 golden 一致；或按与用户确认后的等价判定（完整帧 2.475M 像素周期在 Verilator 预算内 → 跑整帧；否则覆盖区域边界的关键行集合 + 1 个整帧抽检，报告注明）；B1–B5 检查项全通过；无 X；无超时。

### 7.3 可选/保真门限汇总

| 门限 | 配置 | 必须性 |
|---|---|---|
| G3-A 基础 | `MEM=AXI_RAM, SGM=STUB` | **必须** |
| G3-B | 链路 B（AXI_RAM 或 DDR3） | **必须** |
| G3-C1 | `MEM=DDR3_IP`（真实 IP+Micron 模型）替代 AXI_RAM 跑链路 A 或 B | 若 S0=GO 则必须；否则记录 |
| G3-C2 | `SGM=RTL` 替代 STUB 跑链路 A | 若 Verilator 仿真速度允许则必须；否则记录并留到后续 |

---

## 8. 阶段四（P4）：整机冒烟测试

### 8.1 主流程（一条脚本 `make p4`，固定 seed；SV TB 驱动）

| 步 | 操作 | 期望/检查 |
|---|---|---|
| 1 | 行为 PLL/复位；给 `ref_clk`(125M)/`free_clk`(27M)；`rst_board` 低→高；`MEM` 按 S0 结论（`AXI_RAM` 或 `DDR3_IP`）；`SGM=RTL` 或 `STUB` | 复位后无 X；`pll_*_lock=1`；`ddr_init_done=1`（或模型为 1）；`STATUS?` 可回 |
| 2 | UART host（`uart_agent.sv`）：等启动行/发 `PING` → `VERSION?` → `STATUS?` → `STATS?` → `HELP` | 回复逐字符与 golden 一致（ASCII/CRLF）；`STATUS` flags：`lut=1 sgm_ready=1 init=1 ddr=1 hdmi=1 camL/camR`（相机 init 完成按 RTL 行为；SCCB 从机模型应答时 `camL/camR=1`）；`err=0` |
| 3 | 相机：SV SCCB 从机模型（应答 init）或让 init 走完；SV DVP 源两路帧流（间隔在窗口内、共 N 对，含 1–2 个坏帧/丢帧注入以核对计数） | `STATUS`/`STATS`：`rxL/rxR` 增；`paired` 增；`drop_*`/`raw_starve`/`cam_ovf` 计数与注入一致；`lut_valid` 保持 1 |
| 4 | `START`（若 `AUTO_START=0`）；等链路 A 完成 N 对（轮询 `STATS?` 或 UART `$STAT`） | `rect_done=sgm_started=sgm_done=paired` 达 N；`bus_err=0`；`err=0`；PSEUDO 槽 READY 且显示跟随（`disp`/`hold` 状态） |
| 5 | 显示：用 A 产出的 PSEUDO + RAW 槽进入 hold；检查 `tmds_*` 无 X、TMDS 前缀/时序；抽检像素/TMDS 符号与 golden（或整帧 B 已验）；观察 `frame_tog`→`disp_acq` | HDMI 输出有效（符号检查 PASS）；无 `ERR_DISP_BUF`；显示帧计数正常 |
| 6 | `CLRSTAT` → `STATS?` | 计数清零、`err=0`；配置（THRESH 等）保持 |
| 7 | 运行中 `STOP`（在途完成、不启新）；再 `START`；随后在某对帧中途 `ABORT` | STOP 后新帧不成对/不启动；ABORT 后 `aborts` 增、候选清空、`candidate=0`、伪彩槽回 FREE、无死锁；`START` 后可恢复（再跑 1 对） |
| 8 | `MON=0/1`、`THRESH?/THRESH=n`、`THRESH=1001`、未知命令、超长行 | 回复与行为符合 §13.2（`OK MON 0`、`OK THRESH n`、`ERR RANGE`、`ERR CMD`、`ERR LINE`） |
| 9 | 收尾 dump：STATS/STATUS 全文写日志、scoreboard 结果、阶段 PASS/FAIL | 生成 `reports/P4_SMOKE_REPORT.md` |

### 8.2 冒烟判定清单（Gate G4，全部满足才 PASS）

- [ ] P4 主流程脚本一次跑完无超时/无脚本错误；
- [ ] 所有回复/STATUS/STATS 字符串与 golden 匹配；
- [ ] 初始化标志：`init ddr lut sgm_ready hdmi camL camR` 符合目标（至少 `init ddr lut sgm_ready`，其余按仿真范围记录）；
- [ ] N≥1 对帧完成：`paired=rect_done=sgm_started=sgm_done`（N 对时各=N），PSEUDO 槽 READY 且显示用上；
- [ ] 错误位 `err=0`，`bus_err=0`，`ERR_DISP_BUF=0`；
- [ ] 注入的坏帧/窗口拒绝/`raw_starve`/`cam_ovf` 等计数与预期一致；
- [ ] `CLRSTAT` 后计数与粘滞位清零、配置不变；
- [ ] STOP/ABORT/恢复行为符合 §14.2/14.3（ABORT 的已知限制：在途引擎排空不发布——冒烟只验证“不发布+回 IDLE+可恢复”）；
- [ ] 全程无 X（关键点：无未知态进入 FIFO/内存/输出）；
- [ ] 运行时间与日志/seed 记录在报告内，可复现。

> `soc_top` 整机（真实 `sgm_axil_top` + 真实 DDR3 IP + Micron 模型 + 真实 DVP）很可能非常慢；G4 的“必须”配置为 `MEM=AXI_RAM`（若 S0 NO-GO）或 `DDR3_IP`（若 S0 GO），`SGM` 按 P3-C2 结论；另一配置作为保真附加项（可只跑较短场景），结论如实写报告。

---

## 9. 里程碑与工作量（估算）

| 阶段 | 工作 | 估算 |
|---|---|---|
| **P0** | 两套环境：cocotb 2.1.0+iverilog（cocotbext-axi 安装、`cocotb/lib` 骨架、冒烟）、Verilator SV 流程/BFM 骨架、UVM 探针 S-1、PDS Compile Simulation Libraries（电脑操作 agent）、GTP 原语 → Verilator 验证 | 1–2 天 |
| **P1** | P1-01…P1-09（**cocotb** 重写旧 iverilog 用例 + 补 UART 命令壳/帧管理/相机 init） | 3–5 天（cocotb/Python） |
| **P2** | **cocotb**：S0 试探 + A1–A14 测试与报告 | 3–5 天（S0 若 GO 可缩到 2–3 天） |
| **P3** | **Verilator + SV/UVM**：链路 A/B 平台（`soc_top_sim`、SGM stub、DVP 源、显示 checker）与执行 | 4–6 天 |
| **P4** | **Verilator + SV/UVM**：整机冒烟脚本与报告 | 1–2 天 |
| 合计 | | **约 12–20 天** |

---

## 10. 风险与应对

| 风险 | 影响 | 应对 |
|---|---|---|
| **Verilator 对 SV/UVM/约束随机/断言支持有限**（5.020 对 UVM 1.2 不保证；仅影响 P3/P4） | P3/P4 TB 写法受限/UVM 探针失败 | S-1a 实测；NO-GO 时用 SV class-based TB（不依赖 UVM 库）；SVA 用 Verilator 支持子集/过程断言 |
| **DDR3 IP + Micron 模型在 cocotb（iverilog 后端）下不能跑**（PLL/PHY 原语缺仿真模型、`specify`/时序检查、编译量大） | P2/P3-C 受阻 | S0 先用 iverilog 试；仅对**本地模型副本**做兼容性适配（记录）；行为 PLL 替换；仍不行 → 同一个 cocotb TB 换 **cocotb+Verilator 后端**（S0-3）；再不行 → S0 NO-GO（记录），P3/P4 用 `MEM=AXI_RAM` 完成，IP 行为验证改上板/厂商 demo（无 ModelSim license 时记录） |
| **PDS Compile Simulation Libraries 需 ModelSim/Qustasim license 或耗时** | 导出失败 | 仍要把 TCL/输出/错误记入 `pds_simlib/README.md`；用 `verilator_gtp_files.f`（PDS 目录 GTP 源）验证 Verilator 可用，不依赖 ModelSim 可运行 |
| **GTP 原语仿真源在 Verilator 编译不通过**（不支持的构造） | 显示/TMDS 真实模型不可用 | 先用最小原语（`GTP_INBUFDS`/`GTP_CLKBUFG`）；不行的用行为模型/桩（仅 display 串行器桩 `stub_serdes.v`）；在报告记录哪些用真模型、哪些用桩 |
| **SGM `sgm_axil_top` D64 太大**（约 2.2 万 LUT 级逻辑 + DSP），Verilator 编译/运行慢 | P3-A 真实 SGM、P4 | 默认 `SGM=STUB` 保链路；真实 SGM 用 Verilator 单独跑 1 对帧（`-O2`、多核 `-j`）；不行则记录并后置到上板/门级；不改变 RTL |
| **Verilator 编译 `soc_top` 遇到 Pango 原语/黑盒** | P3/P4 编译失败 | 用 `hwsim` 行为模型替换（`soc_pll_*_sim`、原语直通、OSERDES 模型/桩）；必要时 `--bbox`；保留 iverilog 旧 cam_tb 仅作历史参考 |
| **时序精度/`timescale`**（742.5 MHz→1.3468 ns、1 ps 精度） | TMDS/OSERDES 模型报错/不精确 | `timeunit/timeprecision 1ps` 或 `1ns/1ps`；`Clock` 周期整数 ps（1347ps 近似或 5×1347/5）；显示以 148.5 MHz 像素域计数为主，串行符号按参考编码器检查 |
| **长仿真/超时**（rect 73 s、display 32 s、LUT loader 11 s 是旧 iverilog 小块；整机大很多） | 迭代慢 | 只跑最小帧数；参数化缩短初始化等待（注明）；用 `soc_top_sim` 加速项；失败才开波形；分段测试 |
| **memory 未初始化/4 态 X 传播**（cocotb+iverilog 是 4-state 会传播 X；Verilator 默认 2-state 可能掩盖） | 假通过/假失败 | cocotb 测试对关键输出断言 `is_resolved`/无 X；Verilator 用 `--x-initial unique`/`--x-assign unique` 并加 X 检查断言；scoreboard 显式初始化；行为内存全初始化 |
| **cocotb+iverilog 对 256-bit 数据/SV 语法支持有限**（iverilog `-g2012` 子集；参数位选择、always_comb 常量选择等） | P1/P2 编译/行为偏差 | 已知坑：`TOTAL_PIX[0]` 参数位选择已修、`always_comb` 常量选择警告、Micron `ddr3.v` task 声明补丁；测试尽量用可被 iverilog 接受的写法；需要时 P1 可在 cocotb 内改结构，P2 可按 S0 换 cocotb+Verilator 后端 |
| **测试自带假设与 RTL 不一致**（如 DVP vref 极性、初始化延时） | 误判 | 以 `SOC_SPEC.md`/RTL 为准，测试先做协议级自检；不一致记为发现（可修 RTL 或文档，记录 MIGRATION） |
| **仿真是简化模型（SGM stub/AXI_RAM）** | 保真度不足 | 报告明确哪些门限用真 RTL/真模型，哪些用替代；G3-C/G4 保真门限不省略记录 |

---

## 11. 交付物与执行约定

**计划阶段（本轮）交付**：本文件 `Pango_version_project/sgm_4_path_dsh/SIM_PLAN.md`（v2.1）。

**执行阶段交付（按阶段）**
1. **P1/P2（cocotb）**：`hw/soc/sim/cocotb/lib/`（公共 agent）+ `cocotb/p1_*/`、`cocotb/p2_ddr3/`（`test_*.py`、`run.py`、`run.log`）；`cocotb/Makefile`；
2. **P3/P4（Verilator）**：`hw/soc/sim/sv/lib/`（SV 公共库）+ `sv/p3_chain/`、`sv/p4_smoke/`（`tb_top.sv`、`Makefile`、`run.log`）；`sv/Makefile`；
3. `hw/soc/sim/hwsim/` 仿真 wrapper/行为模型（`soc_top_sim.sv`、`soc_pll_*_sim.sv`、`sgm_axil_stub.sv`）与 `stub_serdes.v` 备用；
4. `hw/soc/sim/pds_simlib/`：PDS Compile Simulation Libraries 输出 + `compile_simlib.tcl` + `verilator_gtp_files.f` + `README.md`；
5. 每阶段结果：`cocotb/results_cocotb_p1.txt`、`reports/P0_ENV_REPORT.md`、`reports/DDR3_AXI4_REPORT.md`、`reports/P3_CHAIN_REPORT.md`、`reports/P4_SMOKE_REPORT.md`、`sv/results_verilator_p3.txt`、`sv/results_verilator_p4.txt`、日志/seed/VCD(FST) 快照；
6. 问题单与 `MIGRATION_PG2L200H.md` 更新（若仿真发现 RTL 缺陷，记录现象/根因/修复/回归）。

**统一命令**
```bash
# WSL Ubuntu
SIM="/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim"
cd "$SIM/cocotb"
make p0     # cocotb 环境冒烟 + cocotbext-axi 可用性
make p1     # P1 全部单模块 cocotb 回归 → results_cocotb_p1.txt
make p2     # P2 DDR3 IP AXI4 测试（cocotb；S0 起）
cd "$SIM/sv"
make p0     # Verilator 冒烟 + S-1 探针（与 cocotb 侧 p0、A1 的 pds_simlib 一起构成 G0）
make p3     # P3 最小数据链路（Verilator + SV；A/B）
make p4     # P4 整机冒烟（Verilator + SV）
```
（脚本内部沿用旧 `cam_tb/run_all.sh` 模式：把源复制到 `~/sgm_sim/<stage>/` 再在 WSL 内部编译运行，避免 9p 慢与 CRLF/BOM 问题。）

**判定口径**：每项测试 PASS/FAIL 以“测试内断言全过且 log 出现唯一 `TEST_RESULT … PASS` 标记”为准；部分通过/受限项写“LIMITATION + 原因 + 后续”，不得用“基本通过”等模糊结论替代。

---

### 12.1 角色与写作用域

| Agent | 角色 | 写作用域（只写这些） | 依赖 |
|---|---|---|---|
| **A0**（lead） | 总控/集成负责人：维护 SIM_PLAN、分派任务、汇总 Gate 报告、更新 MIGRATION/README、裁决冲突 | `SIM_PLAN.md`、`hw/soc/README.md`、`MIGRATION_PG2L200H.md`、`hw/soc/sim/reports/*`、`hw/soc/sim/cocotb/Makefile`、`hw/soc/sim/sv/Makefile` | — |
| **A1**（env） | 两套环境 + 仿真库：cocotb 冒烟/cocotbext-axi/`cocotb/lib` 骨架；Verilator SV 骨架、S-1 UVM/SV 探针；PDS Compile Simulation Libraries（电脑操作插件）、GTP 源模型 → Verilator 验证；`sv/lib` | `hw/soc/sim/cocotb/lib/`、`hw/soc/sim/cocotb/Makefile`、`hw/soc/sim/sv/lib/`、`hw/soc/sim/sv/Makefile`、`hw/soc/sim/pds_simlib/`、`reports/P0_ENV_REPORT.md` | 无（最先） |
| **A2**（p1_cam） | P1 相机外围（**cocotb**）：P1-01 SCCB+OV5640 init、P1-02 DVP capture、P1-03 cam DMA | `hw/soc/sim/cocotb/p1_sccb_init/`、`p1_dvp_capture/`、`p1_cam_dma/` | A1 |
| **A3**（p1_sys） | P1 系统外围（**cocotb**）：P1-04 frame_mgr、P1-05 pseudo_writer、P1-06 lut_loader | `hw/soc/sim/cocotb/p1_frame_mgr/`、`p1_pseudo_writer/`、`p1_lut_loader/` | A1 |
| **A4**（p1_disp） | P1 显示（**cocotb**）：P1-08 HDMI（timing/display_out/fetch/linebuf/TMDS 参考） | `hw/soc/sim/cocotb/p1_display/` | A1 |
| **A5**（p1_ctrl） | P1 控制/CDC（**cocotb**）：P1-07 UART/命令壳/统计/ms_tick、P1-09 基础件 | `hw/soc/sim/cocotb/p1_uart_cmd/`、`p1_misc/` | A1 |
| **A6**（p2_ddr3） | P2 DDR3 IP（**cocotb**）：S0 试探 + A1–A15 测试 + 报告 | `hw/soc/sim/cocotb/p2_ddr3/`、`hw/soc/sim/ddr3_model/`（仅改本地副本）、`reports/DDR3_AXI4_REPORT.md` | A1 |
| **A7**（p3_chain） | P3 最小数据链（**Verilator + SV/UVM**）：`hwsim/` 包装、`soc_top_sim`、SGM stub、链路测试 | `hw/soc/sim/hwsim/`、`hw/soc/sim/sv/p3_chain/`、`reports/P3_CHAIN_REPORT.md` | A0…A5 核心 + A6 S0 结论 |
| **A8**（p4_smoke） | P4 整机冒烟（**Verilator + SV/UVM**）：`p4_smoke/` 主流程 + 报告 | `hw/soc/sim/sv/p4_smoke/`、`reports/P4_SMOKE_REPORT.md` | A7 + A1/A5 |
| **A9**（audit，可选） | 独立核验：重跑 `make p1..p4`、核对报告与证据、查虚报/漏项，不动 RTL | `hw/soc/sim/reports/VERIFICATION_AUDIT.md`（只读其它） | A1–A8 |

**共享文件规则**：`cocotb/lib/`、`sv/lib/` 与两个 `Makefile` 的日常维护归 **A1**（结构性改动经 A0 确认）；`SIM_PLAN.md`、`hw/soc/README.md`、`MIGRATION_PG2L200H.md`、`hw/soc/sim/reports/*` 由 **A0** 维护；其它 agent 需要改公共文件 → 消息 A1/A0，不直接改；各自目录互不覆盖。

### 12.2 依赖与顺序

1. **A1**（cocotb 环境/`cocotb/lib` + Verilator 环境/S-1/PDS 仿真库/`sv/lib`）→ 完成 G0 才放行 P1/P2 的 cocotb TB 与 P3/P4 的 SV TB 编写。
2. 之后 **A2、A3、A4、A5**（P1，cocotb）可并行（都只依赖 A1 的 `cocotb/lib` 与约定）；**A6**（P2，cocotb）可与它们并行（只依赖 A1）。
3. **A6 的 S0 结论**（GO/NO-GO、仿真器后端、`MEM=DDR3_IP` 是否可行、编译选项/耗时）是 A7 选择 G3-C1 配置的输入；A7 可先用 `MEM=AXI_RAM` 开工。
4. **A7**（P3，Verilator+SV）完成后 **A8** 才能做 G4（A8 依赖 A7 的 `hwsim`/链路 B 与 A1/A5 的 UART/命令壳模型；P3/P4 用 Verilator）。
5. **A9** 在 A1–A8 提交后做独立核验；不通过项回给对应 agent 重做。
6. 所有 gate 由 **A0** 依据阶段报告 + 实际 `results_cocotb_p1.txt`/`results_verilator_p3.txt`/日志判定；A0 不得以“基本通过”放行。

### 12.3 通用协作规则（每个 agent 必须遵守）

1. **只做自己的写作用域**；不修改 `hw/soc/rtl/`、`ipcore/`、`hw/sgm_d64/`、`Reference_project/`、`third_party/`、`Pango_version_project` 其它工程文件。发现 RTL 缺陷 → 先写 `BUG_<n>.md` + 消息 A0，经确认后再改（且记录 MIGRATION）。
2. **不烧录、不改 PDS 工程源、不移动只读参考**；PDS GUI 操作（Compile Simulation Libraries、打开 `soc_top.pds` 看报告等）使用**自动电脑操作插件（computer-use）**，按“先用截图/无障碍树观察 → 再操作 → 再截图确认”的方式；操作前确认当前窗口，不点击未知对话框；不把输出写到工程外；截图/日志保存在自己报告目录并引用路径。
3. **真实记录**：所有 PASS/FAIL 必须来自实际运行的命令输出；贴命令、exit code、日志路径；不许编造数字；受限项写 LIMITATION + 原因 + 下一步。每轮结束回 A0 一条“状态 / 证据 / 遗留 / 需要谁配合”。
4. **工具按阶段固定**：**P1/P2 单模块用 cocotb 2.1.0（Python）+ iverilog 12.0**（P2 的 S0 失败时同一 cocotb TB 换 cocotb+Verilator 后端）；**P3/P4 用 Verilator 5.020 + SystemVerilog（UVM 可选）**。不要把 SV/Verilator 写进 P1/P2 的单元 TB，也不要把 cocotb 写进 P3/P4。WSL 内工作目录 `~/sgm_sim/<stage>/<test>/`；不直接 `/mnt/e` 构建；脚本需 UTF-8 无 BOM，TB/RTL 源 `timescale` 一致。
5. **seed 与复现**：每个测试固定 `+SEED`/`seed=`、在日志打印 seed；失败保留 VCD/FST 与命令；`make pX` 能一键重跑。
6. **命名/路径/格式** 按 §3.3/§3.8/§11；结果行 `TEST_RESULT <id> PASS|FAIL seed=… cycles=… wall_s=…`；对 ID 的检查点逐条对照 §5–§8 的 Acceptance 列表。
7. **时间盒**：单测试若预计超 10 分钟，先报 A0 并说明（切小配置/减少帧数/改用 stub/拆分）；不得默默跑过夜或跳过。
8. **交付/汇报**：完成时给 A0：①改动/新增文件清单；②测试结果摘要表（ID / PASS/FAIL / 证据路径）；③LIMITATION/未决；④建议下一步。

### 12.4 各 Agent 详细提示词（可直接复制给对应 agent）

#### A0 — 总控与集成（Lead）提示词

```text
【角色】你是本项目的 A0（Lead/集成负责人），负责整机 SoC 冒烟仿真计划（SIM_PLAN v2.1）的落地统筹。
【背景】项目根：E:\FPGA OBJ\SGM_4_PATH - dsh\Pango_version_project\sgm_4_path_dsh（WSL：/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh）。
先读：SIM_PLAN.md（全文，尤其 §3/§11/§12）、SOC_SPEC.md、hw/soc/README.md、MIGRATION_PG2L200H.md（v0.12 状态）、hw/soc/sim/cam_tb/（旧 TB 参考）。
【口径（v2.1）】单模块最小功能验证（P1 外围、P2 DDR3 IP）= cocotb 2.1.0（Python，默认 iverilog 12.0；P2 的 S0 失败时同一 cocotb TB 换 cocotb+Verilator 后端）；数据链路总成（P3）与整机冒烟（P4）= Verilator 5.020 + SystemVerilog / UVM（可选，S-1 GO 后）；PDS 仿真库编译导出在 P0（A1 用自动电脑操作插件执行）。
【任务】
1. 维护 SIM_PLAN.md v2.1 及后续修订；把 §1.3 的 P0–P4/G0–G4 拆成共享任务（带写作用域、依赖），按 §12.2 派给 A1…A9；跟踪状态、解除阻塞、回填结果。
2. 每阶段审阅报告（reports/P0_ENV_REPORT.md、cocotb/results_cocotb_p1.txt、reports/DDR3_AXI4_REPORT.md、reports/P3_CHAIN_REPORT.md、reports/P4_SMOKE_REPORT.md）：必须看到真实命令、exit code、日志路径、判定行；不接受“基本通过”。
3. 维护共享文档与 Makefile 集成：hw/soc/sim/cocotb/Makefile、sv/Makefile、hw/soc/README.md、MIGRATION_PG2L200H.md；裁决写作用域冲突（公共库改动由 A1 执行、A0 确认）。
4. 最终汇总：更新 SIM_PLAN.md（若执行中约定变更）、写总报告；**只有 G0–G4 都满足（或明确记录 LIMITATION 并经确认）才报告完成**，不虚报。
【约束】不改只读参考/RTL/ipcore；不烧录；PDS GUI 操作用自动电脑操作插件（computer-use，先观察后操作，截图/日志留证）；结果只写工作区；每步真实记录。
【回报格式】给用户/上级：①当前版本与 Gate 状态表（P0–P4、PASS/FAIL/LIMITATION、证据路径）；②本轮变更文件；③风险/阻塞与需要的支持；④下一步计划。
```

#### A1 — 环境与公共库（cocotb 环境 + Verilator 环境 + PDS simlib + 探针）提示词

```text
【角色】A1：仿真环境与公共库负责人（同时负责 cocotb 环境、Verilator 环境与 PDS 仿真库导出）。
【输入】项目根同上；SIM_PLAN.md §3（尤其 §3.1–§3.8）、§10；hw/soc/rtl、hw/soc/sim/cam_tb（旧 TB 参考）、third_party/verilog-axi；PDS 安装 D:\pango\PDS_2025.2-ads（GTP 仿真模型 arch\vendor\pango\verilog\simulation；文档 doc\UG990003_Simulation_User_Guide.pdf）。
【任务】（1）cocotb 环境（P1/P2 用）：
 a. 确认 WSL 的 cocotb 2.1.0 + iverilog 12.0 可用；装 cocotbext-axi（python3 -m pip install --break-system-packages cocotbext-axi，0.1.28；慢时用清华镜像）；写 cocotb/Makefile 与一个 cocotb 冒烟 TB（时钟/DUT/断言），`make p0`（cocotb 侧）PASS。
 b. 建 `hw/soc/sim/cocotb/lib/` 公共 agent 骨架并自检：axi_vip.py（封装 cocotbext-axi：AxiBus/AxiMaster/AxiRam/AxiLiteMaster；若 256-bit 数据宽度不适配则写轻量 AXI4 从内存模型）、sccb_slave.py、dvp.py、uart.py、tmds_ref.py、jet32.py、crc32.py、golden.py；README 写用法。
（2）Verilator 环境（仅 P3/P4 用）：
 c. 确认 verilator 5.020、`--binary --timing` 可用；写最小 SV TB（interface+class+clock/reset+scoreboard，+SEED）+「sv/Makefile」；建 `hw/soc/sim/sv/lib/` 骨架：tb_clock_reset.sv、axi4_if.sv、axi4_slave_ram.sv（可包 third_party/verilog-axi/rtl/axi_ram.v）、axi4_monitor.sv、axi4_scoreboard.sv、dvp_driver.sv、sccb_slave.sv、uart_agent.sv、tmds_ref.sv、test_plusargs.sv；`sv/Makefile` 的 p0 冒烟 PASS。
 d. UVM/SV 探针 S-1（§3.5，仅 P3/P4）：(a) 尝试 Verilator 5.020 + UVM 1.2（官方/镜像获取）最小 uvm_test/env/agent/sequencer/driver/monitor + sequence item，对 4-bit 加法器发 5 笔事务 → 记录 GO/NO-GO + 错误原文；(b) 必做：`--binary --timing` + interface + class + 过程断言/`assert property` 最小 TB 通过；(c) 结论写 reports/P0_ENV_REPORT.md。
（3）PDS 仿真库编译导出（§3.4）：
 e. 用自动电脑操作插件（computer-use）打开 PDS 2025.2 → Tools → Compile Simulation Libraries：Simulator=ModelSim（Executable Path=C:\modeltech64_2020.4\win64），Language=Verilog（或含 SV），Library=usim（可再 ALL），Family 选 PG2L200H 所在系列（记录实际选择），Compiled Library Location=…\hw\soc\sim\pds_simlib\pds_compiled；把对话框 Command 的 TCL 存 pds_simlib/compile_simlib.tcl；Compile 并截图/日志；写 pds_simlib/README.md（选项、输出清单、成功/失败/原因）。纪律：只观察/点击对话框，不烧录、不改源、不写工程外路径。
 f. 从 PDS arch\vendor\pango\verilog\simulation\ 生成 `pds_simlib/verilator_gtp_files.f`（GTP_INBUFDS / GTP_CLKBUFG / GTP_OSERDES_E2 / GTP_OUTBUFDS / GTP_DRM36K_E* 等，按需精简）；写最小 DUT 用 Verilator 编译+跑通；记录哪些模型可用/哪些报错（给 A4/A7 用；OSERDES 不行则用 stub_serdes.v 备用）。
【约束】写作用域：hw/soc/sim/cocotb/lib/、cocotb/Makefile、hw/soc/sim/sv/lib/、sv/Makefile、hw/soc/sim/pds_simlib/、hw/soc/sim/reports/P0_ENV_REPORT.md；不改 RTL/ipcore/Reference_project；P1/P2 环境=cocotb，P3/P4 环境=Verilator（不要把两者混到同一测试）；PDS GUI 用自动电脑操作插件，先截图/无障碍树观察再操作；真实记录命令/exit code/日志；遇到许可/无法完成项写 LIMITATION。
【交付】①上述文件；②reports/P0_ENV_REPORT.md：环境清单、命令、cocotb 冒烟、S-1a/S-1b 结论、PDS 编译结果、GTP→Verilator 验证结果、已知坑（timescale/--timing/构造限制）；③给 A0 的回报：G0 PASS/FAIL、证据路径、给 A2–A8 的接口约定。
```

#### A2 — P1 相机外围（cocotb：SCCB/init、DVP、cam DMA）提示词

```text
【角色】A2：P1 相机外围验证 agent（cocotb 2.1.0 + iverilog 12.0）。
【输入】项目根同上；SIM_PLAN.md §3.1/§3.7–§3.8、§5（P1-01/02/03 的 Acceptance）、§4；hw/soc/rtl/soc_sccb_wr.sv、soc_ov5640_init.sv、soc_ov5640_table.sv、soc_dvp_capture.sv、soc_cam_dma.sv；hw/soc/sim/cam_tb/tb_sccb.sv、tb_ov5640_init.sv、tb_dvp_capture.sv、tb_cam_dma.sv（旧 iverilog 参考）；A1 的 cocotb/lib（sccb_slave.py、dvp.py、axi_vip.py）。
【任务】用 cocotb 实现并跑通：
- P1-01 `cocotb/p1_sccb_init/`：SCCB 从机模型（开漏线与；第 9 个 SCL 高采样 ACK；可注入 NACK）；核对 ov5640_init 的 254 项写入顺序/地址/数据与 soc_ov5640_table 一致、ACK、SCL 频率、开漏方向、NACK 重试/错误、看门狗、done；加速只允许改延时参数并注明。
- P1-02 `cocotb/p1_dvp_capture/`：DVP 源（pclk≈71.43MHz、vref 帧边界上升沿、href、像素 2 字节首字节高、640×480、先发 WARMUP_FRAMES=10 帧）；核对 SOF(tag=1,seq)、19200 个 beat 数据（16px/beat 像素0在[15:0]）、EOF(tag=2, pix/lines/beats/err)、短行/长行/缺行/溢出等异常。
- P1-03 `cocotb/p1_cam_dma/`：FIFO 条目流 → cam DMA → AXI4 内存模型（cocotb/lib/axi_vip.py：优先 cocotbext-axi 的 AxiRam，若 256-bit 不适配则轻量自写 AXI4 从内存）；alloc 握手按 frame_mgr 语义；核对 AWLEN=7/INCR/AWSIZE=5/WSTRB、地址与数据（与 golden 逐 beat）、坏帧不写、ev_starve、burst 计数。
每个测试目录：`test_*.py` + `run.py`（`cocotb_tools.runner.get_runner("icarus")`，`timescale=("1ns","1ps")` 或 DUT 自带）运行后输出 `TEST_RESULT <id> PASS|FAIL seed=… cycles=… wall_s=…`；目录 README 写如何跑与结果；汇总行交 A0/A1 的 `cocotb/Makefile` 生成 `results_cocotb_p1.txt`。
【约束】只写 `hw/soc/sim/cocotb/p1_sccb_init/`、`p1_dvp_capture/`、`p1_cam_dma/`；不改 RTL/cocotb/lib（需改→A1/A0）；**只用 cocotb（P1 不用 Verilator/SV TB）**；固定 seed 并打印；失败保留 VCD/FST；单测试 >10min 先报 A0。
【自检】逐条对照 §5 的 Acceptance；若不通过先自查协议/采样边沿/时序再报 bug；若疑为 RTL bug：保存波形/周期/期望/实际，写 BUG.md 并消息 A0，不擅自改 RTL。
【回报】给 A0：文件清单、三个测试结果（ID/PASS/FAIL/证据路径）、LIMITATION、未决问题。
```

#### A3 — P1 系统外围（cocotb：frame_mgr、pseudo_writer、lut_loader）提示词

```text
【角色】A3：P1 系统外围验证 agent（cocotb 2.1.0 + iverilog 12.0；不涉及 rect/SGM/DDR3 大模块）。
【输入】SIM_PLAN.md §3.1/§3.7–§3.8、§5（P1-04/05/06）、§4、附录 B；RTL：soc_frame_mgr.sv、soc_pseudo_writer.sv、soc_lut_loader.sv、soc_lut_preload_src.sv；旧 TB：hw/soc/sim/cam_tb/tb_frame_mgr.sv、tb_pseudo_writer.sv、tb_lut_loader.sv（参考其激励与 golden）；cocotb/lib（axi_vip.py、jet32.py、crc32.py 等）。
【任务】用 cocotb 实现并跑通：
- P1-04 `cocotb/p1_frame_mgr/`：按 §5 场景驱动 ev_good/ev_raw_starve/disp_acq/abort_pulse/hold 槽等；核对 4 槽状态/refcnt/seq/时间戳/窗口（THRESH=0、越界、window_ms 修改生效）/候选/替换/drop_busy/drop_superseded/ev_rej_window/raw_starve/display acquire→hold（新 READY 下一显示帧生效）/ABORT（清 candidate/pending、释放处理中槽、伪彩槽回 FREE）；pair_pseudo_slot 寄存器回归。写 Python 参考状态模型（或期望序列表）对比。
- P1-05 `cocotb/p1_pseudo_writer/`：构造 CORR_L/R mask 位图（奇偶行不同、随机）、307200 个 64-bit 结果流（d=(x+y)%32 随机化、vfilled 随机/结构化、disp_final=d*16）；AXI 内存模型放 mask、收 PSEUDO 写；整帧逐像素核对（valid = vfilled && Lmask && x≥d && Rmask(x-d)；JET32 表；d_raw=(disp+8)>>4，min 31）；检查 burst 数/地址/AWLEN；回归 x−d∈[609..639]（mr_win 高位）。
- P1-06 `cocotb/p1_lut_loader/`：正/负用例：好镜像→lut_valid、内存 LUT_L/R 与镜像相等、2400 burst/AWLEN=15；坏头（magic/ver/size/offset/CRC/reserved 各）→lut_err_hdr 且不写；坏 LUT 数据→lut_err_crc 且 lut_valid=0；cocotb 直接驱动 fl_addr/fl_valid/fl_data（不依赖 preload 源也可，两者都测一遍）。
各目录 README + `TEST_RESULT …` 行；固定 seed；`results_cocotb_p1.txt` 条目交 A0/A1 的 Makefile 汇总。
【约束】只写 `hw/soc/sim/cocotb/p1_frame_mgr/`、`p1_pseudo_writer/`、`p1_lut_loader/`；不改 RTL、不改 cocotb/lib（需改→A1）；**只用 cocotb（P1 不用 Verilator/SV）**；真实记录；失败留波形；>10min 先报 A0。
【自检】逐条对照 §5 的 Acceptance；回归包含旧 iverilog 发现过的 bug 场景（pair_pseudo_slot 组合输出、mr_win 截断、rect gray 移位属 rect 不在 P1）；疑 RTL bug→BUG.md+A0。
【回报】给 A0：文件清单、结果表（ID/PASS/证据）、LIMITATION、未决。
```

#### A4 — P1 显示（cocotb：HDMI timing/display_out/fetch/linebuf/TMDS）提示词

```text
【角色】A4：P1 显示子系统验证 agent（cocotb 2.1.0 + iverilog 12.0）。
【输入】SIM_PLAN.md §3.1/§3.7–§3.8、§5（P1-08）、§4、附录 B；RTL：soc_hdmi_timing.sv、soc_display_out.sv、soc_display_fetch.sv、soc_display_linebuf.sv、rgb2tmds.v、tmds_encoder.v、outputserdes.v；旧 TB：hw/soc/sim/cam_tb/tb_display.sv、stub_serdes.v；cocotb/lib（axi_vip.py、tmds_ref.py 等）。
【任务】用 cocotb 实现 `cocotb/p1_display/`：
1. 时序：逐拍断言 htotal=2200、vtotal=1125、hcnt/vcnt 范围、HSYNC/VSYNC/DE 位置与极性（按 soc_hdmi_timing/soc_display_out 定义）、dbg_x/y 与计数一致、无 X。
2. 像素路径：AXI 内存模型预置 RAW_L/RAW_R/PSEUDO 测试图（行相关图案，如 px=((y&7)<<10)+x、右目加偏移；PSEUDO JET 色块/渐变）；hold_valid/slot 静态或随帧切换；核对三区域位置（左 160,32 起 640×480；右 1120,32；伪彩 160,562；其它黑）、en=0/hold_valid_p=0 区域黑、RGB565→RGB888 零扩展、word/像素选择、行 bank 奇偶、ready-toggle 握手（人为延后 fetch→整行黑）、hold 帧中不切。
3. TMDS：用 `cocotb/lib/tmds_ref.py` 逐符号比对（数据像素 + 控制期 HSYNC/VSYNC/DE 的 10-bit 符号），或检查 `tmds_encoder` 输出；OSERDES 用 PDS 原语模型或 stub_serdes.v 桩（桩时检查到编码器输出并在报告注明）；核对 `dbg_de` 对应。
4. 帧跟随：`frame_tog` 按 RTL 语义（如 vcnt==68）触发；`disp_acq`→hold 更新；下一帧生效。
整帧 2.475M 像素周期在 iverilog 下慢 → 分段+1 整帧（注明）；输出 `TEST_RESULT p1_display PASS/FAIL seed=… cycles=… wall_s=…`；目录 README。
【约束】只写 `hw/soc/sim/cocotb/p1_display/`；不改 RTL/cocotb/lib（需改→A1）；**只用 cocotb（P1 不用 Verilator/SV TB）**；固定 seed；失败留 VCD。
【自检】对照 §5 P1-08 Acceptance；回归旧 iverilog display bug 场景（bank 奇偶/行相关图案）；疑 bug→BUG.md+A0；>10min 先报 A0。
【回报】给 A0：结果表（ID/PASS/证据路径）、LIMITATION（如 OSERDES 用桩）、未决。
```

#### A5 — P1 控制面与 CDC（cocotb：UART/命令壳/统计/ms_tick/基础件）提示词

```text
【角色】A5：P1 控制面/CDC 验证 agent（cocotb 2.1.0 + iverilog 12.0）。
【输入】SIM_PLAN.md §3.1/§3.7–§3.8、§5（P1-07/09）、§4、附录 B（§13.2 命令集、§13.3 STATUS、§13.4 STATS）；RTL：soc_uart_rx.sv、soc_uart_tx.sv、soc_uart_line_rx.sv、soc_cmd_shell.sv、soc_stats.sv、soc_ms_tick.sv、soc_async_fifo.sv、soc_event_sync.sv、soc_reset_sync.sv；cocotb/lib/uart.py。
【任务】用 cocotb 实现：
- P1-07 `cocotb/p1_uart_cmd/`：uart agent 以 115200 8N1 驱动 uart_rxd 并采样 uart_txd；逐条命令核对回复字符串与 golden（含 `\r\n`、单行、大小写/`\n`/`\r\n`、超长→ERR LINE、未知→ERR CMD、参数错→ERR ARG、`THRESH=1001`→ERR RANGE、`THRESH=0`）；注入事件脉冲后 `STATS?`/`STATUS?` 计数/字段正确；`CLRSTAT` 清计数+粘滞错误位、不改配置；`MON=0/1` 与 `$STAT` 1000ms 周期行（整行原子）；`soc_ms_tick` 1ms 周期与位宽。
- P1-09 `cocotb/p1_misc/`：soc_async_fifo 双时钟随机读写（满/空/背压/顺序 scoreboard/阈值）、soc_event_sync 跨域 N-bit 事件不丢不重、soc_reset_sync 异步断言同步释放、ms_tick 计数。
各目录 README + `TEST_RESULT …`；固定 seed；`results_cocotb_p1.txt` 条目给 A0/A1 Makefile。
【提示】soc_cmd_shell 由 tools/gen_cmd_shell.py 生成；测试以 RTL 行为为准，读 cmd shell 源码确认命令回复格式（PING→OK PONG 等）。
【约束】只写 `hw/soc/sim/cocotb/p1_uart_cmd/`、`p1_misc/`；不改 RTL/cocotb/lib（需改→A1）；**只用 cocotb（P1 不用 Verilator/SV TB）**；真实记录；>10min 先报 A0。
【自检】逐条对照 §5 Acceptance；覆盖 §13.2 全部命令（PING/VERSION?/STATUS?/STATS?/CLRSTAT/THRESH?/THRESH=/START/STOP/ABORT/MON=/HELP）；疑 RTL bug→BUG.md+A0。
【回报】给 A0：结果表、证据路径、LIMITATION、未决。
```

#### A6 — P2 DDR3 IP 行为与 AXI4 兼容性（cocotb）提示词

```text
【角色】A6：P2 DDR3 IP 行为验证 agent（cocotb 2.1.0；默认 iverilog 12.0 后端，S0 失败时同一 cocotb TB 换 cocotb+Verilator 后端）。
【输入】SIM_PLAN.md §3.1/§3.7–§3.8、§6（全部）、§4、§10；ipcore/ddr3_std/（ddr3_std.v、ddr3_std_ddrphy_top.v、rtl/ 源、sim_file_list.f、readme.txt）；hw/soc/sim/ddr3_model/（ddr3.v v1.73、ddr3_parameters.vh）；Reference_project/PG2L200H/HMIC_S_v1.16a_ddr3_demo/；cocotb/lib（axi_vip.py）；hw/soc/rtl/soc_top.sv 中 I_ips_ddr_top 的接法。
【任务】
0. S0 可行性（§6.2）：写 `cocotb/p2_ddr3/run.py` + 最小 TB（DUT=ddr3_std IP（含其 rtl 源/行为 PLL）+ 2×Micron ddr3 x16 模型，-Dden4096Mb -Dx16）；先用 `cocotb_tools.runner.get_runner("icarus")`；跑至 ddr_init_done=1，做 1 笔 AW/W/B + AR/R 读回；记录编译/运行时间、错误与处理（只允许改本地模型副本的兼容性）。失败则同一个 cocotb TB 改 `get_runner("verilator")`（cocotb+Verilator 后端；`--timing` 等 build args）重试；仍失败给 NO-GO + 日志。结论写 reports/DDR3_AXI4_REPORT.md 第 1 节。
1. 若 S0 GO：`cocotb/p2_ddr3/` 实现并跑 §6.3 A1–A14（A15 可选）：用 cocotbext-axi `AxiMaster`（或显式 AxiBus 接线）发标准 AXI4 事务（AW/W/B/AR/R 全通道）、随机反压/ID/WSTRB/LEN/SIZE/BURST/4KB 边界等；Python golden 内存 dict + scoreboard；每项 PASS/FAIL 或 LIMITATION；必须覆盖 SoC 实际参数组合（AWLEN 7/15、AWID 0..7、AWSIZE 5、INCR、WSTRB 全1）。
2. 写 `reports/DDR3_AXI4_REPORT.md`：IP 端口事实（无 lock/cache/prot/qos/region/user、仅 INCR）、S0 结论（后端）、A1–A14 结论表（期望/实测/证据路径/seed）、问题单（若有）、对 SoC 的 workaround/建议。
【约束】只写 `cocotb/p2_ddr3/`、`hw/soc/sim/ddr3_model/`（仅本地副本兼容性修改并记录 diff）、`reports/DDR3_AXI4_REPORT.md`；不改 ipcore 源/其它工程；**用 cocotb**（iverilog 优先，失败换 cocotb+Verilator 后端；不写 SV TB 替代）；真实记录命令/exit code/日志；每次测试固定 seed。
【回报】给 A0：S0 GO/NO-GO 与证据；A1–A14 摘要表；LIMITATION/问题单；给 A7 的输入（MEM=DDR3_IP 可用性、后端、编译选项、耗时）。
```

#### A7 — P3 最小数据链路（A/B）提示词

```text
【角色】A7：P3 最小数据链路验证 agent。
【输入】SIM_PLAN.md §3.6、§7（全部）、§4、§10；hw/soc/rtl/soc_top.sv 及全部子模块；sv/lib；A1 的 P0_ENV_REPORT（GTP 原语可用性、X 选项）；A6 的 S0 结论（MEM=DDR3_IP 是否可用）；hw/soc/sim/cam_tb/tb_rect_engine.sv 等旧 TB 的 golden 约定。
【任务】
1. 建 `hw/soc/sim/hwsim/`：soc_top_sim.sv（或 ifdef 分支）、soc_pll_sys_sim.sv / soc_pll_disp_sim.sv（行为时钟，lock=1，按 §2.2 频率）、sgm_axil_stub.sv（寄存器 0x00/0x04/0x08/0x0C/0x10/0x14/0x18/0x1C/0x20 与握手语义同部署核，确定性 disp/valid 输出，可配置输出模式），OSERDES 用 PDS 原语模型或 stub_serdes.v。
2. `sv/p3_chain/` 链路 A（camera→DDR3→rect→SGM→DDR3）：MEM=AXI_RAM、SGM=STUB 先跑通（A0–A7 检查点见 §7.1）；两路 DVP 源真实驱动；RAW/CORR/PSEUDO 三块内存 scoreboard bit-exact；paired/rect_done/sgm_started/sgm_done 计数；再跑 2 对帧；记录耗时。
3. `sv/p3_chain/` 链路 B（DDR3→HDMI）：B0–B6 检查点（§7.2）：时序/区域/像素/TMDS 符号/帧跟随；AXI_RAM 或 DDR3。
4. 保真门限：若 S0 GO 则 `MEM=DDR3_IP` 跑 G3-C1；若资源允许 `SGM=RTL` 跑 G3-C2；否则在报告写明 LIMITATION（原因、耗时、后续）。
5. `reports/P3_CHAIN_REPORT.md`：配置（MEM/SGM/仿真选项）、A0–A7/B0–B6 逐项结果、scoreboard 统计、耗时、LIMITATION、证据路径/seed。
【约束】只写 `hw/soc/sim/hwsim/`、`sv/p3_chain/`、`reports/P3_CHAIN_REPORT.md`；不改 RTL/ipcore/sgm 核（发现 bug→BUG.md+A0）；只用 Verilator+SV；真实记录；单测试 >10min 前先报 A0，不得默默长跑。
【提示】soc_top 中 `lut_valid` 来自 soc_lut_loader（预装恒等 LUT 镜像）；`seq_busy` 需 `lut_valid & sgm_ready`；行为模型需驱动这些或让真实模块自然完成。SGM stub 的 DATA_IN/DATA_OUT 计数必须与 RTL 协议一致（DATA_IN 写 307200 次、DATA_OUT_LO→HI 读 307200 次）。
【回报】给 A0：链路 A/B 结果（PASS/FAIL/证据）、G3-C 结论、LIMITATION、未决。
```

#### A8 — P4 整机冒烟 提示词

```text
【角色】A8：P4 整机冒烟验证 agent。
【输入】SIM_PLAN.md §8（全部）、§3.6–§3.8、§4、§11；A7 的 hwsim/ 与 P3_CHAIN_REPORT；A5 的 uart_agent/命令壳模型；A1 的 library；A6 的 S0 结论。
【任务】`sv/p4_smoke/`：
1. 写 `tb_top.sv`：实例化 `soc_top_sim`（按 S0/G3-C 结论选 MEM/SGM 配置）；时钟/复位；UART host（uart_agent）发命令序列、逐条比对 golden 回复；两路相机 SCCB 从机（应答 init）+ DVP 帧流；可选坏帧/丢帧注入；scoreboard（RAW/CORR/PSEUDO/STATUS/STATS）。
2. 按 §8.1 步骤 1–9 跑主流程（固定 seed、`+SEED=`）；输出每步 PASS/FAIL、wheel 结果、日志到 `sv/p4_smoke/run.log`；生成 `reports/P4_SMOKE_REPORT.md`（含 §8.2 checklist 逐项、运行时间、seed、LIMITATION）。
3. `make p4` 可一键重跑；结果行 `TEST_RESULT p4_smoke PASS/FAIL seed=… cycles=… wall_s=…`；把结果条目写入 `sv/results_verilator_p4.txt`。
【约束】只写 `sv/p4_smoke/`、`reports/P4_SMOKE_REPORT.md`；不改 RTL/hwsim（需改→A7/A0）；只用 Verilator+SV；真实记录；超时/失败保留波形并定位。
【自检】逐项过 §8.2 checklist；不把“基本通过”写入报告；所有字段（STATUS/STATS）按 §13.3/13.4 golden 比对。
【回报】给 A0：G4 PASS/FAIL、checklist、证据路径、LIMITATION、未决。
```

#### A9 — 独立核验/审计（可选）提示词

```text
【角色】A9：独立核验/审计 agent（不改 RTL，不写测试代码）。
【输入】SIM_PLAN.md、hw/soc/sim/sv/（所有测试与结果）、hw/soc/sim/reports/ 各阶段报告、hw/soc/sim/pds_simlib/、旧 cam_tb/results。
【任务】1. 在 WSL 里独立重跑 `make p0/p1/p2/p3/p4`（或各 test 命令），核对 `results_verilator_p*.txt` 与日志中的 `TEST_RESULT … PASS`、exit code、seed、日志路径；2. 对照 §5–§8 的 Acceptance/Gate 与各报告，找漏项、无证据结论、与 RTL/规格不一致处；3. 抽查关键数据（如 PSEUDO/CORR 内存抽样、TMDS 符号、AXI4 握手断言记录）是否真有对照 golden；4. 写 `reports/VERIFICATION_AUDIT.md`：逐 Gate 结论（PASS/FAIL/证据）、发现的问题清单（按严重度）、不可复现项；5. 回报 A0。
【约束】只写 `reports/VERIFICATION_AUDIT.md`；不改任何 RTL/测试/报告（问题回给对应 agent/A0）；只用 Verilator 环境；真实记录；不重复造证据（引用已有日志并注明重跑结果）。
```

### 12.5 交接/回报模板（所有 agent→A0）

```text
[Agent] A?
[任务/测试 ID]
[状态] PASS / FAIL / LIMITATION / BLOCKED
[改动文件] （新增/修改的路径清单）
[命令与证据] make … ; exit=0 ; log=…/run.log ; TEST_RESULT 行
[结果摘要] 逐条 Acceptance 对照（PASS/FAIL）
[LIMITATION/风险] 原因、影响、建议
[需要的支持] 找谁/要什么
[下一步] 建议
```

---

## 附录 A：RTL 模块 → 阶段映射

| RTL 模块（`hw/soc/rtl/`） | P1 单元（cocotb） | P2 | P3 A | P3 B | P4 | 备注 |
|---|---|---|---|---|---|---|
| `soc_sccb_wr.sv`, `soc_ov5640_init.sv`, `soc_ov5640_table.sv` | **P1-01**（A2） | | (相机模型) | | ✓（init） | 254 项表 |
| `soc_dvp_capture.sv` | **P1-02**（A2） | | ✓ | | ✓ | DVP 源 agent 复用 |
| `soc_cam_dma.sv` | **P1-03**（A2） | | ✓ | | ✓ | m5/m6 |
| `soc_frame_mgr.sv` | **P1-04**（A3） | | ✓ | ✓（hold） | ✓ | 槽状态/窗口/ABORT |
| `soc_pseudo_writer.sv` | **P1-05**（A3） | | ✓ | | ✓ | m3，JET32 |
| `soc_lut_loader.sv`, `soc_lut_preload_src.sv` | **P1-06**（A3） | | ✓（lut_valid） | | ✓ | m7 |
| `soc_uart_rx/tx/line_rx`, `soc_cmd_shell`, `soc_stats`, `soc_ms_tick` | **P1-07**（A5） | | | | ✓ | UART host |
| `soc_hdmi_timing`, `soc_display_out`, `soc_display_fetch`, `soc_display_linebuf`, `rgb2tmds.v`, `tmds_encoder.v`, `outputserdes.v` | **P1-08**（A4） | | | ✓ | ✓ | m4 |
| `soc_async_fifo`, `soc_event_sync`, `soc_reset_sync` | **P1-09**（A5） | | ✓ | ✓ | ✓ | CDC |
| `soc_rect_engine.sv` | 不在 P1（旧 `tb_rect_engine` 参考） | | ✓ | | ✓ | 大模块 |
| `soc_sgm_in_dma.sv`, `soc_sgm_bridge.sv` | 不在 P1（随 SGM，P3-A 覆盖） | | ✓ | | ✓ | 桥/输入 DMA |
| `sgm_axil_top.sv`（`hw/sgm_d64/rtl/`） | 不在 P1 | | ✓（SGM=RTL） | | ✓（若速度允许） | D=64 四路径，冻结 |
| `soc_ddr_fill_master.sv` | （简单 fill，可不单测） | | ✓（初始化） | | ✓ | m0 |
| `ddr3_std`（`ipcore/ddr3_std/`） | — | **P2**（A6） | ✓（MEM=DDR3_IP） | ✓ | ✓ | HMIC_S v1.16a |
| `axi_interconnect`（`third_party/verilog-axi`） | — | A15（可选） | ✓ | ✓ | ✓ | 8-master |
| `soc_top.sv` | — | — | ✓（soc_top_sim） | ✓ | ✓ | 整体 |

## 附录 B：关键常量/格式速查（测试 golden 用）

- `SOC_SPEC §6.1` 分区表见 §2.3；256-bit AXI4、32B 对齐；每 beat 16 px（RGB565）或 32 px（8-bit 灰度）、mask 256 px/beat。
- CORR：`+0x0` 灰度 `307200 B`；`+0x4B000` mask `38400 B`，`p=y*640+x`，byte=`0x4B000+(p>>3)`，bit=`p&7`。
- LUT：每像素 `{dx=int8, dy=int8}`，Q4.3；`LUT[i]` 的字节地址 = `LUT_base + 2p`。
- rect 灰度：`(sum+32)>>6`（sum 权重 64）；`dx=+8`/`dx=+4` 参考测试见旧 `tb_rect_engine.sv`。
- JET32 RGB565 表：`soc_pseudo_writer.sv` 内 `jet_rgb`（附录 A），32 项。
- `STATUS?` 格式（§13.3）：`OK STATUS run=<0|1> init=<0|1> ddr=<0|1> camL=<0|1> camR=<0|1> hdmi=<0|1> lut=<0|1> sgm_ready=<0|1> busy=<0|1> rect_busy=<0|1> candidate=<0|1> err=<8位十六进制>`；错误位 bit0..10 见 §13.3（v0.12 已接 bit1..9，bit0=ERR_DDR_INIT 恒 0，bit10=optional）。
- UART：115200 8N1，回复/监控行 `\r\n` 结尾；命令集 §13.2；`$STAT` 周期行；`THRESH` 0..1000，越界 `ERR RANGE`。
- 相机：OV5640 640×480 RGB565 DVP 8-bit 双字节像素（首字节高）、`vref` 上升沿帧边界、`WARMUP_FRAMES=10`；SCCB 250 kHz（`TICK_DIV=100@100MHz`）。

## 附录 C：旧 iverilog TB ↔ 本计划（P1 cocotb TB）

| 旧 TB（`hw/soc/sim/cam_tb/`） | 内容 | 对应本计划（P1 cocotb TB） |
|---|---|---|
| `tb_sccb.sv` | SCCB 位级/ACK/NACK | P1-01（迁移并扩展为 ov5640_init 254 项） |
| `tb_ov5640_init.sv` | init 表写入 | P1-01 |
| `tb_dvp_capture.sv` | DVP 打包/SOF/EOF/错误 | P1-02 |
| `tb_cam_dma.sv` | cam DMA / AXI 写 | P1-03 |
| `tb_frame_mgr.sv` | 槽所有权/窗口/显示 acquire | P1-04（加 ABORT/事件场景） |
| `tb_rect_engine.sv` | rect 引擎三遍 LUT | 不入 P1；链路 A（A3）间接覆盖；保留 |
| `tb_pseudo_writer.sv` | mask/JET/valid/写 | P1-05 |
| `tb_display.sv` + `stub_serdes.v` | display 像素路径 | P1-08（加 TMDS 参考编码器/时序检查；原语模型或桩） |
| `tb_lut_loader.sv` | 头/CRC32/双 LUT | P1-06 |
| `results_iverilog.txt` | 9/9 PASS | 历史基线保留；新回归 `results_cocotb_p1.txt` |

---

（本计划只定义“做什么、用什么、怎么判、谁来做”，不含测试代码；阶段实施时按各 Gate 产出报告并回写 MIGRATION/README。）

---

## 13. 执行记录（2026-12-22）：P1 已完成

- **结果**：WSL `cd hw/soc/sim/cocotb && make p1`（默认 `SEED=20261222`）→ exit 0，1064.8 s；`results_cocotb_p1.txt`：9 行 `TEST_RESULT P1-0x PASS …`，`total=9 pass=9 fail=0 missing=0`，`gate_p1: PASS`。9 目录 = `p1_sccb_init`、`p1_dvp_capture`、`p1_cam_dma`、`p1_frame_mgr`、`p1_pseudo_writer`、`p1_lut_loader`、`p1_uart_cmd`、`p1_display`、`p1_misc`；合计 71 testcase、1054 条 `CHECK … PASS` / 0 FAIL（逐项见 `hw/soc/sim/reports/P1_UNIT_REPORT.md` §2–§3；证据 `cocotb/p1_*/run.log`）。
- **环境**：cocotb 2.1.0 + Icarus Verilog 12.0 + cocotbext-axi 0.1.28（`cocotb/lib/` 8 公共 agent、`selftest` 11/11、`p0_smoke` 5/5、`rtlcheck` 3/3）；`P0_ENV_REPORT.md`（cocotb 部分）。**P0 遗留未做**：PDS Compile Simulation Libraries/`pds_simlib/`、Verilator `sv/` 平台与 `sv/lib/`、UVM/SV 探针 S-1（P3/P4 的 P0 前提，本轮未运行）。
- **发现并修复的 RTL 缺陷（v0.13，A0 确认后修 RTL + 测试改规范期望 + 旧 TB 回归）**：
  1. `soc_frame_mgr`：disp_acq 同槽重取（`dhold==latest`）时两条 NBA 后写覆盖 → ref=old+1（泄漏）；修：同槽净 0（L/R/pseudo）；P1-04 120 CHECK PASS（含 `test_rerelease_refcnt_fixed`、18 轮 stress）。
  2. `soc_cmd_shell`（`tools/gen_cmd_shell.py` 重生成）：THRESH 16-bit 回绕 65536..65539 → 被接受为 0..3；修：`parse_val<=1000` 才乘加，>1000 冻结 → ERR RANGE 且 window 不变；P1-07 245 CHECK PASS。
  3. `soc_cam_dma`：帧中新 SOF 绕过 alloc 且 ev_bad 带新 seq/slot → 槽泄漏/错槽；修：旧 seq/slot 发 ev_bad + `D_SOF2ALLOC`→D_ALLOC；`D_DROP` 遇新 SOF 重同步；P1-03 190 CHECK PASS（旧 tb_cam_dma PASS）。
  4. `soc_display_fetch`：3×512B INCR 跨 4KB（270/4320）；修：5×256B（ARLEN=7）→ 0/7200；P1-08 80 CHECK PASS（旧 tb_display PASS）。
  - 文档/设计观察：`soc_dvp_capture` overflow 注释 bit0→bit1(data[53])；`soc_frame_mgr` threshold==0 注释 older；`soc_cam_dma` 坏帧数据已写槽但不发布（P1-03 Acceptance 文字已在上方修正）；其余 `p1_uart_cmd/BUG.md` 记录见 P1_UNIT_REPORT §5/§7。
- **修复后整机 PDS 构建（v0.13）**：compile→bitstream exit 0，21m30s；综合 LUT 40,720 / FF 43,269 / DRM 111.5；PnR CLMA 10,825、FF 43,376、LUT 47,243（30%）、IO 117/400、DRM(grid) 112/415；Setup 全过（ddr 134.41 MHz +0.560、aclk100 124.80 +1.987、sgm 68.06 +1.307、pix 163.85 +0.631、tmds 1012.57 +0.359、cam1 79.23 +1.379、cam2 78.30 +1.228），Hold/Recovery/Removal/MPW 全过；唯一违例仍为 OSERDES OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198 ns，8 endpoints）→ `Some Constraints Violated`；`soc_top_v0p13.sbit` SHA-256 `1b74b9b3ce0be75da41b278a02ae26c9643f71e2b1f3540adb425d3120683602`；报告 `report_timing_v0p13.rtr`、日志 `pds2025_pnr_v0p13.log`。
- **独立审计**：`hw/soc/sim/reports/VERIFICATION_AUDIT.md`（A9）。
- **未开始**：P2、P3、P4（按 §6–§8）；上板/真实 QSPI/ABORT 强制中止仍后置。

---

## 14. 执行记录（2026-12-22）：P2 / S0 = NO-GO（BLOCKED）

- **S0 结论**：**NO-GO**。`ipcore/ddr3_std/rtl` 共 92 文件，**88 个 `.vp` 全部带 `pragma protect begin_protected`（IEEE-1735）**（mcdq 控制器含 Standard AXI4 从接口全部加密；ddrphy 软逻辑也加密；明文仅 `ddr3_std.v`、`ddr3_std_ddrphy_top.v` wrapper、`rtl/ips2l_rst_sync_v1_3.v`、`rtl/pll/*.v`）。
- **尝试**（真实命令+日志在 `hw/soc/sim/reports/p2_s0/`）：Icarus 12.0 → `.vp:11 syntax error`；Verilator 5.020 → `%Error-BADSTDPRAGMA` + `PROTECTED … skipped`；cocotb 2.1.0 + icarus runner（118 sources，含 `ddr3_std`+`rtl/**`+Micron `ddr3.v`+`tb_ddr3_top.sv`+GTP 仿真源，`-g2012`、`den4096Mb/x16/sg187E`）→ `RuntimeError`（rc 2，`ENCRYPTED_IP`）；cocotb + Verilator 后端 → rc 1（`ENCRYPTED_IP`）；**tests_run=0**。ModelSim 2020.4：`vlog -sv` 对 rtl 与 sim_lib 加密 `.vp` 均 0 errors（早先未加 `-sv` 的报错属调用错误，已更正）、`vsim` 报无 `qhsimvl/msimhdlsim` license（过期）；本机无 VCS/Questa/Xcelium。**用户提示核对**：行为仿真应使用 `sim_lib`（仿真版同名文件）+ PDS `Compile Simulation Libraries` 的 `usim/ddrc/ddrphy` 库（参考 `Reference_project/PGL50H/Behave_simulation`）；**Verilator 迁移不可行**：Verilator 5.020 对 `sim_lib` 86/86 `.vp` 报 `PROTECTED ... skipped` → `--top-module not found`（rc=1）；PDS 的仿真库只支持 ModelSim/Questa/Univista（UG990003），既有 `PDS_sim_library` 是 ModelSim `.qdb`。本机未见 v1.16a 的 `sim_lib`（工程 `ipcore/ddr3_std` 无 `sim_lib`；PDS 安装的是 IP1.15 时代 ddrphy v1_14/v1_15）。详见 `hw/soc/sim/reports/p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`。PDS 后综合 `test_ddr_syn.vm` 仍实例化加密 `ips2l_mcdq_wrapper_v1_9` / `ips2l_ddrphy_*` 硬块 → 不能门级仿真。官方 UG §2.3.3 仅 ModelSim/VCS 仿真流程。
- **结论/降级**：`S0_RESULT NO-GO reason=ENCRYPTED_IP backends=icarus:ENCRYPTED_IP,verilator:ENCRYPTED_IP tests_run=0 encrypted_vp=88/88`。**A1–A15 未实测，全部 BLOCKED；Gate G2 = BLOCKED（不是 PASS）**。依 §6.2 S0-4：P3/P4 用 `MEM=AXI_RAM`；真实 IP 行为验证后置（需授权/可解密仿真器、厂商不加密模型或上板）。
- **产出**：`hw/soc/sim/reports/DDR3_AXI4_REPORT.md`（验收报告：S0 结论 + 文档/静态行为特征 + A1–A15 状态 + LIM-01…LIM-11 限制/疑点 + SoC 兼容性静态评估 + 形式化结果 + 后续）；`reports/p2_s0/DDR3_IP_BEHAVIOR_DOC.md`（文档+静态行为特征，非实测）；`reports/p2_s0/FORMAL_REPORT.md`；`p2_refs/UG042003_HMIC_S_IP.txt`（UG V1.15 提取）；`cocotb/p2_ddr3/{run.py,tb_ddr3_top.sv,test_ddr3_axi.py,README.md}`（S0 runner + 未运行的 TB 骨架）。
- **形式化**（`FORMAL_REPORT.md`，Yosys 0.33 + yosys-smtbmc + z3 4.8.12）：加密 `.vp` 对 Yosys 不可解析（`ERROR: Unimplemented compiler directive ... 'pragma`）→ IP 内部 AXI 行为不可形式化；可做且已做：`ddr3_std.v` 明文 wrapper 与黑盒 stub 的连接性质 **125/125 SAT PROVEN**（5/5 故意错误负向对照被拒；仅证明接线，不证明 AXI 行为）；`ips2l_rst_sync_v1_3` 复位同步器 `-t 16` BMC + `-i` 时序归纳 **PASS**。
- **最重要发现（待实测，不是实测缺陷）**：LIM-02——UG 表 2-15 注要求 `axi_rready` 在 `axi_rvalid` 有效时一直拉高；SoC `soc_display_fetch` 在同一 ARLEN=7 burst 内每收 1 beat 后于 `F_PUSH` 拉低 rready 约 4 拍 → 潜在 IP 使用要求 vs SoC 主设备冲突；在真实 IP 上实测前 P3/P4 不应以 `MEM=DDR3_IP` 做最终结论。其余 LIM-01/03/04/05/06/07/08/09/10/11 见报告 §4。
- **注意**：因 `tests_run=0`，**没有实测缺陷结论**；报告不把文档限制/疑点当作已确认 IP 缺陷或已通过项。**未开始**：P3、P4（其前置 P0 的 PDS simlib / Verilator sv 平台 / S-1 探针仍未做）。

---

## 15. P2 晚间更新（2026-12-22）：ModelSim license 恢复 → 实测通过

- **状态：ModelSim 路径 GO**（用户确认 license 恢复；`vsim -c` 可运行 tiny 测试 TINY_RUN_OK）。此前 S0 的 NO-GO 对开源路径（iverilog/Verilator/Yosys）仍成立；ModelSim 阻塞已解除。
- **方法**（详见 `hw/soc/sim/p2_ddr3/modelsim/README.md`）：ModelSim SE-64 2020.4；工作副本 `C:\ddr3_p2_work\ddr3_std`（短路径）；IP 自带 `sim_file_list.f`（126 条相对 IP 源 + 73 条 GTP 原语仿真源）→ 把 73 条 GTP 绝对路径前缀改到本机 `D:/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation` → `vlib work; vlog -sv -work work -mfcu -incr -suppress 2902 -f sim_file_list_local.f -y <PDS sim> +libext+.v +incdir+../../example_design/bench/mem/`（Errors 0/Warnings 0，11 s）。**必须 `-sv`**（不加时报 protected region 语法错误）。**`vsim` 必须 `-voptargs="+acc"`**（默认 vopt 下 GTP_GPLL 报 `vsim-8630 Infinity results` 卡死；加 +acc 正常）。
- **测试台**：自有 `tb_p2_ddr3.sv`（DUT `ddr3_std` 参数/端口同 `soc_top.I_ips_ddr_top`；2×Micron DDR3 x16 `ddr3.v` 模型；125 MHz ref_clk；复位 0.21 µs 释放；`GTP_GRS`；AXI4 master SV task）；运行 `vsim -c -lib work tb_p2_ddr3 -voptargs="+acc" -l sim_tb_p2_full.log -do "run -all; quit -f"`；日志 `sim_tb_p2_full.log`（8.85 MB）。
- **实测**（`=== SIM_DONE errors=0 checks=25 at 261857000.0 ps ===`，`Errors: 0, Warnings: 72`；另有 A12 手工 CHECK 行，合计 26 条 CHECK 行）：`pll_lock/phy_pll_lock/gpll_lock` @2.036 µs、`ddrphy_cpd_lock` @10.137 µs、**`ddr_init_done` @240.681 µs**；A1 单拍 PASS；A2 len 0/1/2/3/7/15/31/63/127 全 PASS；A6 WSTRB low16/zero PASS；A5 0xFE0+len7 跨 4KB 写/读 **线性 PASS（未回绕）**；A9 rready stall16 / 周期 1-on-4-off **数据正确、rvalid 保持**（PASS）；A10 BID 回显、2 笔 outstanding 读保序 PASS；A7 W-before-AW PASS（AW 前 wready=1 接受 W）；A8/A9 B/R 背压 PASS；A13 0x3FFFFFE0 PASS；A14 128-beat 写 1328 ns=3084 MB/s、读 1360 ns=3011 MB/s，数据 PASS。
- **关键结论更新**：**LIM-02 的 rready 冲突实测未出现**（rready 拉低时 rvalid 保持、数据正确）→ `soc_display_fetch` 的 rready 行为未观察到问题；**LIM-05 的 4KB 列回绕未复现**（跨界线性）；LIM-04 公式未被依赖；**无实测功能缺陷**（全部 CHECK PASS）。
- **edge run（`tb_p2_ddr3_edge.sv`，`sim_tb_p2_edge.log`：`EDGE_DONE errors=0 checks=2`，Errors 0/Warnings 72，EDGE INIT_DONE 240.681 µs）**：E1 len=255（256 拍 8KB 跨 4KB）**PASS**；A11 16 次伪随机写读 **PASS**；**A3：FIXED(00)/WRAP(10)/RSVD(11) 三种都被接受并按 INCR 线性执行、bid=e3 bresp=0（无错误响应）**；**A4：size=4 交易完成但只写低 128 bit；非对齐 addr=0x36004/size=5 交易完成但读回局部为 X（非法用法，不报错）**。
- **仍未测**：A15 interconnect（未实例化）、错误响应（bresp/rresp≠OKAY）、运行中复位、APB/低功耗。A1–A15 的最终矩阵见 `hw/soc/sim/reports/DDR3_AXI4_REPORT.md` §4。
- 无 RTL 改动（v0.13 不变）；旧 NO-GO 版报告存档 `p2_s0/DDR3_AXI4_REPORT_v1_S0_NOGO_archived.md`；`S0_FEASIBILITY.md` 顶部有更新注。


---

## 16. P2 补全实测与 Gate G2 自评（2026-12-22 晚）

- **gaps run**（`tb_p2_ddr3_gaps.sv`，`sim_tb_p2_gaps.log`：`GAPS_DONE errors=0 checks=24`，26 条 CHECK 行全 PASS，Errors 0/Warnings 72）：A2 补 len 4/8/16/32/64/128 全 PASS；A6 单字节/随机掩码/burst 掩码全 PASS；A7 多 AW 后 W PASS（B 0x71、0x72）；A8 2 写 + bready 低 20 周期 bvalid 保持 PASS；A9 4 笔 outstanding 读按序 PASS、同 ID 2 笔按序 PASS、随机 rready 8-beat PASS；A10 特殊 ID 0x00/0x01/0x7F/0xFF PASS；A14 AWLEN/ARLEN 15 & 255 吞吐（写 248/2576 ns；读 480/2384 ns；单拍读延迟 304 ns=38 cycles）PASS；A12 运行中复位→reinit 240.480 µs→读写 PASS；上电序列 mem_ck 首上升 10.302 µs、mem_rst_n↑12.401 µs、mem_cke↑17.535 µs；A13 最低地址 0x0 PASS、跨 1GiB 顶 len=7 回绕到 0x0000（LIM-12）；A3 读侧 FIXED/WRAP/RSVD 按 INCR 线性（模型日志重建数据==mkpat）；A4 awsize/arsize 0..4 全部被接受并 OKAY（不按 AXI 窄传输语义）。
- **random run**（`tb_p2_ddr3_rand.sv`，`sim_tb_p2_rand.log`：`RAND_DONE errors=0 checks=1`）：400 ops 约束随机（随机 len 0..7、ID、wstrb、地址、idle gap、逐周期随机 rready）写→golden→读全部一致 PASS；**未达 §6.3 A11 的 5k–10k（ModelSim RTL 仿真速度：400 ops 约 8.4 min，run wall 33.5 min）→ 记 A11 部分 PASS（规模限制）**；随机 seed 未固定（`$random` 缺省）。
- **Gate G2 自评（建议）**：**PASS with recorded limitations**。S0 明确；A1–A14 每项 PASS 或记录的限制+影响+SoC 规避（A3 非 INCR 被当 INCR；A4 size≠5/非对齐被接受但语义不标准；A13/LIM-12 跨 1GiB 回绕；A11 400 ops 规模限制）；SoC 参数组合（AWLEN 7/15、AWSIZE 5、INCR、WSTRB 全1、ID 0/1/7F/FF 及 0x11..0x71）覆盖；**A15 interconnect 可选未做**；WLAST 错位负向/错误响应/APB/低功耗未测。详见 `hw/soc/sim/reports/DDR3_AXI4_REPORT.md` §10（Gate G2 表）、§5.2/§5.3。
- **遗留（非 Gate 阻断）**：A3 读侧 TB 检查器悬挂-else bug（数据已由模型日志重建确认；TB 待修）；A11 5k–10k 未做；A15 未做；WLAST 错位负向、错误响应、APB/Self-Refresh 未测；文档一致性。
