# Update-disparity：旧版本（未优化） vs 新版本（优化后）视差对比

本目录存放本轮优化前后的 640×480 原始灰度立体图对视差对比产物：

- **对比图**：[`comparison_old_vs_new_disparity.png`](comparison_old_vs_new_disparity.png)
- **生成脚本**：[`make_comparison.py`](make_comparison.py)

## 对比图说明

2×2 布局：

| 位置 | 内容 | 视差范围/色标 |
|---|---|---|
| 左上 | 旧版本（未优化）：原始整数 WTA，无后端，D=32 | 0..31 |
| 右上 | 新版本（优化后）：置信度筛选 + Q12.4 亚像素 + 2 轮 3×3 距离加权插值 + 行内回退，D=32 | 0..31 |
| 左下 | 旧版本（未优化）：原始整数 WTA，无后端，D=128 | 0..127 |
| 右下 | 新版本（优化后）：置信度筛选 + Q12.4 亚像素 + 2 轮 3×3 距离加权插值 + 行内回退，D=128 | 0..127 |

每行左右两图使用相同色标（jet），色标范围分别为 D=32 的 0..31 与 D=128 的 0..127。

## 数据来源

- **旧版本（未优化）**：未加入后端的原始整数 WTA 视差 `disp_int`，来自
  `Verification_model/img_exp_disp_int.hex`（D=32）与
  `Verification_model/img_d128_exp_disp_int.hex`（D=128）。
  它与旧版 MATLAB 黄金模型的 `dispMat` / `img_exp_disp.hex` 完全一致，
  等价于旧 RTL 的原始输出（旧 RTL 仅在帧末像素 `(479,639)` 有 1 个历史瑕疵，
  新 RTL 已修复；`test_img/disparity/dut_disparity_raw.png` 为旧 RTL 原始记录）。
- **新版本（优化后）**：`disp_final`（Q12.4，图内除以 16 转为像素单位），来自
  `Verification_model/img_exp_disp_final.hex`（D=32）与
  `Verification_model/img_d128_exp_disp_final.hex`（D=128）。
  新 RTL 输出与 MATLAB 黄金输出在 640×480 全帧上 **0/307,200 失配**（D=32 与 D=128
  均验证），因此该黄金渲染结果与 RTL 输出渲染一致。
- 原始灰度输入：`test_img/gray/left_gray_resize.png` 与
  `test_img/gray/right_gray_resize.png`（640×480，原始灰度对经 AXI4-Full 写入）。
- 默认后端配置：`CONF_THRESH=8`，`BACKEND_CFG=4'b0011`（SUBPIXEL_EN=1、HOLE_FILL_EN=1、
  MEDIAN_EN=0、FILL_MODE=0 nearest），`FILL_MAX_DIST=0`（整行搜索）。新版本空洞填充为
  **2 轮 3×3 距离加权插值（正交权重 2、对角权重 1，`[[1,2,1],[2,0,2],[1,2,1]]`）+
  残留空洞行内最近邻回退**；详见 `docs/SPEC_backend_axi_sv.md` v0.3 第 2.5 节。

## 关键指标

| 指标 | 旧版本 D=32 | 新版本 D=32 | 旧版本 D=128 | 新版本 D=128 |
|---|---|---|---|---|
| 视差均值 | 18.4785 px | **18.6962 px** | 24.3587 px | **24.3710 px** |
| 有效像素（填充后） | — | 100% | — | 100% |
| 饱和于最大值像素 | 26,233（8.539%，d=31） | — | 12（0.0039%，d=127） | — |
| 低置信度（<8） | — | 151,933（49.46%） | — | 139,165（45.30%） |
| 相对旧 WTA 改变的像素 | — | 259,192（84.4%） | — | 274,518（89.4%） |
| 平均绝对改变量 | — | 1.3126 px | — | 1.0649 px |
| 2 轮 3×3 后残留无效（行回退） | — | 1,361（0.4430%） | — | 1,377（0.4482%） |

补充：旧版 D=32 相对旧版 D=128 的原始视差完全一致像素 199,688（65.0%），MAE 5.9169 px，
误差 >8 视差 70,703（23.0%），误差 >16 视差 46,005（15.0%）。新版本（D=128）与
MATLAB 黄金 0 失配，帧周期 1,236,080（4.0237 拍/像素），详见
[`docs/RELEASE_REPORT_D128.md`](../docs/RELEASE_REPORT_D128.md)。

## 重新生成

依赖 Python 3 + numpy + matplotlib；数据文件由 MATLAB 黄金流程生成：

```powershell
# 1) 生成 D=32 与 D=128 黄金向量（Windows PowerShell，仓库根目录）
matlab -batch "cd('Verification_model'); run_golden_all"
matlab -batch "cd('Verification_model'); run_golden_d128"

# 2) 生成对比图
python Update-disparity\make_comparison.py
```
