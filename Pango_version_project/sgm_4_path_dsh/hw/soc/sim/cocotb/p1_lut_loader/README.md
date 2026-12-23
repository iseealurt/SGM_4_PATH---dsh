# P1-06 `soc_lut_loader` + `soc_lut_preload_src` cocotb 验证（A3）

cocotb 2.1.0 + Icarus Verilog 12.0（仅 cocotb + iverilog；无 Verilator/SV TB；未改 RTL）。

## 运行

```bash
cd hw/soc/sim/cocotb                        # 仓库内 cocotb/ 目录
python3 p1_lut_loader/run.py                # 默认 seed=20261222（两套构建/两模块，实测约 5 min）
python3 p1_lut_loader/run.py --seed 1
python3 p1_lut_loader/run.py --testcase test_bad_headers   # 可选：只跑 loader 模块某个用例（调试；preload 仍会跑）
```

- 退出码 0=PASS，1=FAIL；stdout 最后一行：
  `TEST_RESULT P1-06 PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=p1_lut_loader`
  （`cycles` = 两次仿真 `SIM_END_NS` 之和，即 loader 仿真总时长 ns + preload 仿真总时长 ns）。
- `run.log`：本目录完整运行日志（OS 级 fd tee，含 cocotb/vvp 子进程输出与全部 `CHECK ... PASS/FAIL`）。
- 构建目录（WSL 内部）：`~/sgm_sim/p1/p1_lut_loader/sim_build`（toplevel `soc_lut_loader`，直接驱动 fl_*）
  与 `~/sgm_sim/p1/p1_lut_loader/sim_build_preload`（toplevel `preload_tb_top`，loader+preload_src 例化）；
  RTL 源文件先拷入各 `build_dir/sources`。
- 文件：`run.py`、`lut_common.py`（CRC32/header/flash 镜像/256-bit AXI 写从机/地址序列检查）、
  `test_lut_loader.py`（3 个用例：好镜像、坏头矩阵、坏数据/BRESP）、`test_lut_preload.py`（preload 路径）、
  `preload_tb_top.sv`（仅例化 `soc_lut_loader` + `soc_lut_preload_src` 的纯连线包装，无测试逻辑）、`README.md`、`run.log`。

## 激励与检查

- **头格式**（64 B 小端，`build_header`）：magic `"SGLT"`、version=1、header_size=64、640×480、format=1(Q4.3)、
  reserved0=0、left_off=0x0100_1000、left_size=614400、left_crc32、right_off=0x0109_7000、right_size=614400、right_crc32、
  reserved[40:60]=0、header_crc32=`crc32(header[0:60])`（反射 0xEDB88320、init/final 0xFFFFFFFF）。
- **虚拟 flash 镜像**：64 B 头 + 两块 614400 B LUT（随机或全零），`0x01000000..0x0122CFFF` 连续 `bytearray`；
  flash 从机在下降沿按 `fl_req` 驱动 `fl_valid=1, fl_data=img[fl_addr]`（直接驱动路径），并逐字节核对
  `fl_addr` 走完 `头64B → 0x01001000 LUT_L 614400B → 0x01097000 LUT_R 614400B`（1,228,864 字节、0 地址错）。
- **AXI 写从机**（`AxiWriteSlave`，Python 逐下降沿，256-bit 稀疏内存）：AW → 16 拍 W（WLAST 第 16 拍）→ B；
  记录 burst 地址/长度/尺寸/burst/ID、WSTRB/WLAST 错误、W 拍数、写入字集合，支持 BRESP 错误注入。
- **检查**：header 字段与 header_crc32、两路 LUT CRC 以标准 CRC32 重算；内存 38400 个字逐字节与两镜像相等；
  burst/AWLEN=15/AWSIZE=5/INCR/AWID=0x71/地址连续无越界（1200×`0x900000+i*512` + 1200×`0xA00000+i*512`）；
  地址 32B 对齐、4KB 不跨；stray write=0；`lut_valid/lut_err_hdr/lut_err_crc/done/busy` 时序结果。
- **公共库交叉校验**：本地 CRC32 golden 与 `cocotb/lib/crc32.py`（A1）对 header/两路随机 LUT/全零 LUT 比对一致
  （`golden_consistent_with_cocotb_lib_crc32`）。
- **preload 路径**：`preload_tb_top.sv` 把 `soc_lut_loader.fl_*` 接到 `soc_lut_preload_src`（`fl_valid=fl_req`）；
  Python golden 内置 preload 头 64 B（与 RTL 中 `hdr_byte` 一致，先校验 `build_header(crc32(zeros),crc32(zeros)) == PRELOAD_HDR`），
  LUT 为全零恒等镜像；检查 `lut_valid=1`、errs=0、2400 burst/38400 W beat/地址连续、38400 字全 0 且无遗漏/越界、
  flash 地址序列 1,228,864 字节全对。

## 覆盖对照（§5 P1-06 Acceptance）

| 验收点 | CHECK（run.log 中均 PASS） |
|---|---|
| 好镜像：`lut_valid=1, lut_err_hdr=0, lut_err_crc=0, done=1, busy=0` | `good_done`, `good_lut_valid`, `good_no_hdr_err`, `good_no_crc_err`, `good_busy_low` |
| 内存整块与 LUT_L/LUT_R 随机镜像逐字节相等、无越界写 | `good_memory_byte_exact word_mismatches=0 stray_writes=0` |
| 2400 burst / 38400 W beat / AWLEN=15 / AWSIZE=5 / INCR / AWID=0x71 / WSTRB 全 1 / WLAST 模式 / 地址连续 / 4KB / 32B 对齐 | `good_burst_count`, `good_wbeat_count`, `good_awlen15`, `good_awsize5`, `good_awburst_incr`, `good_awid`, `good_wstrb_all`, `good_wlast_pattern`, `good_addr_continuous`, `good_4k_boundary`, `good_addr_align32` |
| flash 读地址序列（头 64B、LUT_L、LUT_R 顺序与地址） | `good_flash_seq bytes=1228864 addr_errors=0` |
| 坏头 13 种：magic / version / header_size / width / height / format / rsv0 / offset_l / size_l / offset_r / size_r / reserved / header_crc32 → `lut_err_hdr=1, done=1, lut_valid=0, lut_err_crc=0`，0 写、仅读 64 B 头 | `hdr_magic` … `hdr_header_crc32`（每条 `bursts=0 wbeats=0 bytes=64`），`hdr_err_sticky_until_reset` |
| 坏 LUT 数据 CRC（LUT_L 翻转 1 bit）→ `lut_err_crc=1, lut_valid=0, lut_err_hdr=0`，只写完 eye0 1200 burst 后停 | `crc_bad_lut_l_data cycles=636066 bursts=1200 wbeats=19200` |
| 坏 LUT 数据 CRC（LUT_R 末字节翻转）→ 2400 burst 后 `lut_err_crc=1, lut_valid=0` | `crc_bad_lut_r_data cycles=1272066 bursts=2400 wbeats=38400` |
| 数据正常但头里期望 CRC_L 错 → eye0 后 `lut_err_crc=1, lut_valid=0` | `crc_bad_expected_l bursts=1200` |
| AXI 写响应非 OKAY（第 20 个 burst BRESP=SLVERR）→ `lut_err_crc=1, done=1, lut_valid=0`，恰 21 burst 后停 | `axi_bresp_slverr bursts=21` |
| 复位清 sticky err/done | `reset_clears_sticky`（`hdr_err_sticky_until_reset` 同） |
| preload 源路径：identity LUT 全零 + preload 头 → `lut_valid=1`，内存全 0、2400 burst、地址/格式/序列正确 | `preload_header_golden_match`, `preload_done`, `preload_lut_valid`, `preload_no_hdr_err`, `preload_no_crc_err`, `preload_busy_low`, `preload_flash_seq`, `preload_burst_count`, `preload_wbeat_count`, `preload_axi_format`, `preload_memory_identity` |
| 本地 CRC32 golden 与公共库一致 | `golden_consistent_with_cocotb_lib_crc32` |

## LIMITATION / 备注

- **耗时**：直接驱动路径好镜像 1,272,066 周期（≈10.2 ms 仿真）；坏 LUT_L 636,066 周期；坏 LUT_R 1,272,066 周期；
  preload 1,272,066 周期；最终 run 实测 `wall_s=309.33`（≈5.2 min，含编译；主机有其他 P1 仿真并发时曾达 407 s）。
  仍在 10 min 限内；`cycles=40804640` = loader(30,628,036 ns) + preload(10,176,604 ns)。未缩短 614400 B / 2400 burst 规模。
- 坏头矩阵每个只跑 66 周期（仅读 64 B 头后立即报错），13 个小运行合计 < 0.1 s。
- `preload_tb_top.sv` 是纯连线包装（为在同一 cocotb 仿真里例化 loader + preload 源），不是 SV TB；
  无任何测试逻辑（所有检查在 `test_lut_preload.py`）。
- 编译 `soc_lut_preload_src.sv` 时 Icarus 会打印一条已知 `sorry: constant selects in always_* processes are not
  currently supported (all bits will be included)` 警告（旧 TB 同样存在），不影响功能（preload 路径全数通过）。
- 未覆盖：`fl_valid` 间歇断流（背压）场景；`start` 在 done=1 后再次拉高被忽略（`start && !done`）仅由结构检查未单独断言；
  真实 QSPI 源尚未实现（RTL 注释亦如此）。
- 未发现 P1-06 的疑似 RTL bug。
