# P1-05 `soc_pseudo_writer` cocotb 验证（A3）

cocotb 2.1.0 + Icarus Verilog 12.0（仅 cocotb + iverilog；无 Verilator/SV TB；未改 RTL）。

## 运行

```bash
cd hw/soc/sim/cocotb                        # 仓库内 cocotb/ 目录
python3 p1_pseudo_writer/run.py             # 默认 seed=20261222（完整帧 + 错误注入，约 75 s）
python3 p1_pseudo_writer/run.py --seed 1
python3 p1_pseudo_writer/run.py --testcase test_axi_error_injection   # 可选：只跑一个用例（调试，约 1 s）
```

- 退出码 0=PASS，1=FAIL；stdout 最后一行：
  `TEST_RESULT P1-05 PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=p1_pseudo_writer`
  （`cycles` = 本次仿真累计时长 ns；由测试末尾 `SIM_END_NS` 统计）。
- `run.log`：本目录完整运行日志（OS 级 fd tee，含 cocotb/vvp 子进程输出与全部 `CHECK ... PASS/FAIL`）。
- 构建目录：`~/sgm_sim/p1/p1_pseudo_writer/sim_build`（WSL 内部；源文件先拷入 `sim_build/sources`）。
- 文件：`run.py`、`pseudo_common.py`（JET32/d 映射/AXI 从机/期望地址表）、`test_pseudo_writer.py`、`README.md`、`run.log`。

## 激励与检查

- **mask 位图**：Python AXI 内存模型预置 CORR_L/CORR_R 的 mask 区
  （`CORR_x_BASE + 0x4B000`，80 B/行 = 1200 个 256-bit 字/眼；bit p = byte p>>3 的 bit p&7，p=y*640+x）。
  偶数行随机、奇数行再异或固定模式（奇偶行图案不同）；另有特制行（y∈{0,1,2,3,476,477}）把 R mask 的
  `x∈[609..639]` 置 1 并安排 d 使 `x-d` 恰好覆盖 609..639（旧 `mr_win[639:0]` 截断 bug 回归）。
- **结果流**：307200 个 64-bit 字（光栅序），每像素：
  * 偶数行：结构化 `d=(x+y)%32`、`disp_final=d*16`、`valid_filled=((x*3+y)%11!=0)`（对应旧 TB golden）；
  * 特制行：`d∈{0,1}` 精确覆盖 `x-d∈[609..639]`；
  * 奇数行：随机 d、随机 `disp_final=d*16+off`（覆盖 `(disp+8)>>4` 舍入）、`0xFFFF`（d 饱和 31）、
    边界值 487/488（d_raw 30/31 边界）、随机 `valid_filled`；忽略位（[47:42],[40:0]）填随机值验证被忽略。
- **Python golden**（`pseudo_common.py`，独立实现）：
  `d_raw=(disp_final+8)>>4, d=min(d_raw,31)`；`valid = filled && Lmask[x] && x>=d && Rmask[x-d]`；
  有效像素取 JET32 RGB565 表（32 项，从 RTL `jet_rgb`/SOC_SPEC 附录 A 抄录），否则 `16'h0000`。
  另与公共库 `cocotb/lib/jet32.py` 交叉校验（`golden_consistent_with_cocotb_lib_jet32`，表项 + disparity_index）。
- **AXI4 从机**（`PseudoAxiSlave`，Python 逐下降沿，256-bit 稀疏内存）：单拍读（ARLEN=0）返回 mask 字；
  写：AW → 8 拍 W（WLAST 第 8 拍）→ B。记录每笔 AR/AW 地址与属性、W 拍数、WSTRB/WLAST 错误。
- **期望地址**：读 = 每行 6 拍：`MASK_BASE_L/R + ((y*80)&~31) + mi*32`（奇偶行 0/128-bit 行移位）；
  写 = `pseudo_base + (y*40 + j*8)*32`（每行 5 个 8-beat burst，128 px/burst，16 px/beat，pixel0 在 beat LSB）。
  `pseudo_base` 用非默认值 `0x00B24000` 以验证来自输入端口。
- **整帧比对**（`frame_pixel_exact`）：307200 像素逐像素对照 golden 后按 16 px/beat 打包，与内存中全部
  19200 个 256-bit 字逐 bit 比对（0 mismatch）；并检查无越界写、地址序列/数量/格式、4KB 边界、WSTRB 全 1、WLAST 模式。

## 覆盖对照（§5 P1-05 Acceptance）

| 验收点 | CHECK（run.log 中均 PASS） |
|---|---|
| 整帧 307200 像素 bit-exact（19200 字全等） | `frame_pixel_exact bad_words=0 written=19200 extra=0` |
| 结果流消费 307200 词、r_pop 计数、busy/done 脉冲 | `done_pulse_seen`, `busy_seen_during_run`, `busy_low_after_done`, `r_pop_count_307200 pops=307200`, `done_returns_low` |
| d = min(31,(disp+8)>>4) 舍入/饱和、全部 32 个 d 值、valid/无效混合 | `frame_jet32_all_d_covered distinct_d=32`, `frame_d_saturation_covered`, `frame_pixel_valid_and_zero_mix` |
| mask 读 6 beat/行、奇偶行移位：2880 AR beat，AR 地址序列精确 | `frame_ar_count_2880`, `frame_ar_addr_seq bad=0`, `frame_ar_format`（ARLEN=0/ARSIZE=5/INCR/ARID=0x41） |
| 写 burst：2400 个 AW、AWLEN=7/AWSIZE=5/INCR/AWID=0x41、地址序列、19200 W beat、WSTRB 全 1、WLAST 第 8 拍、4KB 不越界 | `frame_aw_count_2400`, `frame_aw_addr_seq`, `frame_aw_format`, `frame_wbeat_count_19200`, `frame_wstrb_all`, `frame_wlast_pattern`, `frame_aw_4k_boundary` |
| 16 px/beat LSB 先的像素打包 | 由 `frame_pixel_exact` 逐 bit 比对间接验证（golden 按 `pixel k << 16k` 打包） |
| mr_win 高位回归：x−d ∈ [609..639] 全部索引被有效命中 | `frame_mr_win_high_d_indices hit_indices=31/31 candidates=1632` |
| 空闲无额外活动 | `no_activity_after_done` |
| 错误注入：RRESP=SLVERR → err=1/busy=0/done=0/停（读 #2 后不再读、不写） | `rresp_slverr reads=3 bursts=0 wbeats=0` |
| RLAST=0（RRESP=OKAY）→ 同样 err | `rlast_low reads=1 bursts=0` |
| BRESP=SLVERR（写 burst #1）→ err=1/停；恰 2 burst、16 W beat、6 次 mask 读 | `bresp_slverr cycles=568 err=1 bursts=2 wbeats=16 reads=6 bresp=2` |
| 行中读错误（读 #10，第 1 行 mi=4）→ 之前第 0 行 5 个 burst 已写，之后停止 | `rresp_decerr_midrow reads=11 bursts=5 wbeats=40` |
| 错误后复位清 err/busy/done | `reset_clears_err` |
| golden 与公共库一致 | `golden_consistent_with_cocotb_lib_jet32` |

`err` 语义按 RTL：`P_ERR` 置 `err=1, busy=0`，**不发 `done`**（旧 TB 也以 `!done && !err` 判结束）；成功完成才发单拍 `done`。

## LIMITATION / 备注

- **耗时**：整帧 658562 个 8 ns 周期（≈5.27 ms 仿真时长），Icarus+cocotb 下逐下降沿 Python AXI 从机/结果流驱动
  实测整帧 60–72 s（整目录 run 约 62–74 s，视主机并发负载），在 10 min 限内，未缩短帧、未使用 Verilator/SV TB；
  Icarus 12.0 在本机约 9–11k 周期/s。
- 测试用全帧单次运行 + 4 个短错误注入运行；未做随机反压（r_valid 恒 1、ARREADY/AWREADY/WREADY 无停顿）——
  RTL 的 AXI 从机握手路径在错误用例中覆盖了不同状态跳转，但未覆盖 ready 反压压力；DUT 的 `rd_state/wr_state`
  在 `*READY=0` 时的等待行为仅由结构检查（不改 RTL）。可扩展点：随机 `r_valid` 停顿与 ready 延迟。
- Python AXI 内存模型位于测试目录 `pseudo_common.py`（非 `cocotb/lib`，未改公共库）；与 `cocotb/lib/jet32.py`
  做了 golden 交叉校验（`golden_consistent_with_cocotb_lib_jet32`）。公共库的 `AxiRam`（cocotbext-axi）不直接支持
  256-bit 宽总线下的 RRESP/BRESP 错误注入，故错误用例使用本地从机（也避免 256-bit AxiRam 兼容性未定）。
- 未发现 P1-05 的疑似 RTL bug（bit-exact 全帧 + 地址/计数/错误路径均符合规格）。
