# P2 DDR3 IP 单独仿真 —— ModelSim 流程（可用，2026-12-22 晚）

> 状态：**ModelSim 2020.4 已可用（license 恢复）**；真实 `ddr3_std`（HMIC_S v1.16a）+ 2×Micron DDR3 x16 模型在
> ModelSim 中完成初始化并跑通 AXI4 行为测试。本目录为源码/日志/结果；`../cocotb/`（iverilog/Verilator 路径）仍为
> S0 NO-GO 记录。

## 1. 结论/要点

- 仿真用 **`ddr3_std` 的 `rtl/`（加密 `.vp`）+ PDS 2025.2 的 GTP 明文仿真源**（`D:/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation`）。
  `vlog -sv` 可编译这些 IEEE-1735 `.vp`（Errors 0 / Warnings 0，见 `vlog_ip_compile.log`）。
  - 用户提示的 `sim_lib`（仿真版同名文件）原则正确；但本工程 `ipcore/ddr3_std` 生成目录**没有 `sim_lib`**（PDS 安装的 sim_lib 是 IP1.15 时代模块），
    而本 IP 自带的 `sim/modelsim/sim_file_list.f` 本身就引用 `./../../rtl/**` 的 `.vp`，用该列表 + ModelSim `vlog -sv` 可正常编译/仿真。故本轮使用 vendor 原始 file list（仅替换 GTP 路径）。
  - Verilator 仍不可行：Verilator 5.020 把 `sim_lib`/`rtl` 的 `.vp` 当 `PROTECTED … skipped`（86/86），无法解密（见 `../reports/p2_s0/VERILATOR_MIGRATION_ATTEMPT.md`）。
- **ModelSim vopt 坑**：默认优化（不传 `-voptargs`）时 GTP_GPLL 在复位释放后报 `(vsim-8630) Infinity results from division operation`（`GTP_GPLL.v` 965/1226 行）并卡死在 76/228 ns（delta 循环，CPU 0）。
  **加 `-voptargs="+acc"`** 后正常。本目录所有成功运行日志均带该选项。证据：`p2_s0/modelsim_sim_vendor_20us.log`（卡死）、`modelsim_sim_tb_gpll*.log`（单独 GPLL 正常）。
- 仿真环境：ModelSim SE-64 2020.4（`C:\modeltech64_2020.4\win64`）；工作目录 `C:\ddr3_p2_work\ddr3_std\sim\modelsim`（短路径、无空格；避免 `/mnt/e`）。
- 初始化（T1 运行，`sim_tb_p2_t1_bringup.log`）：`ddr_init_done` 于 **240.681 µs**（仿真时间）上升；`pll_lock`/`phy_pll_lock` 于 2.036 µs、`gpll_lock` 2.036 µs、`ddrphy_cpd_lock` 10.137 µs 上升。
  `WR_DONE addr=0x40 len=0 bid=11 bresp=0`、`RD_DONE beats=1 rlast=1`、**CHECK T1_single_wr_rd PASS**。

## 2. 复现步骤（Windows PowerShell）

```powershell
# 1) 准备短路径工作目录（复制 IP 必要文件）
$src='E:\FPGA OBJ\SGM_4_PATH - dsh\Pango_version_project\sgm_4_path_dsh\ipcore\ddr3_std'
$work='C:\ddr3_p2_work\ddr3_std'; New-Item -ItemType Directory -Force -Path "$work\sim\modelsim" | Out-Null
Copy-Item "$src\ddr3_std.v","$src\ddr3_std_ddrphy_top.v","$src\define.vh" "$work\"
Copy-Item "$src\rtl" "$work\rtl" -Recurse; Copy-Item "$src\example_design" "$work\example_design" -Recurse; Copy-Item "$src\sim" "$work\sim" -Recurse
# 2) sim_file_list.f 的 GTP 绝对路径前缀替换为本地 PDS 2025.2 的 simulation 目录 -> sim_file_list_local.f
#    (本目录 sim_file_list_local.f 即替换后的结果；原前缀 C:/pangu200_mini_example_port/ip/system_ip/ips2l_hmic_s/ips2l_hmic_eval/ips2l_hmic_s//../../../../../arch/vendor/pango/verilog/simulation)
# 3) 编译 IP + vendor example + Micron 模型（在 $work\sim\modelsim 下）
$ms='C:\modeltech64_2020.4\win64'
& "$ms\vlib.exe" work
& "$ms\vlog.exe" -sv -work work -mfcu -incr -suppress 2902 -f sim_file_list_local.f `
   -y "D:/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation" +libext+.v +incdir+../../example_design/bench/mem/ -l vlog_ip_compile.log
# 4) 编译我们自己的 TB（不是 vendor example TB）
& "$ms\vlog.exe" -sv -work work +define+IPS_DDR_SPEEDUP_SIM +define+RTL_SIM +define+den4096Mb +define+x16 +define+sg187E `
   +incdir+../../../ddr3_std tb_p2_ddr3.sv -l vlog_tb_compile.log
# 5) 运行（必须 +acc，否则 GPLL vopt 问题卡死）
& "$ms\vsim.exe" -c -lib work tb_p2_ddr3 -voptargs="+acc" -l sim_tb_p2_full.log -do "run -all; quit -f"
```

- `sim_file_list_local.f`：199 行（126 相对路径 + 73 绝对路径）——相对 file list 相对 `$work\sim\modelsim` 解析；绝对路径已全部校验存在。
- `tb_p2_ddr3_t1_bringup.sv` = 最初 T1（单拍写读）bringup；`tb_p2_ddr3.sv` = 完整测试套件（T1…T12）。
- TB 结构：`ddr3_std` 参数/端口同 `soc_top.I_ips_ddr_top`（15/10/3/32/4/4/CTRL28/shift2/AXI30/256/DEVICE_ID0），2×Micron `ddr3` x16 模型（vendor example `example_design/bench/mem/ddr3.v`，`den4096Mb,x16,sg187E`），CA 延时 `CA_FIRST_DLY=0.15ns`、`CA_GROUP_TO_GROUP_DLY=0.05ns`（同 vendor example TB），125 MHz ref_clk，reset 0.21 µs 释放，`GTP_GRS` 用厂家 TB 同样接法。
- 注意 TB 里 `force tb_p2_ddr3.i_mem[..].mem_core.disable_tdstdh/disable_trfc_max` 的 init 窗口 = vendor example TB 同样写法（仿真用）。
- Micron 模型会有 `tWLS violation … indeterminate` 警告（vendor example TB 也有），只是 timing check 警告，未导致功能失败。

## 3. 日志/证据

| 文件 | 说明 |
|---|---|
| `vlog_ip_compile.log` | IP+GTP+Micron 编译日志（Errors 0, Warnings 0） |
| `vlog_tb_compile.log` | TB 编译日志 |
| `sim_tb_p2_t1_bringup.log` | T1 bringup 运行完整日志（6.7 MB：含 Micron 模型 INFO 大量输出） |
| `sim_tb_p2_full.log` | 完整套件运行日志（见 §4） |
| `../../reports/p2_s0/modelsim_*.log` | ModelSim vopt GPLL 问题 & 最小 GPLL 正常运行的证据 |

## 4. 结果（实测；详见 `../../reports/DDR3_AXI4_REPORT.md` §2–§5）

`tb_p2_ddr3.sv`（T1–T12）单次运行：`=== SIM_DONE errors=0 checks=25 at 261857000.0 ps ===`，`Errors: 0, Warnings: 72`；
加上 A12 的手工 CHECK 行，共 **26 条 CHECK 行全部 PASS**。

| 项 | 结果 |
|---|---|
| 初始化 | `pll_lock`/`phy_pll_lock`/`gpll_lock` ↑ 2.036 µs；`ddrphy_cpd_lock` ↑ 10.137 µs；**`ddr_init_done` ↑ 240.681 µs** |
| A1 单拍写读 | PASS：0x40/id11；bid=11 bresp=0；rresp=0 rid=11 rlast=1；数据一致 |
| A2 LEN 扫描 | len=0,1,2,3,7,15,31,63,127 全部 PASS（每长度写+读回逐拍一致） |
| A6 WSTRB | 低 16 字节 strobe：高 16 字节保持、低 16 字节更新 PASS；全 0 strobe：不变 PASS |
| A5 跨 4KB | 0xFE0 + len=7 写/读按线性地址（0x1000 更新，0x0000 未被回绕写）→ PASS（未复现列回绕） |
| A9 RREADY | 基线 PASS；中途拉低 16 周期 PASS（rvalid 保持 16 周期）；周期 1-on-4-off PASS（rvalid 保持 32 周期） |
| A10 ID | BID 回显 0x61/0x62 PASS；2 笔 outstanding 读（ARID 0x51/0x52）保序返回 PASS |
| A7 W-before-AW | PASS：AW 前 wready=1 即接受 W；随后 AW→B(bid=0x91,bresp=0)；读回一致 |
| A8/A9 背压 | B：bready 低 20 周期时 bvalid 保持→后接受 PASS；R：rready 低 20 周期后拉高，数据正确 PASS |
| A13 顶地址 | 0x3FFFFFE0 写/读 PASS |
| A14 吞吐 | 128-beat 写 1328 ns=3084 MB/s；读 1360 ns=3011 MB/s（含握手开销；载荷 4096 B）PASS |

边界/压力 `tb_p2_ddr3_edge.sv`（E1 len=255 8KB 跨界、E2 16 次随机、E6 非对齐、E5 awsize=4、E3 FIXED/WRAP/RSVD）结果见报告 §5 与 `sim_tb_p2_edge.log`。


### 4.1 edge 结果（`tb_p2_ddr3_edge.sv`，`sim_tb_p2_edge.log`：`EDGE_DONE errors=0 checks=2`，`Errors: 0, Warnings: 72`；`EDGE INIT_DONE @240.681 µs`）

| 项 | 结果 |
|---|---|
| E1 len=255（256 拍、8KB、跨 4KB） | **PASS**（逐拍一致，线性） |
| E2 A11 16 次伪随机写读（len 0..7，0x50000..0x53F00） | **PASS** |
| E6 非对齐地址（0x36004, size=5, len=0） | 交易完成 bid=e6 bresp=0；读 0x36000 beat0 低 32 bit 为 X（其余与 mkpat36000 一致），beat1 全 X → 非法用法，结果异常，**未报错** |
| E5 awsize=4（16B）@0x38000 | 交易完成 bid=e5 bresp=0；读回 = {mkpat36000[255:128], mkpat38000[127:0]} → 只写低 128 bit，未按窄传输语义 |
| E3 FIXED(00)/WRAP(10)/RSVD(11) @0x30000/0x32000/0x34000 len=3 | 三者都完成 bid=e3 bresp=0；INCR 读回 beat0=mkpat40000、beat1=mkpat40001 → **全部按 INCR 线性执行**（静默忽略 burst 类型、无错误响应） |

结论：A2 len=255 PASS、A11 PASS；**A3：非 INCR 类型被当 INCR 执行（OKAY）**；**A4：size=4 只写低 128 bit；非对齐 size=5 写入异常但不报错**（均非法/未文档用法，SoC 主设备只用 size=5+32B 对齐，不受影响）；无合法用法缺陷。


### 4.2 gap-fill run（`tb_p2_ddr3_gaps.sv`，`sim_tb_p2_gaps.log`：`GAPS_DONE errors=0 checks=24 at 510137000.0 ps`，26 条 CHECK 行全 PASS，Errors 0/Warnings 72）

- A2 补全：len 4/8/16/32/64/128 全 PASS（含 len=128 跨 4KB 线性）。
- A6 补全：单字节 strobe（byte5、byte31）、随机掩码 0xA5A5_5A5A、4 拍 burst 0x0F0F_0F0F 全 PASS。
- A7/A8：多 AW（0x71,0x72）后给 W1/W2 → 依序 B 0x71、0x72，bready=0 20 周期时 bvalid 保持；数据 PASS。
- A9/A10：4 笔 outstanding len=0 读按序 PASS（RID 0x51..0x54）；同 ID 0x33 两笔按序 PASS；随机 rready 反压 8-beat PASS；特殊 ID 0x00/0x01/0x7F/0xFF PASS。
- A14：AWLEN/ARLEN=15 写 248 ns / 读 480 ns；=255 写 2576 ns（3180 MB/s）/ 读 2384 ns（3436 MB/s）；单拍读延迟 304 ns=38 core_clk；数据 PASS。
- A12：运行中复位（265.393 µs 释放）→ ddr_init_done 505.873 µs 再上升（240.480 µs）→ 写读 PASS；上电序列 mem_ck 首上升 10.302 µs、mem_rst_n↑ 12.401 µs、mem_cke↑ 17.535 µs。
- A13：最低地址 0x0 PASS；0x3FFFFFE0 起 len=7 跨 1GiB 顶 → 越界部分回绕写到 0x0000（无错误），见报告 LIM-12。
- A3 读侧 arburst FIXED/WRAP/RSVD：全部完成、rresp=0、rid 正确；Micron 模型 READ 列序列 0,8,16,24 ×3 线性，重建数据 == mkpat(64000..64003) → 按 INCR 读取。（TB 打印的 `mism=1` 是检查语句悬挂-else bug，不是数据错；记录待修。）
- A4 awsize/arsize=0..4：全部被接受并返 OKAY（awsize 写：AW/W/B 完成 bid=b8；arsize 读：每笔 1 拍 rresp=0 rlast=1 rid=b9，数据随 size 变化）；不按 AXI 窄传输语义 → 仅 size=5 + 32B 对齐可用。
- 另注意：gaps 运行的读任务加了末拍 RLAST 断言与 rresp/rid 计数；`check_burst` 的 golden 与写入同用 `mkpat()`，A3 读侧靠模型日志重建交叉验证。


### 4.3 random stress（A11，`tb_p2_ddr3_rand.sv`，`sim_tb_p2_rand.log`：`RAND_DONE errors=0 checks=1 at 496825000.0 ps`，`CHECK A11_constrained_random_400_PASS`）

- 预填 64KB（0x200000..0x20FFFF，16×128-beat 写，golden[0..2047]=mkpat(10000+i)）。
- 400 ops 约束随机：随机 len 0..7、随机字索引（不越 2048）、随机 ID（0x00/0x01/0x11/0x21/0x41/0x51/0x61/0x62/0x71/0x7F/0x80/0xAA/0xFF/0x33 等）、随机 wstrb（全1/全0/随机/两随机相与）、随机 0..3 core_clk idle gap、写→按 wstrb 更新 golden→读（rready 每周期 `$random` 随机反压）→逐拍比较；另查 RID/RRESP/RLAST。全部一致、errors=0。
- **未达计划 5k–10k 笔**（ModelSim RTL 仿真速度：init≈12–19min、prefill≈6.5min、400 ops≈8.4min，run wall 33.5min）；随机 seed 未固定（`$random` 缺省）→ A11 记为 **部分 PASS（规模限制）**。
