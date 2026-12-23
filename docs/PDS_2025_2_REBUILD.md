# 2026-12-21 PDS 2025.2-ads 重新构建记录

本轮只迁移实现工具并重新构建，**没有修改 RTL、IP 或功能约束**。部署 RTL 仍为
2026-12-17 的 D=64 版本（`MAX_MATCH_DEPTH_WIDTH=6`、640×480、100 MHz AXI-Lite /
62.5 MHz SGM），原有 Verilator/MATLAB 功能与吞吐结论继续适用；本次没有重新跑仿真，
也没有烧录硬件。

## 1. 构建环境与结果

| 项目 | 结果 |
|---|---|
| 工具 | Pango Design Suite **2025.2-ads**，build **211867** |
| 安装路径 | `D:\pango\PDS_2025.2-ads\bin\pds_shell.exe` |
| 干净工作副本 | `C:\pds_sgm_d64_2025b` |
| 器件 / 顶层 | PG2L50H-FBG484，速度等级 -5，顶层 `sgm_axil_top` |
| 流程 | `compile → synthesize -ads → dev_map -packing_io → pnr → report_timing → gen_bit_stream → gen_netlist → report_power` |
| 结果 | 全流程成功，`Design Summary : All Constraints Met.`，无 `VIOLATED` |
| 总耗时 | compile 到 report_power 实际 7 分 34 秒 |
| 功耗估算 | 片上总功耗 **0.731 W**（静态 0.176 W，外部 0 W），结温 32.935 °C；来自 PDS 默认活动率，不是实测 |

### 时序（最终锁定引脚后的构建）

| 时钟 | 约束频率 | 估计 Fmax | Slow setup WNS | Slow hold WHS | Fast setup WNS | Fast hold WHS | Failing endpoints |
|---|---:|---:|---:|---:|---:|---:|---:|
| `aclk` | 100.0000 MHz | **107.5038 MHz** | **+0.698 ns** | **+0.214 ns** | +3.613 ns | +0.044 ns | 0 |
| `sgm_clk` | 62.5000 MHz | **65.4236 MHz** | **+0.715 ns** | **+0.207 ns** | +7.959 ns | +0.044 ns | 0 |

Recovery/removal/pulse-width 也全部 0 failing endpoints：slow recovery WNS
`aclk +5.407 ns`、`sgm_clk +9.120 ns`；slow removal WHS `+0.883 ns` / `+0.311 ns`；
minimum pulse width WPW `aclk 4.040 ns`、`sgm_clk 7.040 ns`。完整报告在
[`pango/eda/prj_tasks/pnr_1/report_timing/sgm_axil_top.rtr`](../pango/eda/prj_tasks/pnr_1/report_timing/sgm_axil_top.rtr)。

### 资源（PnR route_optimize 后的 PDS 报表）

| 资源 | 使用 / 可用 | 利用率 |
|---|---:|---:|
| LUT（CLMA 16,942 + CLMS 6,140） | **23,082 / 35,800** | **64.47%** |
| FF（CLMA 8,048 + CLMS 2,912） | **10,960 / 71,600** | **15.31%** |
| DRM 块（DRM36K 54 + DRM18K 37，折合 72.5 个 DRM36K） | **72.5 / 85** | **85.29%**（PDS grid 显示 73/85 = 86%） |
| Distributed RAM | 29 / 9,500 | 0.31% |
| APM | 2 / 120 | 1.67% |
| IO | 92 / 250 | 36.8% |

与 2022.2 的 D=64 结果相比（该轮 LUT 22,828、FF 11,082、DRM 72.5/85）：
LUT +254、FF −122，DRM 折合块数不变；两个时钟的 slow-corner WNS 均提高
（`aclk +0.399 → +0.698 ns`，`sgm_clk +0.545 → +0.715 ns`）。新版本时序引擎的
endpoint 计数与旧版不同，不能直接按 endpoint 数量对比。

## 2. PDS 2025.2 迁移要点：必须显式给出 I/O 约束

旧工程只有时序 FDC（[`sgm_axil_62m5.fdc`](../pango/constraint/sgm_axil_62m5.fdc)），
没有任何物理引脚约束，依赖旧版 PDS 在 PnR 时自动为端口选脚。用旧脚本和旧 FDC
在 2025.2 上跑第一遍时，compile、synthesize、`dev_map -packing_io`、PnR、
`report_timing` 都成功（该中间结果也是 `All Constraints Met`），但
`gen_bit_stream` 失败并报 **89 个 `ConstraintEditor-0099: Port ... unspecified I/O
constraint`**。2022.2 把同类信息当作 `W: ConstraintEditor-4019` 警告，2025.2 改为
位流生成前的硬错误；`gen_bit_stream -force_to_run` 不能绕过。

由于仓库和文档中从未提供目标板的原理图/引脚表，本次采用**冻结旧版自动布局结果**
的迁移办法，不臆测新的板级引脚：

- 从 2022.2 最终 PnR 报告 `C:\pds_sgm_d64\place_route\sgm_axil_top.prr` 的
  `IO Port Info` 表读取全部 **92 个端口**的自动选脚（位置、BANK、3.3 V、
  LVCMOS33、输出驱动 8/SLOW/OFF）；
- 写成显式约束 [`pango/constraint/sgm_axil_62m5_pins.fdc`](../pango/constraint/sgm_axil_62m5_pins.fdc)，
  并附机器可读映射 [`pango/constraint/sgm_axil_62m5_pins.csv`](../pango/constraint/sgm_axil_62m5_pins.csv)；
- 其中 `aclk = T5`、`sgm_clk = Y4`（BANKR5），都是旧流程选中的专用时钟能力引脚；
- 新脚本同时 `add_constraint` 时序 FDC 和引脚 FDC，再完整重跑。最终 `.ror` 的
  `IO Port Info` 核对为 92/92 端口位置与旧映射一致（仅 `OPEN_DRAIN` 显示为 NA）。

**重要限制**：这份引脚文件是**工具自动选脚结果的固化**，不是经开发板原理图确认的
引脚分配，也没有做电气/板级验证。它最多保证与旧版自动选脚位流引脚位置兼容；在把
新位流烧到真实硬件前，必须用目标板/SoC 的正式引脚和电压约束替换它。此外 2025.2
在 `gen_bit_stream` 中提示
`Bitstream-2001: SCBV has not been set. Please set SCBV value based on PCB board`，
因为本工程没有板级配置电压信息，此提示未消除。位流仅作为实现流程产物，不代表可
直接上板。

## 3. 产物与校验

- 配置比特流：[`pango/eda/prj_tasks/pnr_1/generate_bitstream/sgm_axil_top.sbit`](../pango/eda/prj_tasks/pnr_1/generate_bitstream/sgm_axil_top.sbit)，
  2,113,704 bytes，SHA-256
  `6EBD665CF5F3659CDB9DC33DE193FE1AB5DE58EB703322476F591CACD99ECA7E`；
- 掩码：[`.../sgm_axil_top.smsk`](../pango/eda/prj_tasks/pnr_1/generate_bitstream/sgm_axil_top.smsk)，
  SHA-256 `C6DFBBD79C96EC8413316978BB2D4D708BFCF49C0D9A324F6CEBF720A30EC29D`；
- post-fit 网表/SDF：
  [`pango/eda/prj_tasks/pnr_1/generate_netlist/`](../pango/eda/prj_tasks/pnr_1/generate_netlist/)；
- 重构后的工程树整体镜像到 [`pango/eda/`](../pango/eda/)：含 2025.2 的
  `flow_d64_2025.pds`、`impl.tcl`、`run.log`、`flow.log`、`prj_tasks/`（compile、
  synthesize、device_map、place_route、report_timing、generate_bitstream、
  generate_netlist、report_power）。旧版平铺目录快照保留在 git 历史中。
- 批量脚本更新为 [`pango/scripts/flow_d64_30fps.tcl`](../pango/scripts/flow_d64_30fps.tcl)，
  已加入第二个 `add_constraint`。

已知无害告警：约束检查为 **0 error / 0 critical warning / 134 warning**（42 个
`ConstraintEditor-4040` 共享引脚提示、92 个 `ConstraintEditor-4042` 缺少可选
`BUS_KEEPER` 属性提示）；流程日志无 `E:` 错误、无失败 action。PDS 2025.2 将输出
目录改为 `prj_tasks/<task>/<action>/...` 结构，和 2022.2 的顶层平铺目录不同。

## 4. 复现命令（PowerShell）

```powershell
# 干净工作副本：把 pango/rtl、pango/ip、pango/constraint 复制到 C:\pds_sgm_d64_2025b
# 并把 pango/scripts/flow_d64_30fps.tcl 复制为该目录下的 flow_d64_2025.tcl
Set-Location C:\pds_sgm_d64_2025b
& 'D:\pango\PDS_2025.2-ads\bin\pds_shell.exe' -file 'C:\pds_sgm_d64_2025b\flow_d64_2025.tcl'
```

脚本中的源文件路径为 `C:/pds_sgm_d64_2025b/...`，因此换目录运行前需同步替换路径。
核对入口：`pango/eda/run.log` / `pango/eda/flow.log` 中搜索
`Design Summary : All Constraints Met.`、`Action from compile to report_power`；
时序报告看 `pango/eda/prj_tasks/pnr_1/report_timing/sgm_axil_top.rtr`。
