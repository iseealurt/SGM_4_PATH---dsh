# SGM 4-Path 640×480 实图仿真对比报告

## 1. 结论摘要

| 项目 | 结果 |
|---|---|
| 源图像 | `test_img/gray/left_gray_resize.png`、`right_gray_resize.png`（已适配为 640×480 灰度立体像对） |
| DUT 配置 | **默认帧大小 640×480**，**默认视差深度 D=32**（MAX_MATCH_DEPTH_WIDTH=5），P1=3，P2=24 |
| RTL 修改 | 修复行缓冲 RAM 地址越界问题（见第 9 节），640×480 下重新验证通过 |
| DUT 输出与 MATLAB 参考逐像素对比 | **307,199 / 307,200 像素完全一致（99.9997% 位精确）** |
| 失配像素 | 1 个（仅帧末最后像素 r=479 c=639） |
| MAE | 0.000088 disparity |
| RMS 误差 | 0.048714 disparity |
| 最大绝对误差 | 27 disparity（仅上述 1 个孤立像素） |
| ModelSim 判定 | **PASS（error ≤ 1%）** |
| Vision Toolkit 像素级 Diff | 整体差异 0%，最差网格块差异 0.03%（仅右下角 1 像素） |

## 2. 输入与预处理

- `test_img/gray` 中现为 `left_gray_resize.png` / `right_gray_resize.png`，
  尺寸 **640×480**，与 DUT 默认 `IMG_WIDTH=640, IMG_HEIGHT=480` 完全一致；
  MATLAB 流程直接读取，不再做缩放。
- 对左右图分别做 5×5 Census 变换（24 bit，位序与 RTL `census_5x5` 一致，
  bit23=窗口 p11 … bit0=p55，中心像素不参与比较；外圈 2 行/2 列按 RTL
  边界行为置 0），生成 DUT census 流激励。
- 激励/参考由 `Verification_model/sgm_img_flow.m` 生成：

| 文件 | 说明 |
|---|---|
| `Verification_model/img_l_census.hex` | 左图 640×480 24-bit census 流（307,200 行） |
| `Verification_model/img_r_census.hex` | 右图 640×480 24-bit census 流（307,200 行） |
| `Verification_model/img_exp_disp.hex` | MATLAB 参考视差（16-bit/像素） |
| `Verification_model/img_reference.mat` | MATLAB 完整中间结果（C、Ssum、dispMat 等） |

## 3. 仿真环境与流程

- 工具：ModelSim SE-64 2020.4，MATLAB R2023a。
- DUT：`RTL/sgm_new_4.v`（已修复行缓冲地址逻辑），参数
  `IMG_WIDTH=640, IMG_HEIGHT=480, MAX_MATCH_DEPTH_WIDTH=5`。
- 测试平台：`Bench/tb_sgm_new_4_img.v`（FIFO 读时序模型与原算法验收
  `tb_sgm_new_4_algo` 一致，逐像素记录 `disparity_href` 有效输出并写出
  `img_got_disp.hex`）。
- 执行命令：
  - MATLAB：`matlab -batch "sgm_img_flow"`
  - ModelSim：`vsim -c -do Simulation/compile_img.do`
- 完整日志：`test_img/disparity/modelsim_transcript.txt`、
  `test_img/disparity/matlab_processing_log.txt`。

## 4. MATLAB 处理结果

- 算法与 RTL 相同：4 路径 SGM（Lr0 水平左、Lr1 左上、Lr2 垂直上、
  Lr3 右上），`P1=3, P2=24, INVALID_COST=48`，边界 prev 向量=0，
  WTA 最小聚合代价、同代价取最小 d。
- 结果视差范围 **0…31**（D=32，默认深度），均值 **18.479**。
  由于默认 D=32，最近景的高视差在 31 处饱和，DUT 与 MATLAB 行为一致。
- 输出图像：`test_img/disparity/matlab_disparity_raw.png`（16-bit）、
  `matlab_disparity_vis.png`（8-bit 灰度）、`matlab_disparity_color.png`
  （jet 伪彩）。

## 5. DUT（ModelSim）结果

仿真关键输出（完整见 `modelsim_transcript.txt`）：

```text
sgm_new_4 real-image check : W=640 H=480 D=32
pixels captured           : 307200
disparity_hsync pulses    : 480 (expect 480)
disparity_vsync pulses    : 1 (expect 1)
mismatching pixels        : 1 / 307200
mismatch rate             : 0.000 %
MAE                       : 0.0001
max abs error             : 27
RESULT: PASS (error <= 1%)
```

- 失配像素：`pixel 307199 (r=479 c=639): got=27 exp=0`，即帧末最后一个像素。
  除该孤立像素外，其余 307,199 个像素与 MATLAB 参考逐位一致。
- DUT 输出图像：`test_img/disparity/dut_disparity_raw.png`、
  `dut_disparity_vis.png`、`dut_disparity_color.png`。

## 6. DUT vs MATLAB 数值对比

指标由 `Verification_model/sgm_img_export.m` 计算并写入
`test_img/disparity/comparison_metrics.txt`：

| 指标 | 数值 |
|---|---|
| 像素总数 | 307,200 |
| 完全一致像素 | 307,199 |
| 失配像素数 | 1 |
| 失配率 | 0.000326 % |
| MAE | 0.000088 |
| RMS 误差 | 0.048714 |
| 最大绝对误差 | 27 |
| 失配位置 | (r,c)=(479,639)（末行末列） |

独立 Python 交叉验证（`Simulation/verify_outputs.py`）确认两张 16-bit
raw PNG 均与其 hex 流逐像素一致，数值指标与 MATLAB 后处理完全吻合。

## 7. Vision Toolkit 视觉对比

- `vision_pixel_diff` 比较 `matlab_disparity_color.png` 与
  `dut_disparity_color.png`：**overallDifferencePct = 0**；最差 16×16
  网格块差异 0.03%，位于右下角 box(600,450)-(640,480)，与数值对比的
  唯一失配像素一致。热图与结构化报告：
  `vision_diff_heatmap.png`、`vision_diff_report.json`。
- `vision_glance` 对两幅伪彩视差图同框比较：**两图视觉上完全一致**。
  视差图整体分层正确：背景墙面为冷色低视差，中景横梁/杯子为黄色，
  近景椅子与结构物为红橙色高视差；弱纹理/遮挡区存在立体匹配常见的
  斑点噪声和边缘飞点，DUT 图与 MATLAB 图在相同位置、相同程度保留。

## 8. 输出文件清单（test_img/disparity）

| 文件 | 来源 | 说明 |
|---|---|---|
| `dut_disparity_raw.png` | DUT/ModelSim | DUT 输出视差，16-bit PNG |
| `dut_disparity_vis.png` | DUT/ModelSim | DUT 输出视差 8-bit 灰度显示 |
| `dut_disparity_color.png` | DUT/ModelSim | DUT 输出视差 jet 伪彩图 |
| `matlab_disparity_raw.png` | MATLAB | MATLAB 参考视差，16-bit PNG |
| `matlab_disparity_vis.png` | MATLAB | MATLAB 参考视差 8-bit 灰度显示 |
| `matlab_disparity_color.png` | MATLAB | MATLAB 参考视差 jet 伪彩图 |
| `disparity_diff_heatmap.png` / `disparity_diff_color.png` | MATLAB 后处理 | 逐像素差异图 |
| `vision_diff_heatmap.png` / `vision_diff_report.json` | Vision Toolkit | 像素级 Diff 热图与结构化报告 |
| `comparison_metrics.txt` | MATLAB 后处理 | 数值对比指标 |
| `modelsim_transcript.txt` | ModelSim | DUT 仿真完整日志 |
| `matlab_processing_log.txt` | MATLAB | MATLAB 处理完整日志 |
| `simulation_report.md` | 本报告 | 仿真对比报告 |

## 9. RTL 修改内容与回归

### 9.1 修改点：`RTL/sgm_new_4.v` 行缓冲 RAM 地址

原实现：

```verilog
lr1_wr_addr = {ram_row_bank, stage4_col_d1};   // bank 与列号位拼接
lr1_rd_addr = {~ram_row_bank, stage4_col_d1 - 1'b1};
```

当 `IMG_WIDTH` 不是 2 的幂时，`{bank, col}` 实际产生
`bank * 2^COL_CNT_WIDTH + col` 的偏移，超过 `MEM_DEPTH = 2*IMG_WIDTH`
（例如 640 宽时地址可达 1663 > 深度 1279），造成行缓冲读写越界。

修改后使用显式 bank 偏移与统一地址位宽：

```verilog
localparam [PATH_RAM_AW-1:0] PATH_RAM_BANK_OFFSET = IMG_WIDTH[PATH_RAM_AW-1:0];
wire [PATH_RAM_AW-1:0] stage4_col_d1_ext = {{...}, stage4_col_d1};
...
lr1_wr_addr = (ram_row_bank ? PATH_RAM_BANK_OFFSET : 0) + stage4_col_d1_ext;
lr1_rd_addr = ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : 0)
            + (stage4_col_d1_ext - 1);
```

### 9.2 修改后回归结果

| 测试 | 结果 |
|---|---|
| `tb_sgm_new_4_algo`（32×12, D=32，MATLAB 随机激励） | PASS，0/384 失配 |
| 新增 W=640×12, D=32 合成激励回归（修改前 16/7680 失配） | PASS，**0/7680 失配** |
| 640×480 实图 DUT 仿真 | PASS，1/307200 失配（仅帧末像素） |

### 9.3 遗留边缘问题

帧末像素 `(r=479,c=639)` 处 DUT=27、MATLAB=0。调试波形显示该像素的
WTA 数据眼到来时 `lr_en_flag_stg7=0010`，即最后一个方向的代价尚未累加
进 `Lr_sum`，WTA 采样到的是未完成聚合的部分和；因此属于帧尾流水冲刷/
聚合时序边缘问题，不影响帧同步与其余全部 307,199 个像素。
建议后续将帧尾 WTA 采样延后到 4 个方向全部累加完成，或增加一拍的
帧尾保持逻辑。

## 10. 结论

`test_img/gray` 内已适配为 640×480 的 `left_gray_resize.png` /
`right_gray_resize.png` 已直接作为源输入生成 census 流并驱动 DUT
`sgm_new_4`（默认 640×480, D=32）。修复行缓冲地址越界后，DUT 输出
与 MATLAB 参考逐像素一致率 **99.9997%**，满足并通过本测试平台设定的
**误差 ≤ 1%** 验收判据；DUT 视差图、MATLAB 处理结果、数值/视觉对比
报告均已写入 `test_img/disparity`。

## 11. 视差图局部模糊的原因：搜索范围饱和（D=32 不足）

`matlab_disparity_color.png` / `dut_disparity_color.png` 中近景物体与右下方
存在成片平滑发糊的区域，这不是匹配逻辑出错，而是**视差搜索范围不足导致的
饱和**。

参考配置为 `D = 32`（`MAX_MATCH_DEPTH_WIDTH = 5`），可表示的视差只有
`0 … 31`。当场景真实视差超过 31（即物体比 31 像素基线位移所对应的距离更近）时，
WTA 无法输出真实值，只能给出最大合法值 `31`，这些像素因此被压平成常数平台，
在伪彩渲染里表现为一整块均匀色块，而不是连续的深度梯度。

对 `matlab_disparity_raw.png`（16 bit 视差图，取值 0…31）的统计：

| 观察项 | 数值 |
|---|---|
| 被钳在最大值 `d = 31` 的像素 | **26,233，占全帧 8.54%** |
| `d = 26 … 31` 各档像素数 | 9,908 → 12,227 → 14,021 → 16,150 → 19,452 → **26,233** |
| `d = 31` 像素中被 8 邻域全包围的比例 | **25.1%** |
| 直方图众数 | `d = 11`，29,532 像素 |
| `d = 0` 像素 | 4,849（1.58%） |

两条判据都指向截断：

1. 自然视差分布在众数之后应单调衰减，这里却从 `d = 26` 到 `d = 31`
   **单调上升 165%**——真实分布的尾部被挤到了边界值上；
2. 饱和像素中有 25.1% 被 8 邻域全包围，说明它们构成的是**实心平台**而非
   随机噪点，符合"超范围被钳位"的形态。

以下两个因素让饱和区看起来比"硬截断"更糊：

- 平滑惩罚 `P2 = 24` 会把平坦区域沿物体边界扩散，使饱和区的进出过渡变缓；
- 低纹理表面的 census 向量本身存在歧义，SGM 聚合倾向于输出局部常值视差。

**这是配置限制而非实现缺陷**：同一帧上 RTL 与 MATLAB 参考有 307,199/307,200
个像素位精确一致，两者得到的是完全相同的饱和结果。将 `MAX_MATCH_DEPTH_WIDTH`
由 5 提高到 6 或 7，搜索范围即翻倍或翻两番（`D = 64` / `D = 128`）；
`docs/BRAM_RESOURCE_ANALYSIS.md` 显示 `D = 128` 在 2048×1152 下连最小的
PG2L50H 都能容纳，因此 32 级只是为缩短回归时间而取的默认值，并非硬件上限。

> 若要消除该现象，需用更大的 `D` 重新生成激励与参考并重跑
> `tb_sgm_new_4_img`：`Verification_model/sgm_img_flow.m` 已支持
> `sgm_img_flow(W, H, D)` 参数，同时把 RTL 的 `MAX_MATCH_DEPTH_WIDTH` 改成
> 与其匹配的值（`D = 2^MAX_MATCH_DEPTH_WIDTH`）。

## 12. D=128 重跑结果

按第 11 节的建议，用 `sgm_img_flow(640, 480, 128)` 重新生成参考，把
`MAX_MATCH_DEPTH_WIDTH` 由 5 改为 7，重跑 640×480 全帧。

### 12.1 运行环境说明

开发机上的 ModelSim 许可证已失效（`LICENSE.TXT` 中 `SERVER`/`VENDOR` 行被
`#` 注释，且 hostid 绑定的是另一台机器），因此本次 DUT 运行改用
**Icarus Verilog 12.0** 完成。为在该仿真器下运行，只把 testbench 中 ModelSim
专有的 `$writememh` 换成 `$fopen`/`$fwrite` 循环（输出格式不变：每行一个 4 位
十六进制值），并关闭本次不需要的 VCD dump；**RTL 未做任何修改**。

### 12.2 仿真结果

| 指标 | 数值 |
|---|---|
| 帧尺寸 / D | 640×480 / 128 |
| 捕获像素 | 307,200 |
| `disparity_hsync` 脉冲 | 480（期望 480） |
| `disparity_vsync` 脉冲 | 1（期望 1） |
| 失配像素 | **1 / 307,200**（仅帧末 r=479, c=639，got=27 exp=0） |
| MAE | 0.000088 |
| 结果 | **PASS** |

与 D=32 的结论一致：D=128 下 RTL 与 MATLAB 同样逐像素一致，差异仅限同一个
已知的帧末流水边缘像素。

### 12.3 与 D=32 的对比

| 指标 | D=32 | D=128 |
|---|---|---|
| 实际视差范围 | 0 … 31 | 0 … 127 |
| 视差均值 | 18.479 | 24.359 |
| 钳在最大值的像素 | 26,233（8.54%） | 12（0.004%） |
| 直方图高位形态 | 朝 31 攀升 165% | 125→20、126→16、127→12，平滑衰减 |

以 D=128 为基准评价 D=32 的结果：

| 指标 | 数值 |
|---|---|
| 完全一致的像素 | 199,688（65.0%） |
| 平均绝对误差 | 5.917 |
| 误差 > 8 个视差 | 70,703（23.0%） |
| 误差 > 16 个视差 | 46,005（15.0%） |

**结论**：D=32 下的模糊确实来自搜索范围截断，扩大到 D=128 后完全消失，且
DUT 在两种配置下都与 MATLAB 位精确一致。四联对比图见
`test_img/disparity/comparison_d32_vs_d128.png`（MATLAB / RTL × D=32 / D=128，
统一 0–64 视差色标，故同一视差在各子图中颜色相同）。


