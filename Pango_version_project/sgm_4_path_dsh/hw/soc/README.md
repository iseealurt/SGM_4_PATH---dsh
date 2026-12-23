# SoC platform (`hw/soc`) — 盘古200K MINI / PG2L200H-6-FBB676

本目录是 SOC_SPEC.md v2.0 的 SoC 集成工作区。**当前状态（v0.13，P1 缺陷修复后）**：
HMIC_S v1.16a Standard AXI4 DDR + 两个新生成 PLL + verilog-axi **8-master** 互连 + D=64 四路径
`sgm_axil_top` + SGM AXI-Lite 流桥/异步 FIFO + rectification_engine + 伪彩 writer +
UART v1 命令壳/统计 + **HDMI 1080p60 显示**（时序/行 RAM/三区域/TMDS+OSERDES/8 引脚）+ **J26 双摄采集**
（两套 OV5640 SCCB 初始化/DVP 采集/异步 FIFO/两路原始帧 DMA）+ **原始帧 4 槽 + PSEUDO 3 槽所有权/引用计数、
帧对窗口/毫秒时间戳/计算定序器** + **LUT 参数加载**（64B 头校验/CRC32/lut_valid；预装恒等 LUT 源
`soc_lut_preload_src`，真实 QSPI 读口待硬件确认）+ **ABORT 清候选/丢弃在途帧**（不强制中止在途引擎）。
v0.7–v0.10 用 WSL Icarus Verilog 做了 9 个单元仿真（`sim/cam_tb/`，全部 PASS），修复了 6 个真实缺陷；
v0.11 新增 `soc_lut_loader`（AXI4 master 7）与 ABORT 处理；v0.12 补齐 SGM-ready 门控、STATUS candidate、busy 含 rect_busy。
**v0.13（2026-12-22）**：按 `SIM_PLAN.md` v2.1 执行 **P1 阶段 cocotb 单元验证**（`sim/cocotb/`：9 个目录/71 testcase/1054 CHECK，
`make p1` 9/9 PASS → `sim/cocotb/results_cocotb_p1.txt`；报告 `sim/reports/P1_UNIT_REPORT.md`、`sim/reports/VERIFICATION_AUDIT.md`），
发现并修复 4 个真实 RTL 缺陷：`soc_frame_mgr` 同槽重取 refcnt 泄漏、`soc_cmd_shell` THRESH 16-bit 回绕、
`soc_cam_dma` 帧中 SOF 绕过 alloc、`soc_display_fetch` 4KB 跨界（改 5×256B burst）；`soc_dvp_capture` overflow 注释修正。
修复后 PDS compile→PnR→bitstream exit 0（21m30s；`soc_top_v0p13.sbit`，SHA-256 `1b74b9b3…83602`），Setup/Hold/Recovery/Removal/MPW 全过，
唯一残留仍为 GTP_OSERDES OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198 ns，8 endpoints）→ `Some Constraints Violated`。
**未接入**：真实 QSPI flash 读口、SGM CTRL.ABORT 强制中止在途、整机仿真/上板；**P2（DDR3 IP）、P3（Verilator 链路）、P4（整机冒烟）未开始**，
P0 遗留（PDS Compile Simulation Libraries/`pds_simlib/`、`sv/` Verilator 平台、S-1 UVM 探针）未做。

## 目录

| 路径 | 内容 |
|---|---|
| `rtl/soc_top.sv` | 第一版整机平台顶层（DDR、PLL、互连、SGM 桥、初始化主设备） |
| `rtl/soc_sgm_in_dma.sv` | SGM 输入 DMA：AXI4 读 master，CORR_L/R 灰度 → `{right,left}` 像素对 FIFO |
| `rtl/soc_sgm_bridge.sv` | SGM AXI-Lite CSR/流桥（CAP 校验、CONF、START、DATA_IN、DATA_OUT_LO/HI） |
| `rtl/soc_ddr_fill_master.sv` | DDR 上电初始化主设备：把 CORR_L/R 灰度与掩码平面清零（第二个 AXI4 master） |
| `rtl/soc_sgm_out_sink.sv` | 第一版输出 sink（只计数）；已被 `soc_pseudo_writer` 取代，保留作历史 |
| `rtl/soc_pseudo_writer.sv` | SGM 64-bit 结果消费者 + 掩码读取 + JET32 伪彩 + PSEUDO 8-beat burst 写回（AXI4 master 3） |
| `rtl/soc_rect_engine.sv` | 左右目顺序校正引擎：LUT 行缓冲 + 64 行灰度滚动环 + 双线性/掩码写 CORR（AXI4 master 2） |
| `rtl/soc_hdmi_timing.sv` | 1080p60 时序发生器：2200×1125、HSYNC 44 负 / H_BACK 148、VSYNC 5 正 / V_BACK 36 |
| `rtl/soc_display_fetch.sv` | 显示取数 AXI4 读 master4：按 Gray 显示行号提前一行取 RAW_L/RAW_R/PSEUDO 三区域，**5×8-beat（ARLEN=7，256B，v0.13 修 4KB 跨界）** → 4×64-bit/beat 写行缓冲 |
| `rtl/soc_display_linebuf.sv` | 3 区域×2 bank×256×64 双时钟行缓冲（6 个 GTP_DRM36K） |
| `rtl/soc_display_out.sv` | 像素域流水：区域选择/ready 握手/RGB565→RGB888/TMDS 编码+OSERDES（pixelclk 148.5、serialclk 742.5） |
| `rtl/rgb2tmds.v` / `tmds_encoder.v` / `outputserdes.v` | 取自 PG2L200H 参考 HDMI 输出（转 UTF-8）；`rgb2tmds` 仅加 `oclkdiv` / `rstn_ser` 端口（OSERDES 的 OCLKDIV 与 RST 分开接） |
| `rtl/soc_sccb_wr.sv` | SCCB 写事务主机（0x78+addr16+data，开漏 oe，250 kHz，NACK） |
| `rtl/soc_ov5640_table.sv` | 254 项 OV5640 寄存器表（由 `tools/gen_ov5640_table.py` 从参考表生成） |
| `rtl/soc_ov5640_init.sv` | 每相机一个：复位时序 + 254 项 SCCB 写 + 重试/超时（aclk100） |
| `rtl/soc_dvp_capture.sv` | pclk 域 DVP 采集：vref 帧边界、10 帧预热、双字节 RGB565、16 像素 beat、SOF/EOF 标记、264-bit FIFO 写 |
| `rtl/soc_cam_dma.sv` | 原始帧 DDR 写 master（m5/m6）：8-beat INCR burst，帧完整性校验、alloc 握手（ev_good/ev_bad/ev_starve） |
| `rtl/soc_frame_mgr.sv` | 原始帧 4 槽所有权（FREE/FILL/READY/OLD、refcnt、seq、ts）、pending/candidate、帧对窗口（aclk125） |
| `rtl/soc_ms_tick.sv` | 125 MHz → 1 ms tick + 32-bit timestamp_ms |
| `rtl/soc_event_sync.sv` | 单周期事件脉冲的 toggle 跨时钟同步（N 路） |
| `rtl/soc_lut_loader.sv` | LUT/参数加载（AXI4 master 7）：64B 头校验 + 双 LUT 流式 CRC32 + 16-beat burst 写 LUT_L/R + lut_valid/err_hdr/err_crc |
| `rtl/soc_lut_preload_src.sv` | 预装/仿真 flash 镜像源（合法头 + 恒等 LUT 全 0）：fl_addr → fl_data（不是 QSPI 控制器） |
| `tools/gen_lut_preload.py` | 生成 `soc_lut_preload_src.sv`（头 + CRC 常量） |
| （v0.6 修改）`soc_frame_mgr.sv` | 增加 PSEUDO 三槽表 pst/pref、pfree/pseudo_avail 保留、显示 acquire（disp_acq→释放旧 hold、acquire latest1/2/p_latest、hold_slot_*/hold_valid_* 输出） |
| （v0.6 修改）`soc_display_out.sv` | hold 槽 2FF 同步、frame_tog 输出、vcnt==68 锁存 disp_raw_l/r/p_base 与 disp_en_* |
| （v0.6 修改）`soc_display_fetch.sv` | 三基址/使能改输入（2FF 同步）；en 无效不取数→整行黑 |
| `rtl/soc_cmd_shell.sv` | 自动生成的 UART v1 命令壳（PING/VERSION?/STATUS?/STATS?/CLRSTAT/THRESH?/THRESH=/START/STOP/ABORT/MON=/HELP + MON 周期 `$STAT`） |
| `rtl/soc_stats.sv` | 16 个 32-bit STATS 计数器和 16-bit 粘滞错误位（CLRSTAT 清零） |
| `rtl/soc_uart_tx.sv` / `soc_uart_rx.sv` / `soc_uart_line_rx.sv` | 115200 8N1 TX/RX 与 64 字节 ASCII 行组装器 |
| `tools/gen_cmd_shell.py` | 生成 `soc_cmd_shell.sv` 的脚本（响应字符串/令牌表/译码函数 + 格式化 FSM） |
| `rtl/soc_async_fifo.sv` | 通用双时钟 FIFO（Gray 指针） |
| `rtl/soc_reset_sync.sv` | 异步置位、两级同步释放复位器 |
| `ip/soc_pll_sys` | 新生成的 PLL：125 MHz → 100 MHz（SGM aclk）/ 62.5 MHz（sgm_clk） |
| `ip/soc_pll_disp` | 新生成的 PLL：27 MHz → 148.5 MHz（像素）/ 742.5 MHz（TMDS 串行目标） |
| `constraints/soc_top_pg2l200h.fdc` | 顶层板级约束：DDR/串口/LED 的盘古MINI LOC + 8 个 TMDS 引脚（PG2L200H 参考 FDC）+ 两组 PLL 生成时钟/异步组 + LED/uart_txd false path |
| `build/build_soc_top.tcl` | 新建 PDS 工程脚本（器件、源列表、SystemVerilog 模式） |
| `sim/cocotb/` | **P1 cocotb 单元仿真（v0.13，已执行）**：`lib/`（axi_vip/sccb_slave/dvp/uart/tmds_ref/jet32/crc32/golden + selftest + rtl_checks）、`p0_smoke/`、9 个 `p1_*` 目录（`run.py`/`test_*.py`/`README.md`/`run.log`）、`Makefile`（p0/p1/selftest/rtlcheck）、`README.md`、`results_cocotb_p1.txt`（9/9 PASS，seed=20261222，gate_p1: PASS） |
| `sim/reports/` | `P0_ENV_REPORT.md`（cocotb 环境部分）、`P1_UNIT_REPORT.md`（P1 执行 + G1 报告，含 v0.13 PnR）、`VERIFICATION_AUDIT.md`（A9 独立审计）、`p1_pre_fix_v0p12_logs/`（修复前证据快照） |
| `sim/cam_tb/` | WSL iverilog 单元仿真（历史 golden 参考）：tb_sccb / tb_ov5640_init / tb_dvp_capture / tb_cam_dma / tb_frame_mgr / tb_rect_engine / tb_pseudo_writer / tb_display / tb_lut_loader + run_all.sh + results_iverilog.txt + README（v0.13 修复后 tb_frame_mgr/tb_cam_dma/tb_display 已复跑 PASS） |
| `sim/ddr3_model/` | Micron DDR3 行为模型（`ddr3.v` v1.73，已做 iverilog 5 处 task 声明补丁）+ `ddr3_parameters.vh` + README（来自 `ipcore/ddr3_std/example_design/bench/mem/`） |
| `../../SIM_PLAN.md` | **整机冒烟仿真计划 v2.1（2026-12-22，按用户更正）**：**单模块最小功能验证（P1 外围、P2 DDR3 IP）= cocotb 2.1.0（Python）+ iverilog 12.0**；**数据链路总成（P3）与整机冒烟（P4）= Verilator 5.020 + SystemVerilog / UVM（可选）**。P0 环境（cocotbext-axi、cocotb/lib 与 sv/lib 骨架、S-1 UVM 探针、**PDS Compile Simulation Libraries → `sim/pds_simlib/`**、GTP 源模型→Verilator）→ P1 → P2 → P3 → P4；含工具/语言、验证方向/路径、门限 G0–G4，以及 §12 **10 个 agent 的角色/写作用域/依赖与详细提示词**（A1 用自动电脑操作插件操作 PDS GUI） |
| `build/soc_top/soc_top.pds` | 可在 PDS 2025.2 手动打开的工程 |
| `build/soc_top/pds2025_pnr.log` | compile→…→report_timing 全流程日志（以实际文件为准） |
| `build/soc_top/prj_tasks/pnr_1/report_timing/soc_top.rtr` | 整机平台时序报告 |

## 时钟 / 复位

| 时钟 | 来源 | 频率 | 用途 |
|---|---|---|---|
| `ref_clk` (N3/N2) | `GTP_INBUFDS` | 125 MHz | DDR3 IP 参考 + `u_pll_sys` 输入 |
| `aclk125` | DDR IP `core_clk`（`ddrphy_sysclk`） | 125 MHz | Standard AXI4 互连、DMA/填充主设备、DDR IP AXI 侧 |
| `soc_aclk100` | `u_pll_sys.CLKOUT0` | 100 MHz | `sgm_axil_top.aclk`、SGM 桥、FIFO 的 100 MHz 侧 |
| `soc_sgm_clk` | `u_pll_sys.CLKOUT1` | 62.5 MHz | `sgm_axil_top.sgm_clk` |
| `free_clk` (D18) | 板载 27 MHz | 27 MHz | `u_pll_disp` 输入 |
| `soc_pix_clk148m5` | `u_pll_disp.CLKOUT0` | 148.5 MHz | 1080p60 时序/像素流水/行缓冲读侧/TMDS 编码器（显式生成时钟） |
| `soc_tmds_clk742m5` | `u_pll_disp.CLKOUT1` | 742.5 MHz | GTP_OSERDES SERCLK（5× 像素，显式生成时钟） |
| `disp_oclk148m5` | 由 `soc_pix_clk148m5` 经专用 `GTP_CLKBUFG` | 148.5 MHz | 只驱动 OSERDES 的 OCLKDIV（fanout 8） |
| `cam1_pclk` / `cam2_pclk` | 相机 PCLK 引脚 `cmr_1_pclk` / `cmr_2_pclk`（create_clock 14 ns，≈71.4 MHz） | ~70 MHz | DVP 采集与采集 FIFO 写侧（pclk 域）；与所有系统时钟异步 |

每个时钟域用 `soc_reset_sync` 异步置位、同步释放：`rst125_n` 仅在 `ddr_init_done` 后释放，
`rst100_n` 还在 `pll_sys_lock` 后释放；`rst_pix_n` 在 `rst_board & pll_disp_lock` 后释放（像素域）。
`aclk125 / soc_aclk100 / soc_sgm_clk` 与 `{soc_pix_clk148m5, soc_tmds_clk742m5}` 在 FDC 中声明为
互不同步的时钟组；跨域只经 `soc_async_fifo`、双时钟行 RAM（ready toggle + Gray 行号同步）与复位同步器。
TMDS 的 4 个 outputserdes RST 接常 0（`rstn_ser=1'b1`，GRS_EN 负责配置复位），编码器/TMDS 逻辑用 `rst_pix_n`。

## 上电后的自动流程（当前 v0.5）

1. 主板复位释放 → DDR3 IP 工作 → `ddr_init_done=1` → `rst125_n` 释放。
2. `soc_ddr_fill_master`（m0）清零 `CORR_L/CORR_R` 灰度/掩码平面（0x0000..0x55FFF），之后 `fill_done_q=1`。
3. 相机（aclk100，复位只等 PLL lock）：两个 `soc_ov5640_init` 自动开始 → cam_rst_n 低 10ms → 高 20ms →
   SCCB 写 254 项（写 0x3008=0x82 后 5ms）→ `cam1/2_init_done`（STATUS camL/camR）；done 作为对应
   `soc_dvp_capture.enable`（pclk 域 2FF 同步）。
4. DVP：vref 上升沿为帧边界，丢弃前 10 帧；href 高时每 pclk 一个字节，双字节拼 RGB565，16 像素一个
   256-bit beat；每帧 push SOF(tag1)/19200 beat(tag0)/EOF(tag2，带 pix/line/beat 计数与 ovf 标志)
   到 264-bit×32 异步 FIFO（写 pclk、读 aclk125）。
5. `soc_cam_dma`（m5=cam1→RAW_CAM0、m6=cam2→RAW_CAM1）：SOF 后向 `soc_frame_mgr` 请求槽
   （slot=seq[1:0]）；ok→每 2400 个 8-beat INCR burst 写 RAW 槽（AWLEN=7、AWSTRB 全 1），EOF 校验
   beat=19200/pix=307200/line=480/err=0/无 bus error → `ev_good`；否则 `ev_bad`；无槽 → `D_DROP`
   整帧丢弃到 EOF → `ev_starve`。
6. `soc_frame_mgr`（aclk125）：4 槽 state/seq/ts/refcnt；`ev_good` → READY（最新）/OLD，pending[c]
   替换（drop_superseded）；`ev_bad` → FILL→FREE。两相机 pending 齐时 `dt=abs(tsL-tsR)`（`soc_ms_tick`
   的 ms 时间戳）：`dt<threshold_ms` → paired（立即 start_pair 或成为/替换 candidate，替换旧候选
   drop_busy）；`dt>=threshold` → 丢较旧 pending（rej_window）；threshold==0 → 不配对（rej_window）。
   candidate 在 compute_enabled（START/STOP）且 compute_busy=0（定序器空闲、fill 完成）时启动。
7. 计算定序器（aclk125）：start_pair → Q_RECT（`raw_l_base=0+slotL<<20`、`raw_r_base=0x40_0000+slotR<<20`
   送 rect 引擎；LUT 固定 0x90_0000/0xA0_0000）→ rect_done → Q_SGM：`q_sgm_start` 同时启动
   `soc_sgm_in_dma`、`soc_pseudo_writer`，并在 100 MHz 域产生 `sgm_start_pulse` 启动 `soc_sgm_bridge` →
   sink_done（伪彩写完）→ pair_done（释放两帧槽引用）→ 空闲等下一帧对。`ev_rect_done/ev_sgm_started/
   ev_sgm_done` 及 mgr 的 5 个计数事件经 toggle 同步到 aclk100 计入 STATS；`last_dt_ms` 2FF 同步显示。
8. `soc_rect_engine`（m2）：左→右目，读 ROW 的 RAW 源行 + LUT 行，64 行灰度环，Q4.3 双线性写 CORR 灰度+mask；
   `soc_sgm_bridge`（aclk100）读 CAP 校验 640×480/D=64/版本，写 CONF=0x308/CTRL.START，交替
   DATA_IN/DATA_OUT 各 307200 次；`soc_pseudo_writer`（m3）读 CORR mask，消费 64-bit 结果，按
   valid_filled/左右 mask/x>=d 选 JET32[d] 或 0，16 像素/beat、8-beat burst 写 PSEUDO（当前固定槽 0）。
9. UART v1 命令壳（aclk100）：PING/VERSION?/STATUS?/STATS?/CLRSTAT/THRESH?/THRESH=<0..1000>/START/STOP/
   ABORT/MON=<0|1>/HELP + 1000 ms `$STAT`；STATS 的 rxL/rxR=cam ev_good、cam_ovfL/R=ev_bad、
   paired/rej_window/drop_busy/drop_superseded/raw_starve=帧管理器事件、rect_done/sgm_started/sgm_done=
   定序器事件；aborts=ABORT 命令次数（ABORT 尚未清候选/终止在途）；bus_err 汇总各 master。
10. `led[0]=ddr_init_done`、`led[1]=pll_sys_lock`、`led[2]=pll_disp_lock`、`led[3]`=aclk125 域寄存的
    `sink_done_q|sgm_ready`。
11. 显示（pix 域复位即运行，与上述并行）：`soc_display_out` 产生 1080p60 时序；每个 `frame_start` 翻转
    `frame_tog` → 125 MHz `disp_acq` → `soc_frame_mgr` 释放上次显示引用并 acquire 最新 READY 的
    RAW_L/RAW_R/PSEUDO 槽（refcnt+1，无则 valid=0）→ hold 槽 2FF 回像素域，在 vcnt==68 行首锁存
    `disp_raw_l_base/disp_raw_r_base/disp_pseudo_base` 与 `disp_en_*`（帧内不变）；`soc_display_fetch`（m4）
    按 Gray 行号提前一行从这些基址读源行 → 双缓冲行 RAM；三区域 L(160..799,32..511)/R(1120..1759,32..511)/
    P(160..799,562..1041)，其余黑色，欠载/en=0 整行黑色；RGB565→RGB888→TMDS→GTP_OSERDES→8 个 TMDS 引脚。
    伪彩 writer 的 `pseudo_base` 由定序器取 `frame_mgr.pair_pseudo_slot` 保留的槽（0xB0_0000+slot<<20）。

功能正确性没有仿真/上板验证（当前验收只要求工程可打开并查看真实时序/资源）。设计流程从 v0.5 起
是“相机帧对触发计算”，不再是上电自动跑一次；Flash 参数加载未做，LUT 仍为全 0。

## v0.2 构建结果（PDS 2025.2 build 211867，全部 exit 0）

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds` |
| 综合 | LUT 34,413 / 159,800（21.54%）、FF 32,249 / 319,600（10.09%）、DRM 105.5 / 415（25.42%）、APM 8.00 / 740 |
| PnR 后 | CLMA 8,278、FF 24,171+8,180=32,351、LUT 29,003+9,712=38,715（25%）、DRM(grid) 107/415（26%）、APM 8/740、IO 81/400、GPLL 4/10 |
| 时序 | `report_timing_v0p2_allmet.rtr`：**Design Summary : All Constraints Met.** |
| Fmax（估算） | `ddrphy_sysclk` 125 MHz → 133.2445 MHz（WNS +0.495 ns）；`soc_aclk100` 100 MHz → 105.3297 MHz（WNS +0.506 ns）；`soc_sgm_clk` 62.5 MHz → 68.7380 MHz（WNS +1.452 ns）；`rst_clk` → 293.08 MHz |
| Hold | ddrphy_sysclk WHS +0.058 ns；soc_aclk100 +0.166 ns；soc_sgm_clk +0.097 ns（均为慢角，0 failing endpoints） |
| 运行时间 | compile→bitstream 17 分 34 秒（`pds2025_pnr_v0p2_allmet.log`） |
| 比特流 | `soc_top.sbit` 9,188,552 B，SHA-256 `c8e8dc0a5abad7bcca585861533884d18b9f3bc3830ef3f5f29426da2022068c`（仅流程证据，未上板） |

时序迭代（关键失败）：① rect 写通道打包 bug 使 m2 写路径被剪掉 → 修打包；
② rect DRM→APM×2→gray_acc 单拍路径 WNS −3.772 ns → 改成 g/权重/乘积/部分和/最终和多级流水；
③ cmd 译码 `pend_line→window_ms` −0.078、`pend_len→dec_q` −0.427 → 拆成 `match_kind`→`decode_kind`→应用三拍；
④ 伪彩 `rbin→wbuf` −0.328 → FIFO 字先寄 `d_q` + 掩码移位寄存器；
⑤ `u_rect` APM 级联 −0.119 → 求和再拆一级（slo/shi 寄存）。
历史失败报告：`report_timing_uartshell.rtr`（通过）、`report_timing_rect_m2bug_violated.rtr`、
`report_timing_timingfix1_violated.rtr`；详细日志在同目录 `compile_*.log`/`synthesize_*.log`/`pds2025_pnr_*.log`。

## v0.3 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，18 分 02 秒）

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（顶层端口 89 个：原 81 + TMDS 8） |
| 综合 | LUT 35,603 / 159,800（22.28%）、FF 34,380 / 319,600（10.76%）、DRM 111.5 / 415（26.87%）、APM 8.00 / 740 |
| PnR 后 | CLMA 8,678（29%）、FF 26,061+8,418=34,479、LUT 30,135+10,081=40,216（26%）、IO 89/400（23%）、APM(grid) 4/370（APM 8/740）、DRM(grid) 112/415（27%；DRM36K 92/415、DRM18K 39/830）、GPLL 4/10 |
| 时序 | `report_timing_v0p3_display.rtr`：**Design Summary : Some Constraints Violated.** |
| Setup WNS | ddrphy_sysclk 136.1841 MHz **+0.657**；soc_aclk100 129.1322 MHz **+2.256**；soc_sgm_clk 68.5777 MHz **+1.418**；soc_pix_clk148m5 161.8909 MHz **+0.557**；soc_tmds_clk742m5 1012.5694 MHz **+0.359**；rst_clk 296.0332 MHz +4.622 |
| Hold/Recovery/Removal/MPW | 全部通过（hold slow：ddr +0.046、aclk100 +0.167、sgm +0.141、pix +0.258） |
| **唯一违例** | `Skew Summary`：`soc_pix_clk148m5 → soc_tmds_clk742m5` **slow WNS −0.274 ns / TNS −2.192；fast −0.198 / −1.584；8 endpoints**（4 个 outputserdes 的 `OCLKDIV → SERCLK` 检查）。post-route 插入延迟 OCLKDIV 树 4.157 ns vs SERCLK 树 4.945 ns → actual skew 0.554 ns > required 0.280 ns；专用 OCLKDIV 缓冲后未变。PG2L200H 原厂 HDMI 参考也为 Some Constraints Violated；**上板前须验证 742.5 MHz 相位余量/由原厂确认**。曾试 `set_clock_latency -source`（仅改约束关系，已否决删除）。 |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p3.sbit`）9,188,552 B，SHA-256 `ef9236311ebeb047bbcb15e10359a33ee5b6418b223e12e9ff0d5ad17335b325`（仅流程证据，未上板） |

v0.3 时序修复记录：① rect `R_PIX` 级（寄存 ix/iy/fx/fy/valid）→ ddrphy 从 −0.062 到 +0.657；
② 命令壳 THRESH 逐位 `P_PARSE`（生成器同步改）→ aclk100 从 −0.305 到 +2.256；
③ outputserdes RST 改常 0 + 专用 OCLKDIV 缓冲 → Recovery/Removal 违例消除；
④ `set_false_path` LED/uart_txd 输出；⑤ 残留 skew 见上。
显示首次接入的失败报告见 `report_timing_display_violated.rtr`；各次日志 `pds2025_pnr_display*.log`、
`pds2025_pnr_dispfix.log`、`pds2025_pnr_deskew2.log`（否决实验）。

## v0.5 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，21 分 39 秒）

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（顶层端口 117：原 89 + 28 相机） |
| 综合 | LUT 38,635 / 159,800（24.18%）、FF 38,018 / 319,600（11.90%）、DRM 111.5 / 415（26.87%）、APM 8.00 / 740 |
| PnR 后 | CLMA 9,486（32%）、FF 29,171+8,957=38,128、LUT 32,829+10,667=43,496（28%）、IO 117/400（30%）、APM(grid) 4/370、DRM(grid) 113/415（28%）、GPLL 4/10 |
| 时序 | `report_timing_v0p5_seq.rtr`：**Design Summary : Some Constraints Violated.**（唯一：OSERDES OCLKDIV/SERCLK skew，slow −0.274 / fast −0.198 ns，8 endpoints） |
| Setup WNS | ddrphy_sysclk 136.4443 MHz **+0.671**；soc_aclk100 125.0313 **+2.002**；soc_sgm_clk 69.1037 **+1.529**；soc_pix_clk148m5 155.4002 **+0.299**；soc_tmds_clk742m5 1012.5694 **+0.359**；rst_clk 277.4695 +4.396；cam1_pclk 85.7706 **+2.341**；cam2_pclk 85.5578 **+2.312** |
| Hold/Recovery/Removal/MPW | 全部通过（0 failing） |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p5.sbit`）9,188,552 B，SHA-256 `92eb01c6ba99669d38feaefc11e56ebde5efd6b4d0be6890a64f64a25eb5ab7c`（仅流程证据，未上板） |

中间版 v0.4（只加相机）：LUT 37,959 / FF 37,345 / DRM 111.5；PnR 后 CLMA 9,317、FF 37,443、LUT 42,908、
IO 117；18m49s；setup 全过（cam1_pclk 80.8211 +1.627、cam2 79.7639 +1.463、pix 165.8925 +0.706），
仍仅 skew 违例；bitstream sha256 `ee4bb46e64843feae9b183a18a2d6e8d8019a5b8cbbab3ef5865500bc0ecd180`；
报告 `report_timing_v0p4_camera.rtr`。v0.4→v0.5 未新增时序违例；pix 时钟余量由 +0.706 降到 +0.299
（仍是正裕量，帧管理器/定序器增加了 125MHz 域扇出）。

## v0.6 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，20 分 07 秒）

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（端口 117） |
| 综合 | LUT 38,764 / 159,800（24.26%）、FF 38,109 / 319,600（11.92%）、DRM 111.5 / 415、APM 8.00 / 740 |
| PnR 后 | CLMA 9,485（32%）、FF 28,897+9,335=38,232、LUT 32,783+10,970=43,753（28%）、IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10 |
| 时序 | `report_timing_v0p6_slots.rtr`：**Design Summary : Some Constraints Violated.**（唯一：OSERDES OCLKDIV/SERCLK skew slow −0.274 / fast −0.198，8 endpoints） |
| Setup WNS | ddrphy_sysclk 133.9405 MHz **+0.534**；soc_aclk100 115.3137 **+1.328**；soc_sgm_clk 68.7238 **+1.449**；soc_pix_clk148m5 165.8925 **+0.706**；soc_tmds_clk742m5 1012.5694 **+0.359**；rst_clk 270.0513 +4.297；cam1_pclk 83.3889 **+2.008**；cam2_pclk 85.9107 **+2.360** |
| Hold/Recovery/Removal/MPW | 全部通过（0 failing） |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p6.sbit`）9,188,552 B，SHA-256 `c0bc22b8ae46b08f04c76377413273623da795b6e15a5dc24f20d703d1bf1b14`（仅流程证据，未上板） |

v0.6 功能增量：PSEUDO 三槽（FREE/FILL/READY/OLD）；`pseudo_avail` 为假不启动新帧对；显示每帧起始
`disp_acq` 释放旧引用并 acquire 最新 READY（refcnt 保护，避免显示中的槽被采集/伪彩复用）；显示按
RAW_L/RAW_R/PSEUDO 的最新 READY 槽显示并在帧内锁定。

## v0.7 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，20 分 50 秒）

v0.7 = v0.6 + 由 iverilog 单元仿真发现并修复的两个真实缺陷：
- `soc_cam_dma.D_NEXT`：burst 之后把数据 beat 当 unexpected 丢弃（rpop 在 D_NEXT 有效）→ 只写 1 个 burst、
  永远 ev_bad。修复：D_NEXT 仅在 tag!=0 时弹出锁存 marker，否则回 D_AW；rpop 加 tag!=0 条件。
- `soc_frame_mgr.pair_pseudo_slot`：原为组合 pfree，start_pair 后立刻变成下一空闲槽 → 定序器取错伪彩槽；
  改为 `pair_pseudo_slot_r` 寄存器。
- 5 个 TB 全部 PASS：`sim/cam_tb/results_iverilog.txt`（tb_sccb、tb_ov5640_init、tb_dvp_capture、tb_cam_dma、tb_frame_mgr）。

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（端口 117） |
| 综合 | LUT 38,752 / 159,800（24.25%）、FF 38,106 / 319,600（11.92%）、DRM 111.5 / 415、APM 8.00 / 740 |
| PnR 后 | CLMA 9,461（32%）、FF 29,130+9,090=38,220、LUT 32,898+10,849=43,747（28%）、IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10 |
| 时序 | `report_timing_v0p7_funcsim.rtr`：**Design Summary : Some Constraints Violated.**（唯一：OSERDES OCLKDIV/SERCLK skew slow −0.274 / fast −0.198，8 endpoints） |
| Setup WNS | ddrphy_sysclk 139.7233 MHz **+0.843**；soc_aclk100 124.3008 **+1.955**；soc_sgm_clk 68.3574 **+1.371**；soc_pix_clk148m5 162.4431 **+0.578**；soc_tmds_clk742m5 1012.5694 **+0.359**；rst_clk 306.7485 +4.740；cam1_pclk 80.5997 **+1.593**；cam2_pclk 81.7595 **+1.769** |
| Hold/Recovery/Removal/MPW | 全部通过（0 failing） |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p7.sbit`）9,188,552 B，SHA-256 `25f95c766c502bf99960db39f54d588fc6f593d2b4130a9e7d479031020aeeae`（仅流程证据，未上板） |

## v0.8 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，20 分 37 秒）

v0.8 = v0.7 + `soc_rect_engine` 单元仿真发现并修复的缺陷：
- 灰度输出原为 `sum_c[15:8]`（sum>>8），SOC_SPEC 8.3 要求 `(sum+32)>>6` → 改为 `sum_c[13:6]`；
  原实现灰度只有正确值的 1/4（灰 128 输出 32）。mask、地址、valid 不受影响。
- 新 `sim/cam_tb/tb_rect_engine.sv`：行为级 256-bit AXI4 内存 + 左右目镜像双色图，三遍 LUT（恒等 /
  dx=+8 / dx=+4）核对 CORR 灰度（32 像素/字）与 mask（p=y*640+x）；TB_RECT_ENGINE_PASS（约 73 s）。
  `run_all.sh` / `results_iverilog.txt` 现为 6 个 TB 全部 PASS。

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（端口 117） |
| 综合 | LUT 38,748 / 159,800（24.25%）、FF 38,106 / 319,600（11.92%）、DRM 111.5 / 415、APM 8.00 / 740 |
| PnR 后 | CLMA 9,441（32%）、FF 29,120+9,102=38,222、LUT 32,825+10,960=43,785（28%）、IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10 |
| 时序 | `report_timing_v0p8_rectsim.rtr`：**Design Summary : Some Constraints Violated.**（唯一：OSERDES OCLKDIV/SERCLK skew slow −0.274 / fast −0.198，8 endpoints） |
| Setup WNS | ddrphy_sysclk 137.8170 MHz **+0.744**；soc_aclk100 112.9305 **+1.145**；soc_sgm_clk 68.8563 **+1.477**；soc_pix_clk148m5 161.1863 **+0.530**；soc_tmds_clk742m5 1012.5694 **+0.359**；rst_clk 277.1619 +4.392；cam1_pclk 80.8342 **+1.629**；cam2_pclk 78.6473 **+1.285** |
| Hold/Recovery/Removal/MPW | 全部通过（0 failing） |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p8.sbit`）9,188,552 B，SHA-256 `ed98d60a567cbfa643d2570db979cc48c44ee0a3f660dade6d742ebc017e8c2d`（仅流程证据，未上板） |

## v0.9 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，20 分 05 秒）

v0.9 = v0.8 + `soc_pseudo_writer` 单元仿真发现并修复的缺陷：
- `mr_win` 原 640-bit，`rshift_c[639:0] << 31` 截掉右目掩码最高 31 位（x-d ∈ 609..639）→ 这些像素
  `mr_bit` 恒 0 输出黑；改为 671-bit `{rshift_c[639:0], 31'd0}` + `{1'b0, mr_win[670:1]}`。
- 新 `sim/cam_tb/tb_pseudo_writer.sv`：行为 AXI4 内存 + 307200 个 64-bit 结果流（d=(x+y)%32、vfilled 图案）
  + 偶/奇行不同 L/R mask；全帧 307200 像素核对 validity/JET32/黑 → TB_PSEUDO_WRITER_PASS（658,561 周期、
  2400 burst、19200 W beat、2880 mask 读、mismatch 0；修复前 5238 像素错）。
- 7 个 iverilog 单元测试全部 PASS（`sim/cam_tb/results_iverilog.txt`）。

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（端口 117） |
| 综合 | LUT 38,781 / 159,800（24.27%）、FF 38,168 / 319,600（11.94%）、DRM 111.5 / 415、APM 8.00 / 740 |
| PnR 后 | CLMA 9,484（32%）、FF 29,065+9,218=38,283、LUT 33,056+10,841=43,897（28%）、IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10 |
| 时序 | `report_timing_v0p9_pwsim.rtr`：**Design Summary : Some Constraints Violated.**（唯一：OSERDES OCLKDIV/SERCLK skew slow −0.274 / fast −0.198，8 endpoints） |
| Setup WNS | ddrphy_sysclk 138.5425 MHz **+0.782**；soc_aclk100 119.6602 **+1.643**；soc_sgm_clk 68.8516 **+1.476**；soc_pix_clk148m5 160.5652 **+0.506**；soc_tmds_clk742m5 1012.5694 **+0.359**；rst_clk 284.0909 +4.480；cam1_pclk 80.5802 **+1.590**；cam2_pclk 80.9258 **+1.643** |
| Hold/Recovery/Removal/MPW | 全部通过（0 failing） |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p9.sbit`）9,188,552 B，SHA-256 `b674de2bc95e05133ba14d7aaf50e6e075f736d4bc36cc5390360b0d936bad8e`（仅流程证据，未上板） |

## v0.11 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，18 分 35 秒）

v0.11 = v0.10（display line-buffer bank 奇偶修复）+ LUT 参数加载 + ABORT：
- `soc_lut_loader`（m7，互连 S_COUNT=8）：64B 头（SGLT/v1/640×480/Q4.3/偏移/大小/CRC32）校验 → 两目 614400B
  LUT 流式 CRC32 + 16-beat burst 写 LUT_L(0x90_0000)/LUT_R(0xA0_0000) → 只两者都过才 `lut_valid=1`；
  `lut_err_hdr`/`lut_err_crc`；`soc_lut_preload_src` 提供预装恒等 LUT 镜像（SOC_SPEC 9.1 允许）；
  STATUS `lut`/`init`、STATS err bits 1..9 接入，`seq_busy` 增 `~lut_valid`。
- ABORT：`cmd_abort_pulse`(100M)→toggle→`abort_125`；frame_mgr 清 candidate/pending、释放处理中引用、
  伪彩槽 FILL→FREE；定序器立即回 Q_IDLE 不提交；`seq_busy` 加各引擎 busy（br_busy 2FF）。
  限制：不强制中止在途引擎（未写 CTRL.ABORT），结果丢弃不发布。
- `tb_lut_loader` PASS（2400 burst / 38400 W beat / 1,272,065 周期）。
- iverilog 单元测试 9 个全 PASS（`sim/cam_tb/results_iverilog.txt`）。

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（端口 117） |
| 综合 | LUT 40,705 / 159,800（25.47%）、FF 43,264 / 319,600（13.54%）、DRM 111.5 / 415、APM 8.00 / 740 |
| PnR 后 | CLMA 10,804（36%）、FF 33,361+10,015=43,376、LUT 35,588+11,590=47,178（30%）、IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10 |
| 时序 | `report_timing_v0p11_lut_abort.rtr`：**Design Summary : Some Constraints Violated.**（唯一：OSERDES OCLKDIV/SERCLK skew slow −0.274 / fast −0.198，8 endpoints） |
| Setup WNS | ddrphy_sysclk 134.8436 MHz **+0.584**；soc_aclk100 121.2562 **+1.753**；soc_sgm_clk 67.7369 **+1.237**；soc_pix_clk148m5 166.2787 **+0.720**；soc_tmds_clk742m5 1012.5694 **+0.359**；rst_clk 325.2033 +4.925；cam1_pclk 80.8996 **+1.639**；cam2_pclk 78.6782 **+1.290** |
| Hold/Recovery/Removal/MPW | 全部通过（0 failing） |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p11.sbit`）9,188,552 B，SHA-256 `d5cab06a57f0b241e0997eca0cc6e29122ac15109fe172d91de67f5d4d156db0`（仅流程证据，未上板） |

## v0.12 构建结果（PDS 2025.2 build 211867，compile→bitstream exit 0，19 分 11 秒，最终集成状态）

v0.12 = v0.11 + `seq_busy` 增加 `~sgm_ready`（2FF）、`soc_frame_mgr.cand_valid_o` → STATUS `candidate`、
STATUS `busy` 增加 `rect_busy_c`。

| 项目 | 结果 |
|---|---|
| 工程 | `build/soc_top/soc_top.pds`（端口 117，8-master 互连） |
| 综合 | LUT 40,716 / 159,800（25.48%）、FF 43,270 / 319,600（13.54%）、DRM 111.5 / 415、APM 8.00 / 740 |
| PnR 后 | CLMA 10,747（36%）、FF 33,116+10,261=43,377、LUT 35,538+11,698=47,236（30%）、IO 117/400、APM(grid) 4/370、DRM(grid) 112/415、GPLL 4/10 |
| 时序 | `report_timing_v0p12_final.rtr`：**Design Summary : Some Constraints Violated.**（唯一：OSERDES OCLKDIV/SERCLK skew slow −0.274 / fast −0.198，8 endpoints） |
| Setup WNS | ddrphy_sysclk 135.3730 MHz **+0.613**；soc_aclk100 112.0699 **+1.077**；soc_sgm_clk 68.8231 **+1.470**；soc_pix_clk148m5 165.1255 **+0.678**；soc_tmds_clk742m5 1012.5694 **+0.359**；rst_clk 297.5305 +4.639；cam1_pclk 76.2311 **+0.882**；cam2_pclk 100.7557 **+4.075** |
| Hold/Recovery/Removal/MPW | 全部通过（0 failing） |
| 比特流 | `soc_top.sbit`（另存 `soc_top_v0p12.sbit`）9,188,552 B，SHA-256 `cbfe863b7a68d7abf654b4dc04c9475330a3a94ca166289a28f1ad345a1cc8dc`（仅流程证据，未上板） |

## 重新构建

```powershell
# 1) 新建工程并 compile（脚本内会 create_project -force）
Set-Location Pango_version_project\sgm_4_path_dsh\hw\soc\build\soc_top
& 'D:\pango\PDS_2025.2-ads\bin\pds_shell.exe' -file ..\build_soc_top.tcl -project_name soc_top *> compile.log
# 2) 综合
& 'D:\pango\PDS_2025.2-ads\bin\pds_shell.exe' -project soc_top.pds -run synthesize *> synthesize.log
# 3) 布局布线 + 时序 + 比特流（完整 PnR 流程）
& 'D:\pango\PDS_2025.2-ads\bin\pds_shell.exe' -project soc_top.pds -run pnr *> pds2025_pnr.log
```

注意：`-project_name soc_top` 生成的就是 `soc_top.pds`（之前 D64 评估脚本传入带 `.pds` 的
名称，PDS 会再追加 `.pds`）。

## 两个 PLL 的生成记录（2025.2 / 盘古 PLL IP 1.8）

PDS 自带 Logos2 PLL 模型为 v1.8（`D:\pango\PDS_2025.2-ads\ip\module_ip\ipm2l_flex_pll\ipm2l_flex_pll_eval\ipm2l_pll`），
而参考工程里是 2022 版 PLL v1.3，不能直接 `-re-custom`。做法：取现有 v1.8 PLL IDF
模板（另一个工程中由 2025.2 IP Compiler 生成），把 `<id>` 改为 Logos2 的 `041001`、
family/device/package 改成 `Logos2/PG2L200H/FBB676`，设置 `CLKIN_FREQ` 和
`CLKOUT0/1_REQ_FREQ`，然后：

```
ip_generate.exe -i <idf> -m <model dir> -re-custom -family Logos2 -device PG2L200H -pack FBB676 -speed -6
```

两次都 `Done: 0 error(s), 0 warning(s)`（仅 SSC_FREQ 参数有 2 条 default 警告）：

- `ip/soc_pll_sys`：输入 125 MHz，M=2、I=5，`CLKOUT0=100`、`CLKOUT1=62.5`；器件参数
  `STATIC_RATIOI=5, STATIC_RATIOM=2, STATIC_RATIO0=10, STATIC_RATIO1=16`。
- `ip/soc_pll_disp`：输入 27 MHz，`CLKOUT0=148.5`、`CLKOUT1=742.5`；器件参数
  `STATIC_RATIOI=1, STATIC_RATIOM=2, STATIC_RATIOF=13.75, RATIO0=5, RATIO1=1`。

生成器给出的实际输出频率可在各 IDF 的 `CLKOUT*_FREQ` 字段核对；`generate.log` 保留。
生成物中的 `PLL.v` 复制为 `soc_pll_*.v` 并把 module 名改为 `soc_pll_sys` / `soc_pll_disp`
（两个实例不能同名）。`hw/soc/ip_try/` 保留两份原始生成目录（含 rev_1 中间产物）。

## 已知限制 / 下一步

- **仍未接**：真实 QSPI flash 读口（现用预装/仿真 LUT 源 `soc_lut_preload_src`）；ABORT 强制中止在途
  （未向 SGM 写 CTRL.ABORT，在途引擎跑完但结果丢弃）；整机仿真/上板。
- **时序残留**：GTP_OSERDES OCLKDIV/SERCLK skew（slow −0.274 / fast −0.198，8 endpoints），其余全过；
  上板前须确认 742.5 MHz 相位余量。
- 仿真：WSL iverilog 9 个单元测试 PASS（`sim/cam_tb/`：sccb、ov5640_init、dvp_capture、cam_dma、frame_mgr、
  rect_engine、pseudo_writer、display、lut_loader）；soc_top 定序器、SGM 桥/输入 DMA 未做单元仿真；
  整机 soc_top 不能直接用 iverilog 跑（DDR IP/PLL 硬核模型）。ModelSim vsim 无 license。
- 相机：未上板验证 vref 极性/帧边界、DVP 字节序（首字节高）、PCLK 频率（约束 14 ns≈71.4 MHz 为估算）。
- `soc_sgm_in_dma` 当前每 beat 单次 AR（ARLEN=0）；后续优化为 16-beat burst。
- `soc_sgm_out_sink` 已被 `soc_pseudo_writer` 取代（旧模块保留但不再例化）；伪彩 writer 已按
  掩码/valid_filled 规则写 PSEUDO，但只写 slot0，未做三缓冲/帧提交所有权。
- STATS 中 rxL/rxR/paired/rej_window/drop_*/cam_ovf*/raw_starve 暂为 0（无相机/帧对控制器）；
  `last_dt_ms` 暂接 0；window_ms 阈值已可由 UART 设置但尚未有帧对比较逻辑消费。
- 未做任何功能仿真或上板测试；时序/资源数字以 `build/soc_top` 下 PDS 报告为准。

## P1 执行结果（v0.13，2026-12-22）—— cocotb 外围单模块仿真

> 上节“已知限制”为早期版本（v0.12 之前）的记录，保留作历史；P1 已执行后的当前状态以本节与 `sim/reports/P1_UNIT_REPORT.md` 为准。

- **回归**：WSL `cd hw/soc/sim/cocotb && make p1`（seed=20261222）→ **exit 0，9/9 PASS，71 testcase，1054 条 `CHECK … PASS` / 0 FAIL，1064.8 s**；`sim/cocotb/results_cocotb_p1.txt`（9 行 `TEST_RESULT P1-0x PASS …` + `# gate_p1: PASS`）。环境冒烟 `make p0` 5/5、`make selftest` 11/11、`make rtlcheck` 3/3。
- **逐项**：P1-01 SCCB+OV5640 init（254 项逐项）、P1-02 DVP capture（默认 WARMUP=10 的 640×480 整帧 19,200 beat bit-exact + 异常）、P1-03 cam DMA（2400 AWLEN=7/19200 W beat、坏帧不发布、alloc 拒绝、BRESP、帧中 SOF 修复回归）、P1-04 frame_mgr（参考模型逐周期+6000 周期随机+refcnt 修复压力）、P1-05 pseudo_writer（整帧 307,200 像素 bit-exact/JET32/mr_win 609..639 回归）、P1-06 lut_loader（双 LUT 整块逐字节、13 种坏头、坏 CRC、BRESP、preload 路径）、P1-07 UART/命令壳/STATS/ms_tick（全部命令逐字符、事件计数、CLRSTAT、THRESH 边界修复、$STAT 加速验证）、P1-08 display（整帧 2,475,000 拍时序+像素+7,424,976 TMDS 符号 0 错、反压整行黑、槽跟随、4KB=0/7200）、P1-09 CDC（3 组 FIFO 10k 项顺序、event_sync N=1/8、reset_sync、ms_tick 125M/1M）。
- **RTL 修复（v0.13）**：4 个真实缺陷（详见 `sim/reports/P1_UNIT_REPORT.md` §5、`MIGRATION_PG2L200H.md` §2.22/§7.13）：`soc_frame_mgr` 同槽重取 refcnt 泄漏；`soc_cmd_shell` THRESH 16-bit 回绕（`tools/gen_cmd_shell.py` 重生成）；`soc_cam_dma` 帧中 SOF 绕过 alloc（新增 `D_SOF2ALLOC`）；`soc_display_fetch` 4KB 跨界（3×512B → 5×256B，ARLEN=7）。另有 `soc_dvp_capture` overflow 注释修正（bit1/data[53]）。
- **PnR（v0.13）**：compile→bitstream exit 0，21m30s；综合 LUT 40,720 / FF 43,269 / DRM 111.5；PnR CLMA 10,825、FF 43,376、LUT 47,243（30%）、IO 117；Setup 全过（ddr 134.41 MHz +0.560、aclk100 124.80 +1.987、sgm 68.06 +1.307、pix 163.85 +0.631、tmds 1012.57 +0.359、cam1 79.23 +1.379、cam2 78.30 +1.228），Hold/Recovery/Removal/MPW 全过；唯一违例仍为 OSERDES OCLKDIV/SERCLK skew（−0.274/−0.198，8 endpoints）；`soc_top_v0p13.sbit` SHA-256 `1b74b9b3ce0be75da41b278a02ae26c9643f71e2b1f3540adb425d3120683602`；报告 `build/soc_top/report_timing_v0p13.rtr`、日志 `pds2025_pnr_v0p13.log`。
- **未做/下一步**：P2（DDR3 IP，`cocotb/p2_ddr3`，S0 起）、P3（Verilator 5.020 + SV 数据链路）、P4（整机冒烟）；P0 遗留（PDS Compile Simulation Libraries → `sim/pds_simlib/`、`sim/sv/`、S-1 UVM 探针）；真实 QSPI 读口、ABORT 强制中止、上板。
- **独立审计**：`sim/reports/VERIFICATION_AUDIT.md`（A9）。

## P2 晚间更新（2026-12-22 晚，最终）—— ModelSim 路径**实测通过**

- ModelSim 2020.4 license 恢复后，用自有 TB `sim/p2_ddr3/modelsim/tb_p2_ddr3.sv` + 2×Micron DDR3 x16 模型运行真实 `ddr3_std`：`ddr_init_done` @**240.681 µs**；**26 条 CHECK 全 PASS，errors=0**（`sim_tb_p2_full.log`；Warnings 72 为 vendor 模型时序/端口告警）。
- 关键实测：LEN 0/1/2/3/7/15/31/63/127 全 PASS；WSTRB 部分(0x0000FFFF)/全 0 PASS；跨 4KB burst 线性 PASS（未回绕）；**RREADY 可中途拉低仍正确**（stall16、周期 1-on-4-off；rvalid 保持）→ LIM-02 的 SoC `display_fetch` 风险实测未出现；W-before-AW PASS；B/R 背压 PASS；BID/RID 回显、2 笔 outstanding 读保序 PASS；0x3FFFFFE0 PASS；128-beat 写 1328 ns=**3084 MB/s**、读 1360 ns=**3011 MB/s**。
- 必须选项：`vlog -sv`；`vsim -voptargs="+acc"`（默认 vopt 下 GTP_GPLL 报 vsim-8630 Infinity 卡死，+acc 正常）。
- edge run（`sim/p2_ddr3/modelsim/sim_tb_p2_edge.log`：`EDGE_DONE errors=0 checks=2`）：len=255（8KB 跨 4KB）PASS；A11 16 次伪随机 PASS；**A3：FIXED/WRAP/RSVD 被接受并按 INCR 线性执行（OKAY、不报错）**；**A4：size=4 只写低 128 bit、非对齐 size=5 写入异常但不报错**（非法用法）。未测：A15 interconnect、错误响应、运行中复位、APB 低功耗。**无实测合法用法功能缺陷**。报告：`sim/reports/DDR3_AXI4_REPORT.md`（实测版；旧 NO-GO 版存档 `sim/reports/p2_s0/DDR3_AXI4_REPORT_v1_S0_NOGO_archived.md`）；复现：`sim/p2_ddr3/modelsim/README.md`。无 RTL 改动。
- **补全实测（gaps/random runs，2026-12-22 晚）**：`sim/p2_ddr3/modelsim/sim_tb_p2_gaps.log`（`GAPS_DONE errors=0 checks=24`，26 条 CHECK 行全 PASS）覆盖 A2 补 len 4..128、A6 单字节/随机/burst 掩码、A7 多 AW 后 W、A8 2 写+bready 背压、A9 4 笔 outstanding/同 ID 2 笔/逐周期随机 rready、A10 特殊 ID 0/1/7F/FF、A12 运行中复位→reinit 240.480µs→读写 PASS、A13 最低 0x0/跨 1GiB 顶回绕、A14 AWLEN/ARLEN 15&255（写 248/2576ns、读 480/2384ns、单拍读延迟 304ns=38cyc）、A3 读侧非 INCR 按 INCR 线性、A4 awsize/arsize 0..4 全被接受并 OKAY 但非标准窄传输；`sim_tb_p2_rand.log`（`RAND_DONE errors=0 checks=1`）**400 ops 约束随机 PASS**（未达 5k–10k，RTL 仿真速度限制）。**Gate G2 自评：PASS with recorded limitations**（A15 可选未做；A11 规模受限；WLAST 错位负向/错误响应/APB 未测）。新增 LIM-12：跨 1GiB 顶的越界部分回绕写到 0x0000（无错误响应；SoC 规避=地址不越界）。详见 `sim/reports/DDR3_AXI4_REPORT.md` §5.2/§5.3/§10。

## P2/S0 结果（2026-12-22）—— DDR3 控制器 IP 单独仿真：**NO-GO（ENCRYPTED_IP）**

- 按 `SIM_PLAN.md` v2.1 §6 执行 P2 的 S0：HMIC_S v1.16a `ipcore/ddr3_std` 的 `rtl/` 92 文件中 **88 个为 IEEE-1735 加密 `.vp`**（`mcdq` 控制器含 Standard AXI4 从接口全部加密、ddrphy 软逻辑也加密；明文只有 `ddr3_std.v`/`ddr3_std_ddrphy_top.v` wrapper、`rtl/ips2l_rst_sync_v1_3.v`、`rtl/pll/*.v`）。
- 尝试（真实执行，证据 `sim/reports/p2_s0/`）：Icarus 12.0 `.vp:11 syntax error`；Verilator 5.020 `BADSTDPRAGMA`/`PROTECTED skipped`；cocotb 2.1.0 + icarus 与 cocotb+Verilator 后端（118 sources）均失败 `ENCRYPTED_IP`、**tests_run=0**；ModelSim 2020.4 `vlog -sv` 能编译加密 `.vp`（rtl/sim_lib 均 0 errors；更正：早先未加 `-sv` 的报错是调用错误）但 `vsim` license 过期；按用户提示复核 `sim_lib` 仿真版 + PDS 编译库（PGL50H `Behave_simulation`）：**Verilator 迁移不可行**（86/86 `sim_lib` `.vp` 被 `PROTECTED` skip→无 top 模块；PDS Compile Simulation Libraries 仅 ModelSim/Questa/Univista；本机未见 v1.16a `sim_lib`），详见 `sim/reports/p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`；PDS 后综合 `test_ddr_syn.vm` 仍保留加密 mcdq/ddrphy 黑盒（不可门级仿真）；UG §2.3.3 官方仅 ModelSim/VCS 流程。`S0_RESULT NO-GO reason=ENCRYPTED_IP backends=icarus:ENCRYPTED_IP,verilator:ENCRYPTED_IP tests_run=0 encrypted_vp=88/88`。
- **A1–A15 未实测（全部 BLOCKED）；Gate G2 = BLOCKED（不是 PASS）**；按 SIM_PLAN §6.2 S0-4，**P3/P4 用 `MEM=AXI_RAM`**；IP 行为验证后置（需授权/可解密仿真器、厂商不加密模型或上板）。**没有实测缺陷结论**。
- 交付：`sim/reports/DDR3_AXI4_REPORT.md`（验收报告：S0 结论 + 文档/静态行为特征 + A1–A15 状态 + LIM-01…LIM-11 + SoC 兼容性静态评估 + 形式化结果 + 后续）；`sim/reports/p2_s0/{S0_FEASIBILITY.md,DDR3_IP_BEHAVIOR_DOC.md,FORMAL_REPORT.md,S0_RESULT.txt,日志}`；`sim/p2_refs/UG042003_HMIC_S_IP.txt`；`sim/cocotb/p2_ddr3/{run.py,tb_ddr3_top.sv,test_ddr3_axi.py,README.md,formal/**}`（S0 runner + 未运行过的 TB 骨架）。
- 形式化（Yosys 0.33 + yosys-smtbmc + z3 4.8.12）：明文 wrapper 连接 **125/125** SAT 证明、5/5 负向对照被拒；`ips2l_rst_sync_v1_3` BMC16 + 时序归纳 PASS。**仅 wrapper 接线与复位同步，不证明 IP 内 AXI 行为**（加密 `.vp` 对 Yosys 不可解析）。
- 重点待实测：**LIM-02** —— UG 表 2-15 要求 `axi_rready` 在 `axi_rvalid` 有效时一直拉高，而 `soc_display_fetch` 在 ARLEN=7 同一读 burst 内每收 1 beat 后于 `F_PUSH` 拉低 rready 约 4 拍 → 潜在 IP 使用要求 vs SoC 主设备冲突（未实测，不当作 IP 缺陷）。其余 LIM 见 `DDR3_AXI4_REPORT.md` §4。
