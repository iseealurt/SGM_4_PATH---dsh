# DDR3_AXI4_REPORT — DDR3 控制器 IP 单独仿真环境与行为特征报告（P2 / S0）

| 项 | 内容 |
|---|---|
| 日期 | 2026-12-22 |
| 对象 | Pango **HMIC_S v1.16a** DDR3 控制器 + PHY IP，`ipcore/ddr3_std/`（`ddr3_std`，PG2L200H-6-FBB676，Standard AXI4 256-bit / 30-bit addr / 8-bit ID） |
| 计划 | `SIM_PLAN.md` v2.1 §6（P2：cocotb 2.1.0 + iverilog 12.0 优先；S0 不可行时同一 cocotb TB 换 Verilator 后端；再不行 S0 NO-GO 降级） |
| **S0 结论** | **NO-GO** — 本机无法运行真实 IP 仿真：88/92 源文件为 IEEE-1735 加密 `.vp`；iverilog/Verilator/Yosys 不能读；ModelSim 2020.4 `vlog -sv` 能编译 `.vp`（含 `sim_lib` 仿真版）但 `vsim` license 过期；PDS 后综合网表仍保留加密 mcdq/ddrphy 黑盒。**Verilator 迁移尝试亦失败：Verilator 跳过加密块（86/86 sim_lib `.vp` → `PROTECTED` skipped → 无 top 模块）；PDS Compile Simulation Libraries 只有 ModelSim/Questa/Univista 库。** 详见 `p2_s0/S0_FEASIBILITY.md`、`p2_s0/VERILATOR_MIGRATION_ATTEMPT.md` |
| **实测数据** | **无**：`tests_run=0`；A1–A15 **全部 BLOCKED（未验证）**，没有 PASS/FAIL、没有吞吐/延迟/缺陷实测结论 |
| **行为特征** | 文档 + 静态分析（`p2_s0/DDR3_IP_BEHAVIOR_DOC.md`，UG042003 V1.15 + idf + wrapper RTL + vendor example；**不是实测**） |
| **形式化** | 明文 wrapper 连接 125/125 SAT 证明 + 5/5 负向对照被拒；`ips2l_rst_sync_v1_3` BMC16 + 时序归纳 PASS；**加密 mcdq/AXI 核心无法形式化**；见 `p2_s0/FORMAL_REPORT.md` |
| **缺陷** | **无实测缺陷（因为没跑过）**；文档/静态层面的限制/疑点 LIM-01…LIM-11 见 §4（其中 LIM-02 是 SoC 侧 `display_fetch` rready 行为与 UG 使用限制的潜在冲突，标“疑似-未实测”）；不把文档限制当设计问题、也不虚报通过 |
| 交付物 | 本报告；`p2_s0/{S0_FEASIBILITY.md,DDR3_IP_BEHAVIOR_DOC.md,FORMAL_REPORT.md,S0_RESULT.txt,各日志}`；`p2_refs/UG042003_HMIC_S_IP.txt`（UG 提取文本）；`cocotb/p2_ddr3/{run.py,tb_ddr3_top.sv,test_ddr3_axi.py,formal/**,README.md}` |

> **更正（按用户提示复核 `sim_lib` + 试迁移 Verilator）**：行为仿真应使用 **`sim_lib`（仿真版同名文件）**，不是 `rtl/`（综合版）；参考 `Reference_project/PGL50H/Behave_simulation` 的流程（`sim_lib/rtl/*.vp` + `vmap usim/ddrc/ddrphy /PDS_sim_library/...` + `vsim -L ...`）。复测：`vlog -sv` 对 `rtl` 与 `sim_lib` 的加密 `.vp` 都编译成功（Errors 0/Warnings 0；早先未加 `-sv` 的报错属调用错误）；`vsim` 因 license 过期不可用；**Verilator 迁移不可行**：`sim_lib` 的 86/86 `.vp` 被 Verilator `PROTECTED` skip → `--top-module not found`（rc=1），PDS Compile Simulation Libraries 只产 ModelSim/Questa/Univista 库（无 Verilator 选项）。本机未见 **v1.16a 的 `sim_lib`**（工程 `ipcore/ddr3_std` 无 `sim_lib` 目录；PDS 安装的 sim_lib 是 IP 1.15 时代 ddrphy v1_14/v1_15 文件）。详见 `p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`。

---

## 1. S0 可行性试探（真实执行，结论 NO-GO）

### 1.1 关键事实：IP 核心是加密的

- `ipcore/ddr3_std/rtl` 共 92 文件：**88 个 `.vp` 全部带 `pragma protect begin_protected`（IEEE-1735；Synplify encryptP1735 / Pango 密钥）**；明文只有 `rtl/ips2l_rst_sync_v1_3.v`、`rtl/pll/{ips2l_ddrphy_gpll_v1_3,ips2l_ddrphy_ppll_v1_0}.v`（+ `ddrphy/localparam.vh` 与顶层两个明文 wrapper `ddr3_std.v`、`ddr3_std_ddrphy_top.v`）。
- **mcdq 控制器（Standard AXI4 从接口/命令调度/DFI 主控）全部加密**（`rtl/mcdq/**/*.vp`、`ips2l_mcdq_wrapper_v1_9.vp` 等）；ddrphy 软逻辑也加密。
- PDS 安装目录里的旧版 HMIC_S（1.3/1.5/1.6/1.6b/1.7/1.8/1.9）同样把 mcdq 加密（旧版只把 ddrphy 换成明文）；`sim_lib` 仍是 `.vp`，无解密/预编译行为模型 → 不能用旧版/ sim_lib 代替本 IP。
- `s0_inventory.log` 为逐文件实测清单；`formal_yosys_encrypted_probe.log` 记录 sha256 与加密头。

### 1.2 尝试记录（全部真实命令 + 日志）

| 路径 | 结果 | 证据（`hw/soc/sim/reports/p2_s0/`） |
|---|---|---|
| Icarus 12.0 编译加密 `.vp` | `...ips2l_ddrphy_calib_mux_v1_0.vp:11: syntax error`（rc=2）；直接测 `ips2l_mcdq_axi_mc_v1_6.vp` 同为 syntax error | `s0_icarus_build.log`、`s0_compile_probe.log` |
| Icarus 只编译明文 wrapper | `Unknown module type: ips2l_mcdq_wrapper_v1_9`、`ips2l_ddrphy_*`、`GTP_GPLL`…（rc=23） | `s0_compile_probe.log` |
| Verilator 5.020 lint 加密 `.vp` | `%Error-BADSTDPRAGMA ... Unknown '`pragma protect'`；`%Warning-PROTECTED: encrypted section ... will be skipped`；rc=1 | `s0_verilator_build.log`（20 KB） |
| Verilator 只编译明文 wrapper | `Cannot find file containing module: 'ips2l_mcdq_wrapper_v1_9' / 'ips2l_ddrphy_*' / 'GTP_GPLL'`；rc=1 | `s0_compile_probe.log` |
| **cocotb 2.1.0 + icarus runner**（`cocotb/p2_ddr3/run.py`，118 sources：`ddr3_std` + `rtl/**` + Micron `ddr3.v` + `tb_ddr3_top.sv` + GTP 仿真源；`-g2012`，`defines={den4096Mb,x16,sg187E}`） | `runner.build` → `RuntimeError: Command failed with return code: 2`；归类 `ENCRYPTED_IP`；**tests_run=0** | `s0_icarus_build.log`、`s0_icarus_runner.log`、`S0_RESULT.txt` |
| **cocotb 2.1.0 + Verilator 后端**（同 TB，`--timing`） | `RuntimeError: Command failed with return code: 1`；归类 `ENCRYPTED_IP`；**tests_run=0** | `s0_verilator_build.log`、`s0_verilator_runner.log` |
| **ModelSim 2020.4**（UG 指定仿真器） | **`vlog -sv` 对 `rtl` 与 `sim_lib` 的加密 `.vp` 均编译成功（Errors 0 / Warnings 0）**（更正：早先未加 `-sv` 的 `vlog-13069 syntax error in protected region` 是调用错误，不是无解密密钥）；`vsim -c` 跑最小明文设计：**`Failure to obtain a Verilog simulation license ... 'qhsimvl' or 'msimhdlsim'`**（LICENSE HOSTID 不匹配/过期） | A0 Windows 实测（见 `S0_FEASIBILITY.md` §5、`VERILATOR_MIGRATION_ATTEMPT.md` §2.1） |
| 其它仿真器 | 仅找到 ModelSim（上述）；无 VCS/Questa/Xcelium/Riviera/GHDL；WSL 仅 `verilator`/`iverilog` | `s0_inventory.log` |
| PDS 后综合网表 | `ipcore/ddr3_std/pnr/.../syn_1/synthesize/test_ddr_syn.vm`（19.7 MB）中 `ddr3_std` 仍实例化保护模块 `ips2l_mcdq_wrapper_v1_9`、`ips2l_ddrphy_calib_top_v1_16`、`ips2l_ddrphy_slice_top_v1_16` 等（`PAP_HIER="hard"`+`pragma protect`）；**无解密门级网表** | A0 静态分析；`ipcore/ddr3_std/pnr/pds2025_std_ip_full_build.log` |
| Yosys 0.33 读加密 `.vp` | `ERROR: Unimplemented compiler directive or undefined macro 'pragma`（rc=1） | `formal_yosys_encrypted_probe.log` |
| 官方仿真流程（UG §2.3.3） | 仅 ModelSim（`sim/modelsim/ctrl_phy_sim.tcl`）与 VCS（`sim/vcs/makefile`）；无开源流程；vendor `sim_file_list.f` 仍带原厂绝对路径 `C:/pangu200_mini_example_port/...` | UG p27-28；`sim/**` |
| **`sim_lib`（仿真版）→ Verilator 迁移尝试**（按用户提示复核） | 用 PDS 安装 HMIC_S `sim_lib`（86 `.vp`）`verilator --lint-only -f <all .vp> --top-module ...`：**86/86 `.vp` `%Warning-PROTECTED ... will be skipped`** → `%Error: Specified --top-module ... was not found in design.`/rc=1（单文件：`No top level module found`）；GTP 明文仿真源 `GTP_CLKBUFG.v` rc=0；PDS `Compile Simulation Libraries` 仅 ModelSim/Questa/Univista（UG990003），既有 `PDS_sim_library` 是 ModelSim `.qdb` | `s0_verilator_simlib_probe.log`；`VERILATOR_MIGRATION_ATTEMPT.md` |

> 说明：cocotb runner 第一次尝试因为 `.vp` 后缀无法推断文件类型（`ValueError: Can't determine source file type ...`）而没调用编译器；A0 把源对象用 `Verilog(...)` 显式标记后重跑（`p2_ddr3/run.py` 已更新），得到了上表真实的编译器错误。`S0_RESULT.txt` 当前内容：`S0_RESULT NO-GO reason=ENCRYPTED_IP backends=icarus:ENCRYPTED_IP,verilator:ENCRYPTED_IP tests_run=0 encrypted_vp=88/88 wall_s=5.18 …`。

### 1.3 S0 判定与后果（依 SIM_PLAN §6.2）

| 步骤 | 判定 |
|---|---|
| S0-1 编译 ddr3_std+Micron（icarus） | **FAIL**（加密 `.vp`） |
| S0-2 上电→`ddr_init_done`+1 笔写读 | **未执行**（无 DUT 可跑，tests_run=0） |
| S0-3 同一 cocotb TB 换 Verilator 后端 | **FAIL**（BADSTDPRAGMA / 加密 core 无法解析） |
| S0-4 降级 | **生效**：P3/P4 必须用 `MEM=AXI_RAM`（或等价行为内存）；真实 IP 行为验证后置到有授权仿真器/解密源或上板 |

**因此本报告没有任何 A1–A15 的实测结果；`tests_run=0`，不把文档推断写成实测通过，也不宣称 IP 存在/不存在实测缺陷。**

---

## 2. DDR3 控制器 IP 行为特征（文档 + 静态分析，摘要；完整来源见 `p2_s0/DDR3_IP_BEHAVIOR_DOC.md`）

### 2.1 配置（idf/RTL 实读）

- IP：HMIC_S **v1.16a**，`ddr3_std`，PG2L200H-6-FBB676，Logos2；**DDR3**，`MT41K256M16XX`（2×x16 → x32；`ACTUAL_RATE=1000.000 Mbps`），`CLKIN_FREQ=125.000 MHz`，`DFI_CLK_PERIOD=8000 ps`；**单 Rank、Burst Length 8**（UG §2.1.1）。
- `MEM_ROW=15 / COLUMN=10 / BANK=3`（`CTRL_ADDR_WIDTH=28`）、`DQ=32 / DM=4 / DQS=4` ⇒ **`AXI_DATA_WIDTH=256`**、`AXI_ADDR_SHIFT=2` ⇒ **`AXI_ADDR_WIDTH=30`**；`AXI_STANDARD_EN=true`、`AXI_REDUCED_EN=false`；`ADDRESS_MAPPING_SEL/AXIADDR_MAPPING_SEL=0` = **ROW+BANK+COLUMN**。
- `DDR3_CL_VALUE=6`、`DDR3_CWL=6`、`AL=2`、`WR=4`、`RTT_NOM=001`、`OUTPUT_DRIVER=00`（MR0..MR3 的 localparam 与 UG 表 2-30..2-33 逐位一致；Verilator 对 MR1_DDR3 14-bit 拼接的 width 告警属良性零扩展——保留高位为 0，**不是缺陷**）。
- 生效宏（`define.vh`）：`CONTROLLER_PHY_MODE`、`AXI_STANDARD_EN`、`CS_N_EN`、`DQ0..3_EN`、`CKE/CK_DQS_EN`、`BA2_EN`、`A5/A11_DQS_EN`、`A12/13/14_EN`、`A14_DQS_EN`。

### 2.2 接口与时钟/复位（静态）

- 顶层端口：`ref_clk`、`resetn`、`core_clk`（= `ddrphy_sysclk`，AXI 时钟，由 IP 输出）、5 个 lock 输出、`ddr_init_done`；**Standard AXI4** 五通道（AW/W/B/AR/R）；APB 配置口（`apb_clk/rst_n/sel/enable/addr[7:0]/write/wdata[15:0]/ready/rdata[15:0]`）；DRAM 引脚（`mem_cs_n, mem_rst_n, mem_ck/n, mem_cke, mem_ras_n/cas_n/we_n, mem_odt, mem_a[14:0], mem_ba[2:0], mem_dqs/n[3:0], mem_dq[31:0], mem_dm[3:0]`）；调试/校准信号（详见行为文档 §2.1）。
- **缺失的 AXI4 信号**：`awlock/awcache/awprot/awqos/awregion/awuser`、`arlock/arcache/arprot/arqos/arregion/aruser`、`wuser/ruser`（AXI4 本身无 `wid`）。→ 是 **AXI4 子集**，不是完整 AXI4-F（LIM-01）。
- 复位：控制器 `ddrc_rstn` 经明文 `ips2l_rst_sync_v1_3`（clk=`ddrphy_sysclk`）同步；**PHY `ddrp_rstn = resetn` 直连（未同步）**（`ddr3_std.v:364-371,408,517`）→ LIM-08。
- 固定 tie：`ddr_zqcs_req=0`、`dfi_reset_n=1`、`force_samp_position=0`、`wrlvl_en=1`、`init_wrlvl_step=0`。初始化完成后 `ddr_init_done=1`（`ddr3_std.v:411,541`）；初始化耗时/锁顺序未实测。

### 2.3 文档记载的 AXI4 行为规则（UG042003 V1.15）

- 一次握手在 `valid && ready` 的上升沿完成；包长 = `AWLEN/ARLEN + 1`；从 `valid` 有效起 `addr/id/len`（及 `burst/size`）必须保持到握手完成（UG §2.5.2 2 写/读地址时序，p42-43）。
- 写数据：`wready` 有效指示传输；`wlast` 为一次传输结束；`wdata/wstrb` 同步发送（UG p43-44）。读数据：`rvalid`、`rlast`、`rresp/rid/rdata`。
- **`axi_rready` 的使用限制**：UG 表 2-15（p35）注原文“**axi_rready 需要在 axi_rvalid 有效时一直拉高**”——IP 侧要求（比 AXI4 对从设备常规容忍 `rready` 拉低更严格）；硬性程度需实测（LIM-02）。
- **Burst 类型**：`ddr3_std.v:80,97（另见 443,460）` 端口注释 `//only support 2'b01: INCR`（写/读 `awburst/arburst`）；其它类型行为未定义（LIM-03）。
- `bresp/rresp` 编码、多 outstanding、同/异 ID 顺序、非法参数（size≠5、非对齐、WLAST 错、W 先于 AW、B 背压）等：文档未给出（LIM-07，待实测）。
- **地址映射**：本配置 `ADDRESS_MAPPING_SEL=0` = ROW+BANK+COLUMN（UG 图 2-16）；`AXI_ADDR_SHIFT=2` → 30-bit AXI 地址。精确位段文档图未标 bit 编号（LIM-09 推断待确认）。
- **Column Address Rounding**（UG p39 说明 + §2.8.2 p65 举例）：请求在 Column 边界时 column 地址回绕——例：column 10-bit、length=2、起始 `10'h3F8` → 第二次访问地址 `10'h000`。→ 跨列边界的 INCR burst 可能不按 AXI4 线性地址递增（LIM-05，需实测 A5）。
- **UG §2.8.1 Burst 计算**（p65）：`Start_Address=ADDR; Burst_Length=len; End_Address=ADDR + len*8`——未说明单位/`len` 是否 `+1`，且与 AXI4/256-bit 32B-per-beat 不一致 → **文档疑点（LIM-04）**，不可作为依据。
- APB 配置（UG §2.6，p60-64）：寄存器 0x00–0x05：MR0/MR1/MR2/MR3 镜像、`CTRL_MODE_DATA`（Normal/MRS/Self-Refresh/Power Down 状态切换）、`STATUS_REG_DATA`（mode_state/busy）。APB 半双工，握手至少 2 个 `apb_clk`；`apb_enable && apb_ready` 完成。APB 读回值/状态切换行为未实测。
- 特性（UG §2.1.1 p14）：DDR3 最高 1066 Mbps（本配置 1000）、DDR2 800、LPDDR 400；数据位宽最大 72 bit；可配 Self-Refresh/Power Down；BL8、单 Rank；PHY Only 可选。
- vendor Example Design（`example_design/`，`test_ddr`）：BIST 流程 = 上电/硬复位→IP 初始化（`ddrc_init_done`）→ `test_wr_ctrl` 写满→随机读校验（`test_rd_ctrl`）。写控制器 `axi_awlen=4'd15`（16 拍；Simplified AXI4 的 4-bit len）等。这是 **Simplified AXI4 时代的测试控制器**，不能当作 Standard AXI4 全覆盖；官方仿真只有 ModelSim/VCS 流程（UG §2.3.3）。厂商自身 example 构建：`pds2025_std_ip_full_build.log` compile→bitstream 8m37s，`test_ddr.rtr` **All Constraints Met**（Setup slow：`ddrphy_sysclk` WNS +1.160 ns 等）——**这是厂商 example 的构建结果，不是本机行为验证**。
- 版本：**IP v1.16a 比唯一文档（UG V1.15，适用 IP≤V1.15）新**；v1.16a 差异未知（LIM-06）。

---

## 3. A1–A15 矩阵（P2 实测状态：全部 BLOCKED）

| 编号 | 测试 | 文档/接口预期（非实测） | 实测状态 |
|---|---|---|---|
| A1 | 单拍读写、256-bit | INCR、size=5 正常；期望数据回读一致、OKAY、ID 回显 | **BLOCKED（未执行，tests_run=0）** |
| A2 | Burst 长度扫描 0..255 | `len+1` 拍；最大长度/是否拆分未文档化；§2.8.1 公式疑点 | BLOCKED |
| A3 | burst 类型 | 仅 INCR（RTL 注释）；FIXED/WRAP/保留未知 | BLOCKED |
| A4 | AxSIZE | size=5 预期正常；窄传输/非 32B 行为未知 | BLOCKED |
| A5 | 对齐 / 4KB / 列边界 | Column Address Rounding 文档行为；跨 4KB/列行为未知 | BLOCKED |
| A6 | WSTRB | 32-bit strobe 存在；部分/全 0 strobe 行为待测 | BLOCKED |
| A7 | AW/W 独立性 | 仅握手规则有文档；W 先于 AW/多 AW/背压未知 | BLOCKED |
| A8 | B 通道 | BID/BRESP/背压行为未文档化 | BLOCKED |
| A9 | AR/R 通道 | RREADY 限制 LIM-02；多 outstanding/交织/乱序未知 | BLOCKED |
| A10 | ID 语义 | 8-bit ID 存在；同/异 ID 顺序未文档化 | BLOCKED |
| A11 | 随机压力 | 无文档保证 | BLOCKED |
| A12 | 复位/初始化 | `ddr_init_done`/lock 存在；时序未实测；PHY reset 直连（LIM-08） | BLOCKED（S0-2 未跑） |
| A13 | 地址空间边界 | 30-bit 地址=1 GiB；越界行为未知 | BLOCKED |
| A14 | 吞吐/延迟 | 理论上限 4 GB/s（1000 Mbps×32 bit）；实测无 | BLOCKED |
| A15 | 互连/仲裁 | `axi_interconnect` 在 SoC；与真实 IP 联合未测 | BLOCKED |

> **Gate G2 状态**：S0 有明确结论（**NO-GO + 原因/日志**，满足 §6.2 的“有明确结论”）；但 A1–A14 **未能**给出 PASS/限制（**BLOCKED，不是 PASS**）；因此 **G2 不可判定为 PASS — 记为 BLOCKED（S0 NO-GO）**。依 §6.2 S0-4，IP 行为验证后置（授权仿真器或上板），P3/P4 走 `MEM=AXI_RAM`。**不得把本文档的文档预期当作 G2 通过。**

---

## 4. 限制 / 疑点清单（LIM）— 分类、非实测缺陷

> 用户要求：**若 IP 有缺陷一定写出、不视为设计问题、不谎报**。本机 **没有跑过 IP 动态仿真**，所以**没有可报告的“实测缺陷”**；下面全是文档/静态层面的限制与疑点（详见 `DDR3_IP_BEHAVIOR_DOC.md` §6）。任何“缺陷”定性都等实测。

| 编号 | 类别 | 摘要 |
|---|---|---|
| LIM-01 | 文档披露限制 | “Standard AXI4” 缺 `awlock/awcache/awprot/awqos/awregion/awuser` 等 & `ar*`、`wuser/ruser` → AXI4 子集，非完整 AXI4-F（`ddr3_std.v` 端口表；UG 表 2-12~15） |
| LIM-02 | 文档披露限制 + **SoC 冲突风险（疑似-未实测）** | UG 表 2-15 注：`axi_rready` 需在 `axi_rvalid` 有效时一直拉高；而 SoC `soc_display_fetch` 在同一 ARLEN=7 burst 内每收 1 beat 后在 `F_PUSH`（4 拍）拉低 rready ⇒ 若 IP 严格要求，可能丢数/挂起。**未实测，不可定性为 IP 缺陷**；实测优先项（A9） |
| LIM-03 | 文档披露限制 | `awburst/arburst` 仅支持 INCR（RTL 注释）；其它类型行为未知 |
| LIM-04 | 文档疑点 | UG §2.8.1 `End_Address=ADDR+len*8` 与 AXI4/256-bit 数据不一致，口径不清 |
| LIM-05 | 文档披露限制 | Column Address Rounding：跨 Column 边界回绕（UG §2.8.2 例 0x3F8→0x000）；与 AXI4 线性递增可能不一致 |
| LIM-06 | 文档疑点 | IP v1.16a 比 UG V1.15 新，差异无文档 |
| LIM-07 | 文档未覆盖 | outstanding/乱序/`bresp/rresp` 非 OKAY/非法参数（size≠5、非对齐、4KB 跨、WLAST 错、W 先于 AW、B 背压）行为未文档化 → 只能实测 |
| LIM-08 | 静态观察（待确认） | `ddrp_rstn = resetn` 直连 PHY，未同步；控制器经 2FF 同步。外部 reset 释放需满足 PHY 复位要求 |
| LIM-09 | 推断-待确认 | 地址映射精确 bit 段（AXI_ADDR_SHIFT=2 + RBC）与 column 边界的字节宽度未在 UG 图标注；影响跨列评估 |
| LIM-10 | 文档披露限制 | 单 Rank、BL8；本板 2×x16 4Gb 同 rank 符合 |
| LIM-11 | 未实测 | 初始化时间、PLL lock 顺序、上电复位/`mem_*` 序列未实测 |

**静态良性项（不是缺陷）**：Verilator 对 `MR1_DDR3` 等 14-bit 拼接的 width 告警——逐位核对 UG 表 2-31 后确认是保留高 2 位隐式 0，与文档一致；`MEM_TYPE=="DDR3"` 等 width 告警亦良性。

---

## 5. SoC 侧兼容性静态评估（不是 IP 实测）

- 读通道仅有 `soc_display_fetch` 使用 **ARLEN>0**（v0.13 修后 ARLEN=7、ARSIZE=5、INCR、ARID=0x51、256B 对齐），其 `m_axi_rready` 在每拍后随 `F_PUSH` 拉低 → **与 LIM-02 潜在冲突，必须实测**（见 §4）。
- 其它读主设备 `pseudo_writer`（ARLEN=0）、`rect_engine`（ARLEN=0）、`sgm_in_dma`（ARLEN=0）都是单拍读，burst 间 rready 拉低符合 AXI4，不受该注直接约束。
- 写主设备：`cam_dma`/`pseudo_writer` AWLEN=7（256B 对齐）、`lut_loader`/`ddr_fill_master` AWLEN=15（512B 对齐）、32-bit WSTRB 全 1、32B 对齐；从接口形式上看与 IP 的 256-bit/INCR 面相符（但 W/AW/B 通道行为仍需 A6–A8 实测）。
- P1 已修 `display_fetch` 的 4KB 跨界（270/4320→0/7200）；其余主设备 burst 静态上不跨 4KB。Column 边界（LIM-05/LIM-09）是否被对齐 burst 跨越需在真实 IP 上确认。

---

## 6. 形式化验证结果（Yosys 0.33 + yosys-smtbmc + z3 4.8.12，详见 FORMAL_REPORT.md）

- **加密 IP 内部不可形式化**：Yosys 读 `.vp` 直接 `ERROR: Unimplemented compiler directive or undefined macro 'pragma'`（`formal_yosys_encrypted_probe.log`）。→ 无法证明 AXI 行为。
- **可做的边界内项（已真跑）**：
  1. `ddr3_std.v` wrapper 与两个黑盒 stub 的连接性质：**125/125 PROVEN**（Yosys SAT `sat -seq 1 -prove A B -verify`；含 AXI4 五通道全部信号、APB、DFI、DRAM 引脚、clocks/resets/locks/tie-offs），**5/5 故意错误对照被拒**（证明非空洞）→ `formal_conn_proof.log`、`formal/{conn_props.txt,conn_negative.txt,stubs/,run_conn_proofs.py,elab.ys}`。**只证明接线，不证明 AXI 行为。**
  2. `ips2l_rst_sync_v1_3`（明文 2FF，`sig_async=1` 作复位同步器）：`yosys-smtbmc -s z3 -t 16` BMC **PASSED**，`-i -t 8` **时序归纳 success** → `formal_rst_sync.log`、`formal/rst_sync_harness.sv`。**仅该明文模块**。

---

## 7. 交付物 / 证据索引

| 路径（相对 `hw/soc/sim/`） | 内容 |
|---|---|
| `reports/DDR3_AXI4_REPORT.md` | 本报告（验收产物） |
| `reports/p2_s0/S0_FEASIBILITY.md` | S0 尝试、加密事实、结论 NO-GO、复现命令 |
| `reports/p2_s0/DDR3_IP_BEHAVIOR_DOC.md` | 行为特征（文档+静态分析，带 UG 引用） |
| `reports/p2_s0/FORMAL_REPORT.md` | 形式化边界与结果 |
| `reports/p2_s0/{S0_RESULT.txt,s0_*.log,s0_backend_results.json,s0_inventory.log,s0_compile_probe.log,formal_*.log}` | 真实运行证据（exit code/日志） |
| `p2_refs/UG042003_HMIC_S_IP.txt` | UG042003 用户指南 V1.15 提取文本（来源 PDF 在 PDS 安装目录） |
| `cocotb/p2_ddr3/{run.py,tb_ddr3_top.sv,test_ddr3_axi.py,README.md}` | S0 runner（真实输出 NO-GO）+ 未来可用的 cocotb TB 骨架（**未运行过**，testcase 中 skip 标 A2–A15 占位） |
| `cocotb/p2_ddr3/formal/**` | 形式化脚本、stubs、性质列表、`run_conn_proofs.py`、`rst_sync_harness.sv`、`elab.ys` |

**复现**：
```bash
# WSL
SIM="/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim"
cd "$SIM/cocotb" && python3 p2_ddr3/run.py            # exit 2; last line S0_RESULT NO-GO reason=ENCRYPTED_IP ...
cat "$SIM/reports/p2_s0/S0_RESULT.txt"
```

---

## 8. 结论与下一步

1. **P2 状态**：S0 = **NO-GO（ENCRYPTED_IP）**；cocotb 2.1.0 + iverilog 12.0 与 cocotb+Verilator 后端均无法编译真实 IP；**A1–A15 未实测，全部 BLOCKED**；**Gate G2 = BLOCKED**（不是 PASS）。按 SIM_PLAN §6.2 S0-4，**P3/P4 用 `MEM=AXI_RAM`**；IP 的行为验证后置。
2. **行为特征产出**：已输出文档/静态行为特征（§2、`DDR3_IP_BEHAVIOR_DOC.md`）并明确标注“非实测”；列出 **11 条限制/疑点（LIM-01…11）**，其中 **LIM-02（RREADY 要求 vs display_fetch）为最需要优先实测的 SoC-IP 兼容性风险**。
3. **形式化产出**：wrapper 连接 125/125 证明 + 复位同步器归纳证明（不是 IP AXI 行为证明）；加密核心不可形式化的事实与证据已记录。
4. **要前进需要**（任选其一/组合）：① 有效 license 的 ModelSim/Questa（`vlog -sv` 已验证能编译加密 `.vp`）；按参考 `Reference_project/PGL50H/Behave_simulation`，用 **`sim_lib` 仿真版同名文件 + PDS `Compile Simulation Libraries` 的 usim/ddrc/ddrphy 库 + `vsim -L ...`**（需先取得 v1.16a 的 `sim_lib`，本机未见）；② 厂商不加密的仿真模型 / Verilator 版模型（Verilator 无法读 IEEE-1735 `.vp`）；③ 上板/厂商已有硬件验证数据。建议向 Pango 确认 v1.16a 文档差异、v1.16a sim_lib 与 LIM-04/09/02 问题。
5. **未完成项**：A1–A15 实测、任何吞吐/延迟数字、任何“IP 缺陷实测结论”、`MEM=DDR3_IP` 的 P3/P4 保真门限（G3-C1）——均因 S0 NO-GO 后置，需在具备条件后重跑 `cocotb/p2_ddr3/`（骨架已备，未验证）。
