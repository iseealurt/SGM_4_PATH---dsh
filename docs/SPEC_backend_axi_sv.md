# 后端优化 / AXI4-Full 数据接口 / SystemVerilog 迁移 —— 规格 v0.3

| 项目 | 内容 |
|---|---|
| 状态 | **v0.2 已实施；v0.3（2026-12-15）按用户要求将空洞填充升级为 2 轮 3×3 距离加权插值 + 行内回退** |
| 日期 | 2026-12-14（v0.2）／2026-12-15（v0.3 空洞填充更新） |
| 适用工程 | SGM_4_PATH（4 路径 SGM 立体匹配） |
| 相关文件 | `RTL/sgm_new_4.v`、`RTL/census_5x5.v`、`RTL/matrix_5x5.v`、`Verification_model/sgm_img_flow.m` |

### 首轮已确认决策（来自用户）

| 编号 | 决策点 | 用户选择 |
|---|---|---|
| D1 | 数据面架构 | **流式窗口**（DMA 顺序写输入流/读输出流，内部 FIFO + 行缓冲，无整帧缓存） |
| D2 | 输入数据格式 | **原始 8-bit 灰度对**，模块内完成 5×5 census |
| D3 | 控制面 | **AXI4-Full 数据端口 + 独立 AXI4-Lite 控制端口** |
| D4 | 置信度 | **Winner Margin**（次优代价 − 最优代价，阈值可配） |
| D5 | 亚像素 | **抛物线拟合，Q12.4（16-bit）**，边界 d=0/D-1 不插值 |
| D6 | 空洞填充 | v0.2：行内双向最近有效邻点（线性可选）；**v0.3（2026-12-15）更新为 2 轮 3×3 距离加权插值 + 残留空洞行内最近/线性回退**；3×3 中值默认关闭 |
| D7 | SV 迁移范围 | **全部 RTL 迁移为 `.sv`**，保留 `sgm_new_4/3/5` 兼容包装，补齐缺失 FIFO，旧 `.v` 回归通过后删除 |
| D8 | 验收标准 | **允许容差**（整数阶段精确，亚像素/填充阶段按 MAE/最大误差/失配率验收；位精确作为目标） |

本文其余未特别说明处按“推荐默认值”编写；仍待最终确认的细节见第 9 节。

---

## 1. 现状与目标

### 1.1 现状

- 数据通路：`sgm_new_4.v`（Verilog-2001）直接接收左右两路 24-bit census 流（FIFO 握手），
  完成 4 路径 SGM 聚合、WTA，输出 16-bit 整数视差与 `vsync/hsync/href`。
- 性能：每像素 4 个方向时隙（4 拍/像素），640×480 整帧仿真约 1.23M 拍。
- 一致性：640×480、D=32 实图回归与 MATLAB 黄金模型 307,199/307,200 位精确；
  唯一失配为帧末像素 `(r=479,c=639)`（got=27, exp=0），属于输出时序缺陷。
- 接口：面向 FIFO 像素流，不是标准 AXI；`sgm_data_engine` 是 AXI **主**设备（读 DDR 相机数据），
  未提供供 DMA 调用的 AXI **从**接口。
- 工具链：MATLAB R2023a（Windows 可用）、Verilator 5.020、Icarus Verilog 12.0、Yosys
  （WSL Ubuntu 可用）；ModelSim 2020.4 已有流程但许可证状态不稳定。
- `matrix_5x5.v` / `VESA_AXI_v_3_0.v` 引用了未随仓库提交的 FIFO 黑盒
  （`FIFO_8w1024d`、`fifo_256b6d`、`fifo_24b6d`），当前不是自包含可编译状态。

### 1.2 目标

| 编号 | 目标 | 验收摘要 |
|---|---|---|
| G1 | 后端算法同时落地到 MATLAB 黄金模型与 RTL | 整数/置信度逐像素精确；亚像素/填充满足容差（目标位精确） |
| G2 | 算法接口改为标准 AXI4-Full 数据从接口 + AXI4-Lite 控制接口，DMA 可调用 | AXI4 协议握手/突发/反压/错误响应全部通过 BFM 回归 |
| G3 | RTL 迁移到 SystemVerilog | 全部 RTL 文件为 `.sv`，Verilator lint 通过，现有回归不回退 |
| G4 | 输出与 MATLAB 黄金模型基本一致 | 见 5.3 量化验收标准；修复帧末像素 |
| G5 | 规格先确认后实施 | 本文确认后方才改代码，之后可由子代理并行执行 |

### 1.3 总体架构

```
   AXI4-Lite             +---------------------- sgm_top.sv -----------------------+
   slave (CSR) ========> |  sgm_axi_slave.sv: CSR 寄存器, 状态/错误, 控制           |
                         |                                                        |
   AXI4-Full             |  +-------------+   +-----------+   +----------------+    |
   slave (64-bit) =====> |  | 输入 FIFO    |-->| 灰度对    |-->| sgm_core.sv    |    |
   - INPUT 窗口(只写)    |  | (写通道)     |   | ->5x5     |   | 4路径SGM + WTA |    |
   - OUTPUT 窗口(只读)   |  +-------------+   | census    |   +-------+--------+    |
                         |                    | (左右各1) |           | d*,Ssum    |
                         |                    +-----------+           v             |
                         |  +-------------+   +------------------------------+     |
                         |  | 输出 FIFO    |<--| sgm_backend.sv               |     |
                         |  | (读通道)     |   | 置信度 / 亚像素 / 空洞填充    |     |
                         |  +-------------+   | (+可选3x3中值)                |     |
                         |                    +------------------------------+     |
                         +--------------------------------------------------------+
```

- 数据面采用**流式窗口**：DMA 按顺序写输入流、按顺序读输出流，模块内部只需 FIFO + 行缓冲，
  不需要整帧 BRAM。640×480、D=32 下新增存储主要是 census 行缓冲、后端行缓冲与 AXI FIFO（见第 6 节）。
- 控制面使用**独立 AXI4-Lite 从端口**（32-bit），AXI4-Full 端口只承载输入/输出像素流窗口。
- 旧接口模块 `sgm_new_4` 保留为兼容包装（整数视差输出），原有测试平台可继续运行；
  新集成一律使用 `sgm_top`。

---

## 2. 算法规格（MATLAB 与 RTL 共用）

### 2.1 输入灰度 → 5×5 Census（新增前级）

- 输入：左右相机各 8-bit 灰度，光栅序，每像素一对（同一坐标）。
- 5×5 窗口按行优先记 `p11..p55`，中心 `p33` 不参与比较；
  `bit23 = (p11 > p33), bit22 = (p12 > p33), ..., bit0 = (p55 > p33)`，严格大于 `>`，与
  `census_5x5.v` 及 MATLAB `census_5x5_ref` 一致。
- 每幅图最外 2 行、最外 2 列强制 `census = 0`；窗口越界像素在参考模型中按 0 填充，
  但边界输出最终均被强制为 0，因此二者等价。
- 两个相机并行、同延迟处理，输出严格配对的 24-bit census 流；帧尾需完整吐出全部 `W*H` 个像素
  （包括最后 2 行/列，边界置 0），不多不少。
- 实现：新增流式 `census_5x5_stream.sv`（valid/ready 可停顿，每相机 4 行 × 8-bit × W 行缓冲，
  另加水平移位寄存器）；旧 `census_5x5`/`matrix_5x5` 迁移为 SV 后保留用于旧 VESA 流程。
- 验证：黄金模型继续以 `sgm_img_flow.m` 的 `census_5x5_ref` 为准；增加 census 模块输出与
  MATLAB `Lc/Rc` 的逐像素比对（小图与实图）。

### 2.2 匹配代价与 4 路径聚合（保持不变）

- 匹配代价：24-bit census 的汉明距离；左掩码区域 `col < d` 代价置为 `SGM_INVALID_COST = 48`。
- 四路径：`Lr0:(r,c-1)`、`Lr1:(r-1,c-1)`、`Lr2:(r-1,c)`、`Lr3:(r-1,c+1)`；边界 prev 向量全 0；
  递推式与现有 RTL/MATLAB 一致（`P1=3, P2=24`）。
- WTA：`d* = argmin_d Ssum[d]`，平局取较小 `d`；`best = Ssum[d*]`。
- 帧末像素修复：SV 重写时修正输出流水线，帧尾最后一个 WTA 结果必须完整走完后端并送出。

### 2.3 置信度（Winner Margin / Uniqueness）

- `second = min_{d != d*} Ssum[d]`（多重集：若另一视差代价等于 best，则 second = best）。
- `confidence = min(second - best, 255)`，8-bit 无符号。
- `CONF_THRESH`：8-bit 阈值，默认 **8**（可运行时修改；最终默认值可依据实图统计调整）。
- `valid_raw = (confidence >= CONF_THRESH)`。
- 边界：D=1 时 `confidence=0`（当前 D≥2）。
- RTL 建议：第一棵 WTA 树给出 `d*`、`best`；第二级把 `d == d*` 的叶子屏蔽为最大值
  （位宽上限，严格大于任何合法 `Ssum`），再用 log2(D) 级最小值树得到 `second`；可加寄存器切分。
  不得用可能溢出的大数加法替代屏蔽。

### 2.4 亚像素插值（抛物线拟合，Q12.4）

参数：`SUB_FRAC_BITS = 4`（1/16 像素），`SUB_DISP_WIDTH = 16`（Q12.4 无符号，0..4095.9375）。

对每个像素，`c0 = Ssum[d*]`，`c- = Ssum[d*-1]`，`c+ = Ssum[d*+1]`：

1. 若 `d* == 0` 或 `d* == D-1`：`delta_q = 0`（边界不插值）。
2. 否则：
   - `den = 2 * (c- + c+ - 2*c0)`（非负整数；位宽按 `SUM_WIDTH+2` 取）。
   - 若 `den == 0`：`delta_q = 0`。
   - 否则 `num = (c- - c+) * 2^SUB_FRAC_BITS`（有符号）；**四舍五入、半值远离零**：
     `delta_q = sign(num) * floor((abs(num) + den/2) / den)`（`den` 为偶数，`den/2` 整除）。
   - 钳位 `delta_q` 到 `[-2^(SUB_FRAC_BITS-1), +2^(SUB_FRAC_BITS-1)]`，即 `[-8, +8]`。
3. `disp_sub = (d* << SUB_FRAC_BITS) + delta_q`，再钳位到 `[0, (D-1) << SUB_FRAC_BITS]`；
   输出 16-bit 无符号。

公式对应顶点 `x* = (c- - c+) / (2*(c- + c+ - 2*c0))`，向代价更小的一侧偏移。
RTL 除法/舍入必须按上述整数规则执行；可用多周期迭代除法器或查表+乘法，但结果须一致。
`SUBPIXEL_EN=0` 时 `disp_sub = d* << SUB_FRAC_BITS`。

### 2.5 空洞填充（2 轮 3×3 距离加权插值 + 行内回退）

输入为 `disp_sub`（Q12.4）与 `valid_raw`。`HOLE_FILL_EN=1` 时执行以下三步；
`HOLE_FILL_EN=0` 时跳过全部填充：`valid_filled = valid_raw`，
`disp_final = valid_raw ? disp_sub : 0`。

**步骤 1～2：2 轮 3×3 距离加权插值（全局同步更新）**

初始化 `cur_val = disp_sub`、`cur_valid = valid_raw`。执行 `FILL_PASSES = 2` 轮，
每轮对全帧同时计算（同一轮内所有无效像素都只使用上一轮的 `cur_val/cur_valid`，
**不使用本轮刚填入的值**）：

对每个像素 `p = (r,c)`：

1. 若 `cur_valid=1`：`next_val = cur_val`，`next_valid = 1`。
2. 否则检查 3×3 邻域中 8 个邻点（越出图像边界的邻点忽略，只统计 `cur_valid=1` 的邻点）：
   - 权重按距离设置：正交邻点（上、下、左、右）`w = 2`，对角邻点 `w = 1`；
     即卷积核为
     ```text
     1 2 1
     2 0 2
     1 2 1
     ```
     （中心不参与；该权重近似欧氏距离 1 与 √2 的反距离加权）。
   - `num = Σ w_i * cur_val(q_i)`，`den = Σ w_i`（整数）。
   - 若 `den > 0`：`next_val = floor((2*num + den) / (2*den))`
     （Q12.4 整数，四舍五入、半值向上）；`next_valid = 1`。
   - 若 `den = 0`：`next_val = 0`，`next_valid = 0`。
3. 本轮结束后令 `cur_val = next_val`，`cur_valid = next_valid`。

**步骤 3：行内回退（仅针对 2 轮后仍无效的残留空洞）**

以 2 轮后的 `cur_val/cur_valid` 为有效定义，按行独立处理残留空洞：

- 对 `cur_valid=1` 的像素：`disp_final = cur_val`，`valid_filled = 1`。
- 对 `cur_valid=0` 的像素，在行内找最近有效像素：
  - `d_L = min{ k>=1 : cur_valid(c-k)=1 }`，无则 ∞；
  - `d_R = min{ k>=1 : cur_valid(c+k)=1 }`，无则 ∞；
  - 若 `FILL_MAX_DIST > 0`，距离超过它的候选视为不存在。
  - 两侧都不存在：`valid_filled = 0`，`disp_final = 0`。
  - 只有一侧：取该侧 `cur_val`，`valid_filled = 1`。
  - 两侧都存在：
    - `FILL_MODE=0`（默认）：取距离较小侧；`d_L == d_R` 取左侧。
    - `FILL_MODE=1`：`disp_final = floor((v_L*d_R + v_R*d_L + (d_L+d_R)/2) / (d_L+d_R))`
      （Q12.4 无符号，四舍五入）；`valid_filled = 1`。

说明：

- 当前数据下，2 轮 3×3 后仅约 0.44% 的像素仍无效（D=32 为 1,361 像素，D=128 为 1,377 像素），
  其余由步骤 3 行内回退补齐。
- `FILL_MODE` 现在只影响步骤 3 的残留空洞回退，不再改变前两轮 3×3 加权插值。
- 可选的 3×3 中值（`MEDIAN_EN=1`）仍在空洞填充之后执行（见 2.6）。
- 实现：3×3 两轮需要前后行访问，RTL 需增加行缓冲；输出保持光栅序。
  回退阶段沿用行内正/反向扫描。输出与 MATLAB 黄金模型保持逐像素一致。

### 2.6 可选 3×3 中值滤波（默认关闭）

若启用 `BACKEND_CFG.MEDIAN_EN`：对填充后的 `disp_final` 做 3×3 中值：
- 只统计邻域中 `valid_filled=1` 的像素；
- 候选数为 0：`valid_filled=0, disp_final=0`；
- 否则取排序中值（偶数个取中间两个的平均，四舍五入，Q12.4 无符号）；
- 需要额外约 2 行缓冲与 2 行延迟。

### 2.7 输出数据格式

每像素一个 64-bit 输出字：

| 位域 | 名称 | 说明 |
|---|---|---|
| `[15:0]` | `disp_int` | WTA 整数视差（0..D-1） |
| `[31:16]` | `disp_sub` | 亚像素结果（Q12.4，填充前） |
| `[39:32]` | `confidence` | winner margin，饱和到 255 |
| `[40]` | `valid_raw` | margin ≥ 阈值 |
| `[41]` | `valid_filled` | 填充/中值后结果有效 |
| `[47:42]` | 保留 | 0 |
| `[63:48]` | `disp_final` | 填充（及可选中值）后的 Q12.4 视差 |

`SUBPIXEL_EN=0` 时 `disp_sub`/`disp_final` 仍为 Q12.4 编码。

### 2.8 参数与默认值

| 参数/寄存器 | 默认 | 说明 |
|---|---|---|
| `IMG_WIDTH` / `IMG_HEIGHT` | 640 / 480 | 综合期参数（CSR 只读回读） |
| `MAX_MATCH_DEPTH_WIDTH` | 5 | D = 32；可选 6/7 |
| `SGM_P1` / `SGM_P2` / `SGM_INVALID_COST` | 3 / 24 / 48 | 与现有模型一致 |
| `SUB_FRAC_BITS` | 4 | 亚像素小数位 |
| `CONF_THRESH`（CSR） | 8 | 置信度阈值 |
| `SUBPIXEL_EN` / `HOLE_FILL_EN` / `MEDIAN_EN` | 1 / 1 / 0 | 后端开关 |
| `FILL_MODE` / `FILL_MAX_DIST` | 0 / 0 | 残留空洞行内回退：0 最近邻 / 1 线性；搜索距离 0=整行 |

---

## 3. AXI 接口规格

### 3.1 端口与时序

- 单一时钟 `aclk`，低有效复位 `aresetn`（异步复位、同步释放）；AXI4-Full、AXI4-Lite、数据通路同域。
- 默认总线参数：`AXI_ADDR_WIDTH=32`、`AXI_DATA_WIDTH=64`、`AXI_ID_WIDTH=4`；
  `AXIL_ADDR_WIDTH=8`、AXI4-Lite 数据宽度 32-bit。
  （未指定时的默认：64-bit AXI4-Full 数据宽度、1 像素/拍；见第 9 节。）
- **AXI4-Full 从端口 `s_axi_*`**（显式扁平端口）：

| 通道 | 信号 |
|---|---|
| AW | `awid, awaddr, awlen, awsize, awburst, awlock, awcache, awprot, awqos, awregion, awvalid, awready` |
| W | `wdata, wstrb, wlast, wvalid, wready`（AXI4 无 WID） |
| B | `bid, bresp, bvalid, bready` |
| AR | `arid, araddr, arlen, arsize, arburst, arlock, arcache, arprot, arqos, arregion, arvalid, arready` |
| R | `rid, rdata, rresp, rlast, rvalid, rready` |

- **AXI4-Lite 从端口 `s_axil_*`**：

| 通道 | 信号 |
|---|---|
| AW | `awaddr[AXIL_ADDR_WIDTH-1:0], awprot[2:0], awvalid, awready` |
| W | `wdata[31:0], wstrb[3:0], wvalid, wready` |
| B | `bresp[1:0], bvalid, bready` |
| AR | `araddr[AXIL_ADDR_WIDTH-1:0], arprot[2:0], arvalid, arready` |
| R | `rdata[31:0], rresp[1:0], rvalid, rready` |

- AXI4-Full 协议要求（由 BFM 验证）：
  - `VALID` 拉高后在 `READY` 之前不得撤销，且地址/控制/数据保持不变；
  - `AW` 与 `W` 可同时到达，也支持 `W` 先于 `AW`（前端需缓冲，见 3.6）；
  - 每笔写突发在 `WLAST` 后返回且仅返回一个 `B` 响应；
  - 读通道按序返回 `ARLEN+1` 拍，最后一拍 `RLAST=1`；
  - `BID/RID` 回显对应 `AWID/ARID`；单笔在途、不支持乱序/交织（用 AWREADY/ARREADY 反压）；
  - 协议异常（W 数量与 AWLEN 不符、WLAST 位置错误等）：置错误状态、以错误响应收尾并丢弃/清空该突发；
    BFM 需覆盖。
- AXI4-Lite 协议要求：单拍 32-bit 读写；`WSTRB` 按字节写；`AW/W` 到达顺序任意；
  `B/R` 在对应通道握手后有效；未对齐/未映射地址返回 `SLVERR`（`RRESP/BRESP=2'b10`）。

### 3.2 AXI4-Full 地址空间（数据窗口）

| 区域 | 地址范围 | 方向 | 说明 |
|---|---|---|---|
| INPUT | `0x0100_0000 ~ 0x01FF_FFFF` | 只写 | 输入像素流窗口（16 MB） |
| OUTPUT | `0x0200_0000 ~ 0x02FF_FFFF` | 只读 | 输出像素流窗口（16 MB） |

- 窗口为**顺序流窗口**：区域内地址偏移被忽略（仅检查 8 字节对齐与整笔突发不越出窗口），
  写/读顺序即像素光栅顺序；每帧从窗口内任一 8 字节对齐地址开始均可，按 beat 计数，
  每帧恰好 `W*H` 拍。DMA 可按递增地址发突发（遵守 AXI 4KB 边界规则即可）。
- 合法访问：写 INPUT、读 OUTPUT。写只读区、读只写区、未映射地址：`SLVERR`。
- 粒度：仅 `AWSIZE/ARSIZE = 3`（8 字节）、8 字节对齐、`BURST=INCR`、`LEN=0..255`；
  `WSTRB` 必须全 1；违反则 `SLVERR`。`CACHE/PROT/QOS/REGION` 忽略；`LOCK=1` 不支持（`SLVERR`）。
- 地址/突发跨窗口边界：`SLVERR`。

### 3.3 AXI4-Full 输入拍格式

每个 64-bit 输入拍 = 1 个像素的左右灰度对：

| 位域 | 含义 |
|---|---|
| `[7:0]` | 左图 8-bit 灰度 |
| `[15:8]` | 右图 8-bit 灰度 |
| `[63:16]` | 保留，写 0（忽略） |

顺序：行优先光栅序 `(r=0,c=0), (r=0,c=1), ... (r=H-1,c=W-1)`，共 `W*H` 拍/帧。
模块内部完成 2.1 的 census，再进入 SGM。

### 3.4 AXI4-Full 输出拍格式

每拍 1 个像素的 64-bit 结果字（字段见 2.7），光栅序，共 `W*H` 拍/帧。

### 3.5 AXI4-Lite CSR 寄存器表（32-bit，按 4 字节对齐）

| 偏移 | 名称 | 访问 | 默认 | 字段 |
|---|---|---|---|---|
| `0x00` | `CTRL` | W1S | 0 | `[0] START` 启动一帧（自清零）；`[1] SOFT_RESET` 复位数据通路与 FIFO（自清零，CSR 保留）；`[2] ABORT` 中止当前帧（自清零） |
| `0x04` | `STATUS` | R/W1C | 0 | `[0] BUSY`；`[1] DONE`（帧最后一个输出拍被读走后置 1，W1C）；`[2] ERR_PROTOCOL`；`[3] ERR_OVERFLOW`（帧内输入超过 W*H 拍）；`[4] ERR_UNDERFLOW`（读超出帧输出拍数/无帧可读）；`[5] ERR_FRAME_ABORT`；其余 0 |
| `0x08` | `CONF_THRESH` | RW | 8 | `[7:0]` 置信度阈值（>255 截断，读回 8 位） |
| `0x0C` | `BACKEND_CFG` | RW | `0x3` | `[0] SUBPIXEL_EN`；`[1] HOLE_FILL_EN`；`[2] MEDIAN_EN`（如实现）；`[3] FILL_MODE`（残留空洞回退：0 最近邻/1 线性）；其余 0 |
| `0x10` | `FILL_MAX_DIST` | RW | 0 | `[11:0]` 最大填充距离，0=整行 |
| `0x14` | `FRAME_COUNT` | RO | 0 | 已完成帧计数（32-bit 回绕） |
| `0x18` | `CAP0` | RO | - | `[15:0] IMG_WIDTH`，`[31:16] IMG_HEIGHT` |
| `0x1C` | `CAP1` | RO | - | `[7:0] MAX_MATCH_DEPTH_WIDTH`，`[15:8] SUB_FRAC_BITS`，`[23:16]=0`，`[31:24] VERSION=0x01` |
| `0x20` | `CAP2` | RO | - | `[7:0] AXI_DATA_WIDTH/8`，`[15:8] AXI_ID_WIDTH`，`[31:16]=0` |
| `0x24` | `ERR_INFO` | RO | 0 | 最近一次错误的地址/突发信息（可选，调试用） |

- 写 RO 寄存器/保留位：忽略（`OKAY`）；读未映射偏移：返回 0、`OKAY` 或 `SLVERR`；
  建议：4 字节对齐且地址在 0x00~0xFF 内，未定义偏移读 0、写忽略、响应 `OKAY`；未对齐返回 `SLVERR`。
- `START`：写入 1 后 `BUSY=1`，开始接收本帧 `W*H` 输入拍并产生输出；
  帧最后一个输出拍在 R 通道被接受后置 `DONE`、清 `BUSY`、`FRAME_COUNT++`。
  未 `START` 时写 INPUT：返回 `SLVERR` 并置 `ERR_PROTOCOL`（推荐顺序：配置 CSR → `START` →
  写输入帧 → 读输出帧）。BFM 需测试 W 先于 AW、反压等边界。
- 一帧在途：`BUSY=1` 时再次 `START` 忽略并置 `ERR_PROTOCOL`；`DONE` 后可 `START` 下一帧
  （可重新配置 CSR）。
- `ABORT`/`SOFT_RESET`：若 AXI 突发在途，先进前端完成/错误收尾（写返回 B、读以 `RLAST` 结束），
  再复位数据通路；具体时序用 BFM 验证。
- 中断：本版不提供 `irq` 端口（可选扩展；轮询 `STATUS.DONE`）。

### 3.6 缓冲、反压与吞吐

- 输入前端 FIFO：≥ 256 深 × 64-bit（容纳 W 先于 AW 的整笔最大突发），另设内部处理 FIFO；
  输出 FIFO：64~256 深 × 64-bit。
- 全链路**无损反压**：DMA 读慢 → 输出 FIFO 满 → backend 停顿 → core 停顿（valid/ready 或全局 `ce`）
  → 输入 FIFO 满 → `s_axi_wready` 拉低；不得丢拍/错位。
  输入不足时 core 等待（流水线气泡），`RVALID` 在输出数据就绪前保持低。
- 吞吐：稳态 ≤ 4 拍/像素（与现有 core 一致），640×480 每帧约 1.23M 拍；
  AXI 64-bit 每拍 1 像素的传输能力远高于此。census 前级增加约 2 行 + 2 像素延迟，
  2 轮 3×3 空洞填充流水线增加约 17 行启动延迟（实图 `start→first_out` 约 10,887 拍，
  稳态吞吐不变；中值另加约 2 行）。
- 单时钟域，综合目标时钟频率由实现后报告（不设硬性 Fmax 门槛，但不得劣化现有 4 拍/像素吞吐）。

### 3.7 兼容旧接口

- `sgm_new_4` 保留原端口与整数视差输出（内部复用新 SV core，输入端仍为 24-bit census 对），
  通过旧测试平台；新功能（灰度 census、置信度、亚像素、填充）仅从 `sgm_top` 提供。
- `sgm_new_3`、`sgm_new_5` 兼容包装保留（迁移为 `.sv`）。
- `sgm_data_engine`、`census_5x5`、`matrix_5x5`、`rgb2gray`、`VESA_AXI_v_3_0` 一并迁移为 SV；
  缺失的 `FIFO_8w1024d`、`fifo_256b6d`、`fifo_24b6d` 以自写参数化 SV FIFO 补齐（保持原模块名/端口），
  使全仓库 RTL 可独立编译。

---

## 4. SystemVerilog 迁移计划

### 4.1 文件规划（`RTL/`）

| 新文件 | 来源/职责 |
|---|---|
| `sgm_pkg.sv` | 版本常量、状态/错误枚举、参数与类型（可综合子集） |
| `census_5x5_stream.sv` | 新增：流式灰度→5×5 census（双相机、valid/ready、可停顿），规则见 2.1 |
| `sgm_core.sv` | `sgm_new_4.v` 的 SV 重写：4 路径 SGM + WTA，增加停顿支持（valid/ready 或 `ce`），修复帧末像素；输出 `d*`、`best`、`Ssum`/邻域代价与 `second` 所需数据 |
| `sgm_backend.sv` | 置信度、亚像素、空洞填充（+可选中值），含行缓冲 |
| `sgm_axi_slave.sv` | AXI4-Full 协议前端（输入/输出 FIFO、反压、错误响应） |
| `sgm_axil_slave.sv` | AXI4-Lite CSRs、START/DONE/错误状态、后端配置寄存器 |
| `sgm_top.sv` | 集成顶层：`s_axi_*` + `s_axil_*` + 参数；例化 slave + census + core + backend |
| `sgm_new_4.sv` | 兼容旧端口的包装（实例化 core，整数视差输出），供旧测试平台 |
| `sgm_new_3.sv` / `sgm_new_5.sv` | 兼容包装（SV） |
| `sdp_ram.sv` | 现有 RAM（SV；或参数化 `sync_ram_sdp`） |
| `census_5x5.sv` / `matrix_5x5.sv` / `rgb2gray.sv` | SV 迁移（旧 VESA 流程保留）；FIFO 黑盒补齐 |
| `sgm_data_engine.sv` / `VESA_AXI_v_3_0.sv` / `signal_sync.sv` | SV 迁移 |
| `fifo_sync.sv` 或 `fifo_*.sv` | 参数化 SV FIFO，替代缺失黑盒（保持原模块名/端口以便替换） |

旧 `.v` 文件：迁移并回归通过后删除（git 历史保留）。

### 4.2 编码约定

- 可综合 SV-2012 子集：`logic`、`always_ff`、`always_comb`、`typedef enum logic`、`generate`、
  `localparam int`、packed struct（仅模块内部；顶层端口保持扁平信号，兼容 Verilog 测试平台）。
- 不强制使用 `interface`；不用类/动态数组。可为 AXI 端口另加可选 interface wrapper，不纳入核心验收。
- 统一复位风格并写入文档；所有组合块赋默认值，避免锁存器；所有计数器/状态有明确位宽与复位。
- 保持原 `sgm_new_4` 参数名/默认值；兼容包装的端口名/时序语义保证旧测试平台可用。
- 工具兼容：Verilator 5.020（主）、Icarus Verilog 12.0（`-g2012` 兼容子集）、ModelSim 2020.4（可选）；
  Verilator `--lint-only -Wall` 的告警需说明或消除。

---

## 5. 验证与验收标准

### 5.1 MATLAB 黄金模型

- 扩展 `Verification_model/sgm_img_flow.m`（或新增 `sgm_backend_ref.m` 并调用），按第 2 节规则产生：
  `disp_int`、`confidence`、`valid_raw`、`disp_sub`、`disp_final`、`valid_filled`；
  输出各阶段期望 hex 与 `.mat`（保留或不破坏现有 `img_exp_disp.hex`）。
- 更新 `sgm_4path_prototype.m` 小配置模型并生成对应后端参考。
- 黄金模型独立实现（向量化或逐像素），用已知小样例手算校验公式；随机种子固定可复现。
- 若 MATLAB 使用浮点计算亚像素，**必须最终量化到与 RTL 相同的整数规则**（2.4）；浮点仅作中间验证。

### 5.2 RTL 仿真

- 主验证平台：Verilator 5.020 + C++ AXI4-Full/AXI4-Lite master BFM（`Simulation/verilator/` 或 `Bench/`）：
  - 写输入突发（随机 burst 长度、随机 WREADY 反压、AW/W 顺序变化）；
  - 读输出突发（随机 ARLEN、随机 RREADY 反压）；AXI4-Lite CSR 读写（含 WSTRB）；
  - 检查 AXI 协议规则（VALID 保持、RLAST、B 响应、ID 回显、突发计数、无错误响应）；
  - 输出逐像素对比 MATLAB 参考。
- 测试矩阵：
  1. 小配置算法回归（32×12，D=32，灰度输入）：census、整数 WTA、置信度、亚像素、填充逐阶段比对；
  2. 实图整帧（640×480，D=32）：全阶段对比与指标（目标 0/307,200 失配，含帧末像素）；
  3. D=64/128 小图回归（位宽/参数化；640×480 D=128 作为可选长测）；
  4. 后端开关组合：SUBPIXEL_EN、HOLE_FILL_EN、FILL_MODE、CONF_THRESH、MEDIAN_EN（如实现）；
  5. AXI 异常：错误方向访问、非法 burst/size/对齐、未 START 写、帧内超量写、读超量、
     ABORT/SOFT_RESET、W-before-AW、反压停顿、WLAST 错误；
  6. 旧回归：`tb_sgm_new_4_algo`、`tb_sgm_new_4_img`（包装输出；期望修复后 0 失配或保持旧行为）、
     `tb_sgm_new_4`、`tb_sgm_data_engine_func`、`tb_rgb2gray` 保持 PASS；
  7. Verilator lint 通过。
- 交叉仿真：Verilator 为主；Icarus 跑小配置或旧回归；ModelSim 可选（不阻塞验收）。

### 5.3 一致性验收标准（允许容差，D8）

| 输出 | 验收标准 | 目标 |
|---|---|---|
| `disp_int` | 0 失配（逐像素位精确） | 0 |
| `confidence`、`valid_raw` | 0 失配（逐像素位精确） | 0 |
| `disp_sub`（Q12.4） | MAE ≤ 1 LSB（0.0625 px），最大绝对误差 ≤ 2 LSB（0.125 px） | 0 失配 |
| `disp_final`（Q12.4） | MAE ≤ 2 LSB（0.125 px），最大绝对误差 ≤ 4 LSB（0.25 px），误差 >1 LSB 的像素 ≤ 1% | 0 失配 |
| `valid_filled` | 失配率 ≤ 0.1% | 0 失配 |

- 若实际 RTL 与 MATLAB 按同一整数规则实现，以上应达到 0 失配；容差是验收底线，不是设计目标。
- 报告需给出每阶段失配数、MAE、RMS、最大误差、失配分布/直方图，以及置信度/填充统计
  （有效像素比例、填充像素数、置信度均值/直方图）。
- 整数阶段若出现失配视为功能错误（必须修复），不能用容差掩盖。

### 5.4 文档更新

- `README.md` / `README.zh-CN.md`：新架构、AXI4-Full/AXI4-Lite 接口、CSR 表、后端算法、验证结果、目录结构。
- `docs/`：本规格定稿、实现说明、资源与时序报告。
- 测试日志/指标写入 `test_img/disparity/` 或新建 `reports/`。

---

## 6. 资源与时序预估（D=32，640×480）

| 项 | 现有 | 新增/变化 |
|---|---|---|
| SGM 行缓冲 | 3×2×640×32×6 bit ≈ 40 BRAM(18Kb)（旧文档估算） | 实测/实现为 7-bit LR 字：3×2×640×32×7 bit ≈ 860,160 bit ≈ 47 BRAM(18Kb)；SV core |
| Census 前级 | 旧 VESA 流程已有（未纳入现有 SGM 流程） | 每相机 5 行 × 8bit × 640 = 25,600 bit；双相机约 51,200 bit ≈ 3 BRAM + 移位寄存器 |
| 后端行缓冲 | 0 | 2 轮 3×3 填充：4 行 raw ring（41b）+ 3 行 pass1 ring（58b）+ 1 行 pass2（58b）+ 4 行 fill ring（58b）+ left_buf（28b），行为级数组约 419,840 bit ≈ 52.5 KiB；中值另加约 2 行 × 16-bit |
| AXI FIFO | 0 | 输入 256×64-bit ≈ 2 BRAM + 处理 FIFO；输出 64~256×64-bit ≈ 1~2 BRAM |
| 除法器（亚像素） | 0 | 迭代式小型除法器或 LUT+乘法 |
| 关键路径 | WTA 树 log2(D) | 新增第二最小值树、除法器（可多周期）；保持 4 拍/像素目标 |

注：未综合，最终资源/频率以实际实现报告为准；后端每像素有 4 拍余量，必要时增加流水级。

---

## 7. 实施里程碑（确认后由子代理并行执行）

| 阶段 | 任务 | 主要产物 | 建议负责 |
|---|---|---|---|
| M0 | 规格定稿、接口/位宽冻结 | 本文件定稿 | Lead + 用户确认 |
| M1 | MATLAB 黄金模型后端 + 灰度/Census 参考与测试向量 | `Verification_model/` 新参考/脚本/hex | 子代理 A（写范围 `Verification_model/`） |
| M2 | SV core/backend/census 前端（无 AXI），小配置位精确闭环 | `RTL/sgm_pkg.sv`、`sgm_core.sv`、`sgm_backend.sv`、`census_5x5_stream.sv` | 子代理 B（写范围新 SV 核心文件） |
| M3 | AXI4-Full/AXI4-Lite slave + `sgm_top` + BFM/测试 | `RTL/sgm_axi_slave.sv`、`sgm_axil_slave.sv`、`sgm_top.sv`、`Bench/`/`Simulation/` 新测试 | 子代理 C（写范围 AXI/top/测试脚本） |
| M4 | 其余 RTL SV 迁移 + FIFO 补齐 + 旧回归 | 其余 `.sv`、FIFO 模块、脚本更新 | 子代理 B/D |
| M5 | 集成回归（小配置 + 实图 + AXI 异常 + lint）与指标报告 | 日志、指标、报告 | 子代理 C + Lead |
| M6 | 文档更新与最终验收 | README、报告、提交 | Lead |

写范围按文件/目录划分；共享接口（CSR 映射、拍格式、模块端口、舍入规则）以本文件为准；
集成与最终 diff 审查由 Lead 负责。

---

## 8. 风险与缓解

| 风险 | 影响 | 缓解 |
|---|---|---|
| 亚像素除法器/舍入与 MATLAB 不一致 | 亚像素 1~2 LSB 偏差（在容差内，但应尽量消除） | 整数定点规则；除法器用参考向量覆盖边界；逐位比对 |
| Census 前级与 MATLAB 边界规则不一致 | 边界像素/整帧失配 | 复用 `census_5x5_ref` 规则；单独比对 `Lc/Rc`；覆盖最后两行/列与帧尾冲刷 |
| 空洞填充行缓冲反压导致丢拍/死锁 | 读慢时错位 | 全链路 valid/ready（或全局 CE）+ 随机 rready 压力测试 |
| 帧末像素修复影响旧流水 | 旧回归失配 | 旧算法回归定位；帧尾单独覆盖 |
| W 先于 AW、反压、突发边界 | AXI 合规性/死锁 | 256 深前端 FIFO + 随机 BFM 顺序与反压测试 |
| Census/后端行缓冲增加 BRAM | 资源超预算 | 流式架构无整帧缓存；资源报告列明增量 |
| Icarus SV 支持有限 | 交叉仿真失败 | 限定 SV-2012 子集；Verilator 为主，Icarus 只做兼容回归 |
| 旧 `sgm_data_engine` 依赖缺失 FIFO | 全仓库编译不过 | 参数化 SV FIFO 补齐黑盒 |

---

## 9. 待最终确认事项

已确认 D1~D8 见文首。以下为未明确项的默认取值，若无异议将按此实施：

| 编号 | 事项 | 默认取值 | 说明 |
|---|---|---|---|
| C1 | AXI4-Full 数据宽度/地址/ID | 64-bit / 32-bit / 4-bit | 每拍 1 像素；如需要 128-bit（每拍 2 像素）请说明 |
| C2 | AXI4-Lite 地址宽度 | 8-bit（寄存器 0x00~0xFF） | 32-bit 数据 |
| C3 | 输入拍打包 | 1 像素/拍（低 16 bit 有效），每帧 `W*H` 拍 | 可改为 4 像素/拍（64 bit 全用），但需处理帧尾非 4 倍数 |
| C4 | 时钟/复位 | 单时钟 `aclk`，低有效异步复位 `aresetn` | AXI4-Full/Lite/数据通路同域 |
| C5 | 输入顺序与握手流程 | 配置 CSR → START → 写 W*H 拍 → 读 W*H 拍 | 未 START 写返回 SLVERR；一帧在途 |
| C6 | 帧完成判定 | 最后一个输出拍在 R 通道被接受后 DONE | 若需提前在内部处理结束时置 DONE 可说明 |
| C7 | 容差数值 | 见 5.3 表 | 若要求更严（如全部 0 失配）或更宽请说明 |
| C8 | 中值滤波 | 默认关闭、作为可选实现（若时间允许） | 是否必须实现请说明 |
| C9 | 旧 `.v` 文件处理 | 迁移并回归通过后删除，git 历史保留 | 也可保留在 `RTL/legacy/` |
| C10 | AXI4-Full 地址窗口 | INPUT `0x0100_0000`，OUTPUT `0x0200_0000`，各 16 MB | 可调整基址/大小 |

**请确认：是否按本规格 v0.2（含 C1~C10 默认值）开始实施？** 确认后 Lead 定稿并将任务拆分给子代理执行。

---

## 10. 确认后的首批动作

1. 用户确认/修改第 9 节后，Lead 定稿本文件并冻结接口（CSR 映射、拍格式、端口名、位宽、舍入规则）。
2. 按第 7 节拆分任务，建立共享任务板与写范围，启动子代理：
   A：MATLAB 黄金模型；B：SV core/backend/census；C：AXI/top/BFM；D：其余迁移/回归。
3. 先做小配置（32×12）端到端闭环（含灰度→census），再跑 640×480 实图整帧。
4. 全部回归与文档更新完成后，汇总指标、审查 diff、提交最终验收。
