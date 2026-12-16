# 实现与验证报告（后端优化 / AXI4-Full 从接口 / SystemVerilog 迁移）

日期：2026-12-14（2026-12-15 更新：空洞填充升级为 2 轮 3×3 距离加权插值 + 行内回退，重新生成 golden 并完成回归）
规格：[`docs/SPEC_backend_axi_sv.md`](SPEC_backend_axi_sv.md)（v0.2，用户已确认）
接口契约：[`docs/INTERFACES.md`](INTERFACES.md)（v1.0，冻结）

> **2026-12-16 更新（30 fps 性能收敛）**：`sgm_core.sv` 现为六状态平衡树流水线
> （6 拍/像素，行缓冲字携带 `pmin`），`sgm_backend_fpga.sv` 改为 P1/P2+前向扫描/BW
> 三遍行扫描 + 并发发射器，PG2L50H 部署在 100 MHz AXI / 62.5 MHz SGM 下闭合，
> 完整 640×480 D=32 数据通路实测 1,853,408 拍 = 29.65 ms = 33.72 fps（端到端 AXI-Lite
> 流式 33.54 fps）。 本报告中原有“4 拍/像素”“1,235,846 拍 / 4.0229 拍/像素”等吞吐
> 描述是优化前基线的历史记录；最新数字、资源与时序见
> [`docs/PERFORMANCE_30FPS.md`](PERFORMANCE_30FPS.md) 与 [`pango/README.md`](../pango/README.md)。

## 1. 结论摘要

| 目标 | 结果 |
|---|---|
| 后端算法（MATLAB + RTL） | 置信度 / 亚像素 Q12.4 / **2 轮 3×3 距离加权插值 + 行内回退空洞填充** / 可选 3×3 中值全部实现并验证 |
| AXI4-Full 从接口 + DMA 调用 | 实现 `sgm_top`（AXI4-Full 数据从端口 + 独立 AXI4-Lite 控制端口），协议/异常/反压回归全 PASS |
| RTL 迁移 SystemVerilog | 全部 RTL 为 `.sv`；旧 `.v` 已删除（git 历史保留）；缺失 FIFO 黑盒已补齐 |
| 与 MATLAB 黄金模型一致 | **640×480、D=32 实图四阶段与打包输出 0/307,200 失配（含帧末像素修复）；小配置 0/384 失配** |
| D=128 实图 release | **640×480、D=128 原始灰度位图经 AXI4-Full 端到端 Verilator 运行：0/307,200 失配**（见 [`RELEASE_REPORT_D128.md`](RELEASE_REPORT_D128.md)） |
| 旧回归 | 全部 PASS；`tb_sgm_new_4_img` 由 1/307,200 失配改善为 **0/307,200** |

## 2. 交付物

### 2.1 RTL（`RTL/`，全部 SystemVerilog）

| 文件 | 说明 |
|---|---|
| `sgm_pkg.sv` | 常量、CSR 偏移、STATUS/错误位、BACKEND_CFG 位定义 |
| `sgm_top.sv` | 顶层：AXI4-Full + AXI4-Lite 端口、帧控制/状态/错误、ERR_INFO；例化 AXI 从接口与 `sgm_datapath` |
| `sgm_axi_slave.sv` | AXI4-Full 64-bit 数据从接口：窗口检查、INCR 突发、W-before-AW（256 拍前端 FIFO）、输入/输出 FIFO、flush 握手 |
| `sgm_axil_slave.sv` | AXI4-Lite 32-bit CSR 从接口：CTRL/STATUS/CONF_THRESH/BACKEND_CFG/FILL_MAX_DIST/FRAME_COUNT/CAP0~2/ERR_INFO |
| `sgm_fifo_axi.sv` | AXI 前端同步 FWFT FIFO |
| `sgm_datapath.sv` | 流式数据通路封装（冻结端口）：start/abort/busy/done、in_valid/ready、out_valid/ready、32 深输出 FIFO |
| `census_5x5_stream.sv` | 双相机 8-bit 灰度 → 5×5 census，valid/ready，帧尾完整输出 W×H 对 |
| `sgm_core.sv` | 四路径 SGM + WTA（SV 重写）：3 块独立双端口行缓冲 RAM，六状态平衡树流水线（6 拍/像素）、valid/ready+`ce`；输出 `d*` 与完整 `Ssum` 向量；修复帧末像素 |
| `sgm_backend.sv` | winner margin 置信度、Q12.4 抛物线亚像素、2 轮 3×3 距离加权插值 + 残留空洞行内最近/线性回退、可选 3×3 中值、64-bit 打包 |
| `sgm_new_4.sv` | 旧端口兼容包装（整数视差、旧 FIFO 握手、旧层级信号名），内部实例化 `sgm_core` |
| `sgm_new_3.sv`, `sgm_new_5.sv` | 兼容包装（SV 迁移） |
| `sdp_ram.sv` | 简单双端口 RAM（SV） |
| `census_5x5.sv`, `matrix_5x5.sv`, `rgb2gray.sv`, `signal_sync.sv`, `sgm_data_engine.sv`, `VESA_AXI_v_3_0.sv` | 旧 VESA/数据引擎模块 SV 迁移（行为等价） |
| `sgm_fifo_legacy.sv` | 补齐 `FIFO_8w1024d`（同步 FWFT）、`fifo_256b6d`（异步 64 深）、`fifo_24b6d`（异步 64 深） |

已删除的旧 `.v`（git 历史保留）：`sgm_new_4.v`、`sdp_ram.v`、`sgm_data_engine.v`、
`census_5x5.v`、`matrix_5x5.v`、`rgb2gray.v`、`VESA_AXI_v_3_0.v`、`signal_sync.v`、
`sgm_new_3.v`、`sgm_new_5.v`。

### 2.2 MATLAB 黄金模型（`Verification_model/`）

新增/修改：`census_5x5_ref.m`、`sgm_matching_cost_ref.m`、`sgm_4path_ref.m`、
`sgm_backend_ref.m`、`sgm_pack_ref.m`、`write_hex_file.m`、`backend_stats_text.m`、
`small_flow.m`、`verify_vectors.m`、`run_golden_all.m`、`sgm_img_flow.m`（保留旧输出语义，
新增后端与打包输出）、`README_backend.md`、`backend_stats.md`。

生成向量（`W*H` 行，每行一个十六进制数）：

- 小配置 32×12：`small_pix.hex`、`small_exp_out.hex`、`small_exp_{disp_int,conf,disp_sub,disp_final,valid_raw,valid_filled}.hex`
- 实图 640×480：`img_pix.hex`、`img_exp_out.hex`、`img_exp_*` 分阶段文件、旧 `img_l/r_census.hex`、`img_exp_disp.hex`
- 统计：`small_backend_stats.txt`、`img_backend_stats.txt`、`backend_stats.md`、`golden_all_run.log`、`golden_hex_sha256.txt`

大体积 `img_*` 由现有 `.gitignore` 排除，可执行
`matlab -batch "cd('Verification_model'); run_golden_all"` 重新生成（实测约 68 s）。

### 2.3 验证基础设施

- `Bench/axi/`：`axi_bfm.cpp`（Verilator C++ AXI4-Full/Lite 主机 BFM + 协议监视器 + 全部场景）、
  `sgm_datapath_stub.sv`、`tb_axi_smoke.v`（Icarus 4-state）、`README.md`。
- `Bench/datapath/`：`sim_datapath.cpp`、`sim_census.cpp`、`sim_new4.cpp`、`ref_model.py`、
  `run_all.sh`、`REPORT.md`、`logs/`。
- `Simulation/axi/run_axi.sh`、`Simulation/axi/logs/run_axi_all.log`；
  `Simulation/compare_result.py`（打包/分阶段比对与容差检查）；
  旧脚本 `compile*.do`、`run_iverilog.sh`、`run_verilator.sh` 更新为 `.sv` 文件列表。

## 3. 实现要点

### 3.1 数据流与反压

`sgm_top` → `sgm_datapath` 采用冻结的 valid/ready 流接口，datapath 内部
`census_5x5_stream → sgm_core → sgm_backend → 32 深输出 FIFO`，全部同步于 `clk`，未使用门控时钟。
核心在输入空泡或输出反压时通过 valid/ready 冻结在像素边界/输出寄存器，不丢拍、不重复。
AXI 前端另有 256 拍 W 前端 FIFO、256 拍输入像素 FIFO、128 拍输出 FIFO，实现端到端反压：
输出读慢 → 输出 FIFO 满 → datapath 停 → 输入 FIFO 满 → W 通道反压。

### 3.2 Census 前级

每相机 5 行环形行缓冲；严格 `>`；`bit23..bit0` 顺序与 MATLAB 一致；外两行两列及边界中心输出 0；
输出调度按光栅序补齐帧尾最后两行/两列，总输出严格 W×H 对。实测小图 0/384、实图 0/307,200
（左右相机）与 MATLAB `img_l/r_census.hex` 一致。

### 3.3 SGM core

- 匹配代价 Hamming + 左掩码 `col<d → 48`；
- 四路径 `Lr0..Lr3`，P1=3、P2=24，边界 prev=0；每像素 4 拍状态机；
- 3 块独立 `sdp_ram`（每块 2 bank × W，按行奇偶切换，字宽 LR_WIDTH=7 bit；640×480、
  D=32 下总存储 `3×2×640×32×7 = 860,160 bit ≈ 47 × 18 Kb BRAM`）；行 0 不读，避免未初始化数据影响；
- WTA 最小 d 平局优先；输出 `out_disp`、`out_ssum`（D×SUM_WIDTH，d=0 在 LSB）、`out_last`；
- 帧末像素完整走完四路径后输出，修复旧 RTL `(479,639)` 失配；
- `ce` 全局使能 + valid/ready；与输出握手配合。

### 3.4 后端

严格按 SPEC 2.3~2.7：

- 置信度：`second = min_{d≠d*} Ssum[d]`（相等代价计入），`conf=clamp(second-best,0,255)`；
- 亚像素：`den=2*(c-+c+-2c0)`，`num=(c--c+)*16`，3 级恢复除法实现 `floor((|num|+den/2)/den)`，
  `delta` 钳位 ±8，边界/den≤0 时 0；`SUBPIXEL_EN=0` 时整数左移 4；
- 空洞填充：先对 `disp_sub/valid_raw` 做 2 轮**全局同步** 3×3 距离加权插值
  （权重正交=2、对角=1，中心不参与，边界忽略；`floor((2*num+den)/(2*den))`；
  同一轮只读上一轮有效状态）；随后对两轮后残留无效像素做行内双向最近/线性回退
  （以两轮后的有效掩码为准；`FILL_MAX_DIST`、平局取左、线性整数四舍五入；
  `FILL_MODE` 只影响残留回退）；`HOLE_FILL_EN=0` 时保持原判定；RTL 用 4 行 raw ring、
  3 行 pass1 ring、pass2 行、4 行 fill ring 流式实现，无整帧缓存；
- 实测（默认配置）：D=32 实图 2 轮后残留 1,361 像素（0.4430%）由行内回退补齐；
  D=128 实图残留 1,377 像素（0.4482%）；`valid_filled` 均 100%；
- 可选 3×3 中值：4 槽环形行缓冲，只统计有效邻点；偶数中间两值 `(a+b+1)>>1`；
- 输出 64-bit 字段严格按 SPEC 2.7；
- 反压：输出阻塞时填充/中值引擎停住，输入 writer 随之 `in_ready=0`，全链路不丢拍。

### 3.5 AXI4-Full / AXI4-Lite

- 地址空间：INPUT `0x0100_0000–0x01FF_FFFF`（只写）、OUTPUT `0x0200_0000–0x02FF_FFFF`（只读）；
  窗口内偏移忽略、按拍流式；每帧恰好 W×H 拍。
- 仅接受 INCR/SIZE=3/8 字节对齐/LEN≤255/LOCK=0/WSTRB=0xFF 且不越窗；非法访问 SLVERR。
- 写前端 256 拍 FIFO 支持 W 先于 AW；每笔写突发返回一个 B（BID=AWID），读返回 ARLEN+1 拍且
  RLAST 正确（RID=ARID）；单笔在途用 AWREADY/ARREADY 反压。
- CSR 偏移/位定义与 SPEC 3.5 一致；`STATUS.DONE` 严格在最后一个输出拍 R 通道握手时置位，
  `BUSY` 从 START 保持到该时刻；`FRAME_COUNT` 同一时刻自增。
- 错误场景（方向/未映射/未对齐/非法属性/越窗/WSTRB/WLAST/未 START 写/超量写/超量读/
  START-while-busy）均给出 SLVERR 与对应 STATUS 位；`ERR_INFO` 记录最近错误。
- `ABORT`/`SOFT_RESET` 期间在途写突发以 B 结束（错误响应），在读突发以 RLAST 结束，随后 flush
  FIFO 并恢复；`SOFT_RESET` 保留配置寄存器与 `FRAME_COUNT`。

## 4. 验证结果与证据

### 4.1 MATLAB 黄金模型自检（`Verification_model/golden_all_run.log`）

- `run_golden_all` 实际运行退出码 0；`verify_vectors.m` 全部检查 0 失配。
- 独立标量实现从 `small_pix.hex` 重算 census→cost→SGM→WTA→四阶段后端，全部 0 失配；
  实图独立后端从 `Ssum` 重算四阶段 0 失配；`img_exp_disp_int.hex` 与旧 `img_exp_disp.hex` 一致；
  `img_pix.hex` 与源 PNG 逐字节一致。
- 小配置后端开关变体（无后端、仅亚像素、仅填充、线性、中值、`FILL_MAX_DIST=2`、
  线性+`FILL_MAX_DIST=2`、`FILL_MAX_DIST=1` 等 9 项）0 失配；`FILL_MODE=1` 现为
  “2 轮 3×3 加权 + 残留线性回退”。新统计：`small/img/img_d128` 的 `disp_sub` 与
  `disp_int/conf/valid_raw` 不变；`disp_final` 均值变为 3.9761 / 18.6962 / 24.3710 px。

### 4.2 AXI4-Full/Lite 回归（`Simulation/axi/logs/run_axi_all.log`，`bash Simulation/axi/run_axi.sh all`）

- Verilator lint（AXI/top + stub，`-Wall`）：PASS，0 warning；真实 datapath 联合 lint 仅剩
  datapath 的 UNUSEDSIGNAL/位宽告警，无 error。
- Stub 协议套件：359 checks / 0 fail / 9838 cycles，覆盖 CSR、START/BUSY/DONE 时序、
  非法 AW/AR、W-before-AW、WLAST、溢出/下溢、SOFT_RESET/ABORT 在途突发、反压等。
- 真实 datapath 小配置（32×12，D=32）：384 像素，打包字 0 失配，各字段 0 失配，
  `disp_sub`/`disp_final` MAE=0、max=0；并发流与顺序写后读两种流程均 PASS。
- 真实 datapath 实图（640×480，D=32）：307,200 像素，打包字 0 失配，各字段 0 失配，
  MAE=0、max=0 LSB；222 checks / 0 fail / 1,237,239 cycles；帧周期 1,236,080
  （4.0237 拍/像素）；反压覆盖约 aw_stall=1,201,086、w_stall=915,548、
  ar_stall=1,234,131。
- Icarus 4-state 冒烟：13 checks / 0 errors / 0 X，PASS。

### 4.3 数据通路套件（`Bench/datapath/logs/summary.log`，`bash Bench/datapath/run_all.sh`）

- **SUMMARY: PASS=37 FAIL=0**。
- Census：小图 0/384、实图左右各 0/307,200；含空泡/反压压力 0 失配。
- 小配置默认配置 0/384；空泡/反压压力（3 档，含强反压）0/384；abort 后重启 0/384；
  帧中改 CSR 0/384；9 种配置开关全部 0/384（含 linear/median/fmd2 强反压及 abort+median）；
  `D=64`、`D=128` 小图 0/384。
- 实图默认 0/307,200；实图反压压力 0/307,200、errors=0。
- 参考模型自检（`Bench/datapath/check_ref_vs_golden.sh`，日志 `logs/ref_golden_check.log`）：
  `ref_model.py` 对 MATLAB 新 golden 的 small、img D=32、img_d128 D=128 全部 6 个 stage
  与 64-bit 打包字逐行 MATCH（0 失配）。
- 吞吐（30 fps 优化后重测）：小图稳态 5.0104 拍/像素、整体 6.9323；实图
  `start→last_out`=1,850,246 拍（6.0229 拍/像素），稳态 5.9750 拍/像素；
  PG2L50H 部署数据通路实图 1,853,408 拍（6.0332 拍/像素）；反压压力下仍 0 失配。
- 旧包装：`tb_sgm_new_4_algo` 0/384；`tb_sgm_new_4_img` 0/307,200；`tb_sgm_new_4` 12/12 PASS；
  Icarus `-g2012` 编译/小配置通过；Verilator lint 无 error。

### 4.4 旧回归（迁移后）

| 测试 | 结果 |
|---|---|
| `tb_sgm_new_4_algo` | 0/384 失配，PASS |
| `tb_sgm_new_4_img`（Verilator，640×480 D=32） | **0/307,200 失配，PASS bit-exact**（`Simulation/run_verilator.sh` 实测退出码 0） |
| `tb_sgm_new_4_img`（Icarus，640×480 D=32） | 0/307,200 失配，PASS（约 15 min，迁移代理实测） |
| `tb_sgm_new_4` | 12 PASS / 0 FAIL，ALL TESTS PASSED |
| `tb_sgm_data_engine_func` | PASS（两路各 4 bursts，wrong_len=0，wrong_step=0，rd_req=8/8，首像素 F8 00 00） |
| `tb_rgb2gray` | PASS（FAIL=0） |

### 4.5 D=128 实图 release 回归

在 `e27eb99` 功能基线之上，新增 `run_golden_d128` 与 `Simulation/axi/run_axi.sh img128/release`：

- 黄金：`matlab -batch "cd('Verification_model'); run_golden_d128"` 生成独立 `img_d128_*`
  文件（不覆盖 D=32 的 `img_*`）；`disp_int` 范围 0..127、均值 24.3587，仅 12 个像素落在
  d=127（0.00391%）；低置信度 139,165（45.3011%）；新 `disp_final` 均值 24.3710 px；
  2 轮 3×3 后残留 1,377 像素（0.4482%）由行内回退补齐；`valid_filled` 100%。
- Verilator 端到端（原始 8-bit 灰度对经 AXI4-Full 写入，`-GMAX_MATCH_DEPTH_WIDTH=7`）：
  **307,200 / 307,200 像素四阶段与 64-bit 打包输出 0 失配**，`disp_sub`/`disp_final`
  MAE=0、max=0 LSB；帧周期 1,236,080（4.0237 拍/像素）；BFM 场景 222 checks / 0 fail。
- 完整报告：[`RELEASE_REPORT_D128.md`](RELEASE_REPORT_D128.md)；日志：
  `Simulation/axi/logs/run_axi_d128.log`；D=128 黄金哈希：
  `Verification_model/golden_hex_sha256_d128.txt`。

## 5. 已知限制与后续建议

1. **后端行缓冲为行为级数组**：新填充 ring（4 行 raw + 3 行 pass1 + pass2 行 + 4 行 fill，
   640 宽约 52.5 KiB）在综合时不一定推断为 BRAM；建议后续改为块 RAM 实现，并评估资源。
2. **PG2L50H 30 fps 收敛已完成**：`RTL/sgm_core.sv` 已改为六状态平衡树流水线
   （6 拍/像素，行缓冲字携带 `pmin`），`RTL/sgm_backend_fpga.sv` 已改为三遍行扫描 +
   并发发射器与精确流水除法器；部署顶层 PDS 在 100 MHz AXI / 62.5 MHz SGM 下
   `All Constraints Met`（SGM Fmax 72.07 MHz），完整 640×480 D=32 数据通路实测
   1,853,408 拍 = 29.65 ms = 33.72 fps，端到端 AXI-Lite 流式 33.54 fps。 详见
   [`docs/PERFORMANCE_30FPS.md`](PERFORMANCE_30FPS.md) 与 [`pango/README.md`](../pango/README.md)。
   行为级 `sgm_backend.sv` 的线性填充除法与中值排序仍保持原有组合式实现（非部署路径）。
3. **默认阈值偏保守**：`CONF_THRESH=8` 在实图上使 49.46% 像素被判定低置信度并填充；可按应用
   调节阈值；置信度分布统计见 `Verification_model/img_backend_stats.txt`。
4. **AXI4-Full 为流式窗口**：非随机访问存储器；大帧需边写边读；单帧在途。
5. **`datapath.err_flags` 恒为 0**：帧/协议错误统一由 AXI/CSR 层报告；若需内部错误上报需扩展接口。
6. **旧 `VESA_AXI_v_3_0.sv` 的 WIDTH=640 地址 FIFO 行为**：迁移保持原样（每行仅 1 个地址字），
   新 AXI 流程不使用；若恢复旧 VESA 流程需单独修复。
7. **ModelSim 脚本未实际重跑**：开发机许可证不可用；`.do` 已更新为 `.sv` 列表。Icarus 全实图回归
   约 15 min，日常建议 Verilator。
8. **`D=128` 实图已完成新 core 回归**：见 4.5 节与
   [`RELEASE_REPORT_D128.md`](RELEASE_REPORT_D128.md)（0/307,200 失配）；`test_img/disparity/`
   中旧 D=128 报告仍作为历史 Verilog-2001 原型的记录保留。`D=128` 时行缓冲约
   `3×2×640×128×7 bit ≈ 187 × 18 Kb BRAM`（未综合，仅存储估算）。
9. **`formal/` 为历史模型**：针对旧共享 RAM 地址方案，保留作原始 bug 记录；新 core 使用独立
   路径 RAM 与显式 `bank*IMG_WIDTH + col` 寻址。
10. **大体积实图向量被 gitignore**：`img_pix.hex`/`img_exp_*.hex`/`img_d128_*.hex`/`*.mat`
    不随仓库提交，运行前执行 `run_golden_all`（D=32）或 `run_golden_d128`（D=128）重新生成。

## 6. 复现命令

```bash
# WSL Ubuntu（Verilator 5.020 / Icarus 12.0）
bash "Simulation/axi/run_axi.sh" all
bash "Simulation/axi/run_axi.sh" img128
bash "Bench/datapath/run_all.sh"
bash "Simulation/run_verilator.sh"
bash "Simulation/run_iverilog.sh" 5 640 480      # 约 15 分钟
```

```powershell
# Windows PowerShell，MATLAB R2023a
matlab -batch "cd('Verification_model'); run_golden_all"
```

```bash
python Simulation/compare_result.py --got-output <dut_out.hex> --ref-dir Verification_model --prefix img
```

详细测试矩阵见 [`Bench/axi/README.md`](../Bench/axi/README.md) 与
[`Bench/datapath/REPORT.md`](../Bench/datapath/REPORT.md)；黄金模型说明见
[`Verification_model/README_backend.md`](../Verification_model/README_backend.md)。
