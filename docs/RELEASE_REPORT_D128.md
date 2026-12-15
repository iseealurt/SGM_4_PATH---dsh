# Release 报告：640×480 D=128 原始灰度位图 Verilator 回归

| 项目 | 内容 |
|---|---|
| 版本/日期 | 2026-12-14（2026-12-15 更新：空洞填充升级为 2 轮 3×3 距离加权插值 + 行内回退，数据已同步重跑） |
| 功能基线 | `e27eb99`（AXI4-Full 从接口 + 后端算法 + SystemVerilog 迁移） |
| 本次 release 变更 | D=128 黄金向量生成（`run_golden_d128`、`sgm_img_flow` 输出前缀参数）、Verilator `img128`/`release` 回归模式、本报告与日志 |
| 测试对象 | `sgm_top`（AXI4-Full 64-bit 数据从端口 + AXI4-Lite CSR）及真实 `sgm_datapath` |
| 输入 | `test_img/gray/left_gray_resize.png` / `right_gray_resize.png` 原始 8-bit 灰度对（640×480，经 AXI4-Full 写入） |
| 仿真器 | Verilator 5.020（WSL Ubuntu，`-O3`，`--x-initial unique --x-assign unique`） |
| 参考模型 | MATLAB R2023a 整数黄金模型（`Verification_model/`） |
| 结论 | **PASS：307,200 / 307,200 像素四阶段与 64-bit 打包输出全部位精确一致（0 失配）** |

## 1. Release 范围与 DUT 配置

本次 release 针对完整分辨率（不是裁剪/缩小图）的原始灰度位图运行端到端流程：
DMA 通过 AXI4-Full 写入 W×H 个原始灰度对，`sgm_top` 在片上完成 5×5 census、四路径 SGM、WTA
及后端处理，再通过 AXI4-Full 读出 W×H 个 64-bit 结果字。

| 参数 / 配置 | 值 |
|---|---|
| 帧尺寸 `IMG_WIDTH × IMG_HEIGHT` | 640 × 480（307,200 像素） |
| `MAX_MATCH_DEPTH_WIDTH` | **7（D = 128，视差 0..127）** |
| `SGM_P1` / `SGM_P2` / `SGM_INVALID_COST` | 3 / 24 / 48 |
| `SUB_FRAC_BITS` | 4（Q12.4，1/16 像素） |
| `CONF_THRESH` | 8 |
| `BACKEND_CFG` | `4'b0011`（SUBPIXEL_EN=1、HOLE_FILL_EN=1、MEDIAN_EN=0、FILL_MODE=0 nearest） |
| `FILL_MAX_DIST` | 0（整行双向搜索） |
| AXI4-Full | 64-bit 数据、32-bit 地址、4-bit ID；INPUT 窗口 `0x0100_0000`，OUTPUT 窗口 `0x0200_0000` |
| AXI4-Lite | 32-bit CSR（`CONF_THRESH`/`BACKEND_CFG`/`FILL_MAX_DIST` 由 BFM 显式写入默认值） |
| 验证模式 | `bash Simulation/axi/run_axi.sh img128`（等价于 `release` 模式中的 D=128 部分） |

## 2. 黄金模型生成（D=128）

```powershell
matlab -batch "cd('Verification_model'); run_golden_d128"
```

`run_golden_d128` 调用 `sgm_img_flow(640, 480, 128, 'img_d128')`，使用前缀 `img_d128`
生成独立文件，**不覆盖** D=32 的默认 `img_*` 向量。运行日志见
`Verification_model/d128_golden_run.log`（退出码 0），文件 SHA-256 见
`Verification_model/golden_hex_sha256_d128.txt`。

关键哈希（SHA-256）：

| 文件 | 行数 | SHA-256 |
|---|---|---|
| `img_d128_pix.hex` | 307,200 | `47adc1c58254fd6275ec21169444129f7e8f5cfd75102ceab604710b774ebb64` |
| `img_d128_exp_out.hex` | 307,200 | `eb2bdd2402e1900aeb963da9395fe3e3df1bca6e89ed13be7d4bde18cc636581` |
| `img_d128_exp_disp_int.hex` | 307,200 | `680cda705214ce336b371e880de04e2104a52459ea84428333584b64628ff1b1` |
| `img_d128_exp_conf.hex` | 307,200 | `eceabafe6c498d0ed68765c37f653f3bfe5c996a223804c36d44430cc86a6daa` |
| `img_d128_exp_disp_sub.hex` | 307,200 | `dc85369c763c01cbf72628b45e25ce7f90c0ebf356696c991f0b508c2c8cc6a8` |
| `img_d128_exp_disp_final.hex` | 307,200 | `d85ca5c3e618277c5200ccd7d07c5542373f4c5c980fafcdf21c52e697d53e66` |
| `img_d128_exp_valid_raw.hex` | 307,200 | `b51c76d6e216c177e49f1ab81063fa9b349b83385c7ffee0b6997cfb14326bfe` |
| `img_d128_exp_valid_filled.hex` | 307,200 | `ade4570844a47b02b0b407945113141820897a2fae2530f4c2c61050e8a17c9a` |

独立一致性检查（Python，2026-12-14 实际执行）：D=128 的 307,200 个 64-bit 打包字逐字解包后，
`disp_int`、`disp_sub`、`confidence`、`valid_raw`、`valid_filled`、`disp_final` 与各阶段
hex 完全一致，保留位 `[47:42]` 全 0；`img_d128_exp_disp.hex` 与 `img_d128_exp_disp_int.hex`
一致。`img_d128_pix.hex` 与 D=32 的 `img_pix.hex` SHA-256 相同（同一原始灰度对）。

### 2.1 D=128 黄金统计（默认配置）

| 指标 | 数值 |
|---|---|
| `disp_int` 范围 / 均值 | 0 .. 127 / 24.3587（非零 303,945） |
| 最高档像素数 | `d=125`: 20，`d=126`: 16，`d=127`: **12**（0.00391%） |
| `confidence` 均值 | 11.9522 |
| 低置信度（< 8） | 139,165 / 307,200 = 45.3011% |
| `valid_raw` | 168,035（54.6989%） |
| 被填充像素（raw invalid → filled valid） | 139,165（45.3011%） |
| 2 轮 3×3 后残留（行内回退） | 1,377（0.4482%） |
| `valid_filled` | 307,200（100%） |
| `disp_sub`（Q12.4）范围 / 均值 | 0 .. 2032 / 24.3790 px |
| `disp_final`（Q12.4）范围 / 均值 | 0 .. 2032 / 24.3710 px |
| 被填充像素的 `disp_final` 均值 | 25.5128 px |

对比当前 D=32 黄金结果（同一图像对、相同后端配置）：

| 指标 | D=32 | D=128 |
|---|---|---|
| 视差均值（整数 `disp_int`） | 18.4785 | 24.3587 |
| 被钳在最大值的像素 | 26,233（8.5394%，d=31） | **12（0.00391%，d=127）** |
| 直方图高位 | 向 d=31 堆积 | 平滑衰减（125→20，126→16，127→12） |
| 与另一配置的差异 | — | D=32 相对 D=128：完全一致 199,688（65.0026%），MAE 5.916855，误差 >8 视差 70,703（23.015%），误差 >16 视差 46,005（14.976%），最大误差 125 |

D=128 下视差直方图在搜索范围末端平滑衰减，说明 D=32 的“近景平台/饱和”问题在 D=128 下消失，
与本项目历史分析一致。

## 3. Verilator 端到端回归结果

运行命令与完整日志：

```bash
bash "Simulation/axi/run_axi.sh" img128
# 完整日志：Simulation/axi/logs/run_axi_d128.log
# 全套 release 模式（all + img128）日志：Simulation/axi/logs/run_axi_release.log
```

关键输出：

```text
[TEST] golden frame 'img_d128' pix=.../img_d128_pix.hex exp=.../img_d128_exp_out.hex
[img_d128] pixels=307200 exact_word_mismatch=0
[img_d128] mismatches: disp_int=0 confidence=0 valid_raw=0 valid_filled=0 reserved_nonzero=0
[img_d128] disp_sub  : MAE=0.000000 LSB max=0 LSB (>2 count=0) RMS=0.000000
[img_d128] disp_final: MAE=0.000000 LSB max=0 LSB (>1 count=0, ratio=0.0000%) RMS=0.000000
[img_d128] frame cycles (START write -> golden compare): 1236080 (4.0237 cycles/pixel)
Scenario summary: cycles=1237239 checks=222 failures=0
Coverage: aw_stall=1201086 w_stall=915548 ar_stall=1234131 r_stall=21 b_stall=0
          axil_b_stall=2 axil_r_stall=3 aw_total=1876 w_total=307240 b_total=1876 r_total=307238
RESULT: PASS
```

| 检查项 | 结果 |
|---|---|
| 64-bit 打包字失配 | **0 / 307,200** |
| `disp_int` / `confidence` / `valid_raw` / `valid_filled` 失配 | 0 / 0 / 0 / 0 |
| 保留位 `[47:42]` 非零 | 0 |
| `disp_sub` Q12.4 | 0 失配，MAE 0 LSB，max 0 LSB，RMS 0 |
| `disp_final` Q12.4 | 0 失配，MAE 0 LSB，max 0 LSB，RMS 0，>1 LSB 像素 0% |
| 帧周期（START 写 → 黄金比对完成） | 1,236,080 cycles（4.0237 cycles/pixel） |
| 整个 BFM 场景（含前置协议/CSR/非法访问测试） | 1,237,239 cycles，222 checks，0 failure |
| AXI 协议与错误场景测试 | 全部通过（CSR、START/BUSY/ABORT/SOFT_RESET、非法 AW/AR、WSTRB、W-before-AW、WLAST 等） |
| 反压覆盖（该次运行） | AW stall 1,201,086；W stall 915,548；AR stall 1,234,131；无数据丢失/重复/死锁 |
| 输出结果 | `RESULT: PASS`，退出码 0 |

说明：

- 本次 D=128 运行使用**原始灰度位图**作为 AXI4-Full 输入（`img_d128_pix.hex` 每拍
  `{right_gray, left_gray}`），不是预计算 census；census 在片上 `census_5x5_stream` 中完成。
- 该回归使用与 `e27eb99` 相同的真实 RTL（空洞填充为 2026-12-15 升级后的
  2 轮 3×3 距离加权插值 + 行内回退），通过 `-GMAX_MATCH_DEPTH_WIDTH=7` 重新综合参数化，
  Verilator 构建对象为 `obj_img128/Vsgm_top`。
- 吞吐与 D=32 相同：标称 4 拍/像素，D=128 主要增加行缓冲/Ssum 位宽与组合逻辑规模，
  不改变像素节拍；实测帧周期 4.0237 拍/像素（来自 datapath 回归的稳态 3.9875 拍/像素，
  含启动/排空），此处仅功能仿真，未做综合/Fmax 评估。
- `Simulation/axi/run_axi.sh all` 在本次改动后再次运行，D=32 小配置/实图、stub 协议套件、
  Icarus 4-state 冒烟仍全部 PASS（日志 `Simulation/axi/logs/run_axi_all.log`）。
- `Simulation/axi/run_axi.sh release` 完整运行（lint + stub + small + img + img128 +
  Icarus 冒烟）也实际执行过，退出码 0，日志 `Simulation/axi/logs/run_axi_release.log`。

### 3.1 位图可视化

下图为 MATLAB 黄金模型对 D=128 原始灰度位图生成的伪彩视差图；由于 RTL 与黄金模型逐像素
位精确一致，RTL 结果对应的渲染图与它完全相同（D=128 色标范围 0..127）：

![D=128 disparity (MATLAB golden; RTL is bit-exact)](../test_img/disparity/img_d128_matlab_disparity_color.png)

原始 16-bit 视差、灰度可视化分别见
`test_img/disparity/img_d128_matlab_disparity_raw.png` 与
`test_img/disparity/img_d128_matlab_disparity_vis.png`。

## 4. 资源估算与发布注意事项

- **存储**：D=128 时 SGM 三块行缓冲 RAM 约
  `3 paths × 2 banks × 640 × 128 × 7 bit = 3,440,640 bit ≈ 187 × 18 Kb BRAM`（仅行缓冲，
  不含 census 前端约 3 块、AXI FIFO 与后端行为级行缓冲）。这是存储模型估算，未做综合；
  新空洞填充的行缓冲 ring（4 行 raw + 3 行 pass1 + 1 行 pass2 + 4 行 fill，640 宽，约 52.5 KiB）
  仍为行为级数组，综合时可能映射为寄存器/分布式 RAM，需要后续优化。
- **未做综合/Fmax**：本次 release 报告是 Verilator 功能回归；没有 FPGA 综合、时序或上板实测数据。
- **大文件管理**：`img_d128_*.hex`、`img_d128_reference.mat` 属于大体积生成文件，按现有
  `.gitignore`（`Verification_model/img_*.hex`、`*.mat`）不入 git；可通过
  `run_golden_d128` 重建，校验哈希见 `Verification_model/golden_hex_sha256_d128.txt`。
  已入库的 release 证据为：本报告、`Simulation/axi/logs/run_axi_d128.log`、
  `Simulation/axi/logs/run_axi_release.log`、`Simulation/axi/logs/run_axi_all.log`、
  `Verification_model/d128_golden_run.log`、
  `Verification_model/img_d128_backend_stats.txt`、`golden_hex_sha256_d128.txt` 及 D=128
  黄金可视化 PNG。
- **默认 D=32 回归不受影响**：`sgm_img_flow` 新增可选第 4 个参数（输出前缀，默认 `img`），
  旧调用 `sgm_img_flow(640,480,32)` 行为保持不变；D=128 使用独立前缀 `img_d128`。

## 5. 复现步骤

```powershell
# 1) 生成 D=128 黄金向量（Windows PowerShell，仓库根目录）
matlab -batch "cd('Verification_model'); run_golden_d128"

# 2) D=128 端到端 Verilator 回归（WSL Ubuntu）
bash "Simulation/axi/run_axi.sh" img128
# 或运行包含 D=32 全部回归 + D=128 的 release 模式：
bash "Simulation/axi/run_axi.sh" release
```

产物位置：

- D=128 回归日志：`Simulation/axi/logs/run_axi_d128.log`
- D=128 全套 release 日志：`Simulation/axi/logs/run_axi_release.log`
- D=32 全套回归日志：`Simulation/axi/logs/run_axi_all.log`
- D=128 黄金日志/统计/哈希：`Verification_model/d128_golden_run.log`、
  `Verification_model/img_d128_backend_stats.txt`、
  `Verification_model/golden_hex_sha256_d128.txt`
- D=128 黄金可视化：`test_img/disparity/img_d128_matlab_disparity_{raw,vis,color}.png`
