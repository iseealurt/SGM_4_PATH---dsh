# SoC 数据链路验证平台（SoC Link Bench / `soclink`）设计规格 v0.3（Q2 延迟分布补充修订）

> 状态：**v0.3（2026-12-23 第二次修订）**——已采纳评审决议（§0.1）；v1 范围收敛为**基础数据链路**（摄像头 → HDMI，RAW 图像）；**SGM 算法验证在后续阶段单独进行**（附录 S）。v0.3 按补充意见把 **AXI_RAM 的延迟分布可调 + 必须接近 DDR3 IP 的实测分布** 写入 §4.8.1–§4.8.3（Gate E 现在同时要求功能等价与延迟分布接近）。本文件是设计，实现从 M0 开始。
> 关联：[SIM_PLAN.md](../../../../SIM_PLAN.md) §7/§8（P3/P4）、[SOC_SPEC.md](../../../../SOC_SPEC.md)、[hw/soc/README.md](../../README.md)、[DDR3_AXI4_REPORT.md](../reports/DDR3_AXI4_REPORT.md)。

---

## 0. 评审摘要与决议

**一句话方案**：做一个 **SV 测试台（Verilator 编译、真实 `soc_top` RTL）+ Python 运行器/检查器 + 本地 MCP server** 的三层平台。MCP server 由 DSH 以 **stdio** 方式拉起（`@deepseek-ai/dsh-mcp-client` 配置 bundle，工具名 `mcp__soclink__*`），作业在 server 内排队，**`link_run(wait=true)` / `link_wait` 在 server 端阻塞等待**直到仿真结束或超时——后续 agent 不再需要 `Start-Sleep` / 轮询 PowerShell。测试台用 **真实 DVP 注入左右图片 → 真实 SoC 数据链路 → 抓取 HDMI/TMDS 输出 → 重建整帧并逐像素与 golden 比对**，按图片对编号校验输出顺序和完整性。


### 0.1 评审决议（2026-12-23 已确认）

| 议题 | 决议 |
|---|---|
| **Q1 范围** | **分开做**：v1 只验证**基础数据链路可行**（摄像头 → DVP → … → HDMI，RAW 图像：左/右区域）；**SGM 算法验证（rect / SGM / 伪彩）留到后续阶段**单独进行（见附录 S，不在 v1 验收内）。 |
| **Q2 内存** | **条件通过；追加要求（2026-12-23 第二次意见）：延迟分布也要接近**。AXI_RAM 的延迟分布可调（§4.8.1：逐 class 的 table/fixed/uniform/LFSR jitter，运行时 `lat_profile` 加载，不用重编译）；Gate E（§4.8）要求 **(a) 合法 SoC 流量事务级等价 + (b) 各 class 延迟分布接近（容差见 §4.8.3）**；M0b 先测 DDR3 IP 分布 → 生成 `lat_profile_v1` → 在 AXI_RAM 上复测 → `MEM_EQUIVALENCE.md`。通过前 AXI_RAM 结果标注 `equiv: pending`，不得当作 DDR3 IP 行为的结论。 |
| **Q3 顺序** | 同意默认 **step** + 连续重复帧折叠（严格序列）；continuous 可选；细节由实现定。 |
| **Q4 HDMI 抓取** | 同意：**TMDS 符号级为主**（OSERDES 前，经真实 `rgb2tmds/tmds_encoder`）+ 可选 pin 级串行短窗测试。 |
| **Q5 MCP** | 同意按 §6 集成：stdio 的 config-only bundle、`serverName=soclink`、大 `toolCallTimeoutMs`、阻塞 `link_run/link_wait`；评审后安装/启用（改 profile）。 |
| **Q6 输入/规模** | 同意：PNG→640×480 RGB565、默认 **3 对** 不同图、DVP 自动补 10 帧 warm-up。 |
| **Q7 命名/目录** | 同意：`hw/soc/sim/link/`、包名 `soclink`、`mcp__soclink__*`、schema `soclink/result/1`。 |

**Q2 的最终口径（v0.3）**：**合法 SoC 流量下事务级等价 + 延迟分布接近**（不要求逐事务/逐周期完全相同，但分布统计量需满足 §4.8.3；非法输入/越界/init 时延仍只记录差异）。§4.8.3 的容差为草案（median/mean ±max(2clk,10%)、p95 ±20%、min/max 不偏快、吞吐 ±10%），M0b 测出 DDR3 实测分布后可微调——**这是唯一还待你确认的数值细节**。其余评审点已关闭。

---

## 1. 背景与目标

### 1.1 目标

1. **可完整复用、持续升级**的 SoC 数据链路验证平台（不是一次性脚本）：场景/图片/检查器/仿真 profile 解耦；加图片或场景不改 RTL、不重编译 bench；加检查器/profile 是插件式增量。
2. **当前主目标（v1 = 基础数据链路，不含 SGM 算法）**：摄像头 → HDMI 的 RAW 图像端到端 ——
   - 自动把**左右摄像头各若干幅不同图片**（默认 3 对，可扩）按场景注入 SoC（真实 DVP 引脚波形）；
   - 等 SoC（真实 `soc_top` RTL）把画面从 HDMI 输出；
   - **抓取 HDMI/TMDS 输出、重建每一显示帧**：左/右 RAW 区域逐像素等于对应输入图的 golden、帧内无撕裂/无串图、输出对顺序/完整性（§4.5）、其余像素为黑（含 v1 无伪彩帧时的伪彩区）、无错误状态。**伪彩色/视差/SGM 内容不在 v1 判定范围**（后续阶段 S，附录 S）。
3. **Agent 原生**：在 DSH harness 里提供 MCP 工具；agent 一次 `link_run`（或必要时 `link_wait`）即可拿到结构化结论，**不需要 PowerShell 等待/轮询**。
4. 留下稳定的**结果数据模型**与**回归/诊断证据**（日志、逐帧判定、可选 PNG 预览与 diff），后续升级（更多场景、SGM RTL、DDR3、板级）不用推倒重来。

### 1.2 非目标（v1 不做）

- 不是形式化验证、不是时序签核（无 SDF/STA）。
- 不验证模拟相机特性（曝光/噪声/SCCB 时序精度只到能让 `cam_init_done=1`）；不验证真实 HDMI 线缆/显示屏/HDCP/音频。
- 不在 v1 里替换 P1 的 9 个 cocotb 单测或 P2 的 DDR3 IP 单独仿真；三者互补。
- 不做门级网表仿真（PDS 后综合网表仍保留加密黑盒）。
- **SGM / rect / 伪彩算法与伪彩内容验证不在 v1**（单独阶段 S，见附录 S）。

---

## 2. 现状约束（与设计相关的事实）

| 事实 | 影响 |
|---|---|
| `soc_top.sv` 是真实顶层：`GTP_INBUFDS`、`soc_pll_sys`、`soc_pll_disp`、`ddr3_std`、`sgm_axil_top`、`axi_interconnect`（verilog-axi，8 master）、两路 OV5640 init + DVP capture + async FIFO + cam_dma、frame_mgr、rect_engine、sgm_in_dma、sgm_bridge、pseudo_writer、display_fetch/linebuf/display_out、cmd_shell/stats/uart 等 | Bench 必须能跑 `soc_top` 真实 RTL（Verilator 5.020，WSL） |
| `ddr3_std`（HMIC_S v1.16a）的 `rtl/*.vp` 大多是 IEEE-1735 加密；Verilator 读不了（P2 已实测）。ModelSim 单独可跑（P2 已有 240.681 µs init + A1–A14 测试） | Verilator 的 `soc_top` 需要**同名仿真替身** `ddr3_std`（AXI4 RAM 模型 + core_clk/lock/init_done）→ `MEM=AXI_RAM`；真实 DDR3 的端到端另走 ModelSim 适配（不进 v1 必须） |
| `soc_pll_sys/soc_pll_disp` 是 Pango PLL IP（`hw/soc/ip/.../soc_pll_*.v`）；`outputserdes.v` 用 `GTP_OSERDES_E2`/`GTP_OUTBUFDS`；`GTP_CLKBUFG`/`GTP_INBUFDS` 在 `soc_top` 出现；`sgm_d64/rtl` 内有 Pango RAM IP（`sgm_fifo_in/out` 等） | Bench 需 `hwsim/` 行为替身（同名同端口）：PLL、GTP 原语、SGMRAM（full_rtl 时）、SGM stub；**不改 RTL**，用 file-list 替换 |
| `soc_dvp_capture`：`din[7:0]`/`href`/`vref`/`pclk`；首字节 RGB565 高 8 位、次字节低 8 位；先丢 10 帧 warm-up（`CAM_WARMUP_FRAMES`）；640×480=614,400 B=19,200 beat；`enable=cam_init_done`；`pclk` 与系统异步 | DVP 相机 agent 按此写；场景必须先补 ≥10 warm-up 帧；SCCB 必须应答才能过 init；pclk 可参数化（仿真用，注明） |
| 帧格式：RAW/PSEUDO 均 640×480 RGB565 小端，2 B/像素，每 32B beat 16 像素（低地址像素在 `[15:0]`）；RAW 区域=0..0x9_6000，PSEUDO 3 槽@0x00B0_0000 步长 0x10_0000 等 | golden 转换与区域匹配按此；内存内容可直接 dump 复核 |
| 显示：1920×1080@60（2200×1125），三区域：左 RAW (160,32) 640×480、右 RAW (1120,32) 640×480、PSEUDO (160,562) 640×480；其余黑；RGB565→RGB888 零扩展；`rgb2tmds`：ch0=B(7:0)、ch1=G(15:8)、ch2=R(23:16)，`pdataoutraw[2:0]` 10-bit 符号；`soc_display_out` 有 `dbg_de/dbg_hsync/dbg_vsync/dbg_x/dbg_y` | 抓取/解码引脚或符号的参照；显示区域/黑区/坐标断言按此 |
| P1 已交付 `cocotb/lib/{golden.py,tmds_ref.py,jet32.py,crc32.py,sccb_slave.py,dvp.py}` 等 Python golden/模型（P1 9/9 PASS，1054 CHECK） | Python 侧 golden/转换可直接复用/对齐（tmds_ref/JET32/golden），避免二套定义 |
| 已有 `hw/soc/sim/cam_tb/` 旧 iverilog TB（tb_display 等）与 `hw/soc/sim/cocotb/` | 可参考行为/断言；不直接复用为端到端 bench |
| DSH：`@deepseek-ai/dsh-mcp-client` 已随安装（`serverName` + `stdio`/`streamable-http`）；工具命名 `mcp__<serverName>__<tool>`；`toolCallTimeoutMs` 默认 60 s 可配；stdio 连接前会有一次 probe 进程；`failOnStartupError`、`toolLoading`(eager/on-demand) 可配 | MCP 集成按此设计（§6）；因默认 60s 太短，必须配置更长超时，等待在 server 内完成 |

---

## 3. 总体架构

### 3.1 组件

```
 DSH agent(s)/user
        │  mcp__soclink__link_run / link_wait / link_result / ...
        ▼
┌────────────────────────────────────────────┐        subprocess (WSL)        ┌───────────────────────────┐
│ soclink MCP server (stdio, Python)          │ ─────────────────────────────► │ Verilator sim executable   │
│  • JSON-RPC/MCP 工具层（薄）                  │      stdin/stdout 事件/日志     │ tb_soc_link + soc_top RTL  │
│  • JobManager（队列/超时/取消/状态/等待）      │ ◄───────────────────────────── │ + DVP agents / TMDS sink   │
│  • BuildManager（hash 缓存编译）               │                                │ + UART host / hwsim shims  │
│  • Scenario/Image compiler → golden + 输入流   │        artifacts 写盘          └───────────┬───────────────┘
│  • Result/checker/report (JSON)               │                                frames/region hashes, log
└───────────────┬────────────────────────────┘                                └───────────┬───────────────┘
                ▼                                                                             ▼
   hw/soc/sim/link/artifacts/jobs/<job_id>/  (manifest.json, result.json, sim.log, optional png/raw)
```

- **bench（SV/SystemVerilog，`bench/`）**：真实 `soc_top` + `hwsim/` 替换件 + 相机/HDMI/UART agents + 帧级检查。
- **runner（Python 包 `soclink`，`runner/soclink/`）**：CLI 与 MCP server 共用同一核心；负责图片解码→RGB565、场景校验、golden 生成、Verilator 构建、启动/监控仿真、解析仿真输出、结果汇总。
- **MCP server**：同一个 Python 进程（由 DSH 通过 stdio 拉起），**工具层很薄**：参数校验→JobManager→阻塞等待→读 `result.json`→返回文本+结构化 JSON（可选图片预览）。不是独立服务/端口。
- **harness_bundle/**：一个 config-only bundle（`@local/soclink-mcp`）→ 向 DSH 注入 `@deepseek-ai/dsh-mcp-client` 的 stdio 配置。安装/启用需要你同意（会改 profile）。
- **CLI**：`python -m soclink run <scenario>`（人/CI 用，与 MCP 同核心），便于不经过 agent 的回归。

### 3.2 磁盘布局（拟）

```
hw/soc/sim/link/
  SPEC.md                     ← 本文件（评审后定稿 → 可能拆 README）
  README.md                   ← 使用/维护/升级指南（实现时写）
  bench/
    tb_soc_link.sv            ← bench top：soc_top + agents + capture + 检查
    dvp_camera_agent.sv       ← 读场景生成的帧字节流，产生 vref/href/din
    sccb_camera_model.sv      ← SCCB 从机 ACK（+ 最小应答记录）
    tmds_sink.sv              ← TMDS 符号 tap + 解码（+ 可选串行位级）
    uart_host_agent.sv        ← 115200 8N1 主机，发命令、收回复
    hwsim/                    ← 同名仿真替身（不改 RTL）：
      ddr3_std_sim.sv / soc_pll_sys_sim.sv / soc_pll_disp_sim.sv
      gtp_prims_sim.sv（GTP_INBUFDS/CLKBUFG/OUTBUFDS/OSERDES_E2…）
      sgm_axil_top_stub.sv（SGM=STUB）；sgm RAM 行为模型（full_rtl 时）
    filelist.f                ← profile 决定引入哪些 hwsim
  scenarios/
    e2e_raw_3pairs.yaml       ← 默认场景（M1 验收）
    e2e_full_stub_2pairs.yaml ← M2
    e2e_full_rtl_1pair.yaml   ← M3（慢，默认不跑）
    ...（可持续加）
  assets/                     ← 输入 PNG（左/右各若干）、对照预览；派生 *.rgb565.bin 缓存（可重建）
  runner/soclink/             ← python 包：mcp_server.py, cli.py, jobs.py, build.py, imageproc.py,
                                 scenario.py, protocol.py, report.py, artifacts.py, wsl.py
  runner/tests/               ← runner 单测（图像转换、schema、结果判定、超时/取消）
  harness_bundle/             ← package.json + cordis.patch.yml + locale（@local/soclink-mcp）
  artifacts/                  ← 运行产物（gitignore）：jobs/<job_id>/...、build 缓存引用
```

### 3.3 一次运行的时序（从一个 agent 的视角）

1. agent 调 `mcp__soclink__link_run {scenario:"e2e_raw_3pairs"}` →（首次/源码变更时）BuildManager 用 WSL 内 Verilator 编译，hash 命中则直接使用；编译日志写 artifacts。
2. JobManager 创建 `job_id`，把场景编译成「DVP 输入帧流文件 + golden 摘要 + 仿真参数」，启动 WSL 子进程运行仿真实例；仿真器把每显示帧的判定行、事件、最终结果写到 job 目录/stdout。
3. `link_run(wait=true)`（默认）在 **server 内阻塞**（条件变量/事件），直到 JobManager 收到终态或 `timeout_s` 到；**不轮询、不睡眠**。
4. 终态后 server 读 `result.json`，返回 `structuredContent`（状态、verdict、逐帧/顺序/检查摘要、artifacts 路径）；agent 可直接转述；需要完整细节时 `link_result(detail="full")` 或读文件。
5. 超时未完成：返回 `{job_id, state:"running"}` 等；agent 再调 `link_wait{job_id, timeout_s}`（仍在 server 内阻塞，不是 shell sleep）。

---

## 4. 仿真测试台（bench）设计

### 4.1 DUT profile（配置而非代码分支；编译缓存按 hash）

| profile | 内存 | 计算 | 主要用途 | 阶段 |
|---|---|---|---|---|
| **`raw_axiram`（v1 默认）** | `hwsim/ddr3_std_sim`：AXI4 256-bit 从 RAM（Gate E 见 §4.8） | `sgm_axil_top` → **idle stub**（同端口、不发起 SGM 计算；RAW 显示不依赖它；pseudo 无有效帧 → 伪彩区期望黑） | **基础数据链路**：DVP 两路 → RAW 槽 → frame_mgr → display → HDMI | **v1（M1）** |
| `full_stub` / `full_rtl` / `ddr3_modelsim` | … | SGM stub / 真实 SGM RTL / ModelSim 真实 DDR3 | SGM 算法验证 & 整链保真 | **附录 S（后续，不在 v1）** |

- **hwsim 原则**：同模块名/同端口/同语义接口的行为模型（如 `ddr3_std` 行为 = AXI4 从 RAM + `core_clk` 输出 + `pll_lock/gpll_lock/.../ddr_init_done` 在可控时延后拉高）；`soc_top.sv` 与其它 RTL **一字不改**。file-list 用替身代替加密/厂商原语（Verilator 编译）。
- `ddr3_std_sim` 的 RAM 行为：256-bit 数据 / 30-bit 字节地址 / 8-bit ID；AW/W/B/AR/R 五通道正确握手；INCR；可参数化 ready 随机延迟/背压（后续故障注入）；至少 16 MiB（SoC 使用 <14 MiB）；初始化完成后 `ddr_init_done=1`，`core_clk` 稳定 125 MHz（来自 `ref_clk`），lock 输出符合 `soc_top` 等待逻辑。**其与真实 DDR3 IP 的等价性按 §4.8 Gate E 管理**。
- `soc_pll_sys`→`aclk100`+`sgm_clk62m5`；`soc_pll_disp`→`pix_clk148m5`+`tmds_clk742m5`：行为级时钟生成器，频率按 IP 配置（100/62.5MHz、148.5/742.5MHz），`lock` 在若干周期后拉高。**频率比例不加速**（仿真时间如实）。
- `sgm_axil_top_stub`（v1 用 idle 版）：同端口/CSR 语义即可，v1 不要求它产出算法结果；只要它不拖住 RAW 显示/总线。**SGM stub 的算法确定性输出、真实 SGM RTL、Pango RAM 行为模型、LUT 注入等统归附录 S**。

### 4.2 时钟 / 复位 / 启动

- TB 驱动：`ref_clk_p/n` 125 MHz 差分（TB 产生）、`free_clk` 27 MHz；`rst_board` 低→高；`uart_rxd` 空闲高。
- Bench 上电流程（对齐 SOC_SPEC §5.3，在验证范围允许时有明确记录）：
  1. 复位释放 → 等 `pll_sys_lock`/`pll_disp_lock`、DDR 模型 `ddr_init_done`（`raw/full` profile 里由 hwsim 在固定周期后给 1）；
  2. SCCB camera model 应答 `soc_ov5640_init`（等待 `cam1_init_done`/`cam2_init_done`）；`soc_dvp_capture.enable` 才有效；
  3. LUT/参数加载（full 系列才需要；`lut_valid=1`、`sgm_ready=1`；具体注入方式实现时定：`soc_lut_preload_src` 内置表/场景文件→内存）；
  4. 通过 UART 发 `STATUS?`/`STATS?` 确认（或直接读内部层次信号作 probe），确认 `init=1 ddr=1 camL=1 camR=1 hdmi=1`（full：`lut=1 sgm_ready=1`），`err` 无错误位；
  5. `START`（如 AUTO_START 逻辑需要）/ 进入帧注入阶段。
- 复位/时钟/初始化的时序断言（DVP warm-up 10 帧、`vref` 首行等）作为 bench 的 check。

### 4.3 图像输入（左右摄像头）

**输入 → 帧流转换**（Python，runner 侧，结果缓存）：
- 任意 PNG/BMP/JPEG 640×480（或其它尺寸→缩放/裁剪策略按场景；默认要求 640×480，尺寸不对报参数错误）→ RGBA8888 → **RGB565 量化**：`R5=R>>3, G6=G>>2, B5=B>>3`（与 golden/上屏零扩展一致）；打包为 little-endian 16-bit 像素，行优先 640×480，2 B/像素（与 SOC_SPEC §6.2 相同）。
- 生成两样东西：
  - a) 相机 DVP 字节流：每像素先高 8 位、后低 8 位（SOC_SPEC §7.2）；场景文件里放原始 RGB565 帧即可，DVP agent 在运行时按字节送出。
  - b) Python golden：该帧的 RGB888 上屏期望（`{R5,3'b0,G6,2'b0,B5,3'b0}`）以及区域哈希/签名（供 §4.5 分类）。
- **图像唯一性**：runner 对同一场景的左右输入图计算哈希，要求同侧图片互不相同（否则“顺序”无法从内容上区分，直接报错）；报告里给出哈希。
- 每对 (left_k, right_k) 是独立帧；k 序号即期望显示顺序。

**DVP camera agent（每路一个 SV 实例；两路相互独立、各自 pclk）**：
- 产生 `cmr_N_pclk`（默认 74.25 MHz，可场景参数 `pclk_hz`；仿真用值写明，不冒充实际相机频率）、`vref`（帧包络）、`href`（行有效）、`din[7:0]`。
- 时序（仿真用最小合法 blanking，可参数化并记录）：frame = vblank + 480 有效行；每行 = hblank + 640 有效像素，每像素 2 个 pclk 字节；文件给出 614,400 字节；`din` 在无效期可 0。agent 在每次内容帧之前自动发 **WARMUP（默认 10）个空帧**（满足 `CAM_WARMUP_FRAMES`，且让 FIFO/时基稳定）——具体 warm-up 帧内容（黑/重复首图）由场景指定，**不计入**结果序列。
- 左右两路在 step 模式下由 bench 的 **FeedController** 同步：`feed pair k` = 同时（各自 pclk 域同刻开始）开始发 left_k 与 right_k，等它被 HDMI 输出确认后再发下一对。
- **SCCB 相机初始化**：bench 提供 `sccb_camera_model`（两路），对 `soc_ov5640_init` 的写序列正确 ACK（开漏线模型），使 `cam_init_done=1`；记录 init 是否成功/耗时。若仿真时间过长，提供显式 `fast_init` 快捷（仅跳过 init 且强制 `cam_init_done=1`，必须在结果里标注；默认不跳过）。

### 4.4 HDMI 观测（抓取什么、怎么重建帧）

- SoC 是 **FPGA 直接 TMDS** 输出（SOC_SPEC §11.1，无外部 HDMI 发送芯片/驱动）。"HDMI 驱动输出"在本平台 = `soc_display_out` → `rgb2tmds`/`tmds_encoder` → `GTP_OSERDES_E2` → `tmds_clk_p/n`,`tmds_data_p/n[2:0]` 的 TMDS 输出。
- **主抓取点（v1）**：`dut.u_disp_out.u_rgb2tmds.pdataoutraw[2:0]` 的 10-bit TMDS 符号 + `dbg_de/dbg_hsync/dbg_vsync/dbg_x/dbg_y`（`soc_display_out` 已有这些调试输出）。理由：这是 OSERDES 串行化前的逻辑 HDMI 输出，经过真实的 `rgb2tmds`/`tmds_encoder`；避免 742.5 MHz 串行时钟让 Verilator 多 10 倍事件。
  - TB 内 `tmds_sink.sv`：恢复像素时钟，`de` 有效时每像素采 ch0/ch1/ch2 的 10-bit 符号（通道映射按 `rgb2tmds.v`：ch0=B、ch1=G、ch2=R），用 `tmds_ref`/解码算法还原 RGB888；还原后检查 **DVI 控制符号**（DE=0 时 HSYNC/VSYNC 期）与规范一致；对每像素重建 (x,y)（`dbg_x/y` 与计数自检）。
  - 重建帧：对每个 DE=1 像素，按布局映射：左 (160..799,32..511) / 右 (1120..1759,32..511) / 伪彩 (160..799,562..1041) / 其他期望黑；**逐像素比 golden**（RGB888 或先比 8-bit）。**v1 只校验左/右 RAW 区域；伪彩区按“黑区”检查（v1 无伪彩帧；后续阶段 S 再比 pseudo golden）**。同时汇总每区域 CRC32/签名，供序列判定与日志（避免存整幅大图）。
  - 帧边界：由 `vsync`/DE 计数产生显示帧号；每帧输出一行机器可读结果 `FRAME ...`（区域匹配/不一致数/首错位置/CRC/时间戳）；可选 dump 该帧三区域 RGB565/RGB888 raw + PNG（场景 `dump_frames`）。
- **可选抓取（P1，后续/短窗口）**：用 `hwsim` 的行为级 `GTP_OSERDES_E2`/`GTP_OUTBUFDS` 产生串行位流，TB 的 TMDS 位级接收器在 742.5 MHz（或按 `serialclk` 域）采样并还原 10-bit 符号 → 验证串行器顺序/位宽/极性。只对若干行/一帧短窗口做（成本×10）。
- 另可抓：`uart_txd`（UART host 读回复）、`STATS?`/`STATUS?` 字段；`led`；内部 probe（只用于诊断）。

### 4.5 Golden 与"顺序 / 数据完整"判定

**逐像素（数据完整性）**
1. 对每个完整显示帧 `F`（v1）：左/右 RAW 区域的每个像素都要与某个输入对 `k` 的 golden 完全相等；其他所有像素（含 v1 无伪彩帧时的伪彩区域）必须为 RGB888 0（黑）；`de` 位置/总像素数符合 2200×1125/1080 行（或按配置的时序参数检查）。
2. 已知输入图哈希集合 `H_L={hash(golden_L[k])}`、`H_R`；对帧 `F` 分别算左/右区域哈希：
   - 左区域哈希必须 ∈ `H_L` → 得到候选 `i_L`；右 → `i_R`。
   - **合法帧（v1）**：左/右区域哈希都精确匹配且 **`i_L == i_R`**；且其余像素（含伪彩区）为黑；否则记 **MIXED/UNKNOWN** → FAIL（说明撕裂或错图）。**伪彩内容不参与 v1 判定**（v1 没有伪彩帧；若观察到非黑伪彩区，记 `OBSERVED`/警告并按场景决定是否 FAIL）。
   - 数据完整性判定：**不依赖** `mismatch=0` 的抽检——整帧所有区域像素逐像素比较（Verilator 里逐像素比较成本低；完整 2.07M 像素/帧<~ms 级）。
3. 对任意 DIFF（区域哈希不匹配）：记录 `first_mismatch (x,y,exp,got)`、错像素数、区域CRC；不因一个错就停（继续统计），最终判定 FAIL。

**顺序（输出次序）**
- 记 `P(F)` = 完整帧 `F` 的合法对编号（左右一致且匹配输入对 k）；不合法记 `INVALID`。
- **Step 模式（默认 v1 验收）**：FeedController 只在 `P(F)=k` 被观察到后才注入 pair `k+1`。允许显示 hold 造成**连续重复**：折叠连续相同的 `P` 值 → `observed_norm`。判定：`observed_norm == [0,1,...,N-1]`（严格等于输入顺序），且每个 `k` 至少出现一次；任何 `INVALID`、顺序倒退/跳变 → FAIL。
- **Continuous 模式（可选）**：按固定 cadence 注入所有对（模拟 30 fps 相机 vs 60 fps 显示）；允许"未来得及显示就被更新的帧"被跳过（drop）。判定：`observed_norm` 是 `[0..N-1]` 的**严格递增子序列**、最后一帧等于 `N-1`（如场景要求"最终 latest 必须显示"），且任何帧不得出现 `INVALID`；丢弃的 k 记录为 `dropped`（预期内）而非 FAIL。具体期望接受规则写在场景 `sequence.expect: monotonic_subsequence`。
- （**后续阶段 S，v1 不适用**）伪彩/计算滞后：raw 区域是最新 raw 对，pseudo 区域可能来自更早完成计算的 pair；场景可设 `pseudo_lag_ok: true` 并检查 `j_P <= i` 且最终收敛到与 raw 同对。**不默认允许**错配超过场景规则。
- 附加检查（可选/按 profile）：`STATUS?`/`STATS?`（`rxL/rxR`、`paired`、`err` 位、`bus_err`）、`frame_tog/disp_acq/hold_slot`（防撕裂/帧中切槽）、`dbg_x/y` 与帧时序号一致性等。

### 4.6 诊断/观测（按需，不妨碍主判定）

- `uart_host_agent`：115200 8N1，复位后发 `STATUS?`/`STATS?`（可选 `PING`、`CLRSTAT`、`START`/`STOP`）；保存回复；与预期字段比对。它是可选的 bench 功能（agent 可关闭；由场景 `uart: true|false`）。
- 内部 probe（仅诊断/定位）：`dut.u_disp_out.dbg_de/hsync/vsync/x/y`、`disp_frame_tog`、`frame_mgr` 的 hold_* 等。
- 波形：默认不 dump（VCD 太大）；失败或 `--trace` 时只对窗口（如某显示帧附近 N µs）打开。日志/结果：stdout 事件 `SOCLINK_EVT {...}` 行 + job 目录文件。

### 4.7 性能与预算（先测量，不能靠猜）

- 预估：一个 640×480 DVP 帧（每相机 614k pclk 字节）对应 ~8.3 ms 仿真时间（74.25 MHz）；1080p 一显示帧 16.7 ms（2.475M 像素时钟）→ 每次 end-to-end 场景至少数十 ms 仿真时间 + 2 相机 + 全 SoC。Verilator 下还需实测（"性能标定"作为 M0 的第一个交付：空跑 1ms/10ms 仿真时间用多少秒 wall、cycle/s）。
- 优化杠杆（都不得改变频率关系/功能语义）：主抓取点用 TMDS 符号（不模拟 742.5 MHz 串行）；全帧逐像素比较在 C++/Verilator 内完成；仿真只 dump 摘要；必要时减少需要注入的 warm-up（不能跳过`CAM_WARMUP_FRAMES` 语义，除非明确标注 fast-warmup）；场景可限 N 对、设 `max_sim_time_ms`；SGM 先用 stub。**禁止静默降低验收**：任何 reduce 都写进结果 `warnings/limitations`。
- 超时：`max_sim_time_ms`（仿真时间上限，由 TB `$finish` 触发）与 `max_wall_s`（JobManager 杀进程）两层；两层都设成场景默认并可在结果里看到。

---

### 4.8 内存模型与 DDR3 IP 的等价性门（Gate E，Q2 跟进）

**背景**：Verilator 读不了加密 `ddr3_std`（P2 实测），link bench 需要可运行的 256-bit AXI 存储替身（`hwsim/ddr3_std_sim` 内部 AXI_RAM）。用 AXI_RAM 提速的前提是：**紫光 DDR3 Ctrler IP 的行为与 AXI_RAM 在被 SoC 使用的 AXI4 子集上“基本一致”**。本节把“基本一致”拆成可检查的条件与证据；**Gate E 通过前，AXI_RAM 结果只说明“AXI_RAM 模型下的 SoC 行为”，不等于 DDR3 IP 行为**。

**口径（v0.3）**：在 **SoC 实际合法流量**下，两者要满足 **(a) AXI4 事务级不可区分**（数据、响应、ID、顺序、接受/背压）**且 (b) 延迟分布接近**（按 §4.8.3，**不要求逐事务/逐周期完全相同**；DDR3 的刷新/训练等造成的分布形状需用 table/LFSR 复现）。**不要求**非法输入、越界地址等 AXI 定义域外行为一致（记录差异即可）；**不要求初始化时延相同**（DDR3 init 240.681 µs vs hwsim 可控短延迟）。

| 维度 | DDR3 IP 实测（P2，ModelSim，2026-12-22） | AXI_RAM 模型（`ddr3_std_sim`）要求 | 必须一致？ |
|---|---|---|---|
| 接口/位宽 | 256-bit 数据、32-bit WSTRB、30-bit 字节地址、8-bit ID、AW/W/B/AR/R 五通道 | 同 | ✅ |
| 合法 burst | INCR；AWLEN/ARLEN 0..255（实测 0..255 抽样全通过）；LEN+1 拍；RLAST 末拍 | 支持 0..255、INCR、len+1 拍、RLAST | ✅（SoC 实际 AWLEN∈{0,7,15}, ARLEN∈{0,7}） |
| SIZE/对齐 | size=5、32B 对齐正确；非对齐/size≠5 行为不标准（P2 A4/E5/E6） | SoC 合法流量只用 size=5 + 32B 对齐；模型对这些返回正确数据 | ✅（非法 size 不要求一致，out-of-scope） |
| 写字节使能 | WSTRB（全 1 / 全 0 / 单字节 / 半字 / 随机 / burst 掩码）正确处理 | 同 | ✅ |
| 通道独立性 | W 可先于 AW 被接受；AW/W 独立握手；B 背压（bvalid 保持）；每笔写恰一个 B、BID 回显 AWID、BRESP=OKAY | 同 | ✅ |
| 读通道 | rready 可在 burst 中拉低（rvalid 保持，P2 A9）；RID 回显；RRESP=OKAY；RLAST 末拍；4 笔 outstanding 读按序；同 ID 2 笔按序 | 同（≥4 笔 outstanding 按序；建议 ≥8 笔设计） | ✅ |
| ID/排序 | 8-bit ID 回显；0x00/0x01/0x11/0x21/0x31/0x41/0x50–0x54/0x61/0x62/0x71/0x7F/0x91/0xa1/0xb1/0xc1/0xe1..0xff 等实测；2–4 笔规模内同 ID/异 ID 均按序 | 同 | ✅（SoC 只用 0x11..0x71） |
| 数据完整性 | P2 全部测试数据逐拍一致 | 同 | ✅ |
| 地址空间 | 0..0x3FFFFFFF（1 GiB）；0x3FFFFFE0 起 len=7 跨顶的越界部分回绕到 0x0000（P2 LIM-12）；4KB 跨界线性；顶拍 0x3FFFFFE0 可用 | RAM 以 30-bit 字节地址实现（自然 1 GiB 回绕）→ 同；4KB 无特殊限制 | ✅（SoC 合法地址 <1 GiB 且不跨顶） |
| 延迟/背压时序 | 实测：128-beat 写 1328 ns（3084 MB/s）、读 1360 ns（3011 MB/s）@125MHz；单拍读 304 ns=38 cycles；16/256-beat 见 §4.8.2；awready/wready/rready 行为 P2 | **可调延迟分布**（§4.8.1）；按 §4.8.3 统计量容差匹配 DDR3 实测分布（median/mean/p95/min/max/吞吐） | **⚠ 要求接近（分布，非逐周期）** |
| 初始化/PHY | `pll_lock` etc @2.036 µs、`ddrphy_cpd_lock` @10.137 µs、`ddr_init_done` @240.681 µs（P2）；PHY 训练/刷新等 | hwsim 可控短延迟、`ddr_init_done` 上电后固定数周期拉高；`core_clk` 125 MHz 来自 ref_clk | ❌ 不要求（仅 init 时延差；link bench 的 init 时间不是 IP 行为结论） |
| 非法/不支持请求 | 非 INCR 被当 INCR、size≠5/非对齐被接受且 OKAY 但语义不标准；SLVERR/DECERR 未触发 | AXI_RAM 只需对合法 AXI 流量正确；对非法流量可严格/报错（记录差异） | ❌ 不要求（out-of-scope） |

**Gate E 的证据做法（M0b）**：
1. **证据源 1（已有）**：P2 `DDR3_AXI4_REPORT.md`（ModelSim、真实 IP + Micron）的 A1–A14 实测性质作为 DDR3 一侧的基准（§4.8 前表）。
2. **证据源 2（新增差分）**：把 P2 的 AXI BFM 流量脚本（**SoC-real 组合**：AWLEN 7/15、ARLEN 0/7、AWSIZE/ARSIZE 5、INCR、WSTRB 全 1、ID 0x11..0x71；**加 P2 A 系列抽样**：len 0..255、wstrb、背压、rready 拉低、4 笔 outstanding/同 ID、W-before-AW、顶地址/4KB 跨界）做成**同一份事务脚本**，分别灌给真实 `ddr3_std`（ModelSim、P2 环境）与 `hwsim/ddr3_std_sim`（AXI_RAM，Verilator/ModelSim 均可）。两侧记录**事务级 trace**：接受/拒绝、RID/BID、resp、读回数据哈希、拍数/RLAST、返回顺序，**以及每笔的时间戳（core_clk 周期）：AR/AW/W 握手沿、首个 R、末 R、B 握手沿**。
3. **判据 = 功能等价（§4.8 前表） + 延迟分布接近（§4.8.3）**，两者都满足 → Gate E 通过；差异清单与残差写入 `MEM_EQUIVALENCE.md`。

#### 4.8.1 AXI_RAM 的延迟模型（**可调**）

`hwsim/ddr3_std_sim` 是**我们自己写的 AXI4 从设备行为模型**（存储阵列 + AXI4 从通道逻辑 + 可编程延迟层），不用固定延迟的 `axi_ram` 黑盒当最终时序；因此**延迟分布完全可调**：

- **逐 class 参数**（按 读/写 × burst 长度/场景类 查表；class 例：`rd_len0`(single)、`rd_len7`、`rd_len15`、`rd_len127`、`rd_len255`、`wr_len0`、`wr_len7`、`wr_len15`、`wr_len255`、back-to-back、写后读同址）：
  - 读：`t_ar_r` = AR 握手 → 首个 R beat；`t_r_beat` = R beat 间隔（rready=1 时测量）；RLAST 位置；
  - 写：`t_w_b` = 最后一个 W beat 握手 → B；`t_aw_w` = AW 握手 → 首个 W 接受；`t_aw_ready` / `t_w_ready` / `t_ar_ready` = ready 在请求前/请求后的延迟分布（默认通常立即 ready，可带抖动）。
- **每类延迟的取值方式**（运行时加载 profile，不用重编译）：`fixed`（固定周期数）；`uniform[min,max]`；**`table/histogram`**（直接给经验分布样本/概率表，最贴近 DDR3 分布）；`lfsr jitter`（基准值 + 伪随机抖动，seed 固定可复现）。由 `lat_profile` JSON 驱动（schema `soclink/mem_latency/1`），例如：
  `{ "class":"rd_len0", "t_ar_r": {"dist":"table","values":[34,38,38,39,40,45,...]}, "t_r_beat": 1 }`。
- **默认 profile**：`bench/hwsim/profiles/lat_profile_v1.json`（M0b 拟合 DDR3 IP 实测得到）；启动 `+MEM_LAT_PROFILE=<file>` 指定；场景/runner 可换其它 profile（模拟不同刷新/负载状态）。另有 `MEM_LAT_JITTER_SEED`。
- 对仿真速度影响：延迟层只是计数器/查表等待（每事务几个至几十个 core_clk），开销可忽略；仿真时间会按真实延迟增长（不“抄近道”）。
- 另支持可选 ready/backpressure 分布（用于故障注入）；默认按 DDR3 实测的 ready 行为设置。

#### 4.8.2 延迟分布测量（M0b）

- 用 P2 的 AXI BFM（ModelSim，真实 `ddr3_std` + Micron 模型）跑**每 class 至少 32 笔**（burst 长类可 16–32 笔并标注 n）：记录 `t_ar_r / t_r_beat / t_w_b / t_aw_w / t_aw_ready / t_w_ready / t_ar_ready`（以 `core_clk` 周期计，取握手沿）。
- 代表性 class（SoC 实际使用 + P2 采样）：`rd_len0`（单发与 back-to-back）、`rd_len7`、`rd_len15`、`wr_len0`、`wr_len7`、`wr_len15`、`rd_len255`、`wr_len255`；另测“写后读同址”“4 笔 outstanding 读”下的分布（若差异显著，在 profile 中分 class）。
- Python 统计 `min / p05 / median / mean / p95 / max`、直方图与吞吐（beats/cycle）；输出 `latency_baseline.json` → 按分位数/经验分布构造 `lat_profile_v1.json` → 同一 BFM 对 `ddr3_std_sim` 重测 → `latency_ram.json` → `MEM_EQUIVALENCE.md` 的延迟分布对照表（DDR3 vs AXI_RAM：n、median、mean、p95、max、吞吐）。
- **已有初步数据点（P2；仅作起点，不是分布结论）**：单拍读 AR→首 R = **304 ns = 38 core_clk**；128-beat 写/读 task wall 1328 ns / 1360 ns（≈166/170 周期，含握手）；16-beat 写 248 ns / 读 480 ns；256-beat 写 2576 ns / 读 2384 ns。它们是 task wall time、单次样本，含发命令/收尾开销；M0b 用统一 BFM + 时间戳测真实分布。

#### 4.8.3 Gate E 延迟分布判定（草案容差；M0b 基线出来后可按实测微调并报你确认）

每个 class（同一 BFM 序列，DDR3 IP vs AXI_RAM）：
1. **中心**：`median` 偏差 ≤ max(2 core_clk, 10%)；`mean` 偏差 ≤ max(2 core_clk, 10%)；
2. **尾部**：`p95` 偏差 ≤ 20%（或 ≤ 4 core_clk，取大者）；
3. **范围**：不得系统性偏快 —— AXI_RAM 的 `min` ≥ DDR3 的 `min` − 2 周期，`max` ≥ DDR3 的 `p95` × 0.8；
4. **吞吐**：长 burst（len≥127）的 beats/cycle 与 DDR3 差值 ≤ 10%（128/256-beat 写/读）；
5. **形态**：若 DDR3 侧呈双峰/长尾（如刷新），AXI_RAM 用 `table` 复现至少两个众数或长尾（p95 以上概率）；无法复现则记 residual（KS 距离/最大 CDF 差）并在报告中量化；
6. **样本量**：每 class n≥32（长 burst 类 n≥16 可接受，标注 n）；
7. 任一 class 未满足 → Gate E 不通过：调 profile 重来，或回来讨论（ModelSim+DDR3 / 缩小结论范围 / 你书面同意“延迟分布近似”标注）。

**待你确认**：以上容差是否接受？（可在 M0b 拿到 DDR3 实测分布后，根据噪声/样本量微调；若要求更严，如逐 class KS 检验 p>0.05，需要更多样本与更多 ModelSim 仿真时间。）

> v0.3 注：Q2 已按你第二次意见更新——**延迟分布也必须接近**；实现方式见 §4.8.1–4.8.3（AXI_RAM 延迟可调；M0b 先测 DDR3 分布再拟合并复测）。唯一待确认是 §4.8.3 的容差数值草案。

## 5. 场景与结果数据模型

### 5.1 场景（YAML/JSON，`scenarios/*.yaml`，schema `soclink/scenario/1`）

```yaml
schema: soclink/scenario/1
name: e2e_raw_3pairs
description: 3 对不同左右图经 DVP→RAW→HDMI 的端到端顺序/数据校验（RAW 通路）
profile: raw_axiram            # 见 §4.1
feed_mode: step                # step | continuous
inputs:
  left:  [assets/left_A.png, assets/left_B.png, assets/left_C.png]   # 均 640x480
  right: [assets/right_A.png, assets/right_B.png, assets/right_C.png]
  convert: {rgb565: "msb_truncate", dvp_byte_order: "hi_first"}     # 固定语义，可显式写
cameras:
  pclk_hz: 74250000
  warmup_frames: 10            # 内容帧前自动补的 DVP 空帧
  blanking: {hblank_px: 16, vblank_lines: 4}
checks:
  hdmi_regions: {raw_left: true, raw_right: true, pseudo: "black"}  # M1: pseudo 期望黑
  sequence: {mode: "strict_sequence", collapse_repeats: true}
  uart: {enabled: true, expect_status_ok: true, expect_err: 0}
  timing: {h_total: 2200, v_total: 1125, active_w: 1920, active_h: 1080}
limits: {max_sim_time_ms: 200, max_wall_s: 3600}
options: {dump_frames: false, trace: false}
```

规则：
- `profile` 决定 DUT/内存/SGM 替身（§4.1）与需要的 golden；
- `inputs.*` 顺序即期望对顺序；`step` 模式默认；`continuous` 模式需要显式 `sequence.expect: monotonic_subsequence`（可选允许 drop 的说明）；
- 任何场景的缺省检查（三区域像素逐像素、黑区全黑、帧时序、无错误）不能被场景关闭，只能加；
- 场景与资产有 SHA-256，写入 job manifest；修改图片无需重编译 bench。

### 5.2 结果（`jobs/<job_id>/result.json`，schema `soclink/result/1`）

```json
{
  "schema": "soclink/result/1",
  "job_id": "20261223-153012-7f3a",
  "scenario": "e2e_raw_3pairs",
  "profile": "raw_axiram",
  "mem": {"model": "axi_ram", "equiv": "pending", "ref": "MEM_EQUIVALENCE.md", "latency_profile": "lat_profile_v1", "latency_ok": false},
  "status": "passed",                 // passed | failed | error | cancelled | timeout
  "verdict": "PASS",                  // PASS | FAIL | ERROR | TIMEOUT | CANCELLED（摘要；status 更细）
  "summary": "3 pairs displayed in order; all region pixels bit-exact; 0 mismatches; no errors",
  "build": {"verilator": "5.020", "profile_hash": "ab12…", "cache_hit": true, "wall_s": 0},
  "sim": {"wall_s": 123.4, "sim_time_end_ns": 198765432, "seed": 20261223},
  "sequence": {
     "expected": ["left_A/right_A", "left_B/right_B", "left_C/right_C"],
     "observed": ["A", "A", "B", "B", "C"],    // 每显示帧的合法对（含重复，供审计）
     "observed_normalized": ["A", "B", "C"],
     "dropped": [], "ok": true
  },
  "frames": [
    {"display_frame": 12, "sim_time_ns": 145000000, "pair": "A", "verdict": "pass",
     "regions": {"left": {"mismatches": 0, "crc32": "9a1c2b3d"},
                 "right": {"mismatches": 0, "crc32": "1b2c3d4e"},
                 "pseudo": {"expected": "black", "mismatches": 0}},
     "black_region_mismatches": 0}
  ],
  "checks": [
    {"id": "hdmi.frame_region.decode", "ok": true, "detail": "..."},
    {"id": "hdmi.sequence.strict", "ok": true, "detail": "..."},
    {"id": "uart.status.err_zero", "ok": true, "detail": "OK STATUS ..."}
  ],
  "counters": {"rxL": 3, "rxR": 3, "paired": 3, "bus_err": 0},
  "warnings": ["..."],
  "artifacts": {"sim_log": "sim.log", "result": "result.json", "preview": null}
}
```

- 判定：`status=passed` 当且仅当 `frames` 中无 FAIL、`sequence.ok=true`、所有 `checks[].ok=true`；缺帧/超时/错误→ `failed/error/timeout` 并带 `fail_class` 与最小复现信息。
- 字段**只增不改**；新增可选字段/检查在 `schema` 次版本里说明；旧工具/agent 可忽略未知字段。
- **内存模型标注（Gate E）**：`result.mem.equiv` 为 `pending` 时，结论范围仅为 AXI_RAM 模型；`verified` 需指向 `MEM_EQUIVALENCE.md` 的 Gate E 证据（功能等价 + 延迟分布接近）。`result.mem.latency_profile` 记录所用延迟 profile，`latency_ok` 为 §4.8.3 判定结果。

---

## 6. MCP 接口设计（集成进 DSH harness）

### 6.1 集成方式（配置式 bundle，不写 Host/Client 代码）

- 目录：`hw/soc/sim/link/harness_bundle/`
  - `package.json`：`name: "@local/soclink-mcp"`（唯一名、`private: true`）、`dsh.bundle.patch: ./cordis.patch.yml`、`files` 含 patch/locale/docs/icon（按 DSH bundle 模板；纯配置 bundle 不需要 Host/Client 入口文件）。
  - `cordis.patch.yml`：
    ```yaml
    - insert:
        - id: soclink-mcp
          name: '@deepseek-ai/dsh-mcp-client'
          config:
            serverName: soclink
            transport: stdio
            command: 'C:/Users/iseealurt/AppData/Local/Programs/Python/Python39/python.exe'
            args: ['-u', '-m', 'soclink.mcp_server']
            cwd: 'E:/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/runner'
            env:
              PYTHONPATH: 'E:/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/runner'
              SOCLINK_ROOT: 'E:/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link'
              PYTHONIOENCODING: 'utf-8'
            toolCallTimeoutMs: 3600000      # 1h：link_run(wait=true)/link_wait 可在 server 端长时间阻塞
            startupTimeoutMs: 30000
            failOnStartupError: true
    ```
- 由 `@deepseek-ai/dsh-mcp-client` 桥接后工具名为 **`mcp__soclink__<tool>`**（DSH 文档/已安装包 README 确认的命名规则）。stdio：DSH 先起一个临时 probe 进程做 `initialize + tools/list`，再起服务进程——所以 **probe 必须是无副作用的**（只握手/列工具，不能触发构建）。作业状态在服务进程的内存 + `artifacts/jobs/` 持久化；服务进程随 DSH 退出而终止（运行中的 job 被取消并标 `cancelled`）。
- MCP server 的 `initialize` 返回 `instructions`（会进入系统提示），写清用法（例："Use mcp__soclink__link_run with a scenario name; it blocks until the run finishes. Never use shell sleep loops; if it returns `running`, call link_wait. Details: link_result / link_explain_failure."）。
- 安装/启用：需要你评审同意后，用 `plugin_manager install_bundle(<bundle path>)`（或 DSH 的 bundle 安装流程）并让配置生效；这会写 `desktop` profile。此前不改变 harness。
- **为什么 stdio 而不是常驻 HTTP**：零端口/零手动守护进程；随 DSH 生命周期；一次 install 后 agent 直接见工具。可保留 `streamable-http` 作为 CI/多客户端模式（同一 server 加 `--http` 即可，同一核心）。

### 6.2 工具清单（v1）

> 所有工具返回：第一个 `text` block 是人类可读摘要（≤~2 KB），并带 `structuredContent`（JSON，符合 `soclink/result/1` 的摘要子集）；完整内容通过 `link_result`/文件读取。所有错误用 MCP `isError`（带 `error.code`/`message`），**不伪造成功**。所有工具的输入/输出有 JSON Schema（由类型生成）。

| 工具（raw name） | 用途 | 关键参数 | 返回 |
|---|---|---|---|
| `link_health` | 快速健康检查（不构建） | — | `{ok, server_version, schema, wsl_ok, verilator_version, python, disk_free_gb, build_cache[], active_job}` |
| `link_list_profiles` | 列出 profile、是否需要 hwsim/SGM、build 是否新鲜 | — | `[{name, description, built, build_hash, last_build_s}]` |
| `link_list_scenarios` | 列出场景（名称/描述/profile/输入图数/默认超时） | — | `[{name, description, profile, pairs, feed_mode}]` |
| `link_validate_images` | 预检图片：存在/可解码/640×480/同侧唯一性/哈希 | `paths[]` | `{ok, items:[{path, w,h, sha256}], errors[]}` |
| **`link_run`** | **启动一次场景运行**（默认阻塞） | `scenario?: string`, `spec?: object`（内联场景，同 schema）, `wait?: boolean=true`, `timeout_s?: number`（默认取场景 `limits.max_wall_s`，封顶 3600）, `seed?: number`, `dump_frames?: boolean` | 若 `wait`: 到终态 → `{job_id,status,verdict,summary, sequence_ok, frames_count, artifacts}`；超时仍运行 → `{job_id,status:"running",stage,progress,timeout:true}`（可接 `link_wait`）；`wait=false`: `{job_id,status:"queued"|"building"|"running"}` |
| **`link_wait`** | **server 端阻塞等待**已有 job 到终态或超时（事件驱动，不忙轮询） | `job_id`, `timeout_s?: number=240`（≤3600） | 同 `link_run` 的终态/超时返回 |
| `link_status` | 即时快照（非阻塞） | `job_id` | `{job_id,status,stage,progress:{elapsed_s, sim_time_ns?, frames_seen, phase}, started_at, ...}` |
| `link_result` | 取结构化结果 | `job_id`, `detail?: "summary"|"full"` | `result.json`（summary 为摘要；full 含 frames/checks 明细）；未完成→ `{state:"running"}` 或错误 |
| `link_log` | 取有界日志尾部 | `job_id`, `max_bytes?: 8192` | `{text, truncated, path}` |
| `link_cancel` | 取消运行（终止 WSL 子进程树） | `job_id` | `{job_id,status:"cancelled"}` / 终态（幂等） |
| `link_list_jobs` | 最近 job 列表 | `limit?: 20`, `status?: ...` | `[{job_id,scenario,profile,status,verdict,wall_s,created_at}]` |
| `link_preview`（可选，后做） | 某显示帧某区域/合成画面的 PNG（MCP image content），供人工目检 | `job_id`, `frame?: number`（default 最后失败帧）, `surface?: "composite"|"left"|"right"|"pseudo"` | image block + 文本摘要 |
| `link_explain_failure`（可选） | 对 failed job 给出最小诊断（错在哪个 region/像素/帧/序列；日志摘录） | `job_id` | `{fail_class, first_mismatch, hints[], log_tail}` |

（工具总数约 11–13；`eager` 加载即可，不必 on-demand。）

### 6.3 等待语义（"不再用 PowerShell 等"的关键）

- **server 端阻塞**：`link_run(wait=true)` 在 JobManager 的 `Condition/Event` 上等待；`link_wait` 同样。没有 `while … Start-Sleep`。
- **超时不是失败**：`link_wait` 超时只返回 `status`（仍 running），job 继续；agent 可再 `link_wait`。`link_run` 的 `timeout_s` 默认场景 wall 上限。
- **工具调用超时**：DSH 的 `toolCallTimeoutMs` 配 3600000（1 h）；若运行可能更长，用 `wait=false` + 多次 `link_wait(timeout_s≤300)`（每次仍在 server 内等，非 shell sleep）。DSH 若取消工具调用（`notifications/cancelled`），server 只结束本次 wait，**不**杀 job（除非显式 `link_cancel`）。
- **进度**：`link_status` 随时可查（stage/progress/frames_seen）；可选向 MCP 发 `notifications/progress`（若 SDK/DSH 支持；非正确性依赖）。
- **并发**：同一时间默认最多 1 个仿真 job（WSL 资源）；其余 `queued`；构建（首次）单独串行；`link_cancel` 幂等；JobManager 在超时/取消时杀掉 WSL 进程树。

### 6.4 错误模型 / 安全

- 参数错（未知 scenario、图片尺寸错/不存在、图片不唯一、超时值超限）→ `isError` + `{code:"BAD_REQUEST", message, details}`；不启动 job。
- 运行失败分类：`BUILD_ERROR`、`SIM_CRASH`、`SIM_TIMEOUT`、`SIM_ASSERT`、`NO_FRAMES`、`PIXEL_MISMATCH`、`SEQUENCE_ERROR`、`STALE_FRAME`/`MIXED_FRAME`、`UART_ERROR`、`CANCELLED`；`result.json` 总有 `fail_class`。
- 安全：stdio，无网络端口；只读输入资产，构建/产物只写 `hw/soc/sim/link/artifacts` 与 WSL `~/sgm_sim/link/`；不接受任意命令（场景里的路径限定在 `assets/`/给定白名单）；job wall 超时 + 大小上限；日志截断。
- 资源/清理：保留最近 N 个 jobs（默认 30）与最后若干失败；旧 artifacts 清理；构建缓存按哈希保留。

### 6.5 典型 agent 流程（示例）

```
# 正常（一次调用拿到结果，无需任何 shell 等待）
mcp__soclink__link_run {"scenario":"e2e_raw_3pairs"}
→ [{text:"PASS — 3 pairs in order ..."}, structuredContent:{job_id,status:"passed",verdict:"PASS",sequence_ok:true,...}]

# 长任务/需要自己控制等待粒度
mcp__soclink__link_run {"scenario":"e2e_full_rtl_1pair","wait":false}
→ {job_id:"20261223-160100-ab12", status:"running"}
mcp__soclink__link_wait {"job_id":"20261223-160100-ab12","timeout_s":300}
→ {status:"running", progress:{...}}      # 仅当超时才返回；不是失败
mcp__soclink__link_wait {"job_id":"20261223-160100-ab12","timeout_s":300}
→ {status:"passed", verdict:"PASS", ...}
```

---

## 7. 复用与持续升级

- **加图片**：往 `assets/` 放 PNG，改场景列表或新建 scenario；无需改 RTL/bench/重编译（只重算该图 golden）。
- **加场景**：新 YAML；runner 校验 schema；`link_list_scenarios` 自动出现。
- **加检查器**：bench 里每个 checker 产出一行 `CHECK <id> PASS/FAIL` + 细节（稳定 ID）；runner/结果 schema 收录为 `checks[]`；新增 check 是纯增量（旧场景默认仍跑全部 checker；可按场景 `checks` 开关，但默认安全项不可关）。
- **加 profile**：新增 `hwsim` 替身 + profile 注册项（filelist/profile hash 变化触发重编译）；bench top 不重复。新 profile 必须声明它验证/不验证什么。
- **接口兼容**：工具签名只增不改（新参数可选、有默认）；`soclink/result/1`、`scenario/1` 版本号；破坏性变更升 major 并保留旧字段 ≥1 版本；MCP 工具名 `mcp__soclink__*` 稳定。
- **回归**：`python -m soclink regress` 顺序跑场景集并汇总 `regression/<date>.json`（后续 CI/每次 RTL 变更后由 agent 调 `link_run` 列表）；失败保留 artifacts（仿真日志、首错像素、可选 PNG）。
- **文档**：`README.md`（使用）+ `SPEC.md`（本设计）+ `CHANGELOG.md`；每次场景/golden 变化记录来源图哈希与 RTL 版本。

---

## 8. 里程碑（v0.3）

| 里程碑 | 内容 | 验收/门 |
|---|---|---|
| **M0a** 基础设施 + 性能标定 | `hwsim`：ddr3_std_sim（AXI4 RAM）、PLL、GTP 原语/OSERDES 行为、sgm idle stub、SCCB ACK、DVP camera agent、UART host、TMDS sink 骨架；Verilator 能编译真实 `soc_top`；上电/初始化到 `STATUS?` 可回；空跑测 wall/sim 速度；**MCP server + bundle + link_run/wait 最小链路（boot_check 场景）** | `link_health`、`link_run boot_check` PASS；标定数据写入；无 shell 等待 |
| **M0b** Gate E（Q2 内存等价性） | 按 §4.8：① P2 实测基准 + 同一 BFM 流量脚本的 DDR3-IP（ModelSim）vs AXI_RAM 差分 trace 比对（功能，事务级）；② **延迟分布测量（§4.8.2，每 class n≥32）→ `lat_profile_v1.json` → AXI_RAM 复测 → 按 §4.8.3 容差判定**；产出 `MEM_EQUIVALENCE.md`（功能 + 延迟分布对照 + 差异/PASS-FAIL） | **Gate E**：合法 SoC 流量事务级等价 **且** 延迟分布接近（§4.8.3）→ 通过（AXI_RAM 可作正式结论底座）；否则记录差异并回到讨论（ModelSim+DDR3 或缩小结论） |
| **M1** 基础数据链路（**v1 验收**） | DVP 两路注入图片 → RAW → frame_mgr → display → TMDS 符号捕获 → 整帧重建；`e2e_raw_3pairs`（step） | **Gate G-link-1**：默认场景 PASS —— 3 对图，左/右 RAW 区域逐像素一致，顺序严格 `[A,B,C]`（折叠重复后），其余像素（含伪彩区）黑，无错误状态；前提 Gate E 通过或标注 pending |
| **M2** 平台加固（持续） | continuous 模式、故障注入（DVP 坏帧/背压）、可选 pin 级串行 TMDS 短窗、PNG 预览、`link_explain_failure`、回归清单、文档 | 回归集稳定；扩展项有 results/文档 |
| **后续阶段 S**（不在 v1） | SGM 算法验证：`full_stub`→`full_rtl`、pseudo golden/滞后、rect 等 | 另行立项/验收；见附录 S |

> 每个里程碑结束都更新 `README.md`、场景/结果 schema 说明与 `SIM_PLAN`/`hw/soc/README` 状态。v1 验收 = M0a + M0b + M1（M2 持续）。

---

## 9. 风险与待讨论项（v0.3）

**风险（设计已考虑，实现时先验证）**
1. **Verilator 全 SoC 仿真速度未知**：1080p 帧 2.475M 像素时钟、DVP 614k 字节/帧/相机；先做 M0a 的性能标定；若过慢 → 按 §4.7 杠杆（TMDS 符号 tap、不 dump 全帧、idle stub、限帧数），极限时再讨论是否缩短 blanking 的“仿真 profile”（须明确标注、不算 1080p60 时序签核）。**任何降级都写报告，不静默。**
2. **hwsim 替身工作量**：v1 = `ddr3_std_sim`（AXI4 RAM + 锁相/初始化信号）、`soc_pll_*`、GTP 原语/OSERDES 行为、sgm idle stub、SCCB ACK、DVP agent、UART host、TMDS sink；`soc_top` 其余 RTL 不动。SGM 后续阶段的 stub/RTL/RAM/LUT 见附录 S。
3. **Gate E（Q2）未过**：`MEM_EQUIVALENCE.md` 出来前 AXI_RAM 结果标 `pending`；Gate E 现在同时要求功能等价 + **延迟分布接近**（§4.8.3；需额外 ModelSim 采样时间，每 class ≥32 笔 + profile 迭代）。若不通过，讨论替代（ModelSim+DDR3 端到端 / 缩小结论范围 / 等待修复）。
4. **X / 二值与复位**：Verilator 是二值仿真，不存在 X；依赖复位 + golden + 协议断言；若需 X 检查另用 iverilog/ModelSim（本 bench 不承诺）。
5. **图像“顺序”的可观测性**：同侧若有两幅完全相同的图，顺序不可从内容区分 → runner 直接拒绝并提示（数据约束，不是缺陷）。
6. **DVP warm-up 10 帧 & SCCB 初始化耗时**：场景自动补 warm-up；SCCB 可能较慢（可仿真加速），需实测。
7. **工具调用时长**：DSH 默认 60 s；bundle 已调大 `toolCallTimeoutMs` 并用阻塞 `link_wait`；若 host 对单工具调用另有上限，用 `wait=false` + 多次 `link_wait` 兜底（设计兼容）。

**仍待确认 / 讨论**
- **Q2 容差细节（唯一未定项）**：已按你的意见把**延迟分布接近**纳入 Gate E（§4.8.1–§4.8.3）；请确认容差草案（median/mean ±max(2clk,10%)、p95 ±20%、min/max 不偏快、吞吐 ±10%、每 class n≥32）是否可接受，M0b 测得 DDR3 基线后可按实际微调。其余 Q2 口径（合法 SoC 流量事务级等价 + 延迟分布接近；非法/越界/init 时延只记差异；`pending` 标注→Gate E 通过后正式）已按你两次意见定稿。
- 默认 3 对图 / 默认场景 `e2e_raw_3pairs`（Q6 已原则同意，如有偏好可改）。
- v1 完成后是否立刻进入附录 S（SGM 算法验证）由你排期。

---

## 附录 S：后续阶段（SGM 算法验证）预留设计（不在 v1）

> Q1 决定：SGM 算法验证在后续阶段单独进行。本附录只记录预留接口，避免以后推倒重来；**不属于 v1 验收**。

- **profiles**：`full_stub`（`sgm_axil_top` 的确定性 stub + 真实 rect / sgm_in_dma / sgm_bridge / pseudo_writer + 帧管理；pseudo golden 由 stub 公式与输入图在 Python 侧计算）；`full_rtl`（真实 `sgm_axil_top` 核 + 真实其余；需要 Pango RAM/`sgm_fifo_in/out` 行为模型、LUT 注入、SGM 参考 golden）。可再选 `ddr3_modelsim`（ModelSim 真实 DDR3 端到端，慢）。
- **bench 复用**：同一 tb/DVP/TMDS/UART/MCP/场景/结果框架；v1 的 `raw_axiram` 场景不变。新增：pseudo 区域 golden 匹配（`j_P`），pseudo 滞后规则（`pseudo_lag_ok`：raw 是最新，pseudo 可能为更早完成的 pair；检查 `j_P <= i` 且最终收敛），LUT 加载路径，SGM CSR 配置/启动，rect 中间结果（可选内存检查），`SGM=STUB` 的确定性输出。
- **验收（后续另定）**：至少 2 对图含 pseudo 区域逐像素对照 golden、pseudo 与 raw 对一致性/滞后规则符合、`rect`/`sgm_*` 计数/无错误；真实 SGM RTL 至少 1 对（或如实记录资源/时间未完成）。golden 复用 P1 的 `cocotb/lib`（jet32/golden/tmds_ref）等。
- **不要**在 v1 里宣称以上已通过。

---

*（v0.2，2026-12-23 评审后修订；待确认 Q2 口径后定稿。评审意见回来后更新版本并在实现前再确认。）*
