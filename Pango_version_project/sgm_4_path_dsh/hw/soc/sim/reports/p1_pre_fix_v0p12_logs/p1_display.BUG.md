# P1-08 (A4 display) — 疑点/观察记录（未改 RTL）

状态：**待 A0 裁定（协议合规观察，不阻塞 P1-08 功能验收）**。
P1-08 的全部功能 CHECK 在本地从模型（不拒绝跨 4KB 的 AXI 从内存）上通过；本文件只记录
一个不符合 AMBA AXI4 规范的地址行为，供集成/P3 阶段评估。

## BUG-1（疑似，协议级）：soc_display_fetch 的 512B INCR 突发会跨越 4KB 地址边界

### 现象
`soc_display_fetch.sv` 读一行像素的方式（第 11–13、123–132 行）：

- 行大小 = 640 px × 16 bit = **1280 B**（`src_row_c * 1280`）；
- 每行地址连续发 **3 个 INCR 突发**，每个突发 `ARLEN=15`（16 拍 × 32 B = **512 B**），
  `burst_idx = 0,1,2`，起始地址 = `base + src_row*1280 + burst_idx*512`；
- `ARADDR` 只保证 32B 对齐，不按 4KB 边界避开。

因为 `1280 = 0x500` 与 4KB (`0x1000`) 不是整数倍关系，对 `row % 16 ∈ {3, 9, 15}` 的行，
三个突发中恰好有一个的起始地址低 12 位加上 512B 大于 4KB：

- 例：`row=3`（RAW_L，slot0）：burst0 起始 `0x0F00`，覆盖 `0x0F00..0x10FF` → 跨 `0x1000`；
- 例：`row=9`：burst1 起始 `0x2F00`，覆盖 `0x2F00..0x30FF` → 跨 `0x3000`；
- 例：`row=15`：burst2 起始 `0x4F00`，覆盖 `0x4F00..0x50FF` → 跨 `0x5000`；
- 其余行同理。3 个区域 × 480 行中，每区域 90 行、每行 1 个突发 = 每区域 90 个；
  全帧（3 区域使能）**270 / 4320 个突发**跨 4KB（每次整帧仿真实测计数，见证据）。

AMBA AXI4 规范（ARM IHI 0022E §A3.4.1 "Burst address"）要求：
> "A burst must not cross a 4KB address boundary."
从设备/互连允许对跨 4KB 的突发返回 SLVERR 或产生未定义行为；`third_party/verilog-axi`
的 axi_interconnect 是否拆分该突发、HMIC_S DDR3 IP 是否接受，未在 P1 单模块范围验证。

### 证据（可复现）
1. 静态地址推导：
   `for row in 0..479, burst in 0..2: if ((row*1280 + burst*512) % 4096) + 512 > 4096: crossing` →
   共 90 行/区域，`row % 16 ∈ {3,9,15}`，每行 1 个突发。
2. 实际 cocotb 仿真（本目录 `run.log`，`test_full_frame` 的 AXI slave 记录每个 AR 握手的
   `araddr/arlen`，`tb_common.analyze_axi_log()` 统计）：
   ```
   INFO AXI 4KB-boundary: 270 of 4320 bursts cross a 4KB boundary
     (first: ['0xf00', '0x400f00', '0x2f00', '0x402f00', '0x4f00', '0x404f00',
              '0x5f00', '0x405f00'])
   ```
   （`0x0f00` = RAW_L row3 burst0；`0x400f00` = RAW_R row3 burst0；`0x2f00` = RAW_L row9 burst1；
   … 与静态推导一致。）

### 影响评估
- P1-08 功能验收项（像素、TMDS、握手、槽位）**不受影响**：测试用 AXI 从模型不拒绝跨 4KB 突发，
  数据逐位正确。
- 潜在影响在 P3/P4 集成：若 axi_interconnect 不拆分、DDR3 IP 对跨 4KB 突发不合法处理，
  可能丢行/CDEAR/SLVERR（表现为显示局部花屏/黑行，`fetch.err` 置位）。
- 也可能实际 IP 能容忍（很多 AXI slave 不检查 4KB），需要 A6/P3 的 MEM=DDR3_IP 实测确认。

### 建议（由 A0/集成裁决是否修 RTL，A4 未改任何 RTL）
1. 最小改动方向：把每行读事务改为不跨 4KB（例如按 4KB 页切分突发，或行内按对齐拆分 burst），
   或把行跨距从 1280B 改为 1536B（3×512B，但需同步改内存布局/相机 DMA/golden/P3/P4）。
2. 或在 P3 的 AXI 互连/存储路径前加跨 4KB 拆分桥，并补一条 AXI 协议检查断言。
3. 备注：`soc_cam_dma` 等写路径是否也有同类跨 4KB 问题不在本目录范围，建议 A0 统一排查。

## 其他（非 RTL 问题，仅记录测试/环境限定的观察）
- `soc_display_out` 的 `dbg_de` 是**当前**组合 `de`，像素输出（`pix565`/TMDS 输入）比
  `de` 滞后 1 拍、TMDS 10-bit 符号再滞后 3 拍；TB 的参考模型已按此流水线对齐并通过，非缺陷。
- 未发现 P1-08 范围内其他 RTL 行为与规范/旧 TB golden 不一致；旧 TB 的 bank 奇偶/行相关图案
  场景（slot0）在 2,475,000 拍整帧中逐像素复核通过。
