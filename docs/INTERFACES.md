# 施工接口冻结文档（v1.0）

本文件是 `docs/SPEC_backend_axi_sv.md`（v0.2，已确认）的配套实现契约，供各子代理并行开发。
**任何跨模块端口、文件命名、数据文件格式以本文件为准；若需变更，先通知 Lead。**

## 0. 总体分层

```
sgm_top.sv                (AXI4-Full + AXI4-Lite 端口, CSR, 帧控制, FIFO)
  ├─ sgm_axil_slave.sv    (AXI4-Lite CSR)
  ├─ sgm_axi_slave.sv     (AXI4-Full 协议前端 + 输入/输出 FIFO)
  └─ sgm_datapath.sv      (算法数据通路，仅 valid/ready 流接口)
       ├─ census_5x5_stream.sv
       ├─ sgm_core.sv      (原 sgm_new_4 的 SV 实现)
       └─ sgm_backend.sv   (置信度/亚像素/空洞填充/可选中值)
sgm_new_4.sv              (旧端口兼容包装，内部实例化 sgm_core；供旧测试平台)
```

- `sgm_top` 只需要例化 `sgm_datapath` 并实现第 3 节的流接口与帧计数/CSR 语义，
  不直接接触 datapath 内部信号。
- `sgm_datapath` 内部可使用门控时钟/时钟使能/内部 FIFO，但对外的
  `in_valid/in_ready/in_data` 与 `out_valid/out_ready/out_data` 必须同步于顶层 `clk`。

## 1. `sgm_pkg.sv`（Lead/rtl-datapath 维护）

```systemverilog
package sgm_pkg;
  localparam int SGM_VERSION        = 8'h01;
  localparam int CENSUS_WIDTH       = 24;
  localparam int DISP_WIDTH         = 16;
  localparam int CONF_WIDTH         = 8;
  localparam int SUB_FRAC_BITS      = 4;
  localparam int SUB_DISP_WIDTH     = 16;

  // BACKEND_CFG bit positions (CSR 0x0C)
  localparam int CFG_SUBPIXEL_EN    = 0;
  localparam int CFG_HOLE_FILL_EN   = 1;
  localparam int CFG_MEDIAN_EN      = 2;
  localparam int CFG_FILL_MODE      = 3;  // 0 nearest, 1 linear

  // STATUS bit positions (CSR 0x04)
  localparam int ST_BUSY            = 0;
  localparam int ST_DONE            = 1;
  localparam int ST_ERR_PROTOCOL    = 2;
  localparam int ST_ERR_OVERFLOW    = 3;
  localparam int ST_ERR_UNDERFLOW   = 4;
  localparam int ST_ERR_FRAME_ABORT = 5;

  // CSR byte offsets
  localparam int CSR_CTRL           = 8'h00;
  localparam int CSR_STATUS         = 8'h04;
  localparam int CSR_CONF_THRESH    = 8'h08;
  localparam int CSR_BACKEND_CFG    = 8'h0C;
  localparam int CSR_FILL_MAX_DIST  = 8'h10;
  localparam int CSR_FRAME_COUNT    = 8'h14;
  localparam int CSR_CAP0           = 8'h18;
  localparam int CSR_CAP1           = 8'h1C;
  localparam int CSR_CAP2           = 8'h20;
  localparam int CSR_ERR_INFO       = 8'h24;
endpackage
```

（上述常量可在实现时并入 `sgm_pkg.sv`；名字/位定义保持一致。）

## 2. `sgm_datapath.sv` 端口与行为契约（rtl-datapath 负责实现）

```systemverilog
module sgm_datapath #(
  parameter int IMG_WIDTH             = 640,
  parameter int IMG_HEIGHT            = 480,
  parameter int MAX_MATCH_DEPTH_WIDTH = 5,
  parameter int SGM_P1                = 3,
  parameter int SGM_P2                = 24,
  parameter int SGM_INVALID_COST      = 48,
  parameter int SUB_FRAC_BITS         = 4
)(
  input  logic        clk,
  input  logic        rst_n,          // 低有效；异步置位、同步释放
  input  logic        start,          // 1 拍脉冲；仅 !busy 时接受
  input  logic        abort,          // 1 拍脉冲；中止当前帧，清空内部流水，回到空闲
  input  logic [7:0]  conf_thresh,    // start 时采样
  input  logic [3:0]  backend_cfg,    // start 时采样：[0]subpix [1]fill [2]median [3]fill_mode
  input  logic [11:0] fill_max_dist,  // start 时采样；0=整行
  output logic        busy,
  // 输入：每拍 1 个像素的原始灰度对
  input  logic        in_valid,
  output logic        in_ready,
  input  logic [15:0] in_data,        // [7:0]=left gray, [15:8]=right gray
  // 输出：每拍 1 个像素的 64-bit 结果字（格式见 SPEC 2.7）
  output logic        out_valid,
  input  logic        out_ready,
  output logic [63:0] out_data,
  // 帧完成与内部错误
  output logic        done,           // 最后一个输出拍握手后，下一拍输出 1 拍脉冲
  output logic [7:0]  err_flags       // sticky 到下一次 start/abort；正常为 0
);
```

行为要求（必须全部满足，测试会覆盖）：

1. 复位后：`busy=0, in_ready=0, out_valid=0, done=0`。
2. `start`（空闲时）后下一拍起 `busy=1`；采样配置；开始接收本帧恰好 `W*H` 个输入像素。
   仅当 `in_valid && in_ready` 时接收一拍；`in_ready` 可任意拉低反压但不得死锁（out_ready 为 1 且输入持续时最终应能接收）。
3. 接收满 `W*H` 拍后不再置高 `in_ready`（直到下一次 start）。
4. 输出恰好 `W*H` 个 64-bit 结果字，光栅序；`out_valid` 一旦拉高，`out_data` 必须保持到 `out_ready` 握手。
   帧尾最后一个像素（含帧末缺陷修复）必须正确输出。
5. 最后一个输出拍握手后的下一拍：`done=1`（1 拍脉冲）、`busy=0`；随后可接受下一次 `start`。
6. `abort=1`：终止当前帧，清空内部状态，`busy=0, in_ready=0, out_valid=0`，不产生 `done`；
   之后可重新 `start`。若流接口正在传输，允许下一拍完成协议收尾但要保证无残留数据进入新帧。
7. 任意 `in_valid` 空泡和任意 `out_ready` 反压组合下：不丢像素、不重复、不越界、不产生 X。
8. 吞吐：`in_valid`、`out_ready` 持续有效时，稳态 ≥ 1 像素/4 拍（即 ≥ 现有 core 速率）。
9. 配置在 `start` 时采样并生效整帧；帧中途改变 CSR 不影响当前帧。
10. 内部算法严格按 SPEC 第 2 节：census（严格 `>`、外两行两列置 0）、4 路径 SGM、WTA 最小 d 平局、
    conf/亚像素/空洞填充/可选中值，输出字段见 SPEC 2.7。
11. 不实例化任何厂商 IP；可在 Verilator 5.020 / Icarus 12 (`-g2012`) / ModelSim 2020.4 上综合仿真友好。

内部实现提示（非强制）：整个数据通路可以是一个带 `ce` 的同步流水线（core 原逻辑冻结时所有状态一起冻结），
输入/输出各设小 FIFO；`in_ready` 由内部空余容量与帧状态决定；`out_valid` 从输出 FIFO 弹出。
若内部停顿逻辑复杂，可用一个 glitch-free clock-gate 单元对 core/backend 整体门控，但对外端口必须在 `clk` 域。
`census_5x5_stream` 必须保证帧尾把最后 2 行/列的边界 0 census 全部吐出，总输出严格 W*H 对，
且与 MATLAB `census_5x5_ref` 逐位一致。

## 3. `sgm_top.sv` 端口（rtl-axi 负责实现）

```systemverilog
module sgm_top #(
  parameter int IMG_WIDTH             = 640,
  parameter int IMG_HEIGHT            = 480,
  parameter int MAX_MATCH_DEPTH_WIDTH = 5,
  parameter int SGM_P1                = 3,
  parameter int SGM_P2                = 24,
  parameter int SGM_INVALID_COST      = 48,
  parameter int AXI_ADDR_WIDTH        = 32,
  parameter int AXI_DATA_WIDTH        = 64,
  parameter int AXI_ID_WIDTH          = 4,
  parameter int AXIL_ADDR_WIDTH       = 8,
  parameter int CONF_THRESH_DEFAULT   = 8
)(
  input  logic                      aclk,
  input  logic                      aresetn,
  // AXI4-Full slave  s_axi_*  （信号集见 SPEC 3.1）
  // AXI4-Lite slave  s_axil_* （信号集见 SPEC 3.1）
);
```

- 信号命名：`s_axi_awid/awaddr/awlen/awsize/awburst/awlock/awcache/awprot/awqos/awregion/awvalid/awready`，
  `s_axi_wdata/wstrb/wlast/wvalid/wready`，`s_axi_bid/bresp/bvalid/bready`，
  `s_axi_arid/araddr/arlen/arsize/arburst/arlock/arcache/arprot/arqos/arregion/arvalid/arready`，
  `s_axi_rid/rdata/rresp/rlast/rvalid/rready`。
  AXI4-Lite：`s_axil_awaddr/awprot/awvalid/awready`，`s_axil_wdata/wstrb/wvalid/wready`，
  `s_axil_bresp/bvalid/bready`，`s_axil_araddr/arprot/arvalid/arready`，
  `s_axil_rdata/rresp/rvalid/rready`。
- 地址窗口、突发/尺寸/错误响应、CSR 偏移与位定义严格按 SPEC 第 3 节与 `sgm_pkg.sv`。
- 地址窗口：INPUT `0x0100_0000~0x01FF_FFFF`（写），OUTPUT `0x0200_0000~0x02FF_FFFF`（读）。
- 输入端 64-bit 每拍 1 像素，仅用 `[15:0] = {right_gray, left_gray}`，高位忽略；
  向 datapath 转成 16-bit `in_data`。输出 64-bit 直接为 datapath `out_data`。
- 帧控制：
  - `CTRL.START`（W1S）→ 启动一帧（仅空闲可接受；busy 时再写 START 置 `ERR_PROTOCOL`）；
- `STATUS.BUSY` 从 `START` 起保持为 1，直到本帧第 W*H 个输出拍在 AXI R 通道被主机接受
  （`s_axi_rvalid && s_axi_rready` 且计数达到 W*H）；该握手同一沿置 `STATUS.DONE`（W1C）
  并使 `FRAME_COUNT` 自增、`BUSY` 清 0。`datapath.done` 仅表示最后一拍进入 top 输出 FIFO，
  **不**直接驱动 CSR 的 DONE/BUSY（可能早于主机读完最后几拍）。
  - 只有 BUSY/armed 时接受 INPUT 窗口写突发；未 START 的 INPUT 写返回 `SLVERR` 并置 `ERR_PROTOCOL`；
  - 每帧 INPUT 写恰好 `W*H` 拍；超出部分的拍返回 `SLVERR` 并置 `ERR_OVERFLOW`；
  - 输出读最多 `W*H` 拍/帧；超出返回 `SLVERR` 并置 `ERR_UNDERFLOW`；
  - `CTRL.SOFT_RESET` / `ABORT`：按 SPEC 3.5 行为，清空 FIFO/数据通路并回到空闲。
  - 推荐数据流：CSR 配置 → START → 写 `W*H` 拍输入 → 读 `W*H` 拍输出（可在处理过程中边写边读）。
- AXI4-Full 协议要求：INCR、`SIZE=3`、8 字节对齐、LEN 0..255、WSTRB 全 1、LOCK=0；
  W 可先于 AW（前端至少 256 深缓冲）；VALID/READY 规则、B 响应、RLAST、ID 回显正确。
- AXI4-Lite：32-bit，单拍，4 字节对齐，支持 WSTRB 按字节写；AW/W 顺序任意；未对齐/未映射返回 SLVERR。
- 吞吐：输入/输出 FIFO 深度 ≥ 64；ARM 后任意输入节奏 + 任意读反压不得丢数据/死锁。

## 4. 黄金模型与测试数据文件格式（matlab-golden 负责生成）

所有文件位于 `Verification_model/`，每行一个十六进制数，无 `0x` 前缀，行尾 `\n`。
像素顺序为行优先光栅序（`(r=0,c=0), (r=0,c=1), ...`），共 `W*H` 行。

| 文件 | 位宽/行数 | 含义 |
|---|---|---|
| `small_pix.hex` | 4 hex digits × (W*H) | 小配置原始灰度对：`{16'h0?}` 实际为 16-bit：`bits[7:0]=left gray, bits[15:8]=right gray` |
| `small_exp_out.hex` | 16 hex digits × (W*H) | 小配置默认配置（conf_thresh=8, backend_cfg=4'b0011, fill_max_dist=0）的 64-bit 打包输出字 |
| `small_exp_disp_int.hex` | 4 hex digits | 阶段 1：整数视差 |
| `small_exp_conf.hex` | 2 hex digits | 阶段 2：confidence |
| `small_exp_disp_sub.hex` | 4 hex digits | 阶段 3：Q12.4 亚像素（填充前） |
| `small_exp_disp_final.hex` | 4 hex digits | 阶段 4：Q12.4 填充后视差 |
| `small_exp_valid_raw.hex` | 1 hex digit | valid_raw |
| `small_exp_valid_filled.hex` | 1 hex digit | valid_filled |
| `img_pix.hex` | 4 hex digits × 307,200 | 640×480 实图原始灰度对（来自 `test_img/gray/left_gray_resize.png` / `right_gray_resize.png`） |
| `img_exp_out.hex` | 16 hex digits × 307,200 | 实图默认配置 64-bit 打包输出字 |
| `img_exp_disp_int.hex`, `img_exp_conf.hex`, `img_exp_disp_sub.hex`, `img_exp_disp_final.hex`, `img_exp_valid_raw.hex`, `img_exp_valid_filled.hex` | 同上各阶段 | 实图分阶段参考 |

- 小配置：`W=32, H=12, D=32, P1=3, P2=24, INVALID=48`；`small_pix.hex` 为确定性合成/裁剪灰度对，
  黄金模型由同一脚本从原始灰度重新计算 census + SGM + 后端，必须产生非退化结果（有效/无效、置信度阈值都有覆盖）。
- 64-bit 打包输出字字段（bit 位置严格按 SPEC 2.7）：
  `{disp_final[15:0], 6'b0, valid_filled, valid_raw, confidence[7:0], disp_sub[15:0], disp_int[15:0]}`。
- 默认配置：`CONF_THRESH=8, SUBPIX=1, HOLE_FILL=1, MEDIAN=0, FILL_MODE=0(nearest), FILL_MAX_DIST=0`。
- MATLAB 脚本仍需保留原有 `img_got_disp.hex`/`img_exp_disp.hex` 兼容输出（旧回归；若成本高可保持旧脚本不动，
  另建新脚本生成新格式，但 `img_exp_disp.hex` 的语义不得改变）。
- 另需脚本/说明生成小配置参考：建议新增 `Verification_model/small_flow.m` 或在 `sgm_img_flow.m` 中支持参数。
- 后端口径严格按 SPEC 2.3~2.6 的整数规则；若 MATLAB 中用浮点中间量，最终必须按同样整数规则量化。
- 建议同时输出 `*_stats.txt` 统计（有效像素数、填充像素数、置信度均值、视差均值等）便于报告。

## 5. 旧 RTL 迁移与 FIFO 补齐（rtl-legacy 负责）

- 迁移为 `.sv`（模块名/端口/参数名不变，仅语法 SV 化）：`sgm_data_engine`、`census_5x5`、`matrix_5x5`、
  `rgb2gray`、`VESA_AXI_v_3_0`、`signal_sync`、`sgm_new_3`、`sgm_new_5`。
- `sgm_new_4.sv`、`sdp_ram.sv`、`sgm_pkg.sv`、`sgm_core.sv`、`sgm_backend.sv`、`census_5x5_stream.sv`、
  `sgm_datapath.sv`、AXI 相关文件由其他代理负责，legacy 不要修改；可只读引用。
- 新增 `RTL/sgm_fifo_legacy.sv` 实现缺失黑盒（保持原模块名/端口）：
  - `FIFO_8w1024d`：同步 FIFO，端口 `wr_data[7:0], wr_en, wr_full, rd_data[7:0], rd_en, rd_empty, clk, rst`
    （注意 `rst` 为高有效，实例中传 `~rst_n`）；
  - `fifo_256b6d`：异步双时钟 FIFO，端口见 `VESA_AXI_v_3_0.v` 第 279~294 行；
  - `fifo_24b6d`：异步双时钟 FIFO，端口见 `VESA_AXI_v_3_0.v` 第 296~310 行。
  实现需可仿真且行为合理（满/空/水位/almost 等），具体深度按原例化意图（256b6d 深度 256?、24b6d 深度 256? 按命名/用法判断并在注释说明）。
- 更新旧流程文件列表：`Simulation/compile*.do`、`Simulation/run_iverilog.sh`、`Simulation/run_verilator.sh`、
  `Simulation/verilator/sim_main.cpp`（如需要）改为 `.sv`（Icarus 加 `-g2012`），加入 `sgm_fifo_legacy.sv`。
  注意 `Simulation/` 下新 AXI 流程脚本由 rtl-axi 另建，勿修改其新文件。
- 旧回归（迁移后必须 PASS，用 Verilator 和/或 Icarus 实际跑）：
  `tb_sgm_new_4_algo`（0/384 失配）、`tb_sgm_new_4_img`（0/307200 或经 Lead 确认的帧末修复结果）、
  `tb_sgm_new_4`（ALL TESTS PASSED）、`tb_sgm_data_engine_func`（PASS）、`tb_rgb2gray`（PASS）。
  旧 `tb_sgm_new_4_img` 期望 MATLAB 整数视差（无后端）；包装 `sgm_new_4.sv` 输出整数视差。
- 旧 `.v` 文件：迁移并回归通过后删除（git 历史保留）；删除前确认没有脚本/测试再引用。
  不要删除 `sgm_new_4.v`/`sdp_ram.v`（由 rtl-datapath 接管替换为 .sv）。

## 6. 文件所有权汇总

| 负责人 | 可写文件/目录 |
|---|---|
| Lead | `docs/`、最终集成修复、根目录 README、`git` 操作 |
| matlab-golden | `Verification_model/`（新增/修改脚本与 hex；不动旧 hex 语义） |
| rtl-datapath | `RTL/sgm_pkg.sv`、`RTL/sgm_core.sv`、`RTL/sgm_backend.sv`、`RTL/census_5x5_stream.sv`、`RTL/sgm_datapath.sv`、`RTL/sgm_new_4.sv`、`RTL/sdp_ram.sv`、`Bench/datapath/` |
| rtl-axi | `RTL/sgm_axi_slave.sv`、`RTL/sgm_axil_slave.sv`、`RTL/sgm_top.sv`、`RTL/sgm_fifo_axi.sv`（或类似新增 FIFO）、`Bench/axi/`、`Simulation/axi/` |
| rtl-legacy | 第 5 节列出的旧文件迁移、`RTL/sgm_fifo_legacy.sv`、旧 `Simulation/*.do`、`run_iverilog.sh`、`run_verilator.sh`、`verilator/sim_main.cpp`、旧 `Bench/tb_*.v`（如需适配） |

## 7. 验收测试命令建议

- MATLAB 参考生成（Windows PowerShell）：
  `matlab -batch "cd('Verification_model'); sgm_img_flow(640,480,32)"`（或新脚本名，路径不要含问题字符）。
- Verilator lint：WSL 内 `verilator --lint-only -Wall -Wno-fatal --top-module sgm_top RTL/*.sv`
- 回归：WSL 内构建/运行；仓库路径含空格，建议把整个工程 `cp -r` 到 WSL `~/work/` 再 build，
  或按现有脚本复制到 `$TMPDIR`。
- 所有报告/日志放 `test_img/disparity/` 或 `reports/`，不要覆盖旧报告（可新增文件名）。
