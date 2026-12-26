# 实测像对弱纹理区域：MATLAB 匹配检测头（代价/预处理）实验

日期：2026-12-26  
约束：**本轮只改 MATLAB 实验脚本/报告，没有修改任何 RTL 代码，也没有重跑/改动 RTL 仿真参数。**  
输入：`matlab_stereoparams_rect_lut/rect_left_gray.png` / `rect_right_gray.png`（按 MATLAB `stereoParams` 逐目 R1/R2 重新生成的新 LUT 校正后的 real_pair，640×480；CRCs 见 A.4）。

## 1. 实验设置

- MATLAB R2023a；沿用 `Verification_model` 的 `census_5x5_ref` / `sgm_matching_cost_ref` / `sgm_4path_ref` / `sgm_backend_ref` 语义；
- 基线：D=64，P1=3，P2=24，INVALID=48，conf=8，backend_cfg=3，fill_max_dist=0，sub_frac_bits=4；
- 所有检测头代价都归一化/截断到 **0..24**（INVALID 保持 48），保证与基线相同的 P1/P2 聚合尺度，隔离“检测头”变量；
- 弱纹理掩码 **WT**：左目 rect valid 内，9×9 局部标准差 `<0.015`（归一化 0..1，约占有效像素 27%，83k 像素）；另用 `<0.025`（约 50%）作宽掩码复核；
- **参考**：MATLAB 内置 `disparitySGM(L,R,'DisparityRange',[0 64],'UniquenessThreshold',0)`（独立 5 方向 SGM，视觉平滑合理）；**它不是真值 GT**，因此本表是“弱纹理相对误差/一致性”评估，需与 `WT raw-valid` 覆盖率及视觉一起看；
- 指标：
  - `WTraw`：WT 内 raw-valid 比例（原 backend confidence 判定）；
  - `raw MAE / raw≤1px`：仅 raw-valid 且参考有效的 WT 像素，filled nothing 之前的 raw 视差误差；
  - `filled MAE / filled≤1px`：backend 填充后的 `disp_final` 对参考的误差；
  - `ALLgrad`：整图 WTA 水平梯度（越小越平滑）。

## 2. 主要结果（WT 严格掩码，局部 std < 0.015）

| 方法（检测头/预处理） | WTraw | raw MAE | raw≤1px | filled MAE | filled≤1px | ALLgrad |
|---|---:|---:|---:|---:|---:|---:|
| 基线 5×5 Census | 28.9% | 12.20 px | 25.9% | 13.05 px | 19.5% | 5.02 |
| Gaussian σ=0.8 → 5×5 Census | 27.5% | 11.88 | 29.0% | 12.51 | 22.4% | 3.89 |
| Gaussian σ=1.2 → 5×5 Census | 24.0% | 11.01 | 31.0% | 11.70 | 24.2% | 3.22 |
| Median 3×3 → 5×5 Census | 26.4% | 11.59 | 27.5% | 12.40 | 21.5% | 4.21 |
| CLAHE → 5×5 Census | 30.0% | 12.36 | 25.1% | 13.14 | 18.9% | 5.07 |
| Census 7×7（归一化） | 24.4% | 10.45 | 32.8% | 11.76 | 24.4% | 3.88 |
| Census 5×5 + 7×7（avg） | 26.4% | 11.06 | 29.7% | 12.07 | 22.6% | 4.26 |
| **AD-Census（Census 权重 α=0.8，AD cap=24）** | **26.4%** | **8.68** | **32.8%** | **9.97** | **25.5%** | **3.47** |
| AD-Census（α=0.7） | 24.5% | 8.73 | 33.6% | 9.92 | 26.4% | 3.25 |
| AD-Census（α=0.5） | 19.8% | 9.37 | 33.5% | 9.79 | 27.5% | 3.03 |
| Gaussian σ=1.2 + AD-Census（α=0.7） | 18.5% | 8.79 | 38.5% | 9.64 | 29.6% | 2.38 |
| Gaussian σ=1.2 + AD-Census（α=0.5） | 13.5% | 9.09 | 42.1% | 10.14 | 30.5% | 2.18 |
| **Ternary Census deadband t=2（无预滤波）** | **19.0%** | **7.72** | **36.4%** | **7.92** | **30.6%** | **3.31** |
| **Gaussian σ=1.2 + Ternary Census t=2** | **6.8%** | **2.99** | **65.1%** | **5.43** | **44.0%** | **1.52** |
| SAD 5×5 | 7.0% | 5.48 | 58.4% | 9.27 | 35.7% | 1.43 |
| SAD 9×9 | 11.5% | 3.21 | 61.0% | 7.43 | 40.1% | 0.97 |
| Rank 5×5 | 25.1% | 15.06 | 14.1% | 15.45 | 10.8% | 8.42 |
| 对照（聚合参数，不是检测头）P2=48 | 32.5% | 5.97 | 31.8% | 7.16 | 26.2% | 2.94 |
| 对照（聚合参数，不是检测头）P2=96 | 33.4% | 4.79 | 32.9% | 5.90 | 27.5% | 2.46 |

完整 23 组（含 WTbroad=std<0.025 指标、raw≤2px、filled≤2px）见 `matlab_head_exp/metrics.csv`；原始 MATLAB 输出见 `matlab_head_exp/head_exp_results.txt`；实验图见 `figures/20_weak_texture_head_experiments.png`；脚本见 `hw/soc/tools/matlab_head_exp/`。

## 3. 解读与建议

1. **仅改检测头可以改善，但不是单纯“窗口越大越好”**：
   - **AD-Census（Census 权重 α≈0.8）** 是最稳的“覆盖-精度”折中：WTraw 28.9%→26.4%（几乎不丢覆盖率），raw MAE 12.20→8.68 px（−29%），raw≤1px 25.9%→32.8%，filled MAE 13.05→9.97 px，ALLgrad 5.02→3.47。它用 AD 绝对灰度差补足弱纹理中 Census 仅比较大小、缺少灰度约束的问题，符合预期。
   - **Ternary Census（deadband t=2）+ Gaussian σ=1.2** 数值精度最高（raw MAE 2.99 px、raw≤1px 65.1%，filled MAE 5.43 px、filled≤1px 44.0%、filled≤2px 60.9%），但 **WTraw 仅 6.8%、lowconf 93.2%**：绝大多数像素被 backend 填充，输出有明显台阶/过平滑；它不能单独当成“检测头匹配成功率”的胜利，更适合作为候选前端 + 依赖后端填充的场景。
   - **Ternary Census t=2（无预滤波）** 是较平衡的纯检测头：WTraw 19.0%（比基线低约 10 个百分点），但 raw MAE 7.72 px、raw≤1px 36.4%、filled MAE 7.92 px、ALLgrad 3.31，明显优于基线且视觉没有 Gaussian+Ternary 那么过平滑。
   - **Gaussian σ=1.2 + AD-Census（α=0.7）** 适合更看重 filled 平滑度（ALLgrad 2.38）且能接受 WTraw 降到 18.5% 的情况；
   - **Gaussian 预滤波** 单独（σ=0.8/1.2）能降低噪声、提高 raw≤1px 和 filled≤1px，但会降低 raw-valid 覆盖率（24.0%）；σ=1.2 比 σ=0.8 更好，但不宜过度。
   - **更大的 Census 窗口（7×7 / 5×5+7×7）** 仅小幅改善、且 raw 覆盖率下降；**CLAHE 反而变差**；**Rank 5×5 严重变差**；**梯度混合（30%）** 有小幅改善；**SAD 9×9 数值好看但有明显涂抹/上方伪影**，不建议直接采用。

2. **一个更重要的发现（不是检测头）：聚合平滑惩罚 P2 的影响更大**：
   - 仅把 P2 从 24 提到 **48/96**（检测头仍是基线 5×5 Census，未改 RTL），WTraw 升到 32.5/33.4%，raw MAE 5.97/4.79 px，filled MAE 7.16/5.90 px，ALLgrad 2.94/2.46，视差图明显更平滑且与内部参考更一致；
   - 说明弱纹理“正确度低”不只是代价头的问题：**SGM 对低纹理区域的平滑正则不足**也是主因；如果后续允许改 RTL/参数，P2（或按局部纹理自适应的 P2/聚合）可能是性价比最高的方向，但这需要单独的 RTL 变更评审，**本轮按要求未改 RTL**。
   - 若头部和聚合都允许后续改：优先组合大概是 **AD-Census（或 Ternary）+ 较大/自适应 P2**；但需要拿 LRC/真值进一步验证，避免只是更平滑地靠近 `disparitySGM` 参考。

3. **方法边界/风险提示**：
   - 参考 `disparitySGM` 是独立 SGM 结果而非真值，所以“filled 更接近参考”可能部分来自同样是平滑先验；表中同时给出 **raw-valid 覆盖率**、raw 误差与视觉图，避免只看 filled MAE 选到“过度依赖 backend 填充”的方法；
   - Gaussian+Ternary、SAD9 这类过度平滑方法会降低 raw valid 覆盖、产生台阶/块状边界，不适合作为唯一改进；
   - 综合建议：先用 **AD-Census α≈0.8（最佳覆盖-精度折中）** 或 **Ternary t=2（更高精度/较低覆盖）** 作为检测头候选；若只追求显示平滑且能接受少量 raw-valid，则可考虑 **Gaussian σ=1.2 + AD-Census α=0.7** 或 **Gaussian+Ternary**；下一步再评估与较大 P2 的组合，并补 LRC/真值验证。

## 4. 复现

```matlab
cd('Pango_version_project/sgm_4_path_dsh/hw/soc/tools/matlab_head_exp');
run_head_exp;   % 基线、预处理、Census 变体、AD-Census、梯度混合、P2 对照
run_head_exp2;  % AD-Census 权重、Gaussian+AD、Ternary、SAD、Rank
```

脚本内输入路径指向 `hw/soc/sim/reports/acceptance_v0p17/matlab_stereoparams_rect_lut/` 的 rectified real_pair；结果写到 `hw/soc/sim/reports/acceptance_v0p17/matlab_head_exp/`。
