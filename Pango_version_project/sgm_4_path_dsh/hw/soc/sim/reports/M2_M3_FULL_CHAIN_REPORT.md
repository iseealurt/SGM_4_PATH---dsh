# M2 / M3 全链路验证报告 — rect → SGM → pseudo → HDMI（real camera pair）

日期：2026-12-25
范围：在已有 M0a/M0b/M1 基础链路上，把 `rect` / `sgm_in_dma` / `sgm_bridge` / `sgm_axil_top` / `pseudo_writer` 真正跑起来；先用 `full_stub` 确定性 SGM stub 验证控制/数据/伪彩/帧所有权，再切到真实 D64 SGM RTL 做数值验证。输入使用用户提供的盘古50K prototype HDMI 采集照片中提取的真实左右 480p 画面。

## 1. 输入：真实双摄像对

来源照片：`WIN_20261224_16_57_45_Pro.jpg`（attachment sha256 `bc101246…a3c`，2560×1440，用户提供）。
照片中左上/右上为 prototype 的左右 640×480 原始画面（未畸变校正），左下红灰视图未使用。
提取结果（详见 `hw/soc/sim/link/assets/real_pair_README.md`）：
- `hw/soc/sim/link/assets/real_left_640x480.png`（sha256 `09ab6f34…d2e5`）
- `hw/soc/sim/link/assets/real_right_640x480.png`（sha256 `30b88aae…ffcb9`）

说明：用户确认该输入不是拍屏（此前“照片拍屏/摩尔纹”描述不准确，已更正）；本次使用 `soc_lut_preload_src` 的 identity LUT，**未做真实极线/畸变校正**（约 2 px 全局垂直失配），因此仅作**逐位功能验证输入**，视差图不是图像质量/定量基准。MATLAB `rectifyStereoImages(stereoParams)` 已验证正确极线校正可消除垂直失配并明显改善视差结构（见 `acceptance_v0p17/figures/15_matlab_diagnosis_realpair.png`）。

离线 golden（`hw/soc/tools/real_pair_golden.py` → `assets/real_pair_golden.json`）：
- identity-LUT rect：gray L/R CRC32 `daa69f98` / `da9318ce`，mask L/R `210d6a19`；有效 306081 / 无效 1119（x=639 与 y=479 整行/列无效），与 `tb_rect_engine.sv` 公式一致（实测 pass0/1/2 errors=0）。
- `full_stub` 公式下伪彩预期 CRC32（RGB565 LE）`d7e828e7`，有效像素 298595。
- 真实对 D64 参考 golden（pure-Python `Bench/datapath/ref_model.py`，与 `Verification_model/img_d64_exp_out.hex` 对固定 Adirondack 对 0 diff）：
  `real_pair_d64_exp_out.hex` sha256 `64a8d17c…3628f`；pseudo 预期 RGB565 LE CRC32 **`7844cafb`**，valid 301626 / black 5574。文件在 `assets/real_pair_d64/`。

## 2. RTL 集成修复：SGM boot-time init deadlock

发现并修复 `hw/soc/rtl/soc_sgm_bridge.sv`（唯一 RTL 改动）：
- 原实现只在 bridge `start`（由 `sgm_start_pulse`，仅 Q_SGM 产生）时执行 CAP0/CAP1/VERSION/CONF/DONE-clear 初始化；而 `sgm_ready` 仅在初始化成功后置 1。
- `soc_top` 的 `seq_busy` 包含 `~sgm_ready`，`seq_busy` 作为 `soc_frame_mgr.compute_busy` 阻止 `start_pair` → 真实/合规 SGM 核永远无法得到第一次 `start`，形成 boot deadlock。
- 修复：reset 后直接进入 `C_I_CAP0` 做 boot-time probe/配置；成功后 `inited=1, sgm_ready=1, busy=0, state=C_IDLE`（等 `start` 再按帧启动 CTRL.START + 数据流）；初始化失败进入 C_ERR、`sgm_ready=0`。
- 兼容性：`raw_axiram` 的 idle stub 仍返回 0 → init 失败 → `sgm_ready=0` → compute 保持 blocked，M1 raw 行为不变；`full_stub` 与 `full_rtl` 都能通过 boot probe 并开始计算。
- 验证：full_stub `sgm_ready=1` @ ~2 µs；full_rtl 真实 D64 核在 boot smoke 中 `sgm_ready=1, inited=1, br_err=0`；raw `boot_check` PASS。

> 注意：这是 RTL 行为改动，**v0.15-CLK4 位流（旧 RTL）不包含此修复**；需要重新 PnR 并出新版本位流/时序报告（本次已启动受控 PnR，结果见后/单独记录）。不要用旧位流直接上板验证全链路。

## 3. M2 `full_stub` 全链路（真实对）

Profile：`full_stub`（`build.py` / `build_verilator.sh`；真实 soc_top RTL + 真实 rect / sgm_in_dma / bridge / pseudo_writer / frame_mgr / display / LUT loader；仅 `sgm_axil_top` 替换为协议合规的确定性 stub `hwsim/sgm_axil_top_full_stub.sv`）。
Stub 协议：实现 CAP0=`0x01E00280`、CAP1=`0x00400001`、VERSION=`0x00010000`、CONF=`0x00000308`、CTRL/STATUS/DIN/DOUT_LO/HI；每个输入像素产生一个 64-bit 结果字：
```
d    = (left_gray + right_gray + x + y) % 32
word = ((d*16) << 48) | (1 << 41)
```
（左/右灰度来自真实 rect engine 输出；因此 CORR→sgm_in_dma→bridge→输出 FIFO→pseudo_writer 输入路径被真实驱动。）

场景：`e2e_full_stub_real_1pair`（`scenarios/e2e_full_stub_real_1pair.yaml`），真实对 1 pair。
**PASS**，job `20261225-160032-f4ec`：
- wall **624.9 s**，sim **258.13 ms**，build hash `af0c401b8c8c`；
- 11/11 checks OK（`result.json`）：`e2e_all_pairs_displayed`、`e2e_pseudo_all_pairs_displayed`、`hdmi_e2e_done`、`hdmi_frame_shape`、`hdmi_no_bad_frames`、`hdmi_sequence_strict`、`hdmi_regions_pixel_exact`、`full_rect_corr_ok`、`full_pseudo_golden_ok`、`full_pseudo_pair_rule_ok`、`full_sgm_stats_ok`；
- RECT：CORR gray/mask CRC32 L=`daa69f98`/`210d6a19`，R=`da9318ce`/`210d6a19`，与 identity-LUT golden 完全一致；
- PSEUDO：捕获 `cap_pseudo_0.hex` pixel-exact + CRC `d7e828e7`（mismatch 0，valid 298595 == golden）；
- 帧：15 个 display frame，6 个 complete valid（golden-checked），8 个 incomplete（见 §5），0 bad；last complete frame disp=14 pair_l=pair_p=0；
- STATS：`sgm_ready=1`，`rect_done=1`、`sgm_started=1`、`sgm_done=1`，bridge/rect/pseudo error levels 0；`err_flags=0x0008` 仅 `ERR_RAW_STARVE`（计算期间帧槽占用导致的预期丢帧计数；不是数据错误）。

二对场景 **`e2e_full_stub_2pairs`（真实对 + pair B）PASS**，job `20261225-161220-f59d`：
- wall **1049.0 s**，sim **424.67 ms**，build hash `af0c401b8c8c`，11/11 checks OK；
- pair0/pair1 的 RECT CORR CRCs 分别匹配 identity-LUT golden（`aa5bbf90/efd94c3f` 等）；
- pair0 伪彩在 raw 仍为 pair1 时已显示（pseudo 滞后规则允许），随后两对均收敛；rect 事件计数=2，`rect_done/sgm_started/sgm_done` 计数=2；PSEUDO/pair 规则/统计检查通过。

## 4. M3 `full_rtl` 全链路（真实 D64 SGM RTL）

Profile：`full_rtl`（`build.py`/`build_verilator.sh`）：
- 去掉 SGM stub；加入 `hw/sgm_d64/rtl` 的 11 个冻结 D64 RTL 文件：`sgm_pkg, sdp_ram, census_5x5_stream, census_5x5_stream_fpga, sgm_async_fifo, sgm_backend, sgm_backend_fpga, sgm_core, sgm_datapath, sgm_axil_ctrl, sgm_axil_top`；
- 用 workspace-root `RTL/sgm_pango_ram_sim.sv` / `RTL/sgm_pango_ram_2clk_sim.sv` 行为模型替代 Pango RAM 包装/DRM IP（不包含 `*_pango.sv`、`hw/sgm_d64/ip/**`、`sgm_datapath_dualclk.sv`）；
- 编译探针见 `hw/soc/sim/link/M3_FULL_RTL_PROBE.md`：Verilator 5.020 compile rc=0 ~14 s（`-j4`），binary 1,305,808 B；boot-only smoke 4.223 ms sim / 15.24 s wall；有既有 UNOPTFLAT 警告（包括 sgm_core 3 处），无错误/无 latch。

场景：`e2e_full_rtl_1pair`（真实对 1 pair，`verify.pseudo_crc32: ["7844cafb"]` 来自独立 D64 参考模型）。
**PASS**（数值结果），job `20261225-155110-d658`：
- wall **1062.4 s**，sim **274.79 ms**，build hash `632a57731657`；
- RECT CORR CRCs 与 M2 相同（`daa69f98`/`210d6a19`/`da9318ce`/`210d6a19`）；
- PSEUDO 捕获 `cap_pseudo_0.hex` CRC **`7844cafb`**，nonblack_pseudo=301626 == 独立 D64 golden valid；pseudo pixel-exact；
- RAW 区域 pixel-exact、pair 规则/收敛 OK、stats `sgm_ready=1`/`rect_done=1`/`sgm_started=1`/`sgm_done=1`、error levels 0；`err_flags=0x0008` 仅 RAW_STARVE；
- **结果文件说明**：该 CLI 进程启动时 FRAME 正则尚未包含 `pair_p/pseudo_crc` 字段，导致 runner 初次计算误判 FAIL；用修复后的同一检查逻辑重新计算并写入 `result.json`（原结果保留为 `result.pre_reverify.json`，并有 `reverify_note`）；这是 runner 解析 bug，不是 DUT 失败。M2 的 `full_stub` 用修复后的 runner 从运行到判定完整 PASS。

> 数值比较使用参考模型 golden（`Bench/datapath/ref_model.py`，已在固定 Adirondack 对上与 `Verification_model/img_d64_exp_out.hex` bit-exact 校验）；真实对的完整 golden 在 `assets/real_pair_d64/`。LUT 为 identity，因此该结果验证的是**未校正真实对上的冻结 D64 算法与数据通路**，不等于畸变校正/LUT 精确性。

### 4.1 RTL 修复后的 PnR 签核（v0.16-FULL）

`pdsflow_build_start(project=soc_top, flow="pnr")` → job **`20261225-161243-f215`**：**passed**，exit 0，wall **1128.71 s**（约 18m49s），`Process "Generate Bitstream" done.`；新报告 `report_timing.rtr` = **All Constraints Met.**，0 violated paths：
- Setup Slow 各项 0 failing（worst 为 `ddrphy_sysclk→phy_dq_sysclk_1 +0.099`，其余 `ddrphy_sysclk→phy_dq_sysclk_0 +0.127`、`soc_tmds +0.359`、`soc_pix +0.902`、`soc_sgm +1.708`、`aclk100 +2.273`、`cam1 +1.953`、`cam2 +1.093` ns 等）；
- Hold/Recovery/Removal/MPW/Skew Slow+Fast 全部 0 failing；Skew forward slow +0.232 / fast +0.102，reverse +0.137 / +0.723；
- 资源：CLMA 11,809/30,075（40%）、DRM(grid) 112/415、GPLL 4/10（余 6）、PPLL 2/10、HSSTLP_PLL 0/4；
- 新位流 SHA-256 **`0C1FFDF39EFD78CC5F5B3EBD37593C6008F180177BCB44B654EAA5CDC19C8164`**；已冻结到 `hw/soc/release/v0p16_full/`（含 report + README），并复制为 top-level `soc_top_v0p16_full.sbit` / `report_timing_v0p16_full.rtr`；job 快照在 `hw/soc/build/pdsflow_jobs/20261225-161243-f215/`。
- 与旧 v0.15-CLK4（`C1C7C98C…`）payload 不同（content_changed），旧位流不含 SGM boot-init 修复，不再作为当前交付基线。

## 5. 已发现的真实性能缺口：计算期间显示 fetch underrun

M2/M3 都观察到：当 `rect`/`SGM` 计算活跃、总线有大量读写时，单条 display fetch 引擎在部分帧上会落后，表现为**右 RAW 区域约 56 条全零行**（左 RAW 完整；不是位翻转/数据损坏）。M2 运行：15 帧中 6 帧完整、8 帧 incomplete、0 bad；M3 同现象。

当前 full 模式检查的诚实处理：
- 把“形状/SHAPE、非黑其它区、lowbit 错误”仍当硬错误；
- 把这种 RAW 行缺失帧归为 **incomplete display frame**（在 `result.checks.hdmi_no_bad_frames.detail` 与结果字段中计数）；
- RAW/PSEUDO 的 golden 检查只使用完整帧，最终收敛帧要求完整（已满足）；
- 因此当前 PASS 的准确含义是：**在完整显示帧上 rect/pseudo/SGM 数值与数据通路通过；显示 fetch 在计算负载下存在真实带宽/仲裁 underrun，待修**。
- 可能修复方向（后续）：`soc_rect_engine` 的 LUT row 读取由 40×单 beat 改为 5×8-beat burst；`soc_sgm_in_dma` 由 ARLEN=0 单 beat 读优化为 burst；display fetch 提高优先级/加深行缓冲；评估 interconnect 仲裁与 SGM bridge AXI-Lite 流控。这个问题在 raw_axiram（无计算）中不存在。
- **2026-12-25 已做 DDR/axi_ram 流量统计与根因排查**：新增 TB `DDRSTAT`/`DDR_STATS`（DDR slave + 8 个 master 的事务/字节/等待统计），诊断结果见 [PERF_DDR_BANDWIDTH_DIAGNOSIS.md](PERF_DDR_BANDWIDTH_DIAGNOSIS.md)。结论：**总字节带宽仅约 223 MB/s（约 5.6% 峰值），不是带宽不足；是 RTL 单 beat 事务（rect LUT 读等）+ 单事务串行 `axi_interconnect` 的仲裁/延迟瓶颈**。full_stub 160ms 诊断 job `20261225-213521-ea46`：AR=134,496 中 91,296（67.9%）为 len0；display `m_ar_stall[4]=1,597,480` cycles（8.0%）vs raw 基线 2.1%。
- **2026-12-26 AXI 事务优化（未改 `axi_interconnect`）**：`soc_rect_engine` 的 LUT row/source row 读取改为 5×8-beat burst；`soc_sgm_in_dma` 改为每 256 px 左右各一次 8-beat burst；`soc_pseudo_writer` mask 行读取改为受 4 KB 边界保护的 3-beat burst（越界行回退单 beat）。4 KB 边界已离线核查 12,000 个 burst 地址范围，0 violation。160ms perf probe：AR 134,496→59,572、AR len0 91,296→48、display m_ar_stall 1,597,480→776,749 cycles、incomplete frames 8→0。**full_stub job `20261226-010651-d0c0` PASS（11/11），0 incomplete frames，wall 432.58s / sim 174.87ms**（优化前 624.9s / 258.13ms）。详细结果/表见 `PERF_DDR_BANDWIDTH_DIAGNOSIS.md` §6；`full_rtl` 与 PnR 复跑结果以对应 job 的最新结果为准。

## 6. 回归（RTL 修复后）

- `boot_check`（raw_axiram）：PASS，job `20261225-…`（约 10.8 s wall）。
- `e2e_raw_3pairs`（raw_axiram）：PASS，wall 256 s，sim 108.25 ms（原有合成 A/B/C 三对）。
- `e2e_raw_real_1pair`（raw_axiram + 真实对）：PASS，wall 80 s，sim 33.3 ms。
- 说明：`raw_axiram` idle stub 在 auto-init 后 init 失败，`sgm_ready=0` 继续阻塞 compute；M1 行为与 golden 不变。

## 7. 关键文件/复现

- 真实对与 golden：`hw/soc/sim/link/assets/real_left_640x480.png`、`real_right_640x480.png`、`real_pair_golden.json`、`assets/real_pair_d64/`、`hw/soc/tools/real_pair_golden.py`
- SGM stub：`hw/soc/sim/link/bench/hwsim/sgm_axil_top_full_stub.sv`
- runner: `hw/soc/sim/link/runner/soclink/{build,jobs,imageproc,fullgolden,validate,mcp_server}.py`
- scenarios：`e2e_full_stub_real_1pair.yaml`、`e2e_full_stub_2pairs.yaml`、`e2e_full_rtl_1pair.yaml`、`e2e_raw_real_1pair.yaml`
- 编译探针：`hw/soc/sim/link/bench/build_full_rtl_probe.sh`、`hw/soc/sim/link/M3_FULL_RTL_PROBE.md`
- 运行方式（CLI；长任务建议后台/`wait=false`）：
  `python -m soclink.cli run e2e_full_stub_real_1pair --timeout 2600`（约 10 min）
  `python -m soclink.cli run e2e_full_rtl_1pair --timeout 3600`（约 18 min）
  通过 MCP 时先重启/确认 `soclink` 服务载入新 runner，再 `link_run(scenario=..., wait=false)` + `link_wait`。

## 8. 结论与下一步

- ✅ M2 `full_stub`：真实 rect + 真实 SGM 输入 DMA/bridge + 真实 pseudo writer + 帧管理/显示链路，在真实摄像对上通过；伪彩 golden pixel-exact。
- ✅ M3 `full_rtl`：冻结 D64 真实 SGM RTL 在真实摄像对上通过；与独立 D64 参考模型 golden CRC 一致。
- ⚠️ 待修：计算期间 display fetch underrun（影响显示帧完整性/实时性；不影响当前完整帧上的数值验证结论）。
- ✅ AXI 事务优化（2026-12-26，不改 `axi_interconnect`）：rect LUT/source row 5×8-beat burst、SGM input DMA 8-beat burst、pseudo mask 4KB-safe 3-beat burst；full_stub job `20261226-010651-d0c0` PASS（0 incomplete，432.58s/174.87ms），full_rtl job `20261226-021256-b427` PASS（0 incomplete，866.2s/191.52ms，PSEUDO CRC `7844cafb`）。细节见 `PERF_DDR_BANDWIDTH_DIAGNOSIS.md` §6。
- ✅ PnR 签核已完成：**v0.17-BURST**（`report_timing_v0p17_burst.rtr` All Constraints Met，0 violated；sbit SHA `49153686…1d0b`；release `hw/soc/release/v0p17_burst/`）；v0.16-FULL/v0.15-CLK4 为历史版本，旧 v0.15 位流不含 auto-init 修复，不再作为当前交付基线。
- 📷 验收图册/报告（修订版 4）：`hw/soc/sim/reports/acceptance_v0p17/ACCEPTANCE_REPORT.md`（及 `acceptance_report.html`、`figures/`、`metrics.json`）。**视觉验收主证据**为 clean D=64 Adirondack 像对 full_rtl job `20261226-074319-a73b`（PASS 11/11，0 incomplete；RTL HDMI 采集 PSEUDO vs MATLAB R2023a clean 直接运行同 JET32 映射：0/307,200 差异，CRC32 均 `a0697762`，valid 300,160；rect CRC `ee85b438/deba3dc5`）；原 real_pair job `20261226-021256-b427` 作为逐位功能等价附录（PSEUDO 0/307,200 差异，CRC32 `7844cafb`），其 full_rtl/MATLAB 输入使用 identity LUT、**未做真实极线校正**（约 2 px 垂直失配），视差噪声大，**不作为视觉质量验收**；MATLAB `rectifyStereoImages(stereoParams)` 诊断确认正确极线校正后 dy=+2→0、grad_x 6.98→4.88、结构明显恢复（`figures/15_matlab_diagnosis_realpair.png`、`matlab_rectified_check/`）。**已将用户提供的 `rectification_lut_left/right.raw` 真正接入 RTL 的 profile `full_rtl_calib`**：旧 raw LUT job `20261226-154137-de56` PASS 11/11（PSEUDO CRC `6151e728`，0/307,200 差异），但 raw LUT 的 R1_rect/R2_rect 相同导致 ~-2px 垂直残差、视觉偏噪（旧证据保留 `figures/16_calibrated_real_pair_board.png`、`17_matlab_real_calib_disparity.png`、`matlab_real_calib_lut/`）。**按 MATLAB stereoParams 逐目 R1/R2 重新生成新 LUT（`hw/soc/tools/gen_stereoparams_rect_lut.m`；CRC 80f7343d/389c9427）并在原有无效像素掩码控制下确认标定正常**（MATLAB 新 LUT base grad_x 5.017 vs 旧 6.431；cost48_left 4.995；重投影误差 0.103/0.102 px；`figures/18_stereoparams_lut_validation.png`、`matlab_stereoparams_rect_lut/`）；新 LUT 接入 RTL 后 job `20261226-182049-5d29` **PASS 11/11，0 incomplete，sim 191.519 ms/wall 736.75s；RECT CRC `4ce30663/630e565d/b937d512/f5ded48a`；PSEUDO CRC `4274dcdd`，0/307,200 差异，valid 293,094**（`figures/19_stereoparams_lut_rtl_board.png`）。MATLAB 直接 0..63 jet 与硬件 JET32 0..31 色标不同，公平对比用同 JET32 语义。另含标定 LUT 旧版离线预览（非 RTL 仿真、未与 rectifyStereoImages 等价验证）与 MATLAB D=64 Adirondack 原始存档参考。生成脚本 `hw/soc/tools/make_acceptance_artifacts.py`。
- ⚠️ 待做：真实 DDR3 并发、pin 级 TMDS、真实相机 SCCB/电气、上板 QSPI/Flash 等仍需后续 P4 阶段；`unitreg` MCP 包装等自动化后续项。
