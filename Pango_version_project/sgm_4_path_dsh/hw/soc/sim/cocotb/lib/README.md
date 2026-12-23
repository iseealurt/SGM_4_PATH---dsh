# cocotb 公共验证库（P1/P2/P3/P4 共用 golden）

位置：`hw/soc/sim/cocotb/lib/`。纯 Python 3.12（不依赖第三方包即可 import；`axi_vip.py`、`sccb_slave.py`、`dvp.py`、`uart.py` 需要 WSL 里的 cocotb 2.1.0），在 WSL Ubuntu 下用
`python3` 运行（cocotb 2.1.0 / Icarus 12.0 / cocotbext-axi 0.1.28）。

没有 `__init__.py`：把 `cocotb/lib` 加进 `sys.path` 后直接 `import axi_vip`、`import golden as G` 等。

| 文件 | 内容 |
|---|---|
| `axi_vip.py` | cocotbext-axi 工厂：`make_axi_bus` / `attach_axi_ram` / `attach_axi_master` / `attach_axil_master` / `attach_axil_ram` + 被动 `AxiMonitor`；256-bit AXI4 已实测 |
| `sccb_slave.py` | SCCB/I2C 从机：开漏线与电平模型 `SccbSlaveModel` + cocotb 适配 `SccbSlave`（START/STOP、MSB-first、每字节 ACK/NACK 注入、事务/写记录、SCL 周期） |
| `dvp.py` | DVP 8-bit RGB565 源 `DvpSource`、图案 `make_frame`、纯波形生成 `pulse_samples`/`frame_line_samples`、RTL 忠实解码器 `decode_dvp_samples`、beat 打包 |
| `uart.py` | 115200 8N1 主机 `UartHost`、从机侧监视器 `UartMonitor`、`LineParser`、纯编解码 `encode_uart_byte`/`decode_uart_bits` |
| `tmds_ref.py` | `tmds_encoder.v` 的逐拍 Python 参考 `TmdsEncoder`（含流水线/DC 平衡 cnt）、`control_token`、`rgb565_to_rgb888` |
| `jet32.py` | JET32 RGB565 表（32 项，与 `soc_pseudo_writer.sv` 逐项一致）、`jet_rgb(d)`、`disparity_index(disp_final)` |
| `crc32.py` | 反射 CRC-32（0xEDB88320 / init 0xFFFFFFFF / final XOR）`crc32`、`crc32_register`、`crc32_file` |
| `golden.py` | RAW/CORR/PSEUDO/LUT 测试镜像、期望值、LUT 头、`display_expected_pixel`、`.mem` 导出、CLI |
| `selftest.py` | 纯 Python 自检（11 组，覆盖上述全部模块）→ `SELFTEST.log` |
| `run_p1.py` | `make p1` 驱动：依次运行 9 个 `p1_xxx/run.py --seed`，校验 `TEST_RESULT`，聚合 `results_cocotb_p1.txt` |
| `rtl_checks/` | 参考模型 vs 真实 RTL 的 cocotb 交叉验证（`tmds_ref` vs `tmds_encoder.v`、`dvp.py` vs `soc_dvp_capture.sv`、`sccb_slave.py` vs `soc_sccb_wr.sv`，`make rtlcheck`） |

---

## 1. 在自己测试的 `run.py` / `test_*.py` 里使用

`cocotb_tools.runner` 会把**调用 `runner.test()` 时的 `sys.path`** 通过 `PYTHONPATH` 传给 cocotb 子进程，所以只需在 `run.py` 开头加：

```python
# p1_xxx/run.py
from pathlib import Path
import sys
HERE = Path(__file__).resolve().parent
COCOTB = HERE.parent
sys.path[:0] = [str(COCOTB / "lib"), str(HERE)]

from cocotb_tools.runner import get_runner

runner = get_runner("icarus")
build_dir = Path.home() / "sgm_sim" / "p1" / HERE.name / "sim_build"   # 必须 WSL 内部
runner.build(sources=[...], hdl_toplevel="tb_top", build_dir=build_dir,
             build_args=["-g2012"], timescale=("1ns", "1ps"), always=True)
runner.test(hdl_toplevel="tb_top", test_module="test_xxx", test_dir=str(HERE),
            build_dir=build_dir, seed=seed, timescale=("1ns", "1ps"),
            results_xml=str(HERE / "results.xml"), log_file=str(HERE / "run.log"))
```

* `test_dir=str(HERE)`：子进程 cwd 是测试目录，这样 `test_module` 才能被 import（默认是 build_dir，找不到测试）。
* `build_args=["-g2012"]`、`timescale=("1ns","1ps")`：否则 iverilog 解析 SV 失败或 `Timer(1,"ns")` 报精度错误。
* `build_dir` 用 `~/sgm_sim/...`（WSL ext4），不要指向 `/mnt/e`（9p 慢）。
* 测试模块里正常 `import axi_vip, golden as G, ...` 即可。

### P1 `TEST_RESULT` 约定

每个 `p1_xxx/run.py`：在 `cocotb/` 下用 `python3 p1_xxx/run.py` 运行，接受 `--seed N`；退出码 0/1；**stdout 最后一行**唯一：

```text
TEST_RESULT P1-0x PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=<dir>
```

`cycles` 填仿真时间（ns）即可（cocotb 2.1 `results.xml` 每个 `<testcase>` 的 `<property name="sim_time_stop">` 是 ns，可取最大值/总和）。完整日志在 `p1_xxx/run.log`（`runner.test(log_file=...)` 自动写）。`make p1` 调用 `lib/run_p1.py`（默认 seed **20261222**，可用 `--seed N` / `make p1 SEED=N` 覆盖）：按固定顺序跑 9 个目录，目录/run.py 缺失 → 该行 `MISSING`，退出码非 0 而打印 PASS → 强制 FAIL，无 `TEST_RESULT` 行 → 合成 FAIL；结果 9 行写入 `cocotb/results_cocotb_p1.txt`（带 UTC 时间戳、seed、summary、gate 结论）。`--tests p1_a,p1_b` 为部分运行，写 `results_cocotb_p1_partial.txt`（不动正式汇总）。

---

## 2. `axi_vip.py` — AXI4 / AXI-Lite VIP（cocotbext-axi 0.1.28）

**实测结论**：cocotbext-axi 0.1.28 的 `AxiBus/AxiRam/AxiMaster` 对 **256-bit 数据、32-bit WSTRB、30-bit 地址、8-bit ID** 原生可用（宽度由 DUT 信号自适应），无需 fallback 内存模型。`make p0` 的 `test_axi_ram_256bit_dut_master`（DUT 主口 → `AxiRam`，AWLEN=7/AWSIZE=5/INCR/ID=0x11，8 beat 写 + 8 beat 读回）与 `test_axi_master_and_axil_master`（cocotb `AxiMaster` 256-bit → DUT 从口；`AxiLiteMaster` → DUT CSR）全过（`p0_smoke/run.log`）。

```python
from axi_vip import attach_axi_ram, attach_axi_master, attach_axil_master, AxiMonitor

# DUT 是 AXI4 主口（cam_dma / pseudo_writer / lut_loader / display_fetch 等）
ram = attach_axi_ram(dut, dut.clk, "m_axi", reset=dut.rst_n, monitor=True)
#   -> cocotbext AxiRam（byte addressed）。默认 size=1 GiB（稀疏存储）；可传 mem=bytearray(...) 加速
ram.write(0x0084_B000, mask_bytes)         # 预置 CORR_L mask 平面
raw = bytes(ram.read(0x00B0_0000, 256))    # 读 PSEUDO 槽 0 的前 8 个 beat
mon = ram.axi_monitor                      # 仅 monitor=True 时存在
# mon.write_bursts: [{id, addr, len, size, burst, beats:[256-bit int...], strb:[int...], bid, bresp}, ...]
# mon.read_bursts : [{id, addr, len, size, burst, beats:[...], rid, rresp}, ...]
# mon.errors / mon.aw_count / mon.wbeat_count / mon.b_count / mon.ar_count / mon.rbeat_count
assert mon.errors == []

# DUT 是 AXI4 从口（P2 ddr3_std、axi_ram 等）
host = attach_axi_master(dut, dut.clk, "s_axi", reset=dut.rst_n)
await host.write(0x100, bytes(64))          # 64 B -> 2 个 256-bit beat 的 INCR burst
data = bytes(await host.read(0x100, 64))

# DUT 是 AXI-Lite 从口（寄存器接口）
axil = attach_axil_master(dut, dut.clk, "s_axil", reset=dut.rst_n)
await axil.write(0x00, (0xDEADBEEF).to_bytes(4, "little"))
u32 = int.from_bytes(await axil.read(0x00, 4), "little")
# host 还有 read_dword / write_words 等 cocotbext 便利方法
```

* `p0_smoke` 的 `test_axi_master_and_axil_master` 用 prefix 约定；`test_explicit_mapping_wiring` 用 `mapping={canonical: "s_axi_awid", ...}` 显式接线（AXI4 256-bit 写读 + AXI-Lite CSR 各一遍），两条路径都已实测通过。
* 所有工厂的 `reset_active_level=False`（默认）适合 SoC 的低有效 `rst_n`；`reset` 传信号（如 `dut.rst_n`）或不传。
* 默认按 `<prefix>_awid`、`<prefix>_wdata`、… 匹配（`AxiBus.from_prefix`）。端口名不同时传显式映射：
  `attach_axi_ram(dut, dut.clk, mapping={"awid": "m_awid", "awaddr": "m_awaddr", "awlen": "m_awlen", ...})`，
  canonical 名见 `axi_vip._AXI_MAPPING_KEYS`（AXI4：awid awaddr awlen awsize awburst awvalid awready, wdata wstrb wlast wvalid wready, bid bresp bvalid bready, arid araddr arlen arsize arburst arvalid arready, rid rdata rresp rlast rvalid rready；AXI-Lite 见 `_AXIL_MAPPING_KEYS`）。也可 `make_axi_bus(dut, prefix)` 自建 `AxiBus` 再 `AxiMaster/AxiRam(...)`。
* `AxiRam` 会 assert 非法 burst 参数（`0 < 2**awsize <= 32`、4 KiB 不越界、WLAST 与 AWLEN 匹配）。它**没有**反压/错误注入（BRESP 恒 OKAY）；需要 SLVERR/随机 ready 时在测试里自写从 BFM，或在 `AxiRam` 之外另接。`AxiMonitor` 只记录按序、单 outstanding 足够（P1 各模块主口均如此）；`beats` 是 256-bit 整数（小端字节序：`int.from_bytes(beat_bytes,'little')`）。
* `attach_axil_ram` / `attach_axi_ram` 返回对象带 `.axi_bus`；AxiRam 的字节读写在 `Memory` 里按字节寻址，地址就是逻辑字节地址。

---

## 3. `sccb_slave.py` — SCCB 从机模型

`soc_sccb_wr` 的 SCL/SDA 是**开漏使能**（`scl_oe`/`sda_oe`=1 拉低），从机必须在线电平上采样。在 cocotb 顶层 wrapper 里加：

```systemverilog
logic slave_sda_low = 1'b0;                       // cocotb 驱动：从机拉低 SDA
wire sda_line = (sda_oe | slave_sda_low) ? 1'b0 : 1'b1;
wire scl_line = scl_oe ? 1'b0 : 1'b1;              // soc_sccb_wr 不支持时钟拉伸
```

```python
from sccb_slave import SccbSlave, SccbSlaveModel

slave = SccbSlave(dut.scl_line, dut.sda_line, dut.slave_sda_low, addr=0x3C, ack=True)
cocotb.start_soon(slave.run())        # 或 slave.start()
...
assert slave.writes[0] == (0x3103, 0x11)          # 完全 ACK 的 4 字节写(reg16, data8)
t = slave.transactions[-1]                         # SccbTransaction: bytes, acks, stopped,
                                                   # repeated_start, start_time_ns, end_time_ns
```

* 采样语义：START = SCL 高时 SDA 下降；STOP = SCL 高时 SDA 上升；SCL 上升沿按 **MSB-first** 采样字节；第 8 位采完后若决定 ACK，则在随后 SCL 下降沿拉低 SDA 并保持到第 9 个 SCL 下降沿后释放；第 9 个上升沿检查 ACK（`ack_mismatches` 记录总线冲突/不符）。
* `ack` 行为：`addr` 7-bit（默认 0x3C → 写地址字节 0x78）；地址字节只在 `(byte & 0xFE)==(addr<<1)` 时 ACK（`model.ack_addr_check=False` 关闭）；地址未 ACK 后该事务后续字节也 NACK。
* 注入：`slave.model.ack = False`（全 NACK，可在运行中切换）；`nack_bytes = {k}`（每个事务的字节序号 k 注入 NACK，0=地址字节，之后字节序号仍继续计数）；`nack_txns = {i}`；`nack_next(n=1)`（接下来 n 个事务全 NACK）；`ack_fn = lambda txn_idx, byte_idx, byte: bool`。
* 记录：`transactions`（STOP 或下一个 START 时归档；未 STOP 的重复起始 `stopped=False, repeated_start=True`）；`writes`（仅全 ACK 的四字节写）；`attempted_writes`（含 NACK 的同样四字节写）；`scl_rise_times_ns`/`scl_periods_ns`，`scl_frequency_hz()` 取**中位周期**（跨事务 idle 的间隔较大，不参与）。`slave.model.clear_records()` 清空。
* cocotb wrapper 需要 `scl`/`sda` 是**线电平**信号（1=释放/高）；若只有 oe，请按上面 wrapper 生成 `scl_line/sda_line`。`SccbSlave.attach(dut, "scl_line", "sda_line", "slave_sda_low", addr=...)` 是属性名快捷方式。
* 限制：假设 SCL 不拉伸（soc_sccb_wr 如此）；不模拟模拟上升沿/滤波，按数字边沿。

---

## 4. `dvp.py` — DVP 源 / 图案 / 解码参考

```python
from dvp import DvpSource, make_frame, frame_beats, pulse_samples, frame_line_samples, decode_dvp_samples

frame = make_frame("random", seed=42)             # 640x480 RGB565，rows 列表；kind: random/solid/gradient/rows/checker/ramp
src = DvpSource(dut.pclk, dut.vref, dut.href, dut.din)   # 在 pclk 下降沿改信号，上升沿被 DUT 采样
await src.send_frames([None] * 10 + [frame], trailing_vref=True)   # 10 个预热空帧 + 1 个有效帧 + 收尾 vref 脉冲
# 或逐帧： await src.send_frame(frame)  # 先脉冲 vref（开始此帧）再送行；None 只发脉冲
#         await src.pulse_vref()       # 结束上一帧（触发 EOF）并开始空帧
# 异常注入（每帧参数）：
await src.send_frame(frame, line_lengths={0: 20})     # 短行/长行（超出 row 长度时循环取像素）
await src.send_frame(frame, missing_lines={1})        # 缺行
await src.send_frame(frame, max_lines=100)            # 只发前 100 行，随后自己 pulse_vref() 制造早 vref
```

* 语义（同 `soc_dvp_capture.sv`）：vref **上升沿**=帧边界：结束上一帧（EOF）、开始下一帧（达到 `WARMUP_FRAMES` 后 SOF）；`send_frame(frame)` 先发一个 vref 脉冲（该脉冲开始本帧）再发行数据，因此配合 `trailing_vref=True` 或末尾 `pulse_vref()` 才会产出最后一帧的 EOF。周期默认 `vref_cycles=4`、`vblank_cycles=4`、`hblank_cycles=2`。
* 字节序：每像素 2 字节，先高 8 位后低 8 位；16 像素/256-bit beat，`pixel0` 在 `[15:0]`；640×480 帧 `frame_beats(frame)` 得到 19200 个 256-bit int。
* `decode_dvp_samples(samples, warmup_frames=10, wfull=None)`：对逐 pclk 的 `(vref, href, din)` 列表运行 RTL 等价的捕获模型，返回 `sof/beat/eof` 事件 dict：`{"type":"sof","seq":N}`、`{"type":"beat","data":256-bit int,"pixels":[16 个 RGB565]}`、`{"type":"eof","pix":..,"lines":..,"beats":..,"err":0/1}`；`entries_to_words(entries)` 转成 FIFO 264-bit 字 `{tag[7:0],data}`（tag 1=SOF, 2=EOF；EOF: err=[59:52], beats=[51:36], lines=[35:20], pix=[19:0]）。selftest 用它与 `pulse_samples`/`frame_line_samples` 验证正常帧 + 短行/长行/缺行/早 vref/奇数像素/溢出注入。
* `DvpSource.finish()` 把引脚拉回 idle（可选）。

---

## 5. `uart.py` — 115200 8N1 驱动 / 监视 / 行解析

```python
from uart import UartHost, UartMonitor, LineParser

host = UartHost(dut.rxd, baud=115200)                # Timer 模式：Tbit = 1e9/115200 = 8680.5556 ns
# host = UartHost(dut.rxd, clock=dut.clk, clks_per_bit=234)   # 27 MHz 下 DUT DIV=round(27e6/115200)=234
# host = UartHost(dut.rxd, clock=dut.clk, clks_per_bit=868)   # 100 MHz 下 DIV=868
mon = UartMonitor(dut.txd, baud=115200)
cocotb.start_soon(mon.run())                          # 或 mon.start()

await host.send(b"PING\r\n")                          # 或 await host.send_line("VERSION?")（自动加 \r\n）
line  = await mon.get_line(timeout_ns=2_000_000)      # 超时返回 None；按顺序消费；去掉行尾 \r\n
line  = await mon.expect_line("OK PONG", timeout_ns=2_000_000)   # 不等→AssertionError
line  = await mon.wait_line("OK STATS", timeout_ns=2_000_000)    # 前缀匹配或 predicate；跳过不匹配的
line  = await mon.expect_line_regex(r"^\$STAT ", timeout_ns=...)
assert b"OK PONG\r\n" in mon.raw_lines                # raw_lines 保留原始终止符
```

* `UartHost`：`send_byte(value, stop_bits=1, stop_level=1)`；`send_bad_frame(value)`（stop=0 帧错）；`send(data|str)`；`send_line(text, eol="\r\n")`；`idle(bits=1.0)`；`sent_bytes`。数据位 LSB-first；空闲=1。clock 模式每 bit 走 `clks_per_bit` 个上升沿（float 时用小数累加保持平均波特率）；timer 模式与 DUT 时钟无关。推荐 clock 模式并填 DUT 实际 `DIV`，可避免 DUT 取整分频带来的 ~0.16% 偏差。
* `UartMonitor`：在 `FallingEdge(rxd)` 后等 `Tbit/2` 采起始位中点、再每 `Tbit` 采 8 个数据位与停止位；停止位非 1 记入 `framing_errors`（字节仍在 `bytes`，但 `good_bytes` 不含）；`glitches` 是因起始位中点回到 1 被丢弃的次数。`lines`/`raw_lines` 来自 `LineParser`（`\n` 结束，去掉一个尾部 `\r`）；`clear()` 清空。单 consumer，按行消费。
* 纯函数：`encode_uart_byte(v, stop_bits=1, stop_level=1)` → 电平列表 `[start, d0..d7, stop...]`；`decode_uart_bits(bits)` → `(value, framing_ok)`；`LineParser().feed(bytes|int)`。
* 限制：只做数字位级 8N1（无校验/流控/硬件流控）；monitor 是 Timer 采样，不直接读 DUT 时钟计数；DUT 波特率严重偏离时采样会失败（这是期望的）。

---

## 6. `tmds_ref.py` — TMDS 编码参考（与 RTL 逐拍一致）

```python
from tmds_ref import TmdsEncoder, control_token, CTRL_TOKENS, rgb565_to_rgb888

model = TmdsEncoder()                # 内部状态=0（与 RTL 复位后经过 3 拍 idle 的状态一致）
# 每个 pix_clk 上升沿前取 (din, c0, c1, de, rstn)；上升沿后：
exp = model.step(din, c0, c1, de, rstn)       # 返回 10-bit dout，同时更新 cnt/流水状态
assert int(dut.dout.value) == exp
```

* 逐拍镜像 `tmds_encoder.v` 的 3 级流水：`din/c0/c1/de` 进入后第 3 个时钟沿出现在 `dout`。`rstn` 低有效，只清 `dout=0` 和 `cnt=0`（RTL 中流水寄存器不复位；模型初始为 0，等价于复位期间保持 3 拍 de=0/din=0）。`cnt` 是 5-bit signed 回绕（-16..15），blank（de_reg=0）时清零。
* 控制期 `de=0`：token 选择 `{c1,c0}` = 00→`0x354`、01→`0x0AB`、10→`0x154`、11→`0x2AB`（`control_token(c0,c1)`）。`rgb2tmds.v` 中 c0=HSYNC、c1=VSYNC，仅 channel 0 携带同步；channel 1/2 的 c0=c1=0。数据期：`pdataout[2]=vid_pdata[23:16](R)`、`[1]=G`、`[0]=B`，`pvde` 三通道相同。
* `rgb565_to_rgb888(px)` → `0xRRGGBB`，零扩展 `R8={R5,000}, G8={G6,00}, B8={B5,000}`（`rgb565_unpack/pack` 在 `golden.py`）。
* **实测**：`make rtlcheck` 用真实 `hw/soc/rtl/tmds_encoder.v` 跑 20,016 拍随机 `(din,c0,c1,de,rstn)`，每个上升沿与模型 bit-exact（data=16827, blank=3189, cnt_range=[-8,8]），见 `lib/rtl_checks/run_rtl.log`。
* 说明：单个 TMDS 数据符号的 1/0 差可以是 ±2/±4/±6（例如 byte 0x01）；DC 平衡是流级别由 cnt 维持，不要对单符号断言 ≤2；`run_disparity(sym)=2*ones-10` 可用于统计。
* P1-08 若直接例化 `tmds_encoder.v`：注意它内部 `` `define UD #1 ``，时钟沿后至少等 1 ns 再采 `dout`（`make rtlcheck` 等 2 ns）。若只验证到 `rgb2tmds` 的 `pdataoutraw[i]`，那正是 `tmds_encoder` 的 `dout`。

---

## 7. `jet32.py` / `crc32.py`

```python
from jet32 import JET32, jet_rgb, disparity_index
jet_rgb(0) == 0x0010; jet_rgb(31) == 0x8000
d = disparity_index(disp_final)       # min((disp_final + 8) >> 4, 31)；disp_final = word[63:48]

from crc32 import crc32, crc32_register, crc32_final
crc32(b"123456789") == 0xCBF43926
crc32(bytes(614400)) == 0xC656B350    # identity LUT（与 soc_lut_preload_src.sv 头部字段一致）
# 头 CRC：crc32(header[0:60]) == u32 LE @0x3C == 0x80D5C876（identity 头）
```

* `jet32.py`：表与 `soc_pseudo_writer.sv` 的 `jet_rgb()` 逐项一致（selftest 直接解析 RTL 源码交叉核对；RTL d=0..30 显式 case，31 走 default 0x8000）。`jet_rgb` 对越界索引抛 `ValueError`（RTL 的 default 只对 X/Z 可达）；`jet_rgb_or_invalid` 返回 0x0000。`disparity_index` 用于 `disp_final` 无符号 16 位；`disp_final_from_d(d)=d*16` 便于造数。
* `crc32.py`：标准反射 CRC-32（`zlib.crc32` 同值）。`crc32_register(data, crc=0xFFFFFFFF)` 返回未 final XOR 的寄存器值（镜像 RTL 的 `crc_hdr/crc_data`），`crc32_final(reg)=reg^0xFFFFFFFF`。`crc32(..., crc=prev)` 支持增量（参数是已 final 的值，像 zlib 一样）。`soc_lut_loader` 的头字段就在 offset 0x3C（LE）存 `crc32(header[0:60])`；LUT 字段是 `crc32(lut_bytes)`。

---

## 8. `golden.py` — 镜像 / 期望值 / 导出

常量（与 SOC_SPEC §6/§9 一致）：`RAW_CAM0_BASE=0`, `RAW_CAM1_BASE=0x0040_0000`, `RAW_SLOT_STRIDE=0x0010_0000` (4 slots, payload `0x9_6000`=614400 B), `CORR_L_BASE=0x0080_0000`, `CORR_R_BASE=0x0088_0000`, `MASK_OFFSET=0x4B000`, `GRAY_BYTES=307200`, `MASK_BYTES=38400`, `LUT_L_BASE=0x0090_0000`, `LUT_R_BASE=0x00A0_0000`, `LUT_BYTES=614400`, `PSEUDO_BASE=0x00B0_0000`, `PSEUDO_SLOT_STRIDE=0x10_0000` (3 slots), `FLASH_HDR_ADDR=0x0100_0000`, `FLASH_LUT_L_ADDR=0x0100_1000`, `FLASH_LUT_R_ADDR=0x0109_7000`, `BEAT_BYTES=32`, `BEATS_PER_ROW=40`, `BEATS_PER_FRAME=19200`, `CORR_GRAY_BEATS=9600`, `CORR_MASK_BEATS=1200`。

### RAW（RGB565 640×480）
```python
raw_frame_bytes(pixels_or_rows_or_bytes) -> bytes(614400)   # LE，每像素 2 B，行优先
raw_frame_beats(pixels) -> list[int] 19200 个 256-bit      # 16 px/beat，pixel0 在 [15:0]
unpack_raw_beats(beats) -> 307200 pixels ; unpack_raw_bytes(data) -> pixels
```

### CORR（灰度高 8-bit + mask 位图）
```python
valid = lambda x, y: ...                       # 也可传 rows / flat bool 列表(307200) / mask bytes(38400)
mask_bytes = corr_mask_bytes(valid)            # 38400 B：bit p 在 byte p>>3 的 bit p&7（p=y*640+x）
gray_beats = corr_gray_beats(gray)             # 9600 beats，32 px/beat，pixel0 在 bits[7:0]
mask_beats = corr_mask_beats(valid)            # 1200 beats：bit p 在 beat p>>8 的 bit p&255
mask_bit(mask_bytes, x, y) -> bool             # 越界读 0
```

### PSEUDO（期望像素）
```python
words = pseudo_result_words("oldtb"|"random"|"clamp", seed=0)  # 307200 个 64-bit：disp_final=[63:48], vfilled=[41]
lmask, rmask = pseudo_masks("oldtb"|"random", seed=0)           # 两片 mask-plane bytes（38400 B 各）
exp = pseudo_expected_pixels(words, lmask, rmask)              # 307200 RGB565（严格 RTL 语义，无效=0）
beats = pseudo_frame_beats(exp)                # 19200 beats
```
语义：`disp_final=word[63:48]`、`valid_filled=word[41]`、`d_raw=(disp_final+8)>>4`、`d=min(d_raw,31)`、`valid = valid_filled && Lmask(x,y) && x>=d && Rmask(x-d,y)`、`px=valid ? JET32[d] : 0x0000`；`Rmask` 的 `x-d` 越界读 0。`"oldtb"` 与旧 `tb_pseudo_writer.sv` 的 `d=(x+y)%32 / vfilled=((x*3+y)%11!=0)` 及 mask 图案一致；`"clamp"` 在每行末尾 x%32>=28 造 `disp_final=0x3FF` 覆盖 `d=31` clamp。

### LUT 镜像 + 参数头
```python
img = build_lut_image(seed=1)                  # left/right 随机；无 seed 且 left/right=None -> identity（全零）
img = build_lut_image(left_bytes, right_bytes) # 显式数据
img = build_lut_image(seed=1, header_overrides={"magic": b"XGLT"})   # 坏头负向用例
img.header, img.left, img.right                # 64 B / 614400 B / 614400 B
img.fields        # dict: magic, version, header_size, width, height, lut_format, reserved0,
                  #       left_offset, left_size, left_crc32, right_offset, right_size, right_crc32, reserved, header_crc32
img.header_ok(); img.data_ok(); img.left_crc; img.right_crc; img.header_crc_computed
img.flash_byte(addr); img.flash_read(addr, n); img.flash_chunks; img.lut_beats() -> (left_beats, right_beats)
build_lut_header(left_crc, right_crc, **overrides) -> 64 B   # overrides 同名参数：magic, version, header_size,
    # width, height, lut_format, reserved0, left_offset, left_size, left_crc, right_offset, right_size,
    # right_crc, reserved(20 B), header_crc(默认自动算)
```
* 默认 identity 头与 `soc_lut_preload_src.sv` 中硬编码的 64 字节**逐字节相同**（selftest 断言）。头字段：magic `"SGLT"`@0x00、version=1@0x04、header_size=64@0x06、640@0x08、480@0x0A、fmt=1@0x0C、reserved0=0@0x0E、left_offset=0x01001000@0x10、left_size=0x96000@0x14、left_crc32@0x18、right_offset=0x01097000@0x1C、right_size@0x20、right_crc32@0x24、reserved 20 B@0x28..0x3B、header_crc32@0x3C = CRC32(header[0:60])。
* 负向构造：`header_overrides` 可改任意字段；`build_lut_image(seed=1, header_overrides={"left_crc": 0xDEADBEEF})` 得到 header 自洽但 LUT 数据 CRC 不符的镜像。也可 `img.header` 修改后自己重算/不重算头 CRC。
* 用于仿真 `fl_addr/fl_data` 的 flash 源：直接 `img.flash_byte(addr)`（地址空洞读 0，行为同 `soc_lut_preload_src`）或按 `img.flash_chunks` 建 dict；P1-06 也可用 `soc_lut_preload_src` 测 identity。

### 显示（SOC_SPEC §11.2）
```python
from golden import DISPLAY_REGIONS, display_expected_pixel
DISPLAY_REGIONS = {"raw_l": (160,32,640,480), "raw_r": (1120,32,640,480), "pseudo": (160,562,640,480)}
px = display_expected_pixel(x, y, raw_l=frame_l, raw_r=frame_r, pseudo=frame_p,
                            valid_l=True, valid_r=True, valid_p=True)   # 区域外/valid=0/帧 None → 0
rgb565_to_rgb888(px) -> 0xRRGGBB ; rgb565_pack(r,g,b) ; rgb565_unpack(px)
```

### `.mem` 导出与 CLI
```python
write_memh(path, words, width=256)   # 每行一个补零十六进制字（$readmemh 兼容）；read_memh(path)
# 命令行（离线生成 P3/P4 共用镜像集）：
python3 lib/golden.py --out DIR --seed 1
# 生成: raw_l.mem/raw_l.bin raw_r.mem/raw_r.bin corr_l_gray.mem corr_l_mask.mem corr_r_gray.mem corr_r_mask.mem
#       pseudo_result_words.mem(64-bit) pseudo_expected.mem pseudo_expected.bin
#       lut_header.bin lut_left.bin lut_right.bin lut_left.mem lut_right.mem manifest.json
```
`export_golden_set(outdir, seed)` 返回 manifest（各镜像 CRC32、有效像素数、文件列表等），selftest 会完整导出一次并回读核对。

---

## 9. 自检 / 实证（真实运行）

```bash
# WSL
cd "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cocotb"
python3 lib/selftest.py            # 或 make selftest（同时写 lib/SELFTEST.log）
make p0                            # p0_smoke, 输出 TEST_RESULT P0 PASS ...
make rtlcheck                      # tmds_ref vs tmds_encoder.v -> lib/rtl_checks/run_rtl.log
```

结果（详见 `lib/SELFTEST.log`、`p0_smoke/run.log`、`lib/rtl_checks/run_rtl.log`）：

| 项 | 结果 | 证据 |
|---|---|---|
| 纯 Python selftest | **11/11 PASS**（crc32, jet32, tmds_ref, uart, sccb_slave, dvp, golden 4 组, axi_vip surface） | `lib/SELFTEST.log` |
| `make p0`（cocotb 2.1.0 + iverilog 12.0 + cocotbext-axi 0.1.28，5 个 testcase） | **PASS 5/5**（env import、clock/reset/counter/Timer、256-bit AxiRam 写+读回、256-bit AxiMaster + AxiLiteMaster、显式 mapping 接线） | `p0_smoke/run.log`（sim 1683 ns） |
| `make rtlcheck`（3 项，真实 RTL 源码） | **PASS 3/3**：① `tmds_ref` vs `tmds_encoder.v` 20,016 拍逐拍 bit-exact（data=16827/blank=3189，cnt∈[-8,8]，sim 200162 ns）；② `DvpSource`+`decode_dvp_samples` vs `soc_dvp_capture.sv`：10 预热+2 帧(32×4) → 21 个 FIFO 条目逐位相同（sim 9577 ns）；③ `SccbSlave` vs `soc_sccb_wr.sv`（TICK_DIV=4 加速）：4 笔事务 good/NACK/good 全匹配、`dut.nack` 正确、SCL 6.25 MHz（sim 25361 ns） | `lib/rtl_checks/run_rtl.log` + `run_{tmds,dvp,sccb}.log` |

已知限制/说明：
* `AxiRam` 没有错误注入/背压（BRESP 恒 0）；需要 SLVERR/DECERR 或随机反压的用例请自写从 BFM（P1-05 的 err 用例、P2 错误注入）。
* `AxiMonitor` 面向按序响应、单 outstanding 的主口（P1 模块均满足）；多 ID 乱序需要扩展。
* 仿真里 iverilog 会给 `function`/常量选择告警（如 `always_comb` 常量选择 "sorry: constant selects..."），不影响功能；`tmds_encoder.v` 的 `#1` 延时意味着在时钟沿后至少等 1 ns（p0 rtlcheck 用 2 ns）再采 `dout`。
* `dvp.py` 是 DVP 源 + RTL 等价捕获解码参考；实际 P1-02 的 FIFO/异步读出仍由测试 TB 负责。
* `uart.py` 的 monitor 基于 Timer 中点采样，DUT 若用整数 DIV 与标称 115200 有 ~0.2% 偏差仍安全（10 bit 漂移 <2% 位宽）；优先用 clock 模式填真实 `DIV`。
* `sccb_slave.py` 假设 SCL 无拉伸（soc_sccb_wr 符合）；空闲期 SCL 保持高会产生较大 `scl_periods_ns`，所以频率用中位数。
* `golden.pseudo_result_words("clamp")` 的 `d>31` 覆盖行为仅用于 clamp 回归；DUT 的 disp_final 是 16-bit，正常 P1-05 用 `"oldtb"`/`"random"` 即可。
