# P1/P2 cocotb 仿真环境（cocotb 2.1.0 + Icarus Verilog 12.0 + cocotbext-axi 0.1.28）

本目录是 SIM_PLAN v2.1 的 **P1（9 个外围单模块）/ P2（DDR3 IP）** cocotb 测试平台。全部在 **WSL Ubuntu** 下运行；Windows 侧只通过 `/mnt/e/...` 看到源码，**构建目录一律放 WSL 内部 `~/sgm_sim/`**（不要直接在 `/mnt/e` 下编译）。
P3/P4 的 Verilator + SV 平台、PDS simlib 编译、S-1 探针**不在**本目录/本轮范围（见 `../reports/P0_ENV_REPORT.md` 的范围声明）。

## 1. 一键命令（WSL）

```bash
cd "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cocotb"

make p0                      # 环境冒烟：p0_smoke/run.py，期望最后一行 TEST_RESULT P0 PASS ...
make p1                      # 9 个 p1_xxx 全回归，聚合 results_cocotb_p1.txt（默认 SEED=20261222，与各测试默认一致；可改 make p1 SEED=7）
make selftest                # 纯 Python 公共库自检，写 lib/SELFTEST.log
make rtlcheck                # 公共参考模型 vs 真实 RTL（tmds/dvp/sccb），写 lib/rtl_checks/run_rtl.log
make p1-dir DIR=p1_cam_dma   # 只跑单个 p1 目录（调试用，不写汇总文件）
```

直接运行（不经 make）也等价：`python3 p0_smoke/run.py --seed 1`、`python3 p1_xxx/run.py --seed 20261222`、`python3 lib/selftest.py`。`make p1` 默认 `SEED=20261222`（`run_p1.py` 默认也是 20261222），不会用别的 seed 覆盖各 `p1_xxx/run.log`（本报告早期验证时曾用 seed=1 做部分运行，正式全量以 `SEED=20261222` 为准）。
`make p0`/`make selftest`/`make rtlcheck` 退出码 0 = PASS；`make p1` 仅在 9 项全存在、全部 `TEST_RESULT ... PASS` 且退出码 0 时返回 0。

> Makefile 用 `CURDIR`（不用 `$(abspath ...)`：GNU make 会在空格处拆词，把 `/mnt/e/FPGA OBJ/...` 拼坏）。请始终在 `cocotb/` 目录下执行 `make`。Makefile recipe 用 `SHELL := /bin/bash`。

## 2. 目录约定

```text
hw/soc/sim/cocotb/
  Makefile
  README.md                        本文件
  lib/                             公共验证库 + golden（见 lib/README.md）
    axi_vip.py sccb_slave.py dvp.py uart.py tmds_ref.py jet32.py crc32.py golden.py
    selftest.py selftest 日志 SELFTEST.log; run_p1.py（make p1 驱动）
    rtl_checks/                    参考模型 vs 真实 RTL 的交叉验证（make rtlcheck）
  p0_smoke/                        最小 DUT + cocotb 冒烟（p0_smoke_dut.sv, test_p0_smoke.py, run.py, run.log）
  p1_sccb_init/      P1-01  soc_sccb_wr + soc_ov5640_init + soc_ov5640_table
  p1_dvp_capture/    P1-02  soc_dvp_capture (+ soc_async_fifo)
  p1_cam_dma/        P1-03  soc_cam_dma
  p1_frame_mgr/      P1-04  soc_frame_mgr
  p1_pseudo_writer/  P1-05  soc_pseudo_writer
  p1_lut_loader/     P1-06  soc_lut_loader (+ soc_lut_preload_src)
  p1_uart_cmd/       P1-07  UART/命令壳/统计/ms_tick
  p1_display/        P1-08  HDMI timing/display_out/fetch/linebuf/TMDS
  p1_misc/           P1-09  async_fifo/event_sync/reset_sync/ms_tick
  p2_ddr3/           P2（A6；不在本轮 A1 范围）
  results_cocotb_p1.txt           make p1 汇总（9 行 TEST_RESULT + 头尾注释）
```

每个 `p1_xxx/` 目录自包含：`run.py`、`test_*.py`（可多个）、`README.md`、`run.log`（运行产物），可另有本地 golden/BFM 辅助文件。**不要**在 `p1_xxx/` 里写构建目录（`build_dir` 用 `~/sgm_sim/p1/<dir>/sim_build`）。

## 3. `p1_xxx/run.py` 统一契约

* 在 `cocotb/` 目录下用 `python3 p1_xxx/run.py [--seed N]` 运行（默认 seed 自定，建议固定如 20261222；须接受 `--seed`）。
* 使用 `cocotb_tools.runner.get_runner("icarus")`；`build_args=["-g2012"]`、`timescale=("1ns","1ps")`；`build_dir = Path.home()/"sgm_sim"/"p1"/"<dir>"/"sim_build"`。
* `runner.test(..., test_dir=str(HERE), log_file=str(HERE/"run.log"))`：`test_dir` 必须是测试目录（cocotb 子进程 cwd），否则 import 不到 `test_*.py`；`log_file` 写 `p1_xxx/run.log`。
* 解析 `results.xml`：`tests>0` 且 `failures==0`、`errors==0`、`skipped==0`、模拟器退出码 0 才算 PASS；失败要保留日志（需要时加波形）。
* **stdout 最后一行**唯一一条：

```text
TEST_RESULT P1-0x PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=<dir>
```

  `cycles` 是仿真时间（ns），可从 `results.xml` 的 `<property name="sim_time_stop">` 取最大值；`test=` 是目录名（如 `p1_cam_dma`）。退出码 0=PASS / 1=FAIL。
* 建议每个检查点打印 `CHECK <name> PASS/FAIL`，日志里保留 seed、关键数值。

### `make p1` 聚合行为（`lib/run_p1.py`）

固定顺序：`P1-01 p1_sccb_init → P1-02 p1_dvp_capture → P1-03 p1_cam_dma → P1-04 p1_frame_mgr → P1-05 p1_pseudo_writer → P1-06 p1_lut_loader → P1-07 p1_uart_cmd → P1-08 p1_display → P1-09 p1_misc`。

对每个目录：打印 `=== P1-0x p1_xxx (seed=...) ===` → 运行 `python3 p1_xxx/run.py --seed <SEED>`（cwd=cocotb/）→ 实时回显 stdout/stderr 并存 `p1_xxx/run_stdout.log` → 确保 `p1_xxx/run.log` 存在（若 run.py 没写则把捕获输出附进去）→ 取 stdout **最后一条** `TEST_RESULT` 行。规则：

| 情况 | 汇总行 |
|---|---|
| 目录或 `run.py` 缺失 | `TEST_RESULT P1-0x MISSING seed=<seed> cycles=0 wall_s=0.00 test=<dir> reason=run.py_not_found`，exit 127，gate FAIL |
| 打印 PASS 但退出码非 0 | 强制改为 FAIL，行尾附 `rc=<n>` |
| 没有任何 TEST_RESULT 行 / id 不符 / 行格式坏 | 合成 FAIL 行，附 `reason=... rc=<n>` |
| 正常 | 原样收录最后一条 TEST_RESULT 行 |

汇总文件 `results_cocotb_p1.txt` 示例格式：

```text
# cocotb P1 regression results
# timestamp_utc: 2026-12-22T04:50:00Z (finished ..., wall_s=...)
# host: ...  cwd: /mnt/e/.../hw/soc/sim/cocotb
# seed: 20261222  command: python3 lib/run_p1.py --seed 20261222
# format: TEST_RESULT <id> PASS|FAIL|MISSING seed=<seed> cycles=<sim ns> wall_s=<s> test=<dir>
TEST_RESULT P1-01 PASS seed=20261222 cycles=... wall_s=... test=p1_sccb_init
...（9 行）
# summary: total=9 pass=9 fail=0 missing=0 seed=20261222 timestamp_utc=...
# gate_p1: PASS
```

调试时可 `python3 lib/run_p1.py --tests p1_cam_dma`（部分运行写到 `results_cocotb_p1_partial.txt`，不动正式汇总；默认 seed 20261222）；`--timeout <秒>` 可给单测试设超时（超时记 FAIL，rc=124）。**gate 只认 9 项齐全的正式 `results_cocotb_p1.txt`**。

## 4. `p0_smoke/` 环境冒烟

最小 DUT `p0_smoke_dut.sv`（仅验证用脚手架，不是 SoC 模块）：

* 100 MHz `clk` / 低有效 `rst_n` → 32-bit 自由计数器 `counter`；
* AXI4 **主口** `m_axi_*`（256-bit 数据、32-bit WSTRB、30-bit 地址、8-bit ID）：复位释放后自发 8-beat INCR 写 `0x100`（AWLEN=7、AWSIZE=5、AWID=0x11、beat k = `{8{32'hA5000000|k}}`）→ 等 B（检查 ID/OKAY）→ 8-beat 读回并逐 beat 比较 → `axi_wr_done/axi_rd_done/axi_err`。由 `lib/axi_vip.attach_axi_ram()` 挂 `AxiRam` + `AxiMonitor` 验证；
* AXI4 **从口** `s_axi_*`（256-bit，1024×256-bit 32 KiB 零初始化 RAM，INCR + WSTRB）← cocotb `AxiMaster`；
* AXI-Lite **从口** `s_axil_*`：`0x00` RW scratch（支持 WSTRB）、`0x04` RO counter、`0x08` RO `0x5A5A1234` ← cocotb `AxiLiteMaster`。

`test_p0_smoke.py` 的 5 个 testcase：`test_env_versions_and_import`（cocotb==2.1.0、cocotbext.axi==0.1.28、工厂可调用）、`test_clock_reset_counter`（10 ns 周期/20 拍=200 ns/异步复位清 0/`Timer(123.456 ns)` 精度/无 X）、`test_axi_ram_256bit_dut_master`（AxiRam 内容 + AxiMonitor：AWLEN=7/AWSIZE=5/INCR/ID/WSTRB/BID/BRESP/RID/RRESP + 0 错误）、`test_axi_master_and_axil_master`（64B(2-beat)+32B+8B AXI4 写读回、CSR 读写、unmapped DEAD_00xx、复位恢复）、`test_explicit_mapping_wiring`（`mapping=` 显式接线，AXI4 256-bit + AXI-Lite 各一遍）。

`p0_smoke/run.py` 用 `get_runner("icarus")`，源 `p0_smoke_dut.sv`，顶层 `p0_smoke_dut`，`-g2012`，`timescale=("1ns","1ps")`，build 目录 `~/sgm_sim/p0_smoke/sim_build`，日志 `p0_smoke/build.log`、`p0_smoke/run.log`，`results.xml` 在 `p0_smoke/`。stdout 最后一行 `TEST_RESULT P0 PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<s> test=p0_smoke tests=.. failures=.. errors=.. log=..`。

## 5. 公共库 `lib/`（速查）

完整 API、用法片段、自检记录见 [`lib/README.md`](lib/README.md)。要点：

| 模块 | 关键入口 | 用于 |
|---|---|---|
| `axi_vip.py` | `attach_axi_ram(dut, clk, "m_axi", reset=dut.rst_n, monitor=True)` → AxiRam（`.axi_monitor.write_bursts/read_bursts/errors`）；`attach_axi_master(..., "s_axi")`；`attach_axil_master(..., "s_axil")`；`make_axi_bus(dut, prefix, mapping=...)` 显式接线；`AxiMonitor` | P1-03/05/06/08、P2 |
| `sccb_slave.py` | `SccbSlave(scl_line, sda_line, slave_sda_low, addr=0x3C)` + `cocotb.start_soon(run())`；`model.ack/nack_bytes/nack_next(n)/ack_fn`；`writes/transactions/attempted_writes/scl_frequency_hz()` | P1-01 |
| `dvp.py` | `DvpSource(dut.pclk, dut.vref, dut.href, dut.din)`；`send_frames([None]*WARMUP+[frame], trailing_vref=True)`；`send_frame(frame, line_lengths=…, missing_lines=…, max_lines=…)`；`make_frame("random", seed)`；`frame_beats`；`decode_dvp_samples` | P1-02 |
| `uart.py` | `UartHost(dut.rxd, baud=115200)` 或 `(clock=dut.clk, clks_per_bit=DIV)`；`send/send_line/send_byte/send_bad_frame`；`UartMonitor(dut.txd)` + `get_line/expect_line/wait_line/expect_line_regex`；`LineParser` | P1-07 |
| `tmds_ref.py` | `TmdsEncoder().step(din, c0, c1, de, rstn)` 逐拍与 `dut.dout` 比对（3 拍流水，rstn 低有效只复位 dout/cnt）；`control_token`；`rgb565_to_rgb888` | P1-08 |
| `jet32.py` | `JET32`、`jet_rgb(d)`、`disparity_index(disp_final)` | P1-05 |
| `crc32.py` | `crc32(data)`（=zlib）、`crc32_register`（RTL 寄存器语义） | P1-06/03/05/08 |
| `golden.py` | `raw_frame_beats/bytes`、`corr_gray_beats/corr_mask_beats/corr_mask_bytes`、`pseudo_result_words/pseudo_masks/pseudo_expected_pixels`、`build_lut_image(seed=…)/build_lut_header/LutImage`、`DISPLAY_REGIONS/display_expected_pixel`、`write_memh/read_memh`、CLI `python3 lib/golden.py --out DIR --seed 1` | P1-04/05/06/08、P3/P4 |

在 `run.py` 中把 lib 放进 `sys.path`（runner 会把当前 `sys.path` 经 `PYTHONPATH` 传给 cocotb 子进程）：

```python
HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE.parent / "lib"), str(HERE)]
```

## 6. 已知坑与约定

1. **timescale/精度**：DUT/TB 无 timescale 时 `Timer(1, unit="ns")` 报 `Unable to accurately represent 1(ns) with simulator precision 1e0`。统一 `runner.build(..., timescale=("1ns","1ps"))` 且 `runner.test(..., timescale=("1ns","1ps"))`；RTL 自带 `` `timescale 1ns/1ps `` 的（tmds_encoder/rgb2tmds）不冲突。
2. **构建目录**：`build_dir` 必须在 WSL 内部 `~/sgm_sim/...`；不要 `/mnt/e` 下编译（9p 慢 + 可能锁文件）。测试源码可以留在 `/mnt/e`。
3. **`test_dir`**：`runner.test(test_dir=str(HERE))` 必传，否则子进程在 build_dir 下找不到 `test_*.py`。
4. **Icarus SV 子集**：`-g2012`；`always_comb` 里的常量位选会告警 `sorry: constant selects in always_* processes are not currently supported`（功能不受影响）；某些 `function` 不能从 VPI 访问（cocotb 告警 `Not able to map type vpiFunction`）；4 态 X 会传播，RAM 要初始化（p0 smoke 的从 RAM 用 `initial` 清零），比较前用 `int(sig.value)` 或检查 `is_resolvable`。
5. **`tmds_encoder.v` 的 `#1` 延时**：时钟上升沿后至少等 1 ns（建议 2 ns）再采 `dout`。
6. **cocotb 2.1 信号值**：`LogicArray` 没有 `is_resolved`，用 `is_resolvable` 或 `int()`；`Edge` 触发在 2.1 有 DeprecationWarning，新代码可用 `sig.value_change`（lib 的 `SccbSlave` 已用）。
7. **复位**：SoC 是低有效 `rst_n`；`axi_vip` 工厂默认 `reset_active_level=False`。
8. **GNU make 与空格路径**：用 `CURDIR`，不要 `$(abspath $(MAKEFILE_LIST))` 再拼；shell 变量引用一律加引号。
9. **seed**：`run.py --seed` → `runner.test(seed=seed)` → cocotb 日志打印 seed；STD 汇总行带 seed。随机数据用 `random.Random(seed)` 而不是全局 `random`，保证同 seed 可复现。
10. **日志**：每测试 `p1_xxx/run.log`（runner `log_file`）；`make p1` 另存 `p1_xxx/run_stdout.log`（stdout/stderr 原文）；结果只认 stdout 最后一条 `TEST_RESULT`。
11. **Python 3.12**：WSL `/usr/bin/python3`；`cocotb 2.1.0`、`cocotbext-axi 0.1.28` 已装在系统 dist-packages（无需本轮再 pip install；重装：`python3 -m pip install --break-system-packages cocotbext-axi==0.1.28`）。

## 7. P1 回归结果（真实运行）

* `make p0` → PASS（5/5 testcase，sim 1683 ns）；见 `p0_smoke/run.log`。
* `make selftest` → PASS 11/11；见 `lib/SELFTEST.log`。
* `make rtlcheck` → PASS 3/3（tmds 20,016 拍逐拍 / dvp 21 条 FIFO 条目 / sccb 4 笔事务）；见 `lib/rtl_checks/run_rtl.log`。
* `make p1` → **最终 9 项全量由 Lead（A0）在 9 个目录齐备后执行**，结果见 `results_cocotb_p1.txt` 与各 `p1_xxx/run.log`（默认 `SEED=20261222`）。A1 已用真实驱动做部分运行验证：`p1_misc`（P1-09 PASS，seed=1）、A2 三目录 `p1_sccb_init/p1_dvp_capture/p1_cam_dma`（P1-01/02/03 PASS，seed=1，3/3）；以及合成树上的 MISSING/强制 FAIL/无结果行/全 PASS 规则测试。细节见 `../reports/P0_ENV_REPORT.md` §3.4。
* 说明：`cocotb/lib` 自检 11/11 并被 `p0_smoke` 与 `rtl_checks` 使用；P1 各 TB 多数自带本地模型（A2 未 import lib；`p1_pseudo_writer` 用 lib 的 `jet32`、`p1_lut_loader` 用 lib 的 `crc32` 做交叉核对；`p1_display` 有本地 table-driven `tmds_ref.py` 并在测试中与 lib 的 `TmdsEncoder` 交叉核对），并非所有 P1 TB 都依赖 lib。

## 8. 不在本轮范围

PDS `Compile Simulation Libraries`（`pds_simlib/`）、Verilator 5.020 + `sv/` 平台与 `sv/lib`、UVM/SV 探针 S-1（S-1a/S-1b/S-1c）是 SIM_PLAN §3.4–§3.6 的 **P0 遗留项**，属 P3/P4 阶段（本轮 P1 只做 cocotb 侧）。本轮未执行、未验证，`P0_ENV_REPORT.md` 中明确标为“未做/留给 P3/P4”，不声称已通过。
