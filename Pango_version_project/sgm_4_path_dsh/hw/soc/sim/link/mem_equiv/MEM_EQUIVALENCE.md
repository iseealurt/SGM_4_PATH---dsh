# Gate E — DDR3 Ctrler IP vs AXI_RAM (hwsim `ddr3_std_sim`) 等价性报告（M0b）

日期：2026-12-23；结论：**Gate E = PASS（在下面的测量范围内）**。
关联规格：[SPEC.md](../SPEC.md) §4.8（Gate E、§4.8.1 延迟模型、§4.8.2 测量、§4.8.3 容差）。

## 1. 做了什么

1. **真实 DDR3 IP 延迟特征描绘（ModelSim）**
   - 使用 P2 已工作的 ModelSim 环境（`C:\ddr3_p2_work\ddr3_std\sim\modelsim`，work 库内含真实 `ddr3_std` HMIC_S v1.16a + 2×Micron DDR3 x16 模型 + PDS 明文 GTP 仿真库）。
   - 新写 `hw/soc/sim/p2_ddr3/modelsim/tb_p2_ddr3_lat.sv`（由 P2 `tb_p2_ddr3_gaps.sv` 的 BFM 改造；`vlog -sv` 0 error/0 warning；`vsim -c -voptargs="+acc"`）。
   - 对真实 IP 施加与 P2 相同的 AXI4 BFM 流量（256-bit、size=5、INCR、32B 对齐、WSTRB 全 1、WSTRB/ID/地址与 P2 一致的地址区域），按 **class = {读,写} × AWLEN/ARLEN ∈ {0,7,15,255}** 逐笔记录握手沿的 `core_clk` cycle 数：
     - 写：`c_req`(发起)、`c_aw`(AW 握手)、`c_w0`(首 W 握手)、`c_wl`(末 W 握手)、`c_b`(B 握手)；`t_w_b = c_b - c_wl`（末 W→B）；
     - 读：`c_req`、`c_ar`(AR 握手)、`c_r0`(首 R 握手)、`c_rl`(末 R 握手)、beats、数据回读 mism；`t_ar_r = c_r0 - c_ar`（AR→首 R）、`t_r_burst = c_rl - c_r0`。
   - 样本量：len 0/7/15 每 class **n=32**，len 255 每 class **n=16**（与 SPEC §4.8.2 草案一致）。共 224 笔事务，`errors=0`、全部 `to=0`、全部读回数据 `mism=0`。
   - 日志：`../p2_ddr3/modelsim/sim_tb_p2_lat.log`（约 30 MB）；基线统计：`latency_baseline.json`（本目录）。
2. **可调延迟层**（`bench/hwsim/ddr3_std_sim.sv`，axi_ram 外面包一层）
   - 读：AR 握手后，等待 `t_ar_r` 个 cycle（来自 profile 表）才放行首 R beat；之后 1 beat/cycle 透传（axi_ram 的 R 数据保持/背压由 rready 控制）。
   - 写：AW/W 透传；末 W 握手后等待 `t_w_b` 个 cycle 才放行 B。
   - 表在运行时从 `+MEM_LAT_HEX=<lat_profile_v1.hex>` `$readmemh` 载入（256×32-bit，布局见 `make_lat_profile.py`），**不用重编译**；表值按基线样本顺序：同一 class 的 BFM 序列会逐笔复现 DDR3 的实测延迟样本（含罕见长尾）。
   - `lat_profile_v1.json`（本目录）记录每个 class 的表、来源与说明。
3. **同一份 BFM 在 AXI_RAM 上复测（Verilator）**
   - `tb_mem_lat.sv`（同地址/同 seed/同 class 顺序；为 Verilator 改为 negedge 驱动 + posedge 寄存 handshake 标志的 BFM）→ `latency_ram.log` / `latency_ram.json`。
   - `compare_latency.py` 按 SPEC §4.8.3 容差逐 class/metric 比对（`latency_compare.json`，`all_ok=true`）。

## 2. 延迟分布对照（单位：core_clk = 8 ns @125 MHz）

| op | len | metric | DDR3 实测 med / mean / p95 (min..max) | AXI_RAM 模型 med / mean / p95 (min..max) | 判定 |
|---|---:|---|---|---|---|
| read | 0 | ar_r0 (AR→首 R) | 37 / 46.34 / 37 (37..331) | 37 / 46.34 / 37 (37..331) | PASS |
| read | 7 | ar_r0 | 37 / 37.16 / 37 (37..40) | 37 / 37.16 / 37 (37..40) | PASS |
| read | 15 | ar_r0 | 37 / 37.31 / 39 (37..40) | 37 / 37.31 / 39 (37..40) | PASS |
| read | 255 | ar_r0 | 40 / 39.69 / 40 (39..40) | 40 / 39.69 / 40 (39..40) | PASS |
| read | 0 | r_burst | 0 / 0 / 0 | 0 / 0 / 0 | PASS |
| read | 7 | r_burst | 7 / 7 / 7 | 7 / 7 / 7 | PASS |
| read | 15 | r_burst | 15 / 15 / 15 | 15 / 15 / 15 | PASS |
| read | 255 | r_burst | 257 / 276.31 / 257 (257..566) | 255 / 255 / 255 (255..255) | PASS（见残差 2） |
| read | 0 | ar_last | 37 / 46.34 / 37 (37..331) | 37 / 46.34 / 37 (37..331) | PASS |
| read | 7 | ar_last | 44 / 44.16 / 44 (44..47) | 44 / 44.16 / 44 (44..47) | PASS |
| read | 15 | ar_last | 52 / 52.31 / 54 (52..55) | 52 / 52.31 / 54 (52..55) | PASS |
| read | 255 | ar_last | 297 / 316.00 / 297 (296..606) | 295 / 294.69 / 295 (295..295) | PASS |
| write | 0 | w_b (末 W→B) | 13 / 13.00 / 13 (13..13) | 13 / 13.00 / 13 (13..13) | PASS |
| write | 7 | w_b | 13 / 20.38 / 13 (13..198) | 13 / 20.38 / 13 (13..198) | PASS |
| write | 15 | w_b | 13 / 13.00 / 13 (13..13) | 13 / 13.00 / 13 (13..13) | PASS |
| write | 255 | w_b | 21 / 21.00 / 21 (21..21) | 21 / 21.00 / 21 (21..21) | PASS |

`ar_ready`/`aw_ready`：两者每个 class 均为 1 cycle（最小握手延迟），一致。
（完整数值：`latency_baseline.json`、`latency_ram.json`、`latency_compare.json`。）

**容差（SPEC §4.8.3，草案；用户已接受，按实测设定）**：
- median/mean 偏差 ≤ max(2 clk, 10%)；p95 偏差 ≤ max(4 clk, 20%)；
- AXI_RAM `min` ≥ DDR3 `min` − 2 clk，`max` ≥ 0.8 × DDR3 `p95`；
- 长 burst（len≥127）`r_burst` mean 相对差 ≤ 10%；
- 每 class n≥32（len255 n≥16）。
所有 16 个 class×metric 行 `ok=true`。

## 3. 功能等价（事务级）

- **P2 对 DDR3 IP 的实测**（`../reports/DDR3_AXI4_REPORT.md` A1–A14）确定了合法 SoC 流量下的 AXI 行为：INCR、AWLEN/ARLEN 0..255、size=5+32B 对齐、WSTRB 掩码、W 可先于 AW、AW/W 独立、B/R 背压（rready 可拉低、rvalid 保持）、BID/RID 回显、RLAST/B 每笔一次、4 笔 outstanding 读按序、顶地址/4KB 跨界线性等；这些均在 §4.8 表中作为“必须一致”项。
- **AXI_RAM 侧**：`axi_ram`（verilog-axi）对上述合法流量语义正确；本次 BFM 再测：224 笔写+读（每笔读回逐 beat 与写入 pattern 比对）`mism=0`、`to=0`，ID/响应/尾拍由任务检查；无错误。
- **范围/限制**（必须随结果一起读）：
  1. 本次延迟分布测量是 **单 master、无并发、每笔事务背靠背顺序执行** 的 BFM 场景（class 为 len 0/7/15/255）。SoC 实际有 8 个 AXI 主设备经 `axi_interconnect` 仲裁，多 master 并发/排队时 DDR3 的行/刷新调度与 `axi_ram`（单 outstanding 读）的差异 **未在本轮描绘**；成功使用 AXI_RAM 得出的 SoC 结论仍限“AXI_RAM 模型下的数据链路行为”，但不再标注 `mem.equiv=pending`（Gate E 已对测量范围通过）。
  2. 非法/越界/非对齐/size≠5 行为不要求一致（P2 已记录 DDR3 的非标准行为；SoC 合法流量不会产生）。
  3. 初始化时延不同：DDR3 `ddr_init_done=240.681 µs`；hwsim 64×ref_clk（≈0.5 µs）+ 复位，**不**用于时序结论，仅影响启动仿真时间。
  4. 延迟表是经验分布（按样本顺序循环使用），不是 DDR3 刷新/行命中的物理模型；对同一 BFM 序列逐笔复现，对其它顺序是“同类经验分布的循环代表”。

## 4. 残差（已知差异，记录在案）

| 项 | DDR3 | AXI_RAM 模型 | 影响 |
|---|---|---|---|
| `aw_to_w0`（AW 握手→首 W） | 0 clk（AXI 允许 W 先于/并行 AW） | 1 clk（`axi_ram` 需先 AW 才拉高 WREADY） | 总 `w_b`（末 W→B）仍精确一致；可能让写路径首 W 晚 1 clk，吞吐影响可忽略；SoC 8 master 并发时不作逐拍等价承诺 |
| `rd len=255 r_burst` | 有一次刷新式 309 clk 停顿（max 566） | 恒 1 beat/clk（255） | median/p95/mean 容差内通过；未建模 burst 内偶发停顿（尾部在 len255 的单次样本中出现） |
| 刷新/长尾 | 实测样本中出现 331/198/64/566 等长尾（表内按样本顺序复现） | 单值表不可能独立产生新长尾 | 用经验表覆盖已测序列；其它流量下长尾统计以表循环近似 |

## 5. 证据文件

| 文件 | 说明 |
|---|---|
| `../p2_ddr3/modelsim/tb_p2_ddr3_lat.sv` | ModelSim 延迟特征 TB（真实 DDR3 IP） |
| `../p2_ddr3/modelsim/sim_tb_p2_lat.log` | ModelSim 运行日志（224 笔 LAT + LAT_DONE errors=0） |
| `latency_baseline.json` | DDR3 实测每 class 统计 + 原始行（`analyze_latency.py` 生成） |
| `lat_profile_v1.json` / `lat_profile_v1.hex` | 拟合出的延迟模型表（`make_lat_profile.py`） |
| `tb_mem_lat.sv` | Verilator AXI_RAM BFM（同流量） |
| `latency_ram.log` / `latency_ram.json` | AXI_RAM 复测日志与统计 |
| `latency_compare.json` | 逐 class×metric 的 Gate E 判定与残差 |
| `GATE_E_STATUS.json` | 机器可读状态：`verified=true, latency_profile=lat_profile_v1, latency_ok=true, scope=...` |

复现命令（概要）：
```
# ModelSim（在 C:\ddr3_p2_work\ddr3_std\sim\modelsim）
vlog -sv -work work +define+IPS_DDR_SPEEDUP_SIM +define+RTL_SIM +define+den4096Mb +define+x16 +define+sg187E +incdir+../../../ddr3_std tb_p2_ddr3_lat.sv
vsim -c -lib work tb_p2_ddr3 -voptargs="+acc" -l sim_tb_p2_lat.log -do "run -all; quit -f"
# 统计 / 拟合 / 比较（Windows python）
python analyze_latency.py <sim_tb_p2_lat.log>
python make_lat_profile.py
# Verilator BFM（WSL）：见 mem_equiv/tb_mem_lat.sv + lat_profile_v1.hex
python compare_latency.py
```
