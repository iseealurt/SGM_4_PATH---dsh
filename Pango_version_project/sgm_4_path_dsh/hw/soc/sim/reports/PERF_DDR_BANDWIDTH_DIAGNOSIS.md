# DDR/axi_ram 流量统计与 display fetch underrun 诊断（2026-12-25）

## 0. 结论（先看）

**不是总字节带宽不足，而是 RTL 的 AXI 事务粒度过小 + `axi_interconnect` 单事务串行架构导致的延迟/仲裁瓶颈。**

- 160 ms 仿真（完整一轮 rect + SGM 阶段）DDR 平均字节流量约 **223 MB/s**（读 13.98 MB + 写 21.71 MB / 0.16 s），相对 256-bit @125 MHz 的 4 GB/s 总线峰值仅约 **5.6%**；
- 同时 DDR slave 侧 `ar_stall=0`、`aw_stall=0`，`w_stall` 仅 26,918 cycles（0.13% of 20M cycles）——不是 DDR 吞吐被打满；
- 但同一 160 ms 内产生了 **134,496 次 AR + 99,948 次 AW** 事务，读事务中 **91,296 次（67.9%）是单 beat（ARLEN=0）**，写事务中 21,600 次单 beat；而每个单 beat 读要付约 37 cycles 延迟、单 beat 写约 13 cycles，且当前 `axi_interconnect` 把所有 master 的读写请求放进**同一个 round-robin 仲裁器 + 单事务 FSM**处理；
- 显示 fetch 是延迟敏感的：每 active 行必须完成左、右 RAW 各 5 个 8-beat burst（10×45≈450 cycles 的传输 + 多次仲裁等待，显示行周期 1968 cycles @125 MHz）。计算期间 rect/SGM 的大量单 beat 事务使显示 fetch 的 AR 等待（`m_ar_stall[4]` 累计 1,597,480 cycles / 20M = 8.0%）显著高于 raw-only 基线（88,110 / 4.16M = 2.1%），个别行超过预算 → 右 RAW 区域整行 avail=0（显示端按黑输出）→ incomplete display frame；
- 显示 fetch 自身逻辑未见错误：它按行顺序先取左 row 再取右 row，预算不足时先丢右 row，与观测到的“左完整、右缺 ~56 行”一致；不是数据损坏，也不是 `soc_display_out` 随机错位。

## 1. 新增的 testbench DDR 统计（已在 TB 中实现）

在 `hw/soc/sim/link/bench/tb_soc_link.sv` 中增加（所有 `+E2E` 运行都会输出）：

- 观测点：DDR slave 侧 `dut.ddr_*`（Verilator 下为 `hwsim/ddr3_std_sim.sv` -> verilog-axi `axi_ram`）以及 `u_axi_ic` 的 8 个 master 端口；
- 每帧输出一行 `DDRSTAT frame=...`，结束/看门狗输出一行 `DDR_STATS ...`，字段含义：
  - `rd_beats`/`rd_bytes`：DDR slave 侧 `R` 通道有效 beat（每 beat 32 B）；`wr_beats`、`wr_bytes`：`W` 通道 beat 及按 `WSTRB` popcount 统计的有效字节；
  - `ar`/`aw`：DDR slave 侧接受的 AR/AW 事务数；`ar_len0/7/15/255/other`、`aw_len0/7/15/255/other`：burst 长度分布（ARLEN+1）；
  - `ar_stall`/`aw_stall`/`w_stall`/`r_stall`：DDR slave 端口 valid && !ready 的周期数；注意 `r_stall` 主要来自 display fetch 在 F_PUSH 阶段主动拉低 rready，不等价于 DDR 饱和；
  - `m_ar/m_aw/m_rd/m_wr`：按 master 0..7 统计接受的事务数与数据 beat；`m_ar_stall/m_aw_stall`：master 端口等待仲裁/ready 的周期数（`m4` = display fetch，`m2` = rect，`m1` = SGM input DMA，`m3` = pseudo writer，`m5/m6` = cam1/cam2 DMA，`m7` = LUT loader，`m0` = CORR fill）；
- runner（`runner/soclink/jobs.py`）解析 `DDRSTAT` / `DDR_STATS` 并写入 `result.json` 的 `perf.ddr.frames` / `perf.ddr.totals`，MCP `link_result` 可读到；
- 复现命令：
  - `python -m soclink.cli run perf_probe_full_stub_real_1pair --timeout 1200`（160 ms watchdog，约 6–7 分钟）
  - 或 `link_run(scenario="perf_probe_full_stub_real_1pair", wait=false)`；该场景仅用于性能诊断，不作为验收。

## 2. 关键实测数据

### 2.1 full_stub 真实对 + 计算（job `20261225-213521-ea46`，160 ms）

总计（`cycles=20,000,000`，`dt`=160 ms）：

| 指标 | 数值 |
|---|---:|
| 读 beat / 字节 | 436,896 / 13,980,672 B |
| 写 beat / WSTRB 有效字节 | 678,384 / 21,708,288 B |
| 平均读/写带宽 | ≈87 MB/s / ≈136 MB/s（合计 ≈223 MB/s） |
| AR 事务 / AW 事务 | 134,496 / 99,948 |
| AR burst 长度分布 | len0=91,296（67.9%）、len7=43,200、其余 0 |
| AW burst 长度分布 | len0=21,600、len7=74,598、len15=3,750 |
| DDR slave `ar_stall` / `aw_stall` | 0 / 0 |
| DDR slave `w_stall` / `r_stall` | 26,918 / 864,000 cycles |
| **master 等待（m_ar_stall）** | m1=422,949；**m2(rect)=1,973,277**；m3=80,445；**m4(display)=1,597,480** cycles |
| master 读 beat（m_rd） | m1=12,612；m2=76,800；m3=1,884；m4=345,600 |
| master 写 beat（m_wr） | m0=21,600；m2=21,600；m3=12,544；m5=292,120；m6=292,120；m7=38,400 |

逐帧（摘录，完整在 `artifacts/jobs/20261225-213521-ea46/sim.log`）：

| disp | 帧结果 | DDR 读/写 (MB/s) | 读 beats | 写 beats | m2 AR (rect reads) | m4 AR (display bursts) | m5/m6 写 beats | 关键 |
|---:|---|---:|---:|---:|---:|---:|---:|---|
| 1 | **right incomplete** | 96.1 / 153.9 | 50,060 | 80,149 | 11,659（全单 beat） | 4,800 | 38,432 / 38,432 | camera 写两帧 + rect 单 beat |
| 2 | complete | 97.9 / 80.6 | 50,965 | 41,992 | 12,565（全单 beat） | 4,800 | 19,232 / 19,227 | camera 写一帧 |
| 3 | **right incomplete** | 96.0 / 153.8 | 49,985 | 80,114 | 11,585 | 4,800 | 38,424 / 38,429 | — |
| 4 | complete | 97.9 / 80.6 | 51,000 | 41,998 | 12,600 | 4,800 | 19,232 / 19,232 | — |
| 5 | **right incomplete** | 96.2 / 153.8 | 50,109 | 80,085 | 11,709 | 4,800 | 38,400 / 38,400 | — |
| 6 | complete | 97.2 / 80.9 | 50,611 | 42,119 | 11,891（+m1=284） | 4,800 | 19,232 / 19,232 | — |
| 7 | **right incomplete** | 84.2 / 156.3 | 43,844 | 81,408 | 0（rect 已完成） | 4,800 | 38,336 / 38,336 | m1 SGM DMA 4,736 个单 beat AR |
| 8 | complete | 84.2 / 83.3 | 43,848 | 43,376 | 0 | 4,800 | 19,320 / 19,320 | m1 4,734 单 beat AR |

观察：
- 每一帧 display fetch 都完成了 **4,800 个 8-beat read burst**（左/右 RAW 各 5 bursts/行 ×480 行 = 4,800），说明不是“读不到”或丢请求；是部分 burst 完成太晚，显示端在行开始时 `avail_r=0`，整行输出黑。
- 不完整帧与 `m5/m6` 写 beat 翻倍（每帧约 76.8k vs 38.4k）强相关；这是 camera 帧写入相位 + 计算期帧槽丢弃造成的：写流量本身峰值也只有约 154 MB/s，但仍额外占用同一个单事务互联的 grant 轮次，延迟到显示 fetch 的 AR 上。
- rect 阶段（disp 1–6）读事务中 m2 每帧约 11.6–12.6k 个**全部是单 beat**；SGM 阶段（disp 7–8）m1 每帧约 4.7k 个**全部是单 beat**，同时 m3 仍有读 mask 的短事务。这些单 beat 事务正是把显示 fetch 行预算压爆的直接原因。

### 2.2 raw_axiram 基线（job `20261225-214401-dcb2`，约 33.3 ms）

| 指标 | 数值 |
|---|---:|
| 读 / 写字节 | 1,228,800 B / 6,835,200 B |
| AR / AW 事务 | 4,800（全部 len7）/ 22,950（len7=19,200, len15=3,750） |
| m_ar_stall[4]（display） | 88,110 cycles（2.1% of 4.16M） |
| 不完整帧 | 0 |

raw 基线总字节流量与 full 模式同一量级（约 240 MB/s），但读事务只有 display 的 4,800 个 8-beat burst、没有 rect/SGM 的单 beat 事务；display AR 等待只有 2.1%，无 underrun。这进一步排除了“DDR 字节带宽不足”，也说明 display fetch 的握手/双缓冲逻辑在足够仲裁余量下是正确的。

## 3. 根因链

1. **互联架构**：`third_party/verilog-axi/rtl/axi_interconnect.v` 是单事务 store-and-forward 实现（`STATE_IDLE → DECODE → READ/WRITE → WAIT_IDLE`），一个 `arbiter` 把 8 master 的 read+write 共 16 个 request 放进同一个 round-robin 仲裁；即任一时刻全芯片只有一笔 AXI 事务在飞，读和写不能重叠。每笔事务都要付完整延迟（本模型读 AR→R0≈37 cycles，写 WLAST→B≈13 cycles；Gate E profile 来自真实 DDR3 的单 master 测量）。
2. **访问粒度**：
   - `soc_rect_engine.sv` 的 AXI 读写固定 `ARLEN=AWLEN=0`；每行每眼取 LUT row 用 40 个单 beat read（40×2×480=38,400 次/pair，实测总 m2=76,800 读 beat 全单 beat），还有 21,600 个单 beat 写；
   - `soc_sgm_in_dma.sv` 每个 32-px beat 用两个单 beat read（左右各一），一对图 19,200 次单 beat AR；
   - 这两类小事务占了 AR 事务的大头（本次 160 ms 中 91,296/134,496 为 len0）。
3. **display fetch 的硬实时约束**：每显示行 1968 cycles @125MHz；左/右 RAW 各需 5 个 8-beat burst，且 F_PUSH 每条 beat 需 4 cycles 写 linebuffer。800 像素/行的有效读取需要 ~10×(37+8)=450 cycles 传输预算，本来余量足够；但计算期间每帧 11.6k+ 个单 beat 读以 round-robin 插入，使显示 fetch 的 10 个 AR 每次都可能等待 1 个或多个单 beat 事务（每个 ~38 cycles），累计超过行周期；先完成 left 后 right 的固定顺序使“right 整行缺失”成为最先出现的症状。

**定性**：这是 RTL 事务粒度 + 单事务互联的**性能/架构设计问题**，不是总带宽不足、不是数据损坏；DDR 延迟模型（来自真实 IP 的单 master 特征）放大了单 beat 事务成本，但即使换成真实 DDR3，这类 38k 次/对的单 beat LUT 读也会造成大量延迟与总线占用。

## 4. 建议修复顺序（下一步）

1. **最高优先：把 rect LUT row 读取 burst 化**（`soc_rect_engine.sv`）：
   - 每行每眼 40×8-beat 单 beat 读 → 5 个 ARLEN=7 burst（40 个 beat 一次拿回，写入 40-word `lutrow`）；`ARLEN` 不跨 4KB（行首 1280B 对齐 256B，5×256B 每个 burst 都不跨页）；
   - 这是单点收益最大的改动：LUT 读事务 38,400/pair → 4,800/pair，LUT 读占用时间从 ~1,520 cycles/行降到 ~225 cycles/行；
   - 矩形 source row / gray / mask 的读写可再评估 burst 对齐（gray row 640B=20 beats，mask row 80B 需按 row/byte 拼接；先做 LUT 读，风险最低）。
2. **其次：把 SGM input DMA 读取 burst 化**（`soc_sgm_in_dma.sv`）：从每 32-px 两次 len0 改为 8/16-beat burst（需增加双缓冲/小 FIFO 暂存 8 个 256-bit beat），把 19,200 次/pair 单 beat AR 降到约 1,200–2,400 次 burst；否则 rect 修好后 SGM 阶段（disp 7–8 的同类 underrun）仍会出现。
3. **架构增强（可与 1/2 并行评估）**：
   - 把 `axi_interconnect` 升级为真正并发读写、支持 outstanding/优先级的 crossbar（或至少在现有单事务互联前给 display fetch 一个高优先级仲裁路径），从根上避免计算事务阻塞显示；
   - 或把 display line buffer 从双缓冲加深为多行预取（4 行），用 BRAM/LUT 资源换延迟余量；这是防御性修复，不替代 burst 化。
4. 修复后复测：
   - 同 `perf_probe_full_stub_real_1pair` 看 `m_ar_stall[4]`、不完整帧与总事务数；
   - 再跑 `e2e_full_stub_real_1pair` / `e2e_full_rtl_1pair`，最后用 `pdsflow_build_start(flow="pnr")` 重新签核时序/资源/位流。

## 5. 局限

- 本次 160 ms 诊断 run 的 watchdog 提前结束（`SOCLINK_WATCHDOG`），`status=error` 是预期的诊断结束，不是验收失败；它提供了 9 个 display frame 的完整 `DDRSTAT` 与总计。
- `perf_probe` 只跑 full_stub（SGM stub），SGM 阶段的 m1/m3 流量形状与 full_rtl 的真实 SGM 不同（真实 SGM 的 AXI-Lite 流不是 DDR 侧 m1/m3；但 m1 SGM input DMA 和 m2 rect 同样存在），结论针对 DDR 侧公共瓶颈；full_rtl 此前也观察到同一 underrun 现象。
- 统计的读/写字节以 DDR slave 端口 32B beat 计；`wr_bytes` 用 WSTRB；`r_stall` 包含 display fetch F_PUSH 主动反压，不是纯 DDR 拥塞指标；真正反映仲裁等待的是 `m_ar_stall`/`m_aw_stall`。
- 真实 DDR3 并发/刷新调度、pin 级 TMDS、上板未验证；本结论来自 Gate E `axi_ram` 延迟模型 + RTL 仿真。

## 6. AXI 事务优化结果（2026-12-26，不改 `axi_interconnect`）

按“只优化总线事务粒度、不改第三方互联 IP”的要求，完成三处 RTL 优化：

1. **`soc_rect_engine.sv`**：AXI 读引擎支持可选 burst（`t_len`）。
   - LUT row：每行每眼 40×单 beat 读 → **5 个 ARLEN=7 burst（8 beat / 256 B each）**；
   - source row：同样 40×单 beat → **5 个 ARLEN=7 burst**（`srcbuf[0:7]` 缓存后逐 beat 转灰度）；
   - rect 写仍保持单 beat（AWLEN=0，未改协议语义）。
2. **`soc_sgm_in_dma.sv`**：每 32 px 的左右各一次单 beat 读 → **左右各一次 8-beat burst（ARLEN=7，256 B）**；先在 `lbuf/rbuf[0:7]` 缓冲，再顺序 push 256 个 {right,left} 像素。每对图 AR 从 19,200 降到 **2,400**。
3. **`soc_pseudo_writer.sv`**：mask row 读从 6×单 beat/行 → **左/右各 3-beat burst（96 B）**；仅当 `(addr[11:0] + 96) <= 4096` 时用 burst，否则自动回退 3 次单 beat（`mask_burst_safe`），保证跨 4 KB 边界安全。实测本次 run 只剩 48 个单 beat AR（边界行回退），其余 944 个为 3-beat AR（ARLEN=2）。

### 6.1 4 KB 边界核查

- 所有新 burst 起始地址均为 32 B/256 B 对齐，长度固定 96 B 或 256 B；
- rect LUT：2 基址 ×480 行 ×5 burst×256 B = 4,800 个 burst；rect RAW：4,800 个 burst；SGM input DMA：2 基址 ×1200 group×256 B = 2,400 个 burst；pseudo mask burst 用 `beat_addr_c[11:0] <= 4000` 显式门控（96 B）；其余危险位置走单 beat；
- 离线程序检查所有 rect LUT/RAW 与 SGM input DMA burst 的 `(addr & 0xFFF)+len <= 4096`：**0 violations**；TB 后续实际 run 的 `aw_stall/ar_stall` 正常，无 AXI 协议错误。`axi_interconnect.v` 未做任何改动。

### 6.2 优化前后（同一 perf_probe 160 ms 场景）

| 指标 | 优化前 job `20261225-213521-ea46` | 三处优化后 job `20261226-000159-a876` |
|---|---:|---:|
| AR 事务 | 134,496 | **59,572** |
| AR 中 len0（单 beat） | 91,296（67.9%） | **48** |
| AR len7（8 beat） | 43,200 | 58,580 |
| AR len2（3 beat，pseudo mask） | 0 | 944 |
| rect m2 AR | 76,800 | 12,615（+pseudo 的 992） |
| SGM input DMA m1 AR | 12,612 | 2,400 |
| display m4 `m_ar_stall` | 1,597,480 cycles | **776,749 cycles** |
| 160 ms 内不完整帧 | 8 / 9 frames | **0 / 9 frames** |
| 平均总字节吞吐 | ≈223 MB/s | ≈231 MB/s（基本不变） |

### 6.3 完整 full_stub 验收复跑

- **job `20261226-010651-d0c0`：PASS（11/11 checks），0 incomplete frames**；
- wall **432.58 s**（优化前 624.9 s），sim **174.87 ms**（优化前 258.13 ms）；
- RECT CORR CRCs 仍为 `daa69f98/210d6a19/da9318ce/210d6a19`；PSEUDO CRC `d7e828e7`、valid 298595；pair 收敛/统计全部通过；
- 运行总 AR=68,647，其中 `ar_len0=48`、`ar_len_other=944`（pseudo 3-beat），`ar_len7=67,655`?（以 result.json.perf.ddr.totals 为准）；
- 说明优化后 rect done 提前（约 72.8ms vs 115.8ms），display fetch 不再出现 incomplete display frame。

### 6.4 `full_rtl` 与 PnR 复跑结果（2026-12-26）

- **`e2e_full_rtl_1pair` PASS（11/11 checks）**，job `20261226-021256-b427`：
  - wall **866.2 s**（优化前 1062.4 s），sim **191.52 ms**（优化前 274.79 ms）；
  - **incomplete_frame_count=0**（优化前 full_rtl 同样有 underrun 帧）；
  - PSEUDO CRC `7844cafb`、valid 301626 == 独立 D64 参考模型 golden；RECT CORR CRCs 仍为 `daa69f98/210d6a19/da9318ce/210d6a19`；全部 stats/pair 检查 PASS；
  - AR=73,157，`ar_len0=48`（仅 pseudo 边界行回退），display `m_ar_stall[4]=962,878` cycles。
- **PDS PnR v0.17-BURST**：`pdsflow` job `20261226-021256-518a` **passed**，exit 0，wall 1642.62 s（与 full_rtl 并发跑，故时间偏长）；`report_timing_v0p17_burst.rtr` = **All Constraints Met.**，0 violated paths；Setup Slow worst +0.103 ns；Setup/Hold/Recovery/Removal/MPW/Skew slow+fast 全部 0 failing；资源 CLMA 14,886/30,075（50%）、FF 48,509/240,600（21%）、LUT 45,419/120,300（38%）、DRM(grid) 118/415、GPLL 4/10、PPLL 2/10、HSSTLP 0/4；
- 新位流 SHA **`49153686ae85883e58348dc0a96d6c295c6f07bb3035fdbc3493f5558aee1d0b`**，已冻结 `hw/soc/release/v0p17_burst/`（含 report/README）并复制为 top-level `soc_top_v0p17_burst.sbit` / `report_timing_v0p17_burst.rtr`。
- 因此：不改 `axi_interconnect` 的前提下，仅通过 AXI 事务 burst 化已把 full_stub/full_rtl 的 incomplete display frame 降为 0，并通过完整 PnR 签核；`axi_interconnect` 仍是单事务串行架构，未来若需进一步余量（更多并发/新主设备），可再评估升级/优先级。
