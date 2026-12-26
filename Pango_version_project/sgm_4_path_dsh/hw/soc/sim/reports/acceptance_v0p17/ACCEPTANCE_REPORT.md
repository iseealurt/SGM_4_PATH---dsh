# SGM 全链路仿真验收报告（v0.17-BURST）

日期：2026-12-26（修订版 2：更正 real_pair 未做极线校正的诊断；补充干净像对视觉验收）

## 0. 先说明：为什么之前那两张图看起来“完全不一样”

之前展示的两类图**不是同一种色标下的可直接比较对象**，而且原 real_pair 在 identity LUT 下未做极线校正，本身不适合做视觉质量验收：

1. **色标/映射不同**：
   - `03_sgm_vs_matlab_pseudo.png` 右图是 MATLAB 的 64-bit result words 经过 RTL 同款 **`soc_pseudo_writer` JET32**（仅 32 色，`d_raw=(disp_final+8)>>4` 后饱和到 **0..31**）映射；左图是 RTL 从 HDMI 实际采集的 PSEUDO。两者**逐像素完全一致**（0 / 307,200 差异，CRC32 都是 `7844cafb`）。
   - `06_matlab_real_pair_disparity.png` 是 MATLAB `sgm_img_flow` 直接 `imwrite` 的 `jet(256)` 彩图，覆盖完整 **0..63**；RTL JET32 只显示 0..31，且高视差全部饱和成暗红，所以肉眼看“颜色完全不一样”。这不是数值不一致，是比较时用了不同色标。
2. **更关键（已更正）：真实 real_pair 的 MATLAB/RTL 输入使用的是 identity LUT，没有做真正的极线校正**。左右图存在约 **2 px 全局垂直失配**（全局最佳整数平移 dx=33, dy=+2；MAD 30.02→17.66），未拉正极线时 5×5 Census 按行匹配会大量出错 → 该输入的 SGM/视差输出噪声大，**不能作为视觉质量验收**。它只能证明：**对同一输入，RTL 与 MATLAB 参考算法 bit-exact 一致**（独立 MATLAB R2023a 实跑 words SHA-256 与 Python golden 相同，均为 `64a8d17c…`；两边经同一 JET32 映射后 0 mismatch）。
   > 更正：之前“屏摄/摩尔纹导致污染”的归因不准确（用户已确认没有拍屏）；MATLAB `rectifyStereoImages(stereoParams)` 验证显示，做正确极线校正后垂直失配消失、视差图结构明显恢复（详见附录 A.1）。
3. 另外，标定 LUT 预览（`02b_rect_calibrated_preview.png`）是离线展示，不是本次 `full_rtl` 仿真输入；不能拿它当“RTL 标定校正结果”。

**因此本修订版新增了一次干净、已对齐的 D=64 Adirondack 像对 `full_rtl` 真实仿真 job（`20261226-074319-a73b`）作为视觉验收主证据**；原 real_pair 保留为“逐位功能等价”附录。

---

## 1. 视觉验收主结果（clean D=64 Adirondack 像对）

![clean 视觉验收主图](figures/14_clean_acceptance_board.png)

- Job：**`20261226-074319-a73b`**，scenario `e2e_full_rtl_clean_d64_1pair`，profile `full_rtl`（真实 D64 SGM RTL）；**PASS 11/11 checks，0 incomplete frames**；sim 191.519155 ms，wall 840.57 s（build hash `c2c8791d…`，cache hit）。
- 输入：由 MATLAB D64 Adirondack 灰度参考 `img_d64_left_q.png` / `img_d64_right_q.png` 生成 R=G=B 的 640×480 RGB PNG（`assets/clean_d64_left_640x480.png` / `clean_d64_right_640x480.png`），经真实 DVP→RAW→identity-LUT rect→SGM→pseudo writer→HDMI 全链路。
- RECT CRC32（RTL 实际写回）：`gray_l=ee85b438`、`mask_l=210d6a19`、`gray_r=deba3dc5`、`mask_r=210d6a19`，与 identity golden 完全匹配（`full_rect_corr_ok=PASS`）。
- **SGM RTL HDMI 采集 PSEUDO vs MATLAB R2023a clean_d64 参考 PSEUDO**：
  - RTL `cap_pseudo_0.hex` CRC32 **`a0697762`**，MATLAB 参考（同 JET32 语义）CRC32 **`a0697762`**；
  - valid 300,160 / 307,200，black 7,040；
  - **逐像素差异 0 / 307,200，max|diff| = 0**；
  - `full_pseudo_golden_ok=PASS`、`full_pseudo_pair_rule_ok=PASS`、`full_sgm_stats_ok=PASS`。
- MATLAB R2023a 干净像对直接运行（`sgm_img_flow(640,480,64,'clean_d64')`，输入 = 精确 RGB565→gray8 identity rect 输出）：
  - `disp_int` 均值 **24.37 px**（0..63）；`disp_final` 均值 **24.73 px**（Q12.4 0..1008）；
  - `valid_raw` **123,173 / 307,200（40.10%）**；`valid_filled` **307,200（100%）**；
  - 输出 `clean_d64_exp_out.hex` SHA-256 `cfe28c12ea00c54c03f5cf577bce4f34a7f0a4b47fd1b9d2a6446415089cfa28`；
  - 文件在 `matlab_clean_d64/`（color/vis/raw PNG、backend stats、exp_out.hex）。
- MATLAB 直接输出彩图（`jet(256)` 0..63）与灰度图见 `figures/13_clean_matlab_disparity.png`；RTL PSEUDO 的 JET32 0..31 饱和是硬件伪彩固定语义，虽然高视差呈暗红，但**图像结构清晰、左右目匹配合理、与 MATLAB 同语义映射 0 差异**。

### 1.1 通过项（clean full_rtl，11/11）

`e2e_all_pairs_displayed`、`e2e_pseudo_all_pairs_displayed`、`hdmi_e2e_done`、`hdmi_frame_shape`、`hdmi_no_bad_frames`、`hdmi_sequence_strict`、`hdmi_regions_pixel_exact`、`full_rect_corr_ok`、`full_pseudo_golden_ok`、`full_pseudo_pair_rule_ok`、`full_sgm_stats_ok` 全部 PASS。

运行时状态：`sgm_ready=1`、`lut_valid=1`、`rect_done=1`、`sgm_started=1`、`sgm_done=1`、`paired=18`、`aborts=0`、`bus_err=0`、`br_err_flags=0`、`rect_err=0`、`sink_err=0`、`in_dma_err=0`、`disp_err=0`；`err_flags=0x0008` 仅为 `ERR_RAW_STARVE`（计算占用期间 RAW 帧槽竞争计数），非数据/显示错误；`converged=true`，0 violations；11 显示帧 0 incomplete。

---

## 2. 验收对象与构建

| 项目 | 值 |
|---|---|
| 设计版本 | **v0.17-BURST**（boot-auto-init 修复 + AXI burst 优化；未改 `axi_interconnect`） |
| 位流 | `soc_top_v0p17_burst.sbit`，SHA-256 `49153686ae85883e58348dc0a96d6c295c6f07bb3035fdbc3493f5558aee1d0b` |
| 发布目录 | `hw/soc/release/v0p17_burst/` |
| 视觉验收 job | **`20261226-074319-a73b`**（clean D=64 Adirondack） |
| 原 real_pair（identity LUT、未校正）功能等价 job | **`20261226-021256-b427`**（见附录 A） |
| MATLAB | R2023a（`D:\matlab\bin\matlab.exe`；Reference `Verification_model/sgm_img_flow.m` 等） |
| 仿真器/存储模型 | Verilator 5.020 / WSL Ubuntu；Gate E `axi_ram` + `lat_profile_v1`（非实板 DDR3 并发模型） |
| SGM 参数 | 640×480，D=64，P1=3，P2=24，INVALID=48，CONF_THRESH=8，BACKEND_CFG=3，FILL_MAX_DIST=0，SUB_FRAC_BITS=4 |
| 通过回归 | clean full_rtl PASS；原 real_pair full_rtl PASS；full_stub PASS；raw_axiram PASS；v0.17 PnR All Constraints Met |

---

## 3. 附录 A：真实相机像对（identity LUT、未做极线校正）的逐位功能等价（非视觉质量验收）

真实相机像对在 full_rtl/MATLAB 中使用 **identity LUT**，没有做真实极线校正（约 2 px 垂直失配）；**该输入下视差图噪声大、不适合作为质量展示**。但它在功能上证明 RTL 与 MATLAB/参考模型在同一输入上一致：

![真实像对逐位功能等价（非视觉质量验收）](figures/04_acceptance_board.png)

- Job **`20261226-021256-b427`**：full_rtl `e2e_full_rtl_1pair`，**PASS 11/11，0 incomplete frames**，sim 191.519155 ms，wall 866.2 s。
- RECT CRC32：`gray_l=daa69f98`、`mask_l=210d6a19`、`gray_r=da9318ce`、`mask_r=210d6a19`（匹配 identity golden）。
- **MATLAB R2023a 真实像对直接运行**（`sgm_img_flow(640,480,64,'real_pair')`，输入 = identity-LUT 校正真实灰度）：
  - `disp_int` 均值 32.0425 px；`disp_final` 均值 32.9344 px；`valid_raw` 93,869（30.56%）；`valid_filled` 307,200（100%）；
  - `real_pair_exp_out.hex` SHA-256 `64a8d17c6627d1e7331559e3a2512f08529566b289485c3ebcb06e34e613628f`，与 Python golden 307,200 words **0 差异**。
- RTL HDMI 采集 PSEUDO（`cap_pseudo_0.hex`）CRC32 **`7844cafb`** == MATLAB 参考（同 JET32 语义）**`7844cafb`**；valid 301,626，black 5,574；**0 / 307,200 差异**，max|diff|=0。
- 文件：`matlab_real_pair/`（MATLAB R2023a 直接输出 color/vis/raw PNG + backend stats）；`figures/03_sgm_vs_matlab_pseudo.png`（RTL vs MATLAB 同 JET32 语义 vs diff）；`figures/06_matlab_real_pair_disparity.png`（MATLAB 直接 jet 0..63 彩图/灰度图）。

### A.1 用 MATLAB 直接诊断：未做极线校正的影响（已实跑）

![MATLAB 诊断汇总](figures/15_matlab_diagnosis_realpair.png)

用 `Verification_model` 的同一套 MATLAB 函数（`census_5x5_ref` → `sgm_matching_cost_ref` → `sgm_4path_ref` → `sgm_backend_ref`，D=64/P1=3/P2=24/INVALID=48）对 real_pair 做诊断，并用 `Reference_project/PGL50H/calibration/stereo_calibration_results.mat` 的 `stereoParams` 在 MATLAB 中执行 `rectifyStereoImages(..., 'OutputView','valid')`（完整原始数据见 `matlab_rectified_check/metrics.txt`）：

| MATLAB 诊断变体（同款算法） | valid_raw | low-confidence (<8) | confidence mean | disp 均值 / std | 水平梯度 grad_x |
|---|---:|---:|---:|---:|---:|
| real_pair identity-LUT（无校正） | 30.56% | 68.12% | 6.44 | 32.04 / 17.17 | **6.98** |
| **real_pair + MATLAB rectifyStereoImages（620×469）** | **32.1%** | **66.5%** | **6.63** | 27.72 / 17.19 | **4.88** |
| **对照：干净 Adirondack 像对** | **53.11%** | **45.35%** | **11.67** | 23.92 / **12.20** | **0.99** |

诊断结论：

- identity-LUT 输入全局最佳整数平移为 `dx=33, dy=+2`（零平移 MAD 30.02 → 17.66）；左右图存在约 2 px 全局垂直失配，且没有做真实标定极线校正。
- 使用 MATLAB `stereoParams` 做 `rectifyStereoImages` 后：校正图 620×469、valid mask 100%，**全局垂直偏移 dy 由 +2 降为 0**，MAD 17.61；SGM `valid_raw` 30.6%→32.1%、low-confidence 68.1%→66.5%、conf 6.44→6.63、水平梯度 grad_x 6.98→4.88，filled disparity 图的抱枕/床/背景结构明显恢复。
- 同一 MATLAB 算法在干净 Adirondack 像对上输出平滑合理（valid_raw 53.11%、conf 11.67、grad_x 0.99），说明 **MATLAB/RTL SGM 算法本身没有 bug**；问题是 **real_pair 的输入没有做极线校正**（之前“屏摄/摩尔纹”归因已更正）。校正后剩余的无纹理/遮挡区噪声属于固定 SGM/backend 参数与场景限制。
- real_pair 当前只能用于 **RTL↔MATLAB 同一身份输入逐位功能等价**；视觉验收用第 1 节 clean D=64 Adirondack 真实 full_rtl run；若要用真实相机做视觉验收，RTL 的 rect 需要加载真实标定极线校正 LUT（当前 full_rtl real_pair 用的是 identity LUT，未做这一步）。

### A.2 用户标定 LUT 已接入 RTL 仿真（full_rtl_calib，2026-12-26）

已把用户提供的 `Reference_project/PGL50H/calibration/rectification_lut_left.raw` / `rectification_lut_right.raw`（Q4.3 dx,dy，每目 614400 B）真正接入 RTL 仿真：

- 新增 profile **`full_rtl_calib`**（`hwsim/soc_lut_preload_calib.sv` + `hwsim/lut_calib/lut_*.hex`；通过既有 `u_lut_loader` 写 DDR，header/LUT CRC 校验：LUT CRC `226491f5` / `430bef9d` 均通过）；场景 `e2e_full_rtl_real_calib_1pair`；
- **job `20261226-154137-de56`：PASS 11/11 checks，0 incomplete frames**，sim 191.519155 ms / wall 732.94 s；
- RECT CRC32（RTL 实测，标定 LUT golden 完全匹配）：`gray_l=044dab8c`、`mask_l=cc745c7c`、`gray_r=4aa61a97`、`mask_r=661d3e47`；valid 300,841 / 303,535；
- MATLAB R2023a 对标定校正后 gray 对直接运行 `sgm_img_flow(640,480,64,'real_calib')`：`disp_int` 均值 32.77 px、`valid_raw` 89,702（29.20%）、`valid_filled` 307,200（100%），words SHA-256 `56688cef…`；
- RTL HDMI 采集 PSEUDO vs MATLAB 参考（同 JET32 语义）：**CRC32 均为 `6151e728`，valid 295,618，0 / 307,200 差异，max|diff|=0**；
- 图：`figures/16_calibrated_real_pair_board.png`、`figures/17_matlab_real_calib_disparity.png`；MATLAB 输出/words：`matlab_real_calib_lut/`。

注意：该 raw LUT 仿真在功能上已通过 11/11，但视觉上 real_pair 视差仍偏噪（该 raw LUT 的校正输出仍有约 -2 px 垂直残差，grad_x 6.31；MATLAB 直接用 `stereoParams` 的 `rectifyStereoImages` 为 dy=0、grad_x 4.88）。如要达到干净视觉质量，需要用 `stereoParams`/calibration params 重新生成一版与 `rectifyStereoImages` 一致的 LUT 后再接入；本次先验证了“用户标定 raw LUT 接入 RTL 的完整流程/CRC/golden 可跑通”。

### A.3 MATLAB 掩码实验：排除无效纯黑像素不是解药

按建议在 MATLAB 中对 calibrated-LUT 校正后的 gray 对做掩码实验（`matlab_mask_test/metrics.txt`）：把左/右 valid mask 之外的像素（或仅左/仅右）匹配代价设为 `INVALID=48` 或 `65535`，或把聚合代价覆盖为最大值，结果 `grad_x` 仍为 6.429–6.446（base 6.431），valid_raw 还从 29.20% 略降到 28.62–28.94%；把输入裁到 100% valid 的 580×440 区域仍 `grad_x=6.308`。**因此无效纯黑像素不是污染原因**；问题仍在 raw LUT 的约 -2 px 垂直残差（相对 `rectifyStereoImages(stereoParams)` 的 dy=0、grad_x=4.88），下一步应按 `stereoParams`/calibration params 重新生成 LUT。

### A.4 按 MATLAB `stereoParams` 重新生成 LUT 并重跑（2026-12-26，最终版）

**根因确认**：旧 `rectification_lut_left/right.raw` 使用的 `R1_rect = R2_rect` 是同一矩阵（来自 `calibration_params` 文本）；而 MATLAB `rectifyStereoImages(stereoParams)` 实际使用**逐目不同的 R1/R2**：

- `R1 = [0.99970235 0.00316474 -0.02419096; -0.00322008 0.99999229 -0.00224900; 0.02418366 0.00232623 0.99970483]`
- `R2 = [0.99999160 -0.00123444 -0.00390920; 0.00124338 0.99999662 0.00228536; 0.00390636 -0.00229020 0.99998975]`
- `Krect (full) = fx=fy=608.778526, cx=351.672806, cy=235.808982`

标定质量本身没问题：`stereoParams` 两目 `MeanReprojectionError = 0.1034 / 0.1022 px`（11 个图案）。

**新 LUT**（`hw/soc/tools/gen_stereoparams_rect_lut.m` 用 MATLAB 生成）：

- 取 MATLAB `rectifyStereoImages(stereoParams,'OutputView','full')` 的 691×513 full 视图，crop `ox=28, oy=8` 成 640×480；逐目用真实 `R1/R2`、`cam1/cam2`、畸变系数反算映射，量化为 Q4.3 int8 `[dx,dy]`；
- 文件：`assets/calib_lut/stereoParams_rectification_lut_{left,right}.raw`；CRC32 `80f7343d / 389c9427`；约 222/91 个边缘像素在 ±16 px 范围饱和（只影响边界）；`preload` hex/SV 已同步更新；
- 新 LUT 校正后左右图最佳全局对齐：**dy=0**（旧 LUT 为 -2）、dx=15、MAD 16.57；valid 左 301,868 / 右 301,614（common 297,980）。

**MATLAB 掩码控制逻辑下确认**（D=64/P1=3/P2=24/INVALID=48/conf=8/backend_cfg=3；`matlab_stereoparams_rect_lut/metrics.txt`）：

| 变体 | valid_raw | lowconf | conf | disp 均值/std | grad_x |
|---|---:|---:|---:|---:|---:|
| 旧 raw LUT（未掩码） | 29.20% | 69.54% | 6.18 | 32.77 / 17.86 | 6.431 |
| 新 stereoParams LUT base | 31.20% | 67.52% | 6.49 | 27.67 / 17.41 | 5.017 |
| 新 LUT + invalid mask cost48_both | 30.97% | 67.96% | 6.41 | 27.78 / 17.30 | 5.007 |
| 新 LUT + invalid mask cost48_left | 30.97% | 67.80% | 6.45 | 27.75 / 17.35 | 4.995 |
| 新 LUT + invalid mask cost48_right | 31.19% | 67.68% | 6.45 | 27.71 / 17.35 | 5.030 |
| 对照 MATLAB `rectifyStereoImages(stereoParams,'valid')` 620×469 | 32.1% | 66.5% | 6.63 | 27.72 / — | 4.88 |

结论：**标定参数没有问题；主因是旧 LUT 用了错误的（相同的）R1/R2**。新 LUT 使 dy=-2→0，valid_raw 29.20→31.20%、lowconf 69.54→67.52%、grad_x 6.431→5.017；在原掩码控制逻辑下 `cost48_left` 小幅改善到 4.995（掩码是次要项）。剩余 grad_x ~5（对照 Adirondack 0.99）来自真实场景纹理/遮挡 + 固定 D64/P1/P2/conf/backend 限制，不是标定失败。

**新 LUT 接入 RTL 重跑（`full_rtl_calib` 更新版）**：

- job **`20261226-182049-5d29`：PASS 11/11 checks，0 incomplete frames**，sim 191.519155 ms / wall 736.75 s；
- RECT CRC32（RTL 实测，新 golden 完全匹配）：`gray_l=4ce30663`、`mask_l=630e565d`、`gray_r=b937d512`、`mask_r=f5ded48a`；
- MATLAB R2023a 对新 LUT 校正 gray 对（`real_calib2`）：disp_int mean 27.67 px、valid_raw 95,848（31.20%）、valid_filled 307,200；words SHA-256 `b146a373…`；
- RTL HDMI 采集 PSEUDO vs MATLAB 参考（同 JET32）：**CRC32 均 `4274dcdd`，valid 293,094，0 / 307,200 差异，max|diff|=0**；
- 图：`figures/18_stereoparams_lut_validation.png`（旧 vs 新 vs 掩码 vs MATLAB 对照）、`figures/19_stereoparams_lut_rtl_board.png`（新 LUT RTL 验收板）；MATLAB 数据：`matlab_stereoparams_rect_lut/`。

### A.5 实测像对弱纹理区域的 MATLAB 检测头实验（不改 RTL）

按用户要求在 MATLAB 中对新 LUT 校正后的 real_pair 弱纹理区域（WT = 9×9 local std<0.015，约占有效像素 27%）试验匹配检测头/预处理方法，**未修改任何 RTL 代码、未重跑 RTL 仿真**；详细报告见 `WEAK_TEXTURE_HEAD_EXPERIMENTS.md`，完整指标见 `matlab_head_exp/metrics.csv`，图见 `figures/20_weak_texture_head_experiments.png`。以 MATLAB 内置 `disparitySGM` 作独立参考（非 GT）：

- baseline 5×5 Census（P1=3,P2=24）：WT raw-valid 28.9%、raw MAE 12.20 px、raw≤1px 25.9%、filled MAE 13.05 px、ALLgrad 5.02；
- **AD-Census（Census 权重 α=0.8，AD cap=24）**：WT raw-valid 26.4%、raw MAE 8.68 px、raw≤1px 32.8%、filled MAE 9.97 px、filled≤1px 25.5%、ALLgrad 3.47 —— 最佳“覆盖-精度”折中；
- **Ternary Census（deadband t=2，无预滤波）**：WT raw-valid 19.0%、raw MAE 7.72 px、raw≤1px 36.4%、filled MAE 7.92 px、filled≤1px 30.6%、ALLgrad 3.31；
- **Gaussian σ=1.2 + AD-Census（α=0.7）**：WT raw-valid 18.5%、raw MAE 8.79 px、raw≤1px 38.5%、filled MAE 9.64 px、filled≤1px 29.6%、ALLgrad 2.38；
- Gaussian σ=1.2 + Ternary t=2：filled MAE 5.43 px、filled≤1px 44.0%、ALLgrad 1.52，但 WT raw-valid 仅 6.8%/lowconf 93.2%，依赖 backend 填充且视觉过平滑/台阶，不推荐单独使用；
- 聚合参数对照（不是检测头，未改 RTL）：P2=24→48/96 使 WT raw-valid 28.9%→32.5/33.4%、raw MAE 12.20→5.97/4.79 px、filled MAE 13.05→7.16/5.90 px，效果大于任一单独检测头；说明弱纹理问题同时包含匹配代价与 SGM 平滑正则不足；后续是否改 RTL 另行评审。

### A.6 AD-Census 检测头 + MATLAB 自适应 P2 实验（不改 RTL）

固定检测头为 AD-Census α=0.8（AD cap=24）；新增 `sgm_4path_ref_p2.m` 支持纹理/边缘自适应 P2；详细报告 `ADAPTIVE_P2_EXPERIMENTS.md`、完整 33 组 `matlab_adaptive_p2/metrics_adaptive_p2.csv`、图 `figures/21_adaptive_p2_experiments.png`。**未改任何 RTL。**

- 固定 P2 对照（AD-Census）：P2=24→64 使 WT raw-valid 26.4%→28.9%、raw MAE 8.68→3.89 px、filled MAE 9.97→5.07 px、ALLgrad 3.47→1.87、强纹理 TT MAE 3.46→2.10 px；P2=96 平台（raw MAE 3.93、filled 5.11、TT 2.04、ALLgrad 1.84）。
- 自适应 P2（低基值 24）：纹理 binary 24→96 raw MAE 7.19/filled 7.73；纹理 ramp 24→96 raw 5.71/filled 6.54；边缘自适应 hi96/thr12 raw 4.73/filled 5.76；均优于 P2=24，但仍不如固定 P2=64/96。
- 自适应 P2（低基值 64）：纹理 binary low64→96 raw MAE 3.88/filled 5.01，与固定 P2=64（3.89/5.07）基本持平；纹理 ramp low64→96 raw 3.90/filled 5.03；没有实质额外收益。
- 结论：本实测像对上，AD-Census 头下**固定 P2≈64–96 最简单且效果最好**；自适应 P2 不优于固定高 P2（强纹理区同样受益于高 P2，AD-Census 已保持边缘），低基值降到 24 反而更差。

### A.7 Middlebury 2014 多场景 GT 验证 + GPU 加速（不改 RTL）

使用 Middlebury 2014 perfect 4 场景（Adirondack、Motorcycle、Piano、Playroom）缩放 640×480、真值 `disp0.pfm`（scaled 640/W，non-occ mask）验证；报告 `MIDDLEBURY_GPU_VALIDATION.md`、指标 `matlab_middlebury_gpu/metrics_middlebury_gpu.csv`、图 `figures/22_middlebury_gpu_validation.png`；GPU 脚本 `hw/soc/tools/matlab_head_exp/{popcount24_gpu,ad_census_cost_gpu,hamming_cost_gpu,ternary_cost_gpu,sgm_4path_gpu,readPFM,run_middlebury_gpu,mb_builtin_check,test_gpu_validate}.m`。

- GPU（RTX 3060 Laptop，gpuArray）与 CPU 位精确（real_pair：cost diff=0、SGM disp/Ssum diff=0、P2map diff=0）；real_pair 单变体：cost 2.49→0.95 s（2.6×）、SGM 4.7→2.8 s（1.7×）、总 ≈7.8→4.4 s（≈1.8×）；Middlebury 约 2.6–3.3 s/场景/方案。
- **关键反转**：Middlebury GT 多场景没有复现 real_pair 伪参考（disparitySGM）下的排序；基线 5×5 Census P2=24 反而是 4 场景平均最稳：WTbad1 34.2%、ALLbad1 27.8%、ALL_MAE 2.85 px（WT raw-valid 44.5%）。AD-Census P2=24 平均 36.6%/28.9%/2.88；AD-Census P2=64 38.5%/30.3%/3.05；自适应 low64→high96 38.7%/30.3%/3.07；Ternary t2 P2=24 35.2%/27.3%/2.89（WT raw-valid 仅 21.3%）。
- 因此此前基于 real_pair 伪参考的 AD-Census/P2=64/自适应 P2 推荐**不能直接推广到 RTL**；需在 Middlebury GT + real_pair 上联合重调参（bad1/bad2/MAE + raw-valid 覆盖率）；本轮未改 RTL、未改 full_rtl_calib 仿真配置。

### 3.1 真实像对的极线/畸变校正阶段

- 本次 full_rtl run 使用 **identity LUT**（`dx=dy=0`）；RTL rect 输出 CRC 与 golden 匹配，有效区 639×479（306,081/307,200），最后一行/列按 dual-tap 规则置黑；**该配置不实现实质几何形变**。
- 使用项目标定 LUT（`Reference_project/PGL50H/calibration/rectification_lut_left/right.raw`，Q4.3 int8 `[dx,dy]`，与 `rectification_lut.mat` 614,400/614,400 字节核对一致）的**离线预览**：

![真实像对标定 LUT 离线预览（非本次 RTL 仿真）](figures/02b_rect_calibrated_preview.png)

- 左目有效 300,841/307,200，右目 303,535/307,200。该图只是离线 golden 效果预览，**不是本次 RTL 仿真输入/输出**，也未与 MATLAB `rectifyStereoImages(stereoParams)` 输出做等价验证；真实极线校正效果以 `matlab_rectified_check/` 和 `figures/15_matlab_diagnosis_realpair.png` 为准。

---

## 4. 附录 B：MATLAB D=64 Adirondack 原始存档参考

![MATLAB D=64 Adirondack 存档参考](figures/05_matlab_d64_reference.png)

`Verification_model/img_d64_exp_out.hex`（SHA `3af89ad2…`）、`img_d64_reference.mat`、`img_d64_matlab_disparity_*.png` 为直接读取 `img_d64_left_q.png` / `img_d64_right_q.png`（未做 RGB565 量化）的 MATLAB D=64 参考；`disp_int` 均值 23.92 px，`disp_final` 24.24 px，`valid_raw` 163,149（53.11%），`valid_filled` 100%。本修订版的 clean full_rtl 运行使用同一对灰度图经 R=G=B→RGB565 量化后的输入，故 MATLAB 重跑统计为 24.37/24.73 px、valid_raw 40.10%（量化+边界置黑导致少量差异），以直接重跑的 `matlab_clean_d64/` 为准。

---

## 5. 验收边界（如实说明）

1. 真实相机像对在 `full_rtl` 的 real_pair run 与 MATLAB 中输入均为 identity LUT，**未做真实极线校正**；它只用于 RTL↔MATLAB/参考的**逐位功能等价**，其视差图不作为图像质量验收。MATLAB `rectifyStereoImages(stereoParams)` 实例已验证：正确极线校正后垂直失配消失、视差结构明显恢复；后续若用真实相机做 RTL 视觉验收，需要在 RTL rect 中加载对应标定 LUT。
2. 视觉验收主证据改用 clean D=64 Adirondack 像对（MATLAB 参考灰度经 RGB565 量化 + identity-LUT）；输出结构合理、平滑，RTL 与 MATLAB 直接运行 words/同 JET32 PSEUDO 逐位一致。
3. `soc_pseudo_writer` 的 JET32 仅 32 色（d≥31 饱和），与 MATLAB `jet(256)` 0..63 全彩图外观不同；公平对比必须使用同一 JET32 语义映射（CRCs `a0697762`/`7844cafb`）。RTL 侧只采样到 HDMI PSEUDO 像素；原始 64-bit words 一致性由 MATLAB 直接运行 ↔ Python golden 逐位一致保证。
4. 存储侧是 Gate E `axi_ram` + `lat_profile_v1`，非实板 DDR3 并发/刷新/板级信号完整性；pin 级 TMDS、真实相机 SCCB/电气、上板 QSPI/Flash 仍未验证。
5. 完整签核见位流 **v0.17-BURST**：PDS PnR All Constraints Met、0 violated；Setup Slow worst +0.103 ns；CLMA 14,886/30,075（50%）、FF 48,509（240,600，21%）、LUT 45,419/120,300（38%）。MATLAB 复跑不改变已签核 RTL/位流。

---

## 6. 证据文件与复现

- `figures/14_clean_acceptance_board.png`：**视觉验收主图**（clean 输入 → RTL rect → RTL HDMI PSEUDO vs MATLAB 参考）。
- `figures/13_clean_matlab_disparity.png`：MATLAB R2023a clean 像对直接输出（jet 0..63 / 灰度）。
- `figures/12_clean_sgm_rtl_vs_matlab_pseudo.png`：clean RTL vs MATLAB 参考 PSEUDO vs 差异（全黑）。
- `figures/04_acceptance_board.png`：原 real_pair（identity LUT、未校正）逐位功能等价图（非视觉质量验收）。
- `figures/03_sgm_vs_matlab_pseudo.png`、`figures/06_matlab_real_pair_disparity.png`：原 real_pair（未校正）RTL vs MATLAB PSEUDO / MATLAB 直接输出。
- `figures/02b_rect_calibrated_preview.png`：标定 LUT 离线预览（非 RTL 仿真；未与 `rectifyStereoImages` 输出做等价验证，仅作旧版预览保留）。
- `figures/05_matlab_d64_reference.png`：MATLAB D=64 Adirondack 原始存档参考。
- `metrics.json`：全部可机读数据（含 clean full_rtl job、原 real_pair job、MATLAB 直接运行 SHA/统计）。
- `matlab_clean_d64/`：MATLAB R2023a clean 像对直接输出（color/vis/raw PNG、backend stats、exp_out.hex）。
- `matlab_rectified_check/`：MATLAB `rectifyStereoImages(stereoParams)` 校正图、校正后 WTA/filled 输出与 `metrics.txt`。
- `matlab_real_pair/`：MATLAB R2023a 真实相机像对（identity LUT、未校正）直接输出（color/vis/raw PNG、backend stats）。
- 生成脚本：`hw/soc/tools/make_acceptance_artifacts.py`（只读已有证据）。

```bash
# clean 视觉验收 full_rtl
link_run(scenario="e2e_full_rtl_clean_d64_1pair")
# 原 real_pair（identity LUT、未校正）逐位等价 full_rtl
link_run(scenario="e2e_full_rtl_1pair")
# 重新生成全部验收图片/指标
python hw/soc/tools/make_acceptance_artifacts.py \
  --job-dir hw/soc/sim/link/artifacts/jobs/20261226-021256-b427 \
  --clean-job-dir hw/soc/sim/link/artifacts/jobs/20261226-074319-a73b \
  --out-dir hw/soc/sim/reports/acceptance_v0p17
# MATLAB clean 像对直接运行（临时目录，输入 = clean RGB565→gray8 rect）
cd('.../Verification_model'); sgm_img_flow(640,480,64,'clean_d64');
```
