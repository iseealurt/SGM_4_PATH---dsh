# P1-09 `p1_misc` — cocotb 基础件验证（async_fifo / event_sync / reset_sync / ms_tick）

SIM_PLAN §5 **P1-09** 的 cocotb（2.1.0）+ Icarus Verilog（12.0）测试目录。
被测 RTL 为 `hw/soc/rtl/` 原文件（未修改任何 RTL / ipcore / cocotb/lib / Makefile）：

| DUT | RTL 文件 | 参数（本目录实际覆盖） |
|---|---|---|
| `soc_async_fifo` | `hw/soc/rtl/soc_async_fifo.sv` | `WIDTH, ADDR_BITS`：`(16,10)` 深度 1024、`(8,3)` 深度 8、`(32,5)` 深度 32 |
| `soc_event_sync` | `hw/soc/rtl/soc_event_sync.sv` | `N`：1、8 |
| `soc_reset_sync` | `hw/soc/rtl/soc_reset_sync.sv` | 无参数（固定两级同步链） |
| `soc_ms_tick` | `hw/soc/rtl/soc_ms_tick.sv` | `CLK_HZ`：125_000_000（默认，8 ns 时钟）、1_000_000（1000 ns 时钟） |

## 运行

在 WSL Ubuntu 内（`iverilog 12.0`、`python3 3.12`、`cocotb 2.1.0`）从
`hw/soc/sim/cocotb/` 目录运行；脚本位置无关（也验证过从 `/tmp` 用绝对路径调用）：

```bash
cd "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cocotb"
python3 p1_misc/run.py                # 默认 seed=20261222
python3 p1_misc/run.py --seed 1234567 # 任意固定 seed
```

- 构建/运行目录：`~/sgm_sim/p1/p1_misc/sim_build/<suite>/{build,run,results.xml}`
  （WSL 内部 `/root/sgm_sim/...`，不在 `/mnt/e` 上构建；可用环境变量 `P1_MISC_BUILD_ROOT` 覆盖）。
  每次 `runner.build(..., build_args=["-g2012"], timescale=("1ns","1ps"), always=True)`。
- 每个 suite 的 `results.xml` 由运行器解析（`testcase` 数量、`failure/error/skipped`）。
- 完整 cocotb 日志 + 运行输出写入本目录 `run.log`（每次运行覆盖）。
- stdout 末尾唯一一行：
  `TEST_RESULT P1-09 PASS|FAIL seed=<seed> cycles=<sim ns 整数> wall_s=<x.xx> test=p1_misc`；
  `cycles` = 各 suite 的 `SIM_NS` 之和（单个 suite 内模拟时间从 0 起算，每个 testcase 结束时打印累计模拟 ns，故求和即各 suite 最终模拟时长之和）。退出码 0=全 PASS，1=任一失败/缺 results.xml/无 testcase/有 `CHECK ... FAIL`。
- 每个验证点打印一行 `CHECK <name> PASS` 或 `CHECK <name> FAIL`（失败时随后有 `check-detail:` 并抛 `AssertionError` 使该 testcase 在 results.xml 中失败）。`<name>` 以 suite 标签（如 `fifo_w16_a10.`、`tick_125m.`）为前缀，全目录唯一。

### 最近一次真实运行（默认参数，从 cocotb/ 目录）

```text
$ python3 p1_misc/run.py
...
P1_MISC_SUMMARY suites=8 testcases=25 failed=0 failed_list=[] all_ok=True
TEST_RESULT P1-09 PASS seed=20261222 cycles=17436751 wall_s=20.43 test=p1_misc
[exit code 0]
```

- `run.log`：164 行 `CHECK ... PASS`、0 行 `CHECK ... FAIL`，`TEST_RESULT` 恰 1 行，8 个 suite / 25 个 testcase 全 PASS。
- 可复现性：同 seed 20261222 两次运行 164 行 CHECK 逐行一致、`cycles` 均为 17436751；`--seed 1234567` 也 25/25 PASS（`cycles=17438321`）。
- 已实跑环境：cocotb 2.1.0 / Icarus Verilog 12.0 (stable) / Python 3.12.3 / Linux (WSL2 Ubuntu 24.04)。
- 未发现 RTL 缺陷，故无 `BUG.md`。

## 文件

| 文件 | 作用 |
|---|---|
| `run.py` | 入口 + suite 表 + 构建/仿真/解析 `results.xml`/汇总 `TEST_RESULT` + `run.log` 镜像（父进程 re-exec 自身为子进程，tee 子进程 stdout） |
| `tb_util.py` | `get_seed()`、`check()`（打印 `CHECK` 并在失败时断言）、`report_sim_ns()`（打印 `SIM_NS`） |
| `test_fifo.py` | `soc_async_fifo` 4 个 testcase（随机 10k 顺序 scoreboard、满背压/阈值、空背压、异步复位） |
| `test_event_sync.py` | `soc_event_sync` 3 个 testcase（背靠背、随机间隔、复位+恢复） |
| `test_reset_sync.py` | `soc_reset_sync` 1 个 testcase（确定性释放 + 24 次随机相位扫描 + 全程跳变监视器） |
| `test_ms_tick.py` | `soc_ms_tick` 3 个 testcase（1 ms 周期/脉宽/时间戳、32-bit 回绕、异步复位） |
| `run.log` | 最近一次默认 seed 运行的完整输出（含 cocotb 日志、CHECK、SUITE_RESULT、TEST_RESULT） |
| `README.md` | 本文件 |

## 覆盖对照（SIM_PLAN §5 P1-09 Acceptance）

### 1. `soc_async_fifo`（3 组参数 × 4 testcase；写时钟 8 ns = 125 MHz，读时钟 14 ns ≈ 71.43 MHz，异步双时钟）

先按 RTL 确认的握手/端口语义：写接受条件 `wpush && !wfull`（wclk 上升沿）；读接受条件 `rpop && !rempty`（rclk 上升沿）；`wfull`/`rempty` 是各自时钟域的寄存标志（只在时钟上升沿变化）；`rdata` 是当前队首的组合读出（异步读），故被接受的一次 pop 消耗的是该上升沿之前的 `rdata`；内部存储器写在指针前进后额外一级 wclk 寄存（Gray 指针 2 级同步 + 寄存比较将其对读侧透明）。RTL **没有** `almost_full`/`almost_empty` 端口，也**没有**独立"阈值"参数；`ADDR_BITS` 决定深度 `DEPTH=1<<ADDR_BITS`，满阈值即"第 DEPTH 次被接受的写之后 wfull=1"、空阈值即"最后一次 pop 之后 rempty=1"——按端口实际语义测试，覆盖深度 1024 / 8 / 32。

| 验证点 | testcase / CHECK 名（前缀 `fifo_w{16|8|32}_a{10|3|5}.`） | 说明 |
|---|---|---|
| 随机 10k 项顺序 scoreboard | `test_fifo_random_10k_order`：`random_10k_completed`、`random_10k_order_scoreboard`、`random_10k_flags_after_drain`、`random_10k_backpressure_exercised` | 每组参数 **10000** 次被接受写 vs **10000** 次被接受读，逐项 FIFO 顺序比对（Python `deque` 期望序列，`rdata` 逐项 `==`）；写侧随机空拍 + 满时尝试写（应被忽略），读侧随机空拍 + 空时尝试读；读写速率/随机性使 FIFO 周期性满/空。写侧故意先用随机拍写满、读侧等到观察到 `wfull=1` 才开始读，保证满背压一定发生；开始阶段读侧在空 FIFO 上尝试 `rpop`。检查 `writes==reads==10000`、mismatch=0、underflow=0、期望队列清空；写/读协程各有 800 µs（仿真时间，约 4.7 倍余量）超时保护。 |
| 满背压（满时不写、写无效） | `test_fifo_full_backpressure_and_thresholds`：`full_threshold_exact_depth_{DEPTH}`、`full_holds_and_rejects_writes` | 背靠背连续写满：检查前 DEPTH−1 次写后 `wfull==0`、恰第 DEPTH 次被接受写后 `wfull==1`（无提前/滞后）；满了以后继续 `wpush=1` 送 6 个哨兵值，检查 `wfull` 保持 1、`wbin/wgray` 不变；随后排空得到的序列严格等于最初 DEPTH 个值（哨兵未写入、未覆盖队列数据、顺序不变）。 |
| 空背压（空时不读/读出无效或保持） | `full_to_empty_read_order`、`empty_threshold_after_last_pop`、`empty_holds_ignores_rpop`、`empty_rdata_holds`、`empty_ignores_rpop`、`empty_read_attempts_never_consume`、`empty_flag_returns_after_last_item` | 排空时最后一次 pop 后 `rempty` 立即回 1；此后保持 `rpop=1` 8 个读周期：`rempty` 恒 1、`rbin/rgray` 不前进（==DEPTH）、`rdata` 保持（==vals[0]）；初始空 FIFO 上 `rpop=1` 12 拍同样不动指针；常置 `rpop=1` 同时背靠背写 4 项：每项恰收到一次且顺序正确，随后不再多消耗、`rempty` 回 1；空尝试之后的新一轮写入/读出依然完全正确。 |
| 读数据顺序不变 | `full_to_empty_read_order`、`fresh_data_after_full_empty_cycles`、`post_reset_fresh_order` 及 10k scoreboard | 逐项 `==` 比对（非仅计数）；满→空整段与后续新流量都验证。 |
| 深度/宽度参数 | 三个 suite：深度 1024/8/32，宽度 16/8/32 | 同一 `test_fifo.py` 通过 `runner.build(parameters=...)` 与 env 标签复用；深度 8 时 DEPTH=8 的满阈值/整段回读同样验证。 |
| 异步复位（复位后指针/标志清空） | `test_fifo_async_reset`：`pre_reset_pointers_mid_range`、`wrst_async_clears_write_domain`、`rrst_async_clears_read_domain`、`reset_held_outputs_stay_reset`、`flags_zero_after_reset_release`、`post_reset_fresh_order` | 先写入并读 1 项使指针处于中间值（wbin=n_pre, rbin=1）；在**非时钟沿时刻**仅拉低 `wrst_n`，1 ps 后（期间无 wclk 沿）检查 `wfull=0,wbin=0,wgray=0,rgray_w1=0,rgray_w2=0`；随后在非时钟沿时刻拉低 `rrst_n`，1 ps 后检查 `rempty=1,rbin=0,rgray=0,wgray_r1=0,wgray_r2=0`；保持复位跨多个时钟沿输出仍为复位值；释放后标志/指针为初始值，再灌入全新数据读出与写入序列逐项相等（不出现旧数据/错误数据）。 |

### 2. `soc_event_sync`（N=1 与 N=8 两个 suite；源时钟 8 ns=125 MHz，目的时钟 14 ns≈71.43 MHz）

RTL 语义：源域每个 `src_pulse` 翻转 `t` 一次；目的域 3 级同步后 `dst_pulse = s2 ^ s3`（每事件一个目的时钟周期宽的脉冲）。RTL 注释约定：源脉冲至少 1 个源时钟宽、同一路相邻事件至少间隔 2 个目的时钟。驱动端每路脉冲正好 1 个源周期宽，同路相邻脉冲间隔 ≥ `MIN_GAP=ceil((2*14+2)/8)=4` 个源周期 = 32 ns（≥ 2×14 ns = 28 ns 并留 2 ns 余量）。目的侧在每个 rclk 下降沿采样每一位，检测"连续两个目的周期为 1"（脉宽 >1 周期）并计数上升沿事件。

| 验证点 | testcase / CHECK 名 | 说明 |
|---|---|---|
| 背靠背（最小合法间隔） | `test_event_sync_back_to_back`：`idle_no_spurious_pulse`、`back_to_back_source_count`、`back_to_back_dst_count_exact_no_loss_no_dup`、`back_to_back_pulse_one_dst_cycle`、`back_to_back_total_pulses` | 复位后空闲 20 个目的周期无伪脉冲；每路以最小间隔连发 128 个事件（N=1: 128，N=8: 1024），逐路 `recvd==sent==128`、无 >1 周期宽脉冲、总位为高周期数=总事件数。 |
| 随机间隔 | `test_event_sync_random_gaps`：`random_gaps_source_count`、`random_gaps_dst_count_exact_no_loss_no_dup`、`random_gaps_pulse_one_dst_cycle`、`random_gaps_total_pulses` | 每路 400 事件（N=8 共 3200），间隔 = max(4, randint(4..13)) 或 5% 概率长间隔 16..48 个源周期，每路随机激活（含多路同时/不同时），逐路计数精确相等（不丢不重、无串扰——每个 lane 的计数只与本 lane 的发送数比对）。 |
| 异步复位 + 恢复 | `test_event_sync_reset_and_resume`：`pre_reset_phase_count_exact`、`odd_events_toggle_state_all_ones`、`async_reset_clears_toggle_and_sync`、`reset_holds_zeros`、`no_phantom_pulse_after_reset`、`post_reset_events_count_exact_no_loss_no_dup` | 每路发 25 个（奇数）事件 → 每路 `t==1`、计数精确；在非时钟沿时刻同时拉低 `rst_src_n`/`rst_dst_n`，1 ps 后 `t=s1=s2=s3=0,dst_pulse=0`；保持 3 个目的周期仍为 0；非时钟沿释放后 20 个目的周期无伪脉冲（旧 toggle 状态已清）；再发 24 事件/路仍逐路精确、无丢重、无宽脉冲。 |

### 3. `soc_reset_sync`（100 MHz，10 ns 时钟）

RTL 语义：`always_ff @(posedge clk or negedge arst_n)` + 2 位移位链 `sync <= {sync[0],1'b1}`，`rst_n = sync[1]` → 异步断言、两级触发器同步释放，无参数（"打拍级数"固定为 2，已按实际 RTL 验证而非假定存在参数）。

| 验证点 | CHECK 名（前缀 `reset_sync.`） | 说明 |
|---|---|---|
| 初始/保持复位 | `initial_reset_output_low`、`release_between_edges_keeps_reset`、`held_reset_output_stays_low`、`randomized_phase_sweep_direct_checks` | 复位期间（含 24 轮随机保持 1–4 拍、随机断言相位 0.3–3.8 ns）`rst_n=0`、`sync=00`。 |
| 异步断言 | `async_assert_immediate`、`assert_transitions_match_arst_fall_times` | 在时钟高电平中间（与最近时钟沿无竞争）拉低 `arst_n`，1 ps 后 `rst_n==0` 且 `sync==00`（不等时钟沿）；全程跳变监视器记录每次 `rst_n` 0 跳变时刻与 `arst_n` 下降时刻一一相等（25 次断言）。 |
| 同步释放 | `first_clk_edge_after_release_stays_reset`、`second_clk_edge_after_release_releases`、`deassert_on_second_clk_edge_golden_model`、`every_rise_on_clk_edge_no_glitch` | 在边沿之间释放 `arst_n`：释放后立即仍为 0；第 1 个 posedge 后 `rst_n=0,sync=01`；第 2 个 posedge 后 `rst_n=1,sync=11`。用独立 golden 模型（对 25 次释放时间各取其后第 2 个 clk 上升沿时刻）与实测 `rst_n` 所有上升沿时刻列表逐项相等比对；所有上升沿时刻 ∈ clk 上升沿集合，无毛刺/无额外翻转。 |

### 4. `soc_ms_tick`（两个 suite：`tick_125m` 默认 `CLK_HZ=125_000_000` 真实 8 ns 时钟跑满 1 ms=125,000 周期；`tick_1m` `CLK_HZ=1_000_000`、1000 ns 时钟，1 ms=1,000 周期）

RTL 语义：`DIV=CLK_HZ/1000`、20-bit `cnt` 从 0 数到 `DIV-1`；`cnt==DIV-1` 的时钟沿上 `tick<=1`（仅 1 个 clk 周期宽）、`cnt<=0`、`timestamp_ms<=timestamp_ms+1`；其余周期 `tick<=0, cnt<=cnt+1`。复位异步清 `cnt/tick/timestamp_ms`。

| 验证点 | testcase / CHECK 名（前缀 `tick_125m.` / `tick_1m.`） | 说明 |
|---|---|---|
| 1 ms 周期（按设定时钟）与位宽/脉宽/时间戳 | `test_ms_tick_period_width_timestamp`：`reset_clears_outputs`、`reset_holds_outputs_zero`、`tick_low_timestamp_zero_right_after_release`、`no_early_tick_at_half_period`、`first_tick_at_exactly_DIV_clk_cycles`、`timestamp_is_1_at_first_tick`、`tick_width_one_clk_period`、`tick_period_1ms_exact`、`tick_period_DIV_clk_cycles`、`timestamp_increments_to_2`、`second_tick_width_one_clk`、`timestamp_width_32b` | 在下降沿释放复位：半程（`DIV/2` 个周期）处仍 `tick=0,timestamp_ms=0,cnt=DIV/2`；第一次 `tick` 上升沿时刻 **精确等于** `t_release + T/2 + (DIV-1)*T`（125 MHz: 第一个 tick 在 1 ms 处；1 MHz 配置同理）；tick 高电平持续恰 1 个 clk 周期（`T`），期间 `timestamp_ms=1`，下降沿后仍为 1；第二次 tick 与第一次间隔 **恰 1,000,000,000 ps = 1 ms = DIV×T**，期间 `timestamp_ms=2`；`timestamp_ms` 位宽 32。 |
| 32-bit 时间戳回绕 | `test_ms_tick_timestamp_rollover`：`near_wrap_state_deposited`、`timestamp_32b_wraps_ffffffff_to_0` | 仿真 2^32 ms 不可行，故用白盒 VPI deposit 把 `cnt` 设到 `DIV-3`、`timestamp_ms` 设到 `0xFFFFFFFF`（RTL 未改），3 个时钟后 tick 到来时 `timestamp_ms` 回绕为 0（且 `cnt=0`）。 |
| 异步复位 | `test_ms_tick_async_reset`：`counter_running_before_reset`、`async_reset_immediate_clear`、`reset_holds_outputs_zero`、`clean_state_right_after_reset_release`、`first_tick_after_reset_at_full_DIV_period`、`restart_tick_width_one_clk` | 计数到 `DIV/2+1` 后于周期中段（上升沿后 T/4，非时钟沿）拉低 `rst_n`，1 ps 后 `tick=0,timestamp_ms=0,cnt=0`；保持复位 3 拍仍为 0；下降沿释放后重新计时，第一个 tick 仍精确在释放后整 `DIV` 个周期（`t_rel + T/2 + (DIV-1)*T`）处、`timestamp_ms=1`、脉宽 1 个周期。 |

## LIMITATION / 未决 / 说明

1. **无 `almost_full`/`almost_empty`/可编程阈值端口**：`soc_async_fifo` 只有 `WIDTH`、`ADDR_BITS` 参数与 `wfull`、`rempty` 标志。本目录把"阈值"落为：满 = 第 `DEPTH` 次被接受写后 `wfull=1`（无提前）；空 = 最后一次 pop 后 `rempty=1`；覆盖深度 8/32/1024 三个参数配置，未虚构不存在的端口/参数。
2. **标志延迟**：`wfull`/`rempty` 是寄存标志，读指针/写指针经 2 级同步后才影响对端标志（如 `rempty` 在与写入同步约 2–3 个 rclk 后下降、`wfull` 在读出同步后约 2–3 个 wclk 后下降）。测试对"释放"只要求在有界拍数内发生，对"置位"在独占方向上核对精确拍点；不把同步延迟当成固定常数断言。
3. **FIFO 异步复位释放**：RTL 内没有复位同步器（那是 `soc_reset_sync` 的职责），测试中 `wrst_n`/`rrst_n` 由 TB 在任意相位直接释放，验证的是复位清空行为，不构成对亚稳态/时序的签核；两域复位分别断言时各自域指针/标志立即清空；只复位单域而另一域仍运行的场景不属于正常用法，未作顺序保证。
4. **`soc_event_sync` 使用约束**：按 RTL 注释要求（源脉冲 ≥1 源时钟宽、同路相邻事件 ≥2 个目的时钟；源/目的复位需同时生效）。实测最紧间隔取 4 个源周期 = 32 ns ≥ 2×14 ns = 28 ns。源/目的复位**不同时**断言，或复位时仍有在途事件，可能按 toggle 同步器固有语义产生一次伪脉冲/丢失在途事件——本测试只验证同时复位（及空闲/复位后）路径，不把这些非约定用法纳入通过标准。N=1 与 N=8 覆盖，其他 N 由参数化 RTL 同一逻辑推出但未逐一仿真（N=8 已覆盖多位独立性与无串扰）。
5. **`soc_reset_sync` 无级数参数**：RTL 固定 2 拍（`sync[1:0]`），故无法按参数扫级数；测试按 RTL 实际两级行为建 golden 模型。未做时序/亚稳态建模（功能/行为级 cocotb+iverilog 仿真）。
6. **`soc_ms_tick`**：`DIV = CLK_HZ/1000` 为整数除法，要求 `CLK_HZ` 是 1000 的整数倍且 `DIV ≤ 2^20`（20-bit `cnt`）；非整数倍/超范围配置未测（RTL 未做保护，属使用约束）。只验证了 125 MHz 与 1 MHz 两个 `CLK_HZ`（后者让 1 ms 只需 1000 拍，同时仍以 1 ms 仿真时间核对）；32-bit 回绕用白盒 deposit 加速验证（见上）。`tick` 的 1 ms 周期精度依赖与 `CLK_HZ` 匹配的时钟源，测试按 `period = 1e9/CLK_HZ ns` 驱动。
7. **只做功能/行为级仿真**：cocotb + iverilog，未做门级/时序/亚稳态注入，符合 SIM_PLAN P1 口径（不用 Verilator/SV TB）。
8. 无未决 RTL bug；若后续修改 RTL 端口/参数语义，本目录的 env 标签与 `run.py` 的 SUITES 表需同步。
