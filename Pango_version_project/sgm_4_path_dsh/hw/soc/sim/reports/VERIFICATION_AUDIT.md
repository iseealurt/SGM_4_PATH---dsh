# P1 独立验证审计报告（VERIFICATION_AUDIT）

| 项 | 内容 |
|---|---|
| 审计角色 | **A9 独立审计员**（不参与 P1 测试/RTL 编写；只读其它文件，只写本报告） |
| 日期 | 2026-12-22 |
| 审计对象 | `hw/soc/sim/cocotb/` 的 P1-01…P1-09 九个目录、`results_cocotb_p1.txt`、`lib/run_p1.py`、`make p1` 产物、v0.13 RTL 的 4 个修复点、各 `p1_*/BUG.md`/`README.md`、`SIM_PLAN.md` v2.1 §5、`reports/p1_pre_fix_v0p12_logs/`、旧 iverilog TB 回归日志 |
| 结论 | **Gate G1：PASS**（P1 单模块范围；无致命/重大/中等问题；低级别文档与测试卫生观察见 §6，不改变门限结论） |

> 本报告只陈述本次真实读取、比对或实际运行过的内容；未运行的项目会明确标注“未独立重跑/未验证”。

---

## 1. 范围与方法

1. **产物核对**：逐行读取 `results_cocotb_p1.txt`，对 9 个 `p1_*/run.log` 统计 `TEST_RESULT` 行数、`CHECK … PASS/FAIL` 行数、cocotb 测试汇总；把汇总文件的 9 行 `TEST_RESULT` 与各目录 `run.log` 中的同 id 行逐字节比较；核对 `cycles=`（仿真 ns）与各子运行 `sim_ns` 之和。
2. **判定链审查**：通读 9 个 `p1_*/run.py` 与 `lib/run_p1.py`，确认 PASS/FAIL 来自 `results.xml` 的真实 testcase/failure 统计、退出码与 `run_p1.py` 的强制 FAIL/MISSING 规则，不是硬编码字符串。
3. **防假通过抽查**：按 `SIM_PLAN.md` v2.1 §5 的 Acceptance 逐项对照测试代码与 `run.log` 中的 CHECK 名称/细节，重点核对（a）CHECK 是否真由断言产生并能使 testcase 失败；（b）golden 是否为独立 Python 参考计算而非回灌 RTL 输出；（c）是否仍残留旧的“特征化 bug 通过”断言（全树 grep `KNOWN_RTL_BUG` / `rtl_bug` / `_bug_wraps` / `spec_expected` 等）；（d）各 README 的 `LIMITATION` 是否如实。
4. **修复核对**：读取 4 个 RTL 修复点（`soc_frame_mgr.sv`、`soc_cmd_shell.sv`、`soc_cam_dma.sv`、`soc_display_fetch.sv`）与对应测试期望；核对旧 TB 回归日志（`p1_cam_dma/legacy_tb_cam_dma.log`、`p1_display/old_tb_display.log`、`p1_frame_mgr/README.md` 与 `reports/p1_legacy_iverilog_v0p13.log`）。
5. **独立重跑**：在 WSL Ubuntu 的 `hw/soc/sim/cocotb/` 下，对 **全部 9 个** P1 目录逐个执行 `python3 p1_xxx/run.py --seed 20261222`（串行，同一时间无其它仿真）。每次运行前把 `run.log` 与目录内 `results_*.xml` 备份到 `/tmp/a9_audit_backup/`，运行后比较 `TEST_RESULT`（忽略 `wall_s`）与 CHECK 行集合，再用 `cp -p` 恢复原产物并核对 `run.log` 的 SHA-256 前后一致。汇总文件 `results_cocotb_p1.txt` 未被改写。

---

## 2. `make p1` 产物核对（canonical）

### 2.1 汇总文件

`hw/soc/sim/cocotb/results_cocotb_p1.txt`（1250 B，SHA-256 `2f5532479a8e327ad1ba73f3163836f8b44158ddbf95b2df5748c2a5f10806c9`）：

- 9 行 `TEST_RESULT P1-01…P1-09 PASS seed=20261222`；`# summary: total=9 pass=9 fail=0 missing=0 seed=20261222 timestamp_utc=2026-12-22T05:14:40Z`；`# gate_p1: PASS`。
- 头注释：started `04:56:55Z`，finished `05:14:40Z`，`wall_s=1064.8`，`cwd` 为 …/hw/soc/sim/cocotb，命令 `python3 lib/run_p1.py --seed 20261222`。
- 汇总中 9 行与 9 个 `run.log` 里各自的**唯一** `TEST_RESULT` 行**逐字节相同（9/9）**。

### 2.2 逐目录计数（从 canonical `run.log` 统计）

| ID | 目录 | 测试通过情况（日志内汇总） | CHECK PASS | CHECK FAIL | `cycles`（仿真 ns） | canonical `wall_s` | `run.log` SHA-256（前 16 位） |
|---|---|---|---:|---:|---:|---:|---|
| P1-01 | `p1_sccb_init` | `testcases=7 passed=7`（sccb_fast 1 + sccb_250k 1 + ov5640_init 5） | 110 | 0 | 1,000,560 | 7.84 | `ab15d76f538df19e` |
| P1-02 | `p1_dvp_capture` | `testcases=5 passed=5`（small 4 + full 1） | 69 | 0 | 8,707,295 | 71.21 | `314b6c3d6436ea54` |
| P1-03 | `p1_cam_dma` | `testcases=6 passed=6` | 190 | 0 | 7,409,296 | 75.28 | `89380073c907975f` |
| P1-04 | `p1_frame_mgr` | `tests=7 failures=0`（`TESTS=7 PASS=7 FAIL=0 SKIP=0`） | 120 | 0 | 51,180 | 2.90 | `e223169968de998b` |
| P1-05 | `p1_pseudo_writer` | `tests=2 failures=0`（`TESTS=2 PASS=2 FAIL=0 SKIP=0`） | 27 | 0 | 5,285,736 | 49.84 | `dfe51a094b54a312` |
| P1-06 | `p1_lut_loader` | loader `tests=3 failures=0` + preload `tests=1 failures=0` → `tests=4 failures=0` | 49 | 0 | 40,804,640 | 266.85 | `2acc20e2b25e922f` |
| P1-07 | `p1_uart_cmd` | `tests=11 failures=0`（`TESTS=11 PASS=11 FAIL=0 SKIP=0`） | 245 | 0 | 411,416,280 | 377.66 | `292d742b8f69005c` |
| P1-08 | `p1_display` | `total_tests=4 total_failures=0 all_ok=True`（4 个 test module 各 `TESTS=1 PASS=1 FAIL=0 SKIP=0`） | 80 | 0 | 54,326,058 | 193.96 | `fcce9de4a7b4734a` |
| P1-09 | `p1_misc` | `suites=8 testcases=25 failed=0 all_ok=True`（各 suite `SUITE_RESULT … PASS`，汇总 `TESTS…SKIP=0`） | 164 | 0 | 17,436,751 | 17.08 | `e8468af7b7264b7f` |
| **合计** | | **9/9 目录通过** | **1054** | **0** | | **1064.8** | |

核对要点：

- 每目录 `run.log` 中 `TEST_RESULT` 行数**恰好为 1**；`CHECK … FAIL` 行数全部为 **0**；日志中出现的 `FAIL` 字样均为 `FAIL=0` 汇总或测试名的一部分，没有失败测试行。1054 = 任务给定 110/69/190/120/27/49/245/80/164 之和，逐项一致。
- `run_stdout.log` 与 `run.log` 字节相同的目录：8/9；`p1_display/run_stdout.log` 只有 1 行 `TEST_RESULT`（83 B），这是其 `run.py` 的设计：运行期 fd1/fd2 指向 `run.log`，仅最终结果行写回真实 stdout；该目录的完整证据在 `p1_display/run.log`（25,559 B，含 4 个 worker 日志）。不算异常。
- `cycles` 与子运行一致：P1-02 69,692 + 8,637,603 = 8,707,295；P1-06 30,628,036 + 10,176,604 = 40,804,640；P1-08 16,666,697 + 18,903,731 + 16,666,697 + 2,088,933 = 54,326,058；P1-09 由 `SIM_NS` 行累加为 17,436,751。
- `p1_sccb_init` 的 7 个 testcase 分布：`sccb_fast` 1、`sccb_250k` 1、`ov5640_init` 5（`test_table_source_matches_golden_anchors`、`test_init_happy_path_254_entries`、`test_init_nack_permanent_error`、`test_init_nack_retry_then_recover`、`test_init_watchdog_timeout`）。

### 2.3 `run.py` / `lib/run_p1.py` 判定链审查（均非硬编码）

逐个通读了 9 个 `run.py`：均用 `cocotb_tools.runner.get_runner("icarus")` 构建 `hw/soc/rtl/` 的（拷贝到 WSL `~/sgm_sim/…` 的）源文件，解析 cocotb `results.xml`；初始 `tests=0, failures=1`，异常时保持/置为失败，成功时以 `tests > 0 and failures == 0` 决定 PASS，`return 0 if ok else 1`。具体差异：

| 目录 | PASS 条件（代码实证） |
|---|---|
| `p1_sccb_init` | 3 个 elaboration 的 `results.xml` testcase 逐个 `ok`，且 `has_case`、`failure_notes` 为空（XML 解析失败、`meta.json` 缺失/不可读都记入 `failure_notes` → FAIL） |
| `p1_dvp_capture` / `p1_cam_dma` | 同上（两个/一个 elaboration），`bad = [failure,error,skipped]` 任一即该 case 失败 |
| `p1_frame_mgr` / `p1_pseudo_writer` / `p1_lut_loader` / `p1_uart_cmd` | `parse_results` 统计 `testcase` 与含 `failure`/`error` 子节点的数量；`tests > 0 and failures == 0`。`runner.test` 异常 → 0,1 |
| `p1_display` | 4 个 test module 并行子进程，每个 `rc==0`、`t>=1`、`f==0`、worker 日志中必须有 `CHECK` 且无 `CHECK … FAIL`；`total_tests==4 and total_failures==0` 才 `ok` |
| `p1_misc` | 父进程以子进程方式重跑自己并 tee 日志；`passed = rc==0 and 8 个 suite_results 全 PASS and 无 CHECK FAIL and suite 数==8`；子进程按 XML 中 `failure/error/skipped` 判 suite 失败 |

`lib/run_p1.py`：依次 `python3 p1_xxx/run.py --seed <seed>`，取 stdout **最后一条** `TEST_RESULT`；目录/`run.py` 缺失 → `MISSING`（rc 127）；`TEST_RESULT` 缺失/格式坏/id 不符 → 合成 `FAIL`；`rc != 0` 而状态为 PASS → 强制改 `FAIL`；`gate_ok` 要求 9 行齐全、pass==9、fail==0、missing==0 且非 partial。该链路真实且“失败即 FAIL”。

**观察（低，§6 L-1）**：`p1_frame_mgr`、`p1_pseudo_writer`、`p1_lut_loader`、`p1_uart_cmd`、`p1_display` 的 `parse_results` 只把 `failure`/`error` 计入失败，没有把 `<skipped>` 计入；这与 cocotb README §3 “skipped==0 才算 PASS”的契约文字不完全一致。当前所有 P1 测试没有 `skip` 标记，日志汇总均 `SKIP=0`，因此**本次结果不受影响**。

---

## 3. 逐 P1 项审计结论与证据

> 以下“CHECK”均指 canonical `run.log` 中实际存在的行；所有目录结论均为 **PASS**。

### P1-01 `soc_sccb_wr` + `soc_ov5640_init` + `soc_ov5640_table` — PASS（110 CHECK）

- **254 项逐项对照**：`test_ov5640_init.py::test_init_happy_path_254_entries` 由本地 `SccbSlave` 解出每一笔引脚级事务，期望值 `[0x78, addr_hi, addr_lo, data]` 从 `soc_ov5640_table.sv` 逐项解析（`parse_table`），按 TX 序号 `0..253` 全部比对；检查 `254_start_conditions`、`254_stop_conditions`、`events_alternate_start_stop`、`all_entries_addr_data_match_table`、`36_scl_bit_clocks_each`、ACK/开漏释放等。没有跳过项。
- **SCCB 物理层**：`test_sccb_wr.py` 校验 START/STOP、4 字节、每字节 ACK、`oe=1` 时线被拉低、主机在 ACK 位释放 SDA、NACK 仍发完 4 字节并 `nack=1`、busy 中 start 被忽略；`test_sccb_250k.py` 在默认 `TICK_DIV=100` 下实测 SCL 周期 4000 ns、高/低 2000 ns、250 kHz（±1%）。
- **异常路径**：NACK 永久错误 → 3 个好条目 + 第 3 项重试 `RETRY_MAX=3` 次共 6 笔、`error=1/done=0`、错误粘滞且不再写；NACK 后恢复（tx 10/11/202 被 NACK，共 257 笔，顺序/内容/最终 `done=1 error=0`）；看门狗通过 VPI 预装内部 `tmr = TMR_LAST-5`（RTL 比较逻辑未改）触发 `error=1` 且无完整序列写出。
- **判定真实性**：`Checker.finish()` 在任一 CHECK 失败时 `raise AssertionError`，每个 cocotb testcase 都调用 `finish()`。
- **LIMITATION 核对**：README 如实写明快建 `TICK_DIV=4`、`CLK_HZ=1e6`、缩短复位/间隔、watchdog tmr 预装、本地 SCCB 从机模型未用 `lib/sccb_slave.py`。**注意**：期望表从 DUT 的 `soc_ov5640_table.sv` 解析（Acceptance 本身定义为“与 table 逐项一致”），硬编码锚点只有 3 项（0x3103=0x11、0x3008=0x82、0x3821=0x00）；“表常量本身是否符合 OV5640 厂商配置”**不由本 P1 证明**（见 §7 残余风险 R-4）。

### P1-02 `soc_dvp_capture` (+ `soc_async_fifo`) — PASS（69 CHECK）

- **640×480 逐 beat**：`test_dvp_full.py` 在**不覆盖任何参数**的 elaboration（RTL 默认 `WARMUP_FRAMES=10`、FIFO 深度 32）上先发 10 个仅 vref 的预热帧（断言 0 条目），第 10 帧用 `random.Random(seed^0xD0F0)` 生成 307,200 个随机 RGB565 像素，独立 Python `beat_pack()` 打成 19,200 个 256-bit beat；`check_beats` 对 `got[1:19201]` 做**全部 19,200 beat 的逐位比较**；还断言 SOF seq=10、EOF 字段 `pix=307200/lines=480/beats=19200/flags=0`、尾随 SOF seq=11、tag 计数、首尾像素与行边界。
- **异常用例（small, WARMUP_FRAMES=1）**：短行/长行/缺行/零像素/早 vref 的 EOF 计数与位精确 beats；FIFO 溢出（60 beats）检查 `wfull` 确实出现、接受 beat 是 golden 的有序子序列、EOF `flags=data[53:52]=0x02`（bit1=data[53]）、seq2 恢复；`test_early_vref` 验证旧帧余留像素不泄漏到下一帧。异常帧的输出断言按 RTL 实际语义（无行长错误位、`err=0`），见下。
- **LIMITATION 核对**：README/BUG 如实写明异常用例仅小帧、RTL 无行长错误标志（短/长/缺行/早 vref 均由 `soc_cam_dma` 用 EOF 计数 307200/480/19200 拒绝，对应 P1-03 的 bad 帧用例）、本地 golden 未用 lib、FINDING-DVP-1 的 bit 位置。**文档漂移（低，§6 L-4）**：`p1_dvp_capture/BUG.md` 仍写“No RTL was modified / suggested fix (not applied)”，但当前 `soc_dvp_capture.sv` 第 13–14 行注释已改为 `bit1 (data[53]) = FIFO overflow`；README 的 FINDING-DVP-1 文字也仍称“RTL comment says bit0”。行为、测试与 RTL 一致，仅说明未同步。
- **判定真实性**：CHECK 经 `Checker.finish()` 抛错；`wait_entries` 超时为 `AssertionError`；`DvpEnv._reader` 按 FIFO 握手采样。

### P1-03 `soc_cam_dma` — PASS（190 CHECK）

- **正常帧/AXI 256-bit 写**：`test_good_frames_slot_cycle_and_alloc` 跑 5 个好帧/1 个 alloc 拒绝；每好帧校验 2400 AW、19,200 W、2400 B、`AWLEN=7/AWSIZE=5/INCR/AWID=0x62`、WSTRB 全 1、WLAST、B OKAY、`alloc_req` 恰一次、`ev_good` 的 seq/slot 与输出、槽状态 READY（`AllocModel`）；`check_slot_memory` 按 19200 个 256-bit 字与随机 golden **逐字相等**；`check_burst_addresses` 校验每 burst 地址 `CAM_BASE+slot*0x10_0000+j*256`。测试用 `soc_top` 的 camera-2 参数。
- **坏帧不发布**：`test_bad_frames_not_published_and_alloc_denied` 对 pix/lines/beats 不符与 overflow flag 四类 EOF-bad 逐类断言：收到 `ev_bad` 且 seq/slot 正确、无 `ev_good`、`frame_seq/slot` 保持上一个好帧、`ev_bad` 使槽回 FREE、AUT 实际已写入 2400 bursts/19200 beats（FINDING-DMA-1，如实记录，不是“零写入”）；alloc 被拒的帧断言 0 AW/0 W、`ev_starve`、不计 good/bad、槽仍 FREE、后续恢复良好。
- **帧中 SOF 修复回归**：`test_sof_restart_mid_frame_alloc_handshake` 送入 `SOF(6)+100 beats+SOF(7)+19200 beats+EOF`，断言事件 `bad→good`、`ev_bad` 携带**旧** 6/2、新帧 7/3 经**第二次 alloc 请求**且获批、新帧槽 3 的 19200 字与 golden 相等（槽 2 前 100 beats + 4 补零）、最终槽状态 `[FREE,FREE,FREE,READY]` 无泄漏、无 AXI 字段/协议违例、随后正常帧 seq8/slot0 仍走 alloc 并发布；`test_sof_restart_alloc_denied_and_drop_resync` 覆盖新帧 alloc 被拒→`ev_starve`→`D_DROP` 遇新 SOF 重同步，随后好帧恢复。`test_premature_eof_mid_burst_zero_pad` 覆盖 burst 中途 EOF 的零填充与坏帧释放。`test_bresp_error_sticky_and_backpressure` 注入 burst10 SLVERR → ev_bad/err=1、不发布、槽释放，随后好帧仍发布且 err 粘滞，并确认背压下 payload 稳定/无协议错。
- **LIMITATION 核对**：README 如实写明 FINDING-DMA-1（EOF-bad 已写不发布）、`D_EOFW` 未改、camera-2 参数（未单独编 camera-1）、本地 AXI 从机（非 cocotbext-axi/lib）、确定性背压非随机、合成 FIFO 条目流；旧 TB 日志 `p1_cam_dma/legacy_tb_cam_dma.log` 存在：`TB_CAM_DMA_PASS (good=3 bad=3 starve=1 bursts=12013 wbeats=96104 alloc_req=7)`。

### P1-04 `soc_frame_mgr` — PASS（120 CHECK）

- **refcnt 修复后规格断言**：`test_rerelease_refcnt_fixed` 用定向序列验证：首次 acquire 后 ref=1；**连续 10 次同一 latest 的 `disp_acq`** 后 `ref1/ref2/pref` 始终为 1、hold 槽不变；随后新 L 帧使旧槽回 FREE 且 `alloc_ok(slot0)=1`；新 R 帧同理；新 pseudo 槽 READY 后旧 p0 回 FREE、`pref` 保持 1；再 10 次 acquire 仍为 1。`test_rerelease_acquire_stress` 18 轮交替模式（新 L/新 R/pseudo、无新帧、多次 acquire）检查引用不变式、hold 与 latest、`acq_same_*` 覆盖（各≥10）和无泄漏槽。
- **随机**：`test_random_model_equiv` 固定 seed（`SEED^0x46524D47`）跑 6000 周期，环境/事件（包括 alloc 拒绝、ev_good/ev_bad/ev_starve、disp_acq、abort、pair_done、阈值变化、32-bit 回绕戳）由协议感知随机生成；`Bench.step_inputs()` 每周期先 `compare()` 再步进。
- **模型与断言真实性**：`model.py::FrameMgrModel` 是 Python 状态模型（槽 st/ref/sq/ts、pending/candidate/proc、pst/pref、hold、abort 等）；`Bench.compare()` 逐周期比较**全部输出**与**内部 st/pst/ref/sq/ts 及 `SINGLE_INTERNAL` 信号**，不一致 `raise AssertionError`；定向用例另有大量直接规格断言（配对窗口/边界、`dt=threshold` 拒绝、dt 回绕、`THRESH=0` 不配对且丢较旧 pending、`drop_busy`/`drop_superseded`、伪彩三缓冲、`pair_pseudo_slot` 寄存器稳定、ABORT 释放等）。canonical 日志证实 7 个 testcase 全过。
- **LIMITATION 核对**：README 如实说明 dhold/st1 等模型按规格/RTL 寄存器语义转写、不遍历 2^N、随机 6000 周期、协议外组合按 RTL 语义、不覆盖 CDC/top 实际帧率。**卫生观察（低，§6 L-2）**：`test_frame_mgr.py:1003` 的 `CHECK random_model_equiv_6000_cycles PASS` 以字面 `True` 作为 cond 打印；真正的检查是之前每周期 `Bench.compare()` 抛 `AssertionError`，所以不会假通过，但这一行 CHECK 本身不是断言驱动。

### P1-05 `soc_pseudo_writer` — PASS（27 CHECK）

- **整帧 307200 像素 bit-exact**：`test_full_frame_bit_exact` 生成 480 行 ×640 像素的 307,200 个 64-bit 结果字（偶数行结构化 `d=(x+y)%32`，奇数行随机 `d/disp_filled`/饱和 0xFFFF/边界 487/488，以及 SPECIAL 行构造 `x-d∈609..639` 的 `mr_win` 回归图案），左右 mask 随机且奇偶行不同、顶部为特殊位图；`verify_frame()` 用**独立 Python 循环**对每个 `(y,x)` 按 `filled && Lmask[x] && x>=d && Rmask[x-d]` 与 `JET32[d]` 重算颜色，再拼成 16 像素/256-bit 字，与 AXI 从机记录的全部 19,200 个写字的**每一个**比较（`bad_words=0`，无额外写地址）；并核对 32 个 d 值全覆盖、31 个 `idx=609..639` 全命中、饱和已覆盖、有效/零像素混合。
- **AXI**：`verify_axi()` 断言 AR 恰 2880 次（每行 6 个 mask beat）、地址序列与格式（`len=0,size=5,INCR,ID=0x41`）；AW 恰 2400 burst、地址序列 `pseudo_base+((y*40+j*8)<<5)`、`len=7,size=5,INCR`、19,200 W beats、WSTRB 全 1、WLAST 模式、无跨 4KB；测试使用非默认 1024 对齐 `pseudo_base=0x00B24000`。错误注入（RRESP SLVERR、RLAST=0、BRESP SLVERR、行中 DECERR）各自断言 `err=1/busy=0/done=0`、已发出的读/写次数与停止位置，复位清零。
- **LIMITATION 核对**：README 如实写明未做随机 `r_valid` 停顿/ready 反压（只覆盖错误路径的状态跳转）、用本地从机、耗时未缩短；并声明本地 `JET32` 与 `lib/jet32` 交叉一致。**注意**：`pseudo_common.py` 明言 `JET32` 表是从 `soc_pseudo_writer` 的 case 语句抄来的，`lib/jet32.py` 只是同源交叉校验；逻辑（d 计算、min(31)、有效性、打包、AXI 计数）是独立 golden，但**调色板常量与外部的 JET32 数值一致性不由本测试证明**（见 §7 R-4）。

### P1-06 `soc_lut_loader` + `soc_lut_preload_src` — PASS（49 CHECK）

- **头/整块/CRC**：`test_good_random_luts` 用固定 seed 生成两个不同 614,400 B 随机 LUT，本地 `crc32_std` 按标准反射多项式独立计算并 `build_header()` 构 64 B 头；`lut_common.py` 的 256-bit 稀疏 AXI 写从机记录每次 AW/W/B；断言 `good_done`（1,272,066 周期）、`lut_valid=1`、`err_hdr=0`、`err_crc=0`、`busy=0`；flash 读取字节序列 `64+614400+614400=1,228,864` 无地址错；`verify_axi` 断言 2400 bursts、38,400 beats、`AWLEN=15`、`SIZE=5`、INCR、ID 0x71、WSTRB、WLAST、地址连续、无跨 4KB、32B 对齐；`verify_memory` 逐字节/逐字比较两块 LUT 内存（`word_mismatches=0 stray_writes=0`）；本地 CRC 与 `cocotb/lib/crc32` 交叉一致。
- **负向**：`test_bad_headers` 对 magic/version/header_size/width/height/format/rsv0/offset_l/size_l/offset_r/size_r/reserved/header_crc32 共 **13 种坏头**逐个断言 `done=1, lut_err_hdr=1, lut_err_crc=0, lut_valid=0, busy=0`、**0 bursts/0 W beats**、只读 64 B 头；`test_bad_lut_crc` 对 LUT_L 数据翻转、LUT_R 末字节翻转、头内期望 CRC_L 错、burst20 BRESP SLVERR 分别断言 `lut_err_crc=1, lut_valid=0`、已写 burst/beat 数与停止点；复位清粘滞。`test_lut_preload.py` 验证预装源镜像的头/CRC 与写入（恒等 LUT 全零、nonzero=0/missing=0/stray=0、2400 bursts、`lut_valid=1`）。
- **LIMITATION 核对**：README 如实写明全尺寸真实跑完、耗时、`fl_valid` 间歇断流未覆盖、`start` 在 done=1 后再次拉高仅结构检查未单独断言、QSPI 真实源未实现、Icarus 已知 constant-select 警告。代码注释 `test_bad_lut_crc.py` 里 “(e) once done, a new start pulse is ignored” 下面实际只做了 `reset_clears_sticky` 检查（无假通过，README 已如实降级声明），属轻微注释漂移。

### P1-07 UART / 命令壳 / 统计 / `ms_tick` — PASS（245 CHECK）

- **UART 物理层**：`test_01_uart_phy` 以引脚级采样 TX 帧（start=0、8 位 LSB-first、stop=1、位时间 868 周期=86,800 ns @100 MHz）5 种 payload；RX 多种字节/帧错/错误波特率/resync；`uart_read_line` 逐字节按 115200 中点采样。
- **逐命令字符串**：`send_cmd()` 启动读线程后发命令，读回整行与 golden `==` 比较（`OK PONG\r\n`、`OK VERSION 2.0\r\n`、`HELP` 全串、`OK/ERR …\r\n`）；覆盖 `PING/VERSION?/HELP/STATUS?/STATS?/CLRSTAT/THRESH?/THRESH=<n>/START/STOP/ABORT/MON=<0|1>` 的大小写/`\n`/`\r\n`/`\r`、空行、背靠背命令、`STATUS?` 11 位顺序与 `err=%08X`、`STATS?` 16 字段顺序与值、`$STAT` 原子整行和字段、未知命令 `ERR CMD`、参数 `ERR ARG`、行界 63/64/70 字节的 `ERR LINE`/恢复。
- **THRESH 边界**：`test_05_thresh` 覆盖默认 20、`THRESH=0`（回复/端口/保持）、1000 与 leading zeros、1001/65535/65536/65539/65540/999999999/`1001000000000000`/55 个 9 的全部 `ERR RANGE` 且 `window_ms` 保持 1000，非数字/负数/空/`12x`/带空格 `ERR ARG` 且保持；小写 `thresh=0025` → 25。`thresh_65536`/`65539` 在修复前的 bug 特征化 CHECK 已被替换（见 §4）。
- **事件计数/粘滞/清统计**：`test_07_stats_events_clrstat` 注入 13 种 `ev_*`（rxL 3、rxR 2、paired 5、rej_window 1、drop_busy 2、drop_superseded 1、rect_done 4、sgm_started 1、sgm_done 3、cam_ovfL 2、cam_ovfR 1、raw_starve 1、bus_err 2），逐端口与 `STATS?` 文本双重核对；`err_set` 粘滞 OR；2 次 ABORT 使 `aborts=2`；`CLRSTAT` 清 14 个计数与粘滞 err、保持 `window_ms`/run、之后仍可写可 START，`STATS?`/`STATUS?` 文本再核对。`START/STOP/ABORT` 幂等/脉冲一次/配置保持；`MON` 0/1/非法参数；`ms_tick` 125 MHz 1 ms=125,000 周期、首 tick 时刻、单周期宽、32-bit timestamp；`$STAT` 用加速实例验证周期/门控/字段。
- **LIMITATION 核对**：README 如实写明真实 100 MHz 的 1000 ms `$STAT` 未直接仿真（改用同 RTL 的 `u_mon_accel`：`CLK_HZ=2_000_000`、`MON_DIV=CLK_HZ` → 20 ms，divider 逻辑与真实相同）；`soc_stats` 的 top 级事件同步/`status_bits`/`err_set` 映射在 `soc_top` 中、不在本单测；`THRESH=0` 配对语义在 P1-04；START/STOP/ABORT 下游效果不在本目录；UART RX overrun 未实现；无全局 sim timeout（仅 40 ms reply watchdog）。`p1_uart_cmd` 无旧 TB 需求（`cam_tb` 本就无 uart_cmd TB）。

### P1-08 HDMI 时序 / `display_out` / `display_fetch` / `display_linebuf` / TMDS — PASS（80 CHECK）

- **整帧 2.475M 拍**：`test_full_frame.py` 采样 `(hcnt,vcnt)` 从 `(0,0)` 到 `(2199,1124)` 的**全部 2,475,000 个像素周期**，断言 `h_wrap=1125`、`v_wrap=1`、`timing_full_frame_2475000_cycles`；逐拍 `DisplayTracker.sample()` 核对 hcnt/vcnt/xpos/ypos/DE/HSYNC/VSYNC/frame_start/line_start、`dbg_*` 副本、`frame_tog`、`disp_en`（vcnt68 锁存）、`fetch_err=0`、probe 无 X；`finalize()` 对 12 个错误类别（timing/timing_dbg/frame_tog/disp_en/fetch_err/no_x/region_sel/pixel_pipe/pixel_data/rgb888/ready_toggle/tmds）逐类断言错误数 0。
- **三区域/像素/TMDS**：全帧断言左/右/伪彩各 **307,200** 个 pattern 像素（vcnt 73..552、603..1082 行集完整）、区域外 **1,152,000** 个有效像素为黑、`pix_checked=2,073,600`；每拍比较 `pix565` 与 `PatternMemory` 独立 golden（RAW 行相关 pattern 覆盖 bank 奇偶）、RGB888 零扩展、`rsel/ra`、bank 奇偶、RAM 读延迟、ready_toggle 可用性；**TMDS** 将 `tmds_encoder` 的 3 路 10-bit 输出逐拍与本地 `tmds_ref.py`（按 DVI 1.0 独立实现，并由 `tmds_ref_crosscheck_with_cocotb_lib` 与 `lib/tmds_ref.py` 交叉核对）比较，`tmds_checked=7,424,976`（= (2,475,000−8)×3，从 `n≥8` 起的每个采样 3 lane），0 mismatch；4 种控制 token 均观察到（合计 401,397）。
- **4KB=0 / 反压 / 帧跟随**：`analyze_axi_log` 在函数内**硬断言**任意 burst 不得跨 4KB（`(addr&0xFFF)+(arlen+1)*32 > 4096` 即 `errors.append`），并期待每行 5 个 8-beat burst（ARLEN=7、256 B）；全帧断言 7200 AR / 57,600 R beats / 7200 RLAST、`axi_no_4kb_boundary_crossing_0_of_7200`、`axi_bursts_arlen7_addr_4kb_clean`。`test_stall_ready.py` 在 RAW_L row7 burst0 注入 2200 aclk 的 AR 停顿，断言期间 payload 稳定、受影响行整体黑/无撕裂、行 73..79 与 83..140 正确、5 个 burst 最终都被服务、930,576 个 TMDS 符号核对。`test_disabled.py` 全帧 `hold_valid_l=0, hold_valid_p=0`：左/伪彩各 307,200 黑、右正确、RAW_L/PSEUDO 不取数。`test_slots_frames.py` 两帧：帧中改 hold 输入直到下一帧 vcnt68 才生效、帧 0 仍全用旧槽、帧 1 用新槽 base、79 行新槽 RAW 数据；`test_disabled` 等全帧时序逐拍。
- **LIMITATION 核对**：README 如实声明 OSERDES/OUTBUFDS 用 `cam_tb/stub_serdes.v`（`DO=0`，串行引脚恒 0，10:1 串行/742.5 MHz 时钟/引脚未验，只验到 `tmds_encoder` 10-bit 输出）；本地 AXI 事件从机（非真实互联/DDR3，无 R 反压/SLVERR/乱序/多 ID）；`frame_mgr` 不在 DUT，hold 输入由 TB 驱动；复位/CDC 仅正常功能、无亚稳态；帧 1 在 vcnt=150 结束，伪彩帧 1 的 `en_p=0` 黑由 `test_disabled` 帧 0 覆盖；时钟按 ps 取整；无随机时序。**统计口径观察（低，§6 L-3）**见下。

### P1-09 `soc_async_fifo` / `soc_event_sync` / `soc_reset_sync` / `soc_ms_tick` — PASS（164 CHECK）

- **FIFO**：3 个参数组（w16/a10 深度 1024、w8/a3 深度 8、w32/a5 深度 32），每组 4 个 testcase：`test_fifo_random_10k_order` 固定 seed 随机读写各 10,000 项，`deque` 逐项顺序 scoreboard（`mismatch=0/underflow=0/expected 清空`），空读尝试不推进指针、写满反压（wfull 时继续 wpush 的哨兵值不得写入/覆盖）、满后再排空与后续流量逐项相等；定向满阈值恰在深度处、满保持、空 rdata 保持、空忽略 rpop、背靠背读写；异步复位在非时钟沿断言后 1 ps 检查 wbin/wgray/rgray 等清零、输出保持、释放后全新顺序；`empty_holds_ignores_rpop`、`empty_read_attempts_never_consume` 等。
- **event_sync**：N=1 与 N=8 两个 suite，各自 3 个 testcase：背靠背最小合法间隔（N=1 每路 128，N=8 每路 1024 事件）逐路计数精确、无丢重、脉宽恰 1 目标周期；随机间隔每路 400 事件（N=8 共 3200）逐路精确、无串扰；异步复位（非时钟沿）1 ps 后 `t/s1/s2/s3=0,dst_pulse=0`、20 个目的周期无伪脉冲、释放后再发 24 事件/路精确恢复。
- **reset_sync**：异步断言在 25 个非时钟沿时刻立即生效（1 ps 后 `rst_n=0,sync=00`）、释放后第 1 个 clk 沿仍复位、第 2 个 clk 沿释放；独立 golden 计算每次释放后的第 2 个上升沿时刻与实测 `rst_n` 上升沿列表逐项相等、所有跳变时刻属于异步断言或 clk 上升沿（无毛刺）。
- **ms_tick**：`tick_125m`（CLK_HZ=125 MHz，真实 8 ns 时钟跑满 1 ms=125,000 周期）与 `tick_1m`（1 MHz，1000 ns 时钟，1 ms=1000 周期）各 3 个 testcase（period/rollover/reset）：首 tick 恰在 DIV 个周期后、tick 单 clk 宽、周期精确 DIV 周期、timestamp 递增、32-bit 回绕（白盒 deposit 近 0xFFFFFFFF）、异步复位清零与释放后从完整 DIV 周期重新开始。
- **LIMITATION 核对**：README 如实写明只验两个 CLK_HZ、回绕用 deposit、未测非法参数；p1_misc 的 `run.py` 判据严格（8 个 suite 全 PASS + rc=0 + 无 CHECK FAIL + suite 计数 8）。日志 `suites=8 testcases=25 failed=0`。

---

## 4. 修复残留与 v0.13 四个 RTL 修复点核对

### 4.1 旧“特征化 bug 通过”断言残留 grep

在项目根全树 grep `KNOWN_RTL_BUG|rtl_bug|_bug_wraps|spec_expected`，命中只出现在：

- `reports/p1_pre_fix_v0p12_logs/` 下的历史日志/历史 BUG.md（保留的修复前证据）；
- `p1_uart_cmd/BUG.md`（说明哪些旧 bug 特征化 CHECK 已被替换）、`p1_frame_mgr/BUG.md`（历史证据摘录）。

**所有当前生效的 `p1_*/test_*.py`、`*model*.py`、`run.py` 与 `hw/soc/rtl/*` 中均无这些标识**（额外 grep `bug01|known_bug|_bug_|observed_refcnt` 在活动测试代码中也无命中）。修复前日志确实显示旧测试曾“带 bug PASS”，与 v0.13 重写后的规范断言形成对照：

| 修复 | 修复前日志证据（`reports/p1_pre_fix_v0p12_logs/`） | 当前 canonical 证据 |
|---|---|---|
| FIX-01 `soc_frame_mgr` refcnt | `p1_frame_mgr.run.log`：`KNOWN_RTL_BUG BUG-01 … rtl_actual ref1[0]=2 (model=2)`；`CHECK bug01_observed_refcnt_grows_1_to_2 PASS`、`bug01_downstream_alloc_blocked PASS`；旧结果 `cycles=49880` | 120 CHECK PASS；`ten_reacquires_same_latest_refs_stay_1`、`new_L_frame_old_slot_released_to_free` 等；`cycles=51180` |
| FIX-02 `soc_cmd_shell` THRESH 回绕 | `p1_uart_cmd.run.log`：`CHECK thresh_65536_rtl_bug_wraps_to_0 PASS`、`thresh_65539_rtl_bug_wraps_to_3 PASS`；旧 `cycles=399027840` | 245 CHECK PASS；`thresh_65536_err_range`、`thresh_65539_err_range`、`thresh_65536_keeps_window_ms_1000`、`thresh_55_digits_err_range` 等；`cycles=411416280` |
| FIX-03 `soc_cam_dma` 帧中 SOF | `p1_cam_dma.run.log`：`CHECK sof_restart_ev_bad_pulse_carries_NEW_cur_seq7_cur_slot3 PASS`、`sof_restart_only_ONE_alloc_request_for_TWO_frames PASS`、`sof_restart_frame_mgr_models_slot2_leaked_FILL_slot3_READY PASS`、`slot3_memory_bit_exact_beatsB_despite_no_alloc PASS`（seed=1 旧跑，已记 BUG.md） | 190 CHECK PASS；`ev_bad_pulse_carries_OLD_cur_seq6_cur_slot2`、`TWO_alloc_requests…each_granted`、`old_slot2_FREE_new_slot3_READY_no_leak` 等 |
| FIX-04 `soc_display_fetch` 4KB | `p1_display.run.log`：`INFO AXI 4KB-boundary: 270 of 4320 bursts cross a 4KB boundary (first: ['0xf00','0x400f00','0x2f00',…])`（旧结果仍 PASS） | 80 CHECK PASS；`axi_no_4kb_boundary_crossing_0_of_7200`、`axi_bursts_arlen7_addr_4kb_clean`、`axi_beats_and_rlast_full_frame`（7200/57600/7200） |

### 4.2 四个 RTL 修复点与测试期望一致性

1. **`hw/soc/rtl/soc_frame_mgr.sv`（acquire 分支，第 281–323 行）**：三路（L/R/pseudo）在 `acq_pend` 时先判 `dhold_vl && !(latest1_valid && latest1 == dhold_l)` 才释放旧 hold（减 ref、必要时置 FREE）；随后的 acquire 只有 `!(dhold_vl && dhold_l == latest1)` 才 `ref+1`；同槽重取时两侧都跳过 → 净 0。与测试 `ten_reacquires_same_latest_refs_stay_1`、`new_L_frame_old_slot_released_to_free`、`unchanged_R_and_pseudo_keep_refs`、`stress_*` 及 model v0.13 语义一致。`threshold_ms==0` 分支注释/实现均为“丢较旧 pending、不配对”（第 336–353 行），测试 `thresh0_drops_older_keeps_newer`、`thresh0_no_pair` 一致。
2. **`hw/soc/rtl/soc_cmd_shell.sv`（`P_PARSE` 第 581–599 行、`P_APPLY` 第 600–606 行）**：数字字符一律合法；`parse_bad` 仅非数字置位；`if (parse_val <= 16'd1000) parse_val <= parse_val*10 + digit`，一旦 `>1000` 冻结（最大计算 10009，不溢出 16-bit）；结束时 `dec_q` 高位携带 `parse_val` 与 `ERR_RANGE/ERR_ARG` 标记；`P_APPLY` 中 `>1000 → RK_ERR_RANGE`、仅在合法且 `<=1000` 时写 `window_ms`。与生成器 `hw/soc/tools/gen_cmd_shell.py` 第 448–462 行同构，与 `test_05_thresh` 的 1001/65535/65536/65539/65540/999999999/长串 → `ERR RANGE`、非数字 → `ERR ARG`、`window_ms` 保持断言一致。
3. **`hw/soc/rtl/soc_cam_dma.sv`（`D_MARK` 第 205–232 行、`D_SOF2ALLOC` 第 233–246 行、`D_DROP` 第 113–130 行）**：`D_MARK` 的 good 条件为 `beat_idx==BEATS_PER_FRAME && marker_q[19:0]==307200 && lines==480 && beats==19200 && flags[59:52]==0 && !bad_q`；遇新 SOF（`marker_q[263:256]==8'h01`）只置 `ev_bad`（此时 `seq_q/slot_q` 仍是旧值）并转 `D_SOF2ALLOC`；`D_SOF2ALLOC` 从 `marker_q` 装入新 SOF 的 `seq_q/slot_q`、清计数/标志后转 `D_ALLOC`（获批→`D_AW`，被拒→`D_DROP`）；`D_DROP` 遇新 SOF 置 `ev_starve` 并同样转 `D_SOF2ALLOC` 重同步。与测试期望“旧 6/2 的 ev_bad、新 7/3 的第二次 alloc、拒绝→drop→重同步、旧槽回 FREE、无泄漏”一致。`D_EOFW`（第 195–204 行）只认 tag=02、丢弃杂散条目——这是已披露的未改限制。
4. **`hw/soc/rtl/soc_display_fetch.sv`**：文件头（第 11–16 行）说明每行 5 个 8-beat INCR；`burst_addr = base_c + src_row_c*1280 + (burst_idx<<8)`（第 126–127 行）；`m_axi_arlen = 8'd7`（第 130 行）；`beat_no <= {2'b00, burst_idx, beat_in_burst}`（第 181 行），`beat_in_burst==7` 时 `burst_idx==4` 结束一行并翻转 `ready_tog`，否则 `burst_idx+1`（第 189–197 行），`we_l/r/p = … && beat_no < 40`。与 `p1_display/tb_common.py` 的 `AxiSlave`（期待 ARLEN=7）、`analyze_axi_log`（5 burst/行、4KB 断言）及 `test_full_frame` 的 7200 AR/57,600 beats/7200 RLAST、`cross4k=0` 期望一致；修复前 270/4320 与修复后 0/7200 的量级也互相印证。

### 4.3 旧 TB 回归日志

- `p1_cam_dma/legacy_tb_cam_dma.log`：`TB_CAM_DMA_PASS (good=3 bad=3 starve=1 bursts=12013 wbeats=96104 alloc_req=7)`，存在。
- `p1_display/old_tb_display.log`：`INFO display counts: L=307200 R=307200 pseudo=5120 black=474881 errors=0`、`TB_DISPLAY_PASS`，存在。
- `p1_frame_mgr` 旧 TB：`p1_frame_mgr/README.md` 记录 `iverilog -g2012 … tb_frame_mgr.sv soc_frame_mgr.sv && vvp` → `TB_FRAME_MGR_PASS (paired=4 rej=1 dropbusy=1 sup=1 starve=1 start=2)`；`reports/p1_legacy_iverilog_v0p13.log` 第 17–21 行同样输出；`cam_tb/results_iverilog.txt` 也含该行。
- 全量旧 iverilog TB（9 个，含 rect_engine）在修复后 RTL 上 `reports/p1_legacy_iverilog_v0p13.log` 显示 9/9 PASS（TB_SCCB_PASS、TB_OV5640_INIT_PASS、TB_DVP_CAPTURE_PASS、TB_CAM_DMA_PASS、TB_FRAME_MGR_PASS、TB_RECT_ENGINE_PASS、TB_PSEUDO_WRITER_PASS、TB_DISPLAY_PASS、TB_LUT_LOADER_PASS）。`p1_uart_cmd` 无需旧 TB（`cam_tb/` 无 uart_cmd 旧 TB）。

---

## 5. 独立重跑记录（A9 实跑，2026-12-22）

在 WSL Ubuntu 的 `hw/soc/sim/cocotb/` 下串行执行 `python3 p1_xxx/run.py --seed 20261222`（9 个全部重跑）。每次：`cp -p` 备份 `run.log` 与目录内 `results_*.xml` 到 `/tmp/a9_audit_backup/<dir>/` → 运行 → 记录退出码/stdout 的 TEST_RESULT/CHECK 计数 → 比较 TEST_RESULT（用 `sed 's/ wall_s=[0-9.]*//'` 去除 wall_s）与 CHECK 行排序集合 → `cp -p` 恢复 `run.log` 与 `results_*.xml` → 计算 `run.log` SHA-256 与运行前比较。全部 **exit code 0**、CHECK 行集合与 canonical **完全一致**、`run.log` 恢复后哈希与运行前一致。

| 目录（ID） | 重跑 exit | 重跑 TEST_RESULT（仅 wall_s 与 canonical 不同） | 重跑 CHECK PASS/FAIL | TEST_RESULT 忽略 wall_s 与 canonical 相同 | CHECK 行集合相同 | 恢复后 `run.log` SHA-256 与运行前相同 |
|---|---:|---|---:|---|---|---|
| `p1_sccb_init` (P1-01) | 0 | `TEST_RESULT P1-01 PASS seed=20261222 cycles=1000560 wall_s=6.76 test=p1_sccb_init` | 110 / 0 | 是 | 是（110） | 是 |
| `p1_dvp_capture` (P1-02) | 0 | `TEST_RESULT P1-02 PASS seed=20261222 cycles=8707295 wall_s=63.20 test=p1_dvp_capture` | 69 / 0 | 是 | 是（69） | 是 |
| `p1_cam_dma` (P1-03) | 0 | `TEST_RESULT P1-03 PASS seed=20261222 cycles=7409296 wall_s=85.84 test=p1_cam_dma` | 190 / 0 | 是 | 是（190） | 是 |
| `p1_frame_mgr` (P1-04) | 0 | `TEST_RESULT P1-04 PASS seed=20261222 cycles=51180 wall_s=3.42 test=p1_frame_mgr` | 120 / 0 | 是 | 是（120） | 是 |
| `p1_pseudo_writer` (P1-05) | 0 | `TEST_RESULT P1-05 PASS seed=20261222 cycles=5285736 wall_s=54.89 test=p1_pseudo_writer` | 27 / 0 | 是 | 是（27） | 是 |
| `p1_lut_loader` (P1-06) | 0 | `TEST_RESULT P1-06 PASS seed=20261222 cycles=40804640 wall_s=277.24 test=p1_lut_loader` | 49 / 0 | 是 | 是（49） | 是 |
| `p1_uart_cmd` (P1-07) | 0 | `TEST_RESULT P1-07 PASS seed=20261222 cycles=411416280 wall_s=308.74 test=p1_uart_cmd` | 245 / 0 | 是 | 是（245） | 是 |
| `p1_display` (P1-08) | 0 | `TEST_RESULT P1-08 PASS seed=20261222 cycles=54326058 wall_s=180.89 test=p1_display` | 80 / 0 | 是 | 是（80） | 是 |
| `p1_misc` (P1-09) | 0 | `TEST_RESULT P1-09 PASS seed=20261222 cycles=17436751 wall_s=17.60 test=p1_misc` | 164 / 0 | 是 | 是（164） | 是 |

补充：

- canonical `wall_s` 见 §2.2 表；重跑 wall 时间因主机负载不同而有差异（例如 P1-04 2.90→3.42 s、P1-07 377.66→308.74 s、P1-08 193.96→180.89 s、P1-06 266.85→277.24 s），均在同一量级，`cycles`（仿真 ns）与 `seed` 等非 wall 字段逐字节一致。
- 重跑后最终检查：canonical 9 个 `run.log` 的 SHA-256 与运行前一致；`results_cocotb_p1.txt` 未被改写（mtime 仍 13:14:40，SHA-256 不变）；9 行 `TEST_RESULT` 与各 `run.log` 最后一行仍 9/9 匹配；`CHECK FAIL` 总数为 0；`CHECK PASS` 总数 1054。
- `p1_display` 重跑时 stdout 仅有 `TEST_RESULT` 一行（by design），其 CHECK 计数取自重跑后的 `run.log`。
- 没有 RTL/测试/其它报告被修改（本报告是本次审计唯一写入文件）。

---

## 6. 发现（按严重度）

**致命：未发现。重大：未发现。中等：未发现。** 没有发现会导致 Gate G1 结论失效的测试漏洞、硬编码 PASS 或残余 bug 特征化断言。

### 低级别（文档/测试卫生，不影响 P1 结果）

| 编号 | 位置 | 发现 | 影响评估 |
|---|---|---|---|
| L-1 | `p1_frame_mgr/run.py`、`p1_pseudo_writer/run.py`、`p1_lut_loader/run.py`、`p1_uart_cmd/run.py`、`p1_display/run.py` 的 `parse_results` | 只把 `failure`/`error` 计入失败，未把 `<skipped>` 计入失败；与 cocotb README §3 “skipped==0 才 PASS”文字不完全一致（其余 4 个 runner 已把 `skipped` 计为失败） | 当前无任何 `skip` 标记（grep 无），所有日志 `SKIP=0`、25+7+… testcase 均实际运行，**不影响本次 gate**；若未来加 skip 会被误判 PASS，建议统一按 README 契约把 skipped 计入失败 |
| L-2 | `p1_frame_mgr/test_frame_mgr.py:1003` | `check(dut, errors, "random_model_equiv_6000_cycles", True, …)` 以字面量 `True` 打印 CHECK | 真正检查由每周期 `Bench.compare()`（不一致即 `raise AssertionError`）与 `compare("random_final")`/`compare("random_drain")` 完成；不会假通过，但该 `CHECK … PASS` 行不是断言驱动，建议改为 `not errors` 或删去该占位 |
| L-3 | `p1_display/README.md`（(d) TMDS 段）与 `tb_common.py:540-558` | README 写“6,220,800 data symbols + 1,204,191 control symbols = 7,424,976 compared symbols”，但算术和是 **7,424,991**；实际 `tmds_checked=7,424,976 = (2,475,000−8)×3`（从 `n≥8` 起每个采样 3 lane）。`tmds_data_syms`/`tmds_ctrl_syms` 在 `n=3..7` 的 5 个 warm-up 采样也各计 3 个（共 15 个）但未参与比较；`test_full_frame` 的 CHECK 分别断言三个数（data=6220800、ctrl=1204191、checked=7424976），并非相加关系。stall 日志也出现 `tmds_checked=930576 data+ctrl=930591`（同样差 15） | **未比较的 15 个符号只来自 probe2 尚无效的初始 warm-up 周期**；所有有效采样（n≥8）的 7,424,976 个符号均由 `tmds` 比较器逐符号检查且 0 mismatch。结论不受影响，建议 README 改为“比较 7,424,976（=6,220,800 data + 1,204,176 ctrl）”，并把 data/ctrl 统计改为只覆盖被比较样本 |
| L-4 | `p1_dvp_capture/BUG.md` 头部与 FINDING-DVP-1 段、`p1_dvp_capture/README.md` LIMITATION 段 | 仍写“No RTL was modified / suggested fix (not applied) / RTL comment says bit0”，但 v0.13 已在 `hw/soc/rtl/soc_dvp_capture.sv:13-14` 把注释改为 `bit1 (data[53]) = FIFO overflow`（行为未变） | RTL、测试（`overflow_err_flag_is_bit1_data53_as_RTL_codes`）与 `P1_UNIT_REPORT` 一致，仅两份文档陈旧；纯文档漂移 |
| L-5 | `p1_lut_loader/test_lut_loader.py:353` | 注释 `(e) once done, a new start pulse is ignored` 下方实际只检查 `reset_clears_sticky`，没有执行第二次 start 的用例；README “未单独断言，仅结构检查”已如实降级声明 | 不会假通过；README 诚实，建议同步代码注释（或补该用例） |

### 提示（非缺陷，但审计披露）

- **P1-01 表常量来源**：期望表从 `soc_ov5640_table.sv` 解析（正是 Acceptance “与 table 逐项一致”），只有 3 个锚点硬编码；表值对照 OV5640 厂商推荐配置的独立正确性不在本 P1 证明范围。
- **P1-05 调色板来源**：`JET32` 表抄自 RTL case 语句（注释明言），与 `lib/jet32` 的交叉校验为同表；d 计算/有效性/打包/地址/计数为独立 golden。
- **`run_stdout.log` 与 `run.log`**：`p1_display` 的 stdout 仅 TEST_RESULT 一行（设计如此），完整日志在 `run.log`，无需视为不一致。

---

## 7. LIMITATION 与残余风险（如实披露）

1. **DVP 坏帧的错误归属**：`soc_dvp_capture` 对短行/长行/缺行/早 vref 不置错误位（`err=0`），只输出实际计数；坏帧由 `soc_cam_dma` 的 EOF 计数（307200/480/19200）与 flags 检查拒绝（P1-03 已测）。若异常几何恰好保持总 pix/lines/beats 不变，采集端不会发现——属体系结构残余风险，不是 P1-02 测试假通过（README/BUG 已披露）。P1-02 异常用例是小帧（WARMUP=1），但同一 RTL FSM/计数/打包逻辑。
2. **`soc_cam_dma` `D_EOFW` 未改**：19,200 beat 写完后等待 EOF 期间若先来新 SOF（旧 EOF 丢失）仍按 stray 丢弃，直到下一个 EOF；本轮只修 `D_MARK`/`D_DROP` 路径。测试未覆盖该具体序列（README/BUG 已声明）。
3. **EOF-bad 帧数据已写入槽但不发布（FINDING-DMA-1）**：坏帧的 2400 bursts 已在 EOF 前流式写入，RTL 仅抑制 `ev_good`/`frame_seq`/`slot` 并用 `ev_bad` 释放 FILL 槽；只有 alloc 被拒才是 0 burst。与“零写入”的早期计划措辞不同，计划和 P1-03 README/BUG 已更正；若业务要求真正零写入需改流式架构。
4. **参考模型的同源风险**：P1-04 的 Python 模型按规格/RTL 语义转写（README 承认）；P1-01 表、P1-05 JET32 取自 RTL 常量；各 TB 多为本地模型，未全部依赖 `cocotb/lib`（`p1_pseudo_writer` 用 lib `jet32`、`p1_lut_loader` 用 lib `crc32`、`p1_display` 用 lib `tmds_ref` 交叉核对）。混合语言/独立算法实现能抓实现偏差，但“RTL 与规格整体同向偏离”依赖定向规格断言（refcnt、THRESH、SOF、4KB、THRESH=0 等已由定向断言抓到并修复）。
5. **已声明的仿真替代/覆盖缺口**（详见各 README 与 `P1_UNIT_REPORT` §6）：
   - P1-01 时间加速（TICK_DIV=4/CLK_HZ=1e6/缩短延时/watchdog tmr VPI 预装）；250 kHz 由默认 TICK_DIV=100 单独实测。
   - P1-02 异常用例小帧 + WARMUP=1；完整 640×480 仅一次默认参数。
   - P1-03 仅 camera-2 参数；合成 FIFO 条目流、本地 AXI 从机、本地 frame_mgr 模型、确定性背压（非随机）。
   - P1-04 随机 6000 周期固定 seed，非形式化穷举。
   - P1-05 未做随机 backpressure（r_valid 恒 1 等），只覆盖错误注入路径。
   - P1-06 未覆盖 `fl_valid` 间歇断流/重复 start；全尺寸 2×614,400 B 真实跑完。
   - P1-07 真实 100 MHz 的 1 s `$STAT` 周期未直接仿真（加速实例同 RTL divider，MON_DIV=CLK_HZ，20 ms）；soc_top 的 err_set/status_bits 组成与事件同步未在本目录覆盖。
   - P1-08 OSERDES/OUTBUFDS 为桩（`DO=0`，串行引脚恒 0），10:1 串行/742.5 MHz/引脚 TMDS 未验；AXI 从机非真实互联/DDR3（无 R 反压/多 ID/乱序）；`frame_mgr` 不在 DUT；帧 1 只到 vcnt=150；时钟 ps 取整；无随机时序。
   - P1-09 `ms_tick` 仅 125 MHz/1 MHz 两档；32-bit 回绕用白盒 deposit；非法参数未测。
6. **单模块范围**：本审计只覆盖 P1 外围模块（P2 DDR3 IP、P3 链路、P4 整机冒烟、PDS 仿真库/Verilator/UVM 探针均未开始/未验证，`P0_ENV_REPORT` 已声明）。P1 的 PASS 不构成对整机、时序签核或板级行为的结论。

---

## 8. Gate G1 结论

**G1：PASS。**

依据（全部为本次实际核对/运行）：

1. `results_cocotb_p1.txt`：9 行 `TEST_RESULT P1-01…P1-09 PASS seed=20261222`，`total=9 pass=9 fail=0 missing=0`，`# gate_p1: PASS`，与 9 个 `run.log` 的唯一 `TEST_RESULT` 行逐字节一致。
2. 逐目录 canonical 日志：`CHECK PASS` 共 **1054**（110/69/190/120/27/49/245/80/164），`CHECK FAIL` **0**，`TEST_RESULT` 行每目录唯一；`run.py`/`lib/run_p1.py` 的 PASS/FAIL/退出码链路真实、失败会传播，非硬编码。
3. 防假通过抽查：各 P1 的关键验收断言（254 项、640×480 逐 beat、AXI 256-bit/坏帧/帧中 SOF、refcnt 规格断言/随机、307200 像素 bit-exact、LUT 头/CRC/整块、逐命令字符串/THRESH 边界/事件计数、2.475M 拍/三区域/TMDS/4KB=0、10k FIFO/event/reset/tick）均由断言/RTL 无关 Python golden（或明示的交叉校验）驱动；活动代码与 RTL 中**无** `KNOWN_RTL_BUG`/`_bug_wraps`/`spec_expected` 等旧特征化残留（仅历史 `BUG.md`/pre-fix 日志保存证据）。
4. 四个 v0.13 RTL 修复点与测试期望逐项一致；旧 TB 日志存在且通过（`legacy_tb_cam_dma.log`、`old_tb_display.log`、`TB_FRAME_MGR_PASS`、`reports/p1_legacy_iverilog_v0p13.log` 9/9）。
5. A9 **独立重跑全部 9 个目录**（`--seed 20261222`）：exit code 全 0，TEST_RESULT 忽略 `wall_s` 后与 canonical 全部一致，CHECK 行集合全一致，重跑耗时同量级；canonical 日志已恢复且哈希前后一致，汇总文件未被改写。
6. 未发现致命/重大/中等问题；§6 的低级别文档/测试卫生项（L-1…L-5）与 §7 的残余风险均已如实披露，不改变 G1 结论，但建议后续统一（尤其 L-1 的 skipped 判定与 L-3 的 TMDS 统计口径）。

**判定范围声明**：本 G1 结论只针对 `SIM_PLAN.md` v2.1 §5 的 P1 单模块 cocotb 功能仿真及其 `make p1` 产物；不涉及 P2/P3/P4、PDS simlib、Verilator/UVM 或时序/板级签核。

---

## 9. 审计证据索引

（路径均相对 `Pango_version_project/sgm_4_path_dsh/`）

- `hw/soc/sim/cocotb/results_cocotb_p1.txt`（SHA-256 `2f5532479a8e327ad1ba73f3163836f8b44158ddbf95b2df5748c2a5f10806c9`）
- `hw/soc/sim/cocotb/p1_*/run.log`（canonical，恢复后 SHA-256 见 §2.2/§5）、`p1_*/run.py`、`test_*.py`、`*/model*.py`、`README.md`、`BUG.md`
- `hw/soc/sim/cocotb/lib/run_p1.py`、`lib/README.md`、`hw/soc/sim/cocotb/README.md`
- `hw/soc/sim/reports/p1_pre_fix_v0p12_logs/`（修复前日志/BUG 证据）
- `hw/soc/sim/reports/p1_legacy_iverilog_v0p13.log`、`hw/soc/sim/cam_tb/results_iverilog.txt`、`hw/soc/sim/cam_tb/run_all.sh`
- `hw/soc/rtl/soc_frame_mgr.sv`、`hw/soc/rtl/soc_cmd_shell.sv`、`hw/soc/rtl/soc_cam_dma.sv`、`hw/soc/rtl/soc_display_fetch.sv`、`hw/soc/rtl/soc_dvp_capture.sv`、`hw/soc/tools/gen_cmd_shell.py`
- `SIM_PLAN.md` v2.1 §5（第 270–287 行）、`SOC_SPEC.md`（第 225、270、247、265 行等）
- 重跑备份：`/tmp/a9_audit_backup/<dir>/{run.log,results_*.xml}`（WSL 内部临时目录，仅供本次审计恢复用，不计入交付物）

*报告完。*
