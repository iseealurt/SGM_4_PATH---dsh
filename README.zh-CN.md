# SGM 四路径立体匹配视差引擎

[English](README.md) | **简体中文**

基于 Verilog-2001 实现的**四路径半全局匹配（SGM）**视差处理单元，包含为其送数的相机数据引擎、位精确的 MATLAB 参考模型，以及一套可在 ModelSim / Icarus Verilog / Verilator 上运行的回归测试。

设计面向 640×480 立体图像对、32 级视差，全部以行为级 RTL 编写，**未实例化任何厂商 IP**，因此可在任意 Verilog 仿真器中仿真，也可移植到任意 FPGA。

核心结果：在一整帧 640×480 实拍图像上，RTL 输出与 MATLAB 参考在 307,200 个像素中有 307,199 个**位精确**一致。

```
                 +---------------------+     +---------------------------+
   相机图像 ----> |   sgm_data_engine   | --> |        sgm_new_4          |
   (AXI / VESA)  |  时序 + 像素解包     |     |  四路径 SGM + WTA + 时序   |
                 +---------------------+     +---------------------------+
```

## 特性亮点

- **四路径代价聚合** —— 水平向左、左上、向上、右上，惩罚项 `P1 = 3`、`P2 = 24`，采用标准 SGM 递推式。
- **单一共享行缓冲** —— 三条基于 RAM 的路径以 `{path_id, bank, col}` 地址空间分时复用同一块自写双端口 RAM，而不是实例化三块独立存储器。
- **对数级归约树** —— WTA 最小值与 `min_k Lr(prev, k)` 项改用两两比较的树形结构，替代串行优先级链，从而压浅关键路径。
- **位精确黄金模型** —— MATLAB 原型完整复现 RTL 的运算，包括无效代价掩码、边界行为以及"最小视差优先"的平局裁决，任何 RTL 改动都可用数值回归校验。
- **自包含验证** —— 四个 ModelSim 测试平台覆盖算法等价性、数据引擎行为、整帧控制时序和实拍图像运行，全部由一键式 `.do` 脚本驱动。

## 目录结构

```
README.md             英文文档
README.zh-CN.md       中文文档（本文件）
RTL/                  可综合的 Verilog 源码
  sgm_new_4.v           四路径 SGM 处理单元：census 匹配代价、聚合、WTA、输出时序
  sgm_new_3.v           sgm_new_4 的兼容封装
  sgm_new_5.v           sgm_new_4 的兼容封装
  sgm_data_engine.v     VESA 时序、像素解包、AXI 读 FSM、每路相机的突发配额
  census_5x5.v          5x5 census 变换顶层
  matrix_5x5.v          5x5 窗口生成器（供 census_5x5 使用）
  rgb2gray.v            RGB 转灰度
  sdp_ram.v             自写的简单双端口 RAM（不依赖厂商 IP）
  signal_sync.v         vsync 脉冲跨时钟域同步器
  VESA_AXI_v_3_0.v      数据引擎使用的 VESA/AXI 胶合逻辑

Bench/                ModelSim 测试平台
  tb_sgm_new_4_algo.v          RTL 与 MATLAB 逐像素比对（32x12，D=32）
  tb_sgm_new_4_img.v           实拍图像整帧验证（640x480，D=32）
  tb_sgm_new_4.v               640x480 控制 / 状态机回归
  tb_sgm_data_engine_func.v    数据引擎功能检查
  tb_rgb2gray.v                RGB 转灰度检查
  tb_sgm_data_engine.v         早期自动生成的测试平台，已被取代，仅留作参考
  rgb2gray.f                   rgb2gray + sgm_data_engine 的 AutoVSP 脚本

Verification_model/   MATLAB 黄金模型与生成脚本
  sgm_4path_prototype.m        小配置下的位精确 SGM 参考模型
  sgm_img_flow.m               实拍图像的 census 激励 + 参考数据生成
  sgm_img_export.m             DUT hex 转 PNG 并计算对比指标
  test_l_census.hex            由 sgm_4path_prototype.m 生成的 32x12 激励
  test_r_census.hex
  test_exp_disp.hex            32x12 的期望视差
  test_got_disp.hex            该配置下采集到的 DUT 输出
  axi_mem_test_model.v         可选 AXI 存储模型（默认不实例化）

Simulation/           仿真流程与辅助脚本
  compile.do                 编译全部源码并加载 tb_sgm_new_4
  compile_algo.do            与 MATLAB 参考比对的算法检查
  compile_data_engine.do     数据引擎检查
  compile_img.do             640x480 实拍图像运行
  run_img_640x480.do         重跑已编译的实拍图像测试
  run_sim.bat                Windows 一键启动脚本
  run_iverilog.sh            开源流程：用 Icarus Verilog 构建并运行
  run_verilator.sh           开源流程：用 Verilator 构建并运行
  verilator/sim_main.cpp     Verilator 流程使用的 C++ 顶层
  wave.do                    波形设置
  verify_outputs.py          将 DUT hex 与 MATLAB hex 对比
  modelsim.ini               最小化的工程库映射（见下文说明）

test_img/             输入立体图像对与已记录的结果
  gray/left_gray_resize.png    640x480 左图
  gray/right_gray_resize.png   640x480 右图
  disparity/                   PNG 渲染图、差异图与验证报告

docs/                 支撑材料
  BRAM_RESOURCE_ANALYSIS.md    块 RAM 预算与各器件的最大搜索范围

formal/               SymbiYosys 形式化属性
  sgm_addr_bounds.sv           行缓冲地址运算的形式化模型
  sgm_legacy_addr.sv           修复前的地址表达式，保留作反例演示
  README.md                    运行方式与证明内容
```

## 算法

### Census 变换

左右图像均在 5×5 窗口上转换为 24 bit census 向量。位序与 RTL 一致：`bit23` 对应窗口位置 `p11`，`bit0` 对应 `p55`，中心像素 `p33` 不参与比较。最外两行与两列被强制置 0，与 `census_5x5` 的边界行为保持一致。

### 匹配代价

匹配代价为左右 census 向量的汉明距离。对于左掩码区域，凡 `col < d` 的像素其代价置为无效值 `SGM_INVALID_COST = 48`。

### 四路径聚合

每条路径指的是**前一像素**相对于当前像素的位置：

| 路径 | 方向 | 存储方式 |
|---|---|---|
| `Lr0` | `(r, c-1)` 水平向左 | 寄存器 |
| `Lr1` | `(r-1, c-1)` 左上对角 | 共享双端口 RAM，乒乓行 bank |
| `Lr2` | `(r-1, c)` 垂直向上 | 共享双端口 RAM，乒乓行 bank |
| `Lr3` | `(r-1, c+1)` 右上对角 | 共享双端口 RAM，乒乓行 bank |

当上一向量位于图像边界时按全 0 处理，此时退化为 `Lr = C`。递推式为标准 SGM 形式：

```text
Lr(p,d) = C(p,d)
          + min( Lr(prev,d),
                 Lr(prev,d-1) + P1,
                 Lr(prev,d+1) + P1,
                 min_k Lr(prev,k) + P2 )
          - min_k Lr(prev,k)
```

聚合代价为 `Lr0 + Lr1 + Lr2 + Lr3`。胜者为王（WTA）阶段选出最小代价，并平局时取**较小**的视差。

### RTL 参数配置

| 参数 | 默认值 | 含义 |
|---|---|---|
| `IMG_WIDTH` | 640 | 帧宽（像素） |
| `IMG_HEIGHT` | 480 | 帧高（像素） |
| `MAX_MATCH_DEPTH_WIDTH` | 5 | 视差级数的 log2（`D = 32`） |
| `SGM_P1` | 3 | 视差小幅变化的惩罚 |
| `SGM_P2` | 24 | 视差大幅变化的惩罚 |
| `SGM_INVALID_COST` | 48 | 左掩码区域的代价 |

## 验证

以下结果均在 ModelSim SE-64 2020.4 上产生，参考数据由 MATLAB R2023a 生成。

### 算法等价性 —— `tb_sgm_new_4_algo`

将 32×12、`D = 32` 的 census 数据对送入 `sgm_new_4`，并与 `test_exp_disp.hex` 逐像素比对。

```text
pixels captured           : 384 / 384
disparity_hsync pulses    : 12 (expect 12)
disparity_vsync pulses    : 1 (expect 1)
mismatching pixels        : 0 / 384
mismatch rate             : 0.000 %
MAE                       : 0.0000
max abs error             : 0
RESULT: PASS (error <= 5%)
```

### 数据引擎 —— `tb_sgm_data_engine_func`

```text
camera1 AXI bursts  : 4 (expect 4)
camera2 AXI bursts  : 4 (expect 4)
wrong burst length  : 0
wrong address step  : 0
camera1 rd_req beats: 8 (expect 8)
camera2 rd_req beats: 8 (expect 8)
first frame FSM -> IDLE: yes
first pixel RGB     : F8 00 00 (expect F8 00 00)
RESULT: PASS
```

### 整帧控制回归 —— `tb_sgm_new_4`

```text
census_rd_en pulses       : 307200 / 307200
FSM IDLE->FRAME_START->FRAME_BUSY->FRAME_END->IDLE : pass
second frame re-trigger   : pass
PASS: 12, FAIL: 0
RESULT: ALL TESTS PASSED!
```

### 实拍图像验证 —— `tb_sgm_new_4_img`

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

唯一不匹配的像素是整帧的最后一个像素 `(r = 479, c = 639)`，其余像素均与 MATLAB 位精确一致。指标记录在
[`test_img/disparity/comparison_metrics.txt`](test_img/disparity/comparison_metrics.txt)，
详细分析见
[`test_img/disparity/simulation_report.md`](test_img/disparity/simulation_report.md)。

| MATLAB 参考 | RTL 输出 |
|---|---|
| ![MATLAB 视差](test_img/disparity/matlab_disparity_color.png) | ![RTL 视差](test_img/disparity/dut_disparity_color.png) |

| 像素差异 |
|---|
| ![差异热图](test_img/disparity/disparity_diff_heatmap.png) |

### 视差图局部模糊的原因

渲染图中大部分区域清晰，但在近景物体上会糊成平滑的色块。这**不是匹配出错，而是视差搜索范围饱和**。

参考配置为 `D = 32`（`MAX_MATCH_DEPTH_WIDTH = 5`），可表示的视差只有 `0 … 31`。当场景真实视差超过 31（即物体比 31 像素位移所对应的距离更近）时，WTA 阶段无法输出真实值，只能给出最大合法值 `31`。这些像素因此被压平成常数平台，在伪彩渲染中表现为一整块均匀色块，而不是连续的深度渐变。

视差直方图直接把这件事显出来了：

| 观察项 | 数值 |
|---|---|
| 被钳在最大值 `d = 31` 的像素 | 26,233，占全帧 **8.54%** |
| `d = 26 … 31` 各档像素数 | 9,908 → 12,227 → 14,021 → 16,150 → 19,452 → **26,233** |
| `d = 31` 像素中被 8 邻域全包围的比例 | 25.1% —— 是实心平台，不是噪点 |
| 直方图众数 | `d = 11`，29,532 像素 |

自然视差分布在众数之后应当单调衰减，这里却**朝边界单调上升**，从 `d = 26` 到 `d = 31` 涨了 165%：真实分布的尾部无处安放，全堆在了最后一个合法值上。再加上 `P2 = 24` 的平滑惩罚会把每个平台沿物体边界扩散，所以饱和区看起来是"糊"的，而不是被硬截断。

**这是配置限制，不是实现缺陷。** RTL 与 MATLAB 参考在 307,199/307,200 个像素上位精确一致，两者给出的是完全相同的饱和结果。把 `MAX_MATCH_DEPTH_WIDTH` 从 5 提到 6 或 7，搜索范围即翻倍或翻两番（`D = 64` / `D = 128`）；块 RAM 分析显示即便 `D = 128` 也能装进所列最小的那颗器件，因此 32 级只是为缩短回归时间而选的默认值，并非硬件上限。完整讨论见
[`test_img/disparity/simulation_report.md`](test_img/disparity/simulation_report.md)。

### D = 128 重跑结果

把 `MAX_MATCH_DEPTH_WIDTH` 改成 7（`D = 128`）重跑同一图像对——用 `sgm_img_flow(640, 480, 128)` 重新生成 MATLAB 参考，再仿真 RTL。截断确实是唯一的病因：

| 指标 | `D = 32` | `D = 128` |
|---|---|---|
| 实际用到的视差范围 | 0 … 31 | 0 … 127 |
| 视差均值 | 18.479 | 24.359 |
| 钳在最大值的像素 | 26,233（8.54%） | 12（0.004%） |
| 直方图高位形态 | 朝 31 攀升 | 平滑衰减：125 → 20、126 → 16、127 → 12 |
| RTL 与 MATLAB 失配 | 1 / 307,200 | 1 / 307,200 |

以 `D = 128` 为基准来评分，`D = 32` 的结果有一帧里三分之一以上是错的——远多于肉眼可见的 8.54%，因为被钳位的代价还会扰动邻域：

| `D = 32` 相对 `D = 128` 基准 | 数值 |
|---|---|
| 完全一致的像素 | 199,688（65.0%） |
| 平均绝对误差 | 5.917 个视差 |
| 误差 > 8 个视差 | 70,703（23.0%） |
| 误差 > 16 个视差 | 46,005（15.0%） |

![D = 32 与 D = 128 对比](test_img/disparity/comparison_d32_vs_d128.png)

四张子图共用 **0–64 的绝对视差色标**，所以同一视差在任何一张图里颜色相同：左列是搜索范围耗尽的结果，右列是完整范围，而上下两行一致正说明 RTL 复现了参考。

> `D = 128` 的 RTL 运行使用 **Icarus Verilog 12.0** 完成，并在 **Verilator 5.020**
> 上复跑，因为开发机上的 ModelSim 许可证已失效；`D = 32` 的运行使用 ModelSim。
> 三者都只报 1 个失配，且是同一帧末像素 `(r = 479, c = 639)`。

## 快速开始

### 环境要求

- **仿真** —— 任何能运行本测试平台的 Verilog 仿真器均可，提供三种流程：
  - ModelSim / QuestaSim（`.do` 脚本；最初的验证环境），
  - Icarus Verilog（`bash Simulation/run_iverilog.sh`），开源，
  - Verilator（`bash Simulation/run_verilator.sh`），开源且三者中最快。

  不需要 FPGA 厂商工具。
- **参考模型**（可选）—— MATLAB R2023a 及 Image Processing Toolbox。

### 运行回归测试

`.do` 脚本通过 `../RTL` 之类的相对路径引用源文件，因此**必须在 `Simulation` 目录下执行**：

```bat
cd Simulation
vsim -do compile_algo.do           :: 与 MATLAB 比对的算法检查
vsim -do compile_data_engine.do    :: 数据引擎检查
vsim -do compile.do                :: 640x480 控制回归
```

在 Windows 上，`Simulation\run_sim.bat` 可一步完成上述操作并叠加波形。

### 仿真器支持与速度

测试平台是纯 Verilog 的，各流程写出的 `img_got_disp.hex` 格式相同，因此
`sgm_img_export.m` 与 `verify_outputs.py` 无需改动。在 640×480、`D = 128`
（307,200 像素）下的实测：

| 仿真器 | 命令 | 耗时 | 结果 |
|---|---|---|---|
| Icarus Verilog 12.0 | `bash run_iverilog.sh 7` | 2,105 s | 1 / 307,200 失配 |
| Verilator 5.020 | `bash run_verilator.sh 7` | 25~27 s | 1 / 307,200 失配 |
| ModelSim SE-64 2020.4 | `vsim -do compile_img.do` | 原验证环境 | 1 / 307,200 失配 |

两个脚本的第一个参数是测试平台参数 `MAX_MATCH_DEPTH_WIDTH`（默认 `5`，即
`D = 32`），后面可选帧宽与帧高，例如 `bash run_verilator.sh 7 640 480`。
Verilator 需要 C++ 顶层，已提供于 `Simulation/verilator/sim_main.cpp`；它还在
临时目录中构建，因此仓库路径含空格时也能正常工作。

### 关于 `Simulation/modelsim.ini`

仓库中提供的是一个**最小化**的工程级 `modelsim.ini`，仅把逻辑库 `work` 映射到相对目录 `./work`，不含任何绝对路径。

ModelSim 总是先加载其安装目录下的 `modelsim.ini`（该文件定义了预编译的 `std`、`ieee` 等库），再叠加本地的这份。由于各人安装位置不同，本地文件刻意**不**重定义这些库：

1. 保持 `Simulation/modelsim.ini` 原样，ModelSim 会使用其自带的标库。这是推荐做法。
2. 若需要额外的或迁移过的库，直接添加到 `Simulation/modelsim.ini`。
3. 若想完全沿用你现有的库配置，让仿真器指向你自己的文件并忽略工程内这份：

   ```bat
   vsim -ini <你的modelsim.ini路径> -do compile.do
   ```

如果 ModelSim 报 `INIVersion` 不匹配，修改或删除文件顶部的 `[Version]` 项即可，工具会按你的版本自动重写。

### 重新生成参考数据与激励数据

体积较大的生成文件**未存入本仓库**。运行实拍图像流程前需先重新生成：

1. 小配置（32×12）—— 生成 `test_l_census.hex`、`test_r_census.hex` 和 `test_exp_disp.hex`：

   ```matlab
   run('Verification_model/sgm_4path_prototype.m')
   ```

2. 实拍图像配置（640×480）—— 生成 `img_l_census.hex`、`img_r_census.hex`、`img_exp_disp.hex`、MATLAB 渲染 PNG 以及 `img_reference.mat`。所有路径均相对脚本自身解析：

   ```matlab
   sgm_img_flow
   ```

3. 运行 DUT，再把其 hex 转成图像与指标：

   ```bat
   cd Simulation
   vsim -do compile_img.do
   cd ..
   matlab -batch "sgm_img_export"      :: DUT hex -> PNG + 指标
   python Simulation\verify_outputs.py :: 可选的数值交叉校验
   ```

`sgm_img_export.m` 会覆盖 `test_img/disparity` 下的 PNG 渲染图和 `comparison_metrics.txt`。

## 实现说明

### 非 2 的幂宽度下的行缓冲地址修正

`sgm_new_4` 原先用 `{ram_row_bank, stage4_col_d1}` 拼接出三条路径的 RAM 地址。当 `IMG_WIDTH` 不是 2 的幂时，这种位拼接会加上 `bank * 2^COL_CNT_WIDTH` 而非 `bank * IMG_WIDTH`，从而越过 `MEM_DEPTH = 2*IMG_WIDTH`：对 640×480，地址可达 1663，而深度只有 1280。现在的地址逻辑改用显式的 `PATH_RAM_BANK_OFFSET = IMG_WIDTH`，并将所有参与运算的量扩展至 `PATH_RAM_AW` 位：

```verilog
lr1_wr_addr = (ram_row_bank ? PATH_RAM_BANK_OFFSET : 0) + stage4_col_d1_ext;
lr1_rd_addr = ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : 0)
            + (stage4_col_d1_ext - 1);
```

修正后的回归：`tb_sgm_new_4_algo` 0/384 不匹配，`tb_sgm_new_4_img` 在 640×12 下 0/7680，在 640×480 下 1/307200 —— 全部 PASS。

### 关键路径优化

- `Lr1`/`Lr2`/`Lr3` 共享同一块 `sdp_ram`，地址空间为 `{path_id, bank, col}`（`MEM_DEPTH = 3 * 2 * IMG_WIDTH`），由原有的 stage4/stage6 独热时隙选择。
- WTA 最小值改用 log2(`D`) 级两两比较树，替代 `D` 级串行优先级链。
- `path_prev_min`、`lr0_prev_min`、`lr0_curr_min` 均为 log2(`D`) 级最小值树，四选一的 `R_min` 改为两级两两比较。
- 所有两两比较节点使用 `<=` 且优先较小索引，从而位精确复现原先"取首个最小值"的 `<` 语义。

优化前后 `img_got_disp.hex` 逐字节一致。完整报告见
[`test_img/disparity/optimization_report.md`](test_img/disparity/optimization_report.md)。

### 兼容封装

`sgm_new_3` 与 `sgm_new_5` 是 `sgm_new_4` 的薄封装，以保证既有的顶层例化继续可用。`tb_sgm_data_engine.v` 是早期自动生成的测试平台，引用了未声明的 localparam 且未驱动 `pix_clk`/`axi_clk`，已被 `tb_sgm_data_engine_func.v` 取代，仅留作参考。

### 寄存器数组的 Verilator 兼容写法

Verilator 不支持在过程式 `for` 循环里对数组做非阻塞赋值（报 `BLKLOOPINIT`）。
因此流水线寄存器（`xor_window`、`xor_outcome`、`popcount_s1`、`popcount_s2`、
`hamming_dist`、`Lr0_prev`）改为由隐式 `generate` 循环生成逐元素 `always` 块，
`sdp_ram` 的存储器复位则改用阻塞赋值。

关键是**保留非阻塞语义**：若把这些赋值直接改成阻塞，会改变同一拍内多个
`always` 块之间的可见性，结果是几乎每个像素都差 1 个视差。改用 generate 写法后
输出仍位精确——307,200 个像素中失配 1 个，与 ModelSim、Icarus 完全一致。

## 形式化验证

[`formal/`](formal/) 下有一个 SymbiYosys 小 demo：证明所有使能的行缓冲地址在任意
合法列号下都不越界，并用反例演示修复前的 `{bank, col}` 位拼接表达式会溢出
（`bank = 1`、`col = 512` 时得到 `1536 > 1280`）。

```bash
cd formal
sby -f sgm_addr_bounds.sby     # PASS（k-归纳证明）
sby -f sgm_legacy_addr.sby     # FAIL 并给出反例——这就是 demo 的意义
```

属性、假设与工具安装见 [`formal/README.md`](formal/README.md)。

## 资源占用与移植

参考配置（640×480，`D = 32`）的行缓冲开销为
`3 条路径 × 2 个行 bank × 640 × 32 × 6 bit = 737,280 bit`，恰好 **40 块 18 Kb 块 RAM**。聚合运算本身不需要 DSP。

若把代价缓冲改为**每级视差独占一块 18 Kb 块 RAM**（每像素一个 6 bit 代价字，落在块 RAM 的 9 bit 模式），能装进单块的最大 VESA 分辨率为
**2048×1152（QWXGA）** —— 2048 字 × 9 bit = 18,432 bit，恰好占满 100%。在该分辨率下，按块 RAM 占用率不超过 90% 计算，理论最大搜索范围为：

| 器件 | 厂商 | 18 Kb 块数 | 最大 `D`（2^k） | 占画幅比例 |
|---|---|---|---|---|
| PG2L50H | 紫光同创 Logos-2 | 170 | 128 | 6.25 % |
| PG2L100H | 紫光同创 Logos-2 | 310 | 256 | 12.5 % |
| PG2L200H | 紫光同创 Logos-2 | 830 | 512 | 25 % |
| XC7Z020 | AMD Zynq-7000 | 280 | 128 | 6.25 % |
| XC7K325T | AMD Kintex-7 | 890 | 512 | 25 % |

上述五款器件均支持把 36 Kb 块拆成两个独立的 18 Kb 块，因此按 18 Kb 统计成立。完整推导、1920×1080 与 3840×2160 的情形以及相关假设见
[`docs/BRAM_RESOURCE_ANALYSIS.md`](docs/BRAM_RESOURCE_ANALYSIS.md)（目前为英文版）。

## 许可证

本项目以 [MIT 许可证](LICENSE) 发布。

Copyright (c) 2026 iseealurt

MATLAB 与 ModelSim/QuestaSim 分别为其各自所有者的商业产品，本仓库仅将其作为开发工具使用，不随仓库分发。
