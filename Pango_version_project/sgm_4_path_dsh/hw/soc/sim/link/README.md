# SoC Link Bench (`soclink`) — v1 基础数据链路验证平台

设计规格（先看这个）：[SPEC.md](SPEC.md)。当前状态（2026-12-23）：**M0a 完成、M0b/Gate E PASS（测量范围内）、M1 `e2e_raw_3pairs` PASS** —— 摄像头双路 DVP 图像 → RAW → HDMI RAW 区域端到端逐像素/顺序验证通过（3 对图）；MCP 已集成。详见 [M1_RAW_E2E_REPORT.md](../reports/M1_RAW_E2E_REPORT.md) 与 [MEM_EQUIVALENCE.md](mem_equiv/MEM_EQUIVALENCE.md)。

## 现在能做什么

- `mcp__soclink__link_run({"scenario": "boot_check"})` → 在 server 端阻塞等仿真结束，返回结构化结果（`PASS` / checks / 日志路径）。**不需要 PowerShell 等待**。
- `mcp__soclink__link_list_scenarios` / `link_health` / `link_wait` / `link_status` / `link_result` / `link_log` / `link_cancel` / `link_list_jobs` / `link_list_profiles` 可用。
- 人类/CI：`python -m soclink.cli run boot_check`（在 `runner/` 目录下）。

## 当前 `boot_check` 场景（M0a）

真实 `hw/soc/rtl/soc_top.sv`（**未改 RTL**）+ `bench/hwsim/` 同名仿真替身，在 Verilator 5.020 编译并运行：

1. 上电/复位 → `pll_sys_lock=1`、`pll_disp_lock=1`、`ddr_init_done=1`（`led=0111`）；`boot_locks` PASS。
2. TB 通过 `uart_rxd` 以 115200 8N1 发 `PING\r\n`，`uart_txd` 收到 `OK PONG`；`boot_uart_ping` PASS。
3. 发 `STATUS?\r\n`，收到 `OK STATUS ...` 前缀（reply 很长，boot_check 只等 1.4 ms，未收完整行）；`boot_status_reply` PASS。

最近一次结果（`artifacts/jobs/20261223-155955-1fd5/result.json`）：PASS，3 checks；仿真 4.223 ms（wall 9.01 s）；Verilator 构建 ~9 s（源码 hash 5e79677837ec）。

## 目录

```
link/
  SPEC.md                    设计规格 v0.3（评审记录 §0.1，Gate E §4.8）
  README.md                  本文件
  bench/
    tb_soc_link.sv           M0a bench top：clocks/reset + UART host + 上电检查（相机/TMDS agents 下一步加入）
    build_verilator.sh       raw_axiram profile 的 Verilator 构建脚本
    hwsim/                   同名仿真替身（不改 RTL）：
      gtp_prims_sim.sv         GTP_INBUFDS / GTP_CLKBUFG 最小行为
      soc_pll_sim.sv           soc_pll_sys (100/62.5MHz) / soc_pll_disp (148.5MHz; 742.5MHz 默认 gated)
      outputserdes_sim.sv      TMDS serialiser 桩（M1 在 OSERDES 前抓 10-bit 符号；pin 级串行后续）
      sgm_axil_top_stub.sv     v1 用 idle SGM stub（同端口；无算法输出）
      ddr3_std_sim.sv          ddr3_std 替身：core_clk=ref_clk、locks/init_done、AXI4→axi_ram
                               （16 MiB window addr[23:0]、256-bit、8-bit ID、PIPELINE_OUTPUT=1）
  scenarios/
    boot_check.yaml          M0a 场景
  runner/soclink/            Python 包：build.py / jobs.py / scenario.py / mcp_server.py / cli.py / wsl.py
  harness_bundle/            DSH 配置式 bundle（@local/soclink-mcp → @deepseek-ai/dsh-mcp-client, stdio）
  artifacts/jobs/<job_id>/   job.json / result.json / sim.log / build.log
```

## hwsim 说明（M0a 简化，均记录在案）

- `ddr3_std` 替身用 `third_party/verilog-axi/rtl/axi_ram.v` 作存储；地址只用 `addr[23:0]`（16 MiB，覆盖 SoC <14 MiB 用量）；`ddr_init_done` 在复位释放后 64 个 ref_clk 周期拉高（真实 IP 240.681 µs，M0b/Gate E 只记录为差异）；DRAM/debug pins tie-off。
- **Gate E 尚未完成**：`result.mem.equiv = "pending"`；任何结论只代表 AXI_RAM 模型下的 SoC 行为，不代表 DDR3 IP。延迟分布可调 + 与 DDR3 IP 实测分布比较是 M0b 内容（SPEC §4.8.1–4.8.3）。
- `soc_pll_disp.clkout1`（742.5 MHz）默认不翻转（`+KEEP_SERIAL_CLK` 可开）；因为 M1 的 TMDS 抓取在串行化前（符号级），M0a 的 OSERDES 是桩。
- SGM 用 idle stub：v1 只验证 camera→RAW→HDMI，伪彩区域应保持黑；SGM 算法验证在后续阶段 S。
- Verilator 是二值仿真（无 X）；timescale 1ns/1ps。

## MCP 集成的实际状态

- bundle 已安装并生效（DSH profile desktop）：`include:soclink-mcp`（`@deepseek-ai/dsh-mcp-client`），`serverName=soclink`，`transport=stdio`，`command` 指向 Windows Python3.9，`cwd=<link>/runner`，`PYTHONPATH`/`SOCLINK_ROOT`/`PYTHONIOENCODING` 在 `env` 里；`toolCallTimeoutMs=3600000`。
- 实测工具名：`mcp__soclink__link_run`、`mcp__soclink__link_wait`、`mcp__soclink__link_result`、`mcp__soclink__link_status`、`mcp__soclink__link_log`、`mcp__soclink__link_cancel`、`mcp__soclink__link_list_jobs`、`mcp__soclink__link_list_scenarios`、`mcp__soclink__link_list_profiles`、`mcp__soclink__link_health`（+ `list_mcp_resources` 等通用资源工具；soclink 没有声明资源）。
- 已通过 harness 实际调用 `link_health` / `link_list_scenarios` / `link_run boot_check` / `link_result` 验证。
- 若升级 bundle：`plugin_manager install_bundle(<bundle dir>)`，必要时重载/新会话。

## 下一步（按 SPEC §8）

- **M0b（Gate E）**：用 ModelSim（真实 `ddr3_std` + P2 环境）做**延迟特征描绘**（每 class ≥32 笔），再在 `ddr3_std_sim` 上加可调延迟层（`lat_profile`）、拟合并复测 → `MEM_EQUIVALENCE.md`；容差按实测分布定稿。
- **M1**：DVP 两路相机 agent + SCCB ACK + 图像→RGB565→DVP 帧流 + frame_mgr/display + TMDS 符号捕获与整帧重建 → `e2e_raw_3pairs`（3 对图，逐像素、顺序、黑区）。
- **M2**：continuous、故障注入、pin 级串行短窗、PNG 预览等。

> 性能标定（M0a，实测）：2.04 ms 仿真 → 4.38 s wall；4.22 ms → 9.01 s；约 **0.47 ms 仿真/秒 wall**（≈469 µs/s）。粗估：1080p 一帧（16.7 ms 仿真）≈36 s wall；DVP 一帧 640×480（8.27 ms @74.25 MHz 字节时钟）≈18 s。仅为 boot 级负载下的粗测，M1 会以实际链路再标定并写报告。


---

## 2026-12-23 更新：M0b（Gate E）与 M1（基础数据链路通过）

### M0b — Gate E / DDR3 IP 延迟等价（PASS，测量范围内）
- ModelSim 真实 `ddr3_std` 延迟特征：`../p2_ddr3/modelsim/tb_p2_ddr3_lat.sv`（每 class n=32 / len255 n=16，224 笔，errors=0，mism=0）。
- `mem_equiv/latency_baseline.json`（DDR3 实测）→ `mem_equiv/lat_profile_v1.{json,hex}`；`ddr3_std_sim.sv` 增加可调延迟层（AR→首 R、末 W→B 按 class 表；运行时 `+MEM_LAT_HEX=` 载入）。
- 同一 BFM 于 `mem_equiv/tb_mem_lat.sv` 在 Verilator AXI_RAM 上复测 → `compare_latency.py` 16/16 PASS（`all_ok=true`）。`mem_equiv/MEM_EQUIVALENCE.md` + `GATE_E_STATUS.json`（verified）；`result.mem.equiv="verified"`, `latency_profile=lat_profile_v1`。
- 残差：`aw_to_w0` 0→1 clk；rd len255 `r_burst` 无 burst 内 stall（均值差 7.7%，容差内）；范围=单 master 无并发 BFM，未宣称 8 master 并发调度等价。

### M1 — `e2e_raw_3pairs` PASS（job `20261223-171226-c711`）
- 新增：`bench/tb_soc_link.sv` 的 M1 部分（双路 DVP 连续流式 step 模式、SCCB 快启 `hwsim/soc_ov5640_init_sim.sv`、TMDS 符号级抓取/解码、整帧 CRC/非黑计数、区域 dump）；`runner/soclink/imageproc.py`；`jobs.py:_execute_e2e`；`scenarios/e2e_raw_3pairs.yaml`；`assets/{left,right}_{A,B,C}.png` + `assets/gen_images.py`。
- 结果：6 帧显示（disp0 空帧，随后 A,A,B,B,C），observed=[0,0,1,1,2] → normalized=[0,1,2]；左/右各 307,200 px 逐像素 0 mismatch（6/6 区域帧 RGB565 vs golden）；每帧 active_pixels=2,073,600、lowbit_err=0、伪彩/其它区域非黑=0；`sim.wall_s=270.49`。
- **RTL 修复 v0.14-LINK（`hw/soc/rtl/soc_cam_dma.sv`）**：原实现打开 AXI AW 早于 8-beat burst 数据就绪，`soc_top` 的单事务 `axi_interconnect` 被长期停在 STATE_WRITE（实测 frame0 占 85.4% 周期），`display_fetch` 读被饿死 → 仅 ~205/480 行显示。新增 `D_FILL` + `bbuf[0:7]` 先收满 8 beats 再发 AW；原文件备份 `artifacts/rtl_backup/soc_cam_dma.sv.orig_M0a`。修复后 `arhs=4800`/`ready_tog=960`（480 行全取到），`nb_l=307072`（=golden），CRC 逐对匹配。`make p1-dir DIR=p1_cam_dma` 6/6 PASS；全量 P1 **9/9 PASS（gate=PASS，seed 20261222）**。
- **时序确认（PDS 2025.2，2026-12-23 晚）**：v0.14-LINK 先确认 `synthesize` rc=0、`pnr` rc=0；Setup/Hold/Recovery/Removal/MPW 全过，唯一残留为 `soc_pix_clk148m5→soc_tmds_clk742m5` OSERDES skew（slow −0.274 / fast −0.198）。随后 **v0.15-CLK4 时钟树优化**（OCLKDIV 支路 3 级 `GTP_CLKBUFG` 串联 deskew）重跑 PnR：**`Design Summary : All Constraints Met.`**，Skew Summary 0 failing（forward slow ACT 0.048/slack +0.232，fast 0.061/+0.102；reverse slow slack +0.137，fast +0.723），Setup/Hold/Recovery/Removal/MPW 全过；GPLL 4/10（余 6 个）、PPLL 2/10、HSSTLP_PLL 0/4。最终位流 `hw/soc/build/soc_top/soc_top_v0p15_clk4.sbit`（SHA C1C7…851F），报告 `report_timing_v0p15_clk4.rtr`，详见 M1 报告 §7；时钟架构与后续新增时钟域接入清单见 [CLOCK_TREE_GUIDE.md](../reports/CLOCK_TREE_GUIDE.md)。
- 限制：`cam_init=fast_shim`；TMDS 只到符号级（OSERDES 为桩，pin 级串行未测）；v1 不验证 SGM/伪彩（伪彩区期望黑）；Gate E 范围见上。

### 临时波形观测（Verilator FST → ModelSim WLF View；GTKWave 在 WSLg 下空白已弃用）
- 本机 WSLg 下 GTKWave 3.3.116（GTK3）会打开成全白空窗口（FST 已正确载入 1557 signals，纯 GUI 渲染问题；强制 `GDK_BACKEND=x11` 仍空白）。因此脚本改为用 **ModelSim WLF View**（Windows 原生 GUI，已实测可显示波形）。
- 链路：单入口 `bench/wave_gui.sh`（本机 WSL Ubuntu bash，不再需要 PowerShell）：临时编译带 `-DWAVE_TRACE --trace-fst` 的 Verilator 模型（在 WSL `/root/sgm_sim/link/wave_build`，可删）→ 运行短窗口 → FST 写到 `/dev/shm`（内存，不落盘）→ `fst2vcd` + 清洗（`$var` 类型归一为 wire、去掉 real 参数 UART_BIT_NS 的 `r...` 行，ModelSim 2020.4 `vcd2wlf` 才能读）→ 中间 VCD 在 WSL 盘（用完即删）→ WSL bash 经 Windows interop 调 `vcd2wlf.exe` → WLF 写到 `%TEMP%\soclink_wave.XXXXXX\wave.wlf`（关闭 ModelSim 后脚本自动删除）→ `vsim.exe -view <wlf> -do wave.do` 打开 **Wave** 窗口（信号列表来自同目录 `wave.do.tpl`，约 60 个信号：时钟/DVP、DVP capture、cam1_dma、axi_interconnect、frame_mgr、disp_fetch、disp_out、rgb2tmds；并 `wave zoom range` 到窗口范围）。
- 默认 `e2e`：`NPAIRS=1 +NO_DUMP`，trace **17.65–17.95 ms（300 µs，显示第 1 帧 RAW 有效区起始）**；实测 FST 3.2 MB、VCD 49 MB、WLF ~10 MB，`vcd2wlf` ~8 s，仿真约 1–2 分钟。`boot`：0–1 ms（默认）。
- 用法（PowerShell 里 `bash` 即本机 WSL bash，需用 `/mnt/e/...` Linux 路径）：`bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/bench/wave_gui.sh"`（可加 `--mode boot`、`--start-ns N`、`--end-ns N`（绝对 ns，0=自然结束）、`--no-build`、`--keep`、`--capture-only`）。在 WSL 内也可 `./wave_gui.sh`。脚本在 `WSLInterop` binfmt 条目缺失且可写时会自动恢复标准条目。
- 依赖：ModelSim SE-64 2020.4（`C:\modeltech64_2020.4\win64\{vcd2wlf,vsim}.exe`，本机已有）。Verilator 5.020 无内置波形 GUI，FST 为其标准 trace 格式。

### 复现
```
# 在 hw/soc/sim/link/runner 下（Windows python）
python -m soclink.cli run e2e_raw_3pairs
# MCP（DSH 会话内）：mcp__soclink__link_run {"scenario":"e2e_raw_3pairs"}
```
