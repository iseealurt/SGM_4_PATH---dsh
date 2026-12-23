# PG2L200H / 盘古200K MINI 迁移记录

日期：2026-12-21（工作机本地时间）  
工程目录：`Pango_version_project/sgm_4_path_dsh`  
状态：**整机平台 `soc_top` v0.13（P1 缺陷修复后）：双摄 SCCB/DVP/DMA、原始帧 4 槽/PSEUDO 3 槽所有权+引用计数、帧对窗口/毫秒时间戳/计算定序器、rect/pseudo 基址可选、显示槽跟随、LUT 参数加载（头校验/CRC32/lut_valid，预装恒等 LUT 源）、ABORT 清候选/排空在途、STATUS/SGM-ready/busy 语义、UART 命令壳/STATS 均已接入，8-master 互连；v0.4–v0.12 经 9 个 iverilog 单元测试并修复 6 个真实 RTL 缺陷（§2.13–§2.21，§7.5–§7.12）；v0.13 按 SIM_PLAN v2.1 完成 **P1 阶段 cocotb 单元仿真**（9 目录/71 testcase/1054 CHECK 全 PASS）并修复 4 个新发现真实 RTL 缺陷（§2.22、§7.13）。v0.13 compile→bitstream exit 0（21m30s）：综合 LUT 40,720 / FF 43,269 / DRM 111.5；PnR CLMA 10,825、FF 43,376、LUT 47,243（30%）、IO 117/400；Setup/Hold/Recovery/Removal/MPW 全过，**唯一残留违例仍为 GTP_OSERDES OCLKDIV/SERCLK skew 检查（slow −0.274 / fast −0.198 ns，8 endpoints）** → 报告 `Some Constraints Violated`。仍缺（记录在案）：P2（DDR3 IP）/P3（Verilator 链路）/P4（整机冒烟）及 P0 遗留（PDS 仿真库、Verilator sv 平台、S-1 探针）；真实 QSPI flash 读口（预装/仿真 LUT 源替代，硬件访问方式待确认）、ABORT 强制中止在途（现为排空丢弃）、上板验证。**

## 1. 本轮确认的设计口径

以下为用户在迁移过程中明确的选择，优先级高于原功能规格中的旧基线。

| 项目 | 已确认口径 |
|---|---|
| 目标器件 | PG2L200H-6-FBB676（盘古200K MINI；PDS 选 `Logos2 / PG2L200H / -6 / FBB676`） |
| SGM 基线 | **直接采用四路径、D=64 的原版**，即 `MAX_MATCH_DEPTH_WIDTH=6`；不再新做 D=32 两路径及 `sgm_2path_ref` 黄金模型 |
| DDR3 用户接口 | **必须用 Standard AXI4**，不能把旧例程的 Simplified AXI 当作最终接口 |
| DDR3 IP 参数 | Logos2 HMIC_S **v1.16a**；Controller + PHY；DDR3 x32；125 MHz 输入；目标/实际 1000 Mbps；2×MT41K256M16XX 等效 4 Gbit 颗粒、总 1 GiB；用户数据 256 bit |
| 视频最终目标 | **1080p60**，FPGA 直接输出 4 对 TMDS（由 GTP_OSERDES 串行化）；旧例程 720p60 只作烟测 |
| 摄像头接线 | **J26**，沿用 MES50HP 40pin 中各信号的物理脚号，一一映射到 J26；先前 J10 选择已被后续更改取代 |
| 摄像头电平/约束 | **模组DOVDD=2.8 V、DVDD=1.5 V；旧MES FPGA Bank2=3.3 V。** 用户已确认按公开上板PG2L200H项目FZ实际FDC的电气取值：J26全部 `VCCIO=3.3 + LVCMOS33`，20个数据/同步输入开IO寄存器，RESET/SCL输出4mA FAST，SDA双向4mA FAST。只借用电气，不借用FZ引脚。活动约束 [camera_j26_pg2l200h.fdc](constraints/camera_j26_pg2l200h.fdc)，分析见 [模组接口分析](CAMERA_MODULE_INTERFACE.md) |
| 验证范围 | 只生成工程/构建产物/报告并检查日志；不操作 JTAG、串口或实物烧录 |

**注意：** 本轮只完成了平台构建与新版 DDR3 IP 生成；四路径 D=64 系统 RTL、校正/DMA/UART/Flash、双摄采集以及 1080p60 显示尚未集成到目标板工程。不得把下面的参考例程比特流称为最终 SoC。

**2026-12-22 续接进展：** 活动J26相机电气约束已按用户决定生成；既有四路径D=64 SGM部署RTL已复制到 [hw/sgm_d64](hw/sgm_d64) 并新建PG2L200H评估工程，PDS 2025.2综合已通过，结果见§2.5。这仍不是完整SoC集成。

## 2. 已完成并留证的构建

### 2.1 PDS 2025.2 重建 PG2L200H 参考例程（旧 IP 基线）

从 `Reference_project/PG2L200H/HDMI_IN_DDR3_HDMI_OUT` 只复制输入文件到独立工作副本，原参考目录未改。PDS 2025.2-ads build 211867 自动把工程备份升级并完成：

`compile → synthesize → dev_map → pnr → report_timing → gen_bit_stream`

证据与产物：

- 可重开的输入工程：[bringup_reference/4_12_HDMI_IN_DDR3_HDMI_OUT.pds](bringup_reference/4_12_HDMI_IN_DDR3_HDMI_OUT.pds)（源与 IP 输入同目录；这是 2025.2 升级后的工程文件）。
- 完整日志：[pds2025_full_build_pnr.log](reports/bringup_reference_720p/pds2025_full_build_pnr.log)，`Process "Generate Bitstream" done.`，compile 到 bitstream 总耗时约 6 分 25 秒。
- 比特流：[HDMI_IN_DDR3_OUT_top.sbit](reports/bringup_reference_720p/HDMI_IN_DDR3_OUT_top.sbit)，9,188,552 B，SHA-256 `48813814b7cac6d33dd08b234071efcd7b13b6d671132047ab0afb44dea41188`。
- 时序报告：[HDMI_IN_DDR3_OUT_top.rtr](reports/bringup_reference_720p/HDMI_IN_DDR3_OUT_top.rtr)。
- PDS 2025.2 综合资源：LUT 5508 / 159800（3.45%），寄存器 6334 / 319600（1.98%），DRM 9 / 415（2.17%），APM 0 / 740。资源对于后续四路径 D=64 很充裕，但这是参考例程数字，不是 D=64 SGM 实测资源。

**重要限制：**

1. 这只是旧参考例程，不是迁移后的 SoC：输入是单路 HDMI RX 并行 RGB，**不是** 双 OV5640；输出固定 1280×720@60、74.25/371.25 MHz PLL；DDR3 用 v1.10 **Simplified AXI**。
2. **时序未签核。** 报告 `Design Summary : Some Constraints Violated.`。同域内部路径基本满足，但 `cfg_pll CLKOUT0 → pixclk_in / pix_clk` 的复位释放跨域路径存在 setup/recovery 负裕量，例如 Slow setup cfg→pixclk_in WNS −5.567 ns、cfg→pix_clk WNS −3.473 ns，部分跨域 hold 也为负。旧例程 FDC 的时钟组命名与自动推断时钟不匹配，且没有 I/O delay。`gen_bit_stream` 成功不等于时序通过；后续顶层必须修正复位同步与约束。

### 2.2 用 IP Compiler GUI 生成 HMIC_S v1.16a（Standard AXI4）

用户提供的原始归档：`Pango_version_project/ipcore/ips2l_hmic_s_v1_16a.iar`  
SHA-256：`160863c2e10c5371e7f1a88de3b67416623ea83b98fbcbb6e5f7de105885f0e8`。

本机 PDS 2025.2 自带 IP 库最高只到旧版且没有标准 AXI 选项，因此使用用户提供的 v1.16a 模型解包到独立目录，再通过 **IP Compiler GUI（cua 自动操作）** 在全新的目录 `C:\pangu_ip_std_gui` 中新建/定制/生成，避免 PDS 在旧工程父目录中报 “Found existing IP instance in the parent directory”。

GUI 中设置并在 Summary 页逐项核对：

- Device：`Logos2-PG2L200H-FBB676--6`，IP 版本 `1.16a`；
- Memory Type：DDR3；Operating Mode：`Controller + PHY`；
- AXI：`Standard AXI Interface` 选中（输出 `define.vh` 仅有 `AXI_STANDARD_EN`，没有 `AXI_REDUCED_EN`）；
- Total Data Width：32；Input Clock：125.000 MHz；Desired/Actual Data Rate：1000.000/1000.0 Mbps；
- 颗粒：MT41K256M16XX，1.5 V，ROW 15 / COLUMN 10 / BANK 3，RZQ/6、RTnom RZQ/4；
- 地址映射 `ROW + BANK + COLUMN`；生成的 `AXI_ADDR_SHIFT=2`、`CTRL_ADDR_WIDTH=28`，所以 Standard AXI 地址宽 `AXI_ADDR_WIDTH=30`（字节地址，覆盖 1 GiB）；
- 从官方例程 FDC 载入硬件引脚分组：PLL Reference R5、Control/Address R5、DQ[0-7] R4/G1、DQ[8-15] R4/G0、DQ[16-23] R4/G2、DQ[24-31] R4/G3。

IP Compiler 输出：`Done: 0 error(s), 0 warning(s)`。归档原样保留；解包/工作文件未写回 Pango 安装目录。

生成物已复制到目标工程 [ipcore/ddr3_std](ipcore/ddr3_std)：

- [ddr3_std.idf](ipcore/ddr3_std/ddr3_std.idf)：v1.16a，`AXI_STANDARD_EN=true`、`AXI_REDUCED_EN=false`、`ACTUAL_RATE=1000.000` 等 384 个参数；
- [ddr3_std.v](ipcore/ddr3_std/ddr3_std.v)、`ddr3_std_ddrphy_top.v`、`define.vh` 与 `rtl/` 加密/网表源码；
- [generate.log](ipcore/ddr3_std/generate.log)：保存与生成全过程；
- [pnr/ddr3_std.pds](ipcore/ddr3_std/pnr/ddr3_std.pds)、生成物 `pnr/ddr_test.fdc` 与官方 `test_ddr` AXI BIST 示例。

**Standard AXI4 实际端口（生成 `ddr3_std.v` 的 active ifdef）：**

- AW：`axi_awaddr[29:0]`、`axi_awid[7:0]`、`axi_awlen[7:0]`、`axi_awsize[2:0]`、`axi_awburst[1:0]`（仅 INCR）、`axi_awvalid/awready`；
- W：`axi_wdata[255:0]`、`axi_wstrb[31:0]`、`axi_wlast`、`axi_wvalid/wready`；
- B：`axi_bid[7:0]`、`axi_bresp[1:0]`、`axi_bvalid`、`axi_bready`；
- AR：`axi_araddr[29:0]`、`axi_arid[7:0]`、`axi_arlen[7:0]`、`axi_arsize[2:0]`、`axi_arburst[1:0]`、`axi_arvalid/arready`；
- R：`axi_rdata[255:0]`、`axi_rid[7:0]`、`axi_rresp[1:0]`、`axi_rlast`、`axi_rvalid/rready`。
- 另有 `ref_clk`、`resetn`、`core_clk`、`ddr_init_done`、APB 从口、原生 DDR3 引脚及调试端口。`define.vh` 的 `include "./define.vh"` 是相对路径，后续 PDS 编译需保证 include 路径/工作目录可找到它。

**引脚核对：** 生成 IP 的 `pnr/ddr_test.fdc` 与参考工程板级 FDC 的 117 个 `PAP_IO_LOC` 逐端口比较，**0 差异**（包括全部 mem_* 数据/地址/控制/DQS/DM 以及 LED/HDMI 参考脚）；IDF 的 `PAD_*` 已是本板实际脚，而不是旧版 IDF 中的模板脚。后续顶层只应保留实际存在的端口约束。

**PDS 编译烟测：** 生成物自带官方 `test_ddr` 示例在目标目录已通过 PDS 2025.2 **compile**（0 error；日志 `ipcore/ddr3_std/pnr/compile_std_test.log`，日志中可见 `Define macro AXI_STANDARD_EN`）。这是语法/展开和 IP 文件可读的验证；不是标准 AXI 读写功能上板验证，也不证明吞吐/时序。

### 2.3 官方 test_ddr 示例的 FDC 修正

第一次对生成包自带 `test_ddr` 示例跑完整流程时，PDS 在约束检查阶段失败：生成的 `ddr_test.fdc` 把参考工程的全部 HDMI/视频输入输出 `define_attribute` 也复制进来了，而 `test_ddr` 顶层只有 DDR3、时钟、复位、UART、两个 LED 端口，导致 266 条 `ConstraintEditor-0046 Object 'p:...' can not be found`。失败原始日志已保留为 `ipcore/ddr3_std/pnr/pds2025_std_ip_example_first_attempt_failed_stale_fdc.log`，原始混合 FDC 保留为 `ddr_test_autogen_mixed.fdc`。这不是 HMIC_S RTL 或 Standard AXI 的语法错误。

已对仓库内副本 `pnr/ddr_test.fdc` 做示例专用整理：保留全部 `mem_*` 约束和自动时钟约束，移除示例不存在的视频端口约束，并补上参考板已知脚：

- `ref_clk_p/N3`、`ref_clk_n/N2`（HSTL15D_I，1.5 V，125 MHz 差分参考）；
- `free_clk/D18`（LVCMOS33，27 MHz）；
- `rst_board/C22`（USER_BUTTON0/KEY0，低有效，LVCMOS33 上拉）；
- `uart_rxd/B24`、`uart_txd/C24`（LVCMOS33）；
- `heart_beat_led/A20`、`ddr_init_done/C18` 沿用原约束，`err_flag_led/A17` 为补充的 LED4。

这些是**仅用于 BIST 示例烟测**的假定；用户逻辑的复位策略需另行设计，不能把该示例引脚视为 SoC 约束。

修正 FDC 后完整构建已通过 PDS 2025.2，且时序报告为 **All Constraints Met**。结果见 §2.4。

### 2.4 新版 Standard AXI4 IP 官方 BIST 示例完整构建通过

`test_ddr`（使用 HMIC_S v1.16a、active `AXI_STANDARD_EN`）在仓库内 `ipcore/ddr3_std/pnr` 由 PDS 2025.2-ads build 211867 从 compile 跑到 gen_bitstream，进程退出码 0：

- compile 23 s → synthesize 1m17s → dev_map 19 s → place 2m09s → route 2m25s → route_optimize 1m03s → report_timing 26 s → gen_bitstream 35 s；compile 到比特流总耗时约 **8 分 37 秒**。
- 综合资源：LUT **9126 / 159800（5.71%）**，寄存器 **14186 / 319600（4.44%）**，DRM 9 / 415（2.17%），APM 0 / 740。此为官方 BIST 示例数字，不是我们最终 SoC 或 D=64 SGM 数字。
- 完整日志：[ipcore/ddr3_std/pnr/pds2025_std_ip_full_build.log](ipcore/ddr3_std/pnr/pds2025_std_ip_full_build.log)，末尾 `Process "Generate Bitstream" done.`。
- 时序报告：[ipcore/ddr3_std/pnr/prj_tasks/pnr_1/report_timing/test_ddr.rtr](ipcore/ddr3_std/pnr/prj_tasks/pnr_1/report_timing/test_ddr.rtr)，`Design Summary : All Constraints Met.`；多角 setup/hold/recovery/removal 汇总无失败端点。示例慢角 DDR 用户域 setup WNS +1.160 ns（`ddrphy_sysclk→ddrphy_sysclk`）。
- 比特流：[test_ddr.sbit](ipcore/ddr3_std/pnr/prj_tasks/pnr_1/generate_bitstream/test_ddr.sbit)，9,188,552 B，SHA-256 `235c80702e2d1c78bc44e6eab2422dc4159026a51b4b3218efd59ae315d19ed0`。

证据保留说明：第二次尝试已完成 compile/synth/dev_map/place/route/route_optimize/report_timing，只差最后比特流时因示例的 `pll_lock`、`ddrphy_cpd_lock` 两个状态输出尚无管脚约束被 `ConstraintEditor-0099` 拒绝；该失败日志保留为 `pds2025_std_ip_example_second_attempt_no_bitstream.log`。随后将二者分别约束到空闲板载 LED（C19、E18，仅示例测试用）并重新完整构建，第三次0错误通过。**以上只是工具链、IP生成/综合/布局布线与静态时序证据；没有上板验证 DDR 初始化、BIST 数据正确性或长期稳定性。**

### 2.5 四路径 D=64 原版 SGM 的 PG2L200H 独立评估工程

用户确认不做D=32两路径新基线，直接用既有四路径D=64原版。已将 `pango/rtl` 的14个部署RTL/包文件及 `pango/ip` 的生成源码复制到 [hw/sgm_d64](hw/sgm_d64)（只读复制原文件，未修改算法逻辑），用新建脚本 [build_d64_eval.tcl](hw/sgm_d64/build/build_d64_eval.tcl) 在目标工程内新建PDS工程 `hw/sgm_d64/build/sgm_d64_pg2l200h_eval.pds`：

- Part：`Logos2 / PG2L200H / -6 / FBB676`；顶层仍是既有部署支线 `sgm_axil_top`（D=64由原RTL默认值，不在本步改算法）。
- PDS 2025.2 compile通过，随后 synthesize通过。综合日志 `hw/sgm_d64/build/synthesize.log` 报 `Design 'sgm_axil_top' has been successfully synthesized to architecture-specific objects.`
- **PG2L200H资源实测（该RTL、该顶层、综合映射口径）：LUT 22,294 / 159,800（13.95%）、寄存器 11,017 / 319,600（3.45%）、DRM 72.5 / 415（17.47%）、APM 2.00 / 740（0.27%）。** 与旧PGL50H占比相比余量明显更大，支持“资源够用”的判断；这不是完整SoC资源。
- 约束仅采用原 `sgm_axil_62m5.fdc`（aclk100MHz/sgm_clk62.5MHz及原顶层AXI IO延迟），没有沿用旧PGL50H的板级引脚文件。本工程是**核心资源/时序评估**，未接标准AXI DDR、摄像头、校正或HDMI，也没有可用于上板的板级约束，不能把它的比特流下载到盘古MINI。
- 随后同一评估工程完成 **Device Map → Place → Route → Route Optimize → Report Timing**：`Design 'sgm_axil_top' has been routed successfully.`，时序报告 [sgm_axil_top.rtr](hw/sgm_d64/build/prj_tasks/pnr_1/report_timing/sgm_axil_top.rtr) 多角汇总为 **`Design Summary : All Constraints Met.`**：
  - `aclk`请求100 MHz，估算Fmax **107.2731 MHz**，Setup慢角 WNS **+0.678 ns**、Hold慢角 WHS **+0.154 ns**、0失败端点；
  - `sgm_clk`请求62.5 MHz，估算Fmax **69.7107 MHz**，Setup慢角 WNS **+1.655 ns**、Hold慢角 WHS **+0.137 ns**、0失败端点；
  - 慢角recovery/removal和minimum pulse width汇总均0失败，fast角包含在`All Constraints Met`多角报告内。
  - 布局布线后利用率日志：FF 8331+2696=**11,027** /319,600，DRM grid 73/415（36K用54/415、18K用37/830），APM 2/740，I/O 92/400为工具自动选的占位。综合映射为LUT22,294/159,800（13.95%）、FF11,017/319,600、DRM72.5/415、APM2/740；阶段统计口径略有差异。
- 完整流程日志 [pds2025_pnr.log](hw/sgm_d64/build/pds2025_pnr.log) 中 compile→route约7分53秒，到report_timing完成；最终`gen_bit_stream`按预期失败：89个顶层I/O未指定板级位置（v1.16a Standard IP示例中已遇到PDS2025.2将未约束端口升级为`ConstraintEditor-0099`错误）。因此该评估工程**不生成可上板比特流**；它证明旧D64四路径RTL在PG2L200H上可综合、可布局布线，并在100/62.5 MHz目标下静态时序收敛。没有做功能仿真/上板，因为算法逻辑未改、已有冻结回归；也没有集成新的DDR/camera/HDMI顶层。

### 2.6 SoC UART基础模块（新RTL）

按规格§13的115200-8N1需求新增了可综合RTL，位于 [hw/soc/rtl](hw/soc/rtl)：

- `soc_uart_tx.sv`：参数化`CLK_HZ/BAUD`的8N1发送器，单字节start/busy/done；
- `soc_uart_rx.sv`：输入两级同步、起始沿检测、半位对齐后中位采样，输出data/valid/busy/framing_error；
- `soc_uart_echo_top.sv`：仅供编译/综合验证的回显探针顶层（收到一字节回发一字节；不是SoC最终顶层，也不代表完整ASCII命令解析）。
- `soc_uart_line_rx.sv`：在接收字节流上组装ASCII行；CR或LF终止并兼容CRLF，字母转大写，数据最多63字节+终止符（总计64），超长置`line_overflow`并丢弃，输出`line_valid/line_len[6:0]/line_data[511:0]`供后续命令解析。未做仿真/上板。

新探针工程 [hw/soc/build/uart_probe/soc_uart_probe.pds](hw/soc/build/uart_probe/soc_uart_probe.pds) 使用PG2L200H-6-FBB676、SystemVerilog模式：PDS 2025.2 compile通过（`Process "Compile" done.`/`SOC_UART_COMPILE_OK`），synthesize通过（`Design 'soc_uart_echo_top' has been successfully synthesized...`）。综合资源仅LUT 40/159800、寄存器54/319600、DRM 0，证明基础串口收发可被ADS综合；日志`compile.log`、`synthesize.log`同目录。尚未做仿真、上板或接入UART命令解析/统计寄存器。

行组装器另用 [hw/soc/build/line_probe/soc_uart_line_probe.pds](hw/soc/build/line_probe/soc_uart_line_probe.pds) 做探针，最终compile通过并输出`SOC_UART_LINE_COMPILE_OK`（日志`compile3.log`）；后续该工程`-run synthesize`也通过，`Design 'soc_uart_line_rx' has been successfully synthesized to architecture-specific objects.`，综合资源LUT **537/159800（0.34%）**、寄存器 **1041/319600（0.33%）**、DRM 0，证据`line_probe/synthesize.log`。实际踩到并修正了两点：① `buf`是Pango ADS保留字，变量改用`line_buf`；② PowerShell默认写UTF-8 BOM会让ADS报首行语法错误，源文件改用无BOM UTF-8。尚未编写命令分发/回复FIFO/统计与监控逻辑。

另新增 [hw/soc/rtl/soc_reset_sync.sv](hw/soc/rtl/soc_reset_sync.sv)：异步置位、两级同步释放的每时钟域复位器；已在 [hw/soc/build/rst_probe/soc_reset_sync_probe.pds](hw/soc/build/rst_probe/soc_reset_sync_probe.pds) 通过PDS compile（`SOC_RESET_SYNC_COMPILE_OK`，`compile.log`）和synthesize（`synthesize.log`）。综合资源LUT 0、寄存器2、DRM 0，符合两级同步器预期；尚未接入顶层或做时序/上板验证。

### 2.7 两个新 PLL 的生成（2025.2 / 盘古 PLL IP 1.8）

参考工程的 `ipcore/pll` 是旧版 PLL v1.3 IDF，PDS 2025.2 自带 Logos2 模型为 v1.8，
直接 `-re-custom` 会报 `Cannot find PLL (1.3)` / `IP model ID mismatched`。取一个 2025.2 生成的
v1.8 PLL IDF 模板，把 header 改为 `id=041001 / Logos2 / PG2L200H / FBB676 / -6`，设置
`CLKIN_FREQ`、`CLKOUT0/1_REQ_FREQ`，再执行：

```
ip_generate.exe -i <idf> -m D:\pango\PDS_2025.2-ads\ip\module_ip\ipm2l_flex_pll\ipm2l_flex_pll_eval\ipm2l_pll -re-custom -family Logos2 -device PG2L200H -pack FBB676 -speed -6
```

两次均 `EXIT=0`、`Done: 0 error(s), 0 warning(s)`（仅 IDF 模板里 SSC_FREQ 值有 2 条
IPC-4048 默认值警告）。生成器回填的实际频率（各 IDF 的 `CLKOUT*_FREQ` 字段）：

- [hw/soc/ip/soc_pll_sys](hw/soc/ip/soc_pll_sys)：输入 125 MHz → `clkout0=100.0000 MHz`、`clkout1=62.5000 MHz`
  （`STATIC_RATIOI=5, RATIOM=2, RATIO0=10, RATIO1=16`）。
- [hw/soc/ip/soc_pll_disp](hw/soc/ip/soc_pll_disp)：输入 27 MHz → `clkout0=148.5000 MHz`、`clkout1=742.5000 MHz`
  （`STATIC_RATIOI=1, RATIOM=2, RATIOF=13.75, RATIO0=5, RATIO1=1`）。

生成物 `PLL.v` 复制为 `soc_pll_sys.v` / `soc_pll_disp.v`，module 名同步改掉（避免两个实例同名）。
`hw/soc/ip_try/` 保留原始生成目录（含 `rev_1` 中间产物与 `generate.log`）。板上资源：
综合后 GPLL 使用 4/10（2 个新 PLL + DDR 内部 GPL）。**显示 PLL 目前无负载**，只是为
1080p60 显示阶段预留并已生成，不代表显示链路已实现。

### 2.8 第一版整机平台顶层 `soc_top`（无相机的最小静态整机）

新增 RTL：[hw/soc/rtl/soc_top.sv](hw/soc/rtl/soc_top.sv)、[soc_sgm_in_dma.sv](hw/soc/rtl/soc_sgm_in_dma.sv)、
[soc_sgm_bridge.sv](hw/soc/rtl/soc_sgm_bridge.sv)、[soc_ddr_fill_master.sv](hw/soc/rtl/soc_ddr_fill_master.sv)、
[soc_sgm_out_sink.sv](hw/soc/rtl/soc_sgm_out_sink.sv)、[soc_async_fifo.sv](hw/soc/rtl/soc_async_fifo.sv)；
约束 [hw/soc/constraints/soc_top_pg2l200h.fdc](hw/soc/constraints/soc_top_pg2l200h.fdc)；
新建工程脚本 [hw/soc/build/build_soc_top.tcl](hw/soc/build/build_soc_top.tcl)；
说明 [hw/soc/README.md](hw/soc/README.md)。工程在 [hw/soc/build/soc_top/soc_top.pds](hw/soc/build/soc_top/soc_top.pds)。

顶层的真实集成内容：

- HMIC_S v1.16a `ddr3_std`（原样，Standard AXI4，256-bit，30-bit，ID8）实例 `I_ips_ddr_top`，
  DDR 引脚/属性/内部 GPL 生成时钟约束沿用官方 BIST 已通过的 FDC；板级其他端口：
  `ref_clk_p/n`（N3/N2）、`free_clk`（D18，约束 27 MHz 37.037 ns）、`rst_board`（C22）、
  `uart_txd/rxd`（C24/B24，暂只把 TX 空闲置 1）、`led[3:0]`（A20/A17/C19/E18）。
- 新 PLL `u_pll_sys`（125→100/62.5）驱动 `sgm_axil_top`（D=64 原版，`MAX_MATCH_DEPTH_WIDTH=6`，
  拷贝未改）的 `aclk/sgm_clk`；`soc_aclk100`/`soc_sgm_clk` 用 `create_generated_clock`
  在 FDC 中显式约束（源 `ref_clk_p`，pin `u_pll_sys/u_gpll:CLKOUT0/1`，edges/edge_shift 取自
  PDS 综合日志推断值），并把 `ddrphy_sysclk (aclk125)`、`soc_aclk100`、`soc_sgm_clk`
  显式设为 3 个异步时钟组（跨域只用 async FIFO/复位同步器）。
- `verilog-axi` 的 `axi_interconnect`（S_COUNT=2，M_COUNT=1，DATA_WIDTH=256，ADDR_WIDTH=30，
  ID_WIDTH=8，`arbiter.v`/`priority_encoder.v`）作为真实 AXI4 互连放在 aclk125 域，
  两个 AXI4 master：`u_corr_fill`（上电把 CORR_L/R 的灰度+掩码平面经互连清零：
  0x0080_0000 / 0x0084_B000 / 0x0088_0000 / 0x008C_B000，各 9600/1200 beat，16-beat burst）
  与 `u_sgm_in_dma`（按光栅序单 beat AR 读 CORR_L/R 灰度 9600 beat，拼 `{right,left}`
  16-bit 像素对写入 1024 深 async FIFO）。
- 100 MHz 域 `soc_sgm_bridge`：读 CAP0=0x01E0_0280、CAP1=0x0040_0001、VERSION=0x0001_0000，
  写 CONF=0x308，清 DONE，写 CTRL.START 并确认 BUSY，然后交替 `DATA_IN` 写（307200 次）
  与 `DATA_OUT_LO/HI` 读（307200 字，HI 读释放），结果经 1024 深 async FIFO 到 125 MHz
  域 `soc_sgm_out_sink`（只计数并保存最后一字；尚未做伪彩/掩码/写回）。
- 复位：`u_rst125`（`ddr_init_done` 后释放）、`u_rst100`（再加 `pll_sys_lock`）用
  `soc_reset_sync` 各自异步置位/同步释放；清零完成后自动给 SGM 桥/DMA/out sink 发单脉冲启动。

**构建证据（全部为 PDS 2025.2 build 211867 真实日志，退出码 0）：**

- compile：`compile_attempt3.log` → `Process "Compile" done.` / `SOC_TOP_COMPILE_OK`（49 s）。
- synthesize：`synthesize.log` → `Design 'soc_top' has been successfully synthesized...`，
  `Process "Synthesize" done.`；综合资源 **LUT 28,972 / 159,800 (18.13%)、寄存器 20,463 / 319,600 (6.40%)、
  DRM 73.0 / 415 (17.59%)、APM 2.00 / 740 (0.27%)**。
- PnR：`pds2025_pnr.log` → Device Map/Place/Route/Route Optimize/Report Timing/**Generate Bitstream**
  全部 `Process ... done.`，compile→bitstream 总耗时约 **13 分 40 秒**；日志中有
  `Design 'soc_top' has been routed successfully.`；约束检查为 0 error，仅有
  `ConstraintEditor-4040`（BIST 同款 DDR 引脚放置提示）、`ConstraintEditor-4042`（led/uart_txd
  缺省 BUS_KEEPER 提示）和 1 条 `ConstraintEditor-2022`（部分端口属性为默认值，属 warning 级别）；
  最终比特流
  [soc_top.sbit](hw/soc/build/soc_top/prj_tasks/pnr_1/generate_bitstream/soc_top.sbit)
  9,188,552 B，SHA-256 `f6de6f1e183aefc156534902b68474998f56cb024170e6223d8abe3393c2f0f5`
  （仅证明流程/约束完整，不做上板验证）。
- 时序报告 [soc_top.rtr](hw/soc/build/soc_top/prj_tasks/pnr_1/report_timing/soc_top.rtr)：
  **`Design Summary : All Constraints Met.`**。Performance Summary：`rst_clk` 请求 125 MHz 估 296.38 MHz；
  `ddrphy_sysclk`(aclk125) 请求 125 MHz 估 142.35 MHz、慢角 WNS +0.975 ns；
  `soc_aclk100` 请求 100 MHz 估 158.55 MHz、慢角 setup WNS +3.693 ns、hold WHS +0.221 ns；
  `soc_sgm_clk` 请求 62.5 MHz 估 69.36 MHz、setup WNS +1.583 ns、hold WHS +0.060 ns；
  recovery/removal 与 fast corner 汇总均 0 失败端点。
- 布局布线后资源（`place_route/run_route_optimize.log` 的 Device Utilization Summary）：
  CLMA 6,377 / 30,075（22%）、FF 15,353+5,178=20,531、LUT 23,371+7,728=31,099（20%）；
  DRM(grid) 75/415（19%，DRM36K 54/415、DRM18K 38/830）、APM(grid) 1/370、IO 81/400、GPLL 4/10。
  与综合口径有阶段差异，两者都保留原报告，不混用。

**范围限制（必须保留在交付说明里）：** 这个工程只是“无相机最小静态整机平台”，不是最终整机。
没有接 J26 双摄采集/SCCB、rectification_engine、伪彩 writer 与掩码校验、HDMI/TMDS、Flash
参数加载、UART 命令/统计/MON、缓冲所有权/帧对窗口；`soc_sgm_in_dma` 目前单 beat AR 尚未做
16-beat burst；`soc_sgm_out_sink` 只计数不校验；没有功能仿真/上板。显示 PLL 已生成但无显示负载；
最终 1080p60 TMDS 时序（148.5/742.5 MHz 实际加 OSERDES）尚未签核。

### 2.9 UART v1 命令壳 + STATS（2026-12-22，SOC_SPEC §13）

新增 `hw/soc/rtl/soc_stats.sv`（16 个 32-bit 计数 + 16-bit 粘滞错误位，CLRSTAT/硬件复位清零）、
`hw/soc/rtl/soc_cmd_shell.sv`（由 `hw/soc/tools/gen_cmd_shell.py` 生成；响应字符串/令牌程序/命令
译码用可综合的 case 函数，格式化器只用 soc_uart_tx）。复用既有 `soc_uart_rx/tx/line_rx`
（115200 8N1、ASCII、行最长 63 字节、字母转大写）。

命令覆盖：`PING→OK PONG`、`VERSION?→OK VERSION 2.0`、`STATUS?`（`run init ddr camL camR hdmi lut
sgm_ready busy rect_busy candidate err`）、`STATS?`（16 个字段）、`CLRSTAT`、`THRESH?`、
`THRESH=<0..1000>`（无数字/非数字→ERR ARG，>1000→ERR RANGE）、`START`、`STOP`、`ABORT`、
`MON=<0|1>`、`HELP`；未知→ERR CMD，超长行→ERR LINE。`MON=1` 时 aclk100 域的计数产生
1000 ms tick（CLK_HZ=100_000_000），无命令回复期间输出 `$STAT ...` 整行（与 OK STATS 后字段相同）。
每行以 `\r\n` 结束，同一时刻只发一行（命令优先于周期监控）。

接线（soc_top）：命令壳/统计在 `soc_aclk100` 域，复位 `rst_ctrl_n` 由独立 `soc_reset_sync`
产生（只等 `rst_board & pll_sys_lock`，**不等 ddr_init_done**），以符合“复位释放即可用”的要求。
`STATUS?` bits：run=compute_enabled（START=1/STOP=ABORT=0，默认1），ddr=ddr_init_done，
init=ddr&sgm_ready（LUT 尚未实现故无 lut 项），sgm_ready/rect_busy/busy 来自真实 RTL，
camL/camR/hdmi/lut/candidate 目前 0。`soc_stats` 事件：sgm_started（bridge busy 上升沿）、
sgm_done（pseudo writer done 经粘滞+2FF 同步后取上升沿）、rect_done（rect_done_q 同法）、
aborts（ABORT 命令脉冲）；`err_flags[6]=ERR_BUS`（fill/in_dma/rect/pseudo/SGM 桥 bus err 电平 OR）、
`[7]=ERR_SGM`、`[8]=ERR_RECT`；rxL/rxR/paired/rej_window/drop_*/cam_ovf*/raw_starve 仍接 0
（相机/帧对控制器/缓冲所有权尚未实现）。`window_ms` 默认 20 ms、`mon_en` 默认 1、`compute_enabled`
默认 1（AUTO_START）。

**时序迭代记录（真实失败→修复，全部日志在同一 build 目录）：**

- 仅加 UART 壳的第一版（无 rect/伪彩）：compile/synth/PnR/bitstream 全 exit 0，
  `Design Summary : All Constraints Met.`；综合 LUT 30,439/159,800、FF 21,873/319,600、
  DRM 73.0/415、APM 2.00/740；PnR 后 CLMA 6,713、FF 16,638+5,306、LUT 24,482+8,084、
  IO 81/400；Performance：ddrphy_sysclk 125→146.95 MHz、soc_aclk100 100→102.95 MHz（WNS +0.287）、
  soc_sgm_clk 62.5→71.41 MHz（WNS +1.997）；bitstream 9,188,552 B sha256
  `de74febcd0364bd27e13c58c920f5bd1b5ab8603bacb4a06921d057375497da2`，
  compile→bitstream 约 13 分 52 秒。日志 `compile_uartshell.log`/`synthesize_uartshell.log`/
  `pds2025_pnr_uartshell.log`，报告另存 `report_timing_uartshell.rtr`、半成品比特流
  `soc_top_uartshell.sbit`。此版 100 MHz 域唯一关键路径是 `pend_line→decode_line→window_ms`
  （10.078 ns，WNS −0.078 的后续版触发，见下）。
- 接入校正引擎第一版：发现互联 master2 的 AW/W 打包误接常 0（rect 写通道从未发出，
  综合把 rect 大部分逻辑/DRAM 剪掉：DRM 仍 73.0），并使 `soc_aclk100` Fmax 99.226 MHz
  （WNS −0.078，5 个 failing endpoints：`u_cmd_shell/pend_len→dec_q/window_ms`）。
  修复：① master2 AW/W/AR/R 全通道打包补齐；② 命令译码先加 `dec_q` 寄存再应用（拆开
  parse 与 window_ms 比较/写入）；随后仍出现 `pend_len→dec_q` −0.427 ns，再把译码拆成
  `match_kind`（P_DEC1 寄存 kind_q）+ `decode_kind`（P_DEC2 寄存 dec_q）两拍。
  证据：`report_timing_rect_m2bug_violated.rtr`（−0.078 版）、`report_timing_timingfix1_violated.rtr`
  （后一次 −0.328 版）保留为失败记录。

### 2.10 校正引擎 `soc_rect_engine`（SOC_SPEC §8）

新增 `hw/soc/rtl/soc_rect_engine.sv`（AXI4 master2）。一个共享引擎按左→右目顺序处理一帧对，
固定基址 RAW_L=0x0000_0000、RAW_R=0x0040_0000、CORR_L=0x0080_0000、CORR_R=0x0088_0000、
LUT_L=0x0090_0000、LUT_R=0x00A0_0000，mask 偏移 0x4B000（目前固定 slot 0；未接缓冲管理/帧对控制器）。

- 每输出行：40 个单 beat AXI4 读（256-bit）取 LUT 行（1280 B）入 40×256-bit 行缓冲；
  640 像素扫描 dy 求 iy 范围；按需从 RAW 顺序补读源行（40 beat/行）→ 每 beat 16 个 RGB565
  逐像素转 8-bit 灰度 `(R8*19595+G8*38470+B8*7471)>>16`（R8/G8/B8 为 5/6/5 位左移到 8 位）
  → 写入 64 行环形灰度缓冲（两个 65536×8 bank，各 1 读口，地址 `{row[5:0],col[9:0]}`；
  PDS RTL 综合自动推断为 32 个 DRM36K，不依赖手工 IP）。
- 每像素按 SOC_SPEC 8.3：`sx8=x*8+dx`、`sy8=y*8+dy`（int8 符号扩展）；`ix=floor(sx8/8)` 用
  算术右移、`fx=sx8[2:0]`（二补码低 3 位即 0..7 余数，负坐标 floor 正确）；四 tap 任一越界
  （`ix<0/ix>638/iy<0/iy>478`）→ `rect_valid=0,gray=0`，否则
  `w00..w11` 与四点灰度加权和 `(sum+32)>>6`。
- 写回：每 32 像素的 256-bit gray beat（移位累加，pixel0 在 [7:0]）单 beat AXI4 写；
  每 256 像素的 256-bit mask beat（移位累加，bit 序为 p&7）；每目 9600 gray + 1200 mask 写。
  任一 AXI RRESP/BRESP 非 OKAY 或 rlast 异常→`err` 并停。
- 数据通路流水（时序修复）：初版 DRM 读→2 级 APM→加法→gray_acc 同拍，`ddrphy_sysclk`
  125 MHz 上 WNS −3.772 ns（299 failing endpoints，3 条最差路径为 `line_b DRM → rdb_q →
  APM×2 → gray_acc → gray_wdata`）。改为 R_RD3 只寄 `g01/g11` 与权重，R_CALC1 做四个
  8×8 乘（寄存 p00..p11），R_CALC2 先求两条部分和（slo/shi 寄存），R_CALC3 再做最终加法、
  valid 选通和移位累加/写标志。`p00..p11` 不再被 PDS 串成多级 APM 组合链。
  另把 `soc_async_fifo` 的存储器写做成一级寄存（we_q/wa_q/wd_q），打断 `wbin→mem WADDR`
  的 LUT-RAM 写地址路径（该路径曾以 −0.233 ns 出现在失败报告）。
- 独立探针 `hw/soc/build/rect_probe/rect_probe.pds`（仅该模块作顶层）：compile/synth 通过，
  LUT 1,028、FF 2,255、DRM 32、APM 6。

### 2.11 伪彩 writer `soc_pseudo_writer`（SOC_SPEC §10.5）

新增 `hw/soc/rtl/soc_pseudo_writer.sv`（AXI4 master3），取代只计数的 `soc_sgm_out_sink`
（旧文件保留作历史，已不在 soc_top 例化）。消费输出 FIFO 的 307200 个 64-bit 字：
`disp_final=word[63:48]`、`valid_filled=word[41]`、`d_raw=(disp_final+8)>>4`、`d=min(d_raw,31)`；
`valid=valid_filled && rect_valid_L(x,y) && x>=d && rect_valid_R(x-d,y)`；有效→附录 A 的
32 项 JET RGB565，否则 0x0000。

- 掩码读取：CORR mask 每行 80 B；每行对左右目各读 3 个对齐 32-byte beat（起点 `(y*80)&~31`），
  奇偶行分别右移 0 或 128 bit 得 640-bit 行掩码。
- 帧缓冲：16 像素拼 256-bit beat（低位是像素 0），每 8 beat 一次 INCR burst（AWLEN=7、AWSIZE=5、
  WSTRB 全 1、WLAST 在最后一拍），等 B 响应；目标 PSEUDO 基址 0x00B0_0000（固定 slot 0；
  三缓冲/所有权未实现）。全帧 480 行×5 burst=2400 burst。
- 时序修复：第一版 `rbin→rdata→(640:1 mask mux+j et+shift)→wbuf` 路径在 125 MHz WNS −0.328 ns
  （2 endpoints）。第二版：① FIFO 读字先寄到 `d_q`（P_PIX→P_PIX2），LUT-RAM 读出路径止于
  固件寄存器；② 掩码行改为移位寄存器 `ml_sr`/`mr_win`（每像素右移 1 位，`ml_sr[0]`=L 掩码位；
  `mr_win[31-d]`=R 掩码位，即 `mr_win[~dsel]`，只有 32:1 mux）；③ 16-bit 移位累加 + 8 字 beat 缓冲。
  独立探针 `hw/soc/build/pseudo_probe/pseudo_probe.pds`：第一版实现 LUT 1,661、FF 5,474、DRM 0（compile/synth 通过）。
第二版已经过 compile/synth（`compile_pseudofix.log`/`synthesize_pseudofix.log`：LUT 34,399、
FF 32,252、DRM 105.5、APM 8.0，含 rect/伪彩/UART 全部），最终 PnR 结果见 §7.3。

### 2.12 HDMI 1080p60 显示输出子系统（v0.3，SOC_SPEC §11）

新增 `hw/soc/rtl/`：`soc_hdmi_timing.sv`（1080p60 时序：H_TOTAL 2200、V_TOTAL 1125、
HSYNC 44 负极性、H_BACK 148、VSYNC 5 正极性、V_BACK 36，有效 1920×1080 从 hcnt=192/vcnt=41
开始；输出 de/hsync/vsync/hcnt/vcnt/xpos/ypos/frame_start/line_start）、`soc_display_fetch.sv`
（125 MHz AXI4 读 master4）、`soc_display_linebuf.sv`（3 区域×2 bank×256×64 bit 双时钟行缓冲）、
`soc_display_out.sv`（像素域流水 + 区域选择 + TMDS 编码/串行化顶层）。TMDS 部分直接采用
PG2L200H 参考 `bringup_reference/source/hdmi` 的 `tmds_encoder.v` / `outputserdes.v` /
`rgb2tmds.v`（复制到 `hw/soc/rtl/`，转 UTF-8 无 BOM，不改编码逻辑）；仅改 `rgb2tmds` 端口：
`oclkdiv`（只接 4 个 `outputserdes` 的 `pixelclk`=OCLKDIV）与 `rstn_ser`（只接 `outputserdes.rstn`，
soc_top 中接 `1'b1` 即 RST 常 0，由 GTP_OSERDES 的 `GRS_EN="TRUE"` 配置复位负责上电初始化）。

顶层 `soc_top` 变化：

- 新增端口 `tmds_clk_p/n`、`tmds_data_p/n[2:0]`（共 8 个；FDC 追加 PG2L200H 参考 FDC 的
  N21/N22 时钟对、N23/N24、P23/P24、R25/P25 三对数据，LVDS25、VCCIO 2.5V、DRIVE 3.5、
  IO_NONE TRUE；与参考 FDC 逐行相同）。
- 互连升为 **S_COUNT=5**（master4 = 显示取数，仅 AR/R）：所有通道打包宽度按
  `{m4,m3,m2,m1,m0}` 重写（AW/W/B 的 m4 位按 0 处理，AR/R 的 m0 位按 0 处理），
  `M_CONNECT_READ/WRITE=5'b11111`，lock/cache/prot/qos/user 位宽同步改为 5/20/15/20/5；
  m4 的 `rdata = ic_rdata[1279:1024]`、`rid=ic_rid[39:32]`、`rresp=ic_rresp[9:8]`、`rlast=ic_rlast[4]`。
- `GTP_CLKBUFG u_disp_oclk_buf`：`pix_clk148m5 → disp_oclk148m5`，只供 `u_disp_out` 的
  OCLKDIV 分支（尝试降低与 SERCLK 树的插入延迟差，实际未改变 skew，见 §7.4）。
- `soc_reset_sync u_rst_pix`（clk=pix_clk148m5，arst_n=rst_board & pll_disp_lock）产生 `rst_pix_n`。
- `cmd_status_bits[5] hdmi = disp_lock_c`（pll_disp_lock 打到 100 MHz 域）；`bus_err_level` 增加 `disp_err`。
- `led[3]` 改为 aclk125 域寄存器输出。

数据通路（上电自动运行，无需 CPU）：

1. `soc_display_out` 像素域 148.5 MHz 产生 1080p60 时序；把当前显示行号 vcnt 以 11-bit Gray 码
   `disp_line_gray = vcnt[10:0] ^ {1'b0, vcnt[10:1]}` 送给 125 MHz 域的 `soc_display_fetch`（内部
   2FF/位同步 + Gray→binary）。fetch 以 `target=(dbin==1124)?0:dbin+1` 提前一行准备：正在显示行 D
   时取 D+1 行的源数据。
2. 取数区域：vcnt 73..552 → RAW_L/RAW_R 的源行 0..479（y 32..511）；vcnt 603..1082 → PSEUDO
   源行 0..479（y 562..1041）。每个有效区域一次读 3 个 16-beat INCR burst（ARLEN=15、ARSIZE=5、
   起始地址 base+row*1280+burst*512），共 48 beat，只把前 40 beat（1280 B=640 像素）按每 beat
   4 个 64-bit 字（低 16 位像素 0）写入行缓冲 bank `target[0]`（写地址 = beat*4+slice，0..159）。
   读完一个区域行后翻转 `ready_tog[2*region+bank]`。
3. `soc_display_linebuf`：6 个 256×64 双时钟同步读 RAM（写 aclk125，读 pix_clk148.5）；
   独立探针 `build/dcram_probe` 验证该写法被 PDS 推断为 1 个 GTP_DRM36K（0 LUT/FF）→ 整机
   显示行缓冲共 6 个 DRM36K（实际 PnR 全部合计 DRM 111.5→112 grid）。
4. `soc_display_out`：行首（hcnt==0）把 6 位 ready_tog 2FF 同步到像素域，对当前行 bank
   检查 `sync != used` → `avail_l/r/p`，新鲜则消费并更新 used。像素坐标：L=(160..799, 32..511)、
   R=(1120..1759, 32..511)、P=(160..799, 562..1041)，其余黑色。字地址 `lx[9:2]` 送所有 bank，
   下一拍 q 按 `region/bank/lx[1:0]` 选择出 RGB565；avail 为 0 或不在区域 → 0（欠载只黑，不锁死）；
   RGB565→RGB888 补零（`{R5,3'b0}`,`{G6,2'b0}`,`{B5,3'b0}`）；de/hs/vs 延迟 1 拍与像素对齐后送
   `rgb2tmds`（pixelclk=148.5、serialclk=742.5、oclkdiv=专用 148.5 缓冲）。
5. 上电数据：RAW_L/R=0（无相机）→ 左右区域全黑；伪彩区域显示 v0.2 流程写出的 PSEUDO 槽 0
   （即 SGM 结果），即显示链路已接入真实 DDR 取数通路。

FDC 追加（`soc_top_pg2l200h.fdc`）：8 条 TMDS LOC/标准；`soc_pix_clk148m5`（u_pll_disp CLKOUT0，
edges {1 2 3}，edge_shift {0 −15.151 −30.303}）与 `soc_tmds_clk742m5`（CLKOUT1，{0 −17.844618
−35.690200}，均来自 PDS 综合时的推理打印）；`set_clock_groups -name soc_async_display
-asynchronous -group {soc_pix_clk148m5 soc_tmds_clk742m5} -group {ddrphy_sysclk}
-group {soc_aclk100} -group {soc_sgm_clk}`；`set_false_path -to [get_ports {led[0] led[1] led[2]
led[3] uart_txd}]`（异步状态 LED 与 115200 串口输出不是同步接口）。

### 2.13 J26 双摄采集：SCCB 初始化 + DVP 采集 + 原始帧 DMA（v0.4，SOC_SPEC 7.1/7.2）

新增文件（hw/soc/rtl/）：
- `soc_ov5640_table.sv`（`tools/gen_ov5640_table.py` 从参考工程 `ov5640_cfg.v` 的
  `assign cfg_data_reg[i] = 24'h...` 254 项原样生成；每项 `{addr[15:0], data[7:0]}`）；
- `soc_sccb_wr.sv`：SCCB 写事务主机。START → 4 字节 `{0x78, addr[15:8], addr[7:0], data}` → STOP；
  每字节 8 数据位 + ACK 采样；`scl_oe/sda_oe` 开漏使能形态（oe=1 拉低），`sda_in` 读回；100 MHz 下
  `TICK_DIV=100`（1 µs tick，一位 4 tick → SCL=250 kHz）；NACK 记录在 `nack`（与 done 同拍）。
- `soc_ov5640_init.sv`：每相机一个（aclk100）。`start` 后 cam_rst_n 低 10 ms → 高并等 20 ms →
  按顺序写 254 项（项间 200 µs；写完 0x3008=0x82 后 5 ms）→ `done`（保持）；NACK 时同一项重试最多 8 次，
  超限 → `error`；另有 29-bit 总超时（2^29 周期≈5.4 s @100 MHz）→ `error`。`busy` 指示进行中。
- `soc_dvp_capture.sv`（pclk 域）：`enable`（init done）2FF 同步；`vref` 上升沿 = 帧边界；
  前 10 帧丢弃（`WARMUP_FRAMES=10`）；href 高时每 pclk 一个字节，**首字节高 8 位、次字节低 8 位**组成
  RGB565（待上板确认字节序）；逐像素移位 `beat_sr <= {hi, lo, beat_sr[255:16]}`，16 像素在低 16 位
  为像素 0；每 16 像素 push 一个 256-bit beat；每帧：`SOF`（tag 1，data[15:0]=seq）→ 19200 个
  `tag 0` beat → `EOF`（tag 2，data[19:0]=pix 数、[35:20]=行数、[51:36]=beat 数、[59:52]=err；
  err[0]=FIFO 溢出）。`href` 拉低时复位字节相位。所有条目 264-bit = `{tag[7:0], data}` 入异步 FIFO。
- `soc_cam_dma.sv`（aclk125，AXI4 写 master 5=相机1 / 6=相机2）：读 FIFO；SOF 后每 8 beat 一次
  INCR burst（AWLEN=7、AWSIZE=5、WSTRB 全 1，WLAST 第 8 拍），地址 = CAM_BASE + slot*0x10_0000 +
  beat*32，CAM_BASE=0x0（cam1）/0x40_0000（cam2）；等待 B OKAY（非 OKAY 置 err 且 bad）。若 marker
  出现在 burst 中间，剩余 W 拍补 0，该 burst 完成后处理 marker。EOF 时检查 beat=19200、pix=307200、
  lines=480、err flags=0、无 bus error → `ev_good`（同时发布 frame_seq/slot），否则 `ev_bad`。
  帧中途出现新 SOF → 前一帧 `ev_bad` 并以新 SOF 重新开始。v0.4 时 slot=seq[1:0]（环形四槽）；
  v0.5 起改为向 `soc_frame_mgr` 申请（§2.14），无空闲槽 → `D_DROP` 丢弃整帧直到 EOF → `ev_starve`。

顶层接线：
- 新端口 28 个：`cmr_1_*`、`cmr_2_*` 各 {din[7:0], href, vref, pclk, rst, i2c_scl, i2c_sda(inout)}；
  `cmr_N_i2c_scl` 按已批准 FDC 为 OUTPUT（oe 释放时驱 1，收紧时驱 0）；`cmr_N_i2c_sda` 为 inout
  （`sda_oe ? 1'b0 : 1'bz`）并回读 `sda_in`；`cmr_N_rst` = 初始化控制器的 cam_rst_n。
- 工程加入第二个约束文件（**未修改**）`constraints/camera_j26_pg2l200h.fdc`（28 口 LOC/电平/
  IO REGISTER/DRIVE/SLEW，全部按用户批准电气）。主 FDC 追加：
  `create_clock cam1_pclk / cam2_pclk -period 14.000 [get_ports {cmr_N_pclk}]`（按表内 PLL 参数估算
  XVCLK 24 MHz×70/prediv/root/sysdiv/pclkdiv ≈70 MHz；上板须实测）与
  `set_clock_groups -name soc_async_cam -asynchronous`（cam1、cam2、ddrphy、aclk100、sgm、显示组互异步）。
- pclk 域复位：`soc_reset_sync`（clk=cmr_N_pclk，arst=rst_board & pll_sys_lock）→ rst_camN_pclk_n。
- 采集 FIFO：`soc_async_fifo #(.WIDTH(264), .ADDR_BITS(5))`（32 深；写 pclk、读 aclk125）。
  综合识别为 `depth=32,width=264` 的 RAM（用 LUT 分布式实现，DRM 数未增）。
- 互连 **S_COUNT=7**（m5=cam1 DMA、m6=cam2 DMA，仅 AW/W/B）；所有 ic_* 向量改 7 宽并按
  `{m6,m5,m4,m3,m2,m1,m0}` 重新打包；`M_CONNECT_READ/WRITE=7'b1111111`；lock/cache/prot/qos/user
  位宽 7/28/21/28/7。m5/m6 的 AR/R 位接 0。
- `STATUS` camL/camR = 两个 init 的 done（100 MHz 域）；`STATS` rxL/rxR = cam DMA ev_good（125→100
  toggle 同步，原 1'b0）；cam_ovfL/R = ev_bad 同上；bus_err_level 增加 cam1_dma_err|cam2_dma_err。

功能限制（v0.4/v0.5）：无功能仿真/上板（ModelSim `vsim` 因无 license 不能跑；`vlog` 编译 SCCB 测试
`hw/soc/sim/cam_tb/tb_sccb.sv` 语法通过）；`vref` 上升沿为帧起始、DVP 字节序、PCLK 频率均为待上板确认。

### 2.14 原始帧槽所有权、帧对窗口与计算定序器（v0.5，SOC_SPEC 6.6/7.3/14）

新增文件：
- `soc_ms_tick.sv`：125 MHz 下 125,000 周期 → 1 ms tick + 32-bit `timestamp_ms`。
- `soc_event_sync.sv`：N 路单周期事件脉冲跨时钟（src 域翻转 toggle → dst 3FF → 上升/下降沿 pulse）。
- `soc_frame_mgr.sv`（aclk125）：每相机 4 槽 `st`(FREE/FILL/READY/OLD) + `seq` + `timestamp_ms` + 2-bit
  `refcnt`。`alloc_ok` 条件：FREE，或（refcnt==0 且 (OLD 或 非最新的 READY)）→ 可抢占；DMA 在
  `D_ALLOC` 询位，ok 则置 FILL，否则 `D_DROP`。`ev_good`：槽→READY 最新，上一最新→OLD（refcnt==0
  则 FREE）；`pending[c]` 被替换（原 pending 存在时 `drop_superseded++`，并释放其引用）；新帧 `refcnt++`
  作为 pending 引用。`ev_bad`：FILL→FREE。配对：`dt=abs(tsL-tsR)`（32-bit 回绕安全）；
  `threshold_ms==0` → 丢较新 pending，`rej_window++`；`dt<threshold` → `paired++`，若
  `compute_enabled && !compute_busy && 无 candidate` 立即 `start_pair`（槽引用移交处理中），否则成为/
  替换 candidate（替换旧 candidate 时 `drop_busy++` 并释放旧引用）；`dt>=threshold` → 丢较旧 pending，
  `rej_window++`；candidate 在 compute_enabled&&!compute_busy 时启动；`pair_done` 释放处理中引用。
  `raw_starve` = 两相机 DMA `ev_starve`。
- 顶层计算定序器（125 MHz，原 v0.2 的一次性 fill→rect→SGM→pseudo 自动链已替换）：
  `Q_IDLE --start_pair--> Q_RECT`（`q_rect_start`→rect_start_r；锁存
  `pair_raw_l_base = 0x0 + slot_l<<20`、`pair_raw_r_base = 0x40_0000 + slot_r<<20`）
  `--rect_done--> Q_SGM`（`q_sgm_start` 同时给 `soc_sgm_in_dma.start`、`soc_pseudo_writer.start`；
  并翻转 `sgm_start_t` 经 3FF 到 100 MHz 产生 `sgm_start_pulse` 给 `soc_sgm_bridge.start`）
  `--sink_done--> Q_IDLE + pair_done`。`compute_busy = (qst!=Q_IDLE) | ~fill_done_q`（fill 完成前不启动）。
  `cmd_window_ms`/`cmd_compute_enabled`（100 MHz）2FF 到 125 MHz 给帧管理器；`last_dt_ms` 2FF 回 100 MHz 给
  `STATS?`。
- 模块修改：`soc_rect_engine` 增加输入 `raw_l_base/raw_r_base/lut_l_base/lut_r_base`（原参数改为输入，
  lut 仍接 0x90_0000/0xA0_0000）；`soc_pseudo_writer` 增加输入 `pseudo_base`（现接 0x00B0_0000 固定槽 0）；
  `soc_cam_dma` 增加 `alloc_req/alloc_ok/cur_seq/cur_slot/ev_starve` 与 `D_ALLOC/D_DROP` 状态。
- 统计事件改为按帧/对计数的 toggle 同步：`ev_rect_done`←rect_done、`ev_sgm_started`←q_sgm_start、
  `ev_sgm_done`←sink_done；`ev_paired/rej_window/drop_busy/drop_superseded/raw_starve` 由帧管理器
  （`soc_event_sync #(.N(8))`）。不再用只触发一次的 sticky 沿。
- **仍未做**：ABORT 不清候选/不打断在途（`cmd_abort_pulse` 目前只计 aborts）；PSEUDO 仍固定槽 0
  （未做三缓冲/READY/显示 acquire）；显示仍固定读 RAW 槽0 与 PSEUDO 槽0（未随帧对槽切换）；
  Flash 参数加载/LUT CRC/lut_valid；功能仿真/上板。

### 2.15 显示槽跟随 + PSEUDO 三缓冲 + 引用计数（v0.6，SOC_SPEC 6.6/11.2）

- `soc_frame_mgr`：新增伪彩三槽表 `pst/pref`（FREE/FILL/READY/OLD，slot 0..2）；`pfree` 选首个可分配槽
  （FREE，或 refcnt==0 的 OLD / 非最新 READY）；`pseudo_avail` 为假时新帧对不启动（视为忙，候选等待）。
  `start_pair` 时保留槽（→FILL，`pair_pseudo_slot` 输出给定序器）；`pair_done`（伪彩帧写好）时该槽
  READY/最新，旧最新→OLD（refcnt==0 则 FREE）。伪彩槽引用 `pref` 同原始槽。
- 显示 acquire 握手：像素域每个 `frame_start`（vcnt=0,hcnt=0）翻转 `frame_tog` → 125 MHz 3FF 沿检测 →
  `disp_acq` 脉冲 → 帧管理器 `acq_pend`，在没有帧事件/`pair_done` 的周期执行：释放上次持有
  L/R/P 槽的引用（必要时 OLD→FREE），再把当前 `latest1/latest2/p_latest` READY 槽引用 +1 并作为
  `hold_slot_*`/`hold_valid_*` 输出（无 READY 则 valid=0）。
- `soc_display_out`：hold 槽/valid 2FF 同步，在 **vcnt==68 行首**锁存 `disp_raw_l_base=0+slotL<<20`、
  `disp_raw_r_base=0x40_0000+slotR<<20`、`disp_pseudo_base=0xB0_0000+slotP<<20` 与 `disp_en_*`；
  帧内不变（帧起始 acquire → 约 0.9 ms 后 line 68 锁存；源行首行为 vcnt 73，fetch 提前一行取数）。
- `soc_display_fetch`：三个基址由参数改成输入（30-bit）+ `en_l/en_r/en_p`，各 2FF 同步到 125 MHz；
  区域有效条件增加 en；无效区域不取数 → 行缓冲无 ready → 该区域整行输出黑色。
- `soc_top`：定序器在 `start_pair` 时 `cur_pseudo_base <= 0xB0_0000 + pair_pseudo_slot<<20` 送
  `soc_pseudo_writer.pseudo_base`（此前固定 0x00B0_0000）；帧管理器的 hold 输出接 `u_disp_out`；
  `disp_frame_tog` → 3FF → `disp_acq`。
- 结果：显示的是“该显示帧起始时最新 READY 的 RAW_L / RAW_R / PSEUDO 槽”，并在整帧内锁定；
  采集/伪彩 writer 不能复用被显示引用的槽（refcnt>0 时 alloc 失败 → 丢帧/等待），避免 tearing。
- 仍未做：ABORT 清候选/终止在途；Flash 参数加载/LUT CRC/lut_valid；功能仿真/上板；OSERDES skew。

### 2.16 功能验证（v0.7）：WSL Icarus Verilog 单元仿真，发现并修复 2 个真实 RTL 缺陷

- 仿真环境：ModelSim `vsim` 在本机报 `Failure to obtain a Verilog simulation license`（`vlog` 可编译），
  改用 WSL Ubuntu 预装的 **iverilog（-g2012）**。新目录 `hw/soc/sim/cam_tb/`：`run_all.sh`（把 RTL+TB 拷到
  `~/sgm_sim/<test>/` 编译运行，避开带空格的 /mnt/e 路径）+ 5 个 testbench + `README.md` +
  `results_iverilog.txt`（最近一次全部 PASS 的控制台输出）。
- 覆盖与结果（全部 PASS）：
  - `tb_sccb.sv`：soc_sccb_wr 4 字节写、ACK、无 ACK → nack=1、busy/done。
  - `tb_ov5640_init.sv`：缩短延迟参数（CLK_HZ=1 MHz、RST 10/20 µs、gap 1 µs、reset gap 2 µs，ACK tie 0）：
    254 次 `sccb_start`、最后一项 0x3821/0x00、done=1/error=0/cam_rst_n=1，并检查表项 0/1/253。
  - `tb_dvp_capture.sv`：dvp_capture + 异步 FIFO；1 个 warm-up 帧跳过，2×32 像素帧输出 SOF(seq=1)、
    4 个 256-bit beat、EOF(pix=64,lines=2,beats=4,err=0)，像素打包顺序/字节序正确（pixel0 在 [15:0]）。
  - `tb_cam_dma.sv`：行为 FIFO + AXI4 写从模型；好帧 2400×AWLEN=7 burst、19200 W beat、slot=seq[1:0]、
    末 burst 地址 0x00595F00、首个字数据正确；pix 数错/ovf 标志 → ev_bad；alloc 拒绝 → 整帧丢弃
    （ev_starve、无 burst）；丢帧后恢复；burst 中途 EOF → 补零 + ev_bad，下一 SOF 恢复。
  - `tb_frame_mgr.sv`：首对配对（slot/seq/pseudo slot）、busy 时成候选、候选被替换 → drop_busy、
    compute 空闲后候选启动、dt≥threshold → rej_window、drop_superseded、显示 acquire（含伪彩槽）、
    最新 READY 槽不可分配、ev_starve 透传；事件计数 paired=4/rej=1/dropbusy=1/sup=1/starve=1/start=2。
- **仿真发现并修复的真实 RTL 缺陷**：
  1. `soc_cam_dma` 的 `D_NEXT`：一个 8-beat burst 完成后若 FIFO 下一个条目是数据 beat（tag 0），原逻辑走
     `else if (!rempty)` 把数据当 “unexpected data” 丢弃，而且 `rpop` 在 D_NEXT 仍有效 → 整帧只写出第 1 个
     burst（8 beat），其余 19192 beat 被吞，EOF 时 beat_idx=8 → 永远 ev_bad（相机帧永远无法提交）。
     修复：D_NEXT 仅在 `tag != 0` 时弹出并锁存 marker，否则直接回 D_AW 发下一 burst；`rpop` 在 D_NEXT 加
     `(tag_in != 8'h00)` 条件。仿真前后对比：修复前 `bursts=1 wbeats=8`，修复后 `bursts=2400 wbeats=19200`。
  2. `soc_frame_mgr.pair_pseudo_slot` 原为组合 `pfree`：`start_pair` 把 `pst[pfree]` 置 FILL 后 `pfree`
     立刻变成下一个空闲槽，定序器下一拍读到的 `pair_pseudo_slot` 是错的槽（伪彩写到非保留槽、引用计数错位）。
     修复：`start_pair` 时把 pfree 存入寄存器 `pair_pseudo_slot_r` 并输出。
- 未做整机级仿真（soc_top 含 DDR3 IP / PLL 硬核模型，iverilog 不能直接跑；ModelSim vsim 无 license）。
  未见覆盖的模块：rect_engine、pseudo_writer、display_*、sequencer（需要更大的 AXI/帧模型；后续可做）。

### 2.17 功能验证（v0.8）：rectification_engine 单元仿真，发现并修复灰度移位 bug

- 新增 `hw/soc/sim/cam_tb/tb_rect_engine.sv`：行为级 256-bit AXI4 内存（AR/R、AW/W/B 单拍；360,000 字），
  左右目镜像双色 RGB565 图案（左目 x<320=0x8410→灰 128、x≥320=0x4208→灰 64；右目相反），三遍 LUT：
  pass0 `dx=dy=0`（恒等）；pass1 `dx=+8`（整像素右移）；pass2 `dx=+4`（0.5 像素双线性）。
  核对 CORR 灰度（每 32 像素一个 256-bit 字，LSB 为像素 0）与 rect_valid 位图（全局 p=y*640+x，word=p>>8）：
  - pass0：gray=源灰度；valid 仅 x≤638 且 y≤478（恒等 LUT 下 ix=639 或 iy=479 越界 → invalid）；
  - pass1：gray_out(x)=src[x+1]，valid x≤637；
  - pass2：灰阶边界 x=319 → 96（(32*128+32*64+32)>>6），其余 128/64，valid x≤638。
  pass0 耗时 6,663,363 周期（125 MHz），三轮总仿真约 73 秒（iverilog）。**TB_RECT_ENGINE_PASS**。
  `run_all.sh` 已加入该 TB，`results_iverilog.txt` 更新为 6/6 PASS。
- **仿真发现并修复的 bug**：`soc_rect_engine` 里 `gray_out_c = valid_r ? sum_c[15:8] : 0` 即 `sum>>8`，
  而 SOC_SPEC 8.3 规定 `gray_out = (sum+32)>>6`（权重和 64）→ 原实现灰度被缩成正确值的 **1/4**
  （灰 128 输出 32）。已改为 `sum_c[13:6]`。该缺陷只影响灰度幅值（mask、地址、valid 正确），
  PDS 综合/时序不会报告 → 只能靠功能仿真发现。修复后三遍全部通过。
- 仍未单元仿真的模块：pseudo_writer、display_*、sequencer（需更完整的 AXI/帧模型）。

### 2.18 功能验证（v0.9）：pseudo_writer 单元仿真，发现并修复右目掩码高位截断

- 新增 `hw/soc/sim/cam_tb/tb_pseudo_writer.sv`：行为级 AXI4 内存（单拍读 = CORR 掩码 6 beat/行；8-beat burst
  写 = PSEUDO）；CORR_L/CORR_R 的 mask 位图按 p=y*640+x 填充（偶/奇行用不同图案以覆盖 128-bit 行移位）；
  64-bit 结果流 307200 个：`d=(x+y)%32`，`disp_final=d*16`，`v_filled=((3x+y)%11!=0)`；写完后对整帧
  307200 像素逐一核对：`valid = vfilled && Lmask(x,y) && x>=d && Rmask(x-d,y)` → `JET[d]` 否则 0。
- 结果：658,561 周期完成；2400 burst / 19200 W beat / 2880 次 mask 读；done=1 err=0；全帧 mismatch=0，
  **TB_PSEUDO_WRITER_PASS**。
- **发现的 bug**：`mr_win` 原为 640-bit，`mr_win <= rshift_c[639:0] << 31` 左移时把右目掩码最高 31 位
  （x-d ∈ 609..639）截掉 → `mr_bit = mr_win[31-dsel]` 对这些像素恒 0 → 被误判无效输出黑（spec 要求用
  Rmask 真实值）。修复：`logic [670:0] mr_win`，装载 `{rshift_c[639:0], 31'd0}`、右移
  `{1'b0, mr_win[670:1]}`。修复前整帧 5238 个像素错，修复后 0 错。
- 另：为让 iverilog 解析，`soc_pseudo_writer` 里 `unused_ok` 的 `TOTAL_PIX[0]`（参数位选择在 iverilog
  报 syntax error）已去掉（不影响逻辑）。
- 至此 iverilog 单元测试 7 个：sccb / ov5640_init / dvp_capture / cam_dma / frame_mgr / rect_engine /
  pseudo_writer，全部 PASS（`results_iverilog.txt`）。仍未仿真的：display_*、sequencer、soc_top 整机。

### 2.19 功能验证（v0.10）：HDMI 显示数据通路单元仿真，发现并修复行缓冲 bank 奇偶错位

- 新增 `hw/soc/sim/cam_tb/tb_display.sv` + `stub_serdes.v`（`GTP_OUTBUFDS` / `GTP_OSERDES_E2` 行为桩，仅 iverilog；
  pixel/tmds 时钟同接测试时钟，不检查 TDMS 串行输出）。实例化 `soc_display_out` + `soc_display_fetch` +
  `soc_display_linebuf` + 行为 AXI4 读内存（INCR burst）：RAW_L/RAW_R 各 480 行×40 字，行相关图案
  `px=(y&7)<<10 + x`（右目 +0x4000）；hold_valid_l/r=1、hold_valid_p=0（hold slot 0）。
- 从 vcnt=73（ypos 32）到 ypos=570 逐像素监视内部 `pix565`：L/R 各 **307200** 像素全部正确、pseudo 区域
  5120 像素（en_p=0）全黑、其余 474881 像素全黑、errors=0 → **TB_DISPLAY_PASS**（约 32 s，1.34M 像素时钟）。
- **发现并修复的 bug**：显示读行缓冲的 bank 选错。原 `lbank = line_y[0]`、`bank_q <= ypos[0]` →
  读 bank = (vcnt-41)&1 = ~(vcnt&1)；而 fetch 把目标行 W 写入 bank W&1（在显示行 W-1 时预取）。
  即显示行总读另一个 bank → 行错位一行（第一行读到未初始化内容而黑）。行无关的图案会掩盖这个错位；
  改用行相关图案后清楚可见（下一行数据）。修复：`lbank = ~line_y[0]`、`bank_q <= ~ypos[0]`（即 vcnt&1）。
  修复后 307200×2 像素 0 错。
- iverilog 单元测试累计 **8 个** 全部 PASS：sccb / ov5640_init / dvp_capture / cam_dma / frame_mgr /
  rect_engine / pseudo_writer / display。累计发现并修复 **5 个** 真实 RTL 缺陷（+本次 bank 错位）。
  仍未仿真：soc_top 内的计算定序器、SGM 桥/输入 DMA（部署核只能用 vendor 模型）。

### 2.20 集成（v0.11）：LUT 参数加载 / CRC32 / lut_valid + ABORT 语义

**LUT / 参数加载（SOC_SPEC §9）**
- 新增 `soc_lut_loader.sv`（AXI4 写 master 7）：经字节流"flash 读口"（`fl_req/fl_addr/fl_valid/fl_data`）
  读 64B 参数头（0x0100_0000），校验 magic "SGLT"、version=1、header_size=64、640×480、lut_format=1、
  reserved=0、左右偏移 0x0100_1000/0x0109_7000、大小 0x96000、header_crc32（0x00..0x3B 的 CRC32）；
  再顺序读两幅 614400B LUT，边算 CRC32（反射 0xEDB88320、初值 0xFFFFFFFF、结果异或 0xFFFFFFFF）边以 16-beat
  INCR burst（即 512B，每目 1200 burst）写入 DDR `LUT_L=0x90_0000` / `LUT_R=0xA0_0000`；两目 CRC 均与头一致
  才置 `lut_valid=1`，否则 `lut_err_hdr`（头错）或 `lut_err_crc`（数据 CRC 或 AXI 写 B 非 OKAY），粘滞到复位。
- 新增 `soc_lut_preload_src.sv`（`tools/gen_lut_preload.py` 生成）：**预装/仿真 LUT 数据源**（SOC_SPEC 9.1
  "首版集成可先以预装/仿真LUT数据完成静态构建"）。虚拟 flash 镜像：合法 64B 头（v1、640×480、Q4.3、
  左右 CRC=0xC656B350=CRC32(614400 个 0) 、header_crc32=0x80D5C876）+ 两目恒等映射 LUT（dx=dy=0，全 0）
  各 614400B（0x0100_1000 / 0x0109_7000）。**不是 QSPI 控制器**——真实 flash 用户访问方式（哪片/哪些引脚）
  仍待硬件确认，届时只需把该源换成真正的 flash 读口（接口不变）。
- 顶层：互连升为 **S_COUNT=8**（m7 = LUT loader 写 master；所有 ic_* 打包按 {m7..m0} 重排、位宽 8/16…）；
  loader 在 aclk125 复位后自动启动；`lut_valid` 2FF 到 100 MHz → STATUS `lut` 位与 `init`（= ddr & sgm_ready & lut）；
  `seq_busy` 增加 `~lut_valid`（LUT 未通过校验不启动计算）；STATS err 位按 13.3 接线：
  bit1=ERR_CAM_INIT（两个 init 的 error）、bit2=ERR_CAM_OVF、bit3=ERR_RAW_STARVE、bit4=ERR_LUT_HDR、
  bit5=ERR_LUT_CRC、bit6=ERR_BUS、bit7=ERR_SGM、bit8=ERR_RECT、bit9=ERR_DISP_BUF(sink_err)。
- 单元仿真 `tb_lut_loader.sv`：tb_lut_loader PASS：done=1、lut_valid=1、err=0、2400 burst / 38400 W beat、
  burst 地址连续且 AWLEN=15（1,272,065 周期 ≈ 10.2 ms @125 MHz）。仿真发现并修正：头 CRC 比较需取反
  （`h_hcrc == ~hdr_crc_calc`，初值 FFFFFFFF 的反射 CRC 结果异或）。

**ABORT（SOC_SPEC 14.3，部分）**
- 100 MHz 命令域的 `cmd_abort_pulse`（cmd shell 已令 compute_enabled=0）→ toggle → 125 MHz `abort_125`。
- `soc_frame_mgr` 新增 `abort_pulse`：置 `abort_pend`，在无帧事件周期执行：清 candidate（释放两槽引用）、
  清 pending1/2（释放引用）、若 `proc_active` 则释放处理中的原始槽引用、把伪彩槽 `cur_pslot` 从 FILL 置回
  FREE、`proc_active=0`。`proc_active` 在 `start_pair` 置 1，`pair_done` 只在 `proc_active` 时提交
  （伪彩槽→READY/latest）并清零。
- 定序器：`Q_RECT`/`Q_SGM` 收到 abort_125 → 直接回 `Q_IDLE`（不发 `pair_done`、不提交伪彩）。
  `seq_busy` 增加 `rect_busy | in_dma_busy | sink_busy | br_busy(2FF)`：在途引擎排空前不会启动新帧对。
  START/STOP 语义不变（STOP 只禁新启动，在途照常完成提交）。
- **限制**：在途引擎不会被强制中止（未向 SGM 写 CTRL.ABORT，SGM/桥/输入 DMA/伪彩 writer 仍按正常流程
  跑完，只是结果被判为丢弃、不发布）。aborts 计数已由 `cmd_abort_pulse` 计入 STATS。

### 2.21 集成（v0.12）：STATUS / SGM-ready 门控 / busy 语义补齐

- `seq_busy` 增加 `~sgm_ready`（100 MHz 的 `sgm_ready` 2FF 到 125 MHz）：SGM 配置探测（CAP0/CAP1/VERSION/CONF）
  未就绪前不启动新帧对（SOC_SPEC 7.3 "或 SGM 配置未就绪，均视为忙"）。
- `soc_frame_mgr` 增加输出 `cand_valid_o`（= 内部 `cand_valid`），顶层 2FF 到 100 MHz 后接
  STATUS bit10 `candidate`（此前固定 0）。
- STATUS `busy` 增加 `rect_busy_c`（原为 br_busy | fill_busy | in_dma_busy）。
- 其余逻辑不变；重新 compile→synth→PnR→timing→bitstream 验证（§7.12）。

### 2.22 验证修复（v0.13，2026-12-22）：P1 cocotb 单元仿真发现并修复 4 个缺陷

P1 阶段按 `SIM_PLAN.md` v2.1 用 **cocotb 2.1.0 + Icarus Verilog 12.0** 完成 9 个外围单模块测试（P1-01…P1-09：71 个 testcase、1054 条 `CHECK … PASS` / 0 FAIL；`hw/soc/sim/cocotb/results_cocotb_p1.txt` 9/9 PASS + `gate_p1: PASS`；报告 `hw/soc/sim/reports/P1_UNIT_REPORT.md`，独立审计 `VERIFICATION_AUDIT.md`，环境 `P0_ENV_REPORT.md`）。仿真发现 4 个真实 RTL 缺陷，经 A0 确认后修复并回归（修复前证据快照 `hw/soc/sim/reports/p1_pre_fix_v0p12_logs/` 与各 `p1_*/BUG.md`）：

- **`soc_frame_mgr.sv`（FIX-01，高）**：显示每帧 `disp_acq` 重新 acquire 同一 latest 槽（`dhold==latest`；60 Hz 显示 vs 30 fps 相机时是常态）时，释放 `ref<=ref-1` 与 acquire `ref<=ref+1` 两条非阻塞赋值同拍读旧值、后写覆盖 → `ref=old+1`（实测第 2 次 acquire 后 `ref1[0]=2`，应 1）；旧槽此后停 OLD ref=1、`alloc_ok=0` → 逐帧泄漏，4 槽后 `raw_starve`；pseudo `pref` 同理。**修复**：acquire 分支同槽重取时跳过 dec/inc（净 0），不同槽仍 −1/+1；L/R/pseudo 三路。**回归**：`p1_frame_mgr` 7 testcase/120 CHECK PASS（含 `test_rerelease_refcnt_fixed`、18 轮 `test_rerelease_acquire_stress`、`refcnt==holders` 不变量），旧 `tb_frame_mgr.sv` PASS。
- **`soc_cmd_shell.sv`（FIX-02，中；生成器 `tools/gen_cmd_shell.py`）**：`P_PARSE` 的 16-bit `parse_val` 回绕（守卫 `>6553` 在乘加前）→ `THRESH=65536..65539` 被接受为 `OK THRESH 0..3` 并改写 `window_ms`；65540+ 得 `ERR ARG` 而非文档的 `ERR RANGE`。**修复**：数字字符均合法；`parse_val<=1000` 才乘加（最大 10009，不溢出），`>1000` 后冻结；`P_APPLY` 照旧判 `>1000 → ERR RANGE` 且 `window_ms` 不变；仅非数字 `ERR ARG`。**回归**：`p1_uart_cmd` 11 testcase/245 CHECK PASS（65536/65539/65540/999999999/超长数字串 → ERR RANGE + window 保持 1000；非数字 → ERR ARG）。
- **`soc_cam_dma.sv`（FIX-03，中）**：帧进行中收到新 SOF（DVP FIFO 溢出丢旧 EOF 时可达）时 `D_MARK` 直接跳 `D_AW`：新帧绕过 `alloc_req/alloc_ok`；且同拍更新 `seq_q/slot_q`，`ev_bad` 携带新 seq/slot → frame_mgr 释放错槽：旧 FILL 槽泄漏、未分配槽被写并 READY。**修复**：`D_MARK` 遇新 SOF 先以旧 seq/slot 发 `ev_bad`（同拍不改 seq/slot），新增 `D_SOF2ALLOC` 装入新 SOF 的 seq/slot 后走 `D_ALLOC`（被拒 → `D_DROP` → `ev_starve`）；`D_DROP` 遇新 SOF 亦重同步。顺带把 `soc_dvp_capture.sv` 的 overflow 注释由 bit0 改为 **bit1（data[53]）=0x02**（仅注释，RTL 行为/消费者一致）。**回归**：`p1_cam_dma` 6 testcase/190 CHECK PASS（请求 (6,2)granted → (7,3)granted、`ev_bad` 拍 cur_seq/cur_slot=旧 6/2、旧槽 FREE、新槽 READY 无泄漏、拒绝/重同步变体），旧 `tb_cam_dma.sv` PASS。
- **`soc_display_fetch.sv`（FIX-04，中）**：每行 3×512B INCR（ARLEN=15）在 `row%16∈{3,9,15}` 跨 4KB 地址边界（全帧 **270/4320** 突发越界，如 0x0F00/0x400F00/0x2F00），违反 AMBA AXI4 “burst must not cross 4KB”。**修复**：每行改 5×256B INCR（`ARLEN=7`，地址 `base+row*1280+idx*256`，256B 对齐永不跨 4KB）；`burst_idx[2:0]`(0..4)、`beat_in_burst[2:0]`(0..7)、`beat_no=burst*8+beat`(0..39)；数据顺序/linebuf 地址/ready_tog 不变。**回归**：`p1_display` 4 testcase/80 CHECK PASS，**0/7200 跨界**、7200 AR/57600 beats/7200 RLAST、像素/TMDS 与修前逐位一致，旧 `tb_display.sv` PASS。

文档/设计观察（未改行为）：`soc_cam_dma` 对 EOF 坏帧是“数据 beat 已流式写入槽、不发布”（`ev_bad`、`ev_good=0`、frame_seq/slot 不变、槽由 frame_mgr 释放），零写入只在 alloc 被拒时——计划文字已按此澄清；`threshold_ms==0` 注释改为 “drop older pending”（实现与普通越窗一致）；`soc_dvp_capture` overflow 位注释修正。其余 `p1_uart_cmd/BUG.md` 的 RTL-vs-文档记录（`MON=`、`\r` 终止、CLRSTAT 不清 `last_dt_ms`、ABORT 计数等）保留为待统一项。详见 `P1_UNIT_REPORT.md` §5/§7。

### 2.23 P2/S0（2026-12-22）：DDR3 控制器 IP 单独仿真 = S0 NO-GO（ENCRYPTED_IP），无 RTL 改动

- 按 SIM_PLAN v2.1 §6 执行 P2/S0：**HMIC_S v1.16a `ipcore/ddr3_std` 的 `rtl/` 92 文件中 88 个是 IEEE-1735 加密 `.vp`**（`mcdq` 控制器含 AXI4 从接口全部加密、ddrphy 软逻辑也加密；明文仅 `ddr3_std.v`/`ddr3_std_ddrphy_top.v` wrapper、`rtl/ips2l_rst_sync_v1_3.v`、`rtl/pll/*.v`）。iverilog 12.0 编译 `.vp:11 syntax error`；Verilator 5.020 `%Error-BADSTDPRAGMA`/`PROTECTED…skipped`；cocotb 2.1.0 + icarus 与 cocotb + Verilator 后端（118 sources 真实构建）均失败归类 `ENCRYPTED_IP`，**tests_run=0**；ModelSim 2020.4 `vlog -sv` 可编译 rtl/sim_lib 加密 `.vp`（0 errors；早先未加 `-sv` 的报错是调用错误）、`vsim` 无 `qhsimvl/msimhdlsim` license（过期）；**按用户提示复核 `sim_lib` 仿真版 + PDS 编译库流程（参考 PGL50H Behave_simulation）**：`vlog -sv` 成功，**Verilator 迁移不可行**（Verilator 5.020 对 86/86 个 `sim_lib` `.vp` 报 `PROTECTED` skipped → 无 top 模块；PDS Compile Simulation Libraries 仅 ModelSim/Questa/Univista，无 Verilator 输出）；本机未见 v1.16a `sim_lib`；详见 `reports/p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`；PDS 后综合 `test_ddr_syn.vm` 仍实例化加密 `ips2l_mcdq_wrapper_v1_9`/`ips2l_ddrphy_*` 黑盒，不能门级仿真；UG §2.3.3 仅 ModelSim/VCS 流程。
- 结果：**S0 NO-GO；A1–A15 未实测（BLOCKED）；Gate G2 BLOCKED**。按 §6.2 S0-4 降级：P3/P4 用 `MEM=AXI_RAM`；IP 行为验证后置到有授权仿真器/解密源或上板。**没有实测缺陷结论**（未跑过）。
- 产出（无 RTL 修改）：`hw/soc/sim/reports/DDR3_AXI4_REPORT.md`（验收报告：S0 + 文档/静态行为特征 + A1–A15 状态 + LIM-01…LIM-11 + SoC 兼容性静态评估 + 形式化结果 + 后续）；`reports/p2_s0/{S0_FEASIBILITY.md,DDR3_IP_BEHAVIOR_DOC.md,FORMAL_REPORT.md,日志}`；`p2_refs/UG042003_HMIC_S_IP.txt`；`cocotb/p2_ddr3/{run.py,tb_ddr3_top.sv,test_ddr3_axi.py,README.md}`（S0 runner + 未运行 TB 骨架）。形式化（Yosys 0.33 + yosys-smtbmc + z3 4.8.12）：明文 wrapper 连接 125/125 条 SAT 证明 + 5/5 负向对照被拒 + `ips2l_rst_sync_v1_3` BMC16/时序归纳 PASS——仅 wrapper 连接与复位同步，**不证明 IP 内 AXI 行为**（加密 `.vp` Yosys 无法解析）。
- 重点待实测：**LIM-02** —— UG 表 2-15 注要求 `axi_rready` 在 `axi_rvalid` 有效时一直拉高，而 `soc_display_fetch` 在同一 ARLEN=7 读 burst 内每收 1 beat 后于 `F_PUSH` 拉低 rready 约 4 拍 → 潜在冲突（未实测，不当作 IP 缺陷）；此外 LIM-01（AXI4 子集、缺 lock/cache/prot/qos/region/user）、LIM-03（仅 INCR）、LIM-04（UG §2.8.1 burst 公式疑点）、LIM-05（Column Address Rounding 回绕）、LIM-06（IP v1.16a 比 UG V1.15 新）、LIM-07（outstanding/乱序/错误响应未文档化）等详见报告 §4。

### 2.24 P2 晚更新（2026-12-22 晚，最终）：ModelSim license 恢复 → 实测通过（仍无 RTL 改动）

- ModelSim 2020.4（license 恢复）按 IP 自带 `sim_file_list.f`（GTP 源改指本机 PDS 2025.2）编译成功（`vlog -sv`，Errors 0/Warnings 0），自有 TB `p2_ddr3/modelsim/tb_p2_ddr3.sv` + 2×Micron DDR3 x16 模型完成初始化（`ddr_init_done` @240.681 µs）并行 A1–A14 主要行为测试：**26 条 CHECK 全 PASS / errors=0**（`sim_tb_p2_full.log`：`errors=0 checks=25` + A12 手工行；Warnings 72 为 vendor 模型时序/端口告警）。关键：LEN 0..127 全 PASS、WSTRB 部分/全0 PASS、跨4KB 线性 PASS（未见列回绕）、**RREADY 可中途拉低仍正确**（stall16 / 周期 1-on-4-off；rvalid 保持）→ LIM-02 冲突未出现、W-before-AW PASS、B/R 背压 PASS、2 笔 outstanding 读保序 PASS、0x3FFFFFE0 PASS、128-beat 写 1328 ns=3084 MB/s / 读 1360 ns=3011 MB/s。
- 两个必须的调用选项：`vlog -sv`（不加则 protected region 语法错）；`vsim -voptargs="+acc"`（默认 vopt 下 GTP_GPLL 报 vsim-8630 Infinity 卡死，+acc 正常）。
- edge run（`tb_p2_ddr3_edge.sv`：`EDGE_DONE errors=0 checks=2`，Errors 0/Warnings 72）：E1 len=255 8KB 跨 4KB **PASS**；A11 16 次伪随机 **PASS**；**A3：FIXED/WRAP/RSVD 都被接受并按 INCR 线性执行（OKAY 响应、不报错）**；**A4：size=4 只写低 128 bit、非对齐 size=5 写入异常但不报错（非法用法）**。
- 未测：A15 interconnect、错误响应、运行中复位、APB。报告 `hw/soc/sim/reports/DDR3_AXI4_REPORT.md` 已重写为实测版；旧版存档 `p2_s0/DDR3_AXI4_REPORT_v1_S0_NOGO_archived.md`；复现 `p2_ddr3/modelsim/README.md`。

## 3. 现有 RTL 与目标的差距
## 3. 现有 RTL 与目标的差距

- 当前根目录 `RTL/sgm_top.sv` 等是标准 AXI4-Full 64-bit + AXI-Lite 的旧四路径源；`pango/rtl` 是已在旧 PGL50H/PDS 2025.2 收敛过的另一条部署支线，默认 D=64，但其顶层 AXI-Lite 逐像素数据流不是 SoC 所需的 AXI4-Full 从口。本轮已把 `pango/rtl` 原样复制并在 PG2L200H 独立评估工程实例化（§2.5，仅验证核心本身）；根目录带 AXI4-Full 的版本尚未移植，且任何一条都还没有接入新 DDR/摄像头完整SoC顶层。
- 迁移基线已改为 D=64 四路径原版：不再创建两路径 RTL/两路径黄金；应恢复并用已经冻结的四路径 MATLAB/RTL 测试作为数值回归。
- 完整 SoC 的 `dvp_capture`、`ov5640_init_ctrl`、`rectification_engine`、`flash_param_loader`、双路输入/输出 DMA、伪彩色/HDMI 叠加、UART 命令解析、缓冲所有权与标准 AXI4 DDR 仲裁器仍只有旧参考或规格，并未完成新板集成。新标准 IP 解决了 DDR 侧接口能力，但不存在可直接把旧简化 AXI 例程“一行替换”为标准 IP 的兼容层；顶层必须按 §2.2 的标准通道重新接线。
- **不能照抄旧例程复位**：其 `cfg_clk` 生成复位直接跨到像素/TMDS/DDR 域，已在 PDS 2025.2 报告时序违例。新设计需按域复位同步（至少异步置位、同步释放）。

## 4. 开发板关键硬件事实

- 时钟：27 MHz 单端 `D18`；125 MHz 差分 DDR 参考 `N3/N2`；手册另列扩展 27 MHz 输入 `E17`。无板载 50 MHz 晶振。
- DDR3：2×4 Gbit x16 = 8 Gbit = 1 GiB，总宽32 bit，最高1066 Mbps；本 IP 取1000 Mbps。板级实际引脚必须使用工作参考 FDC/手册，不使用旧版 IDF 模板 PAD。
- Flash：两片 W25Q128JV 等效各16 MiB、合计32 MiB（最大QSPI x8）；旧规格“至少16兼容32”容量仍可，但逻辑 LUT/参数分区与实际比特流占用（新板上版参考 `.sbit`约8.76 MiB，超过旧4 MiB保留区）尚未重新规划，首阶段不依赖 Flash 加载。
- HDMI 输入：MS7200→FPGA并行24bit；HDMI输出：**FPGA GTP_OSERDES/TMDS 直出**，引脚 `N21/N22` 时钟、`N23/N24,P23/P24,R25/P25` 数据对；没有可证实的 MS7210 并行RGB发送通路。旧 MS7210 初始化代码只是例程残留。
- UART：FPGA RXD `B24`、TXD `C24`，CP2102经USB Type-C；例程未使用UART，需要自行接入。

## 5. 双摄 J26 引脚映射与 MES50HP 电平矛盾

用户改为 J26，并沿用 MES50HP 40pin 的脚号映射。已生成：

- [constraints/camera_j26_pinmap.csv](constraints/camera_j26_pinmap.csv)：28个相机信号及6个空闲脚、J26脚号、PG2L200H LOC、方向；
- [constraints/camera_j26_mes50hp_levels.fdc](constraints/camera_j26_mes50hp_levels.fdc)：按 MES50HP 原 PCF/FDC **逐属性照录**的电平/位置/方向片段，28个信号，FDC 与 CSV 自动对照0差异。

映射摘要（完整见CSV）：

| 信号 | MES50HP/J26脚 | PG2L200H LOC | 旧板 IOSTANDARD |
|---|---:|---|---|
| cmr_1_pclk / href / vref | 18 / 9 / 17 | AA20 / AF20 / AB20 | LVCMOS33 |
| cmr_1_din[7:0] | 3,10,13,14,7,5,8,11 | AC23,AF19,AF18,AE18,AD24,AD26,AD23,AE20 | **LVCMOS12** |
| cmr_1_i2c_scl / sda / rst | 6 / 4 / 12 | AD25 / AC22 / AD20 | LVCMOS33 |
| cmr_2_pclk / href / vref | 32 / 33 / 34 | AC19 / AE21 / AD21 | LVCMOS33 |
| cmr_2_din[7:0] | 21,22,24,25,26,27,29,31 | AC16,AB16,W14,AE26,AE25,AF25,AF23,AD19 | **LVCMOS12** |
| cmr_2_i2c_scl / sda / rst | 23 / 20 / 35 | W15 / AC17 / AF22 | LVCMOS33 |

**发现的原资料现象（未静默修正）：** `Reference_project/PGL50H/constrain/timing/OV_DDR_HDMI_v_2_0.fdc` 第718–797行中，两路 `din[7:0]` 全部写的是 `PAP_IO_VCCIO=3.3` + `PAP_IO_STANDARD=LVCMOS12`；pclk/href/vref、I2C、rst才写 LVCMOS33。旧 PCF 同样如此。已进一步核对，这不是孤立的复制错误：

1. 更早的官方例程 `Reference_project/PGL50H/HDMI_DDR3_OV5640/.../hdmi_ddr_ov5640_top.fdc` 同样对16个相机数据输入写3.3/LVCMOS12；旧 PDS 2022.1 build 99559 生成的 `hdmi_ddr_ov5640_top.pcf` 仍保留该组合，且有实际生成的 `.sbit` 与时序报告 `All Constraints Met`。所以它在旧 PGL50H 工具链里是**确实被接受并生成了比特流**的配置，而不只是未使用的模板笔误。
2. `PAP_IO_VCCIO` 表示所在 Bank 的供电电压，`PAP_IO_STANDARD` 选择IO缓冲类型/阈值——两者不是一个字段。Pango 安装的官方器件表 `arch/vendor/pango/logos/common_25/tile_based/valence/parts/pgl50h/io_standard/iostandards.txt` 对旧 PGL50H 写的是 `LVCMOS12  OVCCO=1.2  IVCCO=N/R`；旧件的IO输入缓冲可能允许3.3V Bank里选择LVCMOS12输入阈值（仅输入，不输出）。但表里的 `N/R` 没有进一步解释，资料也没有设计说明为什么只对数据脚这样选（可能是为了适配模块电平/输入阈值/信号完整性，也可能是遗留做法）。能生成比特流不等于电气特性已被验证。
3. 目标 PG2L200H 的官方器件表不同：`arch/vendor/pango/logos2/common/tile_based/valence/parts/pg2l200h/io_standard/iostandards.txt` 明确写 `LVCMOS12  OVCCO=1.2  IVCCO=1.2`（LVCMOS33为3.3/3.3），即 Logos2 的该标准对应1.2V供电/电平，不能直接假定兼容旧件3.3V Bank上的输入配置。
4. J26全部属于同一 L7 Bank，不能用“不同Bank分别供3.3/1.2V”来复现旧板；盘古MINI手册给 L7 的可调供电选项也是3.3V或VADJ(2.5/1.8V)，并未列1.2V。因此 MES50HP 的字面属性不能未经核实直接搬到 PG2L200H。

结论：这更像**旧 PGL50H 历史约束的器件/电平相关做法（或遗留风险）遇到新 Logos2 芯片后不再成立**，不是新的 DDR/IP 或引脚映射出错。当前 FDC 片段只是“MES50HP字面兼容候选”，**未通过PG2L200H约束检查/未做电平签核，不应直接上摄像头**。

**后续新增资料已解释硬件电平（2026-12-22）：** 已读 [DOUBLE-DVP-OV5640-1113.pdf](../Reference_doc/DOUBLE-DVP-OV5640-1113.pdf) 与 [OV5640应用指南](../Reference_doc/OV5640_AF_Imaging_Module_Application_Guide_(DVP_Interface).pdf)。模组从J17 pin39/40的3.3 V经RT9011产生1.5 V与2.8 V；**AVDD/DOVDD/AFVCC均2.8 V，只有DVDD数字核心为1.5 V**。I2C由1.5 kΩ上拉到2.8 V，XCLK由模组自己的3.3 V 24 MHz晶振产生，PWDN硬件下拉。故旧MES接口实际是FPGA Bank2 3.3 V接收传感器2.8 V DVP；旧数据LVCMOS12是低输入阈值，不是1.2 V IO。新板建议及电源/复位注意项见 [CAMERA_MODULE_INTERFACE.md](CAMERA_MODULE_INTERFACE.md)。原字面FDC仅保留为历史对照，不应作为最终J26约束。

另外旧 MES50HP FDC 对两路 pclk 约束约 50.4 MHz（period 19.841 ns，波形0..9.921 ns，uncertainty 0.2 ns），这是旧板的时序假设，未直接写入新FDC；实际相机 PCLK 频率需由传感器配置和实测确定。

## 6. 逐项状态与下一步

| 工作项 | 状态 |
|---|---|
| PDS2025.2 识别 PG2L200H-6-FBB676 并重建参考例程 | 完成（含比特流；时序未收敛） |
| 找到并安装/解包 v1.16a HMIC_S 模型 | 完成，未修改安装目录 |
| GUI 生成 Standard AXI4 HMIC_S，设置并保存 IDF | 完成，0 error/0 warning |
| 新 IP 的 PG2L200H 生成引脚与板级参考 FDC 一致 | 完成，117 LOC 全匹配 |
| 新 IP 官方示例 PDS compile | 通过 |
| 新 IP 官方示例完整布局布线/时序/比特流 | **通过**：All Constraints Met，已生成 `.sbit`；未上板 |
| 四路径 D=64 SGM 移植到 PG2L200H | 既有 `sgm_axil_top` 部署RTL在独立评估工程综合、布局、布线、时序均通过（100/62.5MHz，All Constraints Met）；已接入第一版 SoC 平台顶层（见§2.8） |
| 新 PLL（100/62.5 与 148.5/742.5） | 已生成并集成：`ip/soc_pll_sys` 与 `ip/soc_pll_disp`；100/62.5 已在 `soc_top` 时序中以 158.55/69.36 MHz 估算通过；显示 PLL 无负载、未签核显示 |
| 整机平台顶层 `soc_top` v0.13（P1 缺陷修复后，当前） | compile/synth/PnR/bitstream exit 0（21m30s）；Setup/Hold/Recovery/Removal/MPW 全过，**唯一违例 = OSERDES OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198 ns，8 endpoints）→ `Some Constraints Violated`**；综合 LUT 40,720 / FF 43,269 / DRM 111.5；PnR CLMA 10,825、FF 43,376、LUT 47,243（30%）、IO 117；**P1 cocotb 9/9 目录 PASS（71 testcase/1054 CHECK）**、旧 9 个 iverilog TB PASS；工程 `hw/soc/build/soc_top/soc_top.pds` 可手动打开（§7.13、§2.22）；残留：P2/P3/P4、P0 遗留（PDS simlib/Verilator/S-1）、真实 QSPI 读口、ABORT 强制中止、上板 |
| 整机平台顶层 `soc_top` v0.12（历史） | compile/synth/PnR/bitstream exit 0（19m11s）；Setup/Hold/Recovery/Removal/MPW 全过，**唯一违例 = OSERDES OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198 ns，8 endpoints）→ `Some Constraints Violated`**；综合 LUT 40,716 / FF 43,270 / DRM 111.5；PnR CLMA 10,747、FF 43,377、LUT 47,236（30%）、IO 117；9 个单元仿真 PASS；工程 `hw/soc/build/soc_top/soc_top.pds` 可手动打开（§7.12）；残留：真实 QSPI 读口、ABORT 强制中止、整机仿真、上板 |
| 摄像头 DVP 采集/SCCB 初始化（J26） | v0.4 已接入 `soc_top`：两个 `soc_ov5640_init`+`soc_sccb_wr`+254 项表、两个 `soc_dvp_capture`、264-bit×32 异步 FIFO、两个 `soc_cam_dma`（m5/m6）、28 个相机端口与已批准 FDC、pclk 14ns 时钟与异步组；PnR 全部过（cam 时钟 setup +2.3/+2.3）但**未上板/未仿真**；v0.5 起槽位由帧管理器分配/回收（§2.14） |
| 1080p60 TMDS 输出（148.5/742.5 MHz PLL、时序、TMDS位宽/串行器） | 已接入 `soc_top` v0.3：时序/取数/行缓冲/区域流水/TMDS 编码/OSERDES/8 个 TMDS 引脚 LOC/显示时钟约束均已实现并通过 PnR（§2.12、§7.4）；**残留 OSERDES OCLK/SERCLK skew 违例，未做功能仿真/上板** |
| 校正/伪彩/UART 命令壳/STATS | 已完成 RTL 并接入 `soc_top`（§2.9–§2.11）；独立探针与整机 PnR 证据见§7.3；未做功能仿真 |
| 帧缓冲所有权/帧对窗口 | v0.5 已实现 `soc_frame_mgr`：4 槽 FREE/FILL/READY/OLD + refcnt + seq + timestamp_ms、pending/candidate、drop_superseded/drop_busy/rej_window/paired/raw_starve、`soc_ms_tick`、125MHz 计算定序器（§2.14）；未做 ABORT 清候选/终止、PSEUDO 三缓冲、显示随槽切换 |
| Flash 参数加载 / LUT CRC / lut_valid / 完整 SoC 仿真与上板 | 未做；LUT 仍为全 0（无相机时校验后的实际 LUT 未加载）；显示仍固定读 RAW slot0 与 PSEUDO slot0 |

后续（v0.12 集成完成之后，硬件/上板阶段）：① 确认真实 QSPI flash 用户访问方式并用真实 flash 读口替换 soc_lut_preload_src（接口不变）；② ABORT 向 SGM 写 CTRL.ABORT 并中止在途（现为排空丢弃语义）；③ 上板验证（相机字节序/vref/PCLK，742.5MHz OSERDES 相位余量，OSERDES skew 检查残留）；④ 整机级仿真（DDR 模型可用时）。当前 v0.12 报告仍为 `Some Constraints Violated`（仅 skew），功能验证/上板按约定后置。

## 7. 最新状态

### 7.1 互联/DMA路线更新（用户指示）

用户明确允许仲裁互联和DMA参考开源项目或现成IP，不必重新造轮子。本机PDS安装的IP库只有HMIC_S/PCIE/调试及基础PLL/RAM等，没有可用的AXI Interconnect/DMA；因此已从GitHub获取并固定MIT许可的 `alexforencich/verilog-axi`：

- 本地：[third_party/verilog-axi](third_party/verilog-axi)，commit `516bd5dadc3365b7f9e225d2af8fe0b8d804fe53`，来源与用途见 [third_party/README.md](third_party/README.md)；
- 候选模块：`axi_interconnect`/`axi_crossbar`（多主仲裁与地址映射）、`axi_adapter`（位宽/协议适配）、`axi_register`（时序隔离）、`axi_dma`/`axi_cdma`（块搬移）；
- 已完成PDS 2025.2兼容性编译探针：`hw/axi_lib_probe/build/axi_lib_probe.pds`（编译日志`compile.log`）分析全部 `rtl/*.v`，以`axi_interconnect`为探针顶层，`Process "Compile" done.`/`AXI_LIB_COMPILE_OK`、0错误。首次发现ADS按Verilog解析`.v`会报`Verilog-4304: $error ... Enable SystemVerilog features first`；在工程fileset显式设置`verilog_standard {SystemVerilog}`后通过。该探针仅compile，不含综合/布局布线，也尚未接入实际SoC顶层；后续添加这些开源模块时必须保持SystemVerilog模式。
- 尚未接入PDS顶层或做综合/时序验证。自有逻辑将主要保留相机DVP打包、校正访问、SGM逐像素流适配、伪彩/叠加与协议控制；标准总线传输尽量复用成熟开源组件。

截至 2026-12-22 01:10：平台/工具链与算法核心移植两项均有进展。

- 用户提供的 HMIC_S v1.16a 已生成 Standard AXI4 IP；官方 BIST 示例 PDS 2025.2 全流程、All Constraints Met、比特流通过；未上板。
- 既有四路径D=64 `sgm_axil_top` 部署RTL已复制到目标工程并新建PG2L200H评估工程：综合+布局+布线+时序 All Constraints Met（100MHz aclk/62.5MHz sgm_clk），但无板级I/O位置，故无可用比特流，未接新DDR。
- 用户已选择按FZ公开实板工程的电气属性；活动J26约束 [camera_j26_pg2l200h.fdc](constraints/camera_j26_pg2l200h.fdc) 已生成，仅用了FZ的电气属性，所有位置来自盘古MINI J26；RTL采集/初始化/上板未做。
- 仍**未**完成：D64核心与Standard AXI DDR之间的SoC DMA/仲裁、双摄采集、校正、UART/Flash、1080p60 TMDS输出与整机集成。不能把官方BIST比特流或核心评估数据库当最终产品。

### 7.2 第一版整机平台 `soc_top` 完成（2026-12-22 02:05）

在上述基础上已完成：

- 两个新 PLL 通过 `ip_generate -re-custom`（v1.8 IDF 模板）生成成功：`soc_pll_sys` 125→100/62.5 MHz，
  `soc_pll_disp` 27→148.5/742.5 MHz，均 `Done: 0 error(s), 0 warning(s)`；详见§2.7。
- 新建并跑通第一版 SoC 平台顶层 `soc_top`（[工程](hw/soc/build/soc_top/soc_top.pds)）：
  HMIC_S v1.16a Standard AXI4 DDR3 + 两个 PLL + D=64 四路径 `sgm_axil_top` + verilog-axi
  `axi_interconnect`（2 master→1 DDR slave，256-bit/30-bit/ID8）+ AXI-Lite 流桥 + 两片异步 FIFO；
  真正作业的两个 AXI4 master 是 DDR 清零初始化主设备与 SGM 输入 DMA。详见§2.8。
- **真实构建结果**：compile exit 0；synth exit 0（LUT 28,972；FF 20,463；DRM 73.0；APM 2.00）；
  PnR 全流程（含 bitstream）exit 0，约 13 分 40 秒；时序报告 `Design Summary : All Constraints Met.`；
  `soc_aclk100` 100 MHz 估 158.55 MHz（WNS +3.693 ns），`soc_sgm_clk` 62.5 MHz 估 69.36 MHz
  （WNS +1.583 ns），`ddrphy_sysclk` 125 MHz 估 142.35 MHz（WNS +0.975 ns）；时序报告
  [soc_top.rtr](hw/soc/build/soc_top/prj_tasks/pnr_1/report_timing/soc_top.rtr)；
  bitstream [soc_top.sbit](hw/soc/build/soc_top/prj_tasks/pnr_1/generate_bitstream/soc_top.sbit)
  （9,188,552 B，sha256 `f6de6f1e...c2f0f5`，未上板）。
- 文档：[hw/soc/README.md](hw/soc/README.md) 记录目录、时钟/复位表、上电自动流程、重建命令与 PLL 生成方法；
  约束 [soc_top_pg2l200h.fdc](hw/soc/constraints/soc_top_pg2l200h.fdc) 在官方 BIST 引脚/时钟基础上
  增加 `soc_aclk100`/`soc_sgm_clk` 生成时钟与 `ddrphy_sysclk/soc_aclk100/soc_sgm_clk` 异步时钟组。

**v0.1 时的未完成项（后来在 v0.2 中补齐了 UART/校正/伪彩，见 §2.9–§2.11、§7.3）**：当时未完成
UART 命令壳与统计/MON、J26 双摄 DVP 采集与 SCCB 初始化、校正引擎、伪彩 writer、帧缓冲所有权/帧对窗口、
Flash 参数加载、1080p60 时序生成/取数/TMDS/OSERDES 与 HDMI 板级 LOC、全系统功能仿真。
截至 v0.2 仍未完成的部分见 §7.3 末段。

### 7.3 第二版（v0.2）：UART 壳 + 校正 + 伪彩闭环，整机平台时序重新收敛（2026-12-22 04:22）

本版在 v0.1 基础上接入三大块并完成全部 compile→synth→place→route→route_optimize→report_timing→
gen_bit_stream（exit 0）：

- **UART v1 命令壳/STATS**（§2.9）：`soc_cmd_shell.sv`（生成器 `tools/gen_cmd_shell.py`）+ `soc_stats.sv`，
  复用 `soc_uart_rx/tx/line_rx`；115200 8N1，PING/VERSION?/STATUS?/STATS?/CLRSTAT/THRESH?/THRESH=<n>/
  START/STOP/ABORT/MON=<0|1>/HELP + 1000 ms `$STAT`；控制域复位不等 DDR init。
- **校正引擎**（§2.10）：`soc_rect_engine.sv`（AXI4 master2），单个共享引擎左/右目顺序；
  LUT 行缓冲 + 64 行灰度环（2×65536×8 DRM bank）+ Q4.3 floor/双线性/掩码写 CORR。
- **伪彩 writer**（§2.11）：`soc_pseudo_writer.sv`（AXI4 master3），读 CORR 掩码行 + 消费 64-bit
  SGM 结果 FIFO + JET32 + 16px/256-bit beat + 8-beat INCR burst 写 PSEUDO（固定 slot 0）。
- 顶层 `soc_top` 的 AXI4 互连 `axi_interconnect` 改为 **S_COUNT=4**（fill / sgm_in_dma / rect /
  pseudo_writer），1 DDR slave，256-bit / 30-bit / ID8。

**失败与修复记录（真实日志保留）：**

1. 接入 rect 第一版：m2 写通道 AW/W 打包误接常 0（rect 的写数据路径被综合剪掉，DRM 仍 73.0），
   且 `soc_aclk100` WNS −0.078 ns；修复打包 + 命令译码先寄存（`report_timing_rect_m2bug_violated.rtr`）。
2. 加 rect（全通道）+ 伪彩 v1：`ddrphy_sysclk` WNS −3.772 ns（299 endpoints，rect 的
   DRM→APM×2→gray_acc 路径）、`soc_aclk100` −0.427 ns（cmd 译码 `pend_len→dec_q`）、
   `soc_sgm_clk` −0.059 ns（`pds2025_pnr_pseudo.log` 为据）；修复：rect 流水（g 寄存/权重/乘积/
   部分和逐拍）、cmd 译码拆 `match_kind`+`decode_kind` 两拍、async FIFO 存储器写加一级寄存。
3. 修复后再 PnR：`soc_aclk100` +0.766、`soc_sgm_clk` +1.337 已过；`ddrphy_sysclk` 仍
   WNS −0.328 ns（2 条伪彩 `rbin→wbuf` 路径 + 1 条 DDR IP 内部 wdata_align 路径）；伪彩改为
   FIFO 字先寄 `d_q` + 掩码改移位寄存器后，剩 `u_rect` 两条 `APM cascade→gray_wdata` WNS −0.119 ns
   （`report_timing_timingfix1_violated.rtr` 与 `pds2025_pnr_pseudofix.log` 内的 Performance Summary 有据；
   `pds2025_pnr_pseudofix.log` 记为 −0.119 版的 PnR 日志）。
4. 把 rect 双线性求和再拆一级（`R_CALC2` 寄存 slo/shi 部分和，`R_CALC3` 最终和+选通+累加）→ 最终通过。

**v0.2 最终证据（PDS 2025.2 build 211867，全部 exit 0）：**

- 工程：[soc_top.pds](hw/soc/build/soc_top/soc_top.pds)；脚本 [build_soc_top.tcl](hw/soc/build/build_soc_top.tcl)。
- compile `compile_rectsum.log` → `SOC_TOP_COMPILE_OK`；综合（`pds2025_pnr_rectsum.log`）：
  **LUT 34,413 / 159,800（21.54%）、FF 32,249 / 319,600（10.09%）、DRM 105.5 / 415（25.42%）、
  APM 8.00 / 740（1.08%）**。
- PnR 日志 [pds2025_pnr_rectsum.log](hw/soc/build/soc_top/pds2025_pnr_rectsum.log)（另存
  `pds2025_pnr_v0p2_allmet.log`）：compile→bitstream **17 分 34 秒**，`Process "Generate Bitstream" done.`。
- 时序报告 [report_timing_v0p2_allmet.rtr](hw/soc/build/soc_top/report_timing_v0p2_allmet.rtr)
  （= `prj_tasks/pnr_1/report_timing/soc_top.rtr`）：**`Design Summary : All Constraints Met.`**
  - `ddrphy_sysclk`（DDR 用户/互连 125 MHz）：估 **133.2445 MHz**，WNS **+0.495 ns**，WHS +0.058 ns；
  - `soc_aclk100`（SGM AXI-Lite 100 MHz）：估 **105.3297 MHz**，WNS **+0.506 ns**，WHS +0.166 ns；
  - `soc_sgm_clk`（SGM 核心 62.5 MHz）：估 **68.7380 MHz**，WNS **+1.452 ns**，WHS +0.097 ns；
  - `rst_clk`：估 293.08 MHz；`phy_dq_sysclk_0/1 ↔ ddrphy_sysclk` 跨域均正裕量；
  - 所有慢/快角 setup/hold/recovery/removal 汇总 0 failing endpoints。
- PnR 后利用率（`place_route/run_route_optimize.log`）：CLMA 8,278/30,075（28%）、FF 24,171+8,180=**32,351**、
  LUT 29,003+9,712=**38,715（25%）**、IO 81/400、APM(grid) 4/370（APM 8/740）、
  DRM(grid) 107/415（26%；DRM36K 86/415、DRM18K 39/830）、GPLL 4/10。
- 比特流 [soc_top.sbit](hw/soc/build/soc_top/prj_tasks/pnr_1/generate_bitstream/soc_top.sbit)
  （另存 `soc_top_v0p2.sbit`）9,188,552 B，SHA-256
  `c8e8dc0a5abad7bcca585861533884d18b9f3bc3830ef3f5f29426da2022068c`；未上板、未做功能仿真。

**v0.2 仍未完成（目标保持 active）**：J26 双摄 DVP 采集 + SCCB 初始化 + 相机引脚活动约束接入；
1080p60 时序生成、取数/叠加、TMDS 编码/OSERDES、HDMI 板级 LOC 与显示时序签核；Flash 参数加载与
LUT CRC；帧对窗口/缓冲所有权/compute sequencer（含 START/STOP/ABORT 的实际连线到 rect/SGM 启动、
多槽切换）；rxL/rxR/paired 等统计真实来源；全系统功能仿真与上板验证。当前 `soc_top` 是
“无相机整机数据/控制平台”，不能称规格意义上的完整整机交付。

### 7.4 第三版（v0.3）：HDMI 1080p60 显示子系统接入（2026-12-22 06:15）

本版在 v0.2 基础上加入完整显示输出子系统（§2.12）：1080p60 时序、显示取数 AXI4 master4（5-master
互连）、双缓冲行 RAM（6 个 DRM36K）、三区域像素流水（左右 raw + 伪彩）、TMDS 编码与 GTP_OSERDES
串行器、8 个 TMDS 板级引脚 LOC、新显示 PLL 的 148.5/742.5 MHz 生成时钟与异步组。顶层端口共 89 个
（原 81 + TMDS 8）。compile→synth→PnR→timing→bitstream 全部 exit 0。

**时序迭代记录（真实失败→修复，日志保留在 `hw/soc/build/soc_top/`）：**

1. `pds2025_pnr_display.log`（报告另存 `report_timing_display_violated.rtr`）首次接入显示：
   - 违例：`ddrphy_sysclk` WNS −0.062（`u_rect/x_q[6] → u_rect/line_b_2_upper/.../ADB0[14]`，LUT 行
     选择→坐标算术→DRM 读地址一条组合链）、`soc_aclk100` WNS −0.305/−0.133（`u_cmd_shell/
     line_q[63] → dec_q[23]/[22]`：THRESH 十进制 16 位 parse 链）、pix→tmds **Recovery** −1.355/−0.612
     及 **Removal** −0.223/−0.217（`u_rst_pix/sync[0] → .../OutputBuffer/OSR_IOLHR`：像素域复位接到
     742.5 MHz 串行器的 RST 异步端）、`Skew Summary` pix→tmds −0.274（`OCLKDIV → SERCLK` 8 endpoints）、
     以及 `sink_done_q` → `led[3]` 输出 −0.274、−0.198。显示两个时钟本身 setup 通过（pix 估 155.04 MHz
     +0.284，tmds 估 1012.57 MHz +0.359）。
   - 修复：① rect 增加 `R_PIX` 级（把 `ix_c/iy_c/fx_c/fy_c/valid_c` 寄存为 `ix_r/iy_r/fx_r/fy_r/
     valid_r`，`R_RD1/R_RD2` 地址和权重改用寄存器，打断 lutrow 选择→地址链）；② 命令壳 THRESH 解析
     改为逐位状态 `P_PARSE`（新增 `parse_idx/parse_val/parse_bad`、`parse_ch` 组合取字符；`decode_kind`
     kind=11 只置 `rk=RK_THRESH/is_thr`，不再调用 `parse_dec`；生成器 `tools/gen_cmd_shell.py` 同步
     修改后重新生成 `soc_cmd_shell.sv` 38,889 B）；③ TMDS `outputserdes` 的 RST 输入改由 `rgb2tmds.
     rstn_ser` 接常 1（RST=0 不活动，GRS_EN 配置复位），编码器/时序逻辑仍用 `rst_pix_n`；④ 新增专用
     `GTP_CLKBUFG u_disp_oclk_buf` 只驱动 OSERDES OCLKDIV（fanout 8）；⑤ `led[3]` 先打一拍。
2. `pds2025_pnr_dispfix.log` 第二次：**Setup/Hold/Recovery/Removal 全过**（ddr 136.184 MHz +0.657、
   aclk100 129.132 MHz +2.256、sgm 68.578 MHz +1.418、pix 161.891 MHz +0.557、tmds 1012.569 MHz
   +0.359、rst 296.033 MHz +4.622）；仅剩 `Skew Summary` pix→tmds −0.274（8 endpoints，slow）与
   `led[3]` 输出路径 −0.274。→ 追加 `set_false_path -to [get_ports {led[*] uart_txd}]`。
3. `set_clock_latency` 调查（已否决）：PDS 的 `set_clock_latency` 必须带 `-source`；它**替换**时钟源延迟
   （不是叠加），同时改变 actual skew 与工具推导的 required skew。`-source 0.554` → 报告 actual skew
   1.677、skew 违例 −1.397；`-source 2.100`（`pds2025_pnr_deskew2.log`）→ slow 角两方向 skew 恰好通过
   （tmds→pix +0.110 / pix→tmds +0.149），但 fast 角 tmds→pix −0.074（3 endpoints）→ 最终 **删除该约束**，
   不把约束层面的人为偏移当作时序收敛。
4. **最终 `pds2025_pnr_display_final.log`（报告 `report_timing_v0p3_display.rtr`）**：除 OSERDES 的
   OCLKDIV/SERCLK skew 检查外全部通过，`Design Summary : Some Constraints Violated.`：
   - `Skew Summary (Slow Corner)`：`soc_pix_clk148m5 → soc_tmds_clk742m5` WNS **−0.274 ns**，TNS −2.192，
     8 failing endpoints（4 个 outputserdes 的 OCLK/SERCLK 检查，报文中列出 encoder[1]/[2]/clock）；
   - `Skew Summary (Fast Corner)`：同 8 endpoints WNS **−0.198 ns**，TNS −1.584；
   - 根因：post-route 时钟插入延迟 OCLKDIV 树 4.157 ns vs SERCLK 树 4.945 ns → actual skew 0.554 ns，
     `required skew 0.280 ns`；专用 OCLKDIV 缓冲后 OCLKDIV 仍为 4.157 ns（两棵树路由差仍在）。
     这是 GTP_OSERDES 原语级 OCLK/SERCLK skew 检查；PG2L200H 原厂 HDMI 参考工程本身也为
     `Some Constraints Violated`。**上板前必须验证 742.5 MHz 下 OCLKDIV/SERCLK 相位余量**
     （必要时换参考时钟方案/OSERDES 配置或由原厂确认）。FDC 中保留说明注释，不含任何掩盖性约束。
   - 其他：Setup/Hold（slow+fast）/Recovery/Removal/MPW 各表 0 failing；显示两时钟 setup 估
     pix **161.8909 MHz**（WNS +0.557）、tmds **1012.5694 MHz**（WNS +0.359）。

**v0.3 最终构建数据（PDS 2025.2 build 211867，全流程 exit 0，18 分 02 秒）：**

- 综合：LUT **35,603 / 159,800（22.28%）**、FF **34,380 / 319,600（10.76%）**、
  DRM **111.5 / 415（26.87%）**、APM 8.00 / 740（1.08%）。
- PnR 后：CLMA 8,678（29%）、FF 26,061+8,418=**34,479**、LUT 30,135+10,081=**40,216（26%）**、
  IO **89 / 400（23%）**、APM(grid) 4/370（APM 8/740）、DRM(grid) **112 / 415（27%）**
  （DRM36K 92/415、DRM18K 39/830）、GPLL 4/10。
- 时序（`report_timing_v0p3_display.rtr`）：setup WNS：ddrphy_sysclk **+0.657**（估 136.1841 MHz）、
  soc_aclk100 **+2.256**（129.1322）、soc_sgm_clk **+1.418**（68.5777）、soc_pix_clk148m5 **+0.557**
  （161.8909）、soc_tmds_clk742m5 **+0.359**（1012.5694）、rst_clk +4.622；hold slow 全部为正
  （ddr +0.046、aclk100 +0.167、sgm +0.141、pix +0.258）；Recovery/Removal/MPW 全部通过；
  **唯一违例 = 上述 OSERDES OCLK/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints）**。
- 比特流 `soc_top.sbit`（另存 `soc_top_v0p3.sbit`）9,188,552 B，SHA-256
  `ef9236311ebeb047bbcb15e10359a33ee5b6418b223e12e9ff0d5ad17335b325`（未上板）。
- 新增探针：`build/dcram_probe`（256×64 双时钟 RAM → 1 DRM36K，0 LUT/FF，compile/synth exit 0）。
- 中间/失败报告：`report_timing_display_violated.rtr`（首次显示接入）、第二次 dispfix 的 rtr 未单独另存（数据见本节与 `pds2025_pnr_dispfix.log`）；`pds2025_pnr_deskew2.log`（否决实验）。

**v0.3 仍未完成（目标保持 active）**：J26 双摄 DVP 采集 + SCCB 初始化 + 相机活动约束；Flash 参数加载/
LUT CRC/lut_valid；帧对窗口/缓冲所有权/compute sequencer（START/STOP/ABORT 尚未控制 rect/SGM；
固定 slot0）；rxL/rxR/paired 等统计真实来源；整机功能仿真与上板验证。显示链路已具备 RTL+板级引脚+
时序报告，但 **时序报告仍为 `Some Constraints Violated`（仅 OSERDES skew 检查）**，不是 All Constraints Met 的整机。

### 7.5 第四版（v0.4）：J26 双摄采集接入（2026-12-22 06:40）

在 v0.3 基础上接入双摄 SCCB 初始化、DVP 采集、异步 FIFO 与两路原始帧 DMA（§2.13）：顶层新增 28 个
相机端口（IO 89→117），工程加入已批准的 `constraints/camera_j26_pg2l200h.fdc` 作为第二约束文件，
互连升为 7-master（m5/m6 为写 master），pclk 域为两个独立 14 ns 时钟并加入异步组。
compile→synth→PnR→timing→bitstream 全部 exit 0（18 分 49 秒）。

- 综合：LUT **37,959 / 159,800（23.75%）**、FF **37,345 / 319,600（11.68%）**、
  DRM 111.5 / 415、APM 8.00 / 740。
- PnR 后：CLMA 9,317（31%）、FF 28,316+9,127=**37,443**、LUT 32,208+10,700=**42,908（27%）**、
  IO **117 / 400（30%）**、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10。
- 时序（`report_timing_v0p4_camera.rtr`）：Setup 全过：ddrphy_sysclk 136.5374 MHz（WNS +0.676）、
  soc_aclk100 125.7703（+2.049）、soc_sgm_clk 68.8610（+1.478）、soc_pix_clk148m5 165.8925（+0.706）、
  soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 264.8305（+4.224）、**cam1_pclk 80.8211（+1.627）**、
  **cam2_pclk 79.7639（+1.463）**；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES
  OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints，与 v0.3 同）**。
- 比特流 `soc_top_v0p4.sbit` 9,188,552 B，SHA-256
  `ee4bb46e64843feae9b183a18a2d6e8d8019a5b8cbbab3ef5865500bc0ecd180`；日志 `pds2025_pnr_v0p4_camera.log`。

### 7.6 第五版（v0.5）：原始帧槽所有权、帧对窗口、计算定序器（2026-12-22 07:05）

在 v0.4 基础上接入 `soc_frame_mgr`（4 槽所有权/引用计数/pending/candidate/窗口）、`soc_ms_tick`
（1 ms 时间戳）、`soc_event_sync`、125 MHz 计算定序器（按帧对重复执行 rect→SGM→pseudo），并把
rect 引擎/pseudo writer 的固定基址改成可选槽基址输入（§2.14）。原"上电一次性自动计算链"被逐帧对
定序器取代：上电先 fill CORR 清零，之后等待相机帧对（无相机时不触发计算）。compile→synth→PnR→
timing→bitstream 全部 exit 0（**21 分 39 秒**）。

- 综合：LUT **38,635 / 159,800（24.18%）**、FF **38,018 / 319,600（11.90%）**、
  DRM 111.5 / 415（26.87%）、APM 8.00 / 740。
- PnR 后：CLMA 9,486（32%）、FF 29,171+8,957=**38,128**、LUT 32,829+10,667=**43,496（28%）**、
  IO **117 / 400（30%）**、APM(grid) 4/370、DRM(grid) **113 / 415（28%）**、GPLL 4/10。
- 时序（`report_timing_v0p5_seq.rtr`）：Setup 全过：ddrphy_sysclk 136.4443 MHz（WNS +0.671）、
  soc_aclk100 125.0313（+2.002）、soc_sgm_clk 69.1037（+1.529）、soc_pix_clk148m5 155.4002（+0.299）、
  soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 277.4695（+4.396）、cam1_pclk 85.7706（+2.341）、
  cam2_pclk 85.5578（+2.312）；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES
  OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints）** → `Design Summary : Some
  Constraints Violated.`（与 v0.3/v0.4 同一原语级检查，未新增其它违例）。
- 比特流 `soc_top_v0p5.sbit` 9,188,552 B，SHA-256
  `92eb01c6ba99669d38feaefc11e56ebde5efd6b4d0be6890a64f64a25eb5ab7c`；日志 `pds2025_pnr_v0p5_seq.log`。

**截至 v0.5 仍未完成（目标 active）**：Flash 参数加载 / LUT CRC / lut_valid；ABORT 终止在途与清候选
（现仅计入 aborts）；PSEUDO 三缓冲与显示随帧对槽切换（现固定槽 0）；显示仍只读 RAW slot0 与 PSEUDO
slot0；功能仿真与上板验证（ModelSim vsim 无 license；vlog 只做过 tb_sccb 编译）；OSERDES skew 残留
需上板确认或原厂支持。整机工程与真实时序/资源报告已可 PDS 打开（`hw/soc/build/soc_top/soc_top.pds`），
但报告为 `Some Constraints Violated`，不能称最终整机完成。

### 7.7 第六版（v0.6）：显示槽跟随 + PSEUDO 三缓冲/引用计数（2026-12-22 07:29）

在 v0.5 基础上完成显示与缓冲所有权的联动（§2.15）：伪彩三槽（FREE/FILL/READY/OLD，`pfree` 取首个
可分配槽；`pseudo_avail` 为假不启动新帧对）；显示每帧起始 toggle→125 MHz `disp_acq`，帧管理器释放
旧显示引用并 acquire 最新 READY 的 RAW_L/RAW_R/PSEUDO 槽（refcnt+1）；`soc_display_out` 在 line 68
锁存三个槽基址与 valid，`soc_display_fetch` 的基址/使能改输入；伪彩 writer 基址由定序器按保留槽给出。
compile→synth→PnR→timing→bitstream 全部 exit 0（**20 分 07 秒**）。

- 综合：LUT **38,764 / 159,800（24.26%）**、FF **38,109 / 319,600（11.92%）**、
  DRM 111.5 / 415、APM 8.00 / 740。
- PnR 后：CLMA 9,485（32%）、FF 28,897+9,335=**38,232**、LUT 32,783+10,970=**43,753（28%）**、
  IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10。
- 时序（`report_timing_v0p6_slots.rtr`）：Setup 全过：ddrphy_sysclk 133.9405 MHz（WNS +0.534）、
  soc_aclk100 115.3137（+1.328）、soc_sgm_clk 68.7238（+1.449）、soc_pix_clk148m5 165.8925（+0.706）、
  soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 270.0513（+4.297）、cam1_pclk 83.3889（+2.008）、
  cam2_pclk 85.9107（+2.360）；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES
  OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints）**，其余全过。
- 比特流 `soc_top_v0p6.sbit` 9,188,552 B，SHA-256
  `c0bc22b8ae46b08f04c76377413273623da795b6e15a5dc24f20d703d1bf1b14`；日志 `pds2025_pnr_v0p6_slots.log`。

**截至 v0.6 仍未完成（目标 active）**：Flash 参数加载 / LUT CRC / lut_valid；ABORT 清除候选/终止在途；
功能仿真/上板验证；OSERDES skew 残留需上板确认或原厂支持。显示已按帧跟随最新 READY 槽并有引用保护。

### 7.8 第七版（v0.7）：iverilog 单元仿真 → 修复 2 个真实缺陷 → 重新 PnR（2026-12-22 07:54）

本轮没有新增功能块，而是完成了相机/帧管理器路径的**单元级功能仿真**（WSL 预装 Icarus Verilog `-g2012`；
ModelSim vsim 无 license）并修复了两个此前“只编译不仿真”掩盖的真实缺陷（§2.16）：

1. `soc_cam_dma.D_NEXT` 在 burst 之后丢弃数据 beat（rpop 在 D_NEXT 有效 + 走 unexpected-data 分支）→
   整帧只有 1 个 burst 写出、永远 ev_bad。修复后仿真：2400 burst / 19200 W beat / 末地址 0x00595F00。
2. `soc_frame_mgr.pair_pseudo_slot` 原为组合 `pfree`，`start_pair` 后立刻变成下一个空闲槽 → 定序器取错
   伪彩槽。修复为 `pair_pseudo_slot_r` 寄存器（PDS 综合把它归并到同值的 `cur_pslot`）。

新增 `hw/soc/sim/cam_tb/`：`tb_sccb.sv`、`tb_ov5640_init.sv`、`tb_dvp_capture.sv`、`tb_cam_dma.sv`、
`tb_frame_mgr.sv`、`run_all.sh`、`README.md`、`results_iverilog.txt`（5/5 PASS）。修复后重新走
compile→synth→PnR→timing→bitstream，全部 exit 0（**20 分 50 秒**）：

- 综合：LUT **38,752 / 159,800（24.25%）**、FF **38,106 / 319,600（11.92%）**、
  DRM 111.5 / 415、APM 8.00 / 740。
- PnR 后：CLMA 9,461（32%）、FF 29,130+9,090=**38,220**、LUT 32,898+10,849=**43,747（28%）**、
  IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10。
- 时序（`report_timing_v0p7_funcsim.rtr`）：Setup 全过：ddrphy_sysclk **139.7233 MHz（WNS +0.843）**、
  soc_aclk100 124.3008（+1.955）、soc_sgm_clk 68.3574（+1.371）、soc_pix_clk148m5 162.4431（+0.578）、
  soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 306.7485（+4.740）、cam1_pclk 80.5997（+1.593）、
  cam2_pclk 81.7595（+1.769）；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES
  OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints）**。
- 比特流 `soc_top_v0p7.sbit` 9,188,552 B，SHA-256
  `25f95c766c502bf99960db39f54d588fc6f593d2b4130a9e7d479031020aeeae`；日志 `pds2025_pnr_v0p7_funcsim.log`。

**截至 v0.7 仍未完成（目标 active）**：Flash 参数加载 / LUT CRC / lut_valid（硬件引脚访问方式仍待确认）；
ABORT 清候选/终止在途（目前只计 aborts，STOP 已生效）；rect_engine / pseudo_writer / display / sequencer 的
单元仿真；整机仿真与上板；OSERDES skew 残留需上板确认或原厂支持。

### 7.9 第八版（v0.8）：rectification_engine 单元仿真 → 修复灰度移位 bug → 重新 PnR（2026-12-22 08:22）

- 新增 `hw/soc/sim/cam_tb/tb_rect_engine.sv`（行为级 256-bit AXI4 内存 + 左右目镜像双色图），三遍 LUT
  （恒等 / dx=+8 整像素 / dx=+4 半像素）核对 CORR 灰度与 mask；pass0 6,663,363 周期，三轮共约 73 s，
  **TB_RECT_ENGINE_PASS**。`run_all.sh` 加入 rect，`results_iverilog.txt` 现为 6/6 PASS。
- 仿真发现并修复：`soc_rect_engine` 的 `gray_out_c = sum_c[15:8]`（>>8）应为 `(sum+32)>>6` → `sum_c[13:6]`；
  原实现灰度是正确值的 1/4（灰 128 输出 32）。修复后三遍通过（半像素边界 x=319 → 96）。
- 修复后重新 compile→synth→PnR→timing→bitstream，全部 exit 0（**20 分 37 秒**）：
  - 综合：LUT **38,748 / 159,800（24.25%）**、FF **38,106 / 319,600（11.92%）**、DRM 111.5 / 415、APM 8.00 / 740。
  - PnR 后：CLMA 9,441（32%）、FF 29,120+9,102=**38,222**、LUT 32,825+10,960=**43,785（28%）**、
    IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10。
  - 时序（`report_timing_v0p8_rectsim.rtr`）：Setup 全过：ddrphy_sysclk **137.8170 MHz（WNS +0.744）**、
    soc_aclk100 112.9305（+1.145）、soc_sgm_clk 68.8563（+1.477）、soc_pix_clk148m5 161.1863（+0.530）、
    soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 277.1619（+4.392）、cam1_pclk 80.8342（+1.629）、
    cam2_pclk 78.6473（+1.285）；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES
    OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints）**。
  - 比特流 `soc_top_v0p8.sbit` 9,188,552 B，SHA-256
    `ed98d60a567cbfa643d2570db979cc48c44ee0a3f660dade6d742ebc017e8c2d`；日志 `pds2025_pnr_v0p8_rectsim.log`。

**截至 v0.8 仍未完成（目标 active）**：Flash 参数加载 / LUT CRC / lut_valid；ABORT 清候选/终止在途；
pseudo_writer / display_* / sequencer 单元仿真；整机仿真与上板；OSERDES skew 残留。

### 7.10 第九版（v0.9）：pseudo_writer 单元仿真 → 修复右目掩码截断 bug → 重新 PnR（2026-12-22 08:46）

- 新增 `hw/soc/sim/cam_tb/tb_pseudo_writer.sv`：行为 AXI4 内存（单拍 mask 读 6 beat/行、8-beat burst 写 PSEUDO）
  + 307200 个 64-bit 结果流（d=(x+y)%32、vfilled 图案）+ 偶/奇行不同 L/R mask 位图；全帧逐像素核对
  validity/JET32/黑色 → **TB_PSEUDO_WRITER_PASS**（658,561 周期、2400 burst、19200 W beat、2880 次读、mismatch 0）。
- 发现并修复：`soc_pseudo_writer.mr_win` 原 640-bit，`rshift_c << 31` 把右目掩码最高 31 位
  （x-d ∈ 609..639）截掉 → 这些像素 `mr_bit` 恒 0 被误判无效；改为 671-bit `{rshift_c[639:0],31'd0}` +
  `{1'b0,mr_win[670:1]}`。整帧错像素 5238 → 0。另去掉 iverilog 不认的 `TOTAL_PIX[0]`（unused_ok，无损）。
- 修复后重新 compile→synth→PnR→timing→bitstream，全部 exit 0（**20 分 05 秒**）：
  - 综合：LUT **38,781 / 159,800（24.27%）**、FF **38,168 / 319,600（11.94%）**、DRM 111.5 / 415、APM 8.00 / 740。
  - PnR 后：CLMA 9,484（32%）、FF 29,065+9,218=**38,283**、LUT 33,056+10,841=**43,897（28%）**、
    IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10。
  - 时序（`report_timing_v0p9_pwsim.rtr`）：Setup 全过：ddrphy_sysclk **138.5425 MHz（WNS +0.782）**、
    soc_aclk100 119.6602（+1.643）、soc_sgm_clk 68.8516（+1.476）、soc_pix_clk148m5 160.5652（+0.506）、
    soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 284.0909（+4.480）、cam1_pclk 80.5802（+1.590）、
    cam2_pclk 80.9258（+1.643）；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES
    OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints）**。
  - 比特流 `soc_top_v0p9.sbit` 9,188,552 B，SHA-256
    `b674de2bc95e05133ba14d7aaf50e6e075f736d4bc36cc5390360b0d936bad8e`；日志 `pds2025_pnr_v0p9_pwsim.log`。
- iverilog 单元测试累计 7 个（sccb/ov5640_init/dvp_capture/cam_dma/frame_mgr/rect_engine/pseudo_writer）全 PASS；
  累计发现并修复 4 个真实 RTL 缺陷（cam_dma D_NEXT、pair_pseudo_slot 组合输出、rect 灰度移位、mr_win 截断）。

**截至 v0.9 仍未完成（目标 active）**：Flash 参数加载 / LUT CRC / lut_valid；ABORT 清候选/终止在途；
display_* / sequencer 单元仿真；整机仿真与上板；OSERDES skew 残留。

### 7.11 第十一版（v0.11）：LUT 参数加载/CRC32/lut_valid + ABORT 语义接入（2026-12-22 09:27）

> 说明：v0.10（display bank 修复后）的 PnR 在继续集成 LUT loader/ABORT 时被中途中止（无快照），
> display bank 修复包含在本版构建中。

- **LUT 加载**（§2.20）：新增 `soc_lut_loader.sv`（AXI4 master 7）与 `soc_lut_preload_src.sv`
  （预装/仿真恒等 LUT 镜像 + 合法 64B 头；`tools/gen_lut_preload.py` 生成）。互连升为 **S_COUNT=8**；
  `lut_valid` → STATUS `lut`/`init`；`seq_busy` 增加 `~lut_valid`；STATS err bits 1..9 按 §13.3 接线。
  单元仿真 `tb_lut_loader` PASS（2400 burst / 38400 W beat；1,272,065 周期），仿真纠正了头 CRC 取反比较。
- **ABORT**（§2.20）：cmd_abort_pulse(100M) → toggle → abort_125；frame_mgr 清 candidate/pending、释放处理中
  槽引用、伪彩槽 FILL→FREE（`proc_active`），定序器 Q_RECT/Q_SGM 收到 abort 直接回 Q_IDLE 且不提交；
  `seq_busy` 增加各引擎 busy（br_busy 2FF）。限制：未向 SGM 写 CTRL.ABORT，在途引擎跑完但不发布。
- 全流程 compile→synth→PnR→timing→bitstream exit 0（**18 分 35 秒**）：
  - 综合：LUT **40,705 / 159,800（25.47%）**、FF **43,264 / 319,600（13.54%）**、DRM 111.5 / 415、APM 8.00 / 740
    （FF 增加主要来自 loader 的 16×256-bit wbuf + 64B 头寄存器）。
  - PnR 后：CLMA 10,804（36%）、FF 33,361+10,015=**43,376**、LUT 35,588+11,590=**47,178（30%）**、
    IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10。
  - 时序（`report_timing_v0p11_lut_abort.rtr`）：Setup 全过：ddrphy_sysclk **134.8436 MHz（WNS +0.584）**、
    soc_aclk100 121.2562（+1.753）、soc_sgm_clk 67.7369（+1.237）、soc_pix_clk148m5 166.2787（+0.720）、
    soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 325.2033（+4.925）、cam1_pclk 80.8996（+1.639）、
    cam2_pclk 78.6782（+1.290）；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES
    OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints）**。
  - 比特流 `soc_top_v0p11.sbit` 9,188,552 B，SHA-256
    `d5cab06a57f0b241e0997eca0cc6e29122ac15109fe172d91de67f5d4d156db0`；日志 `pds2025_pnr_v0p11_lut_abort.log`。
- iverilog 单元测试 9 个全 PASS（+tb_lut_loader）；累计修复 6 个真实 RTL 缺陷。

**截至 v0.11 仍未完成（目标 active）**：真实 QSPI flash 读口（硬件访问方式待确认；现用预装/仿真 LUT）；
ABORT 不强制中止在途引擎（未写 CTRL.ABORT）；soc_top 定序器/SGM 桥的整机仿真；上板验证；OSERDES skew 残留。

### 7.12 第十二版（v0.12）：STATUS/SGM-ready/busy 语义补齐（2026-12-22 09:55）

- `seq_busy` 增加 `~sgm_ready`（2FF 到 125 MHz）；`soc_frame_mgr` 增加 `cand_valid_o` → STATUS `candidate`
  （2FF 到 100 MHz）；STATUS `busy` 增加 `rect_busy_c`（§2.21）。无其它逻辑改动。
- compile→synth→PnR→timing→bitstream 全部 exit 0（**19 分 11 秒**）：
  - 综合：LUT **40,716 / 159,800（25.48%）**、FF **43,270 / 319,600（13.54%）**、DRM 111.5 / 415、APM 8.00 / 740。
  - PnR 后：CLMA 10,747（36%）、FF 33,116+10,261=**43,377**、LUT 35,538+11,698=**47,236（30%）**、
    IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10。
  - 时序（`report_timing_v0p12_final.rtr`）：Setup 全过：ddrphy_sysclk **135.3730 MHz（WNS +0.613）**、
    soc_aclk100 112.0699（+1.077）、soc_sgm_clk 68.8231（+1.470）、soc_pix_clk148m5 165.1255（+0.678）、
    soc_tmds_clk742m5 1012.5694（+0.359）、rst_clk 297.5305（+4.639）、cam1_pclk 76.2311（+0.882）、
    cam2_pclk 100.7557（+4.075）；Hold/Recovery/Removal/MPW 全过；**唯一违例仍为 OSERDES OCLKDIV/SERCLK
    skew（slow −0.274 / fast −0.198，8 endpoints）**。
  - 比特流 `soc_top_v0p12.sbit` 9,188,552 B，SHA-256
    `cbfe863b7a68d7abf654b4dc04c9475330a3a94ca166289a28f1ad345a1cc8dc`；日志 `pds2025_pnr_v0p12_final.log`。

**v0.12 为当前最终整机工程状态**：`hw/soc/build/soc_top/soc_top.pds` 可在 PDS 2025.2 手动打开，
报告 `report_timing_v0p12_final.rtr` 给出真实时序/资源（唯一残留是 GTP_OSERDES OCLKDIV/SERCLK skew 检查
−0.274/−0.198 ns，8 endpoints；Setup/Hold/Recovery/Removal/MPW 全过；显示/相机/rect/伪彩/LUT loader 均已接入；
9 个 iverilog 单元测试 PASS，累计修复 6 个真实 RTL 缺陷）。
仍未完成（记录在案）：真实 QSPI flash 读口（现为预装/仿真 LUT 源，硬件访问方式待确认）；ABORT 不强制中止在途
（排空语义，结果丢弃不发布）；soc_top 定序器/SGM 桥级功能仿真；上板验证；OSERDES skew 上板确认/原厂支持。

### 7.13 第十三版（v0.13）：P1 cocotb 单元仿真 + 4 个真实 RTL 缺陷修复（2026-12-22 13:18）

- 按 `SIM_PLAN.md` v2.1 **执行 P1 阶段全部工作**：`hw/soc/sim/cocotb/` 建成（`lib/` 8 个公共 agent + `selftest` 11/11、`p0_smoke` 5/5、9 个 `p1_*` 目录、`Makefile`、`README.md`）；`make p1`（默认 seed=20261222）在 WSL 实跑 **exit 0、1064.8 s、9/9 PASS**，71 testcase、**1054 条 `CHECK … PASS` / 0 FAIL** → `cocotb/results_cocotb_p1.txt`（9 行 TEST_RESULT + `gate_p1: PASS`）；环境报告 `reports/P0_ENV_REPORT.md`（cocotb 部分；PDS simlib/Verilator/S-1 属 P3/P4 的 P0 遗留未做）、阶段报告 `reports/P1_UNIT_REPORT.md`、独立审计 `reports/VERIFICATION_AUDIT.md`。
- 修复 4 个真实 RTL 缺陷（§2.22）：`soc_frame_mgr` 同槽重取 refcnt 泄漏、`soc_cmd_shell` THRESH 16-bit 回绕（生成器重生成）、`soc_cam_dma` 帧中 SOF 绕过 alloc、`soc_display_fetch` 4KB 跨界；`soc_dvp_capture` overflow 注释修正。旧 iverilog TB 回归：v0.13 RTL 上全量复跑 **9/9 PASS**（`cam_tb/run_all.sh` exit 0，日志 `hw/soc/sim/reports/p1_legacy_iverilog_v0p13.log`）；修复后各 P1 测试按规范期望重跑 PASS。
- v0.13 PDS 构建：`pds_shell -project soc_top.pds -run pnr` **exit 0（compile→gen_bitstream 21 分 30 秒）**；综合 LUT **40,720** / FF **43,269** / DRM 111.5 / APM 8.00；PnR 后 CLMA **10,825**（36%）、FF 33,162+10,214=**43,376**、LUT 35,747+11,496=**47,243（30%）**、IO 117/400、DRM(grid) 112/415、GPLL 4/10、APM(grid) 4/370。
- 时序（`report_timing_v0p13.rtr`）：Setup 全过：`ddrphy_sysclk` **134.4086 MHz（WNS +0.560）**、`soc_aclk100` 124.7972（+1.987）、`soc_sgm_clk` 68.0596（+1.307）、`soc_pix_clk148m5` 163.8538（+0.631）、`soc_tmds_clk742m5` 1012.5694（+0.359）、`rst_clk` 292.1414（+4.577）、`cam1_pclk` 79.2330（+1.379）、`cam2_pclk` 78.2963（+1.228）；Hold/Recovery/Removal/MPW 全过（slow Hold 最小 +0.048）；**唯一违例仍为 GTP_OSERDES OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198 ns，8 endpoints）→ `Some Constraints Violated`**。
- 比特流 `soc_top_v0p13.sbit` 9,188,552 B，SHA-256 `1b74b9b3ce0be75da41b278a02ae26c9643f71e2b1f3540adb425d3120683602`；日志 `pds2025_pnr_v0p13.log`。
- 仍未完成：**P2（DDR3 IP，cocotb）、P3（Verilator+SV 链路）、P4（整机冒烟）**；P0 遗留：PDS Compile Simulation Libraries/`pds_simlib/`、Verilator `sv/` 平台与 `sv/lib`、UVM/SV 探针 S-1；真实 QSPI flash 读口；ABORT 强制中止在途；上板验证；OSERDES skew 上板确认。**v0.13 为当前最终整机工程状态**。

### 7.14 P2/S0 执行（2026-12-22，无 RTL 改动、无新 bitstream）：DDR3 IP 单独仿真 NO-GO

- 按 `SIM_PLAN.md` v2.1 执行 P2 的 S0 可行性试探，结论 **NO-GO**：`ipcore/ddr3_std/rtl` 88/92 为 IEEE-1735 加密 `.vp`（mcdq 控制器/AXI 核心与 ddrphy 均加密）；Icarus 12.0 `.vp:11 syntax error`、Verilator 5.020 `BADSTDPRAGMA`/`PROTECTED skipped`、Yosys `Unimplemented compiler directive 'pragma`；cocotb 2.1.0 + icarus / cocotb+Verilator 后端 118-source 真实构建均 `ENCRYPTED_IP`、**tests_run=0**；ModelSim 2020.4 `vlog -sv` 对 rtl/sim_lib `.vp` 均 0 errors（早先未加 `-sv` 的报错属调用错误，已更正）+ `vsim` license 过期；按用户提示核对 `sim_lib` 仿真版 + PDS 编译库（PGL50H Behave_simulation）→ **Verilator 迁移不可行**（86/86 `sim_lib` `.vp` 被 `PROTECTED` skip、无 top 模块；PDS 无 Verilator 仿真库输出；本机未见 v1.16a `sim_lib`）；PDS 后综合 `test_ddr_syn.vm` 仍保留加密 mcdq/ddrphy 黑盒（不能门级仿真）；UG §2.3.3 官方仅 ModelSim/VCS 流程。
- **A1–A15 全部未实测（BLOCKED）；Gate G2 = BLOCKED（不是 PASS）**；按 §6.2 S0-4：**P3/P4 使用 `MEM=AXI_RAM`**；真实 IP 行为验证后置（需授权/可解密仿真器、厂商不加密模型或上板）。**没有实测缺陷结论**（未跑过）；报告 §4 的 LIM-01…LIM-11 为文档/静态限制与疑点（其中 LIM-02：UG“rready 在 rvalid 有效时需一直拉高” vs `soc_display_fetch` 每拍后拉低 rready 约 4 拍 → 潜在 SoC-IP 兼容性风险，**需实测**，未定性为 IP 缺陷）。
- 产出（verification-only，无 RTL 改动；v0.13 bitstream 不变）：`hw/soc/sim/reports/DDR3_AXI4_REPORT.md`（验收报告）、`reports/p2_s0/{S0_FEASIBILITY.md,DDR3_IP_BEHAVIOR_DOC.md,FORMAL_REPORT.md,S0_RESULT.txt,日志}`、`p2_refs/UG042003_HMIC_S_IP.txt`、`cocotb/p2_ddr3/{run.py,tb_ddr3_top.sv,test_ddr3_axi.py,README.md,formal/**}`。形式化：明文 wrapper 连接 125/125 SAT 证明 + 5/5 负向对照被拒 + `ips2l_rst_sync_v1_3` BMC16/时序归纳 PASS（仅 wrapper/复位同步，不证明 IP 内部 AXI）；工具 Yosys 0.33 / yosys-smtbmc / z3 4.8.12（本轮 apt 新装）。
- 未开始：P3、P4 及 P0 遗留（PDS simlib、Verilator `sv/` 平台、S-1 探针）；真实 QSPI 读口、ABORT 强制中止、上板验证。

### 7.15 P2 晚更新（2026-12-22 晚）：ModelSim 路径实测结果（无 RTL 改动、无新 bitstream）

- ModelSim 2020.4 license 恢复后，`p2_ddr3/modelsim/` 自有 TB 用真实 `ddr3_std` + 2×Micron 模型：初始化 `ddr_init_done` @240.681 µs；`pll_lock/phy_pll_lock/gpll_lock` @2.036 µs、`ddrphy_cpd_lock` @10.137 µs；**CHECK 26/26 PASS（errors=0，warnings=72）**：A1 单拍、A2 len 0..127、A6 WSTRB、A5 跨4KB 线性、A9 rready stall16 & 周期 1-on-4-off、A10 BID 回显 & 2 笔 outstanding 读保序、A7 W-before-AW、A8/A9 背压、A13 0x3FFFFFE0、A14 128-beat 写 1328 ns（3084 MB/s）/读 1360 ns（3011 MB/s）全部 PASS。
- 关键更正：LIM-02 的 rready 冲突实测**未出现**（rready 拉低时 rvalid 保持、数据正确）；LIM-05 的 4KB 列回绕**未复现**（跨界线性）。未测 A3/A4/A11（edge run）/A15/错误响应/运行中复位/APB；无实测功能缺陷。
- 必须选项：`vlog -sv`；`vsim -voptargs="+acc"`（否则 GTP_GPLL 默认 vopt 下 vsim-8630 Infinity 卡死）。报告：`hw/soc/sim/reports/DDR3_AXI4_REPORT.md`（实测版；旧 NO-GO 版存档 `p2_s0/DDR3_AXI4_REPORT_v1_S0_NOGO_archived.md`）；复现：`hw/soc/sim/p2_ddr3/modelsim/README.md`。


### 7.16 P2 补全实测 + Gate G2 自评（2026-12-22 晚，无 RTL 改动）

- gaps run（`sim_tb_p2_gaps.log`：`GAPS_DONE errors=0 checks=24`，26 条 CHECK 行全 PASS）补 A2(len 4..128)/A6(单字节/随机/burst 掩码)/A7(多 AW 后 W)/A8(2 写+bready 背压)/A9(4 笔 outstanding、同 ID 2 笔、随机 rready)/A10(ID 0/1/7F/FF)/A12(运行中复位→reinit 240.480µs→读写)/A13(0x0、跨 1GiB 回绕)/A14(AWLEN/ARLEN 15/255 吞吐、单拍读延迟 304ns=38cyc)/A3 读侧(arburst 非 INCR 亦按 INCR 线性)/A4(size 0..4 全被接受但非标准窄传输)。
- random run（`sim_tb_p2_rand.log`：`RAND_DONE errors=0 checks=1`）：400 ops 约束随机写读 golden 全 PASS；未达 A11 计划 5k–10k（ModelSim RTL 速度限制，记录为限制）。
- **Gate G2 自评：PASS with recorded limitations**；A15 interconnect 可选未做；A11 规模受限；WLAST 错位负向/错误响应/APB 未测；新增 LIM-12（跨 1GiB 顶回绕到 0x0000，无错误响应，SoC 规避=地址不越界）。详见报告 §10。
