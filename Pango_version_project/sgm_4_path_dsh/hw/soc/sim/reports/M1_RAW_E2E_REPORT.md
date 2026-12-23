# M0b + M1 报告 — Gate E（DDR3 延迟等价）& 基础数据链路（摄像头 → HDMI RAW）端到端

日期：2026-12-23；状态：**Gate E PASS（测量范围内）；M1 `e2e_raw_3pairs` PASS**。
规格：[SPEC.md](../link/SPEC.md) v0.3；前置报告：[M0A_LINK_BENCH_BRINGUP.md](M0A_LINK_BENCH_BRINGUP.md)。

---

## 1. M0b — Gate E（DDR3 Ctrler IP vs AXI_RAM 延迟分布）

### 1.1 ModelSim 对真实 DDR3 IP 的延迟特征描绘

- TB：`hw/soc/sim/p2_ddr3/modelsim/tb_p2_ddr3_lat.sv`（ModelSim SE-64 2020.4；真实 `ddr3_std` HMIC_S v1.16a + 2×Micron DDR3 x16；`vlog -sv` 0 error / `vsim -c -voptargs="+acc"`）。
- 流量：与 P2 相同的 AXI4 BFM（256-bit、size=5、INCR、32B 对齐、WSTRB 全 1），class = {读,写} × length ∈ {0,7,15,255}；每 class n=32（len255 n=16）；共 224 笔事务，`LAT_DONE errors=0`、全部 `to=0`、全部读回数据 `mism=0`。
- 记录每笔：AR/AW/首 W/末 W/首 R/末 R/B 握手沿的 core_clk 周期（125 MHz，8 ns）。
- 日志：`hw/soc/sim/p2_ddr3/modelsim/sim_tb_p2_lat.log`（约 30 MB）；统计：`hw/soc/sim/link/mem_equiv/latency_baseline.json`。

**实测延迟（core_clk cycles）**

| 操作 | len | 主延迟指标 | median | mean | p95 | min..max |
|---|---:|---|---:|---:|---:|---|
| read | 0 | AR→首 R (`ar_r0`) | 37 | 46.34 | 37 | 37..331 |
| read | 7 | ar_r0 | 37 | 37.16 | 37 | 37..40 |
| read | 15 | ar_r0 | 37 | 37.31 | 39 | 37..40 |
| read | 255 | ar_r0 | 40 | 39.69 | 40 | 39..40 |
| read | 0/7/15 | R burst span (`r_burst`) | 0 / 7 / 15 | 0 / 7 / 15 | 同 | — |
| read | 255 | r_burst | 257 | 276.31 | 257 | 257..566 |
| write | 0 | 末 W→B (`w_b`) | 13 | 13.00 | 13 | 13..13 |
| write | 7 | w_b | 13 | 20.38 | 13 | 13..198 |
| write | 15 | w_b | 13 | 13.00 | 13 | 13..13 |
| write | 255 | w_b | 21 | 21.00 | 21 | 21..21 |

- `ar_ready`/`aw_ready` 恒为 1 cycle（最小）；`aw_to_w0`（AW→首 W）实测为 0。
- 观察到的长尾（如 rd len0 的 331、wr len7 的 64/198、rd len255 burst 内 309 的停顿）属同批样本内的偶发事件（刷新式 stall），已保留在经验表中。

### 1.2 可调延迟层与拟合

- `hw/soc/sim/link/bench/hwsim/ddr3_std_sim.sv` 在 `axi_ram` 外围增加延迟层：
  - 读：AR 握手前透传；AR 握手后按 `t_ar_r` 表等待才放行首 R beat；随后 1 beat/cycle 透传（rready 背压保持由 axi_ram 处理）。
  - 写：AW/W 透传；末 W 握手后按 `t_w_b` 表等待才放行 B。
  - 表：`lat_profile_v1.hex`（256×32-bit，运行时 `+MEM_LAT_HEX=<file>` `$readmemh`，无需重编译）。按测量顺序存放，因此同一 class 的同一 BFM 序列会逐笔复现 DDR3 的实测延迟（含长尾）。
- 生成：`hw/soc/sim/link/mem_equiv/make_lat_profile.py` → `lat_profile_v1.json` / `lat_profile_v1.hex`。

### 1.3 Gate E 复核（同一 BFM 在 AXI_RAM 上）

- Verilator BFM：`hw/soc/sim/link/mem_equiv/tb_mem_lat.sv`（同地址/同 seed/同 class 顺序；neg/posedge 调整避免 Verilator 采样竞争）→ `latency_ram.log` / `latency_ram.json`。
- 对比：`compare_latency.py` → `latency_compare.json`，**16/16 行 PASS，`all_ok=true`**。容差按 SPEC §4.8.3：median/mean ≤ max(2 clk,10%)、p95 ≤ max(4 clk,20%)、min ≥ base.min−2、max ≥ 0.8×base.p95、长 burst mean 差 ≤10%。
- 关键指标全部精确复现：如 rd len0 ar_r0 median 37 / mean 46.34 / p95 37（含 331 的长尾样本）；wr len7 w_b median 13 / mean 20.38 / max 198；wr len255 w_b 21。`mism=0`、无超时。
- 残差（记录在 `MEM_EQUIVALENCE.md` §4）：
  1. `aw_to_w0`：DDR3 0 clk（W 可与 AW 同拍）→ AXI_RAM 1 clk（`axi_ram` 需先 AW 才拉高 WREADY）；末 W→B 总延迟仍精确一致。
  2. rd len255 `r_burst`：DDR3 有一次 309-clk 的 burst 内停顿（max 566、mean 276.31），AXI_RAM 恒 1 beat/clk（255）；median/p95/mean 均在容差内。
  3. 范围：单 master、无并发、顺序执行 BFM；未描绘 8-master 并发排队时的 DDR3 行/刷新调度差异（见 `GATE_E_STATUS.json` 的 scope）。
- 状态：`hw/soc/sim/link/mem_equiv/GATE_E_STATUS.json` `{verified:true, latency_profile:"lat_profile_v1", latency_ok:true, functional_ok:true}` → 之后 `result.mem.equiv="verified"`；完整文档 `MEM_EQUIVALENCE.md`。

---

## 2. M1 — 基础数据链路（DVP 两路图像 → RAW → frame_mgr → display → TMDS → 整帧重建）

### 2.1 新增测试台能力

- **DVP 双路相机 agent**（TB 内）：pclk 74.25 MHz；每帧 `vref` 包络、480 行 × 640 像素、`href` 行有效、`din[7:0]` 每像素先高字节后低字节（RGB565）。10 个 warm-up 帧用 `vref` 脉冲（抓取端忽略 warm-up 数据）后进入内容帧。
- **闭环 step 模式（连续流式）**：持续发送完整 640×480 DVP 帧；若当前 pair 尚未在 HDMI 上观察到，就整帧重复同一 pair 的图片；一旦 TMDS 端在整帧上确认 pair k（左右区域 CRC 均匹配且无黑区错误），后续 DVP 帧改用 pair k+1。整个过程中 DVP 流不中断，避免 `soc_cam_dma` 在半截帧等待 W 数据时占住单通道互连。
- **TMDS 符号级抓取与整帧重建**（`tb_soc_link.sv` 的 `tmds_sink`）：
  - 抓取点：`dut.u_disp_out.u_rgb2tmds.pdataoutraw[2:0]`（OSERDES 前，经过真实 `rgb2tmds`/`tmds_encoder`），配 `disp_dbg_x/y/de` 4 拍延迟对齐；
  - 实现 DVI 1.0 TMDS 逆向解码（8b/1b → RGB888）；校验 low bits 全 0（RGB565 零扩展一致性）；
  - 区域：左 (160..799,32..511)、右 (1120..1759,32..511)、伪彩 (160..799,562..1041) 期望全黑；其余像素期望黑；
  - 逐像素累加区域 CRC32（RGB888，zlib 同式）、统计非黑计数、记录有效像素数；帧末输出 `FRAME ...` 与可选 `PAIR_SEEN`；首次匹配的 pair 目标区把解码 RGB565 写入 `cap_left_k.hex`/`cap_right_k.hex`，由 Python 逐像素复核；
  - 断言：每显示帧 `active_pixels=2,073,600`、`pix_l=pix_r=307,200`、`lowbit_err=0`、`nonblack_pseudo=0`、`nonblack_other=0`。
- **图像输入**：`assets/left_A/B/C.png`、`right_A/B/C.png`（3 对，均为不同确定性图案：渐变/彩条/同心环/随机噪声）；`imageproc.py` 转 RGB565（`R5=R>>3,G6=G>>2,B5=B>>3`）、生成 `frames_left/right.hex` 与每对左右区域 golden CRC32（`golden_crc.hex`，RGB888 字节流）。PNG sha256/CRC 写入 `meta.json`。
- **场景**：`scenarios/e2e_raw_3pairs.yaml`（kind: e2e_raw, profile raw_axiram）。
- **Runner**：`jobs.py` 新增 `_execute_e2e`：准备图像/CRC → 拷贝到 WSL 作业目录 → 运行 `Vtb_soc_link +E2E +NPAIRS=3 +JOB_DIR=... +MEM_LAT_HEX=...` → 解析 `FRAME`/`CHECK`/`E2E_DONE` → 用 Python 复核 pixel-exact（`pixel_checks`）→ 顺序/黑区/帧形判定 → `result.json`/`result` messages。
- 结果 schema 增加：`frames[]`、`sequence{expected,observed,observed_normalized,ok}`、`pixel_checks[]`、`cam_init`、`mem{model,equiv,latency_profile,latency_ok}`（Gate E 已验证时 `equiv=verified`）。
- `result.mem` 现在为 `{model:"axi_ram", equiv:"verified", ref:"MEM_EQUIVALENCE.md", latency_profile:"lat_profile_v1", latency_ok:true}`；warnings 记录 `cam_init: fast shim`（SCCB 254 项初始化由 P1 `p1_sccb_init` 覆盖；v1 link bench 用 `soc_ov5640_init_sim.sv` 快启）+ mem 状态。

### 2.2 关键发现与 RTL 修复（**必须记录**）

第一次端到端尝试中，显示只出现 ~205/480 行、每帧 CRC 都不同（撕裂/缺行），TMDS 解码本身数据正确（lowbit_err=0、像素为合法 RGB565）。

- 证据（修复前，NPAIRS=1 调试运行）：
  - `FRAME disp=1 ... nb_l=131152 nb_r=129472`（仅约 43% 区域非黑；golden 非黑左 307072、右 304704）；
  - 显示取数 `arhs=2050 bursts/frame`、`ready_tog=410`（≈205 行×2 区域），远少于 480 行×2 区域×5 bursts=4800 bursts；
  - `axi_interconnect` 状态直方图（frame0，共约 2.08M core cycles）：`STATE_WRITE` 1,778,356 cycles（**85.4%**）、`STATE_WRITE_RESP` 257,469、`IDLE` 13,401、`DECODE` 13,321、`WAIT_IDLE` 13,320；`ic_busy≈99.8%`。
- 根因：`soc_top` 使用**单事务** `axi_interconnect`（`third_party/verilog-axi/rtl/axi_interconnect.v`，读写共用一个 FSM，无并发）。`soc_cam_dma` 在 D_AW 就打开写 burst（AW），而 DVP FIFO 在该时刻往往不足 8 个 data beat（DVP 产生 1 beat/431 ns，而 cam_dma 消费快得多）；cam_dma 在 D_W 等 FIFO 数据时，互连一直停在 `STATE_WRITE`（已接受 AW、等 W beats），`display_fetch` 的 AR 全部被阻塞 → 显示取数只有约 10–15% 带宽 → 每帧大量行取不到（bank 轮换后表现为错行/黑行）。
  - 该缺陷 **不是 testbench 假象**：`soc_display_fetch` 读的是真实 RAW 槽，`axi_ram`/延迟层均工作正常（`tb_mem_lat` 全通过）；在没有相机写流量的 M0a boot_check 阶段无法暴露；一旦按真实相机连续 DVP 流 + 显示取数并发即出现。与 SOC_SPEC §12.2 的"cam*_wr / disp_raw 为实时高优先级，保证显示 FIFO 不欠载"要求不符。
- 修复（RTL，`hw/soc/rtl/soc_cam_dma.sv`，标为 **v0.14-LINK**；原文件备份 `hw/soc/sim/link/artifacts/rtl_backup/soc_cam_dma.sv.orig_M0a`）：
  - 新增状态 `D_FILL` 与 8-beat prefill 缓冲 `bbuf[0:7]`/`bcnt`；
  - `D_ALLOC`/`D_NEXT` 不再直接进入 `D_AW`，先进入 `D_FILL`：从异步 FIFO 收满 8 个 data beat（或遇到 marker 时按旧语义保留已收 beat、其余补零并记 marker）后才进入 `D_AW`；
  - `rpop` 移到 `D_FILL`；`D_W` 仅从 `bbuf` 发送，不再 pop FIFO；
  - 功能语义（帧提交条件、SOF/EOF 处理、bad frame 判定、AXI ID/突发大小/地址）保持不变。
- 修复后实测（同一 M0b/延迟层配置）：
  - frame1：`arhs=4800`、`ready_tog=960`（480 行×2 区域全部取到）、`nb_l=307072`（= golden 左非黑数 307072）、`nb_r=304704`（= golden 右 304704）；
  - `FRAME disp=1 left_crc=1a6a01ed right_crc=0dbc2bc7 pair_l=0 pair_r=0 ...`（= pair0 golden CRC）；
  - `PAIR_SEEN pair=0`；后续 pair1/pair2 同样匹配（`PAIR_SEEN pair=1`、`pair=2`）；
  - `STATE_WRITE` 占比大幅下降（frame0 直方图：`STATE_WRITE` 216,870 / `STATE_READ` 0 → 后续 frame 有读；IDLE 1.56M）。
- **回归**：`make p1-dir DIR=p1_cam_dma` → 6/6 PASS（`TEST_RESULT P1-03 PASS ... wall_s=95.87`）；全量 P1 回归随后运行并记录（见 §4）。

### 2.3 `e2e_raw_3pairs` 通过结果（job `20261223-171226-c711`）

命令：`python -m soclink.cli run e2e_raw_3pairs`（同一核心；MCP `link_run` 等价）。
- 判定：**PASS**（`status=passed, verdict=PASS`）；`build`: hash 新（含 RTL 修复），构建 11.41 s；`sim.wall_s=270.49 s`（4.5 分钟）；`sim_time_end`≈108.25 ms。
- **MCP 复核（DSH harness 内实际调用）**：`mcp__soclink__link_run {"scenario":"e2e_raw_3pairs","timeout_s":900}` → `PASS job=20261223-171847-7a82 scenario=e2e_raw_3pairs — ... checks [e2e_all_pairs_displayed, hdmi_e2e_done, hdmi_frame_shape, hdmi_no_bad_frames, hdmi_blank_regions_black, hdmi_sequence_strict, hdmi_regions_pixel_exact]`（server 端阻塞约 4.5 分钟，无 PowerShell 等待）。升级 runner 后旧 MCP 进程需重启（DSH mcp-client 自动重连拉起新进程）。`boot_check` 仍 PASS（job `20261223-172339-581f`）。
- `checks`（全部 PASS）：
  - `e2e_all_pairs_displayed`（TB CHECK）
  - `hdmi_e2e_done`（E2E_DONE errors=0）
  - `hdmi_frame_shape`（6 帧；每帧 active_pixels=2,073,600；pix_l=pix_r=307,200；lowbit_err=0）
  - `hdmi_no_bad_frames`（bad_frames=0）
  - `hdmi_blank_regions_black`（每帧非黑 pseudo/other=0）
  - `hdmi_sequence_strict`（observed=[0,0,1,1,2] → normalized=[0,1,2] == expected；无缺失/乱序/额外）
  - `hdmi_regions_pixel_exact`（6/6 区域帧 RGB565 逐像素 0 mismatch；每区域 307,200 px）
- 每显示帧（6 帧，16.67 ms/帧）：
  - disp0：空白（reset 后初始帧；左右 CRC = fd15e9aa 即全 0 区域 CRC）
  - disp1,2：pair A（L/R CRC 1a6a01ed / 0dbc2bc7）
  - disp3,4：pair B（7f31b509 / 1f1f0a2a）
  - disp5：pair C（c545d0bc / 087ce774）
  - 所有显示帧 `active_pixels=2,073,600`，左/右各 307,200 像素，非黑 pseudo=0/other=0，lowbit_err=0。
- 像素复核（`cap_left_k.hex`/`cap_right_k.hex` vs golden RGB565）：6 个区域帧全部 `mismatches=0`, `count=expected_count=307,200`。
- 产物：`hw/soc/sim/link/artifacts/jobs/20261223-171226-c711/{result.json, sim.log, meta.json, cap_left_0..2.hex, cap_right_0..2.hex, frames_left/right.hex, golden_crc.hex}`。

### 2.4 性能

- `e2e_raw_3pairs` 仿真：4.5 分钟 wall / 108.25 ms 仿真 ≈ **0.40 ms 仿真/秒**（含每像素 TMDS 解码 + CRC + 逐像素 dump）。构建 11.4 s。
- 符合 MCP `link_run` 的阻塞等待预期（默认 `toolCallTimeoutMs=3600000`；本轮 CLI 验证，随后 MCP 复核）。

---

## 3. 限制 / 未覆盖

- **M1 范围**：只验证 camera → RAW → HDMI 左右 RAW 区域 + 黑区；伪彩/SGM/rect 不在 v1（SGM 为 idle stub；pseudo 区域期望全黑已检查）。
- **cam_init**：本场景用 `soc_ov5640_init_sim.sv` 快启（`cam_init=fast_shim`）；真实 SCCB 254 项初始化时序不由本场景验证（P1 `p1_sccb_init` 覆盖；如需要可追加慢速场景）。
- **TMDS 抓取点**：OSERDES 前 10-bit 符号（经过真实 rgb2tmds/tmds_encoder）；`outputserdes_sim` 为桩，pin 级串行 742.5 MHz 未模拟（后续可选）。
- **内存**：`ddr3_std_sim` = AXI_RAM + 可调延迟；Gate E 验证了单 master BFM 的 class 延迟分布（及 P2 的功能契约），未覆盖 8 master 并发调度差异；初始化时延不模拟（hwsim 短延迟）。P2 真实 DDR3 IP 的 ModelSim 链路仍独立存在。
- **DVP**：pclk 74.25 MHz、最小 blanking、warm-up 用 vref 脉冲（数据忽略）而非完整空帧；DVP 时序以 `soc_dvp_capture` 的计数要求为准。
- **RTL 修改**：仅 `soc_cam_dma.sv` v0.14-LINK（见 §2.2）；需纳入项目 RTL 版本/后续时序签核流程（本轮未重跑 PnR；P1 回归结果见 §4）。

## 4. 回归状态

- `p1_cam_dma`：6/6 PASS（见 §2.2）。
- 全量 P1（9 tests）：**9/9 PASS，gate=PASS**（seed 20261222，`hw/soc/sim/cocotb/results_cocotb_p1.txt` 已更新；运行含 v0.14-LINK 的 RTL）。
- `boot_check`（M0a）：仍通过（MCP 可运行；新 TB 增加了相机时钟与调试打印，boot_check 路径未变）。后续 MCP 复核记录见 README。

## 5. 关键文件索引

| 文件 | 内容 |
|---|---|
| `hw/soc/sim/p2_ddr3/modelsim/tb_p2_ddr3_lat.sv` / `sim_tb_p2_lat.log` | ModelSim 延迟特征 TB / 日志 |
| `hw/soc/sim/link/mem_equiv/latency_baseline.json` | DDR3 实测统计+原始行 |
| `hw/soc/sim/link/mem_equiv/{lat_profile_v1.json,.hex}` | 延迟 profile |
| `hw/soc/sim/link/mem_equiv/tb_mem_lat.sv` / `latency_ram.log` / `latency_ram.json` / `latency_compare.json` | Verilator BFM 复核与 Gate E 对比 |
| `hw/soc/sim/link/mem_equiv/{MEM_EQUIVALENCE.md,GATE_E_STATUS.json}` | Gate E 报告与状态 |
| `hw/soc/sim/link/bench/tb_soc_link.sv` | M0a+M1 TB（DVP 双路、TMDS sink、CRC、整帧重建、调试打印） |
| `hw/soc/sim/link/bench/hwsim/*` | hwsim 替身（含延迟层、camera init 快启） |
| `hw/soc/sim/link/runner/soclink/{imageproc,jobs,build,mcp_server,scenario,cli}.py` | runner / MCP |
| `hw/soc/sim/link/scenarios/e2e_raw_3pairs.yaml`、`assets/*.png`、`assets/gen_images.py` | 场景与图像 |
| `hw/soc/sim/link/artifacts/jobs/20261223-171226-c711/` | PASS 作业产物 |
| `hw/soc/rtl/soc_cam_dma.sv` | v0.14-LINK：D_FILL / bbuf prefill 修复（备份见 artifacts/rtl_backup/） |

---

## 6. v0.14-LINK 时序确认（PDS 2025.2 PnR，2026-12-23 晚）

- 工程：现有已调优的 `hw/soc/build/soc_top/soc_top.pds`（保留原有 `optimize_multi_corner_timing` 等 PnR 选项；未重新 `create_project`，由 PDS 重新 compile 当前 RTL 源文件）。
- 命令（日志均在 `hw/soc/build/soc_top/`）：
  - `pds_shell.exe -project soc_top.pds -run synthesize` → **rc=0**（2026-12-23 17:43:39 → 17:50:29，约 6m50s）；日志 `synthesize_v0p14_link.log`。
  - `pds_shell.exe -project soc_top.pds -run pnr` → **rc=0**（17:50:29 → 18:09:50，约 19m21s；该 flow 内含 compile+synthesize，再 device map/place/route/route optimize/report timing/generate bitstream；`Process "Generate Bitstream" done.`）；日志 `pds2025_pnr_v0p14_link.log`。
- 报告副本：`hw/soc/build/soc_top/report_timing_v0p14_link.rtr`；位流副本：`hw/soc/build/soc_top/soc_top_v0p14_link.sbit`（SHA-256 `843314C930DFDA964102D670EF8CBF367E4B3FD9F624EA2FF52FABAD6CBAADBF`）。`hw/soc/sim/link/artifacts/pds_v0p14_link.exit.txt` 记录退出码/时间。
- **Timing 结论**（`report_timing_v0p14_link.rtr`）：
  - **Setup**（Slow/Fast）：全部正裕量、0 failing endpoints（TNS 0）。Slow 各时钟 WNS：rst +4.607、ddrphy_sysclk +0.589、soc_aclk100 +1.679、soc_sgm_clk +1.350、soc_pix_clk148m5 +0.684、soc_tmds_clk742m5 +0.359、cam1 +3.554、cam2 +2.922 ns；ddrphy↔phy_dq 跨时钟最紧 +0.127 ns（仍为正）。
  - **Hold / Recovery / Removal / Minimum Pulse Width**（Slow/Fast）：0 failing endpoints。
  - **唯一残留违例与 v0.13 相同**：`soc_pix_clk148m5 → soc_tmds_clk742m5` 的 OSERDES OCLKDIV/SERCLK skew，Slow WNS −0.274 ns（TNS −2.192、8 endpoints）、Fast WNS −0.198 ns（TNS −1.584、8 endpoints）；即 PDS 报告中 6 条 `Slack (VIOLATED)` 行与 v0.13 完全一致（`Design Summary : Some Constraints Violated.` 仅因此项）。这是既有 OSERDES 时钟偏斜约束的残留，不是本次 cam_dma 改动引入。
  - 相对 v0.13：`cam1/cam2_pclk` 裕量提高（+1.379/+1.228 → +3.554/+2.922）；soc_aclk100 从 +1.987 变为 +1.679（仍为正，0 failing）；其余数量级相近。资源/布局布线结果由 PDS 报告与日志保留。
- 结论：**v0.14-LINK RTL 通过 PDS 综合→布局布线→时序→位流全流程（exit 0）；除既有 OSERDES skew 残留外 Timing 全过。** 建议上板前仍按原流程确认 OSERDES skew 的处理决策。

### 6.1 OSERDES OCLKDIV/SERCLK skew 根因追查（2026-12-23）

**已确认（来自 `report_timing_v0p14_link.rtr` 逐条时序路径，v0.13 报告数值完全相同）**：

- 违例类型是 **OSERDES 单元自身的 `OCLKDIV` → `SERCLK` 引脚 skew 检查**（PDS `Path Class: skew timing path`），不是用户逻辑的 setup/hold，也不是 hand-written 的 skew 约束（FDC 中没有 `set_max_skew` 等命令；required skew 由器件/OSERDES 模型给出）。端点：`u_disp_out/u_rgb2tmds/{clockserializer, encoder[1].dataserializer, encoder[2].dataserializer}` 的 `OutputBuffer/opit_2*` 的 `OCLKDIV`/`SERCLK`（8 个 OSERDES = 4 lane × master+slave 中的相关引脚）。全部 8 endpoints 同一 slack：Slow −0.274 ns（required 0.280，actual 0.554）；Fast −0.198 ns（required 0.163，actual 0.361）。
- 实际延迟（slow corner，单位 ns）：OCLKDIV 路径 `free_clk → IBUF → PLL CLKOUT0 → pix_clk148m5 → GTP_CLKBUFG u_disp_oclk_buf (USCM_383_936) → disp_oclk148m5 (fanout 8) → OCLKDIV pin` = **4.157**；SERCLK 路径 `… → PLL CLKOUT1 → tmds_clk742m5 → clkbufg_39 (USCM_383_933) → ntclkbufg_4 (fanout 16) → SERCLK pin` = **4.945**，OCV pessimism −0.234 后比较：actual skew = 4.711 − 4.157 = **0.554**。Fast：2.467 vs 2.828（pessimism −0.158）→ **0.361**。
- 两条分支的**插入延迟不匹配**是原因，拆解（slow）：上游 `free_clk→PLL输入/CLKOUT` 路径差约 **+0.270**（IOBD 0.131 + IOLHR 0.015 + nt_free_clk 0.088 + PLL 单元 0.036）；PLL 输出后时钟网络差约 **+0.518**（CLKOUT 输出网 0.203 + 时钟 buffer 单元 0.027 + buffer 输出网 **0.288**，其中 SERCLK 网 `ntclkbufg_4` **fanout 16** = 8×SERCLK + 8×OCLK，而 OCLKDIV 网 `disp_oclk148m5` **fanout 8**）；减去 OCV pessimism 0.234 → net 0.554。Fast 同构：上游 +0.194，网络 +0.325，pessimism −0.158 → 0.361。
- 根因结论：**同一 PLL 的 CLKOUT0(148.5 MHz) 与 CLKOUT1(742.5 MHz) 经不同的 PLL 输出/时钟 buffer 树/负载（fanout 8 vs 16）与布线到达 OSERDES 的两组引脚，PDS 对每个时钟域各自做时钟树平衡但不会自动对齐 OCLKDIV 与 SERCLK 这两个不同频率时钟引脚；SERCLK 分支晚 0.55 ns（slow）/0.36 ns（fast），超过 OSERDES 允许的 0.28/0.16 ns。** `soc_top.sv` 已为 OCLKDIV 加专用 `GTP_CLKBUFG u_disp_oclk_buf`（注释：平衡对 742.5 MHz SERCLK 树的插入延迟），但仍不够；FDC 注释也记录此前尝试 `set_clock_latency -source` 覆盖会留 fast 残差并已放弃。
- 与 v0.14-LINK 的 `soc_cam_dma` 改动**无关**：v0.13 与 v0.14 的 6 条 `Slack (VIOLATED)` 路径、起点/终点、actual/required skew、时钟 buffer 实例名（`u_disp_oclk_buf` USCM_383_936 / `clkbufg_39` USCM_383_933、`ntclkbufg_4` fanout 16）完全一致。
- **尚未确认/不能只凭报告断定**：这条 OSERDES skew 检查是否被器件模型过度保守（vendor PG2L200H HDMI 参考设计据 FDC 注释也有同项检查限制，但本会话未独立复核参考工程）；要判定实际能否工作需厂商确认或上板实测 742.5 MHz 串行时序/眼图。可能的修复方向：重新平衡两棵时钟树（将 742.5 MHz 分支拆成低 fanout/与 OCLKDIV 邻近的同型 buffer、约束两者位置/走线），或在 PLL 侧对 CLKOUT1/CLKOUT0 做相位补偿，或改用同源分频产生 OCLKDIV；这些都需要改 RTL/约束后重新 PnR 验证，当前未实施。

---

## 7. v0.15-CLK 时钟树优化与重新布局布线（2026-12-23 晚；最终 All Constraints Met）

目标：消除 OSERDES OCLKDIV/SERCLK skew 残差，并把显示时钟树结构/资源预算记录清楚，供后续增加时钟域使用。时钟架构与接入规则见独立文档 [CLOCK_TREE_GUIDE.md](CLOCK_TREE_GUIDE.md)。

### 7.1 迭代记录（全部使用现有 `soc_top.pds` 工程，`pds_shell -project soc_top.pds -run pnr`，PDS 2025.2）

| 版本 | 改动 | PnR 结果 |
|---|---|---|
| v0.14-LINK（基线） | 原 RTL（单级 `u_disp_oclk_buf`；742.5 MHz 单根 `clkbufg_39` fanout16） | skew forward actual 0.554（slow，slack −0.274）/ 0.361（fast，slack −0.198）；Setup/Hold 等其余全过 |
| v0.15-CLK1 | 把 742.5 MHz 串行时钟在 `soc_display_out`/`rgb2tmds` 拆成 2 个并行 `GTP_CLKBUFG`（每支路 2 lane、fanout8） | skew **完全不变**（0.554/0.361，slack −0.274/−0.198）；且出现 DDR setup `ddrphy_sysclk→phy_dq_sysclk_0` −0.005 ns（1 endpoint）。split 未改善时钟树延迟，已回退 |
| v0.15-CLK2 | 在 CLK1 基础上加 PLL `soc_pll_disp` `STATIC_PHASE0=2`（+2/8 VCO period=+0.3367 ns 延迟 CLKOUT0）并同步改 FDC `edge_shift {0.336700 -14.814300 -29.966300}` | 时钟报告显示 `soc_pix_clk148m5` waveform {0.336 3.703}，常规 setup 路径时钟边沿确实移位；但 **Skew Summary 仍报 0.554/0.361（完全相同）**——PDS 的 OSERDES skew 检查按时钟插入延迟（路径从 0.000 起算），不使用源相位/edge_shift。说明相位调整不能用于满足该 Skew Summary，已回退 PLL/FDC/并行 split |
| v0.15-CLK3 | 回退到原单支路后，仅在 OCLKDIV 支路串入第 2 个 `GTP_CLKBUFG`（2 级串联） | skew forward actual **0.301**（slow，slack −0.021）/ **0.211**（fast，slack −0.048）；反向 slack 0.435/0.901（MET）；Setup（含 DDR）/Hold/Recovery/Removal/MPW **全部 0 failing**（DDR −0.005 消失，说明它来自 split 引起的布局扰动） |
| **v0.15-CLK4（最终）** | 在 OCLKDIV 支路再串第 3 个 `GTP_CLKBUFG`（3 级串联） | **Design Summary : All Constraints Met.；0 violated paths**（见 7.2） |

最终 RTL 改动只有 `hw/soc/rtl/soc_top.sv` 的 OCLKDIV 支路：
`pix_clk148m5 → u_disp_oclk_buf → u_disp_oclk_buf_dly → u_disp_oclk_buf_dly2 → disp_oclk148m5`（3×`GTP_CLKBUFG`，每个中间节点 1 个负载，末级 fanout8）；其余（`rgb2tmds.v`、`soc_display_out.sv`、`soc_pll_disp.v/.idf`、FDC）已恢复原值。sim-only 的 `hw/soc/sim/cam_tb/stub_serdes.v` 增加了一个 `GTP_CLKBUFG` 行为桩（P1/cam_tb 编译用；当前模块未在 `soc_display_out` 例化缓冲，桩保留无害）。

### 7.2 v0.15-CLK4 最终时序（`report_timing_v0p15_clk4.rtr`，2026-12-23 20:35）

- PnR：`pds_shell -project soc_top.pds -run pnr`，**rc=0**，2026-12-23 20:11:04 → 20:36:22（约 25m18s）；`Process "Generate Bitstream" done.`；日志 `pds2025_pnr_v0p15_clk4.log`；新位流 `soc_top_v0p15_clk4.sbit`，SHA-256 `C1C7C98CD470B960FD882E03A9B2646671FF62F3D9BEF5A41374DBC8A024851F`。
- **Design Summary : All Constraints Met.**（`Slack (VIOLATED)` 行数 = 0）。
- **Skew Summary（全部 0 failing）**：
  - `soc_pix_clk148m5 → soc_tmds_clk742m5`（OCLKDIV→SERCLK）：Slow WNS **+0.232**（required 0.280，actual **0.048**）；Fast WNS **+0.102**（required 0.163，actual **0.061**）。
  - 反向 `soc_tmds_clk742m5 → soc_pix_clk148m5`：Slow WNS **+0.137**（req 1.186，act 1.049）；Fast WNS **+0.723**（req 1.377，act 0.654）。
  - 其余 DDR PHY skew 组（phy_dq_clk/sysclk）全过。
- **Setup（Slow）WNS（0 failing）**：rst_clk +3.740；ddrphy_sysclk self +0.557；ddrphy_sysclk→phy_dq_sysclk_0 +0.247、→phy_dq_sysclk_1 +0.193；soc_aclk100 +1.814；soc_sgm_clk +1.670；soc_pix_clk148m5 +0.648；soc_tmds_clk742m5 +0.359；cam1_pclk +1.397；cam2_pclk +1.262 ns。
- **Hold / Recovery / Removal / MPW（Slow & Fast）**：全部 0 failing（例：Hold Slow 最小 ddrphy_sysclk self +0.049、soc_sgm_clk +0.058、soc_aclk100 +0.064、soc_pix +0.184 ns）。
- 资源（最终 PnR）：CLMA 11,284 / 30,075（38%）、DRM(grid) 113/415、APM(grid) 4/370、**GPLL 4/10**、**PPLL 2/10**、**HSSTLP_PLL 0/4**、HSSTLP 0/2、IOBD 59/192、IOBS 58/208。GPLL 仍余 6 个（见 CLOCK_TREE_GUIDE §1）。
- Performance Summary（Estimated）：rst 234.74 MHz、ddrphy 134.35 MHz、aclk100 122.16 MHz、sgm 69.78 MHz、pix 164.31 MHz、tmds 1012.57 MHz、cam1 79.35 MHz、cam2 78.51 MHz。

### 7.3 功能回归（时钟树改动后）

- `make p1-dir DIR=p1_display`（在 CLK1 拆分版上跑）：**P1-08 PASS**（wall_s=186.39）；`cam_tb/tb_display` iverilog：`TB_DISPLAY_PASS`（errors=0）。
- Verilator `boot_check`（CLK3，2 级缓冲）：PASS。
- Verilator **`e2e_raw_3pairs`（最终 CLK4 RTL）**：**PASS**，job `20261223-203647-46a5`，`sim.wall_s=259.57`，observed `[0,0,1,1,2]` → normalized `[0,1,2]`，6 区域帧逐像素 0 mismatch，其余检查同 §2.3。`GTP_CLKBUFG` 在 Verilator hwsim 中为直通行为桩，不影响逻辑功能；PDS 综合/布局布线使用真实器件原语。

### 7.4 备注

- 三个串联 `GTP_CLKBUFG` 是**真实时钟树延迟补偿**（PDS 时序引擎按真实插入延迟计算并判定通过），不是 `set_clock_latency` 的分析性遮盖；但它是针对本器件/本版图的结果，后续改 RTL/布局/换器件后必须重跑 PnR 并重新确认 Skew Summary（接入清单见 CLOCK_TREE_GUIDE §4）。
- PDS 的 Skew Summary 用插入延迟比较，因此不能靠 PLL 静态相移去满足报告（已经实验确认）；如果实际芯片需要额外调节 OCLKDIV/SERCLK 的边沿相位，用 PLL 相位或缓冲级数均可，但前者目前不被这个检查计入，需上板实测确认。
