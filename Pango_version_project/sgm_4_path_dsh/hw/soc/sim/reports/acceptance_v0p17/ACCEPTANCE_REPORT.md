# SGM 全链路仿真验收报告（v0.17-BURST）

日期：2026-12-26

**结论：PASS。** 真实双目像对经过完整 `full_rtl` 链路（真实 D=64 SGM RTL + 真实 rect / pseudo writer / display 路径），
11/11 项检查通过，0 incomplete display frame；SGM 输出经 HDMI PSEUDO 实际采集后，与 MATLAB R2023a 真实像对运行结果的
逐像素映射完全一致：**0 / 307,200 像素差异，RGB565 CRC32 均为 `7844cafb`**。

![验收主图](figures/04_acceptance_board.png)

---

## 1. 验收对象与构建

| 项目 | 值 |
|---|---|
| 设计版本 | **v0.17-BURST**（boot-auto-init 修复 + AXI 事务 burst 优化；未改 `axi_interconnect`） |
| 位流 | `soc_top_v0p17_burst.sbit`，SHA-256 `49153686ae85883e58348dc0a96d6c295c6f07bb3035fdbc3493f5558aee1d0b` |
| 位流发布目录 | `hw/soc/release/v0p17_burst/` |
| 本次 main 验收 job | **`20261226-021256-b427`**，`e2e_full_rtl_1pair`，status=passed / verdict=PASS |
| 仿真时间 | 191.519155 ms（wall 866.2 s，Verilator 5.020 / WSL Ubuntu，full_rtl build `c2c8791d…`） |
| DUT 参数 | 640×480，D=64，P1=3，P2=24，INVALID=48，CONF_THRESH=8，BACKEND_CFG=3，FILL_MAX_DIST=0，SUB_FRAC_BITS=4 |
| 输入像对 | `real_left_640x480.png` / `real_right_640x480.png`（来自原型机 HDMI 拍摄照片的左右相机原始视图；640×480 RGB，RGB565 进入 DVP/RAW 链路） |
| 存储模型 | Gate E `axi_ram` + 真实 DDR3 采集的单 master 延迟 profile `lat_profile_v1`（不是实板 DDR3 并发/刷新模型） |

### 1.1 通过项（11/11）

| 检查 ID | 结果 |
|---|---|
| `e2e_all_pairs_displayed` | PASS |
| `e2e_pseudo_all_pairs_displayed` | PASS |
| `hdmi_e2e_done` | PASS |
| `hdmi_frame_shape` | PASS |
| `hdmi_no_bad_frames` | PASS |
| `hdmi_sequence_strict` | PASS |
| `hdmi_regions_pixel_exact` | PASS（dumped 2/2 region frames 与 RGB565 golden 逐像素一致） |
| `full_rect_corr_ok` | PASS（RECT CORR gray/mask CRC 全部匹配） |
| `full_pseudo_golden_ok` | PASS（PSEUDO CRC `7844cafb` 匹配 reference golden） |
| `full_pseudo_pair_rule_ok` | PASS（converged=true，0 violations，末帧 complete disp=10 pair_l=0 pair_p=0） |
| `full_sgm_stats_ok` | PASS |

运行时状态：`sgm_ready=1`、`lut_valid=1`、`rect_done=1`、`sgm_started=1`、`sgm_done=1`、`paired=18`、
`aborts=0`、`bus_err=0`、`br_err_flags=0`、`rect_err=0`、`sink_err=0`、`in_dma_err=0`、`disp_err=0`。
`err_flags=0x0008` 仅为 `ERR_RAW_STARVE`（计算占用期间 RAW 帧槽竞争计数），**不是 display fetch error，也没有数据损坏**。
11 个显示帧中 **incomplete_frame_count=0**。

---

## 2. 原始图像输入

![原始输入像对](figures/01_input_pair.png)

- 左/右原始输入：`images/01_raw_left.png`、`images/01_raw_right.png`（640×480 RGB）。
- 来源：原型机 HDMI 拍屏照片裁剪（2 px 内缩 + Lanczos 到 640×480），含拍屏摩尔纹/噪声，作为功能验收输入，不作为图像质量计量基准。
- 两个相机均经真实 DVP capture → `soc_cam_dma` → RAW slot；`hdmi_regions_pixel_exact` 证明 HDMI 采集到的 RAW 左/右区域与输入的 RGB565 golden 逐像素一致。

---

## 3. 极线 / 畸变校正阶段

### 3.1 本次 `full_rtl` 仿真使用的 RTL 校正输出（identity LUT）

![校正阶段 identity LUT 输出](figures/02_rect_identity_pair.png)

- 本次验收 run 的 `soc_rect_engine` 使用 preload 的 **identity LUT**（`dx=dy=0`）；这是为真实像对打通全链路使用的基线配置，
  因此输出是灰度化后的原始几何（左右图分辨率 640×480，有效矩形 639×479，最后一行/列按 bilinear 双 tap 边界规则置黑）。
- RTL 实际 CORR 平面（DDR 写入）的 CRC32：
  - `gray_l_crc = daa69f98`，`mask_l_crc = 210d6a19`
  - `gray_r_crc = da9318ce`，`mask_r_crc = 210d6a19`
  - 与 `real_pair_d64` golden 的 `got == expected`，`full_rect_corr_ok = PASS`。
- 有效像素：306,081 / 307,200（639×479）；无效 1,119（最后一行 640 + 最后一列 479，重叠 1）。
- gray 均值：左 79.63，右 73.60（0..255）。

> 说明：这一部分证明的是 **rect_engine 通路、LUT 读取、bilinear 双 tap 边界、CORR 写回/CRC 与 mask 生成被 RTL 正确执行**；
> 由于输入像对没有经过真实标定 LUT 的几何校正，identity LUT 不实现实质畸变/极线形变。

### 3.2 使用项目标定 LUT 的离线预览（补充展示，不是本次 RTL 仿真结果）

![标定 LUT 离线预览](figures/02b_rect_calibrated_preview.png)

- 使用 `Reference_project/PGL50H/calibration/rectification_lut_left.raw` / `rectification_lut_right.raw`
  （Q4.3 int8，每像素 `[dx, dy]`；已与 `rectification_lut.mat` 的 `relX/relY_left_i8` 逐字节核对：614,400 / 614,400 字节一致）。
- 使用与 `soc_rect_engine` 完全一致的离线 golden 算术 `real_pair_golden.rect_apply()` 对真实原始像对生成预览：
  - 左目有效 300,841 / 307,200；右目有效 303,535 / 307,200（边界外双 tap 置黑）；
  - 本图仅用于展示项目复合畸变+极线校正 LUT 的实际效果，**不是 `full_rtl` 本次 run 的输入/输出**；
  - 本次验收位流仍以 3.1 的 identity-LUT RTL 结果为准。

---

## 4. SGM 模块输出与 MATLAB 输出对比

### 4.1 MATLAB R2023a 真实像对直接运行

为避免只引用历史参考，本次在同一真实像对（identity-LUT 校正后的 `real_pair_left/right_gray_rect`）上直接执行了 MATLAB R2023a
`sgm_img_flow(640,480,64,'real_pair')`（在临时目录运行，不污染仓库）：

| MATLAB 真实像对运行指标 | 值 |
|---|---:|
| `disp_int` 均值 / 范围 | **32.0425 px** / 0..63 |
| `disp_final`（Q12.4）均值 / 范围 | **32.9344 px** / 0..1008（即 0..63 px） |
| `valid_raw` | **93,869 / 307,200（30.5563%）** |
| `valid_filled` | **307,200 / 307,200（100%）** |
| `confidence` 均值 / 最大 | 6.4365 / 78 |
| 输出 result words | `real_pair_exp_out.hex`，SHA-256 `64a8d17c6627d1e7331559e3a2512f08529566b289485c3ebcb06e34e613628f` |
| 与已提交 Python golden 的 words 比较 | **SHA-256 完全相同，307,200 words 0 差异** |

![MATLAB 真实像对直接输出](figures/06_matlab_real_pair_disparity.png)

MATLAB 直接输出文件已保存在 `matlab_real_pair/`：
`real_pair_matlab_disparity_color.png`（0..63 jet 伪彩）、`real_pair_matlab_disparity_vis.png`（灰度）、
`real_pair_matlab_disparity_raw.png`（16-bit raw）、`real_pair_backend_stats.txt`。

> 注意：MATLAB 这张 `real_pair_matlab_disparity_color.png` 使用的是 `jet(256)` 覆盖全部 0..63 级；
> RTL 的 `soc_pseudo_writer` 使用的是 **JET32**（仅 32 色，`d_raw=(disp_final+8)>>4` 后饱和到 0..31），
> 因此两者直接看颜色会不同。公平的硬件对比是将同一份 MATLAB 64-bit result words 按 `soc_pseudo_writer` 的 JET32 映射生成参考 PSEUDO，再与 RTL 的 HDMI PSEUDO 采集逐像素比较（见 4.2）。

### 4.2 RTL SGM 输出（HDMI 实际采集）vs MATLAB 参考 PSEUDO

![SGM RTL vs MATLAB 参考 PSEUDO](figures/03_sgm_vs_matlab_pseudo.png)

- RTL 侧：`full_rtl` job `20261226-021256-b427` 的 `cap_pseudo_0.hex`，是 HDMI 显示区域实际采集的 640×480 RGB565 PSEUDO 像素（不是测试平台直接生成的图）。
- 参考侧：MATLAB R2023a 真实像对运行得到的 `real_pair_exp_out.hex`（SHA 与已提交 Python golden 相同），按 `soc_pseudo_writer` 的 JET32/mask/fill 语义生成参考 PSEUDO。
- 对比结果：

| 指标 | RTL 采集 | MATLAB 参考（同 JET32 语义） |
|---|---:|---:|
| RGB565 像素 CRC32 | **`7844cafb`** | **`7844cafb`** |
| valid（非黑）像素 | 301,626 / 307,200 | 301,626 / 307,200 |
| 黑像素 | 5,574 | 5,574 |
| 逐像素差异 | **0 / 307,200** | — |
| 最大绝对差（RGB565） | **0** | — |

同一比较的逻辑实现也由 `result.json.full.pseudo_checks` 确认：`capture_crc=7844cafb`、`expected_pseudo_crc=7844cafb`、`crc_golden_ok=true`。

### 4.3 已归档的 MATLAB D=64 Adirondack 参考（独立第二参考）

![MATLAB D=64 Adirondack 参考](figures/05_matlab_d64_reference.png)

`Verification_model/` 中保存了 MATLAB R2023a 对 Adirondack 立体像对的 D=64 参考结果：
`img_d64_exp_out.hex`（SHA-256 `3af89ad2…`）、`img_d64_reference.mat`、`img_d64_matlab_disparity_color.png` / `vis` / `raw`。
统计：`disp_int` 均值 23.92 px、`disp_final` 均值 24.24 px、`valid_raw` 163,149 / 307,200（53.11%）、`valid_filled` 100%。
该参考用于证明 Python 参考模型与 MATLAB 的 D=64 SGM + backend 逐位一致；真实像对则以 4.1/4.2 的直接 MATLAB 运行结果为准。

---

## 5. 数值汇总与证据文件

- `metrics.json`：本报告所有图片/CRC/统计的可机读版本（含 job、checks、rect、pseudo、MATLAB、来源文件）。
- `figures/04_acceptance_board.png`：总览验收板（原始输入 → RTL 校正 → SGM RTL vs MATLAB）。
- `figures/03_sgm_vs_matlab_pseudo.png`：RTL HDMI 采集 vs MATLAB 参考 PSEUDO vs 差异（全黑）。
- `figures/06_matlab_real_pair_disparity.png`：MATLAB R2023a 真实像对直接输出。
- `figures/02b_rect_calibrated_preview.png`：标定 LUT 离线预览（非本次 RTL run）。
- `figures/05_matlab_d64_reference.png`：MATLAB D=64 Adirondack 已归档参考。
- `images/`：每张原始/分解 PNG（640×480 原始分辨率）。
- `matlab_real_pair/`：MATLAB 真实像对直接输出的 color/vis/raw PNG + backend stats。

### 5.1 复现

```bash
# full_rtl 验收（soclink MCP 或 CLI）
link_run(scenario="e2e_full_rtl_1pair")
# 或 WSL/runner: python -m soclink.cli run e2e_full_rtl_1pair --timeout 3600

# 重新生成本验收图片/指标（使用已通过的 job 与现有 MATLAB/golden 资产）
python hw/soc/tools/make_acceptance_artifacts.py \
  --job-dir hw/soc/sim/link/artifacts/jobs/20261226-021256-b427 \
  --out-dir hw/soc/sim/reports/acceptance_v0p17
```

MATLAB 真实像对直接运行（临时目录，输入 = identity-LUT 校正灰度 PNG）：

```matlab
cd('.../Verification_model');
sgm_img_flow(640, 480, 64, 'real_pair');
```

---

## 6. 验收边界（如实说明）

1. 真实像对来源是原型机 HDMI 屏摄照片，存在摩尔纹/噪声/未标定几何；使用 identity LUT 运行 `full_rtl`，因此第 3.1 节证明的是 rect 通路/CRC 正确性，而不是标定后极线误差指标。第 3.2 节标定 LUT 预览为离线 golden 展示，不是 RTL 仿真。
2. 存储侧是 Gate E `axi_ram` + `lat_profile_v1` 延迟模型，不是真实 DDR3 并发/刷新/板级信号完整性；真实 DDR3 并发、pin 级 TMDS、真实相机 SCCB/电气、上板 QSPI/Flash 仍未在本报告验证。
3. `soc_pseudo_writer` 的 JET32 只接收 32 级（d≥31 饱和），与 MATLAB 0..63 全彩 jet 图外观不同；比较采用相同 JET32 语义 + 逐像素结果。RTL 侧只采样到 HDMI PSEUDO 像素，未导出每像素原始 64-bit result word；原始 words 一致性由 MATLAB ↔ Python golden 逐位一致保证，RTL 侧由 PSEUDO 全帧 0 mismatch 及 `full_sgm_stats_ok` 验收支撑。
4. 完整签核见位流 `v0p17-BURST`（PDS PnR All Constraints Met，0 violated；Setup Slow worst +0.103 ns；CLMA 50%、FF 21%、LUT 38%）；本报告的 MATLAB 真实像对运行不改变已签核 RTL/位流。
