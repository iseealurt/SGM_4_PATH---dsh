# P1_UNIT_REPORT — P1 外围单模块仿真（cocotb）执行与 Gate G1 报告

| 项 | 内容 |
|---|---|
| 日期 | 2026-12-22 |
| 计划 | `SIM_PLAN.md` v2.1（P1 = cocotb 2.1.0 + Icarus Verilog 12.0；数据链路/整机才用 Verilator） |
| 工具 | WSL Ubuntu 24.04 · Python 3.12 · **cocotb 2.1.0** · **Icarus Verilog 12.0** · cocotbext-axi 0.1.28 |
| 被测 RTL | `hw/soc/rtl/`（v0.12 基线 + P1 发现并修复的 4 个缺陷 → **v0.13**，修复见 §5） |
| 回归入口 | WSL：`cd hw/soc/sim/cocotb && make p1`（默认 `SEED=20261222`） |
| 结果 | **9/9 PASS**，`cocotb/results_cocotb_p1.txt`：9 行 `TEST_RESULT P1-0x PASS seed=20261222 …` + `# summary: total=9 pass=9 fail=0 missing=0` + `# gate_p1: PASS` |
| 规模 | 9 个目录 · **71 个 testcase** 全过 · **1054 条 `CHECK … PASS` / 0 条 FAIL** · 一次全量 `make p1` 墙钟 **1064.8 s（17 分 45 秒）**，exit 0 |
| 独立审计 | `hw/soc/sim/reports/VERIFICATION_AUDIT.md`（A9） |
| **Gate G1** | **PASS**（附 §6 加速/受限项与 §7 遗留；无静默跳过） |

> 范围：本轮只执行 **P1**。P2（DDR3 IP）、P3（Verilator+SV 链路）、P4（整机冒烟）未开始；P0 中属于 P3/P4 前提的 PDS Compile Simulation Libraries、Verilator `sv/` 平台、S-1 UVM 探针**本轮未做**（见 `P0_ENV_REPORT.md` 范围声明）。

---

## 1. 环境与执行方式（P1 所需的最小 P0）

- **环境**：`python3` 3.12.3（cocotb 嵌入解释器 3.12.12）、`cocotb.__version__=2.1.0`、`iverilog -V = Icarus Verilog version 12.0 (stable)`、`cocotbext-axi 0.1.28`（`python3 -m pip install --break-system-packages cocotbext-axi==0.1.28`）。详见 `reports/P0_ENV_REPORT.md`。
- **目录约定**：`hw/soc/sim/cocotb/{lib,p0_smoke,p1_sccb_init,p1_dvp_capture,p1_cam_dma,p1_frame_mgr,p1_pseudo_writer,p1_lut_loader,p1_uart_cmd,p1_display,p1_misc}` + `Makefile` + `README.md` + `results_cocotb_p1.txt`。
- **每个 P1 目录**：`run.py`（位置无关入口）+ `test_*.py` + 必要的测试专用 wrapper/SV harness + `README.md`；运行后生成 `run.log`（cocotb/vvp 完整日志 + CHECK 行 + `TEST_RESULT`）。
- **run.py 统一契约**：`cocotb_tools.runner.get_runner("icarus")`；`build_args=["-g2012"]`；`timescale=("1ns","1ps")`；`build_dir` 必须在 WSL 内部（`~/sgm_sim/p1/<dir>/…`），RTL 源复制到 WSL 内或直接读取 `/mnt/e` 源；默认 seed `20261222`，支持 `--seed N`；解析 `results.xml`，全部 testcase 通过才输出唯一一行 `TEST_RESULT P1-0x PASS seed=<seed> cycles=<仿真 ns> wall_s=<x.xx> test=<dir>` 并 `exit 0`，否则 FAIL / `exit 1`。
- **Makefile**：`make p0`（cocotb 冒烟）、`make p1 [SEED=20261222]`（`lib/run_p1.py` 按 P1-01…P1-09 固定顺序跑 9 个 `run.py`，校验 id/退出码/缺目录，聚合 `results_cocotb_p1.txt`）、`make selftest`（lib 纯 Python 自检 11/11）、`make rtlcheck`（lib 参考 vs 真 RTL：tmds 20,016 拍 / dvp 21 条目 / sccb，3/3 PASS）、`make p1-dir DIR=p1_xxx`。
- **公共库**：`cocotb/lib/{axi_vip,sccb_slave,dvp,uart,tmds_ref,jet32,crc32,golden}.py` + `selftest.py`；`make p0`：5/5 PASS 含 256-bit AxiRam/AxiMaster/AxiLiteMaster（cocotbext-axi 原生支持 256-bit/30-bit 地址）。
- 所有 PASS/FAIL 均来自实际运行；`CHECK` 取自 `run.log`，`TEST_RESULT` 取自 `results_cocotb_p1.txt`。

---

## 2. 最终全量回归（`make p1`，seed=20261222，exit 0，1064.8 s）

结果文件：`hw/soc/sim/cocotb/results_cocotb_p1.txt`（头部记录 UTC 时间 2026-12-22T04:56:55Z 起、结束 05:14:40Z）。

| 编号 | 目录 | testcase | CHECK PASS/FAIL | seed | cycles（仿真时长 ns） | wall_s | 日志 |
|---|---|---:|---|---:|---:|---:|---|
| P1-01 | `p1_sccb_init` | 7 | 110 / 0 | 20261222 | 1,000,560 | 7.84 | `p1_sccb_init/run.log` |
| P1-02 | `p1_dvp_capture` | 5 | 69 / 0 | 20261222 | 8,707,295 | 71.21 | `p1_dvp_capture/run.log` |
| P1-03 | `p1_cam_dma` | 6 | 190 / 0 | 20261222 | 7,409,296 | 75.28 | `p1_cam_dma/run.log` |
| P1-04 | `p1_frame_mgr` | 7 | 120 / 0 | 20261222 | 51,180 | 2.90 | `p1_frame_mgr/run.log` |
| P1-05 | `p1_pseudo_writer` | 2 | 27 / 0 | 20261222 | 5,285,736 | 49.84 | `p1_pseudo_writer/run.log` |
| P1-06 | `p1_lut_loader` | 4 | 49 / 0 | 20261222 | 40,804,640 | 266.85 | `p1_lut_loader/run.log` |
| P1-07 | `p1_uart_cmd` | 11 | 245 / 0 | 20261222 | 411,416,280 | 377.66 | `p1_uart_cmd/run.log` |
| P1-08 | `p1_display` | 4 | 80 / 0 | 20261222 | 54,326,058 | 193.96 | `p1_display/run.log` |
| P1-09 | `p1_misc` | 25 | 164 / 0 | 20261222 | 17,436,751 | 17.08 | `p1_misc/run.log` |
| **合计** | | **71** | **1054 / 0** | | | **1064.8** | `results_cocotb_p1.txt` |

- 每目录 `run.log` 末尾有唯一 `TEST_RESULT … PASS`；9 个 `run.py` 均由 `lib/run_p1.py` 真实执行并核对 exit code（exit≠0 却报 PASS → 强制 FAIL；无输出 → 合成 FAIL）。
- 逐条 `CHECK` 名称、seed、仿真时间戳见各 `run.log`；各目录 `README.md` 有 Acceptance↔CHECK 对照表。
- 修复前（v0.12）的证据快照保留在 `reports/p1_pre_fix_v0p12_logs/`（9 个 run.log + 5 个 BUG.md）：当时 9/9 也是 PASS，但其中 P1-03/P1-04/P1-07/P1-08 含对已知缺陷的“特征化断言”（断言 RTL 如实现所示有 bug）；v0.13 修复后这些断言已全部改为规范期望（见 §5）。

---

## 3. 逐项 Acceptance 对照（SIM_PLAN §5）

### P1-01 — SCCB write master + OV5640 init（`p1_sccb_init`，A2）— PASS
- DUT：`soc_sccb_wr`（TICK_DIV=4 快建 + TICK_DIV=100 实测）、`soc_ov5640_init` + `soc_ov5640_table`（`CLK_HZ=1e6`、复位/间隔参数缩短，仅加速延时；**254 项一项不跳**）。
- 覆盖：START/STOP、`0x78`+addr hi/lo+data、每字节第 9 个 SCL 高采样 ACK（NACK 整包/单字节/粘滞）、开漏方向、TICK_DIV=100 时 SCL 周期精确 4000 ns（250.0 kHz，36 bit-clock 事务）；busy 时 start 忽略、done 单拍脉冲；254 项逐项（地址/数据/顺序）对照从 `soc_ov5640_table.sv` 解析的 golden（254 次 START/STOP、末项 0x3821/0x00、`0x3008=0x82` 后长 gap 多 4 clk）；NACK 永久失败（3 次尝试后 `error=1` 粘滞）、NACK 后重试恢复（entry10 第 3 次成功、entry200 单独重试，共 257 次尝试）、看门狗超时（VPI 预装内部 `tmr` 接近 `TMR_LAST` 加速，非逐周期 536M clk 展开）、`done/error/cam_rst_n`、复位延时计数。
- LIMITATION：看门狗靠 VPI 预装内部计数；init 用加速参数（`CLK_HZ=1e6` 等），真实 250 kHz 在独立默认 TICK_DIV=100 展开验证。

### P1-02 — DVP capture + async FIFO（`p1_dvp_capture`，A2）— PASS
- DUT：`soc_dvp_capture` + `soc_async_fifo`（WIDTH=264、ADDR_BITS=5，同 soc_top）；pclk 14 ns、aclk 8 ns；vref 上升沿帧边界、href、RGB565 双字节首字节高、16 px/beat pixel0 在 [15:0]。
- **整帧**：**默认参数**（`WARMUP_FRAMES=10`）单独展开：10 个预热帧零条目 → 一次完整 640×480 随机帧（614,400 B）→ 19,203 条目 = SOF(seq=10)+19,200 beat+EOF(307200/480/19200/0)+SOF(seq=11)，全部 beat 与 Python golden **bit-exact**。
- 异常（`WARMUP_FRAMES=1` 小帧建，同 RTL FSM/计数/打包）：短行(30 px)/长行(40 px)/缺行/零像素/早 vref（截断后下一帧干净）/FIFO 满溢出（停 pop→`wfull`→丢 beat→`ovf`→EOF flags=0x02），逐项核对 SOF/EOF 的 pix/lines/beats/flags 实际计数。
- 发现（文档）：EOF error flags 的 overflow 位实际是 **bit1（data[53]）=0x02**，不是 RTL 注释写的 bit0；已修正 `soc_dvp_capture.sv` 注释（行为不变）；`soc_cam_dma`/旧 TB 均按 flags 整字节判 0，系统一致。
- LIMITATION：DVP 自身无行错位错误位，短/长/缺行只体现在计数（由 DMA 校验拒绝）；preload 之外无。

### P1-03 — Camera raw DMA（`p1_cam_dma`，A2）— PASS（含 FIX-03）
- DUT：`soc_cam_dma` 以 `soc_top` camera-2 参数（`CAM_BASE=0x40_0000, AXI_ID=0x62`）；条目流为与 P1-02 同格式的 264-bit 合成流；本地 AXI4 256-bit 写从机（AW/W/B 握手、背压、WLAST/WSTRB/BRESP 注入、逐 burst 记录）。
- 正常：seq 0..3 → 槽 0..3；每帧 1 次 alloc 请求+grant；`AWLEN=7/AWSIZE=5/INCR/AWID=0x62/WSTRB=all`；地址=槽基址+j×256；2400 AW / 19200 W / 2400 B；**19200 字逐 beat bit-exact**；槽状态 READY、`ev_good/frame_seq/slot` 正确。
- 坏帧：pix/lines/beats 不符、overflow flag → `ev_bad`、`ev_good=0`、frame_seq/slot 不变、槽 FREE；**数据 beat 在 EOF 前已写入该槽（流式架构），只是不发布**（见 FINDING-DMA-1/计划文字已修正）。alloc 被拒（无 FREE 槽）→ 零 burst、整帧丢弃、`ev_starve`；100 beat 后 EOF 在 burst 中 → 13 burst/104 W beat 后补 4 个零 beat、`ev_bad`、恢复；BRESP SLVERR → `err=1` 粘滞、该帧 `ev_bad`、后续好帧仍发布；AW/W 背压下 payload 稳定。
- **FIX-03 回归**：帧中收到新 SOF（旧帧 EOF 丢失，FIFO 溢出可达）→ 以**旧** seq/slot 发 `ev_bad`（释放旧槽），随后新帧重新走 `alloc_req/alloc_ok`（`D_SOF2ALLOC`→`D_ALLOC`）；`test_sof_restart_mid_frame_alloc_handshake`：请求 `(6,2)granted → (7,3)granted`，`t_req(6/2) < t_ev_bad(6/2) < t_req(7/3)`，旧槽 2 FREE、槽 3 READY、无泄漏、帧 7 数据 bit-exact；`test_sof_restart_alloc_denied_and_drop_resync`：新帧 alloc 被拒→`ev_starve/D_DROP` 零 burst、槽 3 内容未动；`D_DROP` 期间遇新 SOF 重同步到新帧并发布。
- LIMITATION：只展开 camera-2 参数；本地 AXI 从机（非 cocotbext-axi，为 BRESP 注入/反压/记录）；槽所有权是本地 frame_mgr 模型；`D_EOFW` 之后丢失 EOF 的极端情形未扩展（见 §7）。

### P1-04 — Frame manager（`p1_frame_mgr`，A3）— PASS（含 FIX-01）
- DUT `soc_frame_mgr`；`model.py` 规格参考模型逐周期比对 DUT 全部输出 + 内部 `st1/st2/sq1/sq2/ts1/ts2/ref1/ref2/pst/pref/latest*/pend*/cand*/proc*/pair_pseudo_slot_r/…`（DUT↔模型 0 差异）。
- 覆盖：复位/alloc_ok（FREE/OLD/非 latest READY ref=0）/4 槽状态机/`ev_bad`/无 FREE `ev_raw_starve`；dt 窗口（`threshold` 修改即时生效、`dt==threshold` 拒绝、32-bit 回绕、L/R 谁较新两方向、`THRESH=0` 永不配对、`last_dt`）；候选形成/替换 `drop_busy`/旧候选引用释放/`drop_superseded`；display acquire→hold/refcnt/新 READY 下一帧才生效；`pair_done` gating 与 pseudo 提交；pseudo 三缓冲 pfree 轮转/三槽耗尽只成 candidate；ABORT（清 candidate/pending/处理中槽引用/`cur_pslot` FILL→FREE/同拍 commit 阻止配对/优先于 acq）；`pair_pseudo_slot` 为寄存器（旧 bug 回归）；6000 周期协议感知随机回归 + 覆盖率（固定 seed）。
- **FIX-01 回归**（原高优先级缺陷）：移除“断言 buggy 行为”的旧用例，改为 `test_rerelease_refcnt_fixed`（规格期望：首次 acquire refs=1；无新帧再 acquire ×10 仍=1；L 新帧→旧槽 OLD ref=1→acquire 后旧槽 FREE ref=0、hold=1、ref1[1]=2、`alloc_ok(slot0)=1`；R 新帧配对后旧 R 槽 FREE；pair_done 后 pseudo 槽 READY/latest→旧 pseudo 槽 FREE、`pref[1]=1`；再 ×10 三路=1）+ `test_rerelease_acquire_stress`（18 轮交替：无新帧/仅 L/仅 R/双相机/先配对再取/连取 3 次；每轮 `refcnt==holders` 不变量+hold==latest；结束无泄漏；`acq_same_l/r/p=21/21/29`）。旧 `tb_frame_mgr.sv` 复跑 PASS（`TB_FRAME_MGR_PASS (paired=4 rej=1 dropbusy=1 sup=1 starve=1 start=2)`）。
- LIMITATION：参考模型为规格语义镜像，不能替代形式化；定向+固定 seed 随机各 6000 周期，非全状态空间穷举；`threshold==0` 丢较旧 pending（原注释写“较新”，已改注释为 older，行为不变）。

### P1-05 — Pseudo-colour writer（`p1_pseudo_writer`，A3）— PASS
- DUT `soc_pseudo_writer`；AXI 256-bit 读内存（2880 mask beat：L/R × 480 行 × 3 burst）放奇偶行不同/随机的 CORR_L/R mask 位图；结果流 307,200 个 64-bit 词（`d=(x+y)%32` 随机化、`valid_filled` 随机/结构化、`disp_final=d*16`）。
- **整帧 307,200 像素 bit-exact** 对照 Python golden（`valid=filled && Lmask && x≥d && Rmask(x−d)`、`d=min(31,(disp+8)>>4)`、JET32 RGB565）：`frame_pixel_exact bad_words=0 written=19200 extra=0`；`valid=65048 / zero=242152` 混合；2400 AW（AWLEN=7/AWSIZE=5/INCR/AWID=0x41，地址步进 256B，WSTRB 全 1、WLAST 每 8 拍、无 4KB 跨界）/ 19200 W beat；32 个 `d` 值全命中（饱和 3053 次）；`x−d∈[609..639]` 的 `mr_win` 高位回归 31/31 索引命中；4 类错误注入（RRESP SLVERR、RLAST=0、BRESP SLVERR、行中 RRESP DECERR）→ `err=1,busy=0,done=0` 且按 RTL 停止；与 `cocotb/lib/jet32.py` 交叉校核。
- LIMITATION：未做 `r_valid`/ARREADY/AWREADY/WREADY 随机反压压力（r_valid 恒 1、从机 ready 无停顿；仅错误注入路径覆盖状态跳转）。

### P1-06 — LUT loader（`p1_lut_loader`，A3）— PASS
- DUT `soc_lut_loader` + `soc_lut_preload_src`；cocotb 直接驱动 `fl_addr/fl_valid/fl_data` 镜像（好数据随机 LUT + 重算 CRC32 头），另一套 `preload_tb_top.sv` 走真实 `soc_lut_preload_src` 预装恒等镜像。
- 好镜像：`lut_valid=1, lut_err_hdr=0, lut_err_crc=0, done=1`；内存 `LUT_L=0x90_0000`/`LUT_R=0xA0_0000` 两整块 **逐字节相等**（`word_mismatches=0, stray_writes=0`）；2400 burst / 38400 W beat / **AWLEN=15** / AWSIZE=5 / INCR / AWID=0x71 / 地址连续 / 4KB 干净 / flash 地址序列 1,228,864 字节 0 错。
- 坏头 13 种（magic/version/header_size/width/height/format/rsv0/offset_l/size_l/offset_r/size_r/reserved/header_crc32）各自 → `lut_err_hdr=1, done=1, lut_valid=0`、0 写、只读 64 B 头、复位清 sticky；坏 LUT_L/坏 LUT_R 数据、期望 CRC_L 错 → `lut_err_crc=1, lut_valid=0` 且停在正确位置；BRESP SLVERR → 21 burst 后 `lut_err_crc=1`。
- preload 路径：头 golden 匹配、`lut_valid=1`、38400 字全 0（恒等）、2400 burst/地址/格式全对。CRC32 golden 与 `cocotb/lib/crc32.py` 交叉校核。
- LIMITATION：未单独覆盖 `fl_valid` 间歇断流背压、`done` 后再次 `start` 被忽略；真实 QSPI 源 RTL 未实现（plan 已声明）。全程约 4.5–5.5 分钟（<10min）。

### P1-07 — UART / 命令壳 / STATS / ms_tick（`p1_uart_cmd`，A5u）— PASS（含 FIX-02）
- DUT：`soc_cmd_shell #(100MHz,115200)` + `soc_stats`（`clrstat=clrstat_pulse`、`ev_abort=abort_pulse`，同 soc_top）+ `soc_ms_tick #(125MHz)` + `soc_uart_rx/tx/line_rx`；cocotb 自写 pin 级 115200 8N1 UART agent。
- 覆盖：帧格式/位时序（`DIV=868`，起点→done 86,800 ns = 868×10；LSB first、无校验、停止位；坏停止位/错波特 → framing_error 且不产生 valid，随后恢复）；`PING→OK PONG\r\n`、`VERSION?→OK VERSION 2.0`、`HELP`（97 字符全表）、`STATUS?`（字段顺序、run/init/…/candidate/err=8 位大写 hex，3 组 bit 图案 + 事件后 sticky err）、`STATS?`（16 字段完整逐字符）、`CLRSTAT`（清 14 个计数 + 粘滞 err，不改 `window_ms`/run；`last_dt_ms` 保留——实时输入快照）、`THRESH?`/`THRESH=n`/`THRESH=0`/`1000`、`START/STOP/ABORT`（幂等、单拍脉冲、run 位、aborts 计数、不改配置）、`MON=0/1` 与 `$STAT`、未知命令 `ERR CMD`、参数错 `ERR ARG`、超长行 `ERR LINE`（63 数据字节+EOL 合法；64 数据字节溢出）、`\n`/`\r\n`/`\r`、大小写、空行、连发；事件注入（rxL/rxR/paired/rej/drop_busy/drop_superseded/rect_done/sgm_started/sgm_done/cam_ovfL/R/raw_starve/bus_err/abort → 计数与 sticky err 精确）；`soc_ms_tick` 125 MHz 真实参数 1ms=1,000,000 ns 周期、tick 单拍、`timestamp_ms` 递增/回绕/32-bit。
- **FIX-02 回归**（原中优先级缺陷）：`THRESH=65536..65539` 不再回绕接受；`65536/65539/65540/999999999/1001000000000000/55 位数字串` → `ERR RANGE` 且 `window_ms` 保持 1000；`1001/65535` → ERR RANGE；非数字/负/空/尾随杂字/空格 → ERR ARG；`0..1000`（含前导零）→ `OK THRESH n`。
- 实际行为记录（非本次修改，详见 `p1_uart_cmd/BUG.md`）：`MON=`（4 字符）→ `ERR CMD`（`MON=x` → ERR ARG）；行结束符也接受单独 `\r`；`CLRSTAT` 不清 `last_dt_ms`；`ABORT` 每次执行都计 aborts（含空闲）；RX 无 overrun 位（ERR_UART_OVF 可选位未实现）；`DIV=CLK_HZ/1000` 非 1000 整数倍时截断。
- LIMITATION：真实 100 MHz 下的 1000 ms `$STAT` 周期=100M cycles（iverilog 约 13–15 min）未直接跑；用同 RTL 文件、同 100 MHz 时钟、`CLK_HZ=2_000_000/BAUD=2_305`（`DIV=868` 与真实实例相同、`MON_DIV=2_000_000` clocks = 20 ms 仿真）的加速实例验证首行周期±400 ns、相邻行严格 2,000,000 clocks、MON=0/1 门控与整行原子（主实例仍 100 MHz/115200 验证全部其他命令与 MON=0/1 回复）。全量约 5.3–6.6 min。

### P1-08 — HDMI timing / display_out / fetch / linebuf / TMDS（`p1_display`，A4）— PASS（含 FIX-04）
- DUT（测试专用 wrapper `tb_top.sv` 仅连线）：`soc_display_out` + `soc_display_fetch` + `soc_display_linebuf` + `soc_hdmi_timing` + `rgb2tmds.v`/`tmds_encoder.v`/`outputserdes.v`；OSERDES/OUTBUFDS 用 `cam_tb/stub_serdes.v` 桩（计划允许）。
- 时序：整帧 2,475,000 拍逐拍断言 hcnt/vcnt 序列/范围、htotal=2200（1125 次 h 回绕）、vtotal=1125（1 次 v 回绕）、HSYNC 低 0..43、VSYNC 高 vcnt 0..4、DE hcnt 192..2111 & vcnt 41..1120、`dbg_x/y/de/hs/vs` 与计数一致、frame_start/line_start、`frame_tog` 在帧起始后一拍翻转、`disp_en` 在 vcnt==68 锁存；全程无 X。
- 区域/像素（整帧 2,475,000 拍）：左(160,32)/右(1120,32)/伪彩(160,562) 各 480×640=307,200 像素全对（行相关 RAW 图案 + seed 随机 PSEUDO 调色板），三区域外 1,152,000 active 像素全黑；`hold_valid=(0,1,0)` 整帧：左/伪彩各 307,200 黑、右全对且左/伪不对 AXI 发读；RGB565→RGB888 零扩展逐拍、1 拍 RAM 读延迟、bank=`~ypos[0]`、ok 握手、`rsel/ra/word` 读时序；`test_stall_ready`：对 RAW_L row7 burst0(0x2300) AR 阶段反压 2200 cycles → vcnt=80 的 L/R 各 640 像素整行黑、恢复后 83..140 全对、所有 raw 行严格整行黑或整行正确无撕裂、期间 ARVALID/ARADDR 稳定。
- TMDS：对 `tmds_encoder` 10-bit 输出逐拍逐 lane 与参考对照（含 3 拍流水、5-bit signed disparity 累计、控制 token、lane0 带 c0=hs/c1=vs、lane1/2 c0=c1=0）：全帧 **checked=7,424,976 符号（=(2,475,000−8)×3）0 错**，4 种控制 token 均出现；日志统计 data=6,220,800 / ctrl=1,204,191（合计 7,424,991，含 n=3..7 的 15 个 warm-up 采样，计数但不参与比较；审计 L-3）；另与 `cocotb/lib/tmds_ref.py` 交叉核对 10,240 cases + 4096-symbol disparity 流 PASS。
- 帧跟随：`test_slots_frames` 2 帧：frame0 全帧 slot0 golden；在 vcnt=100 后改 `hold_*` 输入 → frame0 的 bases/en 在 vcnt=101/800/1124 均不变（无撕裂、伪彩仍 slot0）；`frame_tog` 每帧起始翻转一次；frame1 vcnt=68 锁存新 bases/en=(1,1,0)，前 79 行 RAW 用新 base 取数全对、无 PSEUDO 读。
- **FIX-04 回归**（原 4KB 协议违规）：读事务由 3×512B（ARLEN=15）改为 **5×256B（ARLEN=7，地址 base+row×1280+idx×256）**；全帧 **7200 AR / 57,600 beats / 7200 RLAST**，`axi_bursts_arlen7_addr_4kb_clean errors=[] proto=[]`，**`axi_no_4kb_boundary_crossing_0_of_7200 PASS`（修复前 270/4320）**；像素/TMDS 结果与修复前逐位一致；旧 `tb_display.sv` 复跑 `TB_DISPLAY_PASS`（计数 L=307200 R=307200 pseudo=5120 black=474881 errors=0）。
- LIMITATION：OSERDES 桩 → 串行引脚恒 0，10:1 串行化/bit 顺序/742.5 MHz SERCLK/`tmds_clk_p/n` 未验证（只到编码器 10-bit 输出）；AXI 从机为测试本地事件驱动模型（单 ID、无随机反压/乱序）；hold 输入由 TB 直接驱动（acquire 由 P1-04 覆盖）；`test_slots_frames` frame1 只跑到 vcnt=150（frame1 的伪彩区由 frame0 `test_disabled` 整帧覆盖）；时钟周期取整 ps。

### P1-09 — CDC 基础件与 ms_tick（`p1_misc`，A5m）— PASS
- `soc_async_fifo`（WIDTH/ADDR_BITS = 16/10 深度 1024、8/3 深度 8、32/5 深度 32；写 8 ns=125 MHz、读 14 ns≈71.43 MHz）：每组随机 **10,000 写 / 10,000 读顺序 scoreboard 逐项相等**（合计 30,000 项）；满/空背压（第 DEPTH 次写后 `wfull=1`、满时哨兵写被拒、空时 `rpop` 不前进且数据保持、常置 `rpop` 不丢/不重）；异步复位（非时钟沿断言，1 ps 内标志/指针清零；释放后新数据顺序正确、无旧数据）。
- `soc_event_sync`（N=1 / N=8）：背靠背 128 事件/路最小合法间隔 32 ns（≥2×14 ns），随机间隔 400 事件/路（N=8 共 3200），逐路计数精确、脉宽单项 1 拍、lane 间无串扰；复位后恢复、无伪脉冲。
- `soc_reset_sync`（100 MHz）：复位期间输出恒 0；释放后第 1 个 posedge `sync=01`、第 2 个 posedge `rst_n=1`；高电平中异步断言 1ps 内 `rst_n=0`；24 轮随机相位释放 + 全程监视：25 次落/升跳变时刻全部符合（上升沿均在 clk 上升沿、无毛刺）。
- `soc_ms_tick`：125 MHz 真实参数（8 ns，1 ms=125,000 周期）跑满 2 ticks + 复位重启，首 tick 精确、间隔 1,000,000 ns、脉宽 1 拍、`timestamp_ms` 1→2；1 MHz（1000 ns，1 ms=1000 周期）同样；32-bit 回绕用白盒 deposit 加速验证；异步复位清 0 后重新整周期。
- LIMITATION：RTL 无 almost_full/almost_empty，阈值按 RTL 实际（满/空）；`wfull/rempty` 为寄存+2 级同步标志，释放沿只做有界等待；`event_sync` 需源/目的复位同生效（按 RTL 约定）；`reset_sync` 固定 2 级；`ms_tick` 只验 125 MHz/1 MHz（要求 `CLK_HZ` 为 1000 整数倍且 `DIV≤2^20`，未测非法配置）。

---

## 4. 覆盖方法与质量措施

- **独立 golden**：各测试的期望值由 Python 参考函数/从规格+SOC_SPEC 常量生成（如 P1-05 的 JET32/valid 规则独立循环、P1-04 的 spec 模型、P1-08 的 TMDS 参考编码器、P1-06 的 CRC32 用标准多项式重算），不是把 RTL 输出回灌。
- **协议检查**：AXI4（AW/W/B/AR/R 握手、LEN/SIZE/INCR/ID/WSTRB/WLAST/RLAST/4KB、背压下 payload 稳定）、SCCB 开漏/ACK、DVP 行/帧/字节序、UART 帧格式、TMDS 10-bit 符号+disparity。
- **负向/异常**：SCCB NACK/重试/看门狗；DVP 短/长/缺行/早 vref/FIFO 溢出；DMA 坏帧/alloc 拒绝/BRESP 错/帧中 SOF/EOF 在 burst 中；pseudo 4 类 AXI 错误；LUT 13 种坏头+坏 CRC+BRESP；UART 错误波特/帧错/未知命令/参数错/超长行/THRESH 边界；display 反压/禁用区/不完整窗口；CDC 满空/复位/竞争。
- **失败传播**：testcase 断言失败 → cocotb `results.xml` failure → `run.py` 判 FAIL → `exit 1` → `lib/run_p1.py` 核对（PASS 但 exit≠0 → 强制 FAIL；无 TEST_RESULT → 合成 FAIL）；`make p1` exit 0 仅当 9/9 PASS。
- **修复回归**：4 个 RTL 修复后，受影响测试按规范期望重跑 PASS；**旧 9 个 iverilog TB 在 v0.13 RTL 上全量复跑 9/9 PASS**（`cam_tb/run_all.sh`，exit 0，日志 `reports/p1_legacy_iverilog_v0p13.log`；另有 `p1_cam_dma/legacy_tb_cam_dma.log`、`p1_display/old_tb_display.log`）。
- **独立审计**：A9 按 SIM_PLAN §5/§4 逐项复核测试/日志并独立重跑抽样；见 `reports/VERIFICATION_AUDIT.md`。

---

## 5. P1 发现的 RTL 缺陷与修复（v0.12 → v0.13）

> 处理流程：发现 → 测试侧写 `BUG.md` + 证据（不擅自改 RTL）→ A0（Lead）确认真实性 → 授权对应 owner 修 RTL 并同步测试为规范期望 → 回归。原始证据保留在各 `BUG.md` 与 `reports/p1_pre_fix_v0p12_logs/`。

| 编号 | 严重度 | 文件 | 现象 / 根因 | 修复 | 回归 |
|---|---|---|---|---|---|
| **FIX-01** | 高（正常路径功能） | `hw/soc/rtl/soc_frame_mgr.sv` | 显示每帧 `disp_acq` 重新 acquire 同一 latest 槽（`dhold==latest`，60 Hz 显示 vs 30 fps 相机常见）时，释放 `ref<=ref-1` 与 acquire `ref<=ref+1` 两条 NBA 同拍读旧值，后写覆盖 → ref=old+1；实测第 2 次 acquire 后 `ref1[0]=2`（应 1），之后旧槽卡 OLD ref=1、`alloc_ok=0` → 逐帧泄漏 4 槽后 `raw_starve`；pseudo `pref` 同理 | acquire 分支：同槽重取时跳过 dec 与 inc（净 0）；不同槽仍 −1/+1；L/R/pseudo 三路 | P1-04 120 CHECK PASS（含 `test_rerelease_refcnt_fixed`、`test_rerelease_acquire_stress`）；旧 tb_frame_mgr PASS |
| **FIX-02** | 中（输入边界） | `hw/soc/tools/gen_cmd_shell.py` → `hw/soc/rtl/soc_cmd_shell.sv` | `P_PARSE` 16-bit `parse_val`，守卫 `>6553` 在乘加前；`THRESH=65536..65539` 乘加回绕为 0..3，被接受为 `OK THRESH 0..3` 并改 `window_ms`；65540+ 得 `ERR ARG` 而非 `ERR RANGE` | 数字字符一律合法；`parse_val<=1000` 才乘加（最大 10009 不溢出），`>1000` 后冻结 → `P_APPLY` 判 `ERR RANGE`、`window_ms` 不变；仅非数字 `ERR ARG`（生成器先验证可逐字节重现旧文件；重生成仅该块 diff） | P1-07 245 CHECK PASS（`thresh_65536/65539/65540/999999999/55 位…_err_range`、`…keeps_window_ms_1000`、非数字 `ERR ARG`） |
| **FIX-03** | 中（异常流可达） | `hw/soc/rtl/soc_cam_dma.sv` | 帧中收到新 SOF（如 DVP FIFO 溢出丢旧帧 EOF）时 `D_MARK` 直接跳 `D_AW`：新帧跳过 `alloc_req/alloc_ok`；且同拍更新 `seq_q/slot_q`，`ev_bad` 携带**新** seq/slot → frame_mgr 释放错槽，旧 FILL 槽泄漏、未分配槽被写并 READY（实测只 1 次 alloc 请求/2 帧、槽 2 泄漏、槽 3 READY） | `D_MARK` 遇新 SOF：仅 `ev_bad<=1; st<=D_SOF2ALLOC`（seq/slot 保持旧）；新增 `D_SOF2ALLOC` 装入新 SOF 的 seq/slot、清计数后→`D_ALLOC`（被拒→`D_DROP`→`ev_starve`）；`D_DROP` 遇新 SOF 亦重同步。`soc_dvp_capture.sv` overflow 注释改 bit1(data[53])（仅注释） | P1-03 190 CHECK PASS（旧 (6,2)→新 (7,3) 两次 alloc、`ev_bad` 带旧 6/2、槽 2 FREE/槽 3 READY、拒绝→drop、D_DROP 重同步）；旧 tb_cam_dma PASS |
| **FIX-04** | 中（AXI4 协议） | `hw/soc/rtl/soc_display_fetch.sv` | 每行 3×512B INCR（ARLEN=15）在 `row%16∈{3,9,15}` 跨 4KB 边界；全帧 270/4320 突发跨 4KB（如 0x0F00、0x400F00、0x2F00），违反 AMBA AXI4 “burst must not cross 4KB”；P3/P4 若互连/DDR3 严格处理会丢行 | 每行改 5×256B INCR：`ARLEN=7`、起始 `base+row*1280+idx*256`（256B 对齐，永不跨 4KB）；`burst_idx[2:0]` 0..4、`beat_in_burst[2:0]` 0..7、`beat_no=burst*8+beat`(0..39)；数据顺序/linebuf 地址/ready_tog 不变 | P1-08 80 CHECK PASS：**0/7200 跨界**（修前 270/4320）、7200 AR/57600 beats/7200 RLAST、像素/TMDS 与修前逐位一致；旧 tb_display PASS |

**文档/设计观察（未改行为，如实记录）**：
1. **FINDING-DMA-1**：`soc_cam_dma` 对 EOF 坏帧是“数据 beat 已写槽、不发布”（`ev_bad`、`ev_good=0`、frame_seq/slot 不变、槽由 frame_mgr 释放），不是“零写入”；零 burst 只发生在 alloc 被拒（`D_DROP`）。属流式架构设计，旧 TB 也如此；计划文字已更正（§5 P1-03 行）。
2. **FINDING-DVP-1**：overflow flag 实际 bit1（data[53]）=0x02，原 RTL 注释写 bit0；已改注释，行为/消费者一致。
3. **BUG-02（frame_mgr）**：`threshold_ms==0` 注释说“丢较新 pending”，实现与普通越窗一致“丢较旧”；注释已改为 older；验收“THRESH=0 永不配对”满足；测试名同步为 `thresh0_drops_older_keeps_newer`。
4. `p1_uart_cmd/BUG.md` 其余“RTL 行为 vs 文档”记录（`MON=` 4 字符→ERR CMD、`\r` 可单独终止、63/64 字节行界、RX framing error 被忽略、CLRSTAT 不清 `last_dt_ms`、ABORT 每次都计数、`DIV=CLK_HZ/1000` 截断、868 cycles 位时序）均为实际行为记录，规范未明确或按 RTL 取 golden，未改 RTL。

### 5.5 修复后整机综合/布局布线（PDS 2025.2）

<!-- PNR_V0P13_BEGIN -->
RTL 修复后（v0.13）重新走完 PDS 2025.2 全流程（`pds_shell.exe -project soc_top.pds -run pnr`，工作目录 `hw/soc/build/soc_top`）：**exit 0，compile→gen_bitstream 21 分 30 秒**（日志 `pds2025_pnr_v0p13.log`，6.0 MB；`Process "Generate Bitstream" done.`，`pds_exit=0`）。

| 项 | v0.13 结果 | 与 v0.12 对比 |
|---|---|---|
| 综合 | LUT **40,720 / 159,800（25.48%）**、FF **43,269 / 319,600（13.54%）**、DRM 111.5 / 415、APM 8.00 / 740 | v0.12：40,716 / 43,270（基本持平） |
| PnR 后资源 | CLMA 10,825（36%）、FF 33,162+10,214=**43,376**、LUT 35,747+11,496=**47,243（30%）**、IO 117/400、DRM(grid) 112/415、GPLL 4/10、APM(grid) 4/370 | v0.12：CLMA 10,747 / FF 43,377 / LUT 47,236（+7 LUT、−1 FF、+78 CLMA） |
| Setup（slow） | 全过：`ddrphy_sysclk` 134.4086 MHz（**WNS +0.560**）、`soc_aclk100` 124.7972（**+1.987**）、`soc_sgm_clk` 68.0596（+1.307）、`soc_pix_clk148m5` 163.8538（+0.631）、`soc_tmds_clk742m5` 1012.5694（+0.359）、`rst_clk` 292.1414（+4.577）、`cam1_pclk` 79.2330（+1.379）、`cam2_pclk` 78.2963（+1.228） | v0.12：ddr +0.613、aclk100 +1.077、sgm +1.470、pix +0.678、tmds +0.359、cam1 +0.882、cam2 +4.075 |
| Hold / Recovery / Removal / MPW | 全过（slow Hold 最小 +0.048 ns；fast Hold 最小 +0.041 ns） | 同 |
| 唯一违例 | **Skew：`soc_pix_clk148m5 → soc_tmds_clk742m5` WNS slow −0.274 ns（TNS −2.192，8 endpoints）/ fast −0.198 ns（TNS −1.584，8 endpoints）= GTP_OSERDES OCLKDIV/SERCLK skew**，与 v0.12 相同 → `Design Summary : Some Constraints Violated.` | 同（OSERDES skew 残留） |
| 比特流 | `soc_top_v0p13.sbit` 9,188,552 B，SHA-256 **`1b74b9b3ce0be75da41b278a02ae26c9643f71e2b1f3540adb425d3120683602`** | v0.12：`soc_top_v0p12.sbit` `cbfe863b…cc8dc` |

报告/产物：`report_timing_v0p13.rtr`（= `prj_tasks/pnr_1/report_timing/soc_top.rtr` 的副本）、`pds2025_pnr_v0p13.log`、`soc_top_v0p13.sbit`（= `prj_tasks/pnr_1/generate_bitstream/soc_top.sbit` 的副本，均放在 `hw/soc/build/soc_top/`）。工程 `soc_top.pds` 已由本次运行刷新（源路径相对引用 `../../rtl/…`，即当前 v0.13 RTL）。结论：4 个 P1 修复未破坏时序收敛（Setup 全过；仅原有 OSERDES skew 检查残留，`Some Constraints Violated`），资源变化可忽略。
<!-- PNR_V0P13_END -->

---

## 6. 加速手段与 LIMITATION 汇总（如实声明）

| 项 | 加速/替代 | 影响与补偿 |
|---|---|---|
| P1-01 | SCCB 快建 `TICK_DIV=4`；ov5640_init `CLK_HZ=1e6`、复位/间隔参数缩短；看门狗 VPI 预装内部 `tmr` | 只改延时参数/预装计数；254 项全写全查；250 kHz 由默认 `TICK_DIV=100` 单独实测 |
| P1-02 | 异常用例用 `WARMUP_FRAMES=1` + 小帧；正常整帧用默认 WARMUP=10、640×480 跑一次 | 同一 RTL FSM/计数/打包；完整帧 19,200 beat bit-exact |
| P1-03 | camera-2 参数；合成条目流；本地 AXI 写从机；本地 frame_mgr 模型；确定性（非随机）AW/W 背压周期 | 全帧 19200 字核对；BRESP 错误注入；未覆盖 camera-1 参数（同一 RTL） |
| P1-04 | 参考模型为规格镜像；定向 + 6000 周期随机（固定 seed） | 非形式化验证；`--seed 1` 与默认 seed 均 PASS |
| P1-05 | 整帧 307200 像素真实跑完（约 50–75 s） | 未加压随机反压；仅错误注入路径 |
| P1-06 | 全尺寸双 LUT（2×614400 B，2400 burst）真实跑完（约 4.5–6.8 min） | 未单独覆盖 fl_valid 断流/重复 start |
| P1-07 | `$STAT` 1000 ms 周期用同 RTL 的加速实例（`CLK_HZ=2 MHz`, `MON_DIV=2M clocks=20 ms`, `DIV=868` 同真实）；主实例 100 MHz/115200 覆盖其余全部 | 真实 100 MHz 的 1 s 周期未直接仿真；逻辑与门控同 RTL |
| P1-08 | OSERDES/OUTBUFDS 用 `cam_tb/stub_serdes.v` 桩；本地 AXI 读从机；4 个测试并行（`--jobs 4`） | TMDS 只验到 `tmds_encoder` 10-bit 输出（全帧 7,424,976 符号 0 错）；串行/742.5 MHz 未验 |
| P1-09 | ms_tick 只验 125 MHz/1 MHz 两个 CLK_HZ；32-bit 回绕白盒 deposit | 非法参数配置未测 |
| 公共库 | 各 P1 TB 多为本地模型（与 lib 并行开工）；p1_pseudo_writer 用 `lib/jet32.py`、p1_lut_loader 用 `lib/crc32.py`、p1_display 用 `lib/tmds_ref.py` 交叉校核 | `lib` 自身 selftest 11/11、p0_smoke 5/5、rtlcheck 3/3；**不声称全部 P1 TB 直接依赖 lib** |

---

## 7. 遗留 / 未决

1. `soc_cam_dma` 的 `D_EOFW`（19200 beat 写完后等 EOF）：若此时先来的是新 SOF（旧 EOF 丢失）仍被当 stray 丢弃直到下一个 EOF；本轮只修了 `D_MARK`/`D_DROP` 路径，`D_EOFW` 未改（未覆盖的少见异常流，建议后续统一 resync 策略）。
2. 坏帧数据已写入槽但未发布（FINDING-DMA-1，设计如此）；如需真正“零写”需改变流式架构，未做。
3. `p1_uart_cmd/BUG.md` 中其余 RTL 行为 vs 文档的记录（见 §5 观察 4）仍是文档级待统一项，不影响 P1 验收。
4. P1-08 未覆盖 OSERDES 串行化/742.5 MHz 相位（桩）；P1-03 未另跑 camera-1 参数；P1-05 未做随机反压——均为 LIMITATION 而非失败。
5. **P2（DDR3 IP，cocotb）、P3（Verilator+SV 链路）、P4（整机冒烟）未开始**；P0 遗留的 PDS Compile Simulation Libraries / `pds_simlib/`、`sv/lib`/Verilator 平台、UVM/SV 探针 S-1 未做（`P0_ENV_REPORT.md` 已声明）。`SIM_PLAN.md` §3.4–§3.6 仍为后续工作。
6. **A9 审计低级别观察（不影响 G1，详见 `VERIFICATION_AUDIT.md` §6）**：L-1 5 个 `run.py` 的 `parse_results` 未把 `<skipped>` 计入失败（当前全部 `SKIP=0`）；L-2 `p1_frame_mgr` 的 `CHECK random_model_equiv_6000_cycles` 用字面 `True` 打印，真实断言由每周期 `Bench.compare()` 的 `AssertionError` 完成；L-3 `p1_display` README 的 TMDS 统计口径已澄清（本报告 §3 已按 `checked=7,424,976` 表述）；L-4 `p1_dvp_capture` BUG/README 的“未修”措辞已更新为 FIXED（comment only）；L-5 `p1_lut_loader` 一条代码注释与实际用例不符（README 已如实说明未单独断言 done 后再 start，无假通过）。

---

## 8. 复现命令 & 文件清单

```bash
# WSL Ubuntu（任意目录可用绝对路径）
SIM="/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim"
cd "$SIM/cocotb"
make p0        # cocotb 环境冒烟（5/5 PASS）
make selftest  # cocotb/lib 纯 Python 自检（11/11 PASS）
make rtlcheck  # lib 参考 vs 真 RTL（3/3 PASS）
make p1        # P1-01…P1-09 全量回归 → results_cocotb_p1.txt（本报告，seed=20261222，~18 分钟，exit 0）
make p1 SEED=1 # 其它 seed 复现
python3 p1_frame_mgr/run.py --seed 20261222   # 单个目录
```

**主要产物**（相对 `hw/soc/sim/`）：
- `cocotb/results_cocotb_p1.txt`（最终 9/9 PASS，gate_p1: PASS）
- `cocotb/p1_sccb_init/` … `cocotb/p1_misc/`（9 个目录：`run.py`、`test_*.py`、wrapper/harness、`README.md`、`run.log`、`BUG.md` 若有）
- `cocotb/lib/`（`axi_vip/sccb_slave/dvp/uart/tmds_ref/jet32/crc32/golden` + `selftest` + `rtl_checks/`）、`cocotb/p0_smoke/`、`cocotb/Makefile`、`cocotb/README.md`
- `reports/P0_ENV_REPORT.md`（cocotb 环境部分）、`reports/P1_UNIT_REPORT.md`（本文件）、`reports/VERIFICATION_AUDIT.md`（A9）、`reports/p1_pre_fix_v0p12_logs/`（修前证据快照）、`reports/p1_legacy_iverilog_v0p13.log`（旧 TB 全量复跑 9/9 PASS）
- RTL 修复（v0.13）：`hw/soc/rtl/{soc_frame_mgr,soc_cam_dma,soc_dvp_capture,soc_cmd_shell,soc_display_fetch}.sv`、`hw/soc/tools/gen_cmd_shell.py`；整机 PnR 见 §5.5、`MIGRATION_PG2L200H.md` §2.22/§7.13。

---

## 9. Gate G1 判定

| G1 判定项（SIM_PLAN §1.3 / §5） | 结论 | 证据 |
|---|---|---|
| P1-01…P1-09 全部 PASS | ✅ | `cocotb/results_cocotb_p1.txt` 9 行 PASS + `# gate_p1: PASS`；71 testcase / 1054 CHECK 全过 |
| 回归输出 `results_cocotb_p1.txt`（测试名/seed/耗时/PASS） | ✅ | 同上（seed=20261222，各 wall_s/cycles） |
| `make p1` 可从干净 WSL 一键复现 | ✅ | 本轮由 Lead 在 WSL 实跑，exit 0，1064.8 s；各 `run.py` 每次 `always=True` 重建于 `~/sgm_sim/p1/…` |
| 失败/未覆盖项列清单、不静默跳过 | ✅ | 本报告 §6、§7；各目录 README LIMITATION；`VERIFICATION_AUDIT.md` |
| 发现 RTL 缺陷 → 问题单 + 修复/回归 + MIGRATION | ✅ | 4 项 FIX-01…04（§5）、各 `BUG.md`、MIGRATION §2.22/§7.13、旧/新 TB 回归 |
| 独立审计 | ✅ | `reports/VERIFICATION_AUDIT.md` |

**Gate G1 = PASS**（在上述加速/受限项与遗留如实记录的前提下）。下一步按 SIM_PLAN：P2（`cocotb/p2_ddr3`，S0 起）、P3/P4（先补 PDS simlib / Verilator `sv/` 环境与 S-1 探针）。
