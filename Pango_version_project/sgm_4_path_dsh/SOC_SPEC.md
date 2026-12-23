# SGM 立体匹配 SoC 功能规格说明书

文档编号：`SGM-SOC-FSPEC-001`  
版本：`2.0`（PG2L200H / 盘古200K MINI 实施基线）  
日期：2026-12-22  
状态：功能规格已统一到四路径D=64原版、HMIC_S v1.16a Standard AXI4、1080p60直接TMDS与J26双摄。实现/构建证据见 [迁移记录](MIGRATION_PG2L200H.md)，相机电气见 [模组接口分析](CAMERA_MODULE_INTERFACE.md)。

> **2.0基线摘要**
> - 目标板：盘古200K MINI（MES2L676-100HP-MINI），实际器件 **PG2L200H-6-FBB676**，PDS 2025.2。信号引脚只采用盘古MINI官方映射，不复用旧PGL50H或200Pro+的LOC。
> - 算法：直接采用既有**四路径、D=64原版**，`MAX_MATCH_DEPTH_WIDTH=6`；不创建D=32两路径设计或新黄金模型，既有四路径MATLAB/RTL回归为数值基线。
> - DDR3：**Logos2 HMIC_S v1.16a Controller+PHY、Standard AXI4**，32-bit DDR3、125 MHz参考、1000 Mbps、256-bit用户数据、30-bit字节地址；旧例程Simplified AXI只作平台基线，不作最终接口。
> - 视频：最终 **1920×1080@60、148.5 MHz像素、FPGA GTP_OSERDES直接TMDS差分输出**；参考例程720p60/MS7210仅作历史或工具烟测，不作最终规格。
> - 相机：双OV5640模组接 **J26**。模组内部DOVDD=2.8 V、DVDD=1.5 V；FPGA J26所在L7固定按3.3 V Bank。已批准的电气profile为FZ公开上板工程实际FDC取值：全部LVCMOS33/VCCIO3.3、DVP/HREF/VSYNC输入寄存器、RESET/SCL输出4mA FAST、SDA双向4mA FAST；详见活动约束`constraints/camera_j26_pg2l200h.fdc`。
> - 振荡器/PWDN/XCLK/I2C上拉在相机模组上；FPGA不驱动XCLK/PWDN。DVP与I2C高电平为模组2.8 V侧，接口可靠性仍按模组分析§6作为上板验证项。

---

## 1. 文档约定

- **必须 / MUST**：实现和验收的强制要求。
- **应 / SHOULD**：除非有记录的工程理由，否则应满足。
- **可 / MAY**：可选实现方式，不约束内部结构。
- 逻辑地址均为**字节地址**。HMIC_S v1.16a Standard AXI4的实际地址为30-bit字节地址、INCR、ID8-bit、数据256-bit；实际能力上限/响应语义由DDR桥验证并封装，不允许散落到算法模块。
- “原始帧”指摄像头未经校正的 RGB565 帧；“校正帧”指完成立体校正后的 8-bit 灰度帧及其有效掩码。
- “计算链路”指 `pair_window_ctrl → rectification_engine → SGM → pseudo-color writer`；“显示链路”指 DDR 帧缓冲到 HDMI 的组合输出。

本规格是PG2L200H的RTL/功能与板级集成基线。算法模块保持可移植语义；器件相关差异只放在板级时钟/复位、DDR、相机IO、显示PHY和工具适配层。

---

## 2. 范围、目标与非目标

### 2.1 目标

构建一个双 OV5640 输入的立体匹配 SoC：

1. 双路独立时钟的 OV5640 原始 RGB565 图像采集到片外 DDR3；
2. HDMI 实时显示左右原始画面；
3. 按可配置时间戳窗口筛选左右帧对，计算忙时只保留最新有效帧对并丢帧；
4. 使用复合立体校正 LUT 对选中帧对做双线性校正，输出 8-bit 灰度帧和 `rect_valid` 掩码；
5. 使用冻结算法后端 + **D=64、四路径** SGM（原版）计算最终视差；
6. 输出固定 32 级 jet 伪彩色 RGB565 视差图，叠加到 HDMI 参考布局位置；
7. 保留 64-bit AXI4-Full 数据接口和 AXI-Lite 控制接口，由 FSM 配置器驱动 SGM；
8. 通过 UART 输出状态、性能/丢帧统计并接收控制命令；
9. 从板载 Flash 逻辑分区读取左右相机校正 LUT。

### 2.2 本规格覆盖

- 模块划分、数据流、状态机行为、接口协议、内存布局、数据格式；
- 伪彩色、无效像素遮黑、时间戳窗口、统计与错误处理；
- 功能仿真/黄金参考验收标准；
- 面向 PG2L200H-6-FBB676 / PDS 2025.2 的端口、约束、资源/时序检查点；功能验证暂不作为当前交付门，但RTL语义仍以此为准。

### 2.3 本规格不覆盖

- 已验证的板级物理引脚表本身由`constraints/`维护；J26与DDR/时钟/UART的LOC可用，HDMI输出、完整SoC顶层I/O位置仍需集成时冻结；
- PLL/FIFO/RAM及AXI互连/DMA的具体IP选型与生成步骤由实现记录/技能文档维护；
- 开源总线库/厂商加密IP的许可证、综合适配与适配层实现；
- Flash 比特流镜像打包工具、烧录工具与具体 Flash 指令实现；
- 以太网帧输出、RJ45、主机上位机软件；
- 真实开发板上的最终帧率承诺、实测信号完整性/吞吐验证与长期稳定性（当前验收仅要求可打开工程、时序和资源报告）。

### 2.4 已知限制

1. 左目 `rectification_lut_left.raw` 的 Q4.3 `dx` 在 `x=0..6, y≈470..479` 饱和于 `+15.875 px`，相对浮点 map 最大误差约 1.086 px（38 个像素 >0.1 px）。**实现直接使用 raw，不修正、不扩位**。
2. 校正映射存在源坐标越界边缘；严格版以 `rect_valid=0` 遮黑。SGM 仍以灰度 0 参与这些位置的计算。
3. 当前D=64四路径保持原数值语义；不新造D=32两路径基线。既有RTL/MATLAB位精确回归是算法正确性依据，功能仿真不在当前静态交付门内。
4. 摄像头约 60 Hz，SGM 计算能力取决于后续目标时钟与资源；允许原始画面实时、伪彩色延迟和忙时丢帧。
5. 已得到独立D=64评估工程时序/资源及HMIC BIST结果，但最终整机Fmax/资源/帧率必须以待验收的整机工程报告为准。

---

## 3. 系统总体架构

### 3.1 顶层数据流

![SGM 立体匹配 SoC 功能架构图：双 OV5640 采集、DDR3 逻辑帧缓冲、时间戳窗口、共享双目校正、D=64 四路径 SGM、jet RGB565 伪彩色输出、HDMI 叠加、UART 控制与 Flash 参数加载](diagrams/soc_architecture.svg)

*图 3-1　SGM 立体匹配 SoC 功能架构（逻辑视图，已更新为PG2L200H / D64四路径 / 1080p60 TMDS / J26双摄；① 摄像头采集与原始帧缓冲，② 时间戳窗口与双目校正，③ D=64 四路径 SGM 与伪彩色输出，④ HDMI 叠加与原始画面实时显示，⑤ Flash 参数加载与 UART 控制/遥测）。*

### 3.2 两条相互解耦的链路

- **显示链路**：摄像头写入原始 DDR 缓冲，HDMI 总是读取各自最新完整原始帧；不等待校正、帧对窗口或 SGM。无可用帧时显示黑。
- **计算链路**：一次只允许一个帧对处于“校正 + SGM + 输出写回”流程。新到达的有效帧对可替换尚未启动的候选帧对，不能覆盖正在使用或显示正在读取的缓冲。

---

## 4. 全局固定参数

| 名称 | 基线值 | 说明 |
|---|---:|---|
| `IMG_WIDTH` | 640 | 固定 |
| `IMG_HEIGHT` | 480 | 固定 |
| `RAW_PIXEL_BITS` | 16 | 原始 RGB565 |
| `GRAY_BITS` | 8 | Census/SGM 输入 |
| `D` | 64 | `MAX_MATCH_DEPTH_WIDTH=6`；四路径原版 |
| `SGM_P1` | 3 | 冻结 |
| `SGM_P2` | 24 | 冻结 |
| `SGM_INVALID_COST` | 48 | 冻结，与当前最新 `RTL/sgm_top.sv` 默认一致 |
| `SUB_FRAC_BITS` | 4 | 后端 Q12.4 视差 |
| `CONF_THRESH_DEFAULT` | 8 | 冻结默认 |
| `BACKEND_CFG_DEFAULT` | `4'b0011` | subpixel+hole fill；中值默认关，最近的残留回退模式 |
| `FILL_MAX_DIST_DEFAULT` | 0 | 冻结默认 |
| 原始帧缓冲数/相机 | 4 | 4×614,400 B 有效数据，1 MiB 槽位 |
| 校正帧缓冲/相机 | 1 | 仅单帧对计算在途 |
| 伪彩色显示缓冲 | 3 | 写/最新/显示引用 |
| `CAM_WARMUP_FRAMES` | 10 | 每相机初始化后丢弃前 10 个完整帧再发布 |
| 时间戳 tick | 1 ms | 参数化，从实际逻辑时钟频点产生；不写死旧100 MHz |
| 阈值默认/范围 | 20 ms / 0–1000 ms | 严格 `|Δt| < threshold`；0 表示不接受任何帧对 |
| UART | 115200 8N1 | ASCII 行协议 |
| HDMI 时序 | 1080p60 参考时序 | 2200×1125 total，有效 1920×1080 |
| Jet 调色板 | 32 项固定 RGB565 ROM | 见附录 A |

SGM 冻结部分的完整数值规则以现有 [后端/AXI 规格](../../docs/SPEC_backend_axi_sv.md)、[`RTL/sgm_top.sv`](../../RTL/sgm_top.sv)、[`RTL/sgm_backend.sv`](../../RTL/sgm_backend.sv) 与MATLAB四路径黄金模型为准。原版四路径语义不变；`pango/rtl`优化部署核在D=64下与既有黄金一致。

---

## 5. 时钟域、复位与上电初始化

### 5.1 逻辑时钟域

| 时钟 | 名义频率 | 所属模块 |
|---|---:|---|
| `sys_clk`/27 MHz板载输入 | 27 MHz单端（D18） | PLL参考、UART/控制时钟，或经PLL产生所需频点 |
| `DDR ref_clk` | 125 MHz差分（N3/N2） | HMIC_S PHY参考；JESD/PHY内部自产生 |
| `aclk`/DDR用户时钟 | 125 MHz由IP `core_clk`输出 | 最终Standard AXI互连/DDR主设备；是否分频由时序方案决定 |
| `sgm_clk` | 目标不高于62.5 MHz，由新PLL/分频产生并签核 | D=64核心、Census、后端；与aclk显式异步 |
| `cam0_pclk`/`cam1_pclk` | 来自各自传感器，频率由SCCB配置/实测决定；FZ旧板约84MHz仅作量级参考 | DVP输入前端，两路独立；不可当同频同相 |
| `disp_pix_clk` | **148.5 MHz**最终目标 | 1080p60时序/叠加；TMDS串行时钟期望742.5 MHz，需器件/PLL签核 |

`cam0_pclk`、`cam1_pclk`、系统/DDR AXI时钟、`sgm_clk`、`disp_pix_clk`互为异步域，除非同一PLL明确派生并静态约束。所有跨域必须使用显式异步FIFO、Gray指针同步或握手同步，不能依赖同频同相假设。既有独立D64评估在100/62.5 MHz下收敛仅证明核心，不代表整机最终频点或I/O时序。

### 5.2 复位

- 板级复位可由USER按键/系统复位条件构造；各时钟域内部必须异步置位、同步释放，使用`hw/soc/rtl/soc_reset_sync.sv`或等价结构。不能直接照抄旧例程从配置时钟域同时释放像素/TMDS/DDR的复位树。
- `sys_rst_n` 只在 DDR 用户时钟稳定后释放；DDR 未初始化完成前，所有 AXI 主设备不得发起事务。
- SGM 域复位由 `aclk/aresetn` 经现有双时钟包装产生；新增逻辑不得破坏原有 start/abort/flush 跨域语义。
- 摄像头模组PWDN/LDO硬件固定上电，FPGA仅控制两路RESETB（低有效）与SCCB；上电复位释放与SCCB初始化时序由相机控制器负责并记录规范偏差。

### 5.3 上电顺序

1. `por_n` 释放，板级时钟稳定；
2. `ref_clk`/板级时钟稳定后释放HMIC IP复位，等待 `ddr_init_done=1`；DDR未完成前AXI主设备不得发事务；
3. 并行执行：
   - 两路 OV5640 初始化；
   - HDMI输出路径为FPGA直接TMDS，无旧MS7210初始化；由新视频PLL/TMDS序列化器产生稳定输出，TX就绪由本端PLL锁定/初始化状态表示；
   - `flash_param_loader` 读取参数头、校验 CRC、加载左右 LUT 到 DDR；
4. 原始采集与 HDMI 初始化完成后，显示链路自动工作；
5. 当 `lut_valid=1` 且 SGM CSR 配置成功时，计算能力就绪；若 `AUTO_START=1`（默认），自动允许帧对进入计算；UART `STOP` 可暂停新计算；
6. LUT 头错误或 CRC 错误：置错误位、`lut_valid=0`、禁止计算，但原始 HDMI 显示与 UART 仍工作；
7. 任一相机初始化超时（建议 3 次重试后仍失败）：对应 `cam_init_done=0`、置 `ERR_CAM_INIT`；另一路原始画面仍可显示，计算永不启动直至复位。

---

## 6. 逻辑内存映射与数据格式

### 6.1 DDR3 逻辑分区（字节地址）

系统使用 256-bit AXI4、32 字节对齐事务。以下为逻辑字节偏移，均为 32 字节整数倍：

| 区域 | 基址 | 槽位数×步长 | 有效负载/槽 | 用途 |
|---|---:|---|---:|---|
| `RAW_CAM0` | `0x0000_0000` | 4 × `0x0010_0000` | `0x9_6000` (614,400 B) | 相机0原始 RGB565 原始帧 |
| `RAW_CAM1` | `0x0040_0000` | 4 × `0x0010_0000` | `0x9_6000` | 相机1原始 RGB565 原始帧 |
| `CORR_L` | `0x0080_0000` | 1 × `0x0008_0000` | 345,600 B | 左目校正灰度+掩码 |
| `CORR_R` | `0x0088_0000` | 1 × `0x0008_0000` | 345,600 B | 右目校正灰度+掩码 |
| `LUT_L` | `0x0090_0000` | 1 × `0x0010_0000` | `0x9_6000` | 左目 Q4.3 rectification LUT |
| `LUT_R` | `0x00A0_0000` | 1 × `0x0010_0000` | `0x9_6000` | 右目 Q4.3 rectification LUT |
| `PSEUDO` | `0x00B0_0000` | 3 × `0x0010_0000` | `0x9_6000` | 640×480 RGB565 伪彩色帧 |

总占用 <14 MiB，位于 1 GiB DDR3 地址空间内。槽位内有效负载之后的填充区不得解释为像素。逻辑地址到 DDR3 IP 实际地址的转换由 `ddr3_adapter` 统一完成；其它模块禁止内含 IP 特定地址换算。

### 6.2 原始帧格式（RGB565）

- 行优先、每像素 16-bit RGB565：`R=[15:11]`、`G=[10:5]`、`B=[4:0]`；
- 字节偏移 `2*(y*640+x)`，小端存储；
- 帧负载 614,400 B = 19,200 个 256-bit beat；每 beat 16 个像素，最低地址像素位于 `[15:0]`；
- 每行 640 像素 = 40 beat；行间无额外填充。

### 6.3 校正帧与掩码格式

每个相机校正记录 `CORR_x`：

| 偏移 | 长度 | 内容 |
|---:|---:|---|
| `0x0000_0000` | 307,200 B (`0x4_B000`) | 640×480 8-bit 灰度，行优先 |
| `0x0004_B000` | 38,400 B (`0x9600`) | `rect_valid` 位图，行优先，LSB-first |

- 灰度像素 `(x,y)` 位于 `CORR_x + y*640 + x`；
- 掩码位索引 `p=y*640+x`，字节 `CORR_x+0x4B000+(p>>3)` 的 bit `p[2:0]`；1=有效，0=无效；
- 灰度帧为 9,600 个 256-bit beat，每 beat 32 个像素；
- 掩码平面为 1,200 个 256-bit beat；
- 640 bit/行 = 80 B/行，480 行。

### 6.4 rectification LUT 格式

左右 LUT 各 614,400 B：

- 像素索引 `p=y*640+x`；
- `LUT[2p]` = `dx`，有符号 int8；`LUT[2p+1]` = `dy`，有符号 int8；
- Q4.3：真实偏移 = `int8 / 8` 像素；
- `dx/dy` 是相对输出像素坐标 `(x,y)` 的源坐标偏移；
- 小端/字节寻址无歧义：每像素恰好两个有符号字节，先 dx 后 dy。

运行时只使用 raw 的 `dx/dy`；CSV 中的 `windowX/windowY` 不写入硬件内存、不参与计算。

### 6.5 伪彩色帧格式（RGB565）

- 640×480、16-bit RGB565、小端、行优先，负载614,400 B；
- 每 beat 16 像素，最低地址像素在 `[15:0]`；
- 无效像素固定为 `16'h0000`；
- 有效像素值来自附录 A 的像素 ROM 查表；
- 伪彩色帧不携带透明度；叠加区域完全覆盖底层。

### 6.6 帧缓冲管理与所有权

#### 原始缓冲（每相机 4 个）

每个槽维护：`state ∈ {FREE,FILL,READY,OLD}`、读引用计数 `refcnt`、`seq`、`timestamp_ms`。

1. 新帧开始时，写入器必须取得一个 `FREE` 槽并置 `FILL`；无空闲槽则整帧丢弃、计数 `raw_starve`，不得覆盖任何非 FREE 槽。
2. 该帧所有写 burst 收到 OKAY B 响应后，置 `READY`、写入 `seq/timestamp_ms`，成为该相机最新完整帧；旧的最新帧不再“最新”，但 `refcnt>0` 时保留。
3. 显示、配对控制器通过 acquire/release 增加/减少引用；只有非最新且 `refcnt=0` 的 READY/OLD 才能回 FREE。
4. 4 槽保证最坏情况下：显示持有 1、候选/校正持有 1、正在写 1、刚完成或等待复用 1。
5. 采集 FIFO 溢出、总线错误、帧长/行数不符均标记坏帧：释放槽、不发布、不更新最新帧和时间戳。

#### 校正缓冲（左右各 1）

- 仅在计算流程启动时由校正引擎写；在同一帧对完成伪彩色输出并消耗完两目掩码前不得覆盖；
- 流程完成后解除对原始帧和校正帧的引用。

#### 伪彩色缓冲（3 个）

- 写器开始新帧前取 `FREE` 槽；无空闲时报 `ERR_DISP_BUF`，不得截断写坏正在显示的帧。
- 全部写 burst 收到 OKAY B 响应后置 `READY` 并成为最新帧。
- 显示控制器在显示帧起始/VSYNC 边界 acquire 最新 READY 槽并锁住到该显示帧结束；帧中不切换缓冲，避免撕裂。
- 3 槽分别用于：写入、最新待显示、显示持有。

---

## 7. 模块功能规格

### 7.1 `ov5640_init_ctrl`（两实例）

**功能**：上电后自动初始化 OV5640，使两路输出 640×480 RGB565、DVP 8-bit 双字节像素、约 60 Hz。

- 寄存器序列表沿用参考工程 [ov5640_cfg.v](../Reference_project/RTL_code/Module_initialization/ov5640/ov5640_cfg.v) 的 254 项配置；不要求 v1 在运行时通过 UART 改摄像头寄存器；
- 每实例接口：`clk(sy_clk)`、`rst_n`、`start`、`done`、`error/timeout`、SCCB `scl`（开漏输出使能形式）、`sda_in/sda_out/sda_oe`、摄像头复位 `cam_rst_n`；
- 输出复位后等待内部延时，按表写寄存器；完成全部写后 `done=1`；
- I2C 事务超时或 NACK 达阈值则重试整个/当前事务；总超时置错误并停止；
- 两路互相独立，无先后依赖；初始化期间/完成后 `cam_init_done[0/1]` 仅供状态与采集使能。

板级适配器将该逻辑接口映射到 SCCB 双向引脚和摄像头复位引脚。

### 7.2 `dvp_capture`（每相机一实例）

**功能**：接收 DVP 8-bit 像素流，组装 RGB565，打包为 256-bit beats 并写入选定的原始帧缓冲。

- 输入来自 `camN_pclk` 域：`din[7:0]`、`href`、`vref`；复位后丢弃前 10 帧（`CAM_WARMUP_FRAMES`）。
- 每帧在 `vref` 起始处对齐；有效数据由 `href` 指示，每两个有效像素字节组成一个 RGB565 像素：首个字节为高 8 位、第二个字节为低 8 位；该规则需与实际 OV5640 DVP 字节序在板级验证时确认。
- 每 16 像素打包成一个 256-bit beat，像素索引小的位于低位；满一行 40 beats；共 480 行、19,200 beats。
- 跨域使用异步 FIFO；FIFO 必须保证在系统总线规定的最大等待时间内不丢像素。建议最小深度 ≥32 beats/相机，具体深度由后续实现按最坏仲裁延迟确定。
- `sys_clk` 域写 AXI4 主设备：
  - 256-bit、`AWSIZE=5`（32 B）、`AWBURST=INCR`；
  - 默认 `AWLEN=7`（8 beats=128 像素）；每个 burst 不跨 4 KiB 边界；
  - `WSTRB` 全 1、`WLAST` 最后一拍、等待 B 响应为 OKAY；
  - 目的地址 = 选中原始槽基址 + `beat_index*32`；
  - 末 beat 的 B 响应完成后发出 `frame_done`，由缓冲管理在 `sys_clk` 域锁存时间戳并发布。
- 状态：`IDLE`（等 vref 起始）→`WRITE`→`COMMIT/WAIT_B`→`IDLE/ERROR`。
- 一帧内出现 FIFO 溢出、总线错误、有效行/像素数不为 640×480：丢弃该帧、置对应错误计数、不得发布半帧。
- `camN_pclk` 与 `sys_clk` 不要求同频。

### 7.3 `ms` 时间基准与 `pair_window_ctrl`

#### 时间基准

- `ms_tick_gen` 按所在逻辑时钟的实际频率参数（如100/125 MHz）产生每1000 µs一次的1-cycle enable；计数常数必须参数化并由静态时序频点核对，不能沿用旧100MHz假设。
- `timestamp_ms` 为 32-bit 自由递增计数器，每个 tick +1；回绕约 49.7 天。
- 时间戳只在坏帧过滤后、原始帧写完成并已成为 READY 时锁存。

#### 差值

32-bit 回绕安全绝对差：

```text
delta = tsL - tsR            // 32-bit 模减
dt_ms = delta[31] ? (0 - delta) : delta
```

仅在真实差值远小于 2^31 ms 时有效；本系统最大帧龄远小于该范围。有效条件为严格 `dt_ms < threshold_ms`；`threshold_ms==0` 时不产生任何有效帧对。

#### 配对规则

`pair_window_ctrl` 仅观察每相机最新发布的 READY 原始帧（坏帧、预热帧不算），保存 `pending[c]`（带槽引用的未配对帧）和至多一个 `candidate`（已通过窗口但尚未启动的帧对）。

1. 相机 c 新帧到达：
   - 若 `pending[c]` 已存在，丢弃旧 pending（计数 `drop_superseded`），新帧成为 pending；
   - 与另一相机 `pending` 比较时间戳。
2. 两 pending 比较结果：
   - `dt_ms < threshold`：组成有效帧对（`paired++`），两帧转为候选引用；
     - 若已有旧 `candidate` 且尚未能启动计算，丢弃旧候选（`drop_busy++`），新有效帧对替换它；
     - 若计算链路空闲且允许运行，新帧对直接启动，不进入替换计数。
   - `dt_ms >= threshold`、`threshold>0`：丢弃时间戳较旧的一帧（`rej_window++`），保留较新一帧作为该相机 pending；等待另一相机下一帧。
   - `threshold==0`：不接受配对；帧不作为候选，不保留长 pending（计 `rej_window` 或独立停止状态，按实现统一计为窗口拒绝）。
3. 当前计算链路为 `rect_busy || sgm_busy || output_busy`，或 `compute_enabled=0`、或 SGM 配置未就绪，均视为“忙”。忙时新有效帧对只替换候选，不能启动或打断在途帧对。
4. 启动时，候选帧对的左右原始槽引用移交给校正引擎，清空 `candidate`；`sgm_started` 在真正向 SGM 发出 START 后递增。
5. `STOP` 只禁止启动新候选，在途计算正常完成；`ABORT` 丢弃候选并终止在途计算。
6. READY 帧可同时被显示读取；候选/校正/显示引用独立，写器不得回收仍有引用的槽。

---

## 8. 校正引擎 `rectification_engine`

### 8.1 功能与调度

- 单个共享引擎按 **左目→右目** 顺序处理当前帧对；一次只处理一对。
- 输入：左/右原始 RGB565 槽引用、对应 LUT 起始地址（DDR 已加载）、帧尺寸参数。
- 输出：`CORR_L`、`CORR_R` 的灰度平面和 `rect_valid` 位图；全部写完成后 `rect_done`。
- 内部结构不作硬性限制，但必须满足下面的逐像素精确结果且不得逐像素随机访问 DDR；推荐使用顺序源读取 + 灰度滚动行缓存 + 双线性读取。

### 8.2 源灰度公式（冻结）

对每个源 RGB565：

```text
R5 = rgb565[15:11]; G6 = rgb565[10:5]; B5 = rgb565[4:0]
R8 = R5 << 3;       G8 = G6 << 2;      B8 = B5 << 3
gray8 = (R8 * 19595 + G8 * 38470 + B8 * 7471) >> 16   // 取整为截断/floor
```

与现有 `rgb2gray`/黄金模型一致。先将源像素转换为 8-bit 灰度，再在灰度上插值。

### 8.3 映射与双线性（新 RTL 的精确口径）

对输出像素 `(x,y)`，读入有符号 `dx_i8,dy_i8`，令：

```text
sx8 = x*8 + dx_i8              // 源坐标，单位 1/8 像素
sy8 = y*8 + dy_i8
ix = floor(sx8 / 8);  fx = sx8 - 8*ix    // fx∈[0,7]
iy = floor(sy8 / 8);  fy = sy8 - 8*iy    // fy∈[0,7]
```

负坐标使用数学 floor（算术右移/向下取整），不能用向零截断。

四个采样点：`(ix,iy),(ix+1,iy),(ix,iy+1),(ix+1,iy+1)`。任一采样点越出 `[0,639]×[0,479]` 时：

- 该输出像素 `rect_valid=0`，`gray_out=8'h00`；
- 不输出部分插值结果。

四个采样点都在图内时 `rect_valid=1`，整数双线性：

```text
w00=(8-fx)*(8-fy); w10=fx*(8-fy); w01=(8-fx)*fy; w11=fx*fy
sum = w00*g00 + w10*g10 + w01*g01 + w11*g11
gray_out = (sum + 32) >> 6       // 四舍五入，半值向上
```

`sum` 最大 `255*64=16320`，结果 8-bit。`rect_valid` 与灰度一起写入校正记录；左目使用左 LUT，右目使用右 LUT。

### 8.4 行缓存/访存建议（实现基线）

对给定 LUT 已验证：

- 每个输出行内 `mapX=x+dx` 严格单调递增，增量约 0.79–1.02 px/像素；
- 双线性所需源行最大同时活跃数：左目 13、右目 12；
- 12 个源行灰度约 7.5 KiB，13 行约 8.1 KiB。

推荐：

1. 顺序读原始 RGB565（256-bit=16 像素）→逐像素灰度→写入环形源行缓存；
2. 顺序读 LUT（32-bit=4 像素的 dx/dy）；
3. 每拍或流水化产生 1 个输出灰度并写入 DDR；行缓存槽数取 ≥13（若考虑流水最坏情况可加 1–2 行余量）；
4. 越界源行不写入缓存，选择逻辑返回 0 并拉低有效。

该结构只用于实现提示；任何内部结构只要输出与 8.2/8.3 逐字节一致且性能满足即可。

### 8.5 状态与错误

- 状态：`IDLE→LOAD_LEFT→RECT_LEFT→LOAD_RIGHT→RECT_RIGHT→COMMIT→IDLE`；具体流水可重叠，但对外 `busy/done` 与缓冲所有权须符合本节。
- 写结果必须等待 AXI B 响应；读必须等到 RLAST；BRESP/RRESP 非 OKAY 置 `ERR_BUS`，终止当前帧对、释放引用、不发布伪彩色。
- `lut_valid=0` 时禁止启动。

---

## 9. Flash 参数加载

### 9.1 Flash 固定分区

盘古MINI核心板实际为两颗W25Q128JV兼容QSPI NOR，各16 MiB、合计32 MiB；参考PG2L200H例程单个`.sbit`约8.76 MiB，已超过旧4 MiB“保留区”，所以旧偏移不可继续使用。**v2.0逻辑分区改为按32 MiB容量预留前16 MiB配置区**（不定义实际配置镜像布局；双片Flash由哪一片/哪种用户读方式访问仍须按硬件资料/PDS验证）：

| Flash 字节偏移 | 大小/范围 | 内容 |
|---|---|---|
| `0x0000_0000–0x00FF_FFFF` | 16 MiB | PG2L200H配置比特流预留；本功能规格不定义其编码/生成 |
| `0x0100_0000–0x0100_0FFF` | 4 KiB | 参数头（占用前64 B，其余保留） |
| `0x0100_1000–0x0109_6FFF` | 614,400 B | `rectification_lut_left.raw` |
| `0x0109_7000–0x0112_CFFF` | 614,400 B | `rectification_lut_right.raw` |
| `0x0112_D000`起 | 保留 | 可扩展调色板/版本等；v1不使用 |

参数区写入地址为逻辑Flash字节偏移；实际复制到DDR的`LUT_L/LUT_R`。该分区与用户逻辑读Flash能力是待实现/验证基线，不是已烧录事实；首版集成可先以预装/仿真LUT数据完成静态构建，但不得将旧4 MiB偏移继续用于新板烧录。

### 9.2 参数头二进制格式（64 B，小端）

| 偏移 | 类型 | 字段 | v1 值/说明 |
|---:|---|---|---|
| `0x00` | char[4] | `magic` | ASCII `"SGLT"`（53 47 4C 54） |
| `0x04` | u16 | `version` | `0x0001` |
| `0x06` | u16 | `header_size` | `64` |
| `0x08` | u16 | `img_width` | 640 |
| `0x0A` | u16 | `img_height` | 480 |
| `0x0C` | u16 | `lut_format` | 1 = Q4.3 signed int8, interleaved dx,dy |
| `0x0E` | u16 | `reserved0` | 0 |
| `0x10` | u32 | `left_flash_offset` | `0x0100_1000` 逻辑Flash字节地址 |
| `0x14` | u32 | `left_size` | `0x0009_6000` |
| `0x18` | u32 | `left_crc32` | CRC32(left raw) |
| `0x1C` | u32 | `right_flash_offset` | `0x0109_7000` |
| `0x20` | u32 | `right_size` | `0x0009_6000` |
| `0x24` | u32 | `right_crc32` | CRC32(right raw) |
| `0x28–0x3B` | 20 B | reserved | 全 0 |
| `0x3C` | u32 | `header_crc32` | 对 `0x00..0x3B` 共 60 B 的 CRC32 |

CRC32 使用反射多项式 `0xEDB88320`、初值 `0xFFFF_FFFF`、结果异或 `0xFFFF_FFFF`。头/数据校验失败：置 `ERR_LUT_HDR`/`ERR_LUT_CRC`，`lut_valid=0`，禁止校正/SGM；不得使用部分 LUT 启动计算。参数加载只在启动/复位时执行；v1 不支持运行时改 Flash。

---

## 10. SGM 计算子系统

### 10.1 D=64四路径数值语义（原版）

数值与算法基线为用户确认的既有**四路径D=64原版**，不再设计D=32两路径版本：

- `MAX_MATCH_DEPTH_WIDTH=6`，`D=64`；Census 5×5/24-bit、匹配代价、无效代价、P1=3、P2=24、归一化/归零边界、四方向聚合与WTA保持既有实现；
- 聚合路径为 `Lr0=(r,c-1)` 左邻、`Lr1=(r-1,c-1)` 左上、`Lr2=(r-1,c)` 上方、`Lr3=(r-1,c+1)` 右上；`Ssum[d]=Lr0[d]+Lr1[d]+Lr2[d]+Lr3[d]`；WTA取最小代价、平局取较小d；
- 后端Q12.4亚像素、置信度、空洞填充、线性回退、输出打包均为冻结原版；默认`BACKEND_CFG=4'b0011`、`CONF_THRESH=8`、`FILL_MAX_DIST=0`。详细位域见[后端/AXI规格](../../docs/SPEC_backend_axi_sv.md)及[`RTL/sgm_backend.sv`](../../RTL/sgm_backend.sv)；
- 根目录[`RTL/sgm_top.sv`](../../RTL/sgm_top.sv)/[`RTL/sgm_core.sv`](../../RTL/sgm_core.sv)是原始参考，核心默认参数须显式设为6；[`pango/rtl/sgm_axil_top.sv`](../../pango/rtl/sgm_axil_top.sv)/[`pango/rtl/sgm_core.sv`](../../pango/rtl/sgm_core.sv)是优化部署支线，默认D=64且与既有四路径黄金模型bit-exact。**PG2L200H当前已评估/已布局布线的实际核为pango支线`sgm_axil_top`，以下硬件接口以它为准**；
- 不新增`sgm_2path_ref`、不运行/要求“新D32两路径黄金”；数值回归使用既有四路径MATLAB/RTL模型（已有D64位精确记录）；本次静态验收不要求重新仿真。

### 10.2 部署核外部接口（当前实际RTL）

实例`hw/sgm_d64/rtl/sgm_axil_top.sv`，D=64默认，顶层已有PG2L200H时序评估证据：

- 时钟/复位：`aclk`逻辑AXI-Lite时钟、`sgm_clk`独立核心时钟、`aresetn`低有效；内部含跨域Gray FIFO、START/ABORT命令同步、异步置位同步释放；时钟频率见§5；
- 控制从口：32-bit AXI4-Lite，`s_axil_*`；完整寄存器/通道约束见`pango/README.md`与RTL；
- 数据输入：对`DATA_IN`每写一个16-bit像素对`{right_gray[7:0],left_gray[7:0]}`，光栅序307,200次；内部16×512输入异步FIFO，输出64-bit×512输出异步FIFO；背压由STATUS/OUT_WORD_VALID和CSR读时序体现；
- 数据输出：`DATA_OUT_LO/HI`为当前64-bit字的低/高32位，读完HI释放该字；字格式`{disp_final[15:0],6'b0,valid_filled,valid_raw,confidence[7:0],disp_sub[15:0],disp_int[15:0]}`；`disp_final=result[63:48]` Q12.4无符号，`valid=result[41]`最终填充有效位；
- 原根目录`sgm_top`的64-bit AXI4-Full写/读窗口是实现备选和黄金参考接口，**当前PG2L200H部署基线尚未采用/签核它**。最终SoC不得假设`sgm_axil_top`存在AXI-Full主/从端口；DMA/流桥需将DDR灰度对喂入AXI-Lite DATA_IN、从DATA_OUT_LO/HI抽取结果。是否换成Full接口需另做时序/集成评审并更新本章。

### 10.3 部署核AXI-Lite CSR（实际映射）

| 偏移 | 名称 | 属性 | 说明 |
|---:|---|---|---|
| `0x00` | CTRL | WO | [0] START脉冲，[1] ABORT脉冲，[2] clear DONE |
| `0x04` | CONF | RW | [7:0] CONF_THRESH（默认8），[11:8] BACKEND_CFG（默认0011），[23:12] FILL_MAX_DIST |
| `0x08` | STATUS | RO | [0] BUSY，[1] DONE sticky，[2] OUT_WORD_VALID，[15:8] ERR_FLAGS |
| `0x0C` | DATA_IN | WO | [15:0]={right_gray,left_gray}，一次写一像素 |
| `0x10` | DATA_OUT_LO | RO | 当前64-bit输出低32位 |
| `0x14` | DATA_OUT_HI | RO | 当前64-bit输出高32位；读后释放字 |
| `0x18` | CAP0 | RO | `{IMG_HEIGHT[15:0],IMG_WIDTH[15:0]}=32'h01E0_0280` |
| `0x1C` | CAP1 | RO | `{8'h0,D[15:0],8'h0,8'h01}` |
| `0x20` | VERSION | RO | `32'h0001_0000` |

- `sgm_csr_master_fsm`/计算定序器是唯一SGM控制主设备。初始化：等DDR/核心时钟稳定→读CAP0/CAP1/VERSION确认640×480、D64及版本→写CONF默认→若需从错误恢复则按实际W1C/clear DONE语义处理STATUS→确认非BUSY→置`sgm_ready`。实际RTL STATUS.DONE为RO sticky+CTRL[2]清；旧文“直接写STATUS=0x3E清除”不适用于该部署核，顶层不能照抄旧Full寄存器表。
- 帧启动：确认初始化且非BUSY；写`CTRL[0]=1`后确认BUSY；之后才允许数据桥发输入。输入307,200次写、输出307,200字读尽；输出桥须遵守OUT_WORD_VALID/LO→HI握手。完成并提交伪彩后记录STATUS.DONE再清DONE。总线响应/计数错误不得发布部分结果；
- `ABORT`写`CTRL[1]=1`，停止新输入、排空/丢弃在途帧、等待核恢复可启动；`STOP`只禁新帧、允许当前帧完成。若ABORT后BUSY/DONE状态异常，按`ERR_SGM`处理并回到已知IDLE/重新配置，不能带悬挂事务进入下一帧；
- `DATA_IN/DATA_OUT`每次CSR访问吞吐有限；旧PG2L50H实测AXI-Lite端到端33.54fps@100/62.5MHz（每输入写约4 AXI clocks、每输出字约6 clocks），是新SoC DMA调度的参考上界，不是PG2L200H整机保证。DDR/AXI桥必须以背压/信用控制适配，不可假定每周期吞吐。

### 10.4 SoC输入适配器（对应旧`sgm_input_dma`概念）

- 从`CORR_L/CORR_R`按光栅序取左右8-bit灰度，组成16-bit `{right,left}`，通过AXI-Lite master写`DATA_IN`；每像素一次写并等B响应，地址/写参数合法。可用开源`verilog-axi`组件承担总线/仲裁部分，但AXI-Lite逐像素写适配/节流为SoC定制逻辑；
- 必须成对保持左右索引一致、仅SGM就绪且BUSY后发送；帧内共307,200像素。源读取可用256-bit DDR burst，经弹性FIFO拆成字节对，处理背压/超时；
- 任何超时/非OKAY/计数不符置ERR_SGM/ERR_BUS并停帧；不留下悬挂AW/W/AR。若未来改用AXI4-Full流核，旧批量32像素封装方案仅作备选，不属于当前可执行基线。

### 10.5 输出适配器与伪彩色writer

- 从`DATA_OUT_LO/HI`按顺序取307,200个64-bit结果（遵守valid/读释放握手），解析`disp_final=result[63:48]`和`valid_filled=result[41]`；RTL/桥计数不足/过量报错，不发布部分帧；
- 视差索引：`d_raw=(disp_final+16'd8)>>4`（半值向上），`d=min(d_raw,31)`；
- **严格有效性**：须同时`valid_filled==1`、`rect_valid_L(x,y)==1`、`x>=d`、`rect_valid_R(x-d,y)==1`；否则输出RGB565 `16'h0000`。有效时`rgb565=JET32_RGB565[d]`，表见附录A；
- 每16个RGB565按小端装入256-bit DDR写beat（像素序号小者在低位），满行40 beats；写前从掩码缓冲取当前行左右mask（每行80 B），错误则整帧不发布；建议AWLEN=7、INCR、SIZE=5、WSTRB全1并等B响应；
- 从FREE获取伪彩槽，只有最后B OKAY且计满后才提交READY；否则释放/丢弃，不能污染显示槽；写回地址属于逻辑`PSEUDO`区，经统一`ddr3_adapter`/DMA/仲裁到HMIC_S；
- 输入/输出DMA可并发；仲裁、位宽/流适配鼓励复用MIT `verilog-axi`等现成组件，禁止把未验证的库或旧Simplified AXI信号误当Standard AXI4。

---

## 11. 显示子系统

### 11.1 `hdmi_overlay` / 1080p60 时序

坐标/叠加布局沿用参考 [double_camera_disp.v](../Reference_project/PGL50H/RTL_code/Video_display_layer/double_camera_disp.v)、[sgm_disp.v](../Reference_project/PGL50H/RTL_code/Video_display_layer/sgm_disp.v) 的功能口径，但输出PHY改为盘古MINI的FPGA直出TMDS。参考路径为`Reference_project/PG2L200H/HDMI_IN_DDR3_HDMI_OUT/source/hdmi/{rgb2tmds.v,tmds_encoder.v,outputserdes.v}`；参考例程仅720p60，不能原样用于最终1080p60。

- 有效区 1920×1080；`H_TOTAL=2200`、`V_TOTAL=1125`（1080p60 参考时序）；
- FPGA生成并行像素流 `disp_pix_clk`（148.5 MHz）、`vsync`、`hsync`、`de`、RGB888（内部可先RGB565再扩展），经TMDS编码后由4对GTP_OSERDES以10:1串行化直接驱动盘古MINI的TMDS时钟/数据差分引脚（HDMI_TX时钟对及D2/D1/D0对；具体LOC从盘古MINI官方文件冻结）；
- **必须新生成/验证1080p60 PLL**：像素148.5 MHz、串行时钟742.5 MHz（10:1 DDR串行），不能用旧例程74.25/371.25 MHz配置直接宣称1080p；PLL锁定/串行器就绪作为显示初始化状态。DVI式TMDS编码沿用参考，音频/HDCP/数据岛不在规格内；
- 无有效视频区域为黑色。

### 11.2 画面布局

以有效显示区左上为 `(0,0)`：

| 区域 | 左上坐标 | 尺寸 | 内容 |
|---|---|---|---|
| 左原始画面 | `(160,32)` | 640×480 | 最新完整 raw camera0 RGB565 |
| 右原始画面 | `(1120,32)` | 640×480 | 最新完整 raw camera1 RGB565 |
| 伪彩色视差 | `(160,562)` | 640×480 | 最新完整 PSEUDO RGB565，完全覆盖该矩形底层 |

- 原始画面显示永远只依赖对应相机最新 READY 原始帧，不等待窗口、校正或 SGM；
- 每个显示帧在 VSYNC/帧起始处锁存所读各缓冲槽并加引用，帧末释放；帧中不接受切槽；
- 无 READY 帧或槽无效时对应区域输出黑色；
- RGB565→RGB888（TMDS输入前）统一采用参考的零填充扩展：
  `R8={R5,3'b000}`、`G8={G6,2'b00}`、`B8={B5,3'b000}`；
- 盘古MINI输出是FPGA直接TMDS差分，不再需要旧MES50HP的`ms7210_init_ctrl`并行RGB发送芯片初始化；不得把旧例程里ms72xx_ctl的残留I2C初始化当作MINI存在MS7210的依据。`hdmi_init_done`由新PLL/TMDS端就绪与Timing Generator运行状态产生。

显示读调度必须保证三路有效区域（2 原始 +1 伪彩）在对应像素时刻前取到数据；可使用小型异步 FIFO 跨越 DDR/显示时钟。若取数 FIFO 欠载，该帧对应缺失像素显示黑色，不允许锁死或污染其它缓冲。

---

## 12. 系统互连、仲裁与总线语义

### 12.1 逻辑 AXI4 主设备

| 主设备 | 读/写 | 主要访问 | 建议突发 |
|---|---|---|---|
| `cam0_wr` | W | RAW_CAM0 顺序写 | 8×256-bit |
| `cam1_wr` | W | RAW_CAM1 顺序写 | 8×256-bit |
| `rect_dma` | R/W | 读 RAW/LUT，写 CORR | 16×256-bit |
| `sgm_in_dma` | R | 读 CORR_L/R | 16×256-bit |
| `sgm_out_dma` | R/W | 读 CORR masks，写 PSEUDO；SGM侧64-bit另述 | 16×256-bit / 8×256-bit |
| `disp_raw` | R | 读 RAW_CAM0/1 | 8/16×256-bit |
| `disp_pseudo` | R | 读 PSEUDO | 8×256-bit |

所有 DDR 侧主设备为 256-bit AXI4，32B 对齐、INCR、`AWSIZE/ARSIZE=5`，单笔不超过16 beats且不跨4KiB边界。AXI ID/最大未完成数由互连层参数化；功能上必须正确关联同ID的R/B，不可乱序错配。SGM 侧64-bit AXI协议见10.2/10.4/10.5。

### 12.2 仲裁要求

- `cam*_wr`、`disp_raw` 为实时高优先级，保证采集 FIFO 不溢出、显示 FIFO 不欠载；
- `disp_pseudo` 次高；`rect_dma` / `sgm_*_dma` 为计算批处理优先级；
- 高优先级连续占用时，低优先级等待到的事务必须获得有界服务：若低优先级有 pending 请求，互连应至少每16个高优先级 burst 插入一次低优先级 burst（或等效信用机制）；
- 仲裁只影响吞吐与延迟，不得改变各缓冲区像素顺序、屏蔽反压或丢失 B/R 响应；
- 任一 AXI 主口收到非 OKAY 响应或协议非法，必须上报所属模块并保证不发布半帧。

### 12.3 `ddr3_adapter`

- 面向 SoC 内部提供一个标准 AXI4 从接口（256-bit）；
- 逻辑字节地址到物理 DDR3 IP 地址的换算、ID扩展/压缩、必要的burst拆分封装在此；
- 标准 AXI4 地址单位、可支持长度、IP是否支持写响应等仍需后续以 IP 规格确认；该适配层不得改变上层帧地址布局；
- 不在本规格中实现，仅定义边界。

---

## 13. UART 协议、状态与统计

### 13.1 链路

- 115200 baud、8N1、无流控；ASCII，命令不区分大小写，以 `\n` 或 `\r\n` 结束；
- 单行最大64字符（含换行），超长丢弃并回 `ERR LINE`；
- 回复与周期监控行以 `\r\n` 结束；同一时刻不打断已开始输出的行；
- 上电后 `sys_rst_n` 释放即可用，不等待摄像头/DDR 初始化完成。

### 13.2 命令集（v1 必须）

| 命令 | 行为 | 成功响应 |
|---|---|---|
| `PING` | 连通性检查 | `OK PONG` |
| `VERSION?` | 规范/固件版本 | `OK VERSION <major>.<minor>` |
| `STATUS?` | 关键状态/错误位 | 见13.3 |
| `STATS?` | 一次性输出全部统计 | 见13.4 |
| `CLRSTAT` | 清统计计数与粘滞错误位（不影响配置/阈值/运行状态） | `OK CLRSTAT` |
| `THRESH?` | 查询窗口阈值 | `OK THRESH <ms>` |
| `THRESH=<n>` | 设置阈值，十进制 0..1000 ms；越界 `ERR RANGE`；对之后配对生效 | `OK THRESH <ms>` |
| `START` | 允许计算链路接收候选帧对；幂等 | `OK START` |
| `STOP` | 禁止启动新帧对；在途帧对继续完成；幂等 | `OK STOP` |
| `ABORT` | 丢弃候选并终止当前计算（含SGM ABORT/桥清理），进入停止状态；无在途时仍清除候选 | `OK ABORT` |
| `MON=<0|1>` | 关/开周期监控，默认1；周期1000 ms | `OK MON <0|1>` |
| `HELP` | 命令概要 | `OK HELP ...` |

未知命令回 `ERR CMD`；参数格式错误回 `ERR ARG`；模块未就绪的 `START` 仍置 `compute_enabled=1`（待就绪后生效），回 OK。`THRESH=0` 允许设置，但永不产生有效帧对。

编译参数 `AUTO_START` 默认1：初始化完成且计算配置成功时自动进入允许运行；若为0则需 UART START。

### 13.3 `STATUS?`

单行键值回复：

```text
OK STATUS run=<0|1> init=<0|1> ddr=<0|1> camL=<0|1> camR=<0|1> hdmi=<0|1> lut=<0|1> sgm_ready=<0|1> busy=<0|1> rect_busy=<0|1> candidate=<0|1> err=<8位十六进制>
```

- `init`：全局初始化完成且计算允许前提（LUT/SGM配置）满足；`lut`：LUT CRC/头有效；
- `err` 为粘滞错误位，定义：

| bit | 名称 | 触发 |
|---:|---|---|
| 0 | `ERR_DDR_INIT` | 上电等待 DDR 初始化超时/板级错误 |
| 1 | `ERR_CAM_INIT` | 任一 OV5640 初始化失败 |
| 2 | `ERR_CAM_OVF` | 任一 DVP FIFO 溢出导致帧丢弃 |
| 3 | `ERR_RAW_STARVE` | 写器启动新帧时无 FREE 原始槽 |
| 4 | `ERR_LUT_HDR` | Flash 参数头 Magic/版本/尺寸/头 CRC 错 |
| 5 | `ERR_LUT_CRC` | 左右 LUT 数据 CRC 错 |
| 6 | `ERR_BUS` | 任一层 AXI 响应非 OKAY/协议错 |
| 7 | `ERR_SGM` | SGM STATUS 错误、能力不匹配、ABORT/flush失败 |
| 8 | `ERR_RECT` | 校正引擎计数/内部错误 |
| 9 | `ERR_DISP_BUF` | 伪彩色输出无 FREE 槽或写帧失败 |
| 10 | `ERR_UART_OVF` | UART 接收溢出（可选实现） |
| 11..15 | reserved | 0 |

粘滞位仅由硬件复位或 `CLRSTAT` 清除；每次错误事件同时更新对应计数（见13.4）。

### 13.4 `STATS?` 与周期监控

计数为32-bit无符号回绕（除非注明 saturating）；硬件复位或 `CLRSTAT` 清0。

```text
OK STATS rxL=<u32> rxR=<u32> paired=<u32> rej_window=<u32>
drop_busy=<u32> drop_superseded=<u32> rect_done=<u32>
sgm_started=<u32> sgm_done=<u32> aborts=<u32>
cam_ovfL=<u32> cam_ovfR=<u32> raw_starve=<u32> bus_err=<u32>
window_ms=<u16> last_dt_ms=<u32>
```

（实际串口输出为单行空格分隔，不换行。）

| 计数 | 定义 |
|---|---|
| `rxL/rxR` | 已通过坏帧过滤并成为 READY 的原始帧数 |
| `paired` | 时间戳差通过窗口并形成候选的有效帧对次数（含之后被 `drop_busy` 替换的） |
| `rej_window` | `dt_ms>=threshold` 导致丢弃较旧帧的评估次数 |
| `drop_busy` | 有效候选因计算忙/未允许运行而被更新帧对替换的次数 |
| `drop_superseded` | 同一相机 pending 帧尚未配对就被更新帧替代的次数 |
| `rect_done` | 左右校正帧及掩码全部提交的次数 |
| `sgm_started` | 已成功向 SGM 发出 START 并进入在途计算的帧数 |
| `sgm_done` | 完整伪彩色帧提交到 DDR 并成为 READY 的次数 |
| `aborts` | 收到并执行的 ABORT 次数（含计算空闲时清候选） |
| `cam_ovfL/R` | 各相机采集 FIFO 溢出/坏帧次数 |
| `raw_starve` | 原始缓冲无 FREE 槽导致丢帧次数 |
| `bus_err` | AXI 非 OKAY/协议错误总事件数 |
| `window_ms` | 当前阈值 |
| `last_dt_ms` | 最近一次帧对评估的绝对时间差（ms） |

`MON=1` 时每1000 ms主动输出一行，前缀 `$STAT`，字段与 `OK STATS` 后相同；监控与命令回复共用发送 FIFO，整行原子发送。`MON=0` 关闭周期行，`STATS?` 仍可查询。

---

## 14. 计算定序、STOP/ABORT 与错误处理

### 14.1 正常帧对流程

1. `pair_window_ctrl` 形成候选并获准启动；
2. 清空/保留相应统计；`rectification_engine` 处理左→右，写 `CORR_L/R` 灰度+掩码；两目全部 B 响应 OKAY 后 `rect_done++`；
3. `compute_sequencer` 请求 `sgm_csr_master_fsm`：确认配置完成、STATUS非BUSY，写 START；收到 `sgm_start_ack` 后 `sgm_started++`；
4. 使能 `sgm_input_dma` 与 `sgm_output_dma`；两者可并发。输入按10.4生成307,200拍；输出按10.5读取307,200结果并写伪彩色槽；
5. 输出写器完成全部伪彩色写并提交 READY：`sgm_done++`；CSR FSM读取状态并W1C清DONE；
6. 计算定序器释放校正/原始引用，回空闲；此时才可启动下一候选。

注意：原始帧引用可在校正引擎完成左右读取后立即释放，但校正灰度/掩码须保留到输出桥完成所有掩码读取。

### 14.2 STOP

- 置 `compute_enabled=0`，禁止启动新候选；
- 正在进行的校正/SGM/输出完整结束，正常提交/计数；
- 配对控制器可继续根据最新帧维护候选（替换时仍按 `drop_busy` 计），`START` 后使用当时最新候选。

### 14.3 ABORT

- 立即进入 ABORT 状态：停止接受/启动候选、清候选、禁止输入 DMA 新 burst；
- `sgm_csr_master_fsm` 写 `CTRL.ABORT`；SGM/flush及输入输出桥按现有协议排空/终止在途事务，不得留下悬挂AW/W/AR；
- 当前伪彩色槽不提交、回 FREE/丢弃；释放帧引用；`aborts++`；
- 完成后清 BUSY，`compute_enabled` 保持0，必须 UART START 才恢复；SGM 若需重新配置则重新执行10.3初始化再允许启动。

### 14.4 错误优先级

- 单帧错误不使整个 SoC 复位；RAW/显示链路继续；计算定序器进入清理并停在安全空闲/错误状态；
- `ERR_LUT_*`/SGM配置错误为计算级永久禁止（直到复位/重新初始化）；
- AXI 总线级错误需记录 `bus_err`并终止所属帧；若 SGM AXI-Full 协议错误，由 STATUS.ERR_PROTOCOL/等映射到 `ERR_SGM`；不得尝试发布部分伪彩色；
- UART 错误不影响图像链路；统计/状态仍应可读。

---

## 15. 吞吐与资源测量口径

### 15.1 名义带宽估算（60 Hz输出、30 Hz计算目标时）

| 流量 | 近似带宽 |
|---|---:|
| 双相机原始写（2×640×480×2B×60） | 73.7 MB/s |
| 原始双画面HDMI读（相同数据@60） | 73.7 MB/s |
| 伪彩色HDMI读（640×480×2B×60） | 36.9 MB/s |
| 校正读写：raw读取+LUT读取+灰度/掩码写（每对约3.15 MB×30） | ≈94.5 MB/s |
| SGM输入读+SGM输出伪彩写+掩码读（每对约1.3 MB×30） | ≈39 MB/s |
| **合计** | **约 0.32 GB/s**，低于新板32-bit@1000 Mbps DDR3的32 Gb/s理论峰值；仍受协议效率/仲裁/延迟影响 |

该估算说明数据流在原理上不是 DDR 带宽瓶颈；实际受仲裁效率、突发延迟和 SoC 实现影响。以上非硬性性能指标。

### 15.2 目标/非目标

- HDMI 原始显示：设计能力1080p60；在后续硬件上以无欠载、无撕裂为目标；
- 校正+SGM：架构支持一对在途；D=64四路径实际fps由PG2L200H最终时钟、DDR仲裁、AXI-Lite逐像素适配和资源决定；不设未经实测的硬性fps下限。
- 后续资源测量必须分两步：
  1. **基础 SoC（不含 SGM）**：双相机采集/原始显示、Flash加载、校正引擎、窗口控制、UART、AXI互连；记录 LUT/FF/DRM/DistRAM/APM/Fmax；
  2. **整机SoC + D64四路径SGM**：记录同上；吞吐/功能验证可后置，但报告必须真实。
- PG2L200H资源参考：HMIC v1.16a官方BIST已综合LUT9126；既有D64 `sgm_axil_top`独立评估综合LUT22294/159800（13.95%）、寄存器11017/319600、DRM72.5/415，布局布线在100/62.5MHz `All Constraints Met`。这些是独立子系统数据不是整机保证，见迁移记录§2。

---

## 16. 验证与验收要求

### 16.1 模块级功能验证

1. **灰度公式**：对全部/抽样 RGB565，RTL 输出与公式逐值一致；与冻结 MATLAB 一致。
2. **校正**：
   - 用现有 raw LUT + 合成源图，RTL 输出灰度与位图逐字节对比软件定点黄金（公式见8.2/8.3）；
   - 覆盖 Q4.3 负坐标 floor、x/y 越界任一 tap、半值舍入、行列边界；
   - 左右目各全帧，掩码1的数量与黄金相同；左目已知截断区域记录为已知差异来源但不额外修正。
3. **缓冲管理**：定向测试无FREE丢帧、显示引用阻止回收、候选替换、伪彩三缓冲读写指针、ABORT释放；断言任何非FREE槽不被写覆盖。
4. **时间戳/窗口**：同频/异频异步事件、时间戳回绕、差值半开/严格边界（T−1/T/T+1）、threshold=0、旧帧保留/新帧替代、忙时替换计数。
5. **SGM**：使用既有四路径黄金模型核对D=64 RTL（小配置/全图逐像素位精确）；不再要求新D32两路径黄金。固定后端全部既有开关回归保留；这些功能回归可在静态工程交付后执行。
6. **AXI-Lite FSM**：读CAP校验、配置写入值、START后输入DMA才发数据、DONE W1C、错误能力不匹配、超时、背压。
7. **SGM数据桥**：按部署核AXI-Lite `DATA_IN`/`DATA_OUT_LO/HI`的背压/释放语义，输入每像素对顺序、左右不错位恰好307,200次；输出恰好307,200字且顺序正确；校验`x-d`/掩码位与64-bit字段；超时、非OKAY、计数错误不发布半帧。
8. **伪彩**：d映射边界（0、31、四舍五入到32饱和到31）、左右mask任一无效→0x0000、jet表逐项核对；RGB565 HDMI扩展位正确。
9. **UART**：每条命令/错误响应/监控周期/CLRSTAT/THRESH边界、行缓冲溢出、长行、START/STOP/ABORT行为与计数一致性。
10. **显示**：1080p时序计数、三处坐标布局、帧边界锁槽、未就绪黑色、帧中更新不撕裂。

### 16.2 集成/场景验收

- 摄像头等效模型产生两路独立时钟、不同起始相位帧流；原始 HDMI 可实时显示且窗口拒绝/接受符合设置。
- 慢消费（人为延长 SGM 处理）时只启动最新有效帧对，丢帧计数守恒关系可解释；
- LUT CRC/头坏、单相机无帧、FIFO溢出、输出槽不足、ABORT中途、总线错误注入均不挂死/不污染有效槽；
- 一帧端到端已知输入在校正+SGM后生成的伪彩色与软件黄金（使用同一四路径D=64后端结果）完全相同；
- 基础系统与整系统的资源/时序报告在后续硬件适配阶段补齐。

### 16.3 硬件适配阶段验证门（后续）

- **当前交付门（用户指定）**：得到可在PDS 2025.2手动打开的PG2L200H整机工程文件，能查看时序和资源报告；功能仿真/上板暂不要求，但不能把不完整工程标成整机合格；
- 标准AXI4 HMIC_S v1.16a的生成、编译、官方BIST布局布线/时序证据已具备（迁移记录§2.2–2.4）；仍需将其接入整机并通过互连/DMA与D64/相机/显示闭环；
- PDS 2025.2下开源`verilog-axi`兼容探针已通过compile；接入时需SystemVerilog模式并补综合/时序；
- 最终整机顶层需有完整板级约束（仅使用盘古MINI官方LOC）并清零未约束I/O；Flash烧录/上板读取CRC、真实fps、信号完整性/电气实测后续确认，不在当前静态报告门内；
- 不把独立D64评估或BIST报告的时序/资源数字改写为整机数据；整机另建最终报告。

---

## 17. 待审阅的基线决策与延后项

以下内容在本版中作为**基线默认**写入；若后续讨论修改，只改对应章节：

1. 单个共享校正引擎顺序处理左→右；不例化两套并行引擎。
2. 先源像素转灰度，再做单通道 Q4.3 双线性，`(sum+32)>>6` 四舍五入。
3. 双线性四 tap 任一越界即 `rect_valid=0` 且输出灰度0；严格显示遮黑采用左右两目掩码联合判定（右目取 `x-d`）。
4. D=64四路径采用pango优化部署核的AXI-Lite逐像素数据口与CSR为当前硬件集成基线（§10）；根目录Full64仅备选参考；帧率不设硬下限。
5. 逻辑 DDR/Flash 地址、缓冲数、UART 默认参数按第6/9/13章。
6. 原始相机DVP首字节高低位映射按参考RTL理解，实际板级验证阶段确认；如硬件字节序相反，应在 `dvp_capture` 板级边界统一调整而不改变帧格式。

**明确延后或进行中**：整机PLL/1080p60 TMDS、整机板级LOC/FDC、Flash镜像打包与烧录、用户逻辑读Flash实测、真实fps及上板功能/电气验证；已完成项和剩余项以迁移记录最新状态为准。UART/相机/校正/DMA/显示各模块在RTL实现完成前不得视为已交付。

---

## 附录 A：固定 32 级 Jet RGB565 调色板

`d=0..31` 依次对应标准 jet 色带从低（深蓝）到高（深红）的32个等距采样；每项为 RGB565。实现必须逐项使用，不通过UART/Flash配置。

| d | RGB565 | d | RGB565 | d | RGB565 | d | RGB565 |
|---:|---|---:|---|---:|---|---:|---|
| 0 | `0x0010` | 8 | `0x045F` | 16 | `0x8FED` | 24 | `0xFBE0` |
| 1 | `0x0014` | 9 | `0x055F` | 17 | `0xA7EA` | 25 | `0xFB00` |
| 2 | `0x0019` | 10 | `0x065F` | 18 | `0xBFE7` | 26 | `0xFA00` |
| 3 | `0x001D` | 11 | `0x075E` | 19 | `0xD7E3` | 27 | `0xF920` |
| 4 | `0x003F` | 12 | `0x1FFA` | 20 | `0xF7C0` | 28 | `0xE820` |
| 5 | `0x013F` | 13 | `0x3FF7` | 21 | `0xFEC0` | 29 | `0xC800` |
| 6 | `0x023F` | 14 | `0x57F4` | 22 | `0xFDE0` | 30 | `0xA000` |
| 7 | `0x033F` | 15 | `0x6FF1` | 23 | `0xFCE0` | 31 | `0x8000` |

无效像素 `16'h0000` 不使用调色板。

---

## 附录 B：与现有资料/代码的对应关系

- 数值/算法来源：[RTL/sgm_top.sv](../../RTL/sgm_top.sv)、[RTL/sgm_axi_slave.sv](../../RTL/sgm_axi_slave.sv)、[RTL/sgm_axil_slave.sv](../../RTL/sgm_axil_slave.sv)、[RTL/sgm_core.sv](../../RTL/sgm_core.sv)、[RTL/sgm_backend.sv](../../RTL/sgm_backend.sv)、[后端/AXI规格](../../docs/SPEC_backend_axi_sv.md)与MATLAB四路径模型。当前部署核复制在[hw/sgm_d64/rtl](hw/sgm_d64/rtl)，策略见迁移记录。
- 参考功能来源（旧PGL50H只作功能口径）：`Reference_project/PGL50H/RTL_code/Top/OV_DDR_HDMI_v_2_0.v`及相机/显示模块。PG2L200H工具/硬件参考：`Reference_project/PG2L200H/HDMI_IN_DDR3_HDMI_OUT`（仅旧720p/Simplified AXI烟测基线，不直接做最终接口）。不复用旧帧缓冲地址或旧SGM算法。
- 校正数据来源：`Reference_project/PGL50H/calibration/`下`calibration_params.txt`及`rectification_lut_left/right.raw/.mat/.csv`；运行时只采用raw Q4.3偏移。
- 当前实现状态、证据、已知差异与下一步：[MIGRATION_PG2L200H.md](MIGRATION_PG2L200H.md)；相机电气：[CAMERA_MODULE_INTERFACE.md](CAMERA_MODULE_INTERFACE.md)；硬件/模型事实以Reference_doc/Reference_project实际文件为准。
- Flash 分区为功能层约定；比特流编码/烧录工具延后。
