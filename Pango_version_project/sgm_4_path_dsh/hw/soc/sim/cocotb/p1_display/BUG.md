# P1-08 (A4 display) — BUG 记录

## BUG-1（已确认并修复）：soc_display_fetch 的 512B INCR 突发跨越 4KB 地址边界

**状态：FIXED（A0 裁决确认 AXI4 协议违规并授权修 RTL，task-11；回归通过）**

### 现象（修复前）
`soc_display_fetch.sv` 读一行像素的方式：
- 行大小 = 640 px × 16 bit = **1280 B**（`src_row_c * 1280`）；
- 每行地址连续发 **3 个 INCR 突发**，每个 `ARLEN=15`（16 拍 × 32 B = **512 B**），
  `burst_idx = 0,1,2`，起始地址 = `base + src_row*1280 + burst_idx*512`；
- 第 3 个突发多读 8 拍（共 48 拍），末尾 8 拍丢弃；
- `ARADDR` 只保证 32B 对齐，不避让 4KB 边界。因为 1280 (`0x500`) 与 4KB (`0x1000`)
  不成整数倍，`row % 16 ∈ {3, 9, 15}` 的行每个恰有一个突发跨 4KB：
  - `row=3`：burst0 `0x0F00..0x10FF` 跨 `0x1000`；
  - `row=9`：burst1 `0x2F00..0x30FF` 跨 `0x3000`；
  - `row=15`：burst2 `0x4F00..0x50FF` 跨 `0x5000`；
- 静态推导：每区域 480 行中 90 行跨 4KB（`row%16∈{3,9,15}`，每行 1 个突发）。
- 修复前整帧仿真实测（`test_full_frame` 的 AXI slave 记录每个 AR 握手）：
  ```
  INFO AXI 4KB-boundary: 270 of 4320 bursts cross a 4KB boundary
    (first: ['0xf00', '0x400f00', '0x2f00', '0x402f00', '0x4f00', '0x404f00',
             '0x5f00', '0x405f00'])
  ```
  270 = 3 区域 × 90，与静态推导一致。违反 AMBA AXI4（ARM IHI 0022E §A3.4.1 "Burst
  address"）：*"A burst must not cross a 4KB address boundary."*

### 根因
行读地址按 1280B 连续排列、突发固定 512B，行首仅在 256B 粒度对齐（`row` 为奇数时）
/奇偶 1280B 模 4KB 周期为 16 行：每 16 行中第 3/9/15 行（0-based）的某一 512B 突发跨越
4KB 页边界。原旧 TB 的 AXI 从模型对 ARLEN 通用、不检查 4KB，因此该协议违规在旧 TB 中
未暴露（功能数据仍正确）。

### 修复（仅 `hw/soc/rtl/soc_display_fetch.sv`；A0 授权，task-11）
- 每行改为 **5 个 8-beat INCR 突发**：`ARLEN=7`、每突发 256B、
  `ARADDR = base + src_row*1280 + burst_idx*256`，`burst_idx[2:0] = 0..4`。
  行首 `base + row*1280` 为 256B 对齐（1280 = 5×256，各 base 4KB 对齐），256B 突发
  不会跨 4KB 页边界。
- `beat_in_burst[2:0]` = 0..7；`beat_no = burst_idx*8 + beat_in_burst` = 0..39；
  40 拍全部写入 linebuf（不再有末尾 8 拍丢弃）；`wa = {beat_no[5:0], slice}`、`wd`、
  像素顺序、行布局完全不变。
- 状态机阈值 `beat_in_burst==15 → ==7`、`burst_idx==2 → ==4`；第 5 个突发完成后
  仍按 `ready_tog[reg_idx*2 + cur_line[0]]` 翻转一次；`m_axi_arlen = 8'd7`；地址偏移
  `burst_idx << 8`；文件头注释同步更新。

### 回归证据（真实运行）
1. **cocotb P1-08（修复后）**
   ```
   cd hw/soc/sim/cocotb && python3 p1_display/run.py --seed 20261222 --jobs 4
   exit 0
   TEST_RESULT P1-08 PASS seed=20261222 cycles=54326058 wall_s=192.05 test=p1_display
   run.log: 80 × CHECK PASS, 0 × CHECK FAIL, 4/4 testcases PASS
   CHECK axi_bursts_arlen7_addr_4kb_clean PASS :: ar=7200 counts={'L': 2400, 'R': 2400, 'P': 2400} errors=[] proto=[] cross4k=0
   CHECK axi_beats_and_rlast_full_frame PASS :: ar=7200 beats=57600 rlast=7200 (expect 7200/57600/7200)
   CHECK axi_no_4kb_boundary_crossing_0_of_7200 PASS :: cross4k=0 of 7200 bursts
   INFO AXI 4KB-boundary: 0 of 7200 bursts cross a 4KB boundary (first: [])
   ```
   修复前为 270/4320 跨 4KB，**修复后 0/7200**；`analyze_axi_log()` 现在把任何 4KB
   跨界直接计为错误（必须 0）。`test_disabled`（仅 R）：2400 AR / 19200 beats / 2400
   RLAST / 0 cross4k；`test_slots_frames`：frame0 7200 AR / 57600 beats / 0 cross4k，
   frame1 79 行 ×5 burst ×2 区域=790 AR 全部新 slot base；`test_stall_ready`：row7 地址
   0x2300 仍为 burst0，释放后 5 个突发全部服务，`black lines=[80, 82]` 与修复前一致。
   像素/TMDS/linebuf 所有逐拍检查与修复前逐位一致（全帧 307,200 px/区域、7,424,976
   TMDS 符号 0 错）。
2. **旧 SV TB 回归（iverilog -g2012，`~/sgm_sim/disp`，通用 ARLEN 读模型）**
   ```
   iverilog -g2012 -o tb.vvp tb_display.sv soc_display_out.sv soc_display_fetch.sv \
       soc_display_linebuf.sv soc_hdmi_timing.sv rgb2tmds.v tmds_encoder.v \
       outputserdes.v stub_serdes.v   → exit 0
   vvp tb.vvp                         → exit 0
   INFO display counts: L=307200 R=307200 pseudo=5120 black=474881 errors=0
   TB_DISPLAY_PASS
   ```
   输出保存为 `old_tb_display.log`。（修复前旧 TB 为 `L=307200 R=307200 pseudo=5120
   black=474881 errors=0`，修复后计数完全一致。）

### 影响/遗留
- 修复后不再有任何跨 4KB 突发；`soc_cam_dma` 等其它主设备的 4KB 合规不在本任务范围，
  建议 A0 统一排查（未改其它 RTL）。
- 本测试仍使用 cocotb 行为级 AXI 从模型，不等于真实 DDR3 IP/互连验证；P3/P4 的
  MEM=DDR3_IP 链路仍需实测确认。

## 其他（非 RTL 问题，仅记录测试/环境限定的观察）
- `soc_display_out` 的 `dbg_de` 是**当前**组合 `de`，像素输出（`pix565`/TMDS 输入）比
  `de` 滞后 1 拍、TMDS 10-bit 符号再滞后 3 拍；TB 的参考模型已按此流水线对齐并通过，非缺陷。
- 未发现 P1-08 范围内其他 RTL 行为与规范/旧 TB golden 不一致；旧 TB 的 bank 奇偶/行相关图案
  场景（slot0）在 2,475,000 拍整帧中逐像素复核通过。
