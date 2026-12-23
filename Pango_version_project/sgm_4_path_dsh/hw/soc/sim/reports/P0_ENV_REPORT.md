# P0_ENV_REPORT — cocotb / P1 环境部分（A1）

> **范围声明（本轮 P1）**：本文件只记录 **cocotb 2.1.0 + Icarus Verilog 12.0 + cocotbext-axi 0.1.28** 的 P1/P2 仿真环境、`cocotb/lib/` 公共验证库、`make p0` 冒烟、`make p1` 聚合驱动与 RTL 交叉校核的**真实执行结果**。
> **不在本轮范围 / 未执行**：PDS `Tools → Compile Simulation Libraries` 与 `hw/soc/sim/pds_simlib/`、Verilator 5.020 + `hw/soc/sim/sv/`（`sv/lib`、`sv/Makefile`）、UVM/SV 探针 S-1（§3.5 的 S-1a/S-1b/S-1c）。这些是 SIM_PLAN §3.4–§3.6 的 **P0 遗留项，留给 P3/P4 阶段**；本轮没有运行、没有截图、没有输出，**不声称已通过**。
> 另外：本轮未改动任何 RTL / ipcore / `p1_*` 测试目录；`p1_*` 由 A2–A5 编写，`make p1` 只负责调度与汇总。

## 1. 环境与版本（WSL Ubuntu 24.04，用户 `root`）

| 项 | 实测值 / 证据 |
|---|---|
| WSL | `uname -a` → `Linux LAPTOP-QBQJLQPJ 6.18.33.2-microsoft-standard-WSL2 ... x86_64 GNU/Linux`（Ubuntu 24.04 LTS） |
| Python | `python3 --version` → `Python 3.12.3`（cocotb 日志显示其嵌入解释器 `/usr/bin/python3` Python 3.12.12；`cocotb` 2.1.0 安装在 `/usr/local/lib/python3.12/dist-packages/`） |
| cocotb | `cocotb.__version__` = **2.1.0**（p0 测试内断言 + 日志 `Initialized cocotb v2.1.0`） |
| cocotbext-axi | `cocotbext.axi.__version__` = **0.1.28**（p0 测试内断言 + 日志 `cocotbext-axi version 0.1.28`）；本轮未重新 pip install（沿用已安装的包） |
| Icarus Verilog | `iverilog -V` → `Icarus Verilog version 12.0 (stable)`；`/usr/bin/iverilog`、`/usr/bin/vvp` |
| 工具链 | `/usr/bin/make`、`/usr/bin/g++`、`/usr/bin/python3` 可用 |
| 构建目录 | `~/sgm_sim/p0_smoke/sim_build`、`~/sgm_sim/rtl_checks/<name>/sim_build`、P1 各测试 `~/sgm_sim/p1/<dir>/...`（均在 WSL 内部 ext4；**不在 `/mnt/e` 下编译**）；源码留在 `/mnt/e/...` |

重装命令（仅在缺失时；本轮没跑）：

```bash
python3 -m pip install --break-system-packages cocotbext-axi==0.1.28
# 或: python3 -m pip install --break-system-packages -i https://pypi.tuna.tsinghua.edu.cn/simple cocotbext-axi==0.1.28
```

## 2. 本轮产物（均在 A1 写作用域内）

```text
hw/soc/sim/cocotb/
  Makefile                          p0 / p1 / selftest / rtlcheck / p1-dir
  README.md                         运行方法、目录/run.py/TEST_RESULT 约定、已知坑
  lib/
    axi_vip.py                      cocotbext-axi 工厂 + 256-bit AXI4/AXI-Lite + AxiMonitor
    sccb_slave.py                   SCCB 从机（开漏电平模型 + cocotb 适配）
    dvp.py                          DVP 源/图案/波形生成/RTL 忠实解码参考
    uart.py                         115200 8N1 UartHost/UartMonitor/LineParser
    tmds_ref.py                     tmds_encoder.v 逐拍参考（含流水线/cnt）
    jet32.py                        JET32 表 + disparity_index
    crc32.py                        反射 CRC-32
    golden.py                       RAW/CORR/PSEUDO/LUT golden、显示期望、.mem 导出、CLI
    selftest.py  SELFTEST.log       纯 Python 自检
    run_p1.py                       make p1 调度/校验/聚合驱动
    rtl_checks/                     tmds / dvp / sccb 参考 vs 真实 RTL 交叉验证（run_rtl_check.py, test_*.py, sccb_wrap.sv, run_rtl.log, run_*.log）
    README.md                       库 API 与用法
  p0_smoke/
    p0_smoke_dut.sv                 最小冒烟 DUT（clock/reset/counter + AXI4 主 BFM + AXI4 从 RAM + AXI-Lite CSR）
    test_p0_smoke.py                4 个 cocotb testcase
    run.py                          runner.build/test + TEST_RESULT P0 行
    run.log  build.log  results.xml 运行产物
hw/soc/sim/reports/P0_ENV_REPORT.md 本文件
```

`cocotb/Makefile` 目标：`make p0`、`make p1 [SEED=n]`（**默认 `SEED=20261222`**，与各 P1 测试默认 seed 一致）、`make selftest`、`make rtlcheck`、`make p1-dir DIR=p1_xxx [SEED=n]`。`lib/run_p1.py --seed` 默认也为 20261222。Makefile 用 `CURDIR` 保存带空格的路径（GNU make 的 `$(abspath ...)` 会拆词，实测把 `/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/...` 拼坏，已改 `CURDIR` 并复测通过）。

## 3. 真实执行记录（命令 / exit code / 最后一行）

所有命令均在 WSL 中执行：

```bash
cd "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cocotb"
```

### 3.1 `make p0`（cocotb 冒烟）

| 项 | 值 |
|---|---|
| 命令 | `make p0`（= `python3 p0_smoke/run.py`，默认 seed=20261222） |
| exit code | **0** |
| 最后一行 | `TEST_RESULT P0 PASS seed=20261222 cycles=1683 wall_s=1.08 test=p0_smoke tests=5 failures=0 errors=0 log=/mnt/e/.../cocotb/p0_smoke/run.log` |
| 日志 | `cocotb/p0_smoke/run.log`（完整 cocotb/simulator 日志）、`cocotb/p0_smoke/build.log`、`cocotb/p0_smoke/results.xml` |

5 个 testcase 全过（`run.log` 的 cocotb 汇总表 `TESTS=5 PASS=5 FAIL=0 SKIP=0 1683.00`）：

| testcase | 检查内容 | 结果 |
|---|---|---|
| `test_env_versions_and_import` | `cocotb.__version__=="2.1.0"`、`cocotbext.axi.__version__=="0.1.28"`、`AxiBus/AxiMaster/AxiRam/AxiLiteMaster` 可 import、`axi_vip` 工厂可调用 | PASS |
| `test_clock_reset_counter` | 10 ns `Clock`、低有效复位保持 counter=0、释放后 20 个上升沿 counter 精确 +1（20 拍 ≈200 ns）、`Timer(123.456 ns)` 精度（1 ps timescale）、异步复位立即清 0、无 X/Z（`is_resolvable`） | PASS |
| `test_axi_ram_256bit_dut_master` | DUT 256-bit/30-bit AXI4 主 BFM → `axi_vip.attach_axi_ram`（cocotbext `AxiRam`）+ `AxiMonitor`：8-beat 写 0x100（AWLEN=7/AWSIZE=5/INCR/AWID=0x11，8 拍数据 `{8{32'hA5000000|k}}`），BID=0x11/BRESP=OKAY；8-beat 读回逐 beat 与期望一致（RID=0x22/RRESP=OKAY/RLEN=7/RLAST 正确）；`ram.read(0x100,256)` 字节与期望相同；相邻地址仍为 0；monitor `write_bursts/read_bursts` 字段与 `errors==[]` | PASS |
| `test_axi_master_and_axil_master` | cocotbext `AxiMaster`（256-bit）→ DUT AXI4 从 RAM：2-beat 64 B 突发 + 1-beat 32 B 突发 + 8 B 写读回逐字节一致；`AxiLiteMaster` → DUT CSR：0x00 写/读 `0xDEADBEEF`/`0x11223344`、0x08 magic `0x5A5A1234`、0x04 counter 递增且忽略写、0x24 未映射 `0xDEAD0024`；`AxiMonitor` 记录 3 次写/4 次读突发且 `errors==[]`；中途复位后 counter 清 0 并恢复计数 | PASS |
| `test_explicit_mapping_wiring` | `mapping={canonical: "s_axi_<sig>"/"s_axil_<sig>"}` 显式接线（`_MappedEntity` 代理）替代 `<prefix>_` 约定：AXI4 256-bit 单 beat 写/读 `0x140` 与 AXI-Lite CSR 写/读 `0xCAFEBABE` 均正确 | PASS |

### 3.2 `make selftest`（纯 Python 公共库自检）

| 项 | 值 |
|---|---|
| 命令 | `make selftest`（= `python3 lib/selftest.py 2>&1 \| tee lib/SELFTEST.log`，`set -o pipefail` 风格取 `PIPESTATUS[0]`） |
| exit code | **0** |
| 摘要 | `SELFTEST SUMMARY pass=11 fail=0 total=11 wall_s=9.51` / `RESULT: PASS exit=0`（wall_s 随机器负载波动，多次运行 8.5–11 s 均全过） |
| 日志 | `cocotb/lib/SELFTEST.log`（含环境头 `python=3.12.3 platform=Linux-...WSL2...`、各测试 PASS/耗时、摘要） |

覆盖的 11 组：`test_crc32`（标准向量 `123456789→0xCBF43926`、空串→0、增量=zlib、identity LUT 614400 零字节→`0xC656B350`、preload 头 60 B→`0x80D5C876` 且拼上 LE 字段=preload 64 B 头）；`test_jet32`（32 项、`disparity_index` 边界/饱和、解析 `soc_pseudo_writer.sv` 的 `jet_rgb()` 逐项一致）；`test_tmds_ref`（控制 token、RGB565→RGB888、复位、20,000 随机字节与独立参考的逐拍流水等价、DC 平衡累计）；`test_uart_pure`（8N1 编解码/两位停止/帧错/LineParser）；`test_sccb_slave`（4 字节写、连续写、MSB-first、250 kHz 测量、按字节/整事务 NACK、ack=False、地址不匹配、ack_fn、repeated START、读地址）；`test_dvp`（随机帧打包/字节序/beat 顺序，预热跳过，正常帧 SOF+4 beat+EOF 与 FIFO 264-bit 字，短行/长行/缺行/早 vref/奇数像素/溢出注入）；`test_golden_raw_corr`（RAW 字节/beat 往返、灰度/mask 平面地址与 bit 顺序、`mask_bit` 越界）；`test_golden_pseudo`（旧 TB 图案+mask 的整帧 307200 像素 bit-exact 对照独立循环、clamp、bytes/beats）；`test_golden_lut`（identity 头与 `soc_lut_preload_src.sv` 64 字节逐字节相同、随机镜像头/CRC/flash 地址/hole 读 0、各类坏头/坏 CRC override）；`test_golden_display_and_export`（三区域边界+valid gating、memh 往返、`export_golden_set` 整套导出与 manifest/CRC 回读核对）；`test_axi_vip_surface`（版本、工厂、`_MappedEntity` 显式映射）。

### 3.3 `make rtlcheck`（公共参考模型 vs 真实 RTL，额外强化证据）

| 项 | 值 |
|---|---|
| 命令 | `make rtlcheck`（= `python3 lib/rtl_checks/run_rtl_check.py --seed 1`） |
| exit code | **0** |
| 最后一行 | `TEST_RESULT RTLCHECK PASS seed=1 cycles=235100 wall_s=4.43 test=lib/rtl_checks tests=3 failures=0 errors=0 log=.../lib/rtl_checks/run_rtl.log` |
| 日志 | `lib/rtl_checks/run_rtl.log`（汇总）+ `run_tmds.log`、`run_dvp.log`、`run_sccb.log`、`build_*.log` |

| 检查 | 真实 RTL | 内容 | 结果 |
|---|---|---|---|
| `tmds` | `hw/soc/rtl/tmds_encoder.v`（未改动） | 随机 `(din,c0,c1,de,rstn)` 20,016 拍（4 拍复位 + 12 拍控制 token + 20,000 拍随机 data/blank/复位脉冲），每个 `pix_clk` 上升沿后 2 ns 采 `dout` 与 `TmdsEncoder.step()` 逐拍比对；data=16827、blank=3189、cnt 范围 [-8,8] | **PASS**（sim 200,162 ns） |
| `dvp` | `hw/soc/rtl/soc_dvp_capture.sv`（未改动） | `DvpSource` 经 10 个空预热帧 + 2 个随机 32×4 帧 + 收尾 vref；DUT `wpush/wdata` 逐条目 vs `decode_dvp_samples`+`entries_to_words`：21 条全部逐位相同（3 SOF/16 beat/2 EOF，EOF pix=128 lines=4 beats=8 err=0） | **PASS**（sim 9,577 ns） |
| `sccb` | `hw/soc/rtl/soc_sccb_wr.sv`（未改动，`TICK_DIV=4` 加速，100 MHz 时钟） | `SccbSlave` 模型逐线电平对接：2 笔好事务→`dut.nack=0`、bytes/acks/writes 全对；`ack=False` 注入 NACK→`dut.nack=1`、全 NACK；恢复 ACK→再成功；SCL 中位周期 160 ns（6.25 MHz）；`ack_mismatches==0` | **PASS**（sim 25,361 ns） |

### 3.4 `make p1`（9 项 P1 回归聚合）

<!-- P1_RESULTS_BEGIN -->
**最终 9 项全量 `make p1`（Lead/A0 实跑，2026-12-22）**：在 WSL `cocotb/` 下 `make p1`（默认 `SEED=20261222`）→ **exit 0**，wall 1064.8 s，`lib/run_p1.py` 汇总 `total=9 pass=9 fail=0 missing=0 gate=PASS`；`cocotb/results_cocotb_p1.txt` 9 行：

```text
TEST_RESULT P1-01 PASS seed=20261222 cycles=1000560 wall_s=7.84 test=p1_sccb_init
TEST_RESULT P1-02 PASS seed=20261222 cycles=8707295 wall_s=71.21 test=p1_dvp_capture
TEST_RESULT P1-03 PASS seed=20261222 cycles=7409296 wall_s=75.28 test=p1_cam_dma
TEST_RESULT P1-04 PASS seed=20261222 cycles=51180 wall_s=2.90 test=p1_frame_mgr
TEST_RESULT P1-05 PASS seed=20261222 cycles=5285736 wall_s=49.84 test=p1_pseudo_writer
TEST_RESULT P1-06 PASS seed=20261222 cycles=40804640 wall_s=266.85 test=p1_lut_loader
TEST_RESULT P1-07 PASS seed=20261222 cycles=411416280 wall_s=377.66 test=p1_uart_cmd
TEST_RESULT P1-08 PASS seed=20261222 cycles=54326058 wall_s=193.96 test=p1_display
TEST_RESULT P1-09 PASS seed=20261222 cycles=17436751 wall_s=17.08 test=p1_misc
# summary: total=9 pass=9 fail=0 missing=0 seed=20261222 timestamp_utc=2026-12-22T05:14:40Z
# gate_p1: PASS
```

逐项对照/修复/局限见 `reports/P1_UNIT_REPORT.md`；独立审计 `reports/VERIFICATION_AUDIT.md`。注：该次运行前 RTL 已按 P1 发现的 4 个缺陷修复为 v0.13（见 P1_UNIT_REPORT §5），因此 9 个 `p1_*/run.log` 均为修复后（v0.13）结果；修复前 v0.12 的日志快照在 `reports/p1_pre_fix_v0p12_logs/`。

A1 此前的 `make p1` 机制验证（历史记录，非最终结果）：

A1 已完成的 `make p1` 机制验证（真实驱动 `lib/run_p1.py` + 真实 `run.py`，非合成）：

| 验证 | 命令 | 结果（exit code / 输出） |
|---|---|---|
| 部分运行（已完成目录） | `python3 lib/run_p1.py --seed 1 --tests p1_misc` | **exit 0**；`TEST_RESULT P1-09 PASS seed=1 cycles=17427967 wall_s=20.75 test=p1_misc`；写 `results_cocotb_p1_partial.txt`（partial 模式 gate=FAIL 属预期，不动正式汇总），确认驱动实时回显、取最后一行、写 `run_stdout.log`、`run.log` 保留 |
| 部分运行（A2 三目录终态） | `python3 lib/run_p1.py --seed 1 --tests p1_sccb_init,p1_dvp_capture,p1_cam_dma` | **exit 0**；`P1-01 PASS cycles=1000560 wall_s=7.32`、`P1-02 PASS cycles=8707295 wall_s=95.14`、`P1-03 PASS cycles=6147612 wall_s=110.03`（3/3 PASS；partial 文件 `# gate_p1: FAIL` 为“未选满 9 项”的预期标记） |
| 合成树单测（/tmp，不入库） | `python3 lib/run_p1.py --seed 7`（伪 run.py） | 缺失目录 → `MISSING`（5 个）+ exit 1；打印 PASS 但 exit 1 → 强制 FAIL 行附 `rc=1`；无 `TEST_RESULT` → 合成 FAIL 行 `reason=no_TEST_RESULT_line`；9 个全 PASS → `gate_p1: PASS`、exit 0 |

> seed 说明：A1 早期部分运行用了 `--seed 1`（A2 确认三目录 `--seed 1` 亦 PASS）；按 Lead 要求，`Makefile` 的 `SEED` 默认与 `lib/run_p1.py` 默认已改为 **20261222**（与各 p1 测试默认一致）。正式全量 `make p1` 默认不会再以 seed=1 覆盖各 `p1_xxx/run.log`。
<!-- P1_RESULTS_END -->

## 4. 256-bit AXI4 说明（重点结论）

* **cocotbext-axi 0.1.28 的 `AxiRam` / `AxiMaster` 原生支持 256-bit 数据、32-bit WSTRB、30-bit 地址、8-bit ID**，宽度从 DUT 信号自动推导（p0 日志：`Data width: 256 bits (32 bytes)`, `Address width: 30 bits`, `Max burst size: 5 (32 bytes)`）。`AxiRam` 能正确完成 8-beat（AWLEN=7）突发、`WSTRB` 字节使能、ID 回显、RLAST/WLAST；`AxiMaster` 能对 256-bit 从口发 1/2-beat 突发并回读。**无需 `axi_vip.py` 内自写轻量 AXI4 从内存 fallback**（任务允许的 fallback 分支未启用）。
* `axi_vip.py` 提供：`attach_axi_ram`（默认 `size=1 GiB` 稀疏内存；可 `mem=bytearray(...)`；`monitor=True` 时附带 `AxiMonitor`）、`attach_axi_master`、`attach_axil_master`、`attach_axil_ram`、`make_axi_bus(dut, prefix=None, mapping=...)`（显式接线：`mapping={"awaddr": "自定义端口名", ...}` 经 `_MappedEntity` 代理，实测于 p0 中 AxiLite 走 `AxiLiteBus` 的修复；`prefix` 约定 `<prefix>_awid` 等）。`AxiMonitor` 用 `RisingEdge(clk)` 被动采样，记录 `write_bursts/read_bursts`（addr/len/size/burst/id/beats/strb/bid/bresp/rid/rresp）并检查：非 INCR、4 KiB 越界、W/R 拍数与 LEN 不符、无 AW 的 WLAST、无 AR 的 RLAST。
* **限制**：`AxiRam` 恒返回 OKAY、无反压/错误注入；`AxiMonitor` 面向按序、单 outstanding 的主口（P1 各模块满足；多 ID 乱序需扩展）。`AxiRam` 的 `AxiSlaveRead/Write` 会 assert 非法 AW/AR 参数（如 size>32 B、4 KiB 跨边界），可作为协议检查。`WSTRB` 只对写生效；读总是整 beat。

## 5. 已知坑与处理（实测）

| 坑 | 现象 | 处理 |
|---|---|---|
| timescale/精度 | DUT/TB 无 timescale 时 `Timer(1, unit="ns")` 报 `Unable to accurately represent 1(ns) with simulator precision 1e0` | `runner.build/test(..., timescale=("1ns","1ps"))`；p0 已实测 `Timer(123.456 ns)` 准确到 ps |
| 构建路径 | `/mnt/e`（9p）慢且容易锁；Windows 路径/CRLF | 构建目录统一 `Path.home()/"sgm_sim"/...`；源码可留 `/mnt/e`；Makefile/脚本用 UTF-8 无 BOM（LF） |
| `runner.test` 找不到 test 模块 | 默认 `test_dir=build_dir` | 必传 `test_dir=str(HERE)`（cocotb 子进程 cwd）；同时把 `lib`、测试目录加进 `sys.path`（runner 会把 `sys.path` 经 `PYTHONPATH` 传给子进程） |
| GNU make + 空格路径 | `$(abspath $(lastword $(MAKEFILE_LIST)))` 把 `/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/...` 拆坏成 `/mnt/e OBJ . dsh/...`（实测 `cd` 失败、make exit 2） | Makefile 改用 `CURDIR`，recipe 中全部加引号；`make p0`/`make selftest` 复测通过 |
| Icarus SV 子集 | `always_comb` 常量位选告警 `sorry: constant selects in always_* processes are not currently supported`；function 名称经 VPI 不可见告警 `Not able to map type vpiFunction` | 不影响功能；p0_smoke 的 DUT 仅用 `-g2012` 可接受写法；RAM 用 `initial` 清零避免 X 传播；读值用 `int(sig.value)`，检查无 X 用 `LogicArray.is_resolvable`（cocotb 2.1 无 `is_resolved`） |
| 4 态/RAM 未初始化 | p0 从端口单 beat 8 B 写后读 8 B 时 `AxiMaster` 抛 `Can't convert LogicArray to int: contains non-0/1`（因未写的 24 B 是 X，AxiMaster 读整 beat） | DUT 从 RAM `initial` 全部清零；测试里期望未写字节为 0 |
| `tmds_encoder.v` 的 `#1` | 时钟沿后立刻读 `dout` 会读到旧值/过渡值 | 时钟上升沿后等 ≥1 ns（rtlcheck 等 2 ns）再采样；p0 中 `always @(posedge)` 输出也是沿后 1 ns 更新（`Timer(1ns)` 采样） |
| `AxiLiteMaster` 构造报 `object of type 'NoneType' has no len()` | `make_axi_bus(kind="axil")` 误用 AXI4 `AxiBus.from_prefix` 生成 AXI4 通道（含 `awlock/awcache/...` 为 None） | 已修复：kind="axil" 用 `AxiLiteBus.from_prefix`；p0 实测通过 |
| reset 极性 | SoC `rst_n` 低有效；cocotbext 默认 `reset_active_level=True` | `axi_vip` 工厂默认 `False`；p0 中显式 `reset=dut.rst_n` 验证 deassert 后恢复正常 |
| cocotb 2.1 `Edge` 弃用告警 | `Edge(sig)` 报 `DeprecationWarning: Use signal.value_change instead.` | `sccb_slave.SccbSlave.run()` 改用 `First(self._scl.value_change, self._sda.value_change)`；其余 `RisingEdge/FallingEdge` 正常 |

## 6. LIMITATION / 未决

1. **PDS simlib、Verilator/SV 平台、S-1 探针未做**（见开头范围声明）——留给 P3/P4 的 P0 遗留，需由后续轮次补齐并在 P0 报告中单独记录；本报告不包含它们的任何结果。
2. `AxiRam` 无错误注入/反压（BRESP 恒 OKAY），`AxiMonitor` 只覆盖按序单 outstanding；P1-05 的错误注入用例、P2 的 SLVERR/DECERR/乱序用例需要测试侧自写从 BFM 或扩展 monitor。
3. `dvp.py` 的 RTL 交叉验证用了 2 个 32×4 小帧（+10 预热帧），证明的是捕获/打包/EOF/字节序/FIFO 条目格式与真实 RTL 一致；整帧 640×480 的 19200 beat 正确性由各 P1-02 测试与 golden 保证。`sccb_slave.py` 的 RTL 交叉验证用 `TICK_DIV=4` 加速（SCL 6.25 MHz）验证 FSM 与开漏线语义；250 kHz@TICK_DIV=100 的周期断言由 P1-01 测试覆盖。
4. `uart.py` 未做 RTL 交叉验证（由 P1-07 测试覆盖）；其 Timer 采样在 DUT 整数分频下有 ~0.2% 位率偏差，建议 P1-07 使用 `UartHost(clock=dut.clk, clks_per_bit=DIV)` 的 clock 模式并已通过消息告知 A5。
5. `cocotb 2.1` 的 `runner.test` 在仿真失败时以 `SystemExit` 退出；`run.py` 需捕获后解析 `results.xml` 并把 exit code 作为 PASS/FAIL 因子之一（p0_smoke/run.py 与 lib/run_p1.py 已如此）。
6. `make p1` 真实 9 项全量由 Lead（A0）在 9 个目录齐备后执行，结果见 `cocotb/results_cocotb_p1.txt`；A1 的真实部分运行（p1_misc、A2 三目录）与合成驱动测试已在 §3.4 记录，但不等价于 9 项全量 gate 通过，最终以 Lead 的真实 `make p1` 输出为准。
7. **公共 lib 在 P1 各 TB 中的采用程度（如实说明）**：`cocotb/lib` 已完成自检（11/11）并被 `p0_smoke`、`lib/rtl_checks` 直接使用；但 lib 落地晚于各 P1 测试开工，A2 的 `p1_sccb_init`/`p1_dvp_capture`/`p1_cam_dma` 使用自包含本地模型（未 import lib），`p1_frame_mgr`、`p1_uart_cmd`、`p1_misc` 也以本地模型/工具为主；`p1_pseudo_writer` 在测试中 `from jet32 import ...`（lib）做表/索引交叉核对，`p1_lut_loader` 在测试中 `from crc32 import ...`（lib）做 CRC 交叉核对，`p1_display` 使用目录内本地的 table-driven `tmds_ref.py`（并在其测试里把本地表与 `lib/tmds_ref.py` 的 `TmdsEncoder` 做交叉核对，文件哈希不同、非直接复用）。因此**不应表述为“全部 P1 TB 都使用 lib”**；lib 的可用性由 selftest + p0_smoke（含 256-bit AXI）+ rtlcheck（tmds/dvp/sccb 对真实 RTL）证明。

## 7. 给后续阶段（P3/P4）的可复用输入

* `lib/golden.py`：`export_golden_set(outdir, seed)` / `python3 lib/golden.py --out DIR --seed 1` 生成 RAW/CORR/PSEUDO/LUT 镜像与 manifest（`.mem` 可直接 `$readmemh` 给 Verilator SV TB）；`DISPLAY_REGIONS`、`display_expected_pixel`、`JET32`、`crc32` 可在 Python 脚本/报告核对中复用。
* `lib/axi_vip.py` 的 `AxiRam`/`AxiMaster` 用法可平移到 P2（同一 cocotbext-axi 版本）；`lib/tmds_ref.py` 的参考算法可移植到 `sv/lib/tmds_ref.sv`（本报告的 rtlcheck 可作为算法已核对 RTL 的依据）。
* 所有 golden 格式/常量与 SOC_SPEC §6/§9/§11 及 SIM_PLAN 附录 B 对齐；如后续发现 RTL/规格不一致，以规格/新证据为准并更新此报告。
