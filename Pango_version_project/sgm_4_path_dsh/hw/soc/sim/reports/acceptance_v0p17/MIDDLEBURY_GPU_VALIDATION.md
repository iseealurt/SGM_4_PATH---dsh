# Middlebury 2014 多场景验证 + MATLAB GPU 加速

日期：2026-12-26  
约束：**只改 MATLAB 实验脚本/报告/测试图；没有修改任何 RTL，也没有重跑/改动 RTL 仿真。**

## 1. 数据与预处理

从 Middlebury 2014 官方站下载 `*-perfect.zip`（perf/已校正图像对+真值），共 4 个场景：

- Adirondack（2880×1988）
- Motorcycle（2964×2000）
- Piano（2820×1920）
- Playroom（2800×1908）

每个场景取 `im0.png`（左）/`im1.png`（右），`rgb2gray` 后双线性缩放到 **640×480**；GT 取 `disp0.pfm`（按 PFM bottom-up 翻转读取），双线性缩放到 640×480 并乘 `640/W_orig` 换算到缩放后的像素视差；使用 `disp0-n.pgm` non-occlusion mask，只保留 `GT∈[0,63]` 的有效像素。6 个方案：

1. `census5_P2_24`：基线 5×5 Census + 4 路径 SGM，D=64，P1=3，P2=24（原配置）；
2. `ADcensus_P2_24`：AD-Census（Census 权重 α=0.8，AD cap=24），P2=24；
3. `ADcensus_P2_64`：AD-Census α=0.8，固定 P2=64；
4. `ADcensus_adapt_low64_high96`：AD-Census + 纹理自适应 P2（弱纹理 `local std<0.015` 时 96，否则 64）；
5. `ternary_t2_P2_24`：Ternary Census（deadband t=2）+ P2=24；
6. `ternary_t2_P2_64`：Ternary Census t=2 + P2=64。

弱纹理评测掩码 `WT`：每个场景有效 GT 像素中 9×9 局部标准差最低的 30%（`WT30`，约 27–30% 有效像素；`WTabs=std<0.015` 的比例在 29.8–47.1% 之间）。评价指标：WT 上 `bad1`（误差>1px 的比例）、`MAE`、raw-valid 覆盖率，以及全有效区 `ALL bad1/bad2/bad4/MAE`。所有指标均在 non-occlusion GT 有效像素上计算。

**下载说明**：本机直连 `vision.middlebury.edu` 可用（约 1.3 MB/s），4 个 zip 直接下载并解压；未使用 GitHub 镜像。

## 2. GPU 加速实现与验证

环境：**NVIDIA GeForce RTX 3060 Laptop GPU，6.4GB，MATLAB R2023a `gpuDeviceCount=1`**。  
新增 MATLAB gpuArray 实现（`hw/soc/tools/matlab_head_exp/`）：

- `popcount24_gpu.m`：SWAR 24-bit popcount（避免 GPU 不支持 uint64 bitxor/bitget）；
- `ad_census_cost_gpu.m`、`hamming_cost_gpu.m`、`ternary_cost_gpu.m`：GPU 匹配代价体积计算（Census 码/AD-Census/Ternary）；
- `sgm_4path_gpu.m`：GPU 四路径 SGM（Lr1/Lr2/Lr3 合并在一个行循环中，减少 gpuArray kernel launch 次数；支持固定 P2 或 per-pixel `P2map`）；backend 仍在 CPU 运行（`sgm_backend_ref`），`Ssum` gather 后计算。

**正确性**（real_pair 640×480，与 CPU 参考对比）：

| 项目 | CPU 时间 | GPU 时间 | 加速比 | 与 CPU 差异 |
|---|---:|---:|---:|---:|
| Census 5×5（CPU，未迁移） | 0.165 s | — | — | — |
| AD-Census α=0.8 cost | 2.492 s | 0.946 s | **2.6×** | **max diff = 0** |
| 4-path SGM P2=24 | 4.739 s | 2.787 s | **1.70×** | disp/Ssum diff = 0 |
| 4-path SGM P2=64 | 4.213 s | 2.416 s | **1.74×** | disp diff = 0 |
| 4-path SGM P2map（自适应） | 4.417 s | 2.597 s | **1.70×** | disp diff = 0 |
| backend（CPU） | 0.474 s | 0.474 s | — | — |
| 单变体总计（census+cost+SGM+backend） | ≈7.8 s | ≈4.4 s | **≈1.8×** | — |

GPU 在 Middlebury 上单场景单方案：cost 0.13–0.20 s、SGM 2.3–3.0 s、backend 0.24–0.29 s，整体约 **2.6–3.3 s/场景/方案**；4 场景 × 6 方案全部 GPU 运行完成（比纯 CPU 约省一半时间）。

**限制**：4 路径 SGM 的列/行递推在 MATLAB 里仍有 ~640+480 次 gpuArray kernel launch，GPU 加速主要收益在 cost（2.6×），SGM 只有 1.7×；若要进一步加速需自定义 CUDA/MEX kernel 或更激进的并行扫描；当前 GPU 实现已位精确且可直接用于后续批量扫参。

## 3. 结果总览

完整逐场景 24 行指标：`matlab_middlebury_gpu/metrics_middlebury_gpu.csv`；图：`figures/22_middlebury_gpu_validation.png`。

### 3.1 4 场景平均（越低越好；WT 为低局部对比度 30%）

| 方案 | WT raw-valid | WT bad1 | WT MAE | ALL bad1 | ALL bad2 | ALL MAE |
|---|---:|---:|---:|---:|---:|---:|
| **基线 5×5 Census P2=24** | **44.5%** | **34.2%** | **3.03 px** | **27.8%** | **20.6%** | **2.85 px** |
| AD-Census α=0.8 P2=24 | 40.8% | 36.6% | 3.18 | 28.9% | 22.2% | 2.88 |
| AD-Census α=0.8 P2=64 | 40.9% | 38.5% | 3.42 | 30.3% | 23.5% | 3.05 |
| AD-Census + 自适应 low64→high96 | 41.2% | 38.7% | 3.48 | 30.3% | 23.6% | 3.07 |
| Ternary t2 P2=24 | 21.3% | 35.2% | 3.14 | 27.3% | 20.5% | 2.89 |
| Ternary t2 P2=64 | 21.1% | 37.5% | 3.66 | 29.0% | 22.3% | 3.23 |

### 3.2 逐场景关键指标（WT bad1 / WT MAE / ALL bad1 / ALL MAE）

| 场景 | 基线 5×5 P2=24 | AD-Census P2=24 | AD-Census P2=64 | AD-Census 自适应 | Ternary t2 P2=24 |
|---|---|---|---|---|---|
| Adirondack | 25.8% / 1.33 / 20.1% / 1.68 | 24.5% / 1.38 / 20.3% / 1.71 | 27.5% / 1.87 / 22.0% / 1.89 | 27.1% / 1.77 / 21.9% / 1.85 | 35.0% / 2.66 / 22.3% / 2.19 |
| Motorcycle | 11.1% / 1.73 / 20.5% / 2.33 | 11.1% / 1.72 / 20.2% / 2.23 | 11.7% / 1.85 / 21.1% / 2.35 | 11.9% / 1.94 / 21.2% / 2.38 | 9.7% / 1.65 / 19.7% / 2.29 |
| Piano | 45.3% / 2.71 / 29.7% / 1.98 | 53.5% / 3.26 / 32.7% / 2.15 | 55.3% / 3.28 / 33.8% / 2.21 | 55.8% / 3.41 / 34.0% / 2.26 | 52.0% / 3.24 / 30.9% / 2.08 |
| Playroom | 54.7% / 6.37 / 40.8% / 5.41 | 57.2% / 6.37 / 42.6% / 5.42 | 59.4% / 6.68 / 44.2% / 5.74 | 59.9% / 6.80 / 44.3% / 5.78 | 44.4% / 5.02 / 36.5% / 4.99 |

## 4. 关键发现（很重要：与 real_pair 结论不同）

1. **Middlebury GT 多场景没有复现 real_pair 伪参考下的排序**：
   - 之前 real_pair 上用 MATLAB 内置 `disparitySGM` 作参考，看到 AD-Census / P2=64 / 自适应 P2 明显变好；
   - 换到 4 个 Middlebury 场景的真值 GT 后，**基线 5×5 Census P2=24 反而是整体最稳的**：4 场景平均 WTbad1 34.2%、ALLbad1 27.8%、ALL_MAE 2.85px，均优于/等于其他方案；
   - AD-Census α=0.8 P2=24 只在 Adirondack 的 WTbad1 略好（24.5 vs25.8），但在 Piano/Playroom 明显变差（Piano WTbad1 45.3→53.5、WTMAE 2.71→3.26），总体指标变差（WTraw 44.5→40.8%）。**AD-Census α=0.8 不是一个跨场景稳健的默认优化**，需要按数据集重新调 α/权重/代价尺度。

2. **固定 P2=64 与自适应 P2（low64→high96）在 GT 上变差，而不是变好**：
   - 4 场景平均：WTbad1 34.2→38.5/38.7%，ALLbad1 27.8→30.3%，ALL_MAE 2.85→3.05/3.07；每个场景的 bad1 都比基线差；
   - 说明 `disparitySGM` 参考偏爱平滑输出，提高 P2 会让结果更接近该参考（在 real_pair 上表现为“改善”），但真值 GT 下会带来**过平滑/边缘膨胀/前景扩张**，伤害 bad1；之前基于伪参考得出的“固定 P2≈64 推荐”**不能直接作为跨场景结论**，更不能据此改 RTL。

3. **Ternary t2 + P2=24 在部分场景有帮助但代价是 raw-valid 覆盖率大幅下降**：
   - 平均 WT raw-valid 44.5%→21.3%，ALLbad1 27.8→27.3%（略好），ALL_MAE 2.85→2.89（略差），WTbad1 34.2→35.2（略差）；
   - 在 Playroom 有明显改善（WTbad1 54.7→44.4%，ALLbad1 40.8→36.5%），Motorcycle ALLbad1 20.5→19.7%；但 Adirondack/Piano 的 WTbad1/MAE 变差；高覆盖率损失下不建议作为默认替代。

4. **场景难度差异很大**：Piano、Playroom 即使基线 bad1 也高达 45–55%（WT）/30–41%（ALL）；同一预处理下 MATLAB 内置 `disparitySGM`（`UniquenessThreshold=0`）的 ALLbad1 为 19.8/20.7/32.4/36.4%（4 场景），与我们的基线相当（20.1/20.5/29.7/40.8%），说明 GT 缩放/评估流程本身是合理的；内置 `Uniq=15` 可通过大量丢点把 bad1 降到 12.2/16.1/21.9/23.3%，但有效覆盖降到 78/83/73/67%（不可与 full coverage 直接比较）。

5. **结论/建议**：
   - 目前**不能把 AD-Census、P2=64、自适应 P2 当作已验证的跨场景优化推广到 RTL**；基线 5×5 Census P2=24 在 Middlebury GT 上整体最稳；
   - 下一步若继续调优，应在 Middlebury GT + real_pair 上同时做网格（AD-Census 权重/代价缩放、P2 或自适应 P2 的阈值与高低值、Census 窗口/Ternary、置信度与后处理），用 bad1/bad2/MAE + raw-valid 覆盖率共同选型，而不是只看与 `disparitySGM` 的相似度；
   - **本轮没有修改 RTL**，也没有改动现有 full_rtl_calib 的仿真配置（仅新增 MATLAB/GPU 实验、报告、图）。

## 5. 复现

```matlab
cd('Pango_version_project/sgm_4_path_dsh/hw/soc/tools/matlab_head_exp');
test_gpu_validate;      % GPU vs CPU 位精确与速度验证（real_pair）
run_middlebury_gpu;     % 4 场景 × 6 方案，GPU 加速 Middlebury GT 验证
mb_builtin_check;       % MATLAB disparitySGM 同预处理对照
```

输出：`hw/soc/sim/reports/acceptance_v0p17/matlab_middlebury_gpu/{metrics_middlebury_gpu.csv, *_filled.png, *_GT.png, *_left_gray.png}`。
