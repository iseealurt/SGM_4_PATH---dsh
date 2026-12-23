# SGM 四路径立体匹配视差加速器（SystemVerilog，AXI4-Full）

[English](README.md) | **简体中文**

基于 **SystemVerilog** 实现的四路径半全局匹配（SGM）立体匹配视差加速器，包含：

- 片上 5×5 census 前级（直接输入左右 8-bit 灰度对）；
- 四路径 SGM 聚合 + WTA 整数视差；
- 后端优化：winner-margin 置信度、抛物线 Q12.4 亚像素插值、**2 轮 3×3 距离加权插值 +
  残留空洞行内回退**、可选 3×3 中值滤波；
- 标准 **AXI4-Full** 数据从接口（64-bit）与 **AXI4-Lite** 控制从接口（32-bit），
  供 DMA 驱动的 SoC 集成；
- 位精确的 MATLAB 黄金模型与完整回归套件。

设计面向 640×480 分辨率、32 级视差，全部为行为级 RTL，不实例化任何厂商 IP。

**核心结果：** 在 640×480 实拍图像对（`D = 32`）上，RTL 的 census、整数 WTA 视差、
置信度、亚像素视差、空洞填充结果与 MATLAB 黄金模型 **307,200 / 307,200 个像素全部
位精确一致（0 失配）**；旧 Verilog-2001 原型在帧末像素 `(r=479,c=639)` 的缺陷已修复。

**30 fps 性能收敛（PG2L50H-FBG484，-5 速度等级）：** SGM 核心与 FPGA 后端已针对吞吐与时序
重构。默认 640×480、D=32 的完整流式数据通路（FPGA census + FPGA 后端 + core）实测
**1,853,408 拍 = 6.0332 拍/像素 = 29.65 ms = 33.72 fps**，`sgm_clk` 时序收敛在
**62.5 MHz**（PDS 报告 **All Constraints Met**，估计 Fmax **72.07 MHz**），AXI 总线保持
100 MHz 收敛。紧凑部署顶层在流式 AXI-Lite 主机下也完成了端到端实测：
**29.81 ms / 33.54 fps**（100 MHz AXI / 62.5 MHz SGM）。
详见 [`docs/PERFORMANCE_30FPS.md`](docs/PERFORMANCE_30FPS.md) 与
[`pango/README.md`](pango/README.md)。

**2026-12-17 优化更新（D=64 部署）：** 根据
[`docs/DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md`](docs/DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md)
的根因报告，`sgm_core` 行缓冲改为归一化饱和 q 压缩（5 bit/项），使 D=64 可在
PG2L50H 上实现（PDS 总 DRM 72.5/85）；同时修正左边界/置信度语义、重定时 pmin
树并流水化控制寄存器读路径。640×480 D=64 全图 FPGA 数据通路与 MATLAB 黄金
**307,200/307,200 位精确**，吞吐 **1,853,416 拍 = 6.0333 拍/像素 = 33.72 fps**
（62.5 MHz），AXI-Lite 端到端 **33.54 fps**；Middlebury 2014 真值评估的
final `|err|>2` 由 37.66% 降至 **11.01%**，高置信错误由 27.93% 降至 **6.89%**。
详见 [`docs/OPTIMIZATION_2026-12-17_D64.md`](docs/OPTIMIZATION_2026-12-17_D64.md)。

**2026-12-21 工具迁移重构建：** 未改 RTL，用 **PDS 2025.2-ads（build 211867）** 跑通
全流程，最终报告 **All Constraints Met**（`aclk` 100 MHz、估计 107.5038 MHz、WNS
+0.698 ns；`sgm_clk` 62.5 MHz、估计 65.4236 MHz、WNS +0.715 ns；全部 0 failing
endpoints），资源为 23,082 LUT、10,960 FF、72.5 个等效 DRM36K，并重新生成比特流、
post-fit 网表/SDF 和功耗报告。PDS 2025.2 生成比特流时强制要求显式 I/O 约束，本次
新增的引脚文件冻结了 2022.2 工具自动选出的位置，**不是经开发板引脚验证的分配**，
详见 [`docs/PDS_2025_2_REBUILD.md`](docs/PDS_2025_2_REBUILD.md)。

规格与设计文档：

- [`docs/SPEC_backend_axi_sv.md`](docs/SPEC_backend_axi_sv.md)：已确认的规格（后端算法、
  AXI 协议、SV 迁移、验收标准）；
- [`docs/INTERFACES.md`](docs/INTERFACES.md)：并行开发使用的冻结接口契约；
- [`docs/IMPLEMENTATION_REPORT.md`](docs/IMPLEMENTATION_REPORT.md)：最终实现与验证报告；
- [`docs/PERFORMANCE_30FPS.md`](docs/PERFORMANCE_30FPS.md)：PG2L50H 30 fps 吞吐/时序收敛报告
  （core 与 FPGA 后端优化）；
- [`docs/OPTIMIZATION_2026-12-17_D64.md`](docs/OPTIMIZATION_2026-12-17_D64.md)：
  D=64 行缓冲压缩/置信度边界修正/时序收敛实施与验证报告；
- [`docs/DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md`](docs/DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md)：
  高置信错误视差的 Middlebury 真值根因分析；
- [`docs/RELEASE_REPORT_D128.md`](docs/RELEASE_REPORT_D128.md)：D=128 原图 Verilator
  release 报告；
- [`Update-disparity/`](Update-disparity/)：旧版本（未优化）与新版本（优化后）视差对比图
  及生成脚本；
- [`Bench/axi/README.md`](Bench/axi/README.md)、[`Bench/datapath/REPORT.md`](Bench/datapath/REPORT.md)：
  分模块测试报告；
- [`Verification_model/README_backend.md`](Verification_model/README_backend.md)：
  MATLAB 黄金模型说明。

---

## 特性亮点

- **片上 census 前级** —— 左右相机各 8-bit 灰度 → 5×5 census；严格 `>` 比较；
  `bit23 = p11 … bit0 = p55`（不含中心 `p33`）；外两行两列强制置 0；与 MATLAB
  `census_5x5_ref` 逐位一致；帧尾完整输出 W×H 对（最后两行/列边界 0）。
- **四路径 SGM + WTA** —— 左、左上、上、右上四路径，`P1 = 3`、`P2 = 24`，WTA 平局取
  较小视差。新 SV core 使用 3 块独立双端口行缓冲 RAM 与六状态平衡树流水线
  （6 拍/像素，行缓冲字内保存 `pmin`），全流水
  valid/ready 反压。
- **后端（新增）**：
  - 置信度：winner margin `clamp(second_min − best, 0, 255)`，阈值默认 8，
    可通过 CSR 运行时配置，同时输出置信度图；
  - 亚像素：对 `Ssum[d*−1], Ssum[d*], Ssum[d*+1]` 做抛物线拟合，**Q12.4**
    （16-bit，1/16 像素），整数舍入规则与 MATLAB 位精确一致；
  - 空洞填充：先做 **2 轮全局同步 3×3 距离加权插值**（正交权重 2、对角权重 1，
    核 `[[1,2,1],[2,0,2],[1,2,1]]`），再对两轮后的残留空洞做行内双向最近/线性回退
    （回退模式与最大搜索距离可配）；
  - 可选 3×3 中值滤波（默认关闭）。
- **AXI4-Full 从接口（64-bit 数据）** —— 输入/输出各 16 MB 流式窗口，INCR 突发最长
  256 拍，支持 W 先于 AW，全链路无损反压，非法访问返回 `SLVERR`。
- **AXI4-Lite 从接口（32-bit）** —— CSR 负责帧控制、后端配置、状态/错误、帧计数与
  能力寄存器。
- **位精确 MATLAB 黄金模型** —— 四阶段均为整数精确实现，自带独立自检脚本，生成小配置
  （32×12）与实图（640×480）的可复现 hex 向量。
- **SystemVerilog 迁移** —— 全部 RTL 已迁移为 `.sv`；`sgm_new_4/3/5` 保留旧端口兼容
  包装；补全原先缺失的 FIFO 黑盒（`FIFO_8w1024d`、`fifo_256b6d`、`fifo_24b6d`），
  全仓库可独立编译。
- **完整回归** —— Verilator AXI4-Full/Lite BFM 协议与数据检查、随机反压压力测试、
  37 项数据通路回归、Icarus 4-state 冒烟测试及全部旧回归通过。

---

## 总体架构

```
                +------------------------- sgm_top.sv --------------------------+
 AXI4-Lite      |  sgm_axil_slave.sv                                            |
 slave (32-bit) |   CTRL / STATUS / CONF_THRESH / BACKEND_CFG / ...             |
      =========>|   START -> frame_open, BUSY/DONE, FRAME_COUNT                 |
                |                                                               |
 AXI4-Full      |  sgm_axi_slave.sv                                             |
 slave (64-bit) |   AW/W/B/AR/R 协议、INPUT/OUTPUT 流式窗口、输入/输出 FIFO、    |
   INPUT 窗口   |   W-before-AW、溢出/下溢检查                                  |
   OUTPUT 窗口  |          | 原始灰度对 (16 bit/beat)     ^ 64-bit 结果字          |
                |          v                                  |                 |
                |  +---------------------------- sgm_datapath.sv ------------+   |
                |  | census_5x5_stream（左右相机）                          |   |
                |  |        | 24-bit census 对 (valid/ready)                 |   |
                |  |        v                                               |   |
                |  | sgm_core.sv：四路径 SGM + WTA（6 拍/像素）              |   |
                |  |        | out_disp (d*) + 完整 Ssum 向量              |   |
                |  |        v                                               |   |
                |  | sgm_backend.sv：置信度→亚像素→空洞填充（可选 3×3 中值） |   |
                |  +--------|-----------------------------------------------+   |
                +-----------|----------------------------------------------------+
                            v  out_valid/out_ready，每帧 W*H 个字
```

- **数据面**采用流式窗口，不需要整帧 BRAM：DMA 向 INPUT 窗口写入 W×H 个原始灰度对，
  处理流水边写边算，结果经 OUTPUT 窗口读出 W×H 个 64-bit 字；内部所有级均采用
  valid/ready 无损反压。
- **控制面**为独立 AXI4-Lite 从端口。写 `START` 启动一帧；`STATUS.BUSY` 从 `START`
  一直保持到主机接受最后一个结果拍（R 通道握手），此时置 `DONE` 并使 `FRAME_COUNT` 加一。
- **单帧在途**：只有上一帧 W×H 个输出拍全部读完（或 `ABORT` / `SOFT_RESET`）后，
  才接受下一帧 `START`。

---

## 目录结构

```
RTL/                         SystemVerilog 源码（全部可综合，无厂商 IP）
  sgm_top.sv                 AXI4-Full + AXI4-Lite 顶层、帧控制器
  sgm_axi_slave.sv           AXI4-Full 协议从接口 + 输入/输出 FIFO
  sgm_axil_slave.sv          AXI4-Lite CSR 从接口
  sgm_fifo_axi.sv            AXI 前端使用的同步 FWFT FIFO
  sgm_datapath.sv            census -> core -> backend 流式封装
  census_5x5_stream.sv       双相机灰度 -> 5×5 census 流
  sgm_core.sv                四路径 SGM + WTA 核心（valid/ready，6 拍/像素）
  sgm_backend.sv             置信度/亚像素/空洞填充/中值/打包
  sgm_pkg.sv                 共享常量与 CSR/状态位定义
  sgm_new_4.sv               旧端口兼容包装（整数视差），内部实例化 sgm_core
  sgm_new_3.sv, sgm_new_5.sv 兼容包装
  sdp_ram.sv                 简单双端口 RAM
  census_5x5.sv, matrix_5x5.sv, rgb2gray.sv, signal_sync.sv   旧 VESA 模块
  sgm_data_engine.sv, VESA_AXI_v_3_0.sv                       旧相机数据引擎
  sgm_fifo_legacy.sv         旧流程缺失 FIFO 黑盒的自写 SV 实现

Bench/
  axi/                       Verilator AXI4-Full/Lite BFM、stub、Icarus 4-state 冒烟
  datapath/                  Verilator 数据通路/census/包装测试 + Python 参考模型
  tb_sgm_new_4_algo.v        旧算法回归（32×12，D=32）
  tb_sgm_new_4_img.v         旧实图回归（640×480，D=32）
  tb_sgm_new_4.v             旧控制/状态机回归
  tb_sgm_data_engine_func.v  旧数据引擎检查
  tb_rgb2gray.v              旧 RGB 转灰度检查
  tb_sgm_data_engine.v       已被取代的早期测试平台，仅留作参考

Simulation/
  axi/run_axi.sh             一键 Verilator AXI4-Full/Lite 回归
  run_verilator.sh           旧实图回归（Verilator）
  run_iverilog.sh            旧实图回归（Icarus Verilog）
  compare_result.py          打包/分阶段 hex 与 MATLAB 黄金结果比对
  compile*.do, run_img_640x480.do, run_sim.bat   ModelSim 脚本（已更新为 .sv）
  verilator/sim_main.cpp     旧 Verilator C++ 顶层
  verify_outputs.py          旧数值交叉校验

Verification_model/          MATLAB 黄金模型与生成向量
  sgm_img_flow.m             实图流程（census + SGM + 后端 + hex）
  small_flow.m               32×12 确定性灰度对 + 全流程参考
  sgm_backend_ref.m          整数精确后端参考
  sgm_4path_ref.m, sgm_matching_cost_ref.m, census_5x5_ref.m
  sgm_pack_ref.m, write_hex_file.m, backend_stats_text.m
  verify_vectors.m           独立自检全部向量
  run_golden_all.m           一键生成黄金向量
  run_golden_d128.m          D=128 实图黄金数据（img_d128_* 文件）
  small_pix.hex, small_exp_*.hex, img_pix.hex, img_exp_*.hex
  backend_stats.md, README_backend.md, test_*.hex（旧向量）

docs/
  SPEC_backend_axi_sv.md     已确认规格
  INTERFACES.md              冻结接口契约
  IMPLEMENTATION_REPORT.md   实现与验证报告
  RELEASE_REPORT_D128.md     D=128 实图 release 报告
  BRAM_RESOURCE_ANALYSIS.md  BRAM / 搜索范围分析（英文）

formal/                      SymbiYosys 行缓冲地址边界 demo（针对旧共享 RAM 地址
                             方案的历史模型，见下文说明）

test_img/                    输入立体图像对与历史报告/图像
Update-disparity/            旧/新版本视差对比图、生成脚本与说明
```

> 较大的 `Verification_model/img_*.hex` 与 `*.mat` 由现有 `.gitignore` 排除，可用
> `run_golden_all` 重新生成；小配置 `small_*.hex` 已纳入版本管理。

---

## 算法

### 1. 片上 5×5 census

输入为同一像素坐标的左右 8-bit 灰度对。每个相机的 5×5 窗口按行优先记 `p11 … p55`，
中心 `p33` 不参与比较：

```text
bit23 = (p11 > p33), bit22 = (p12 > p33), ..., bit0 = (p55 > p33)
```

比较为严格 `>`；位于最外 2 行或最外 2 列的像素 `census = 0`。两个相机同延迟处理，
每帧输出恰好 W×H 对 census，包含最后两行/两列（边界 0）。

### 2. 匹配代价与四路径 SGM

- 匹配代价：两路 24-bit census 的汉明距离；左掩码区域 `col < d` 置
  `SGM_INVALID_COST = 48`。
- 路径：`Lr0 = (r,c−1)`、`Lr1 = (r−1,c−1)`、`Lr2 = (r−1,c)`、`Lr3 = (r−1,c+1)`；
  边界处 prev 向量全 0（`Lr = C`）。
- 递推：`Lr(p,d) = C(p,d) + min(Lr(prev,d), Lr(prev,d−1)+P1, Lr(prev,d+1)+P1,
  min_k Lr(prev,k)+P2) − min_k Lr(prev,k)`。
- `Ssum = Lr0 + Lr1 + Lr2 + Lr3`；WTA 取 `d* = argmin_d Ssum[d]`，平局取**较小**视差。

### 3. 置信度（winner margin）

`second = min_{d ≠ d*} Ssum[d]`（与最优相等的代价计入次优），

```text
confidence = clamp(second − best, 0, 255)          （8-bit）
valid_raw  = confidence >= CONF_THRESH             （默认 8，可由 CSR 配置）
```

### 4. 亚像素插值（抛物线，Q12.4）

令 `c0 = Ssum[d*]`、`c− = Ssum[d*−1]`、`c+ = Ssum[d*+1]`：

```text
den   = 2 * (c− + c+ − 2*c0)                       （>= 0）
num   = (c− − c+) * 2^4
delta = sign(num) * floor((|num| + den/2) / den)   （den 为偶数；半值远离零）
delta = clamp(delta, −8, +8)
disp_sub = clamp((d* << 4) + delta, 0, (D−1) << 4) （16-bit 无符号 Q12.4）
```

`d* = 0`、`d* = D−1` 或 `den = 0` 时 `delta = 0`。`SUBPIXEL_EN = 0` 时
`disp_sub = d* << 4`。

### 5. 空洞填充

`HOLE_FILL_EN = 1` 时：

1. 初始化 `cur_val = disp_sub`、`cur_valid = valid_raw`。
2. 执行 **2 轮全局同步** 3×3 距离加权插值：每轮中所有无效像素只使用上一轮的
   `cur_val/cur_valid`（不使用本轮刚填入的值）。对每个无效像素，在 3×3 的 8 个邻点中
   只统计 `cur_valid=1` 的邻点（越界忽略）；正交邻点权重 2、对角邻点权重 1
   （核 `[[1,2,1],[2,0,2],[1,2,1]]`，中心不参与）。令 `num = Σ w_i*cur_val_i`、
   `den = Σ w_i`：

   ```text
   den > 0：next_val = floor((2*num + den) / (2*den))   （Q12.4，四舍五入半值向上）
            next_valid = 1
   den = 0：next_val = 0，next_valid = 0
   ```

   有效像素在每一轮保持原值。
3. 两轮后仍无效的残留空洞按行内双向最近有效邻点回退（以 pass2 的 `cur_valid/cur_val`
   为有效定义）：`d_L`/`d_R` 为左右最近有效距离，`FILL_MAX_DIST>0` 时超距候选忽略；
   两侧都无 → `valid_filled=0, disp_final=0`；只有一侧 → 取该侧；两侧都存在 →
   `FILL_MODE=0` 取较近侧（平局取左），`FILL_MODE=1` 线性
   `floor((v_L*d_R + v_R*d_L + (d_L+d_R)/2) / (d_L+d_R))`（Q12.4，四舍五入）。

`HOLE_FILL_EN = 0` 时 `valid_filled = valid_raw`，`disp_final =
valid_raw ? disp_sub : 0`。默认实图运行中 2 轮 3×3 分别填充 150,572（D=32）/ 137,788
（D=128）个像素，仅 1,361 / 1,377 个像素（0.4430% / 0.4482%）需要行内回退。

### 6. 可选 3×3 中值（`MEDIAN_EN`，默认 0）

统计 3×3 邻域中 `valid_filled = 1` 的像素：0 个 → 无效/0；奇数个取中值；偶数个取
`(a+b+1) >> 1`（四舍五入）。约增加 2 行缓冲/延迟。

### 7. 输出字格式（64-bit，每像素一个）

| 位域 | 名称 | 说明 |
|---|---|---|
| `[15:0]` | `disp_int` | WTA 整数视差 `d*` |
| `[31:16]` | `disp_sub` | 亚像素结果 Q12.4（填充前） |
| `[39:32]` | `confidence` | winner margin，饱和到 255 |
| `[40]` | `valid_raw` | `confidence >= CONF_THRESH` |
| `[41]` | `valid_filled` | 填充/中值后有效 |
| `[47:42]` | 保留 | 0 |
| `[63:48]` | `disp_final` | 填充（及可选中值）后的 Q12.4 视差 |

### 默认参数

| 参数/寄存器 | 默认值 | 说明 |
|---|---|---|
| `IMG_WIDTH` / `IMG_HEIGHT` | 640 / 480 | 帧尺寸（综合期参数，可 CSR 回读） |
| `MAX_MATCH_DEPTH_WIDTH` | 5 | `D = 32`（支持 6/7，小图已测） |
| `SGM_P1` / `SGM_P2` / `SGM_INVALID_COST` | 3 / 24 / 48 | 惩罚项 / 掩码代价 |
| `SUB_FRAC_BITS` | 4 | 亚像素小数位（Q12.4） |
| `CONF_THRESH` | 8 | 置信度阈值（CSR） |
| `SUBPIXEL_EN` / `HOLE_FILL_EN` / `MEDIAN_EN` | 1 / 1 / 0 | 后端开关（CSR `BACKEND_CFG`） |
| `FILL_MODE` / `FILL_MAX_DIST` | 0 / 0 | 残留空洞行内回退：0 最近邻 / 1 线性；搜索距离 0=整行 |

---

## AXI4-Full / AXI4-Lite 接口

### 端口与时钟

- 单时钟 `aclk`，低有效复位 `aresetn`。
- AXI4-Full 从端口 `s_axi_*`：64-bit 数据、32-bit 地址、4-bit ID，标准 AW/W/B/AR/R
  信号（含 `awlock/awcache/awprot/awqos/awregion` 等；不支持的属性返回 `SLVERR`）。
  `VALID/READY` 规则、单笔写突发/单笔读突发在途、`BID/RID` 回显、`RLAST`、每笔写突发
  一个 `B`。
- AXI4-Lite 从端口 `s_axil_*`：32-bit 数据、8-bit 地址、单拍 CSR 访问、按字节
  `WSTRB`、`AW/W` 顺序任意。

### AXI4-Full 地址窗口

| 区域 | 地址范围 | 方向 | 内容 |
|---|---|---|---|
| INPUT | `0x0100_0000 – 0x01FF_FFFF` | 只写 | 灰度对流，每拍 64-bit = 1 像素 |
| OUTPUT | `0x0200_0000 – 0x02FF_FFFF` | 只读 | 结果字流，每拍 64-bit = 1 像素 |

- 仅接受 `INCR`、`SIZE = 3`（8 字节）、8 字节对齐、`LEN = 0..255`、`LOCK = 0`、
  `WSTRB = 0xFF`；整笔突发不得越过窗口末尾。
- 窗口内地址偏移被忽略，拍按光栅顺序消费/产生；每帧恰好 W×H 个输入拍和 W×H 个输出拍，
  可从窗口内任意 8 字节对齐地址开始。DMA 可按递增地址发突发（遵守 AXI 4KB 边界规则）。
- 写 OUTPUT、读 INPUT、未映射地址、非法属性、方向/对齐/尺寸错误：`SLVERR`。
- 输入拍：`[7:0] = left gray`，`[15:8] = right gray`，`[63:16]` 忽略。
- 输出拍：第 7 节的 64-bit 字。
- 支持 W 先于 AW（前端 256 拍缓冲）；输入/输出 FIFO 解耦 AXI 主机与数据通路；
  WREADY/RVALID 反压端到端传递，不丢拍、不重复。

### AXI4-Lite CSR 表（32-bit，4 字节对齐）

| 偏移 | 名称 | 访问 | 默认 | 字段 |
|---|---|---|---|---|
| `0x00` | `CTRL` | W1S | 0 | `[0] START`（自清零）；`[1] SOFT_RESET`；`[2] ABORT` |
| `0x04` | `STATUS` | R/W1C | 0 | `[0] BUSY`；`[1] DONE`；`[2] ERR_PROTOCOL`；`[3] ERR_OVERFLOW`；`[4] ERR_UNDERFLOW`；`[5] ERR_FRAME_ABORT` |
| `0x08` | `CONF_THRESH` | RW | 8 | `[7:0]` 置信度阈值 |
| `0x0C` | `BACKEND_CFG` | RW | `0x3` | `[0] SUBPIXEL_EN`；`[1] HOLE_FILL_EN`；`[2] MEDIAN_EN`；`[3] FILL_MODE` |
| `0x10` | `FILL_MAX_DIST` | RW | 0 | `[11:0]` 最大填充距离，0=整行 |
| `0x14` | `FRAME_COUNT` | RO | 0 | 已完成帧计数（32-bit 回绕） |
| `0x18` | `CAP0` | RO | – | `[15:0] IMG_WIDTH`，`[31:16] IMG_HEIGHT` |
| `0x1C` | `CAP1` | RO | – | `[7:0] MAX_MATCH_DEPTH_WIDTH`，`[15:8] SUB_FRAC_BITS`，`[31:24] VERSION = 0x01` |
| `0x20` | `CAP2` | RO | – | `[7:0] AXI_DATA_WIDTH/8`，`[15:8] AXI_ID_WIDTH` |
| `0x24` | `ERR_INFO` | RO | 0 | 最近错误码/读写标志/地址低位 |

- `START` 仅在空闲时接受（无在途帧）；busy 时写 `START` 置 `ERR_PROTOCOL`。
  `STATUS.BUSY` 从 `START` 保持到最后一个（第 W×H 个）结果拍在 R 通道被主机接受；
  该握手同时置 `STATUS.DONE` 并使 `FRAME_COUNT` 加一。
- 配置寄存器在 `START` 时采样；`BUSY` 期间写入只影响下一帧。
- 未 `START` 时写 INPUT → `SLVERR` + `ERR_PROTOCOL`；帧内超过 W×H 个输入拍 →
  `SLVERR` + `ERR_OVERFLOW`；读取超过 W×H 个输出拍（或无帧可读）→
  `SLVERR` + `ERR_UNDERFLOW`。
- `SOFT_RESET` 复位数据通路/FIFO/状态，保留配置寄存器与 `FRAME_COUNT`；`ABORT` 中止
  当前帧、置 `ERR_FRAME_ABORT`，并干净地结束在途 AXI 突发。
- 写 RO 寄存器忽略（`OKAY`）；未对齐或未定义 CSR 偏移返回 `SLVERR`。

推荐软件流程：

```text
配置 CSR（CONF_THRESH / BACKEND_CFG / FILL_MAX_DIST）
写 CTRL.START = 1
向 INPUT 窗口写 W*H 个输入拍（AXI4-Full），并从 OUTPUT 窗口读 W*H 个结果拍
（可边写边读；大帧建议并发读取）
轮询 STATUS.DONE / 等待完成
读 FRAME_COUNT / W1C 清 STATUS
```

大帧需要边写边读：数据通路是流式的，输出 FIFO 容量有限。

---

## 验证

以下结果均基于当前 SystemVerilog RTL，使用 **Verilator 5.020**、**Icarus Verilog
12.0** 与 **MATLAB R2023a** 实际运行得到。ModelSim `.do` 脚本已同步为 `.sv` 文件列表，
但开发机许可证不可用，未实际重跑。

### 结果汇总

| 套件 | 范围 | 结果 |
|---|---|---|
| MATLAB 黄金自检（`run_golden_all`） | 小配置 32×12 + 640×480；census/SGM/四阶段/打包 | 全部检查 0 失配，退出码 0（68 s） |
| AXI4-Full/Lite 回归（`Simulation/axi/run_axi.sh all`） | stub 协议套件 + 真实数据通路小图与实图 + Icarus 4-state 冒烟 | PASS；stub 359 checks；small 384/384 精确；img 307,200/307,200 精确 |
| **D=128 实图 release**（`Simulation/axi/run_axi.sh img128`，原始灰度位图） | 真实数据通路 640×480，`MAX_MATCH_DEPTH_WIDTH=7`，AXI4-Full 原始灰度输入 | **PASS：307,200/307,200 位精确（0 失配），协议 0 失败** |
| 数据通路套件（`Bench/datapath/run_all.sh`） | census、小/实图、9 种配置开关、反压压力、abort、D=64/128、包装回归、lint | **37 PASS / 0 FAIL** |
| 旧回归 | `tb_sgm_new_4_algo`、`tb_sgm_new_4_img`、`tb_sgm_new_4`、`tb_sgm_data_engine_func`、`tb_rgb2gray` | 全部 PASS |
| Verilator lint | 顶层 + AXI（严格 `-Wall`） | 干净；数据通路仅有已说明的位宽/未用告警，无 error |

### 位精确黄金比对（默认配置：CONF_THRESH=8、SUBPIXEL_EN=1、HOLE_FILL_EN=1、MEDIAN_EN=0、FILL_MODE=0）

| 输出 | 小配置 32×12（384 像素） | 实图 640×480（307,200 像素） |
|---|---|---|
| 64-bit 打包字失配 | 0 / 384 | **0 / 307,200** |
| `disp_int` 失配 | 0 | 0 |
| `confidence` 失配 | 0 | 0 |
| `valid_raw` 失配 | 0 | 0 |
| `disp_sub` Q12.4 | 0 失配，MAE 0，max 0 LSB | **0 失配，MAE 0，max 0 LSB** |
| `disp_final` Q12.4 | 0 失配，MAE 0，max 0 LSB | **0 失配，MAE 0，max 0 LSB** |
| `valid_filled` 失配 | 0 | 0 |

旧帧末像素 `(r=479,c=639)` 缺陷已消除：新 core 会让最后一个像素完整走完四路径聚合与
WTA 后才结束帧。旧包装回归 `tb_sgm_new_4_img` 现在报告
`mismatching pixels: 0 / 307200`，MAE 0，max abs error 0（`RESULT: PASS (bit-exact)`）。

实图黄金统计（默认配置）：`disp_int` 范围 0..31，均值 18.4785；confidence 均值
11.0572；低置信度（<8）151,933 / 307,200 = 49.46%；`valid_raw` 155,267（50.54%）；
被填充像素 151,933（49.46%）；`valid_filled` 307,200（100%）；`disp_final` 均值
18.6962 px（2 轮 3×3 填充 150,572 个像素，1,361 个残留像素走行内回退）。小配置 32×12
有 255/384 个低置信度像素，覆盖阈值筛选与空洞填充；
`D = 64`、`D = 128` 小图也已位精确通过。默认阈值 8 偏保守，可依据噪声/质量需求通过
`CONF_THRESH` 调整。

### D = 128 实图 release 运行（原始灰度位图，Verilator）

同一对 640×480 原始灰度图也在 AXI4-Full 从接口上以 `MAX_MATCH_DEPTH_WIDTH = 7`
（`D = 128`）端到端运行。黄金向量由
`matlab -batch "cd('Verification_model'); run_golden_d128"` 生成到独立的
`img_d128_*` 文件，不影响默认 D=32 向量。

| 检查项 | 结果 |
|---|---|
| 64-bit 打包字失配 | **0 / 307,200** |
| `disp_int` / `confidence` / `valid_raw` / `valid_filled` 失配 | 0 / 0 / 0 / 0 |
| `disp_sub` / `disp_final` Q12.4 | MAE 0 LSB，max 0 LSB（位精确） |
| 帧周期（`START` 写 → 黄金比对完成） | 1,236,080 拍（4.0237 拍/像素） |
| AXI 协议/反压场景 | 222 checks，0 失败（AW stall 1,201,086；W stall 915,548；AR stall 1,234,131） |
| 黄金 `disp_int` | 范围 0..127，均值 24.3587，仅 12 个像素落在 d=127（0.00391%） |
| 黄金 `disp_final` | 均值 24.3710 px；1,377 个残留像素（0.4482%）走行内回退 |

完整 release 报告（含黄金统计、哈希、与 D=32 的对比）见
[`docs/RELEASE_REPORT_D128.md`](docs/RELEASE_REPORT_D128.md)；运行日志见
`Simulation/axi/logs/run_axi_d128.log`。

### AXI 协议与鲁棒性

`Simulation/axi/run_axi.sh all` 覆盖：

- AXI4-Lite CSR 复位默认值、读写、按字节 WSTRB、写 RO、未对齐/未映射错误、AW/W 任意
  顺序以及 B/R 反压；
- `START/BUSY/DONE/FRAME_COUNT` 语义，含专项测试：挂起最后一个读拍（`RREADY=0`），
  验证握手前 `DONE=0`、`BUSY=1`，握手后 `DONE=1`、`BUSY=0`、`FRAME_COUNT+1`，且期间
  再次 `START` 被拒绝；
- AXI4-Full 非法访问（方向错误、未映射、未对齐、非法 SIZE/BURST/LOCK、越窗、WSTRB
  错误、过早/过晚 WLAST）、W-before-AW、随机突发长度；
- 溢出（多写输入）、下溢（多读输出）、部分读预算、零预算读、写突发进行中
  `SOFT_RESET`、读突发进行中 `ABORT`；
- 两通道随机无损反压：实图运行中约 120 万次 AW stall、90 万次 W stall、123 万次
  AR stall，0 错误；
- Icarus 4-state 冒烟：复位后及 CSR/START/ABORT 期间顶层输出无 X/Z；
- 小配置与实图数据逐位比对。

### 数据通路与参数化

`Bench/datapath/run_all.sh` 共 37 项测试：小图/实图 census 比对、小图/实图默认配置、
3 档随机输入空泡/输出反压压力、abort 后重启、帧中改 CSR、全部后端开关组合
（无后端、关亚像素、关填充、线性回退、中值、阈值 0/20、`FILL_MAX_DIST=2`、线性+中值）、
中值/线性/距离限制的强反压压力、`D=64` 与 `D=128` 参数化、旧包装回归以及 lint/
Icarus 编译检查。37 项全部 PASS，0 像素失配。

实测吞吐（平衡树 core 与流水化后端更新后，行为级数据通路 `USE_FPGA_BACKEND=0`）：
实图 `start → last_out` = 1,850,246 拍（6.0229 拍/像素），稳态 5.9750 拍/像素；
小图稳态 5.0104 拍/像素，整体（含启动/排空）6.9323 拍/像素。PG2L50H 部署数据通路
（FPGA census + FPGA 后端 + 优化 core）实图实测为 1,853,408 拍（6.0332 拍/像素）。
在时序收敛的 62.5 MHz `sgm_clk` 下，640×480、D=32 为 **29.65 ms / 33.72 fps**，
详见 [`docs/PERFORMANCE_30FPS.md`](docs/PERFORMANCE_30FPS.md)。

### 旧回归

| 测试 | 结果 |
|---|---|
| `tb_sgm_new_4_algo`（32×12，D=32） | 0 / 384 失配，PASS |
| `tb_sgm_new_4_img`（640×480，D=32） | **0 / 307,200** 失配，位精确 PASS |
| `tb_sgm_new_4`（640×480 控制/状态机） | 12 PASS / 0 FAIL，ALL TESTS PASSED |
| `tb_sgm_data_engine_func` | PASS（每路 4 次突发，长度/步长正确） |
| `tb_rgb2gray` | PASS（FAIL=0） |

### 运行回归

Verilator/Icarus 流程在 WSL Ubuntu 运行（仓库路径可含空格，脚本会复制到临时目录构建）：

```bash
# AXI4-Full/Lite + 真实数据通路 + 实图 + Icarus 冒烟（约 25 s）
bash "Simulation/axi/run_axi.sh" all

# D=128 实图原始位图 release 回归
bash "Simulation/axi/run_axi.sh" img128
# 或者运行完整 release 套件：all + img128
bash "Simulation/axi/run_axi.sh" release

# 数据通路/census/配置/包装套件（37 项测试）
bash "Bench/datapath/run_all.sh"

# 旧 Verilator 实图回归（D=32，640×480，约 25 s）
bash "Simulation/run_verilator.sh"

# 旧 Icarus 小图/实图回归
bash "Simulation/run_iverilog.sh" 5 640 480
```

重新生成 MATLAB 黄金数据（Windows，在仓库根目录执行）：

```powershell
matlab -batch "cd('Verification_model'); run_golden_all"
# D=128 实图黄金数据（写入 img_d128_*）：
matlab -batch "cd('Verification_model'); run_golden_d128"
```

将重新生成 `small_pix.hex`、`small_exp_*.hex`、`img_pix.hex`、`img_exp_*.hex`、
旧 `img_l/r_census.hex` / `img_exp_disp.hex` 以及统计/自检报告；大体积生成文件被
git 忽略。

通用打包/分阶段比对脚本：

```bash
python Simulation/compare_result.py --got-output <out.hex> --ref-dir Verification_model --prefix img
```

### 环境要求

- Verilator 5.020（主验证）、Icarus Verilog 12.0（`-g2012`）、g++、GNU make；
- MATLAB R2023a 及 Image Processing Toolbox（可选；已有生成好的 hex 时可不装）；
- ModelSim/QuestaSim 的 `.do` 脚本已更新为 `.sv` 文件列表，但非必需；
- 不需要任何 FPGA 厂商工具。

---

## 实现说明与已知限制

- **SV core 重写** —— `sgm_core.sv` 用 SystemVerilog 重写（不是机械翻译）。时序优化版
  使用六状态流水线（`WAIT→READ→TR→LR→SUM→WTA`，6 拍/像素）、3 块独立双端口行缓冲 RAM
  （上一行/当前行乒乓）与 valid/ready 握手；每个存储的 Lr 向量携带自己的 `pmin`
  （D=32 时行缓冲字宽 231 bit），从而把 32 项最小值归约移出水平反馈环路，其余 32 项
  归约均为平衡树。最后一个像素完整走完四路径聚合。D=32 时三块行缓冲 RAM 总存储为
  `3 路径 × 2 bank × 640 × 231 bit = 887,040 bit`。
- **后端的行缓冲** —— `sgm_backend.sv` 中 pre/fill/median 缓冲目前用行为级数组描述，
  仿真与功能正确，但综合时可能推断为寄存器/分布式 RAM 而非块 RAM；量产实现建议改为
  `sdp_ram` 风格的块 RAM，并按目标频率对宽组合路径（popcount、线性填充除法、中值排序）
  加流水。未给出综合/Fmax 结论。
- **census 前级** —— `census_5x5_stream.sv` 每相机使用 5 行环形缓冲
  （5 行 × 640 × 8 bit × 2 相机 ≈ 51 kbit ≈ 3 × 18 Kb BRAM 加移位寄存器），
  增加约 2 行延迟；实图端到端延迟已包含在上面的拍数统计中。
- **AXI4-Full 是流式窗口从接口** —— INPUT/OUTPUT 窗口内地址偏移被忽略，不是随机访问
  存储器；DMA 必须按帧顺序流式写入 W×H 拍并读出 W×H 拍；单帧在途，读完最后一个输出拍
  后才算完成。
- **DONE 时序** —— `DONE` 在最后一个 W×H 输出拍于 AXI R 通道被接受时置位，而不是
  数据通路内部完成时；`BUSY` 覆盖整个区间，避免旧帧未读完时接受新帧。
- **旧 `VESA_AXI_v_3_0.sv`** —— 迁移保持原有行为；其在 `WIDTH = 640` 下的地址 FIFO
  写入条件问题（每行只产生 1 个地址字）是原有的，未修改；新 AXI 流程不使用该模块。
  旧数据引擎/RGB/census 回归保持通过。
- **`formal/`** —— SymbiYosys demo 是针对历史 Verilog-2001 共享行缓冲地址运算
  （`sgm_new_4.v`，已从工作树删除，git 历史保留）的形式化记录；新 `sgm_core.sv` 使用
  按路径独立的 RAM 与 `bank*IMG_WIDTH + col` 寻址。该 demo 仍作为原始地址越界 bug
  的记录保留。
- **历史报告** —— 旧 Verilog-2001 原型的测试结果（含单像素帧末失配、旧 D=128 重跑等）
  保留在 `test_img/disparity/` 作为参考；新 SystemVerilog 设计的 D=128 实图 release
  运行见 [`docs/RELEASE_REPORT_D128.md`](docs/RELEASE_REPORT_D128.md)；上面的当前结果
  均来自新的 SystemVerilog 设计。

---

## 许可证

本项目以 [MIT 许可证](LICENSE) 发布。

Copyright (c) 2026 iseealurt

MATLAB 与 ModelSim/QuestaSim 分别为其各自所有者的商业产品，本仓库仅将其作为开发工具使用，不随仓库分发。
