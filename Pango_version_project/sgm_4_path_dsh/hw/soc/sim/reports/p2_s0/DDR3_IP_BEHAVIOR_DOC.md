# DDR3 控制器 IP 行为特征（文档 + 静态分析）

> **性质声明**：本文件是 **文档/静态分析** 结果，**不是实测**。S0 可行性为 NO-GO（IP 核心 88/92 文件为 IEEE-1735 加密 `.vp`；iverilog/Verilator/Yosys 无法解析；ModelSim 无 license 且 `vlog` 不能解密）——见 `S0_FEASIBILITY.md`。凡标“文档”“静态”“推断/待确认”的条目都不能当作已验证行为；凡“应实测”的条目在 P2 中状态均为 **BLOCKED（未验证）**。
>
> 依据：
> - `UG042003_HMIC_S_IP` 用户指南 **V1.15（2024-08-30）** 提取文本 `hw/soc/sim/p2_refs/UG042003_HMIC_S_IP.txt`（原 PDF `D:\pango\PDS_2025.2-ads\ip\system_ip\ips2l_hmic_s\ips2l_hmic_eval\ips2l_hmic_s\UG042003_HMIC_S_IP.pdf`）；**工程 IP 是 v1.16a，比文档新一个版本**（指南修订记录只到 V1.15/IP V1.15；v1.16a 的差异未知、需向厂商确认）。
> - `ipcore/ddr3_std/ddr3_std.idf`（生成配置）、`define.vh`、`ddr3_std.v`、`ddr3_std_ddrphy_top.v`、`readme.txt`、`example_design/**`、`sim/**`。
> - 参考工程 PDS 构建：`ipcore/ddr3_std/pnr/pds2025_std_ip_full_build.log`、`pnr/prj_tasks/pnr_1/report_timing/test_ddr.rtr`。

---

## 1. 配置事实（从 idf 与 RTL 实读，静态）

| 参数 | 值 | 来源 |
|---|---|---|
| IP | Pango HMIC_S，id 042003，**version 1.16a**，instance `ddr3_std`，generator PDS 2025.2 build 211867 | `ddr3_std.idf` header |
| 器件 | Logos2 **PG2L200H-6-FBB676** | idf header |
| Memory | **DDR3**，`MT41K256M16XX`（2×x16 → x32；DDR3-1000），单 Rank | idf：`MEM_TYPE`/`DDR3_DFT_MEM_PART`/`ACTUAL_RATE=1000.000` |
| 参考时钟/速率 | `CLKIN_FREQ=125.000 MHz`，`DESIRED_DDR3_RATE=1000.000` Mbps，`DFI_CLK_PERIOD=8000 ps` | idf |
| 几何 | `MEM_ROW_WIDTH=15`、`MEM_COLUMN_WIDTH=10`、`MEM_BANK_WIDTH=3` → `CTRL_ADDR_WIDTH=28` | idf / `ddr3_std.v:15-30` |
| 数据宽 | `MEM_DQ_WIDTH=32`、`MEM_DM_WIDTH=4`、`MEM_DQS_WIDTH=4` → `AXI_DATA_WIDTH=256` | idf / `ddr3_std.v:33` |
| AXI | **`AXI_STANDARD_EN=true`**、`AXI_REDUCED_EN=false`、`AXI_ADDR_SHIFT=2` → `AXI_ADDR_WIDTH=30`、数据 256 bit、WSTRB 32 bit、ID 8 bit | idf / `ddr3_std.v:19-33` |
| 地址映射 | `ADDRESS_MAPPING_SEL=0`（=RTL localparam `AXIADDR_MAPPING_SEL=0`）→ **ROW+BANK+COLUMN** | idf；`ddr3_std.v:335`；UG 图 2-16 |
| DDR3 时序 | `DDR3_CL_VALUE=6`、`DDR3_CWL=6`、`DDR3_AL=2`、`DDR3_WR=4`、`DDR3_RTT_NOM=001`、`DDR3_OUTPUT_DRIVER=00`、`DDRC_TREFI=3900` 等 | idf；`ddr3_std.v:205-243,308-338` |
| 模式宏 | `CONTROLLER_PHY_MODE`、`AXI_STANDARD_EN`、`CS_N_EN`、`DQ0..3_EN`、`CKE_DQS_EN`、`CK_DQS_EN`、`BA2_EN`、`A5/A11_DQS_EN`、`A12/A13/A14_EN`、`A14_DQS_EN` | `define.vh` |

> 说明：`ddr3_std.v` 中 MR0/MR1/MR2/MR3 的 localparam 拼接与 UG 表 2-30/2-31/2-32/2-33 逐位一致（CL=6：MR0[6:2]=00110；CWL 编码 `6-5=1` → MR2[5:3]=001 即 CWL6；AL 码 2'b10=CL-2；WR=4；MR1 的 16 bit 中 [13:0] 由 14-bit 拼接给出、[15:14] 隐式 0，b8/b10 = 保留 0、b9=Rtt_Nom[2]、b11=TDQS、b12=Qoff，与 UG 表 2-31 一致）。**静态用 Verilator lint 报的 `MR1_DDR3` width 告警经逐位核对属良性（保留高位为 0），不是缺陷。**

---

## 2. 顶层接口、时钟、复位与初始化（静态）

### 2.1 端口（当前宏配置下，`ddr3_std.v:37-197`）

| 组 | 信号（方向） |
|---|---|
| 时钟/复位/状态 | `ref_clk`(I,125 MHz 差分经板级 INBUF 进本端口)、`resetn`(I,低有效)、`core_clk`(O)、`pll_lock`/`phy_pll_lock`/`gpll_lock`/`rst_gpll_lock`/`ddrphy_cpd_lock`(O)、`ddr_init_done`(O) |
| **AXI4 写地址** | `axi_awaddr[29:0]`, `axi_awid[7:0]`, `axi_awlen[7:0]`, `axi_awsize[2:0]`, `axi_awburst[1:0]` (I)；`axi_awready` (O)；`axi_awvalid` (I) |
| **AXI4 写数据** | `axi_wdata[255:0]`, `axi_wstrb[31:0]`, `axi_wlast`, `axi_wvalid` (I)；`axi_wready` (O) |
| **AXI4 写响应** | `axi_bready` (I)；`axi_bid[7:0]`, `axi_bresp[1:0]`, `axi_bvalid` (O) |
| **AXI4 读地址** | `axi_araddr[29:0]`, `axi_arid[7:0]`, `axi_arlen[7:0]`, `axi_arsize[2:0]`, `axi_arburst[1:0]`, `axi_arvalid` (I)；`axi_arready` (O) |
| **AXI4 读数据** | `axi_rready` (I)；`axi_rdata[255:0]`, `axi_rvalid`, `axi_rlast`, `axi_rid[7:0]`, `axi_rresp[1:0]` (O) |
| APB 配置 | `apb_clk`, `apb_rst_n`, `apb_sel`, `apb_enable`, `apb_addr[7:0]`, `apb_write`, `apb_wdata[15:0]` (I)；`apb_ready`, `apb_rdata[15:0]` (O) |
| DRAM 引脚 | `mem_cs_n`, `mem_rst_n`, `mem_ck`, `mem_ck_n`, `mem_cke`, `mem_ras_n`, `mem_cas_n`, `mem_we_n`, `mem_odt`, `mem_a[14:0]`, `mem_ba[2:0]`, `mem_dm[3:0]` (O)；`mem_dqs[3:0]`, `mem_dqs_n[3:0]`, `mem_dq[31:0]` (inout) |
| Debug/校准 | `dbg_gate_start`, `dbg_cpd_start`, `dbg_ddrphy_rst_n`, `dbg_gpll_scan_rst`, `samp_position_dyn_adj`, `init_samp_position_even`, `wrcal_position_dyn_adj`, `init_wrcal_position`, `force_read_clk_ctrl`, `init_slip_step`, `init_read_clk_ctrl`, `ck_dly_en`, `init_ck_dly_step[7:0]`, `debug_cpd_offset_adj/dir`, `debug_cpd_offset[9:0]` (I)；`debug_calib_ctrl[33:0]`, `dbg_slice_status`, `dbg_slice_state`, `debug_data`, `dbg_dll_upd_state[1:0]`, `debug_gpll_dps_phase[8:0]`, `dbg_rst_dps_state[2:0]`, `dbg_tran_err_rst_cnt[5:0]`, `dbg_ddrphy_init_fail`, `debug_dps_cnt_dir0/1[9:0]`, `ck_dly_set_bin[7:0]`, `dq_idly_bin`, `dq_odly_bin`, `align_error`, `debug_rst_state[3:0]`, `debug_cpd_state[3:0]` (O) |

**Standard AXI4 接口的缺失信号**（`ddr3_std.v` 端口表没有、UG 表 2-12~2-15 也没有）：`awlock`、`awcache`、`awprot`、`awqos`、`awregion`、`awuser`、`arlock`、`arcache`、`arprot`、`arqos`、`arregion`、`aruser`、`wuser`、`ruser`、`wid`（AXI4 本身无 WID）。⇒ 该“标准 AXI4”是 **AMBA AXI4 的子集**（缺 AXI4 规范中的 lock/cache/prot/qos/region 等信号），**不能称为完整 AXI4-F**；对只用 INCR 普通读写、无 cache/保护/独占语义的 SoC 主设备（本项目）够用，但“完全 AXI4-F 兼容”不成立（详见 §6 LIM-01）。

### 2.2 时钟 / 复位 / 初始化（`ddr3_std.v:340-617`，`ddr3_std_ddrphy_top.v`）

- `core_clk = ddrphy_sysclk`（由 `u_ddrphy_top` 内 GPLL 从 `ref_clk` 生成；本配置目标 1000 Mbps / DFI 125 MHz）。**AXI 时钟 = `core_clk`（IP 输出）**，由 `soc_top` 以 `u_ddrphy_top` 输出作为 125 MHz AXI/系统时钟（`ddrphy_sysclk`）。
- `resetn`（低有效板级复位）：
  - 控制器 `ddrc_rstn`：**经明文 `ips2l_rst_sync_v1_3`（clk=`ddrphy_sysclk`）同步**后送 `u_ips_ddrc_top.rst_n`（`ddr3_std.v:366-371,408`）；
  - PHY：`assign ddrp_rstn = resetn;` → `u_ddrphy_top.ddr_rstn` **未经同步直连**（`ddr3_std.v:364,517`）——外部 `resetn` 的释放边沿需满足 PHY 复位逻辑要求（外部/板级 `rst_board` 如何同步见 `soc_top`；这是静态事实，是否构成约束见 LIM-08）。
- 固定 tie（`ddr3_std.v`）：`ddr_zqcs_req=1'b0`（479）、`dfi_reset_n=1'b1`（538）、`force_samp_position=1'b0`（568）、`wrlvl_en=1'b1`（573）、`init_wrlvl_step=0`（574）、`init_ck_dly_step` 端口直通（`init_wrlvl_step` 固定 0）。
- `ddr_init_done`：来自 `u_ips_ddrc_top.ddr_init_done`；`u_ips_ddrc_top.phy_init_done` ← `u_ddrphy_top.dfi_init_complete`；上电初始化由 PHY 训练/校准与控制器初始化序列完成。UG §2.4.2：等待 `ddrc_init_done` 拉起后才开始读写；Example Design 在初始化前有对 Micron 模型 `disable_tdstdh`/`disable_trfc_max` 的 `force`（TB-only，`example_design/bench/ddr3_tb/ddr3_test_top_tb.v:133-138`）。
- **静态事实**：明文层没有任何 `ddr_init_done` 的生成逻辑（在加密 mcdq/ddrphy 内）；**初始化耗时、lock→init_done 顺序/超时**未实测。

### 2.3 文档的端口行为规则（UG 引用）

- 握手：一次传输在 `valid && ready` 的时钟上升沿完成（UG §2.5.2 2(1)(2)，p42-43）。
- 包长：`len = AXI_awlen + 1` / `AXI_arlen + 1`（UG p42-43）。
- **地址/ID/len 稳定性**：从 `valid` 有效的时钟上升沿开始，`addr/id/len`（读还含 `arburst/arsize`）需保持到握手完成（UG p42-43 写“直到握手完成后释放”）。
- 写数据：`wready` 有效为传输有效指示，`wlast` 为一次传输结束；`wdata/wstrb` 同步发送（UG p43-44）。
- 读数据：`rvalid` 为有效指示，`rlast` 结束；**UG 表 2-15 的 `axi_rready` 栏注：“axi_rready 需要在 axi_rvalid 有效时一直拉高。”**（UG p35）——**这是 IP 侧给出的使用限制**（比 AXI4 对从设备容忍 `rready` 拉低的常规要求更严格）；是否硬性（低 rready 是否丢数/死锁）**必须实测**，见 LIM-02/§5。
- Burst 类型：`ddr3_std.v` 端口注释对 `axi_awburst`/`axi_arburst` 都注明 **`//only support 2'b01: INCR`**（`ddr3_std.v:80,97（另见 443,460）`）；FIXED/WRAP/保留值的实际行为文档未定义（UG 的 Standard AXI 接口表未列 burst type 限制；只有 RTL 注释）→ LIM-03。
- `bresp/rresp`：文档未给编码表（仅接口存在）；正常应为 OKAY（00），SLVERR/DECERR/非法请求的响应行为未记录 → 待实测。
- Outstanding / 乱序 / 交织：UG 未描述支持深度/顺序保证；未在接口文档提到多笔 outstanding/多 ID 语义 → 待实测（A9/A10）。

### 2.4 地址映射 / burst 计算 / Column Address Rounding（UG p39, p65）

- 两种映射（AXI 地址 ↔ Memory）：图 2-16 `ROW + BANK + COLUMN`（MSB→LSB）与图 2-17 `BANK + ROW + COLUMN`；本工程 idf `ADDRESS_MAPPING_SEL=0` ⇒ 采用 **ROW+BANK+COLUMN**。加 `AXI_ADDR_SHIFT=2`（AXI_ADDR_WIDTH=CTRL+2=30）后的精确位段（哪些 bit 是 row/bank/col）文档图未标 bit 号，**推断**为高位到低位依次 row15、bank3、col10，再由 shift 决定字节/字偏移；**精确位段未实测确认**（LIM-09）。
- **UG §2.8.1 “AXI4 接口 Burst 计算”**（p65）原文：`Start_Address = ADDR； Burst_Length = len； End_Address = ADDR + len * 8`。此公式**与 AMBA AXI4 的地址计算（对齐地址 + 每拍 `1<<size` 字节）及本配置 256-bit（32 B/beat）数据宽度不能直接对应**，且未说明 `len` 是 awlen 还是 awlen+1、地址单位是字还是字节 → **文档疑点（LIM-04）**；不可据此推断 IP 实际 burst 地址行为，需实测（A2/A5）。
- **Column Address Rounding**（UG p39 说明 + §2.8.2 p65 举例）：原文“当用户请求在 Column 边界时，将发生 Column Address Rounding。例：DDR3 SDRAM Column Address 位宽 10，用户请求 Length 为 2，ColumnAddress 起始地址 10'h3F8，则第二次访问的地址为 10'h000。” ⇒ **跨 column 边界的请求会在 column 地址内回绕（=按列地址 10-bit 回绕）**，而不是像纯 AXI4 INCR 那样把地址继续线性递增到下一个 row/bank。**这是 IP 文档披露的行为特征/限制**（LIM-05）：主设备若发出跨 column 边界的 INCR burst（或长度跨边界）可能拿到回绕位置的数据（或至少不是 AXI4 线性地址语义）。对本工程：各 AXI 主设备的 burst 均由 32B 拍组成、地址 256B/512B 对齐；要评估是否可能跨 Column 边界需先确定 column 的字节宽度（见 LIM-09 的 bit 映射推断：若 col=AXI addr[?]，边界可能为 4KB 或 32KB 级）。**P1 已把 display_fetch 的 512B 突发改为 256B 对齐（5×8-beat）以避免跨 4KB**；其它主设备（cam_dma/pseudo_writer 256B 对齐、lut_loader 512B 对齐、ddr_fill 512B 对齐、rect/sgm_in_dma 单拍 32B）静态上不跨 4KB；但仍需在真实 IP 上实测确认 column 边界与回绕影响（LIM-05/LIM-09）。

### 2.5 APB 配置寄存器（UG §2.6，p60-64；静态摘要）

APB：`apb_sel`、`apb_enable`、`apb_write`、`apb_addr[7:0]`、`apb_wdata[15:0]`、`apb_rdata[15:0]`、`apb_ready`；每次握手至少 2 个 `apb_clk` 周期；`apb_enable && apb_ready` 完成。已文档化的寄存器（16-bit）：

| addr | 名称 | 说明 |
|---|---|---|
| 0x00 | MODE_REG_0_ADDR | MR0 镜像（BL/CL/RBT/TM/DLL/WR/PPD；部分 R 只读、部分 R/W） |
| 0x01 | MODE_REG_1_ADDR | MR1 镜像（DLL/D.I.C[0]/Rtt_Nom[0]/AL/D.I.C[1]/Rtt_Nom[1]/Level/Rtt_Nom[2]/TDQS/Qoff + 保留） |
| 0x02 | MODE_REG_2_ADDR | MR2 镜像（PASR/CWL/ASR/SRT/Rtt_WR + 保留） |
| 0x03 | MODE_REG_3_ADDR | MR3（保留） |
| 0x04 | CTRL_MODE_DATA | bit0 enable；bit15:14 select（00 Normal / 01 MRS / 10 Self-Refresh / 11 Power Down） |
| 0x05 | STATUS_REG_DATA | bit1:0 mode_state（00 Normal / 01 Self-Refresh / 10 Power Down / 11 MRS）；bit15 busy |

`ddr3_std.v` 中 APB 信号直通 `u_ips_ddrc_top`（已验证直连，见 `FORMAL_REPORT.md`）；APB 访问行为/寄存器读回值**未实测**（A12 之外未安排 APB 专项，后续可加）。低功耗状态切换（Self-Refresh/Power Down）语义见 UG §2.6/2.7；本项目 SoC 未使用 APB（soc_top 的 `apb_*` 接法以 soc_top 为准）。

### 2.6 特性要点（UG §2.1.1，p14）

- 支持 DDR3/DDR2/LPDDR；最大数据位宽 72 bit；用户接口：精简 AXI4、APB；可配低功耗 Self-Refresh/Power Down；DDR3 最高 1066 Mbps（本配置实际 1000 Mbps）；DDR2 800 / LPDDR 400；**Burst Length 8、单 Rank**；PHY 可单独使用。
- 资源利用（UG 表 2-6，文档值，随参数/器件/版本变化）；官方 example design（`test_ddr`）的 PDS 构建日志：`pds2025_std_ip_full_build.log` compile→bitstream 8m37s；PnR 报告 `test_ddr.rtr`：**`Design Summary : All Constraints Met.`**（Setup slow：ddrphy_sysclk WNS +1.160、phy_dq_sysclk↔ddrphy +0.158/+0.279 等）。这只是 **文档/厂商 example 构建**的证据，**不是**本机对 IP 的行为验证。

### 2.7 复位/初始化（再强调）

`resetn` 需等 PLL 锁定（`pll_lock/phy_pll_lock/gpll_lock/rst_gpll_lock/ddrphy_cpd_lock`）与 `ddr_init_done=1` 后才可发 AXI 请求（UG §2.4.2 流程：上电/硬复位 → IP 初始化 → `ddrc_init_done` 拉起 → 写/读校验）；初始化期间接口行为（valid/ready）文档未给。**初始化周期/锁相时间未实测。**

---

## 3. Vendor Example Design / BIST 用法（静态分析）

`ipcore/ddr3_std/example_design/`（官方示例，`test_ddr` 顶层）：
- **测试流程**（UG §2.4.2 图 2-15）：上电/硬复位 → 等待 IP 初始化完成（`ddrc_init_done`）→ `test_main_ctrl` 控制 `test_wr_ctrl` 产生写命令/数据把 DDR 写满 → 之后随机发读写命令（`test_rd_ctrl` 校验回读数据，出错 `err_flag` 置位）。
- **典型 AXI 用法**（plaintext `rtl/test_wr_ctrl_v1_0.v` / `test_rd_ctrl_v1_0.v` / `axi_bist_top_v1_0.v`）：
  - 写控制器用 `axi_awlen`（4 bit，Simplified AXI 口）/ `axi_awvalid`，等待 `awready` 握手；写 burst 固定用 `awlen=4'd15`（16 拍）模式；带 `axi_wlast`、`axi_wstrb`、`axi_wdata`；`test_rd_ctrl` 的读长度可用随机 `random_axi_len`（4 bit）+ 可配 `fix_axi_len`。
  - `test_ddr.v` 例化 IP 并接 `axi_*`（当 `AXI_STANDARD_EN` 时用 8-bit `axi_awlen`、`axi_awsize/arsize`、`axi_awburst/arburst`、`axi_awid/arid`）；`axi_awburst/arburst` 注释同为 `//only support 2'b01: INCR`（`test_ddr.v:85,101`）。
  - 这些是 **Simplified AXI4 时代**的测试控制器（4-bit len），**不代表 Standard AXI4 的全部规则**（BIST 没有覆盖 AXI4 标准下的 lock/cache/保护、乱序/多 outstanding、错响应等）；对 A1–A15 不能直接复用其约束，只能说明厂商的典型用法。
- **官方仿真流**（UG §2.3.3，p27-28）：仿真基于 Example Design 的 Test Bench；ModelSim：进入 IP 生成目录 `/sim/modelsim`，运行 `vsim` 打开 GUI 后执行 `ctrl_phy_sim.tcl`；VCS：在 `sim/vcs` 执行 `make`。查看 `sim/modelsim/sim_file_list.f`（199 行）：里面有原始厂商安装绝对路径 `C:/pangu200_mini_example_port/...` 与 `modelsim10.2c` GTP 库引用；`sim/vcs/makefile` 定义 `+define+IPS_DDR_SPEEDUP_SIM +define+RTL_SIM +define+den4096Mb +define+x16 +define+sg187E` 等宏。**没有开源/Verilator/Icarus 流程的官方支持**。
- **官方 example 构建**：`ipcore/ddr3_std/pnr/` 是 `test_ddr`（Example Design）PDS 工程；`pds2025_std_ip_full_build.log` compile→bitstream 8m37s 完成（生成 `test_ddr.sbit`），报告 `test_ddr.rtr` = **All Constraints Met**（含 `ddrphy_sysclk` WNS +1.160 ns）。注意构建日志有 `Bitstream-2001: SCBV has not been set` 警告（PCB 设置）；本机没有 ModelSim license，这份厂商参考 demo **未在本机仿真过**。

---

## 4. 静态 lint / 结构观察（不是实测缺陷）

| 观察 | 依据 | 评估 |
|---|---|---|
| `MR1_DDR3` 等 localparam：14-bit 拼接赋 16-bit → Verilator `WIDTHEXPAND` 告警（`ddr3_std.v:230`、`ddr3_std_ddrphy_top.v:218`） | Verilator lint 输出；与 UG 表 2-31 逐位对照 | **良性**：14-bit 明确列出 bit[13:0]，bit[15:14] 保留 0，与 UG 表 2-31 一致（逐位核对通过，见 §1 说明）。**不是缺陷**，记录以免误读。 |
| `WIDTHEXPAND`：`MEM_TYPE == "DDR3"`（32-bit vs 40-bit 字符串比较）等 | Verilator lint | 良性；综合/厂商均使用该写法。 |
| `ddr3_std.v:364`：`assign ddrp_rstn = resetn;`（PHY 复位**未经** `ips2l_rst_sync_v1_3` 同步，而控制器复位经 2FF 同步） | 静态；`FORMAL_REPORT` 已证明该连接 | 属 IP 设计：PHY 复位释放直接由外部 `resetn` 决定；SoC 需保证 `resetn` 满足 PHY 复位/时钟关系（`soc_top` 用 `rst_board` 直接接 IP `resetn`；`rst_board` 的来源/复位释放由板级处理）。**潜在集成注意事项（LIM-08）**，不是已确认缺陷。 |
| `ddr3_std.v` 中 `u_ips_ddrc_top` 的 `dfi_*`、APB、AXI 端口直连 | 形式化 125 条证明 | 接线正确（不是缺陷）。 |
| 文档 vs IP 版本：UG V1.15（适用 IP ≤ V1.15）而工程 IP 为 1.16a | UG 修订记录；`ddr3_std.idf` header | 1.16a 变化未在现有文档中说明（LIM-06，需厂商确认）。 |
| 多个 AXI 主设备（SoC）使用 `rready` 逐拍拉低（见 §5） | 静态读 `hw/soc/rtl` | 与 UG“rready 需在 rvalid 有效时一直拉高”冲突 → **SoC-IP 兼容性风险（LIM-02，见 §5）**。 |

---

## 5. SoC 侧兼容性静态评估（不是 IP 实测）

本工程 `soc_top` 的 8 个 AXI 主设备（m0 fill、m1 sgm_in_dma、m2 rect、m3 pseudo_writer、m4 display_fetch、m5/m6 cam_dma、m7 lut_loader）中，涉及 **读通道**的 burst 行为（静态读 `hw/soc/rtl/soc_*.sv`）：

| 主设备 | 读 burst | RREADY 行为 | 与 UG 的 `rready 一直拉高` 要求 |
|---|---|---|---|
| `soc_display_fetch` | `ARLEN=7`（v0.13 修后 8 拍×32B=256B），`ARSIZE=5`，INCR，`ARID=0x51` | `m_axi_rready = (fst == F_WAIT_R)`；每收 1 beat 后进入 `F_PUSH`（4 拍）→ **同一 8-beat burst 内 rready 会拉低 3–4 拍** | **潜在冲突**（LIM-02）：若 IP 严格要求 rvalid 时 rready 恒 1，可能出现数据丢失/挂起；需在真实 IP 上实测（本机无法）。 |
| `soc_pseudo_writer` | `ARLEN=0`（单拍 mask 读），`ARID=0x41` | `rready=(rd_state==RD_R)`，读单拍逐次；每 burst 只有 1 beat | 单拍内 rready 在采样沿为高即可；burst 间 rready 拉低无影响（AXI4 允许） |
| `soc_rect_engine` | `ARLEN=0`，`ARID=0x21` | `rready=(es==E_R)` | 单拍，逐 burst；同上 |
| `soc_sgm_in_dma` | `ARLEN=0`，`ARID=0x11` | 单拍；`rready` 由状态机逐拍给 | 单拍 burst，逐 burst 间可拉低 |
| 写主设备（`cam_dma` m5/6 `AWLEN=7`、`pseudo_writer` m3 `AWLEN=7`、`lut_loader` m7 `AWLEN=15`、`ddr_fill` m0 `AWLEN=15`） | 写 8/16-beat，地址 256B/512B 对齐 | 无 RREADY 问题；写 burst 长度 ≤16、且均 32B 对齐 | 需实测的是 AW/W 独立性、B 响应、WSTRB 等（A6–A8、A10）。 |

其它静态点（供 P3/P4 与后续实测参考）：
- `display_fetch` 在 P1 已把 3×512B(ARLEN=15) 改为 5×256B(ARLEN=7) 对齐（0/7200 跨 4KB），避免 AXI4 4KB 边界违规；其它主设备的 burst 均为 256B/512B 对齐且单拍 32B，静态不跨 4KB。
- **Column Address Rounding（LIM-05）** 的影响取决于 column 边界大小（LIM-09 精确位段未确认）；256B 对齐 burst 若 column 边界 ≥256B 且对齐则不会跨（推断，需实测）；
- `ddr3_std.v` 的 256-bit AXI 数据总线在 SoC 中已按 `AXI_DATA_WIDTH=256` 连接（`soc_top` 实例参数一致）；`axi_wstrb` 32 bit 全 1 用于 32B beat（cam_dma/pseudo_writer/lut_loader/fill）。
- **结论（静态）**：SoC 的写通路与单拍读通路与文档描述的接口形式相容；**唯一明确看到的潜在冲突是 `soc_display_fetch` 的 `rready` 在 8-beat 读 burst 内拉低**（对照 UG 表 2-15 注）。该点已列为 P2 需优先实测项（A9/A2）；本轮因 S0 NO-GO 未能验证。

---

## 6. IP 限制 / 疑点清单（LIM）

> 类别：**[文档披露限制]** = UG/RTL 明确写的；**[文档疑点]** = 文档不清/自相矛盾需确认；**[疑似-未实测]** = 静态/文档推断可能有问题但**没有实测证据，不能定论**。用户要求“若 IP 有缺陷一定写出、不视为设计问题、不谎报”——本轮**没有实测缺陷结论**；以下为文档/静态层面的限制与疑点，需在有授权仿真器/上板后逐项验证（验证方法附后）。

| 编号 | 类别 | 内容 | 依据 | 影响 / 建议实测 |
|---|---|---|---|---|
| LIM-01 | 文档披露限制 | “Standard AXI4” 实际未提供 `awlock/awcache/awprot/awqos/awregion/awuser`、`ar*` 同名信号及 `wuser/ruser`；无 `wid`（AXI4 无）。它是 AXI4 的子集，不是完整 AXI4-F | `ddr3_std.v:37-197`；UG 表 2-12~2-15 | 对不用这些功能的主设备可用；如需 cache/保护/独占/region 语义需外加逻辑。实测：检查 master 不使用这些信号即可（静态已确认 SoC 未用）。 |
| LIM-02 | 文档披露限制（与 SoC 冲突风险） | UG：`axi_rready 需要在 axi_rvalid 有效时一直拉高`。SoC `soc_display_fetch` 在同一 ARLEN=7 burst 内每 beat 后把 rready 拉低约 4 拍 | UG 表 2-15 注（p35）；`hw/soc/rtl/soc_display_fetch.sv:135` + `F_PUSH` 状态 | **潜在接口不兼容**：可能造成读数据错/丢/挂起（未实测，不可定论）。实测：在许可仿真器或用 bram/上板给 display_fetch 发 256B 读 burst，看 rready 拉低时 IP 是否保持 rvalid/数据、是否丢拍；或把 display_fetch 改为 rready 恒 1 的缓冲接收再测。**在实测前 P3/P4 不能用真实 IP 做链路 B 的最终结论。** |
| LIM-03 | 文档披露限制 | `axi_awburst/axi_arburst` **only support 2'b01 (INCR)**（RTL 注释；UG 未展开） | `ddr3_std.v:80,97（另见 443,460）`（及 `test_ddr.v:85,101`） | FIXED/WRAP/保留编码的响应未知（可能挂死/静默错误）。实测 A3。SoC 只用 INCR（静态已确认）。 |
| LIM-04 | 文档疑点 | UG §2.8.1：`End_Address = ADDR + len * 8`（未说明单位/len 是否 awlen+1；与 256-bit 32B/beat 的 AXI 地址计算不一致） | UG p65 | 文档不可作为 burst 地址/长度依据；以实测 A2/A5 为准。也可能只是旧简化 AXI 的公式残余。 |
| LIM-05 | 文档披露限制 | Column Address Rounding：请求跨 Column 边界时 column 地址回绕（例 10-bit col，len=2 起始 0x3F8 → 第二次访问 0x000） | UG p39 说明、§2.8.2 p65 | 跨 column 边界的 INCR burst 可能不按 AXI4 线性地址递增（数据搬移/回绕）。需实测 A5（跨列/跨 4KB 构造）；本工程 burst 对齐后可能规避，但 column 边界的具体 bytes 未确认（LIM-09）。 |
| LIM-06 | 文档疑点 | 工程 IP 是 **v1.16a**，而唯一用户指南是 **V1.15（2024-08-30，适用 IP ≤ V1.15）**；v1.16a 修订内容无文档 | UG 封面/修订记录；idf header | 可能行为/时序/参数相对 V1.15 有变；需向厂商索取 v1.16a 文档/变更说明。 |
| LIM-07 | 文档未覆盖（待实测） | Outstanding 深度/同 ID/异 ID 顺序、多 outstanding、`rresp/bresp` 非 OKAY 行为、非法参数（size≠5、非对齐、4KB 跨越、WLAST 位置错、W 先于 AW、B 通道背压）的行为均未在文档中给出 | UG 无；只能实测 | 实测 A7–A11、A13。**不能把“AXI4 规范默认行为”当作本 IP 的行为来宣称**。 |
| LIM-08 | 静态观察（待确认是否限制） | `ddrp_rstn = resetn` 直连 PHY（未同步）；控制器 `ddrc_rstn` 经 2FF 同步 | `ddr3_std.v:364-371` | 板级/SoC 需保证 resetn 的释放满足 PHY 复位时序（例：与 ref_clk 异步释放是否可接受？UG 未明说）。需按 UG 约束/实测上电复位序列（A12）。 |
| LIM-09 | 推断-待确认 | 地址映射精确位段（`AXI_ADDR_SHIFT=2`、ADDRESS_MAPPING_SEL=0 → ROW+BANK+COLUMN 的位分布）及 column 边界对应 AXI 字节地址的宽度，UG 图未标 bit 号 | UG 图 2-16/2-17；`ddr3_std.v` 参数 | 影响 burst 对齐/跨列评估；需实测（A5 用不同地址观察写读/跨界）或向厂商确认。 |
| LIM-10 | 文档披露限制 | 单 Rank、Burst Length 8（特性列表）；本板 2×x16 同一 rank 的 4Gb 颗粒符合；若主板/颗粒不同需重新配置 | UG §2.1.1；idf | 对当前板（MT41K256M16XX×2）适用。 |
| LIM-11 | 未实测（流程） | IP 初始化时间、PLL lock 顺序、上电复位时序（`ddr_init_done` 何时拉高）、`mem_*` 引脚上电序列均未在本机实测 | — | 实测 A12（S0-2）；上板/厂家仿真。 |

**没有发现/也无法确认的**：本机没有跑过任何 IP 动态仿真，因此**没有“实测缺陷”可报告**；上面 LIM-01…LIM-11 是文档/静态层面的限制与疑点，**不得当作已确认的 IP 缺陷或已通过项**。任何“IP 通过/不通过”的结论都必须等可实测环境。

---

## 7. A1–A15 对照（文档/接口能说什么 vs 实测状态）

| 编号 | AXI4 特性 | 接口/文档能给出的期望 | 实测状态 |
|---|---|---|---|
| A1 | 单拍读写、256-bit | INCR、`awsize=arsize=5`、数据 256 bit；UG 表 2-12~15；响应 OKAY 假定 | **BLOCKED（未实测）** |
| A2 | burst 长度扫描 LEN 0..255 | `len+1` 拍规则（UG p42-43）；RTL 未给最大/拆分说明；UG §2.8.1 公式有疑点（LIM-04） | BLOCKED |
| A3 | burst 类型 | 仅 INCR（RTL 注释，LIM-03）；其它类型未知 | BLOCKED |
| A4 | AxSIZE | 接口有 `awsize/arsize[2:0]`；文档未说明窄传输；合理期望 size=5 正常，其它未知 | BLOCKED |
| A5 | 对齐/4KB 边界/列边界 | UG 有 Column Address Rounding 说明（LIM-05）；4KB 规则 UG 未提；地址映射位段待确认（LIM-09） | BLOCKED |
| A6 | WSTRB | 接口有 32-bit `wstrb`；UG 表 2-14 描述为写数据 strobes；字节使能/全 0/部分 strobe 行为需测 | BLOCKED |
| A7 | AW/W 通道独立性 | UG 给 AW/W 各自握手规则；W-before-AW、多 AW 后 W、背压行为未说明 | BLOCKED |
| A8 | B 通道 | 接口有 `bready/bid/bresp/bvalid`；BID 回显/BRESP 编码/背压行为未文档化 | BLOCKED |
| A9 | AR/R 通道 | 接口完整；RREADY 限制 LIM-02；多 outstanding/乱序未说明 | BLOCKED |
| A10 | ID 语义 | 8-bit `awid/arid` 端口存在；同 ID 有序/异 ID 乱序未文档化 | BLOCKED |
| A11 | 随机压力 | 无文档保证；需实测 | BLOCKED |
| A12 | 复位/初始化 | `ddr_init_done` + lock 输出存在（§2.2）；初始化时间/顺序未实测；PHY reset 直连见 LIM-08 | BLOCKED（S0-2 未跑） |
| A13 | 地址空间边界 | 1 GiB（2^30 字节，30-bit AXI 地址）；高地址/越界行为未文档化 | BLOCKED |
| A14 | 吞吐/延迟 | 理论上限 4 GB/s（1000 Mbps×32 bit）；实测无 | BLOCKED |
| A15 | 互连/仲裁 | verilog-axi `axi_interconnect` 8-master（SoC 已用，P1 未覆盖）；与真实 IP 联合未测 | BLOCKED |

---

## 8. 后续实测建议（在获得授权仿真器 / 解密源 / 上板之后）

1. **先跑 S0-2**：`ddr3_std` + 2×Micron `ddr3` 模型（`-Dden4096Mb -Dx16 -Dsg187E`）+ `tb_ddr3_top.sv`；等 `ddr_init_done`、观察 `pll_lock/gpll_lock/ddrphy_cpd_lock` 顺序；做 1 笔 AWLEN=0 写 → B → 读回；记录初始化耗时（125 MHz 周期）。
2. **优先项**：A2（LEN 扫描/是否拆分）、A5（4KB/列边界/Column Rounding 实测）、A9（rready 拉低行为，验证 LIM-02）、A3（非 INCR）、A10（ID 顺序/乱序）、A12（复位序列）。
3. 与 SoC 集成：在 P3/P4 用 `MEM=DDR3_IP` 之前，先验证 `soc_display_fetch` 的 rready 行为（LIM-02）以及所有主设备 burst 是否跨 column 边界（LIM-05/LIM-09）；否则先用 `MEM=AXI_RAM`（计划 S0-4）。
4. 向厂商确认：v1.16a vs V1.15 文档差异、UG §2.8.1 burst 公式、精确地址 bit 映射、`rready` 要求的硬性程度、outstanding/乱序与 `bresp/rresp` 编码。
5. 本机 ModelSim 若想用：需有效 license **且** 能解密 Pango `.vp` 的版本/密钥；VCS 流程需要 Synopsys 工具。当前均不具备。
