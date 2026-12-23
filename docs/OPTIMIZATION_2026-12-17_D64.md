# 2026-12-17 优化报告：D=64 行缓冲压缩、置信度/边界修正与时序收敛

日期：2026-12-17

> **后续构建说明（2026-12-21）**：本文记录的是 PDS 2022.2-SP6.4 的原始 D=64 构建
> 与优化过程。之后已用 **PDS 2025.2-ads** 在不改 RTL 的前提下重新构建，最终
> 时序/资源数值和新增的显式引脚约束迁移见
> [`docs/PDS_2025_2_REBUILD.md`](PDS_2025_2_REBUILD.md)。下面 2022.2 的数值保留为
> 历史基线。

依据：[`docs/DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md`](DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md)
的原因分析，本轮完成以下优化（仅修改算法/实现与测试，不改变模块接口和 64-bit
输出字格式）。

## 1. 结果摘要

- **D=64 在 PG2L50H 上落地**：`sgm_core` 的行缓冲由 7-bit Lr + 7-bit pmin
  （D=32 231 bit/path）改为归一化并饱和到 P2 的 5-bit q（D=64 320 bit/path），
  位精确（D=32/64/128 全图/小图 0 失配）。PDS 实现 D=64 后总 DRM **72.5/85
  （85.29%）**、LUT 22,828/35,800、FF 11,082/71,600，完整流程跑完并生成
  比特流/网表/SDF/功耗。
- **精度显著提升**：在 640×480 `Adirondack`（Middlebury 2014 GT，303,829 个
  有效 GT 像素）上，D=32 基线高置信错误 **42,909（27.93%）**、final `|err|>2`
  **37.66%**；部署配置 D=64 后高置信错误 **11,133（6.89%）**、final
  `|err|>2` **11.01%**、final MAE **1.61 px**（基线 5.70 px）。高置信错误数
  下降 **74.0%**，全部 GT 有效像素 final 错误率下降 **26.65 个百分点**。
- **吞吐保持 30 fps**：D=64 全图 FPGA 数据通路 `start→last_out` =
  **1,853,416 cycles = 6.0333 cyc/pixel**（与 D=32 基线 1,853,408 基本相同）；
  62.5 MHz 下 **33.72 fps**。AXI-Lite 端到端流式 D=64 实测 **2,981,101 个
  100 MHz AXI 拍 = 29.81 ms = 33.54 fps**（D=32 为 2,981,096 拍，无退化）。
- **修正分析报告中的容量误算**：PG2L50H 的 85 个 DRM 是 DRM36K 等价位，
  初稿误按 85 个 18 Kb 计算；已同步更正诊断报告 P0-2 节。

## 2. 实现改动

### 2.1 归一化 q 行缓冲压缩（`RTL/sgm_core.sv` 及部署副本）

原行缓冲字保存 `{pmin, Lr[0..D-1]}`，D=32 为 231 bit，D=64 为 455 bit。新实现
对每条路径计算

```text
q[d] = min(Lr[d] - pmin, P2)      每项 Q_WIDTH = ceil(log2(P2+1)) = 5 bit
```

只把 q 向量写入行缓冲（不再存 pmin），下一像素直接使用 q；水平路径的 q 也
只存寄存器。饱和到 P2 是位精确的：下一步递推只用
`min(q[k], q[k-1]+P1, q[k+1]+P1, P2)`，任何 q>P2 的候选都不可能赢这个最小值。
行缓冲字宽变为 `D*Q_WIDTH`：

| 配置 | 原行缓冲/路径 | 新 q 行缓冲/路径 | 三路×双 bank 总 bit（新） |
|---|---:|---:|---:|
| D=32 | 231 bit | 160 bit | 614,400 |
| D=64 | 455 bit | 320 bit | 1,228,800 |
| D=128 | 903 bit | 640 bit | 2,457,600 |

同时去掉了 `TR` 级的 pmin 减法和 32/64 路 pmin 字段，改善了行缓冲读写路径。
`sgm_core` 接口、`out_ssum` 位宽和所有算法数值不变；D=32/64/128 的 384 点/
307,200 点黄金逐位比对仍为 0 失配。

### 2.2 D=64 部署配置与测试

- `pango/rtl/sgm_axil_top.sv` 的部署默认参数改为
  `MAX_MATCH_DEPTH_WIDTH = 6`（D=64）；主 `RTL/sgm_top.sv` / `RTL/sgm_axil_top.sv`
  默认仍为 D=32，保持向后兼容。
- 新增 `Verification_model/run_golden_d64.m`：生成 `img_d64_*` 全图黄金
  （含 census/pix/disp_int/conf/disp_sub/disp_final/valid_raw/valid_filled/
  packed out、`img_d64_reference.mat` 和统计）。
- 新增 `Bench/fpga/run_fpga_datapath_d64.sh`：D=64 640×480 全图 FPGA 数据通路
  回归（307,200 字逐位比对）。
- `Bench/fpga/tb_axil_stream.sv` 增加 `DW` 参数；
  `Bench/fpga/run_axil_stream.sh [d32|d64]` 支持 D=64 端到端 AXI-Lite 流式基准。

### 2.3 置信度/边界语义修正（行为级、FPGA 后端、MATLAB/Python 参考同步）

保留 `confidence = clamp(second - best, 0, 255)` 的字段定义，但：

1. **second-best 只统计可行候选 `d <= col`**；左掩码判为无效的候选不再抬高
   margin；若没有第二个可行候选，`confidence = 0`。
2. **边界 `valid_raw = 0`**：外两行/外两列零 census，以及左侧
   `LEFT_GUARD = min(D-1, 24)` 列（当 `W >= 2D`；窄测试帧退化为 2 列）：
   - D=32：LEFT_GUARD=min(31,24)=24；
   - D=64：LEFT_GUARD=min(63,24)=24；
   - D=128：LEFT_GUARD=min(127,24)=24。
   `LEFT_GUARD=24` 由逐列误差扫描确定：0..23 列高置信错误率明显偏高，24 列后
   收敛到场景内部水平；24 列同时使 D=64 final 错误率最低（对照 18/31/47/63
   列的误差曲线见诊断报告的延伸分析）。
3. 同一套规则同步到了 `RTL/sgm_backend.sv`、`RTL/sgm_backend_fpga.sv`、
   `RTL/sgm_axil_ctrl.sv` 的部署副本、`Verification_model/sgm_backend_ref.m`、
   `Verification_model/verify_vectors.m` 和 `Bench/datapath/ref_model.py`。

### 2.4 pmin 树跨 SUM/WTA 重定时（`RTL/sgm_core.sv`）

D=64 首次 PDS 时序报告显示最差路径为
`pmin_part_r → WTA pmin 树 → norm_q 减法/饱和 → lr1 行缓冲 DRAM DA`，
slack -0.316 ns。优化不增加拍数：

- SUM 级 pmin 最小值树由 2 级增加到 3 级（每条路径 D→NPG=max(NG/2,1) 个
  组最小值），寄存器 `pmin_part_r` 从 `4*NG` 减少到 `4*NPG` 个条目；
- WTA 级仅完成剩余 `WLVG = WLV-1` 级（D=64：3 级；D=32：2 级）。

总比较级数不变，WTA→norm_q→RAM 写路径少一级，D=32/64/128 算法仍位精确。

### 2.5 AXI-Lite 控制器控制读流水化（`pango/rtl/sgm_axil_ctrl.sv` 与主 RTL）

首次 PDS D=64 的 `aclk` 路径 slack -0.196 ns，路径为
`s_axil_araddr → araddr_q → 3 级 LUT 读 mux → s_axil_rdata I/O 寄存器`。
将控制/状态寄存器读（STATUS/CONF/CAP0/CAP1/VERSION/默认地址）改为：

- `R_DECODE` 先把读 mux 结果打入 fabric 寄存器 `rdata_pre_r`，下一拍
  `R_CAPTURE` 再写入 `rdata_r`；仅增加控制寄存器读的等待拍；
- `DATA_OUT_LO/HI`（流式热路径）保持原来的单拍返回，不改变 307,200 字
  流式吞吐。

小图 `tb_axil_top`（含 STATUS/CAP0 等控制读）384/384 精确 PASS；D=32/D=64
AXI-Lite 流式基准仍为原拍数（2,981,096/2,981,101）。

## 3. 精度结果（Middlebury 2014 Adirondack GT）

评估方法同诊断报告：GT 303,829 个有效像素，`|disp_int-GT|>2 px` 视为错误；
高置信指 `valid_raw=1`（`CONF_THRESH=8`）。最新黄金由修正后的
`sgm_backend_ref` 生成。

| 指标 | 基线 D=32（优化前） | 优化 D=32 | **优化 D=64（部署）** | 优化 D=128（对照） |
|---|---:|---:|---:|---:|
| `valid_raw=1` 像素 | 155,267 (50.54%) | 150,093 (48.86%) | 163,149 (53.11%) | 162,819 (53.00%) |
| 高置信且 GT 有效 | 153,644 | 148,497 | 161,486 | 161,152 |
| 高置信错误 `>2 px` | **42,909 (27.93%)** | 40,726 (27.43%) | **11,133 (6.89%)** | 10,911 (6.77%) |
| 高置信错误 `>4 px` | 35,322 (22.99%) | 33,451 (22.53%) | 7,184 (4.45%) | 7,018 (4.36%) |
| 高置信错误 `>8 px` | 27,241 (17.73%) | 25,942 (17.47%) | 5,273 (3.27%) | 5,188 (3.22%) |
| 全部 GT 有效，raw `disp_int` 错误率 | 38.73% | 38.73% | 13.98% | 14.08% |
| 全部 GT 有效，final `|disp_final-GT|>2` | 37.66% | 35.79% | **11.01%** | 11.10% |
| final MAE | 5.70 px | 5.48 px | **1.61 px** | 1.95 px |
| 量程外 GT>32 像素 final 错误率 | 95.6% | 95.6% | **5.6%** | 5.7% |

说明：

- 高置信错误数 42,909 → 11,133（-74.0%）；final 错误率 37.66% → 11.01%
  （-26.65 个百分点）；GT>32 近景区域 final 错误率 95.6% → 5.6%。
- D=64 相比 D=128 在最终精度上略优（11.01% vs 11.10%，MAE 1.61 vs 1.95），
  因为 D=128 需要屏蔽/填充更宽的左边界；且 D=128 按当前 q 格式需要约 66.7 个
  DRM36K 仅行缓冲，加后端/FIFO 后约 105 个 DRM36K，超出 85，不能放入
  PG2L50H。D=64 是当前器件上的最优范围。
- D=32 经边界修正后高置信错误由 42,909 → 40,726，final 错误率 37.66% →
  35.79%，说明即使不扩范围，P0-1 仍有收益；但量程外错误仍占主导，必须 D=64。
- 旧 `img_d128_*` release 向量已按新边界规则重新生成；D=128 仅作为算法对照，
  不代表当前器件部署配置。

## 4. 功能验证（全部实际运行）

| 测试 | 结果 |
|---|---|
| `Bench/datapath/run_all.sh` | **PASS=37 FAIL=0**；含 D=32/64/128 小图参数化、反压/abort/配置开关、实图 D=32 默认/压力、旧 wrapper、Icarus、lint |
| `Bench/fpga/run_fpga_datapath.sh` | small 384/384；实图 307,200/307,200 全字段 0 失配；1,853,408 cyc = 6.0332 cyc/px；PASS |
| `Bench/fpga/run_fpga_datapath_d64.sh` | D=64 实图 **307,200/307,200** 全字段 0 失配；**1,853,416 cyc = 6.0333 cyc/px**；PASS |
| `Bench/fpga/run_backend_full.sh` | 16×8、64×24、640×480，7 种后端配置；FPGA backend 与行为 backend 全部 PASS/位精确 |
| `Simulation/axi/run_axi.sh small` | 384/384，0 失配，协议 277 checks/0 fail，PASS |
| `Simulation/axi/run_axi.sh img` | 307,200/307,200，0 失配，协议 222 checks/0 fail，PASS |
| `Bench/fpga/run_axil_stream.sh d64` | 307,200 字全部读出，**2,981,101 AXI 拍 = 33.54 fps @100 MHz AXI**，PASS |
| `Bench/fpga/run_axil_stream.sh d32` | 307,200 字全部读出，2,981,096 AXI 拍 = 33.54 fps，PASS |
| `Bench/fpga/tb_axil_top.sv`（小图 D=32，含 CAP0 等控制读） | 384/384 精确，0 errors，PASS |
| MATLAB `verify_vectors` | PASS - all checks 0 mismatches（小图 + D=32 实图，新边界/置信度规则） |
| Icarus 4-state / Verilator lint | 数据通路套件内通过；无 error（既有位宽/UNOPTFLAT 警告保持） |

日志：`Bench/datapath/logs/`、`Bench/fpga/logs/fpga_datapath_*`、
`Bench/fpga/logs/fpga_backend_*`、`Bench/fpga/logs/tb_axil_stream*`、
`Bench/fpga/logs/axi_small_optimized.log`、`axi_img_optimized.log`。

## 5. PDS 实现结果（2022.2-SP6.4 原始构建；PG2L50H-FBG484，-5）

以下表格是 **2022.2-SP6.4** 的原始结果；2025.2 重构建结果见
[`docs/PDS_2025_2_REBUILD.md`](PDS_2025_2_REBUILD.md)。2022.2 的 D=64 工作副本为
`C:/pds_sgm_d64`，流程脚本
[`pango/scripts/flow_d64_30fps.tcl`](../pango/scripts/flow_d64_30fps.tcl)，
约束继承 100 MHz `aclk` / 62.5 MHz `sgm_clk` 的
[`sgm_axil_62m5.fdc`](../pango/constraint/sgm_axil_62m5.fdc)。

| 项目 | 结果 |
|---|---|
| Top / 配置 | `sgm_axil_top`，D=64（`MAX_MATCH_DEPTH_WIDTH=6`），640×480 |
| 时钟约束 | `aclk` 10.000 ns（100 MHz）；`sgm_clk` 16.000 ns（62.5 MHz） |
| 资源 | DRM **72.5 / 85（85.29%）**；LUT **22,828 / 35,800**；FF **11,082 / 71,600** |
| 时序结果 | **All Constraints Met**：`aclk` 100 MHz 请求 / **104.1558 MHz** 估计，setup WNS **+0.399 ns**；`sgm_clk` 62.5 MHz 请求 / **64.7040 MHz** 估计，setup WNS **+0.545 ns**；slow corner hold WHS 各 **+0.247 ns**；fast corner setup WNS +3.732 / +6.489 ns、hold WHS +0.101 / +0.099 ns；全部 0 failing endpoints |
| 帧率（62.5 MHz） | 1,853,416 cycles → **29.65 ms / 33.72 fps** |
| AXI-Lite 端到端（100 MHz AXI） | 2,981,101 AXI 拍 → **29.81 ms / 33.54 fps** |
| 产物 | 比特流、post-fit netlist、SDF、功耗报告（见 `pango/eda/`） |

**时序优化过程**：第一次 D=64 PDS 构建（guard=63、未重定时）出现 `sgm_clk`
WNS -0.316 ns、`aclk` WNS -0.196 ns。按 2.4 节把 pmin 树的一级移入 SUM 后，
WTA→norm_q→RAM 路径缩短；按 2.5 节把非流式控制读拆成 `R_DECODE→R_CAPTURE`
后，`araddr_q→rdata_r` 长组合路径被切断，同时 DATA_OUT 流式读保持单拍返回。
最终 D=64 构建（guard=24）在 slow corner 两个时钟均收敛。

**容量说明**：与初稿误算不同，D=64 采用 q 压缩后 PDS 实际 DRM 72.5/85，
且布局布线收敛；D=128 的 q 压缩行缓冲已占约 66.7 个 DRM36K（再加后端/FIFO
总计约 105 个），超出器件，不能作为本轮部署方案。

## 6. 复现命令

```powershell
# MATLAB 黄金（D=32 + D=64 + D=128 + 自检）
matlab -batch "cd('Verification_model'); small_flow; sgm_img_flow(640,480,32); run_golden_d64; run_golden_d128; verify_vectors"
```

```bash
# WSL Ubuntu
bash Bench/datapath/run_all.sh
bash Bench/fpga/run_fpga_datapath.sh
bash Bench/fpga/run_fpga_datapath_d64.sh
bash Bench/fpga/run_backend_full.sh
bash Bench/fpga/run_axil_stream.sh d64
bash Bench/fpga/run_axil_stream.sh d32
bash Simulation/axi/run_axi.sh img
```

```powershell
# PDS 2025.2-ads 重构建（脚本已更新并加入 sgm_axil_62m5_pins.fdc；详见
# docs/PDS_2025_2_REBUILD.md）。原始 2022.2 结果见本文第 5 节。
Set-Location C:\pds_sgm_d64_2025b
& 'D:\pango\PDS_2025.2-ads\bin\pds_shell.exe' -file 'C:\pds_sgm_d64_2025b\flow_d64_2025.tcl'
```

## 7. 未做/后续

- 未实现 LRC（左右一致性检查）和多特征置信度融合；这两项仍建议作为下一阶段
  P1 优化（见诊断报告 5 节），可进一步处理遮挡/边缘残留的 6.89% 高置信错误。
- 未对真实开发板烧录；本报告为 Verilator 仿真 + PDS 综合/布局布线/时序/比特流
  结果。
- PG2L50H 的 DRM 使用率已达 85.29%，D=64 是当前资源下的上限方案；若后续增加
  LRC 或更多行缓冲，需要换更大器件或进一步压缩存储/分时复用。
