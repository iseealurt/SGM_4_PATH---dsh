# M0a — SoC Link Bench 基础设施 / 性能标定报告

日期：2026-12-23；状态：**PASS**（M0a 完成；Gate E 未做，`mem.equiv=pending`）。
关联规格：[SPEC.md](../link/SPEC.md) v0.3（§4.8 Gate E、§8 里程碑）。

## 1. 目标（M0a）

Verilator 编译真实 `soc_top`（不改 RTL）+ hwsim 同名替身；上电/初始化到 UART 命令壳可回；测 wall/sim 速度；MCP server + bundle + `link_run/wait` 最小闭环可用。

## 2. 已实现

| 文件 | 说明 |
|---|---|
| `hw/soc/sim/link/bench/hwsim/ddr3_std_sim.sv` | 同名 `ddr3_std` 行为替身：`core_clk=ref_clk`、locks/`ddr_init_done`（64 ref_clk after reset）、AXI4 从口→`axi_ram`（16 MiB：addr[23:0]、256-bit、WSTRB 32、ID 8、PIPELINE_OUTPUT=1）；DRAM/debug tie-off |
| `hw/soc/sim/link/bench/hwsim/soc_pll_sim.sv` | `soc_pll_sys`（100/62.5 MHz）、`soc_pll_disp`（148.5 MHz；742.5 MHz 默认 gated，`+KEEP_SERIAL_CLK`） |
| `hw/soc/sim/link/bench/hwsim/gtp_prims_sim.sv` | `GTP_INBUFDS` / `GTP_CLKBUFG` 最小行为 |
| `hw/soc/sim/link/bench/hwsim/outputserdes_sim.sv` | `outputserdes` 桩（M1 在 `pdataoutraw` 做 TMDS 符号级抓取；pin 级串行后续） |
| `hw/soc/sim/link/bench/hwsim/sgm_axil_top_stub.sv` | `sgm_axil_top` idle stub（同参数/端口；应答 AXI-Lite OKAY/0；无算法输出） |
| `hw/soc/sim/link/bench/tb_soc_link.sv` | M0a bench：125 MHz ref（差分对伪）、27 MHz free_clk、复位、相机/TMDS/DRAM 引脚、UART host（115200 8N1）、PING/STATUS 检查、看门狗 |
| `hw/soc/sim/link/bench/build_verilator.sh` | Verilator 5.020 构建脚本（RTL + verilog-axi + hwsim + TB；`--binary --timing`） |
| `hw/soc/sim/link/runner/soclink/*` | Python 运行器：`build.py`（hash 缓存构建）、`jobs.py`（队列/worker/阻塞等待/取消/持久化结果）、`scenario.py`、`mcp_server.py`（MCP stdio JSON-RPC）、`cli.py` |
| `hw/soc/sim/link/scenarios/boot_check.yaml` | M0a 场景 |
| `hw/soc/sim/link/harness_bundle/` | DSH config-only bundle `@local/soclink-mcp`（→ `@deepseek-ai/dsh-mcp-client` stdio `serverName=soclink`，`toolCallTimeoutMs=3600000`）；已 `install_bundle`、`application: applied` |

说明：为让 Verilator 可编译，file-list 用 hwsim 同名模块替换加密/厂商原语（`ddr3_std`、`soc_pll_*`、`outputserdes`、`sgm_axil_top`、`GTP_*`）；`soc_top.sv` 与其它 RTL 未改。`third_party/verilog-axi/rtl` 的 `axi_interconnect`/`axi_crossbar*`/`axi_register`/`arbiter`/`priority_encoder`/`axi_ram` 原样使用。

## 3. 验证结果（实测）

### 3.1 Verilator 构建

- `verilator --binary --timing --top-module tb_soc_link -Wno-fatal -Wno-lint -Wno-style -j 4 --timescale 1ns/1ps ...` → **rc=0**（第一次即通过）。
- 冷构建（源码 hash `5e79677837ec…`）：**9.38 s**（WSL root 下 `--Mdir`）；缓存命中时 0 s。
- 产物：`/root/sgm_sim/link/build/<hash12>/obj/Vtb_soc_link`。

### 3.2 `boot_check` 仿真（job `20261223-155955-1fd5`）

日志（`artifacts/jobs/20261223-155955-1fd5/sim.log`）摘录：

```
SOCLINK_BOOT t=21000000 ps
SOCLINK_BOOT pll_sys_lock=1 pll_disp_lock=1 ddr_init_done=1
SOCLINK_BOOT led=0111
SOCLINK_BOOT ddrphy_cpd_lock=1 ddr_pll_lock=1
CHECK boot_locks PASS
SOCLINK_UART_RX "OK PONG
"
CHECK boot_uart_ping PASS
SOCLINK_UART_STATUS_RX "OK STATUS run=1 i"
CHECK boot_status_reply PASS
SOCLINK_M0A_DONE errors=0 at 4223083000
```

- `boot_locks` PASS：PLL 锁、`ddr_init_done`（hwsim 短延迟）、`led=0111`。
- `boot_uart_ping` PASS：115200 8N1 `PING\r\n` → `OK PONG`。
- `boot_status_reply` PASS：`STATUS?\r\n` → `OK STATUS ...` 前缀（等待窗 1.4 ms；完整 STATUS 行约 10 ms@115200，本场景未等完整行——M1 将用更好的 UART 收帧）。
- `SOCLINK_M0A_DONE errors=0`。
- 结果 `result.json`：`status=passed, verdict=PASS, checks=[boot_locks, boot_uart_ping, boot_status_reply], mem={model:axi_ram, equiv:pending, ...}, warnings=[mem_model pending]`。

### 3.3 MCP / harness 集成（实际调用）

- `plugin_manager install_bundle` → `@local/soclink-mcp` enabled，`application: applied`；`cordis_inspect Config.listConfigs` 显示 `include:soclink-mcp`（`@deepseek-ai/dsh-mcp-client`）。
- harness 实际工具调用成功：
  - `mcp__soclink__link_list_scenarios` → `scenarios: boot_check`
  - `mcp__soclink__link_health` → 返回 root/WSL/verilator 5.020/源码 hash
  - `mcp__soclink__link_run {"scenario":"boot_check"}` → `PASS job=20261223-155848-864f ...`（约 5–9 s 内阻塞返回；后续一次 job 的 sim wall 4.38 s / 9.01 s）
  - `mcp__soclink__link_result {"job_id":"20261223-155848-864f"}` → `PASS: ...`
- 直接 stdio JSON-RPC 自测（initialize/tools/list/tools/call）通过（protocolVersion echo 2026-07-28；10 个工具）。
- server 的 `instructions` 已写入 DSH prompt：让后续 agent 用 `link_run(...)` 阻塞等待，禁止 shell sleep/轮询。

### 3.4 性能标定（粗测）

| 观测 | 仿真时间 | wall | 速率 |
|---|---:|---:|---:|
| boot_check（PING，旧版） | 2.0418 ms | 4.38 s | 0.466 ms/s |
| boot_check（PING+STATUS 前缀） | 4.2231 ms | 9.01 s | 0.469 ms/s |
| 首次冷构建 | — | 15.94 s（第一次）/ 9.38 s（缓存清后） | — |

粗估（仅 boot 级负载；M1 会再标定）：1080p 一帧（16.667 ms 仿真）≈ 35.5 s wall；DVP 一帧 640×480（64 万字节 pclk，@74.25 MHz = 8.27 ms 仿真）≈ 17.6 s wall。若真实 M1 负载相近，3 对图端到端约 2–3 分钟量级，符合“MCP 阻塞等待”的使用方式；若明显不同按 SPEC §4.7 处理，不静默降级。

## 4. 限制 / 未做

- **Gate E 未做**：`ddr3_std_sim` 只是 `axi_ram` 功能替身，无延迟分布模型；`result.mem.equiv=pending`。M0b 将用 ModelSim 对真实 `ddr3_std` 做延迟分布特征描绘（每 class ≥32 笔），再把可调延迟层加到 `ddr3_std_sim` 拟合并复测（SPEC §4.8）。延迟容差参数须在 ModelSim 实测后定稿。
- 相机/SCCB/TMDS 捕获/DVP 帧流未做（M1）。
- `boot_check` 的 STATUS reply 只收前缀（见 §3.2）。
- hwsim 简化项：16 MiB 地址窗、锁/init 短延迟、`sgm_axil_top` idle stub、TMDS 输出 pin 级未模型化、`soc_pll_disp` 742.5 MHz gated。
- Verilator 二值仿真（无 X）。

## 5. 下一步

1. **M0b**：`tb_p2_ddr3_*` 环境上新增延迟特征 TB（AR/AW/W/R/B 握手沿时间戳、per-class ≥32 笔：rd/wr × len 0/7/15/255 等）→ `latency_baseline.json` → `lat_profile_v1.json` → `ddr3_std_sim` 延迟层 → 复测 → `MEM_EQUIVALENCE.md`。
2. **M1**：DVP 相机 agent（左右，pclk/vref/href/din，10 帧 warm-up）、SCCB ACK、图像→RGB565→帧流、TMDS 符号捕获/整帧重建（左/右 RAW 区域、黑区），`e2e_raw_3pairs`；`result` 记录帧/顺序/逐像素/黑区/时序。

*(证据：`hw/soc/sim/link/artifacts/jobs/20261223-155955-1fd5/{result.json,sim.log,job.json}`；完整工具输出见本会话。)*
