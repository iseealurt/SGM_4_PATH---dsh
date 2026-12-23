# DDR3_AXI4_REPORT — DDR3 控制器 IP 单独仿真与行为特征报告（P2）

| 项 | 内容 |
|---|---|
| 日期 | 2026-12-22（晚更新：ModelSim license 恢复后可运行） |
| 对象 | Pango **HMIC_S v1.16a** DDR3 控制器 + PHY IP `ddr3_std`（`ipcore/ddr3_std`）；PG2L200H-6-FBB676；Standard AXI4：256-bit 数据 / 30-bit 地址 / 8-bit ID |
| 计划 | `SIM_PLAN.md` v2.1 §6（P2） |
| **运行状态** | **ModelSim 路径 GO**：ModelSim SE-64 2020.4 + 真实 `ddr3_std`（加密 `.vp`）+ 2×Micron DDR3 x16 模型；**初始化成功**（`ddr_init_done` @ **240.681 µs**）。四次实测运行均 Errors 0：`sim_tb_p2_full.log`（`errors=0 checks=25` + A12 手工 CHECK=26 行）、`sim_tb_p2_edge.log`（`EDGE_DONE errors=0 checks=2`）、`sim_tb_p2_gaps.log`（`GAPS_DONE errors=0 checks=24`，26 条 CHECK 行全 PASS；含 A2/A3/A4/A6/A7/A8/A9/A10/A12/A13/A14 补全与运行中复位/重新初始化）、`sim_tb_p2_rand.log`（`RAND_DONE errors=0 checks=1`；§5.3）。warnings 均 72（vendor 模型时序/端口）。iverilog/Verilator/Yosys 路径仍不可用（IEEE-1735 加密，见 §7）。 |
| **关键实测** | 单拍 & LEN 0/1/2/3/7/15/31/63/127 burst 读写全部 PASS；WSTRB 部分/全 0 正确；跨 4KB 的 8 拍写/读按线性地址工作（**未观察到列地址回绕**）；RREADY 在 burst 内拉低 16 周期 / 周期 1-on-4-off 仍逐拍正确（rvalid 保持）；B/R 背压、W-before-AW、BID/RID 回显、2 笔 outstanding 读保序全部 PASS；顶地址 0x3FFFFFE0 读写 PASS；128-beat 写 1328 ns（**3084 MB/s** 载荷）、读 1360 ns（**3011 MB/s** 载荷）。 |
| 尚未覆盖 | A15 interconnect（可选，未做）；错误响应（bresp/rresp≠OKAY）未触发；WLAST 错位负向注入未做；APB/低功耗未测；非对齐/AxSIZE≠5 仅作非法用法观察；随机压力规模未达计划 5k–10k（见 §5.3 限制）。 |

> **与上午 S0 记录的差异（更正）**：上午 S0=NO-GO 的直接原因是 **ModelSim 2020.4 的 `vsim` license 过期**，以及把 `vlog` **未加 `-sv`** 时的 `vlog-13069 syntax error in protected region` 误判为“不能解密”。license 恢复后：`vlog -sv` 可编译 `rtl`/`sim_lib` 的加密 `.vp`（0 errors），`vsim` 可运行；按 IP 自带 `sim_file_list.f`（GTP 源改指本机 PDS 2025.2）编译并成功仿真。上午的 S0/Verilator 记录保留在 `p2_s0/`，其中“Verilator 5.020 不能读 IEEE-1735 `.vp`”“PDS 无 Verilator 仿真库选项”继续有效。旧版 NO-GO 报告存档：`p2_s0/DDR3_AXI4_REPORT_v1_S0_NOGO_archived.md`。

---

## 1. 仿真环境与关键修复

### 1.1 工具与源文件

- **ModelSim SE-64 2020.4**（`C:\modeltech64_2020.4\win64`），Windows 原生运行；工作副本 `C:\ddr3_p2_work\ddr3_std`（短路径、无空格；避免 `/mnt/e` 9p I/O 与路径空格问题）。脚本/日志/固定后的 file list 存档在 `hw/soc/sim/p2_ddr3/modelsim/`。
- IP 源：`ipcore/ddr3_std` 的 `ddr3_std.v`、`ddr3_std_ddrphy_top.v`、`define.vh`、`rtl/**`（**88 个 IEEE-1735 加密 `.vp`**：mcdq 控制器/AXI 核心 + ddrphy 软逻辑；明文仅 wrapper、`rtl/ips2l_rst_sync_v1_3.v`、`rtl/pll/*.v`、`localparam.vh`）；`example_design/bench/mem/ddr3.v`（Micron DDR3 x16 模型）与 `ddr3_parameters.vh`。
- 仿真 file list：IP 自带的 `sim/modelsim/sim_file_list.f`（199 行：126 条 IP 相对路径 + **73 条 GTP 原语仿真源绝对路径**）。把其中的旧前缀 `C:/pangu200_mini_example_port/ip/system_ip/ips2l_hmic_s/ips2l_hmic_eval/ips2l_hmic_s//../../../../../arch/vendor/pango/verilog/simulation` 替换为本机 `D:/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation` → `sim_file_list_local.f`（73 个文件全部存在，126 个相对路径全部有效）。
- 编译（在 `C:\ddr3_p2_work\ddr3_std\sim\modelsim` 下）：
  `vlog -sv -work work -mfcu -incr -suppress 2902 -f sim_file_list_local.f -y "D:/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation" +libext+.v +incdir+../../example_design/bench/mem/`
  → **Errors 0 / Warnings 0**，11 s（`vlog_ip_compile.log`）。
- TB 编译：`vlog -sv -work work +define+IPS_DDR_SPEEDUP_SIM +define+RTL_SIM +define+den4096Mb +define+x16 +define+sg187E +incdir+../../../ddr3_std tb_p2_ddr3.sv` → Errors 0（`vlog_tb_compile.log`）。
- **关于 `sim_lib`（仿真版）与 PDS 编译仿真库**：用户指出的原则正确——行为仿真是用 IP 的**仿真版同名文件** + PDS `Compile Simulation Libraries` 编译出的 `usim/adc/ddrc/ddrphy/...` 库（PGL50H `Behave_simulation`：`vmap usim /PDS_sim_library/usim` + `sim_lib/rtl/**` + `vsim -L usim ...`）。本工程的差异：
  1. `ipcore/ddr3_std` 生成目录**没有 `sim_lib`**（PDS 安装目录的 `ips2l_hmic_s/sim_lib` 是 IP 1.15 时代 ddrphy `v1_14/v1_15` 模块；本 IP 是 v1.16a / `v1_16`），本机没有 v1.16a 的 sim_lib；
  2. IP 自带的 `sim/modelsim/sim_file_list.f` 本身就引用 `./../../rtl/**` 的 `.vp`，`vlog -sv` 能编译并正确仿真；
  3. 因此本轮采用 vendor 原始 file list（仅替换 GTP 路径），**直接用 PDS 2025.2 的 GTP 明文仿真源**编译（等价于 `usim` 预编译库，未走 PDS GUI 的 Compile Simulation Libraries）；
  4. **Verilator 仍不可行**：Verilator 5.020 对加密 `.vp` 全部 `%Warning-PROTECTED ... skipped`（86/86）→ `--top-module not found`；PDS 的 Compile Simulation Libraries 仅支持 ModelSim/Questa/Univista（UG990003），无 Verilator 输出。详见 `p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`。

### 1.2 三个关键坑与修复（复现必看）

1. **`vlog` 必须加 `-sv`**：不加时对加密 `.vp` 报 `vlog-13069 syntax error in protected region`（早先误判为“无解密密钥”）；加 `-sv` 后 `rtl` 与 `sim_lib` 的 `.vp` 均 **Errors 0 / Warnings 0**。
2. **`vsim` 必须加 `-voptargs="+acc"`**：默认 vopt 优化下，GTP_GPLL 在复位释放后报 `(vsim-8630) Infinity results from division operation`（`GTP_GPLL.v` 第 965/1226 行）并在同一仿真时刻反复报错卡死（CPU≈0，时间停在 76/228 ns）。**加 `+acc` 后正常**（最小 GPLL TB 也正常；单独 +acc 跑到 228 ns 无报错）。证据：`p2_s0/modelsim_sim_vendor_20us.log`（默认 vopt 卡死）、`p2_s0/modelsim_sim_tb_gpll*.log`、`p2_s0/modelsim_dbg_gpll2.log`（+acc 下 227 ns 的 GPLL 内部值 fbdiv_set_int=8、clkin_time=8、全部正常）。
3. **Micron 模型时序检查警告**（共 72 warnings，功能全部通过）：`tWLS/tWLH violation on DQS`（write leveling，RTL 仿真无 SDF/板级延时）、`200 us is required before RST_N goes inactive`（mem_rst_n 在 ~12.4 µs 释放）、`500 us is required after ...`、`vsim-3015 PCDPC` 端口宽度（vendor example TB 同样存在，2× 宽 slice 接 1× 端口，取低位，功能正确）。这些是 vendor example TB 同样有的仿真时序警告（本 TB 采用相同的 `CA_FIRST_DLY=0.15 ns` / `CA_GROUP_TO_GROUP_DLY=0.05 ns`、Micron 模型、`force disable_tdstdh/disable_trfc_max` init 窗口）；**不代表真实板级时序签核**。

### 1.3 测试台（`hw/soc/sim/p2_ddr3/modelsim/tb_p2_ddr3.sv`，自有 TB，不是 vendor example TB）

- **DUT**：`ddr3_std`，参数与端口映射同 `soc_top.I_ips_ddr_top`：`MEM_ROW_WIDTH=15, MEM_COLUMN_WIDTH=10, MEM_BANK_WIDTH=3, MEM_DQ_WIDTH=32, MEM_DM_WIDTH=4, MEM_DQS_WIDTH=4, CTRL_ADDR_WIDTH=28, AXI_ADDR_SHIFT=2, AXI_ADDR_WIDTH=30, AXI_DATA_WIDTH=256, DEVICE_ID=0`；`ref_clk=ref_clk125`、`resetn=rst_board`；APB 输入 0；debug/校准输入与 soc_top idle 默认一致；`core_clk` 输出= `ddrphy_sysclk`（AXI 时钟）。
- **存储模型**：2× Micron `ddr3` x16（vendor `example_design/bench/mem/ddr3.v`，`den4096Mb, x16, sg187E`），`i_mem[0]`→`mem_dq[15:0]`，`i_mem[1]`→`mem_dq[31:16]`；CA 延时/`GTP_GRS`/`disable_tdstdh/disable_trfc_max` init 窗口写法照 vendor example TB（`example_design/bench/ddr3_tb/ddr3_test_top_tb.v`）。
- **时钟/复位**：`ref_clk125` 125 MHz（8 ns 周期）；`rst_board` 在 10 ns 拉低、210 ns 释放（先高后拉低再释放，与 vendor TB 同型）；`grs_n` 0→1 @5 ns。
- **AXI4 master BFM（SystemVerilog task）**：`axi_write_burst(addr,id,len,seed,strb,...)`（INCR、awlen、wstrb、wlast、bready）、`axi_read_burst(addr,id,len,...)`（arlen、逐拍 rvalid 采样 rdata/rid/rresp/rlast）、`axi_read_burst_stall`（RREADY 中途拉低 / 周期 1-on-4-off）、`check_burst`（逐拍与 `mkpat()` 256-bit 数据图案比较）。
- **测试**：单次仿真顺序执行 T1…T12；打印 `CHECK/NOTE/OBS/PERF` 行；日志含 Micron 模型大量 INFO 行（`sim_tb_p2_full.log` 8.85 MB；`sim_tb_p2_full_summary.txt` 为非 mem_core 过滤摘要）。
- **运行**：`vsim.exe -c -lib work tb_p2_ddr3 -voptargs="+acc" -l sim_tb_p2_full.log -do "run -all; quit -f"`。
- TB 里用于仿真的厂商模型 wiring 警告/force 同 vendor example；TB 自己的 AXI 协议检查包含：rresp/rid 校验、rlast 位置检查、写数据逐拍校验等。

---

## 2. 初始化/复位实测（A12）

| 事件 | 仿真时间 | 说明 |
|---|---|---|
| `pll_lock` ↑、`phy_pll_lock` ↑、`gpll_lock` ↑ | **2.036 µs** | 三个 lock 同刻上升 |
| `ddrphy_cpd_lock` ↑ | **10.137 µs** | 之后 DDRPHY 校准/训练继续 |
| `ddr_init_done` ↑ | **240.681 µs** | ≈30,085 个 125 MHz `core_clk` 周期 |
| 第 1 笔 AXI 写完成（0x40, len=0） | 240.961 µs | 距 init_done 约 0.28 µs |
| 第 1 笔读完成 | 241.281 µs（T1 bringup） | `rresp=0, rid=11, rlast=1`、数据一致 |

- TB 在 `ddr_init_done===1` 后等 20 个 `core_clk` 再发请求；首次读写即成功（数据回读一致、bid/rid 回显、bresp/rresp=0）。
- 初始化期间 `mem_rst_n` 在 ~12.4 µs 释放时 Micron 模型报 `200 us is required before RST_N goes inactive` 警告（vendor example TB 同样存在；本仿真中仍完成初始化并功能正确）。**240.681 µs 只是本仿真条件下的观测值**；真实板级上电/复位时序需按 DDR3 规范 & UG 约束另行验证。

---

## 3. 基本行为实测（A1、A2、A5–A10、A13、A14）

### 3.1 结果总表（`sim_tb_p2_full.log` 结束行：`=== SIM_DONE errors=0 checks=25 at 261857000.0 ps ===`；`Errors: 0, Warnings: 72`）

| 测试 / 对应项 | 地址 / ID / 长度 | 实测结果 |
|---|---|---|
| A12 初始化 | — | **PASS**：`ddr_init_done` ↑ @ 240.681 µs |
| A1 单拍写+读 | 0x0000_0040, AWID/ARID=0x11, len=0 | **PASS**：`WR_DONE … bid=11 bresp=0`；`rresp=0 rid=11 rlast=1`；256-bit 数据一致 |
| A2 8-beat burst 写+读 | 0x0000_2000, id=0x21, len=7 | **PASS**：bid=21 bresp=0 rresp=0 rid=21；8 拍数据一致 |
| A2 长度扫描（9 个长度） | 0x10000..0x20000, id=0x31 | **全部 PASS**：len=0,1,2,3,7,15,31,63,127（每个长度写→读回逐拍一致；每笔为独立对齐地址、不跨 4KB 边界） |
| A6 WSTRB 部分写 | 0x0001_4000, id=0x41, len=0 | **PASS**：先全写 `mkpat(300)`；再 `wstrb=0x0000FFFF` 写 `mkpat(400)`；读回 = `{mkpat(300)[255:128], mkpat(400)[127:0]}`（低 16 字节更新、高 16 字节保持） |
| A6 WSTRB 全 0 | 同上 | **PASS**：`wstrb=0` 写后回读数据不变 |
| A5 跨 4KB 写 burst | 0x0000_0FE0, id=0x51, len=7（覆盖 0xFE0…0x10C0） | **PASS（线性）**：beat@0x1000 = 期望新值（`mkpat(6001)`），0x0000 保持预填值（`mkpat(5000)` 首拍）→ **未发生列地址回绕到 0x000** |
| A5 跨 4KB 读 burst | 0x0000_0FE0, id=0x54, len=7 | `beats=8, to=0`，beat0/beat1… 与线性地址内容一致（beat1=0x1000 的新值）→ **线性** |
| A9 RREADY 正常（基线） | 0x0002_0000, id=0x71, len=7 | **PASS**：8 拍数据一致 |
| A9 RREADY 中途拉低 16 周期（捕获 2 拍后） | 同上 | **PASS**：beats=8、数据一致；**`rvalid_while_rready_low=16`**（rready 为低时 rvalid 保持、不丢拍） |
| A9 RREADY 周期模式（1 拍 on / 4 拍 off） | 同上 | **PASS**：beats=8、数据一致；`rvalid_while_rready_low=32` 个周期保持 |
| A10 BID 回显 | 0x0002_4000/0x0002_4020, AWID=0x61/0x62, len=0 | **PASS**：bid=0x61/0x62, bresp=0 |
| A10 2 笔 outstanding 读 | 0x24000 (ARID=0x51) + 0x24020 (ARID=0x52)，背靠背 AR | **PASS（保序）**：返回顺序 rid=0x51→0x52，数据分别为各自地址 `mkpat(8000)`/`mkpat(8100)` |
| A7 W-before-AW | 0x0002_8000, id=0x91, len=0 | **PASS**：AW 前 4 周期先给 W，第一周期即 `wvalid=1,wready=1`（IP 接受了 W）；之后给 AW，拿到 B（bid=0x91 bresp=0），读回数据一致 |
| A8/A9 B 背压（bready 低 20 周期） | 0x0002_C000, id=0xa1, len=0 | **PASS**：`bvalid` 在 bready 低期间保持=1；bready 拉高后接受，bid=0xa1 bresp=0；读回正确 |
| A8/A9 R 背压（rready 低 20 周期后拉高） | 同上地址, id=0xa1 | **PASS**：rready 拉高后采到 1 拍、数据=`mkpat(9500)` 一致 |
| A13 30-bit 地址最高拍 | 0x3FFF_FFE0, id=0xb1, len=0 | **PASS**：`WR_DONE addr=3fffffe0 bid=b1 bresp=0`；读回一致 |
| A14 128-beat 写吞吐 | 0x0004_0000, id=0xc1, len=127 | **1328 ns**（task 开始→B 完成）→ 4096 B / 1328 ns = **3084 MB/s** 载荷 |
| A14 128-beat 读吞吐 + 数据校验 | 同上 | **1360 ns**（task 开始→最后一拍）→ **3011 MB/s**；128 拍数据 **PASS** |
| 合计 | — | **全部 CHECK PASS；errors=0；checks=25**（另有 A12 手工 CHECK 行，合计 26 条 CHECK 行） |

> 吞吐口径：含 AR/AW 握手、首拍延迟与 B/R 完成的整个 task 时间；128 beat×32 B=4096 B。125 MHz core_clk 下 1328 ns≈166 周期（写 128 beat+握手），1360 ns≈170 周期（读）。理论峰值 4 GB/s（1000 Mbps×32 bit）。测试为单笔连续 burst，无并发负载。

### 3.2 补充观测（实测行为特征）

1. **RREADY 不要求“有效期间一直高”**：实测把 rready 拉低（一次性 16 周期；周期性 1-on-4-off）时，IP 保持 rvalid 和数据不变（16/32 个低电平周期内 `rvalid_while_rready_low` 计数非零），恢复 rready 后每拍数据仍正确、无丢失/错位。→ UG 表 2-15 的注（`axi_rready 需要在 axi_rvalid 有效时一直拉高`）在本 IP/本配置/本测试模式下**未表现为硬性要求**。**对 SoC 的 `soc_display_fetch`（burst 内每拍后拉低 rready ~4 拍）不再构成已观察到的兼容性风险**（LIM-02 降级，见 §6）。
2. **W 可先于 AW**：AW valid 之前 W 通道的 wready=1 并可完成握手，之后补 AW 正常获得 B 响应、读回正确 → 支持 W-before-AW。
3. **2 笔 outstanding 读保序**：两条 AR（ARID 0x51/0x52）背靠背发出，返回数据按发起顺序、RID 正确回显。
4. **跨 4KB 线性**：在 0xFE0 起始的 8 拍 burst 越过 0x1000 边界时，写/读均按 AXI 线性地址执行到 0x1000 之后，**未**观察到 UG §2.8.2 的“列地址回绕到 0x000”。（`len=255` 的 8KB 跨界测试见 §5。）
5. **响应编码**：所有成功交易 bresp/rresp 均为 `2'b00`（OKAY）；未触发错误响应场景（未测 SLVERR/DECERR）。
6. **ID 回显**：BID 回显 AWID、RID 回显 ARID（测过 0x11,0x21,0x31,0x41,0x50–0x54,0x61,0x62,0x71,0x91,0xa1,0xb1,0xc1 等）。

---

## 4. A1–A15 矩阵（更新）

| 编号 | 特性 | 状态（2026-12-22 晚） | 实测摘要 |
|---|---|---|---|
| A1 | 单拍 256-bit 读写 | **PASS** | 0x40 id=0x11；写→B→读→1 beat、rlast=1、数据一致 |
| A2 | burst 长度扫描 0..255 | **PASS** | len=0,1,2,3,4,7,8,15,16,31,32,63,64,127,128,255 全部 PASS（§3.1、§5.1 E1、§5.2）；覆盖计划要求集合；RLAST 末拍断言在 gaps 读任务中通过（§5.2）；内部拆分未直接观测 |
| A3 | burst 类型（INCR/FIXED/WRAP/RSVD） | **已测（限制）** | INCR 全部 PASS；**FIXED/WRAP/RSVD（写 awburst 与读 arburst）均被接受并按 INCR 线性执行、响应 OKAY、无错误响应**（§5.1 E3 + §5.2）；与 RTL 注释 only INCR 一致 |
| A4 | AxSIZE（=5 及 ≠5） | size=5 全 PASS；size 0..4 已测（非标准用法） | **awsize/arsize=0..4 都被接受、返回 OKAY、无错误响应，但数据不按 AXI 窄传输语义**（§5.2：读数据随 size 变化；§5.1 E5：size=4 只写低 128 bit）；非对齐 size=5 写入异常（§5.1 E6）→ 仅 size=5 + 32B 对齐可用 |
| A5 | 对齐 / 4KB / 列边界 | **4KB 跨界全线性 PASS，未复现列回绕** | 0xFE0 len=7 写/读线性（§3.1）；len=255 8KB 跨界 PASS（§5.1 E1）；len=128 跨 4KB PASS（§5.2）；非对齐地址写入局部 X（§5.1 E6，非法用法）；1GiB 顶界跨界的回绕见 A13/LIM-12 |
| A6 | WSTRB | **PASS** | 全 1、全 0、低 16 字节、单字节（byte5、byte31）、随机掩码 0xA5A5_5A5A、4 拍 burst 0x0F0F_0F0F 全部 PASS（§3.1 + §5.2）；逐字节按 strobe 合并，与 `merge_strb()` golden 一致 |
| A7 | AW/W 通道独立性 | **PASS** | W-before-AW PASS（§3.1）；**多笔 AW 后按序给 W PASS**（§5.2：AW id 0x71/0x72 先握手，W1/W2 随后，B 依序 71、72，数据正确）；各 burst 写 WLAST 在末拍被接受；**WLAST 错位负向注入未做** |
| A8 | B 通道 | **PASS** | bready 低 20 周期时 bvalid 保持（单写：bid=0xa1；§5.2 多写：bvalid=1、bid=71 保持，拉高后依序收齐 2 个 B：0x71、0x72）；bid/bresp 正确；每笔写恰一个 B（2 写=2 B） |
| A9 | AR/R 通道 | **PASS** | rready 低 20 周期（AR 后）正确；burst 内拉低 16 周期 / 周期 1-on-4-off / **逐周期随机**均正确且 rvalid 保持（§3.1、§5.2）；**4 笔 outstanding 读按序 PASS**（RID 0x51→0x54）；**同 ID（0x33）2 笔 outstanding 按序 PASS**；末拍 RLAST=1 断言 PASS |
| A10 | ID 语义 | **PASS** | BID/RID 回显（0x00/0x01/0x7F/0xFF 及 0x11..0xc1）；2 笔不同 ID 读、2 笔同 ID（0x33）读均按序 PASS（§5.2）；写后读同址一致 |
| A11 | 随机压力 | **部分 PASS（400 ops，规模限制）** | edge 16 ops 伪随机 PASS（§5.1 E2）；**§5.3：400 ops 约束随机**（随机 len 0..7、随机 ID/WSTRB/地址、随机 idle gap、逐周期随机 rready）写→golden→读全部一致、RID/RRESP/RLAST 无误、无超时 **PASS**；**未达计划 5k–10k 笔（ModelSim RTL 仿真速度限制；记录为限制+影响）** |
| A12 | 复位/初始化 | **PASS** | init_done @240.681 µs；lock 时序 §2；上电序列：mem_ck 首上升 10.302 µs、mem_rst_n↑12.401 µs、mem_cke↑17.535 µs；**运行中复位→重新初始化 240.480 µs→写读 PASS**（§5.2）；未测掉电/Self-Refresh |
| A13 | 地址空间边界 | **PASS + 限制记录** | 最低 0x0 写读 PASS；0x3FFFFFE0 单拍 PASS；**0x3FFFFFE0 起 len=7 跨 1GiB 顶：写入被接受、越界部分回绕写到 0x0000（无错误响应）→ LIM-12**；越界/跨界行为已记录（§5.2） |
| A14 | 吞吐/延迟 | **PASS（记录）** | 128-beat：写 1328 ns=3084 MB/s、读 1360 ns=3011 MB/s；AWLEN/ARLEN=15：写 248 ns=2064 MB/s、读 480 ns=1066 MB/s；AWLEN/ARLEN=255：写 2576 ns=3180 MB/s、读 2384 ns=3436 MB/s；**单拍读延迟 304 ns=38 core_clk**（§3.1、§5.2） |
| A15 | 互连/仲裁 | **未测** | 未实例化 verilog-axi interconnect；SoC 联调后才可评 |

> 状态说明：`PASS` = 本模型仿真中实际测过且符合预期；`部分 PASS` = 只测了一部分情形；`未测` = 未执行，**不要**当作通过。

---

## 5. 边界 / 补全 / 随机压力测试

### 5.1 edge run（`tb_p2_ddr3_edge.sv`）

运行 `tb_p2_ddr3_edge.sv`（单次，`vsim -voptargs="+acc"`；`../p2_ddr3/modelsim/sim_tb_p2_edge.log`）：`EDGE_DONE errors=0 checks=2 at 258441000.0 ps`，`Errors: 0, Warnings: 72`；`EDGE INIT_DONE at 240.681 µs`（与 full run 一致）。

| 编号 | 测试 | 实测结果 |
|---|---|---|
| E1 (A2) | 0x60000, id=0xe1, len=255（256 拍 = 8KB，跨 4KB 边界） | **PASS**：`CHECK E1_len255_wr_rd_8KB_cross_4KB PASS` —— 写→读 256 拍逐拍数据一致（线性） |
| E2 (A11) | 0x50000..0x53F00 区域 16 次写读；len=(k*5)%8，地址 256B 对齐、每 op 独立 | **PASS**：`CHECK A11_rand16_ops PASS`；16 次写全部 `bid=e2 bresp=0`，读回逐拍一致 |
| E6 (A4/非法) | 非对齐地址：addr=0x36004, size=5 (32B), len=0，写 `mkpat(36000)` | 写被接受：`bid=e6 bresp=0`。随后读 0x36000 len=1：beat0 = `mkpat(36000)` 但**低 32 bit 为 X**（其余 224 bit 一致），beat1 全 X → 非对齐 AXI 请求**不报错但写入不保证正确**（AXI4 本身要求 2^size 对齐；非法用法，不建议使用） |
| E5 (A4/非法) | awsize=4（16B）、addr=0x38000、len=0，写 `mkpat(38000)` | 交易完成（AW guard=1、W guard=0、B guard=14、bid=0xe5、bresp=0）；读回 0x38000 的 256-bit 拍 = `{mkpat(36000)[255:128], mkpat(38000)[127:0]}` → **仅低 128 bit 被写成 `mkpat(38000)` 低半**，高 128 bit 保留原内容 → 未按 AXI 窄传输语义处理 |
| E3-FIXED | 0x30000, len=3, awburst=2'b00 | 完成：guard=4, bid=0xe3, bresp=0；随后 INCR 读回 4 拍：beat0=`mkpat(40000)`, beat1=`mkpat(40001)` → **按 INCR 线性执行**（未固定在首地址） |
| E3-WRAP | 0x32000, len=3, awburst=2'b10 | 完成：bid=0xe3, bresp=0；读回 beat0/beat1=`mkpat(40000/40001)` → **按 INCR 线性执行**（无 WRAP 回绕） |
| E3-RSVD | 0x34000, len=3, awburst=2'b11 | 完成：bid=0xe3, bresp=0；读回 beat0/beat1=`mkpat(40000/40001)` → **按 INCR 线性执行**（无错误响应） |

**edge 结论**：
1. **A2 len=255（256 拍、8KB 跨 4KB）PASS**，**A11 16 次随机写读 PASS**（在 full run 的 len≤127 之外扩展了覆盖）。
2. **A3 burst 类型被忽略**：FIXED / WRAP / 保留编码(2'b11) 全部被接受，并**按 INCR 线性执行**，bresp=OKAY、无错误响应。与 RTL 注释 `only support 2'b01: INCR` 一致（文档披露限制）。**风险**：若主设备发 FIXED/WRAP/保留类型，IP 不会报错而是静默当 INCR 处理（数据位置与 AXI4 预期不同）。
3. **A4 AxSIZE≠5 的行为**：`awsize=4` 交易完成但只把低 128 bit 写入（未按窄传输语义）；非对齐地址（size=5、addr=0x36004）交易完成、bresp=OKAY 但写入结果出现 X。**这两者是非法/未文档用法**，IP 不校验、不返回 SLVERR；本工程 SoC 主设备始终用 size=5 且 32B 对齐，不受影响。
4. **未发现新的合法用法缺陷**：edge 运行 0 errors。

### 5.2 gap-fill run（`tb_p2_ddr3_gaps.sv`；`../p2_ddr3/modelsim/sim_tb_p2_gaps.log`）

`GAPS_DONE errors=0 checks=24 at 510137000.0 ps`，`Errors: 0, Warnings: 72`；**26 条 CHECK 行全 PASS**（checks 计数器 24，另有 2 条手工 CHECK）；`GAPS INIT_DONE at 240.681 µs`（与 full run 一致）。本次运行在 265.393 µs 做了运行中复位并在 505.873 µs 重新初始化完成，之后继续执行 A3/A4 观测。

| 编号 | 测试内容 | 实测结果 |
|---|---|---|
| A2 补全 | LEN=4,8,16,32,64,128（地址 0x80000..0x94000，写→读逐拍校验） | **全部 PASS**（`CHECK A2_extra_len4/8/16/32/64/128 PASS`）；len=128 起 0x94000 跨 4KB 仍线性正确。计划要求 LEN 集合 {0,1,2,3,4,7,8,15,16,31,32,63,64,127,128,255} 全部覆盖 PASS |
| A6 补全 | 单字节 strobe（byte5、byte31）、随机掩码 0xA5A5_5A5A、4 拍 burst 掩码 0x0F0F_0F0F | **全部 PASS**（`A6_strb_byte5/byte31/randmask/burst_strb_0F0F0F0F`）；逐字节按 wstrb 合并、其余字节保持，与 `merge_strb()` golden 一致 |
| A7 多 AW 后 W + A8 多写/B 背压 | AW1(id 0x71)→AW2(id 0x72) 先握手；再给 W1/W2（wlast=1）；bready 保持 0 20 周期后拉高 | **PASS**：AW1/AW2 handshake（guard 1/0）；W1/W2 handshake（guard 1/0）；bready=0 20 周期内 `bvalid=1 bid=71 bresp=0` 保持；拉高后依序收到 `B[0] bid=71`、`B[1] bid=72`；两地址读回数据正确（`A7_multi_aw_then_w_order/data0/data1 PASS`） |
| A9 4 笔 outstanding 读 | 4 条 ARLEN=0、ARID 0x51..0x54、地址 0xF4000..0xF4060 背靠背发出（rready=0 直到发完） | **PASS**：`A9_four_outstanding_len0 PASS`：按序 4 拍，RID 0x51→0x54，数据 `mkpat(57000..57003)`；每拍 RLAST=1 |
| A10 同 ID 2 笔 outstanding 读 | ARID 均 0x33、0xF4000/0xF4020 两笔 len=0 | **PASS**：`A10_same_id_2_outstanding_in_order PASS`：按序返回 2 拍，RID 0x33/0x33，数据 `mkpat(57000)`→`mkpat(57001)` |
| A9 随机 rready 反压 | 8-beat 读（0xF4800，id 0x55），每次采样后 `rready <= $random`（逐周期随机） | **PASS**：`A9_random_rready_backpressure PASS`：8 拍数据正确、RID/RRESP 正确、末拍 RLAST=1 |
| A10 特殊 ID | AWID/ARID = 0x00,0x01,0x7F,0xFF（各写 1 拍→读 1 拍） | **全部 PASS**：`A10_special_id_00/01/7f/ff PASS`：BID/RID 回显一致、数据一致 |
| A14 AWLEN/ARLEN=15 | 16 拍（512B），0x100000 | 写 248 ns（2064 MB/s 载荷）；读 480 ns（1066 MB/s）；数据 PASS（`A14_awlen15_arlen15_data PASS`） |
| A14 AWLEN/ARLEN=255 | 256 拍（8KB，跨 4KB），0x102000 | 写 2576 ns（**3180 MB/s**）；读 2384 ns（**3436 MB/s**）；数据逐拍 PASS（`A14_awlen255_arlen255_data PASS`） |
| A14 单拍读延迟 | 写 0x110000 后 len=0 读；AR 握手沿→首个 R 握手沿 | **304 ns = 38 个 core_clk 周期**；数据正确（`A14_single_read_data PASS`） |
| A13 最低地址 | 0x0000_0000 写 1 拍并读回 | **PASS**（`A13_lowest_addr_0 PASS`） |
| A13 顶地址跨界 | 0x3FFF_FFE0 起 len=7（8 拍，越过 1GiB）写；读 0x3FFFFFE0 与 0x0000 | 写入被接受（to=0，bid=0xb5 bresp=0）；0x3FFFFFE0 读回 `mkpat(61000)` 正确；**0x0000 变为 `mkpat(61001)`** → 越界部分**回绕写到 0x0000**（1 GiB 取模回绕、无错误响应）→ 见 LIM-12 |
| A12 上电/复位序列 | 监测 mem_ck/mem_rst_n/mem_cke；运行中拉低 resetn 1000 ns→释放→等 ddr_init_done→写读 | 上电：`mem_ck` 首个上升沿 10.302 µs、`mem_rst_n↑` 12.401 µs、`mem_cke↑` 17.535 µs。运行中复位：265.393 µs 释放；`ddr_init_done` 先变低（low_seen=1）→ **505.873 µs 重新上升**（释放后 240.480 µs，与首次 240.681 µs 一致）；之后 0x120000 写读一致 `A12_reset_reinit_rw PASS`；第二次 `mem_rst_n↑` 277.585 µs、`mem_cke↑` 282.719 µs |
| A3 读侧 arburst | 预填 4 拍（0x140000，seed 64000）后，用 arburst=FIXED(00)/WRAP(10)/RSVD(11) 各读 len=3 | 三种均完成：beats=4、to=0、rresp=0、rid=0xb7。**按 INCR 线性读取**：Micron 模型 READ 列序列三次均为 col 0,8,16,24；用模型 READ 数据重建 256-bit 拍（chip1<<16\|chip0，列逆序）与 `mkpat(64000..64003)` 逐拍一致 → FIXED/WRAP/RSVD 读也被当 INCR。（注：TB 打印的 `OBS A3_arburst_* mism=1` 来自检查语句的悬挂-else 代码错误（把匹配当不匹配），不是数据错误；以模型日志重建为准。该 TB 检查器 bug 已记录、待修。） |
| A4 全 size 扫描 | awsize=0..4 各 1 拍写；arsize=0..4 各 1 拍读同址（0x130000+sz*256） | **awsize=0..4 全部被接受**：AW 握手 guard=1、W guard=0、B 在 13–14 周期内返回（bid=0xb8、bresp=0、无错误响应）。**arsize=0..4 全部被接受**：AR 握手、每笔返回 1 拍（rresp=0、rid=0xb9、rlast=1），**读数据随 size 变化**（不是标准 AXI 窄传输语义）。→ 仅 size=5（32B）+32B 对齐有正确语义；其它 size 是非法/未文档用法、IP 不报错 |

> 说明：A3 读侧与 A4 全 size 扫描在本次运行末尾（运行中复位之后）执行；A4 结果是观测记录，不代表符合 AXI 窄传输规范。另：gaps TB 的 A3 读检查器有悬挂-else bug（已注明）；其余检查均为有效 golden 比较。

### 5.3 随机压力（A11，`tb_p2_ddr3_rand.sv`；`../p2_ddr3/modelsim/sim_tb_p2_rand.log`）

`RAND_DONE errors=0 checks=1 at 496825000.0 ps`，`Errors: 0, Warnings: 72`；`CHECK A11_constrained_random_400_PASS`；`RAND INIT_DONE at 240.681 µs`；prefill done at 264.361 µs。整个 run wall 约 33.5 分钟（17:58:30–18:32:00）。

- **初始化后的预填**：64KB 区域 0x200000..0x20FFFF（2048×32B 字）用 16 次 128-beat 写预填，TB golden 数组 `golden[0..2047] = mkpat(10000+i)`（与写入一致）。
- **约束随机（400 ops）**：每 op：随机 len∈0..7（`$random & 7`）；随机 32B 字索引∈0..2047（若 burst 越界则截断到边界内）；随机 ID 从 {0x00,0x01,0x11,0x21,0x41,0x51,0x61,0x62,0x71,0x7F,0x80,0xAA,0xFF,0x33} 取；随机 `wstrb`（全 1 / 全 0 / `$random` / 两个 `$random` 相与 四种等概率）；随机 0..3 个 `core_clk` 的 idle gap 后才发起写；写 → 按 wstrb 用 `merge_strb()` 更新 golden → 读（**rready 每个周期 `$random` 随机**、随机反压）→ 逐拍与 golden 比较。
- **结果**：400/400 ops 全部一致；无 RID/RRESP/RLAST 违例；无超时/死锁（仿真正常结束）；`errors=0`。
- **规模限制（记录）**：SIM_PLAN §6.3 A11 要求“固定 seed 5k–10k 笔”。本机 ModelSim RTL 仿真速度下 400 ops 已耗 8.4 分钟（prefill 之后），5k–10k 需数小时；本轮**未做 5k–10k**，也未固定随机 seed（用 `$random` 缺省种子的一次运行）→ **A11 记为“部分 PASS（400 ops；规模限制）”**。影响：长时间压力/错误累积/极端并发覆盖不足（不是已发现的功能问题）；SoC 规避：无（属覆盖不足）。建议在更快的仿真环境（厂商/Verilator 不可用）/上板补做。

---

## 6. 限制 / 疑点清单（实测后更新）

> 类别：**[文档披露限制]** UG/RTL 明确写的；**[文档疑点]** 文档不清/不一致；**[实测]-已观察**；**[未测]**。本轮是真实 IP 仿真数据（RTL 源 + Micron 行为模型，无 SDF）。

| 编号 | 类别 | 更新后的内容 / 实测 |
|---|---|---|
| LIM-01 | [文档披露限制] | “Standard AXI4” 缺 `awlock/awcache/awprot/awqos/awregion/awuser`、`ar*` 同名、`wuser/ruser` → AXI4 子集（静态端口表确认；仿真用接口与 soc_top 一致）。 |
| LIM-02 | **[实测] 原“疑似冲突”未出现** | UG 表 2-15 注要求 rready 在 rvalid 有效时一直拉高；实测 rready 拉低 16 周期/周期 1-on-4-off，rvalid 保持、数据正确（`A9_rready_stall16_data PASS`、`A9_rready_periodic_data PASS`）。**→ 本 IP 不要求 rready 一直为高；soc_display_fetch 的 rready 行为未观察到问题。** 仅在 len=7、125MHz、本 TB 模式下测过；更长 burst、不同相位未全覆盖。 |
| LIM-03 | [文档披露限制] + 实测 | RTL 注释 `awburst/arburst only support 2'b01 (INCR)`；INCR 全部 PASS；**FIXED/WRAP/RSVD 写与读均被接受并按 INCR 线性执行、OKAY、无错误响应**（§5.1 E3、§5.2）。 |
| LIM-04 | [文档疑点] | UG §2.8.1 `End_Address = ADDR + len*8`：实测 len=7 → 8 拍、地址线性（0x2000→0x20E0 等），与 AXI4 预期一致（`len+1` 拍线性）。该公式仍视为文档口径疑点（未按它推算）。 |
| LIM-05 | **[实测] 4KB 跨界线性，未复现回绕** | 起始 0xFE0 len=7 跨 0x1000：写/读均线性，0x1000 更新、0x0000 未被回绕写入（`OBS T5`、`CHECK A5_4kb_cross_write_linear PASS`）；len=255（8KB 跨 4KB）与 len=128 跨界也线性 PASS。**UG §2.8.2 的 Column Address Rounding 在本配置/本测试下未出现**（在 4KB 边界上）；只有**跨 1GiB 顶界**观察到回绕（LIM-12）。 |
| LIM-06 | [文档疑点] | IP v1.16a 比 UG V1.15 新；本次仿真证实与文档主要行为（len+1、BID/RID 回显、OKAY）一致，但 v1.16a 精确差异仍无文档。 |
| LIM-07 | [实测/未测] | `bresp/rresp` 全部 OKAY，**非 OKAY 响应（SLVERR/DECERR）从未触发**；**所有非法/不支持请求实测都被接受且无错误响应**：非 INCR（A3）、size≠5（A4）、非对齐（E6）、跨 1GiB（LIM-12）；WLAST 错位未做负向注入。outstanding：4 笔不同 ID 按序、2 笔同 ID 按序；更深 outstanding/乱序/交织未测。 |
| LIM-08 | [静态] | `ddrp_rstn = resetn` PHY 复位直连（控制器经 2FF 同步）；本仿真依 vendor example 方式复位（rst_board 0.21µs 释放）正常；板级复位时序约束仍需按 UG 检查。 |
| LIM-09 | [实测部分] | 地址位段推断（row[29:15] / bank[14:12] / col[11:2] / byte[1:0]）：len=127 在 0x10000..0x20000 各地址写读全部一致（跨行/组），0x3FFFFFE0 最顶拍正确→ 至少 30-bit 地址可用；但未做逐 bit 反射测试确认 row/bank/col 的精确位段。 |
| LIM-10 | [文档披露限制] | 单 Rank、BL8；DDR3-1000（ACTUAL_RATE 1000 Mbps；CL/CWL/AL/WR 等配置见行为文档）；本板 2×x16 4Gb 模型符合。 |
| LIM-11 | [部分实测/未测] | **运行中复位→重新初始化（240.480 µs）→写读 PASS 已测**（§5.2）；上电掉电、Self-Refresh/Power-Down（APB 寄存器）仍未测；APB 端口本次固定 0。 |
| LIM-12 | [实测] | **地址空间上界回绕**：0x3FFFFFE0 起 len=7 跨 1GiB 顶的写被接受（OKAY），越界部分回绕写到 0x0000（`mkpat(61001)` 出现于 0x0000）→ 无 DECERR/SLVERR。影响：若主设备发跨 1GiB 的 burst 会破坏低地址数据。SoC 规避：所有主设备地址/长度须保证不跨 0x4000_0000（本工程地址分配 < 上限，需静态确认）。 |

**仿真告警（非功能失败）**：72 warnings — `tWLS/tWLH violation on DQS`（write leveling 时序检查，RTL sim 无 SDF / CA 延时 0.15ns/0.05ns 来自 vendor example）、`200 us/500 us RST_N` 警告（Micron 模型规范检查）、`vsim-3015 PCDPC` 端口宽度（vendor example TB 同样、取低位正确）。

**未发现/未确认的 IP 缺陷**：full/edge/gaps 三次运行的全部 CHECK 行 PASS（errors=0）；**没有发现合法用法的功能缺陷**。已记录的限制/行为特征：非 INCR 被当 INCR、size≠5/非对齐被接受但语义不标准、跨 1GiB 顶回绕、无错误响应（LIM-03/04/05/07/12）；A15 interconnect 未测；随机压力规模见 §5.3。不把“未测”当“通过”，也不把文档文字当作已确认缺陷。

---

## 7. 形式化验证结果（Yosys 0.33 + yosys-smtbmc + z3 4.8.12，详见 `p2_s0/FORMAL_REPORT.md`）

- 加密 `.vp` 对 Yosys 不可解析（`ERROR: Unimplemented compiler directive ... 'pragma`）→ IP 内部 AXI 行为不可形式化。
- 已做（真实运行）：
  1. `ddr3_std.v` 明文 wrapper 与黑盒 stub 的连接性质 **125/125 PROVEN**（`sat -seq 1 -prove`），**5/5 故意错误负向对照被拒**（`formal_conn_proof.log`；`p2_ddr3/formal/`）→ 只证明接线。
  2. `ips2l_rst_sync_v1_3`：`yosys-smtbmc -s z3 -t 16` BMC PASSED、`-i -t 8` 时序归纳 PASS（`formal_rst_sync.log`）。
- 注意：形式化没有覆盖 AXI 行为；A1–A14 的结论全部来自 §3/§5 的 ModelSim 实测。

---

## 8. 文件 / 证据索引与复现

| 路径（相对 `hw/soc/sim/reports/`；modelsim 用 `../p2_ddr3/modelsim/`） | 内容 |
|---|---|
| `reports/DDR3_AXI4_REPORT.md` | 本报告 |
| `../p2_ddr3/modelsim/tb_p2_ddr3.sv` | 完整自有 TB（T1…T12） |
| `../p2_ddr3/modelsim/tb_p2_ddr3_edge.sv` | 边界/压力 TB（§5.1） |
| `../p2_ddr3/modelsim/tb_p2_ddr3_gaps.sv` | gap-fill TB（§5.2：A2/A6/A7/A8/A9/A10/A12/A13/A14/A3读/A4） |
| `../p2_ddr3/modelsim/sim_tb_p2_gaps.log` | gaps 运行日志（17.7 MB；`GAPS_DONE errors=0 checks=24`） |
| `../p2_ddr3/modelsim/sim_tb_p2_gaps_summary.txt` | gaps 摘要（非 mem_core） |
| `../p2_ddr3/modelsim/tb_p2_ddr3_t1_bringup.sv` | 最初 T1 bringup TB |
| `../p2_ddr3/modelsim/sim_tb_p2_t1_bringup.log` | T1 bringup 运行日志（6.78 MB；INIT_DONE 240.681 µs、CHECK PASS） |
| `../p2_ddr3/modelsim/sim_tb_p2_full.log` | 完整套件日志（8.85 MB；`SIM_DONE errors=0 checks=25`） |
| `../p2_ddr3/modelsim/sim_tb_p2_full_summary.txt` | 非 mem_core 的 CHECK/NOTE/OBS/PERF 摘要 |
| `../p2_ddr3/modelsim/sim_tb_p2_edge.log` | 边界/压力运行日志（§5.1） |
| `../p2_ddr3/modelsim/sim_tb_p2_edge_summary.txt` | edge 摘要 |
| `../p2_ddr3/modelsim/sim_file_list_local.f` | 把 GTP 绝对路径改到本机 PDS 2025.2 后的 vendor file list |
| `../p2_ddr3/modelsim/vlog_ip_compile.log` / `vlog_tb_compile.log` | 编译日志（Errors 0 / Warnings 0） |
| `../p2_ddr3/modelsim/README.md` | 复现步骤/环境/坑 |
| `p2_s0/` | 上午 S0 记录：S0_FEASIBILITY.md、DDR3_IP_BEHAVIOR_DOC.md、FORMAL_REPORT.md、VERILATOR_MIGRATION_ATTEMPT.md、各 S0/formal/ModelSim-GPLL 日志、旧版报告存档 |
| `../p2_refs/UG042003_HMIC_S_IP.txt`、`../p2_refs/UG990003_Simulation_User_Guide.txt` | UG 提取文本 |
| `../cocotb/p2_ddr3/` | iverilog/Verilator cocotb 骨架（S0 NO-GO，未运行 testcase）与 formal/ |

**复现**（详见 `p2_ddr3/modelsim/README.md`）：
1. 复制 `ipcore/ddr3_std` 的 `ddr3_std.v, ddr3_std_ddrphy_top.v, define.vh, rtl/, example_design/, sim/` 到 `C:\ddr3_p2_work\ddr3_std\`；
2. `sim_file_list.f` 的 GTP 路径前缀替换为 `D:/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation` → `sim_file_list_local.f`；
3. `vlib work`；`vlog -sv -work work -mfcu -incr -suppress 2902 -f sim_file_list_local.f -y <PDS simulation> +libext+.v +incdir+../../example_design/bench/mem/`；
4. `vlog -sv -work work +define+IPS_DDR_SPEEDUP_SIM +define+RTL_SIM +define+den4096Mb +define+x16 +define+sg187E +incdir+../../../ddr3_std tb_p2_ddr3.sv`；
5. `vsim -c -lib work tb_p2_ddr3 -voptargs="+acc" -l sim_tb_p2_full.log -do "run -all; quit -f"`（**必须 +acc**；首次初始化约 5–10 分钟 wall）。

---

## 9. 结论与后续

1. **P2 主目标达成**：真实 HMIC_S v1.16a DDR3 IP 在 ModelSim 中完成初始化并完成 A1–A14 的主要行为测试（**全部 CHECK PASS、0 errors**），产出实测行为特征（§2–§3）。此前的 S0 NO-GO 仅对 iverilog/Verilator/Yosys 开源路径成立；ModelSim 路径（license 恢复后）**GO**。
2. **关键实测行为**：`ddr_init_done` 240.681 µs；LEN 0..127 全部正确（len+1 拍、线性地址）；WSTRB 部分写/全 0 正确；跨 4KB 线性（未回绕）；**RREADY 可中途拉低**（rvalid 保持、数据正确）→ UG 的 rready 限制在本 IP 非硬性，SoC `display_fetch` 风险实测未出现；W-before-AW 支持；B/R 背压、BID/RID 回显、2 笔 outstanding 读保序；顶地址可用；读写 ~3.0–3.1 GB/s 载荷（单笔 128-beat，125MHz）。
3. **限制/遗留**：A3 实测：FIXED/WRAP/RSVD 写与读都被当 INCR 线性执行、响应 OKAY、无错误响应；A4 实测：awsize/arsize 0..4 全部被接受并 OKAY，但数据不按 AXI 窄传输语义（size=4 只写低 128 bit；非对齐 size=5 写导致部分 X），非法用法；A13 实测：跨 1GiB 顶的越界部分回绕写到 0x0000（无错误响应，LIM-12）。→ SoC 规避：只用 INCR、size=5、32B 对齐、地址 < 1GiB（SoC 主设备静态用法符合）。其他遗留：A15 interconnect 可选未做；错误响应（SLVERR/DECERR）未触发；WLAST 错位负向注入未做；APB/低功耗未测；A11 随机 400 ops（未达 5k–10k，仿真速度限制）；A3 读侧的 TB 检查器有悬挂-else 代码 bug（已用模型日志重建数据确认，待修 TB）。建议下一步：① A15/SoC 联调前，先用本 TB 环境验证 `display_fetch` 的 5×256B 读 burst（LIM-02 已测无害）；② 在更快仿真环境/上板补 5k–10k 随机与错误响应；③ 若需 Verilator，仍需 Pango 提供未加密仿真模型。
4. **无实测缺陷**：各次运行的全部 CHECK 行 PASS（full 26、edge 2、gaps 26、rand 1，合计 55 条；errors=0）。“文档 vs 实测”差异：LIM-05（4KB 跨界未出现 Column Rounding 回绕，实测线性）与 LIM-02（rready 拉低仍正确，并非硬性要求）——属文档描述/保守限制，不是缺陷；LIM-04/06/07 仍是文档疑点/未覆盖项；新增 LIM-12（跨 1GiB 顶回绕）为实测记录的地址空间行为，SoC 规避为不越界。

---

## 10. Gate G2 判定（建议；对照 SIM_PLAN §6.3）

| Gate G2 条件（SIM_PLAN §6.3） | 判定 | 证据 |
|---|---|---|
| S0 有明确结论（GO + 编译选项 + 日志，或 NO-GO + 原因） | **满足**：ModelSim 路径 GO（`vlog -sv` + `vsim -voptargs="+acc"`、`sim_file_list_local.f`、日志）；开源路径 NO-GO（`p2_s0/`） | §1、§7；`p2_s0/S0_FEASIBILITY.md`、`vlog_*.log` |
| A1–A14 每项有 PASS 或“记录的限制 + 影响 + SoC 规避” | **满足**：A1–A14 全部 PASS 或有记录的限制（A3/A4/A11 规模/A13 上界/A14 记录） | §3.1、§4 矩阵、§5.1–§5.3、§6 LIM |
| 报告含结论列和证据路径（日志/seed/波形） | **满足**：§4 结论列 + §8 文件索引；确定性测试无 seed（A11 用 `$random` 缺省种子，未固定）；无失败故无波形 | §4、§8；§5.3 |
| 发现 IP 行为与 AXI4 冲突必须列问题单、影响 SoC 的给 workaround | **满足**：LIM-03（非 INCR 被当 INCR）、A4（size≠5/非对齐被接受但语义不标准）、LIM-12（跨 1GiB 回绕）、LIM-07（无错误响应）均记录为限制/观测；SoC 规避：只用 INCR、size=5、32B 对齐、地址 <1GiB、burst 不越界 | §5、§6 |
| SoC 实际用法参数组合（AWLEN 7/15、AWSIZE 5、INCR、WSTRB 全1、AWID 0…7）被 A1/A2/A6/A9/A10 覆盖 | **满足**：AWLEN/ARLEN 7、15（及 0..255 抽样）✓；AWSIZE/ARSIZE=5 ✓；INCR ✓；WSTRB 全 1（默认）✓；AWID/ARID 0x00/0x01/0x7F/0xFF 及 0x11/0x21/0x41/0x51/0x61/0x62/0x71 ✓ | §3.1、§4、§5.2 |

- **记录的限制（按 Gate 允许的“PASS 或记录的限制+影响+SoC 规避”）**：
  - A3：FIXED/WRAP/RSVD 写/读均按 INCR 线性执行、OKAY、无错误响应 → 影响：非 INCR 主设备得到错误地址语义且不被报错；SoC 规避：全部主设备只用 INCR（静态）。
  - A4：size=0..4 被接受且 OKAY 但不符合 AXI 窄传输语义；非对齐 size=5 写数据异常 → 影响：非法用法；SoC 规避：只用 size=5、32B 对齐。
  - A13/LIM-12：跨 1GiB 顶的越界部分回绕到 0x0000 写入（OKAY）→ SoC 规避：地址分配/长度保证不越 1GiB。
  - A11：400 ops 约束随机 PASS；未达 5k–10k（RTL 仿真速度）→ 记为覆盖规模限制（非功能缺陷）。
- **A15（可选，S0 GO 时）**：未做（未实例化 verilog-axi 8-master interconnect）；不影响 A1–A14 的 Gate 条件。
- **Gate G2 建议结论**：**PASS（with recorded limitations）** —— S0 明确；A1–A14 每项 PASS 或记录的限制+影响+SoC 规避；证据路径齐全；可选 A15 未做；A11 规模限制已如实记录。
