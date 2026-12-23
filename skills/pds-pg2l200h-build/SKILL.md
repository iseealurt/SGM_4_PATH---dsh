---
name: pds-pg2l200h-build
description: 用Pango PDS 2025.2命令行构建PG2L200H工程、检查编译/综合/布局布线/时序/资源，以及创建新批处理工程与诊断常见错误。
---

# PDS PG2L200H Build

## 工具与位置
- `D:\pango\PDS_2025.2-ads\bin\pds_shell.exe`（2025.2 build211867）。
- 工程输入与报告推荐放 `Pango_version_project/sgm_4_path_dsh/hw/...`，不要写只读Reference_project。
- 现有完整参考：`ipcore/ddr3_std/pnr/ddr3_std.pds`（HMIC官方BIST）、`hw/sgm_d64/build/sgm_d64_pg2l200h_eval.pds`（D64核评估）。

## 创建小型批处理工程
1. `set_arch -family Logos2 -device PG2L200H -speedgrade -6 -package FBB676`
2. 每个源文件 `add_design {绝对正斜杠路径} -library work`；约束 `add_constraint {path}`。
3. SystemVerilog（尤其开源verilog-axi或.sv）在compile前设置：
   `set_option -options { top_module {TOP} verilog_standard {SystemVerilog}} [get_filesets design_1]`
4. `compile -top_module TOP`，批处理新建用 `pds_shell -file script.tcl -project_name name.pds`（注意可能生成`name.pds.pds`，核实并规范重命名自己生成的）。
5. 已有工程运行动作：`pds_shell -project full.pds -run synthesize` 或 `-run pnr`（可能触发完整流程）；耗时操作放后台job，不busy-poll。
6. 查报告：`prj_tasks/syn_1/synthesize/...`、`prj_tasks/pnr_1/{report_timing,place_route,generate_bitstream}/...`；总日志project run.log/flow.log及重定向stdout。时序报告找 `Design Summary : All Constraints Met.` 与Performance/Setup/Hold/Recovery/Removal表。

## 诊断经验
- `Verilog-4304 $error not supported`：切SystemVerilog模式。
- 无BOM UTF-8：PowerShell `Set-Content -Encoding utf8`可能带BOM致ADS首行syntax error；用 `[IO.File]::WriteAllText(path,text,[Text.UTF8Encoding]::new($false))`。`buf`是ADS保留字，换名。
- `ConstraintEditor-0046 Object p:xxx not found`：FDC引用不存在顶层端口（复制例程FDC过宽）。
- `ConstraintEditor-0099 Port ... unspecified I/O constraint`：最终bitstream要求所有顶层I/O有LOC；核心评估可能有意不生成bitstream，报告需说明。
- 生成IP FDC可能把整块板非DDR端口也复制；用于自定时须只保留真实顶层/时钟，不能盲用。
- 旧参考例程虽能出bitstream但时序Some Constraints Violated，不可称收敛。报告数字只属于对应工程。

## 整机平台构建经验（soc_top，2026-12-22）
- `pds_shell -file build.tcl -project_name soc_top` 生成的是 `soc_top.pds`；若把 `soc_top.pds` 传给
  `-project_name` 会得到 `soc_top.pds.pds`（D64 评估脚本就是这样，需要手动核实/改名）。
- 已有工程：`pds_shell -project soc_top.pds -run synthesize` 做综合；`-project soc_top.pds -run pnr`
  会从 compile 开始跑完整流程（dev_map→place→route→route_optimize→report_timing→gen_bit_stream）。
  本机 soc_top 全程约 13 分 40 秒；输出重定向到 `pds2025_pnr.log`，看末尾 `Process "Generate Bitstream" done.`。
- `vhdl_standard`无关；综合/时序报告看 `prj_tasks/pnr_1/report_timing/<top>.rtr` 中
  `Design Summary : All Constraints Met.` 和 Performance Summary；PnR后利用率看
  `prj_tasks/pnr_1/place_route/run_route_optimize.log` 的 `Device Utilization Summary :`。
  综合前后 LUT/FF 数字口径不同（综合 `soc_top.snr` 的 Total LUTs，vs PnR 的 CLMA/LUT/CLMS/LUT）。
- GTP_GPLL 输出时钟若被工具推断，日志会打印
  `I: Infer clock: create_generated_clock -name {ref_clk|u_pll_sys/u_gpll/CLKOUT0_Inferred} ... [ get_pins {u_pll_sys/u_gpll:CLKOUT0} ] -edges {1 2 3} -edge_shift {0 1 2} -add`；
  建议在 FDC 里显式用同名 pin 语法 `[get_pins {u_pll_sys/u_gpll:CLKOUT0}]` 定义 `create_generated_clock`
  （`-source [get_ports {ref_clk_p}] -master_clock [get_clocks {ref_clk}] -edges {1 2 3} -edge_shift {0 1 2} -add`），
  再用 `set_clock_groups -asynchronous -group {...} -group {...}` 把 DDR 用时钟和 PLL 输出域分开——
  FDC 编译时能解析，PnR 后报告里时钟名就是自己起的名字（soc_top 中为 `soc_aclk100`/`soc_sgm_clk`）。
- 从 BIST FDC 裁到新顶层：保留 `mem_*`、`ref_clk_p/n`、`free_clk`、`rst_board`、uart 的 LOC/属性；
  删除例程专用端口（ddr_init_done 等）会触发 `ConstraintEditor-0046 object not found`，必须一起删；
  LED 端口按 BIST 的 A20/A17/C19/E18 改名重绑。`free_clk` 板上是 27 MHz，周期要用 37.037 ns（BIST 例程写 20 ns 是给 UART 假定 50MHz，仅示例）。
- 开源 verilog-axi 的 `axi_interconnect` 还依赖 `arbiter.v` 和 `priority_encoder.v`（漏了会报 Verilog-4072
  `'priority_encoder' is referenced to undefined module`）。slave 侧 `s_axi_buser/s_axi_ruser/...` 是
  interconnect 的输出，不能接 `2'b00` 字面量（报 Verilog-4111 illegal lvalue），要接 wire 或 `()`。
- 端口宽度：`axi_interconnect` 参数 `M_ADDR_WIDTH` 是 `M_COUNT*M_REGIONS*32` 位打包（设 30 位地址宽度时
  传 `32'd30`）；S 侧扁平总线按 `{master1, master0}` 拼接，低位是 master0。
- `soc_top` 结果（供回归对比，勿当最终整机）：compile 49s；synth LUT 28,972/159,800、FF 20,463/319,600、
  DRM 73.0/415、APM 2.00/740；PnR All Constraints Met：soc_aclk100 100→158.55 MHz（WNS +3.693）、
  soc_sgm_clk 62.5→69.36 MHz（WNS +1.583）、ddrphy_sysclk 125→142.35 MHz（WNS +0.975）；
  sbit 9,188,552 B sha256 `f6de6f1e...c2f0f5`。

## v0.2 多模块整机的时序迭代经验（2026-12-22 04:22 最终 All Constraints Met）
- **soc_top v0.2**（UART 命令壳 + rect engine + 伪彩 writer + 4-master 互连）最终：synth LUT 34,413 /
  FF 32,249 / DRM 105.5 / APM 8.0；PnR 后 CLMA 8,278、FF 32,351、LUT 38,715（25%）、
  DRM(grid) 107/415（26%）、GPUV/GPLL 4/10；时序 `All Constraints Met`：ddrphy_sysclk 125→133.2445 MHz
  （WNS +0.495）、soc_aclk100 100→105.3297 MHz（+0.506）、soc_sgm_clk 62.5→68.738 MHz（+1.452）、
  rst_clk→293.08；compile→bitstream 17 分 34 秒；sbit sha256 `c8e8dc0a...2068c`。
  报告 `hw/soc/build/soc_top/report_timing_v0p2_allmet.rtr`，日志 `pds2025_pnr_v0p2_allmet.log`。
- **互联 packing 要逐通道核对**：axi_interconnect S_COUNT=N 的 S 侧向量 = `{masterN-1,...,master0}`；
  每个通道（AW/W/B/AR/R）都要列出 `{mN_x,mN-1_x,...,m0_x}`。v0.1→v0.2 中曾把 master2 的 AW/W 接成 0，
  rect 写通道永不发出，PDS 把大片逻辑/DRAM 剪掉（DRM 不增）——这种 bug 在 compile/synth 不报错，
  只会在功能/资源分析时发现。改 S_COUNT 后顺手检查每行向量拼接总宽度。
- **125 MHz 上 DRM→APM→乘加链必须流水**：rect engine 若把 DRM 读出、2 级 APM 乘、加法、移位累加放同拍，
  ddrphy_sysclk WNS 会到 −3.7 ns（即使时钟只是 125 MHz）。做法：先寄 DRM 输出到 fabric FF（`g01_q`等），
  再分拍：权重→乘积→部分和（slo/shi 寄存）→最终和+选通累加。每拆一级，Fmax 明显改善。
- **命令行的 512-bit line 译码不能单拍做全**：`pend_line→decode→range check→window_ms` 单拍 10 ns 过不了，
  拆成 `match_kind`（寄存 kind_q）→ `decode_kind`（寄存 dec_q）→ `P_APPLY`（写 window_ms/mon_en/rk_q）
  三拍即可（soc_aclk100 从 −0.427 提到 +0.506）。生成代码用 case 函数最易调整。
- **LUT-RAM FIFO 的写地址路径**：`wbin→mem WADDR` 会成为 125 MHz 关键路径；async FIFO 的存储器写加一级
  寄存（`we_q/wa_q/wd_q`；指针仍立即前进，读侧有两级 Gray 指针同步所以语义不变）即可。
  同理，伪彩从 FIFO 读数据时先把读字寄到 `d_q` 再算，掩码行别用 640:1 变址 mux，改成每像素右移 1 位的
  640-bit 移位寄存器 + 32:1 小 mux。
- **不要用 `pds_shell -file` 改已存在工程的 action 选项**：`-file` 会 `create_project <脚本名>.pds -force`
  新建项目（并覆盖同目录 impl.tcl/run.log）；它也不能和 `-project` 同时用。`optimize_multi_corner_timing`
  在 soc_top 工程里是只读（默认已多角分析）。想跑自定义流程可在脚本开头 `open_project {..soc_top.pds}`
  先打开已有工程再 `launch_tasks`（`get_tasks` 需要参数，不能裸 `puts [get_tasks]`）。

## v0.3 HDMI 显示接入（2026-12-22 06:15）
- `soc_top` v0.3 加了 1080p60 显示：`soc_hdmi_timing` / `soc_display_fetch`(AXI4 master4, 5-master 互连) /
  `soc_display_linebuf`(6×256×64 双时钟 RAM → 6 DRM36K) / `soc_display_out` + 参考 TMDS（tmds_encoder,
  outputserdes, rgb2tmds）。综合 LUT 35,603 / FF 34,380 / DRM 111.5；PnR 后 CLMA 8,678、FF 34,479、
  LUT 40,216、IO 89、DRM(grid) 112/415；18m02s；bitstream sha256 `ef923631...5b325`。
  Report `report_timing_v0p3_display.rtr`：**Some Constraints Violated，唯一违例 = GTP_OSERDES
  OCLKDIV/SERCLK skew 检查（slow −0.274 / fast −0.198 ns，8 endpoints）**；其他 Setup/Hold/Recovery/
  Removal/MPW 全过（ddr 136.18 +0.657、aclk100 129.13 +2.256、sgm 68.58 +1.418、pix 161.89 +0.557、
  tmds 1012.57 +0.359）。
- **PDS 推断 PLL 时钟**：加显式 `create_generated_clock` 前先跑 synth，看日志 `I: Infer clock:` 打印的
  edges/edge_shift 并照抄（u_pll_disp: CLKOUT0 {1 2 3}/{0 -15.151 -30.303}，CLKOUT1 {0 -17.844618 -35.690200}；
  `-add`，master_clock free_clk）。display 两时钟同一 `set_clock_groups -asynchronous` 的同一 group。
- **TMDS OSERDES 复位路径**：把 `rgb2tmds.rstn` 接到 outputserdes 会在像素域→742.5MHz 域产生
  Recovery −1.355 / Removal −0.223 违例（`u_rst_pix/sync[0] → OutputBuffer/OSR_IOLHR`）。改法：给
  outputserdes 单独 `rstn_ser`，soc_top 接 `1'b1`（RST 常 0，GRS_EN TRUE 负责上电复位）；tmds_encoder
  仍用 pix 域复位。encoder→OSERDES 的数据路径在 pix 域内。
- **OSERDES OCLK/SERCLK skew 检查**：`Skew Summary` 里 `OCLKDIV → SERCLK` 的 actual skew 来自两棵
  时钟树的 post-route 插入延迟差（OCLKDIV 4.157 vs SERCLK 4.945 → 0.554，去 pessimism 后），required 0.280。
  加专用 BUFG（只驱动 OCLKDIV）不改变结果（仍 4.157）。`set_clock_latency -source X` 是**设置**（替换）
  源延迟不是叠加，同时改变 actual 与 required skew：X=0.554 → −1.397；X=2.100 → slow 两方向通过
  (+0.110/+0.149) 但 fast tmds→pix −0.074 → 不要用约束掩盖，删除。原厂 PG2L200H HDMI 参考也是
  Some Constraints Violated。上板前必须确认相位余量。
- **时钟相关输出端口**：`led[*]`、`uart_txd` 是异步慢速输出，PDS 会给它们默认的端口 setup 检查并报
  −0.274 之类；直接 `set_false_path -to [get_ports {led[0] led[1] led[2] led[3] uart_txd}]`（寄存器输出也
  可能被合并/仍需它）。
- **FDC `set_clock_latency` 必须带 `-source`**（否则 Flow-0076 "Option '-source' is required"）。
- **rect 引擎读地址链**：`lutrow` 40:1 选择→sx8/sy8→ix/iy→DRM ADB 在 125MHz 上会 −0.062；加一级
  `R_PIX` 组态寄存（ix_r/iy_r/fx_r/fy_r/valid_r 寄存后再用于 R_RD1/R_RD2 与权重）后 ddrphy +0.657。
- **命令壳十进制 parse**：16 位逐字符乘法链 100MHz 上 −0.305；改逐位 FSM `P_PARSE`（parse_idx 从 7 到
  len_q，parse_val<=parse_val*10+digit，parse_val>6553 置 bad），`decode_kind` kind=11 只置 rk。生成器
  `tools/gen_cmd_shell.py` 是源，改完重跑生成 `soc_cmd_shell.sv`。
- **双时钟同步读 RAM 推断**：`always_ff @(posedge wclk) if (we) mem[wa]<=wd; always_ff @(posedge rclk) rd<=mem[ra];`
  在 PDS 里推断为 1 个 GTP_DRM36K（256×64 探针 `build/dcram_probe`：DRM 1.0，LUT 0，FF 0），可以放心做
  行缓冲；注意同一目录别留多个自动生成的 .pds（`-file` 会创建 `<script名>.pds`）。

## v0.4/v0.5 相机采集与帧缓冲所有权（2026-12-22 07:05）
- 相机 28 口：camera_j26_pg2l200h.fdc 作为第二 `add_constraint` 加入工程（不要改它），主 FDC 要另加
  `create_clock cam1_pclk/cam2_pclk -period 14.0 [get_ports cmr_N_pclk]` 与异步组，否则 pclk 域无时钟约束。
  相机 SCL 在 FDC 是 OUTPUT → 顶层 `assign scl = oe ? 0 : 1`（不是 z）；SDA inout → `oe ? 0 : 1'bz` 并回读。
- 264-bit×32 异步 FIFO（soc_async_fifo WIDTH=264 ADDR_BITS=5）综合是 LUT 分布式 RAM（DRM 不增），
  LUT +2.5k 量级正常；soc_dvp_capture 在 pclk 域、soc_cam_dma 在 aclk125，marker 用 8-bit tag 前缀
  （0=pixel beat, 1=SOF, 2=EOF）；EOF 带 pix/line/beat 计数与 ovf 标志，sys 侧校验通过才 ev_good。
- 帧槽所有权放 aclk125（soc_frame_mgr），相机 DMA 在 SOF 之后 D_ALLOC 询问 alloc_ok（slot=seq[1:0]）；
  拒绝→D_DROP 消费到 EOF 并发 ev_starve。slot 状态别用未打包的 unpacked 数组索引（PDS 可能不认），
  用 packed 2D `logic [3:0][1:0] st;`。
- 定序器 q_sgm_start 在同一拍同时给 in_dma/pseudo start；跨到 100MHz bridge start 用 toggle+3FF+XOR
  （不可直接用 100MHz 的一拍脉冲跨回 125MHz，会漏）。统计事件全部改用 toggle 同步（soc_event_sync N=8），
  不要再用 sticky 沿一次性计数。
- rect 引擎把 4 个 base 从参数改成输入（top 给 pair 槽基址），pseudo_writer 加 pseudo_base 输入；
  顺序器/帧管理器在 125MHz，顶层原一次性自动链已删（fill_done_q 仍在 compute_busy 里）。
- v0.5 构建：synth LUT 38,635 / FF 38,018 / DRM 111.5；PnR CLMA 9,486、FF 38,128、LUT 43,496、IO 117、
  DRM(grid) 113；21m39s；bitstream sha256 `92eb01c6...5ab7c`；setup 全过（ddr +0.671、aclk100 +2.002、
  pix +0.299、tmds +0.359、cam1 +2.341、cam2 +2.312），唯一违例仍 OSERDES skew −0.274/−0.198。
- ModelSim：`vlog` 可用但 `vsim` 报无 license（qhsimvl/msimhdlsim）→ 功能仿真此机不可行；TB 文件要无 BOM、
  do 文件里路径用正斜杠（反斜杠在 Tcl 里会被当转义）。

## v0.6 显示槽跟随 / PSEUDO 三缓冲（2026-12-22 07:29）
- `soc_frame_mgr` 增加 PSEUDO 三槽（pst/pref，slot0..2，`pfree` 需接受 refcnt==0 的 OLD/非最新 READY 才能
  持续分配；否则 3 槽用满后 `pseudo_avail` 永假）、`disp_acq` 处理（acq_pend 在无帧事件的评估分支里执行，
  释放旧 hold 的引用 → acquire latest1/latest2/p_latest，refcnt+1，hold_slot_*/hold_valid_* 输出）。
- 显示握手：pix 域 `frame_tog`（frame_start 翻转）→ 125MHz 3FF 沿检测 → disp_acq；hold 槽 2FF 回 pix，
  在 vcnt==68 & hcnt==0 锁存 disp_*_base 与 dis p_en（源行首 vcnt 73 / 603）。display_fetch 三基址/使能
  由参数改输入（内部再 2FF），en 无效 region 不取数→整行黑。
- 伪彩 writer base 由 `cur_pseudo_base = 0xB00000 + pair_pseudo_slot<<20` 提供（原来固定 0xB00000）。
- v0.6 构建：synth LUT 38,764 / FF 38,109 / DRM 111.5；PnR CLMA 9,485、FF 38,232、LUT 43,753、IO 117、
  DRM(grid) 112；20m07s；bitstream sha256 `c0bc22b8...1b14`；setup 全过（ddr +0.534、aclk100 +1.328、
  sgm +1.449、pix +0.706、tmds +0.359、cam1 +2.008、cam2 +2.360）；唯一违例仍 OSERDES skew。

## v0.7 iverilog 单元仿真 + 2 个真实缺陷修复（2026-12-22 07:54）
- WSL Ubuntu 自带 iverilog/verilator（无需安装）；ModelSim `vsim` 无 license。TB 放 `hw/soc/sim/cam_tb/`，
  `run_all.sh` 拷到 `~/sgm_sim/<t>/` 编译运行（/mnt/e 带空格路径 + I/O 慢）。iverilog 不认层次引用
  localparam 之类（dut.tag_in 绑定失败 → 用 dut.rdata[263:256]）；TB 的 FIFO model 数组要 ≥ 所有帧条目总和
  （4 帧×19202=76808 条目，别用 65536）。
- 仿真发现的两个真缺陷：cam_dma D_NEXT 在 burst 后又 pop 数据（rpop 在 D_NEXT 无条件）→ 只写 8 beat；
  已修（D_NEXT 仅 tag!=0 才弹出，否则回 D_AW）。frame_mgr pair_pseudo_slot 组合 pfree 在 start_pair 后
  立即变为下一槽 → 改成 pair_pseudo_slot_r 寄存器（PDS 把它 merge 到同值的 cur_pslot）。
- v0.7 构建：synth LUT 38,752 / FF 38,106 / DRM 111.5；PnR CLMA 9,461、FF 38,220、LUT 43,747、IO 117、
  DRM(grid) 112；20m50s；bitstream sha256 `25f95c76...aeeae`；setup 全过（ddr +0.843、aclk100 +1.955、
  sgm +1.371、pix +0.578、tmds +0.359、cam1 +1.593、cam2 +1.769）；唯一违例仍 OSERDES skew。
- 建议后续：给 rect_engine/pseudo_writer/display 也写 iverilog TB（有 memory model 就能跑）；ABORT/Flash 未做。

## v0.8 rect_engine 单元仿真 + 灰度移位 bug 修复（2026-12-22 08:22）
- `tb_rect_engine.sv`：行为 256-bit AXI4 单拍内存（360000 字），左右目镜像双色 RGB565（0x8410→灰128，
  0x4208→灰64），LUT dx=dy=0 / dx=+8 / dx=+4 三遍；CORR 灰度 = 32 像素/256-bit 字（LSB 像素0，20 字/行），
  mask 是全局 p=y*640+x 位图（word=p>>8，LSB 先）；恒等 LUT 下 valid 仅 x≤638 且 y≤478（ix=639/iy=479
  越界），dx=+8 时 x≤637，dx=+4 时 x≤638 且 x=319 灰度 96；一轮 6.66M 周期、三轮 vvp 约 73 s。
  iverilog 会对 always_comb 里常量部分选择打 "sorry: constant selects ... (all bits included)" 警告，
  只是敏感列表保守，不影响结果（stderr 重定向 2>/dev/null 可静音）。
- 发现 bug：rect gray_out_c = sum_c[15:8]（>>8），应为 (sum+32)>>6 = sum_c[13:6]（权重和 64）。
  改了 1 行后三遍 PASS。
- v0.8 构建：synth LUT 38,748 / FF 38,106 / DRM 111.5；PnR CLMA 9,441、FF 38,222、LUT 43,785、IO 117、
  DRM(grid) 112；20m37s；bitstream sha256 `ed98d60a...e8c2d`；setup 全过（ddr +0.744、aclk100 +1.145、
  sgm +1.477、pix +0.530、tmds +0.359、cam1 +1.629、cam2 +1.285）；唯一违例仍 OSERDES skew。
- 下一步仿真：pseudo_writer（mask 行读取/移位寄存器/JET/8-beat 写）、display、sequencer。

## v0.9 pseudo_writer 单元仿真 + mr_win 截断 bug（2026-12-22 08:25）
- tb_pseudo_writer.sv：行为 AXI4 内存（单拍读 mask 6 beat/行，8-beat burst 写 PSEUDO），r_data 用
  `always @(pin) r_data = word_of(pin)`（pin 在 r_pop 时 +1；注意 time0 的 r_data 要先 `r_data=word_of(0)`，
  否则第一个像素采到 X）；全帧 307200 像素核对 → PASS（658,561 周期、2400 burst、19200 W beat、2880 次读）。
- 发现 bug：`mr_win` 640-bit，`rshift_c << 31` 丢掉右 mask 最高 31 位（x-d 609..639）→ 5238 像素错黑。
  改 671-bit：`logic [670:0] mr_win; mr_win <= {rshift_c[639:0],31'd0}; mr_win <= {1'b0,mr_win[670:1]};`
- iverilog 不认参数位选择（`TOTAL_PIX[0]` → syntax error），把它从 unused_ok 里删掉即可。
- tb 里不要漏 endmodule（iverilog 会报 "xxx.sv: <行数+1>: syntax error"，定位是 EOF）。
- 7 个 TB 全 PASS（run_all.sh 已加 pseudo_writer）。下一步：display/sequencer 仿真、ABORT、Flash。

## v0.10 display 数据通路单元仿真 + line-buffer bank 错位 bug（2026-12-22 08:50）
- tb_display.sv + stub_serdes.v（GTP_OUTBUFDS / GTP_OSERDES_E2 空桩，仅 iverilog；tmds_clk/oclkdiv 接 pix_clk）。
  实例 display_out + fetch + linebuf + 行为 AXI 读内存（INCR burst：ar 握手后 rbeat 从 0 到 arlen，rlast=rbeat==arlen）。
  必须用**行相关**图案（如 px=((y&7)<<10)+x），行无关图案会掩盖行错位/换行错位。
  从 vcnt=73 跑到 ypos=570：监视内部 u_out.pix565（用 prev_x/prev_y 与 rsel_q 对齐 1 拍流水），
  L/R 各 307200 全对、pseudo(en_p=0)+黑区全 0 → TB_DISPLAY_PASS（32s / 1.34M 像素周期）。
- 发现 bug：display 读行缓冲 bank 错：`lbank=line_y[0]`、`bank_q<=ypos[0]` → ~(vcnt&1)，而 fetch 把目标行 W
  写到 bank W&1（在 W-1 行预取）→ 显示总读相邻一行。改 `lbank=~line_y[0]`、`bank_q<=~ypos[0]`。首行读未初始化→黑。
- 8 个 iverilog TB 全 PASS（run_all.sh 已含 display：需编译 rgb2tmds.v/tmds_encoder.v/outputserdes.v + stub）。
  累计 5 个真实 bug。剩：sequencer、SGM 桥/输入 DMA 未仿真；ABORT/Flash 未做。

## v0.11 集成：LUT loader/CRC32/lut_valid + ABORT（2026-12-22 09:27）
- `soc_lut_loader.sv`（AXI4 master 7，互连 S_COUNT=8）：fl_req/fl_addr/fl_valid/fl_data 字节流；64B 头校验
  （magic SGLT/version/尺寸/偏移/大小/保留→header_crc32）；**CRC32 比较要取反**：函数初值 FFFFFFFF 的反射
  CRC 结果 = ~crc（与 zlib.crc32 相同）；头比较 `h_hcrc == ~hdr_crc_calc`，数据比较 `crc_data == ~exp`。
  2×614400B 写 LUT_L/R：每 512B（16×256-bit wbuf）发 AWLEN=15 burst，每目 1200 burst；`lut_valid` 只有两目
  CRC 都过才置 1（err_hdr/err_crc 粘滞）。
- `soc_lut_preload_src.sv`（tools/gen_lut_preload.py 生成）：预装恒等 LUT（全 0）镜像 + 合法头
  （左右 CRC=0xC656B350，header_crc32=0x80D5C876）；fl_valid 可恒 1（loader 只在读状态采样）。
  顶层 lut_valid → STATUS lut/init、seq_busy 加 ~lut_valid；err bits: 1 cam_init,2 cam_ovf,3 raw_starve,
  4 lut_hdr,5 lut_crc,6 bus,7 sgm,8 rect,9 disp(sink_err)。
- ABORT：cmd_abort_pulse(100M)→toggle→abort_125；frame_mgr abort_pend 在无帧事件周期处理：清 candidate/
  pending、proc_active 时释放处理中槽引用并把 cur_pslot FILL→FREE；定序器 Q_RECT/Q_SGM 收到 abort 直接
  Q_IDLE（不 pair_done、不提交）；seq_busy 增 rect_busy|in_dma_busy|sink_busy|br_busy(2FF)。
  未写 SGM CTRL.ABORT（在途引擎跑完不发布）。STOP 不变。
- v0.11 构建：synth LUT 40,705 / FF 43,264 / DRM 111.5；PnR CLMA 10,804、FF 43,376、LUT 47,178、IO 117、
  DRM(grid) 112；18m35s；bitstream sha256 `d5cab06a...56db0`；setup 全过（ddr +0.584、aclk100 +1.753、
  sgm +1.237、pix +0.720、tmds +0.359、cam1 +1.639、cam2 +1.290）；唯一违例仍 OSERDES skew。
- 9 个 iverilog TB 全 PASS（含 tb_lut_loader，1.27M 周期约 11s）；累计 6 个真实 RTL 缺陷。

## v0.12（2026-12-22 09:55）：STATUS / SGM-ready 门控补齐，最终集成状态
- seq_busy 加 ~sgm_ready（2FF 125M）；mgr cand_valid_o → STATUS candidate（2FF 100M）；busy 加 rect_busy_c。
- v0.12 构建：synth LUT 40,716 / FF 43,270 / DRM 111.5；PnR CLMA 10,747、FF 43,377、LUT 47,236、IO 117、
  DRM(grid) 112；19m11s；bitstream sha256 `cbfe863b...cc8dc`；setup 全过（ddr +0.613、aclk100 +1.077、
  sgm +1.470、pix +0.678、tmds +0.359、cam1 +0.882、cam2 +4.075）；唯一违例仍 OSERDES skew（−0.274/−0.198）。
- 最终交付工程：hw/soc/build/soc_top/soc_top.pds；报告 report_timing_v0p12_final.rtr；文档 MIGRATION §2.21/§7.12。

## v0.13（2026-12-22 13:18）：P1 cocotb 单元仿真 + 4 个真实 RTL 缺陷修复
- 按 SIM_PLAN v2.1 完成 P1：`hw/soc/sim/cocotb/` 9 目录（cocotb 2.1.0 + iverilog 12.0），`make p1`（seed 20261222）9/9 PASS，71 testcase/1054 CHECK，1064.8 s → `results_cocotb_p1.txt`（gate_p1: PASS）；报告 `sim/reports/P1_UNIT_REPORT.md`、审计 `VERIFICATION_AUDIT.md`。**P1/P2 单模块 = cocotb；只有 P3/P4 用 Verilator+SV。**
- 修复（v0.13）：`soc_frame_mgr` acquire 同槽重取 refcnt 泄漏（同槽时跳过 dec/inc，L/R/pseudo）；`soc_cmd_shell` THRESH 16-bit 回绕（改 `tools/gen_cmd_shell.py` 后重生成：parse_val<=1000 才乘加，>1000 冻结→ERR RANGE）；`soc_cam_dma` 帧中 SOF 绕过 alloc（D_MARK 以旧 seq/slot 发 ev_bad 后走新增 D_SOF2ALLOC→D_ALLOC；D_DROP 遇 SOF 亦重同步）；`soc_display_fetch` 4KB 跨界（每行 3×512B ARLEN=15 → 5×256B ARLEN=7，地址 base+row*1280+idx*256；beat_no=burst*8+beat）。`soc_dvp_capture` overflow 注释改 bit1(data[53])。
- 仿真经验：cocotb 2.x 用 `cocotb_tools.runner.get_runner("icarus")`，`build_args=["-g2012"]`、`timescale=("1ns","1ps")`；build_dir 放 WSL `~/sgm_sim/p1/<dir>/sim_build`；`make` 的 `CURDIR` 保空格路径（不能用 `abspath`）；run.log/结果必须由 `results.xml` failures 与退出码推导，不能硬编码 PASS；每个 P1 目录 `run.py` 支持 `--seed`。
- v0.13 构建：`pds_shell -project soc_top.pds -run pnr` exit 0，**21m30s**；synth LUT 40,720 / FF 43,269 / DRM 111.5；PnR CLMA 10,825、FF 43,376、LUT 47,243（30%）、IO 117、DRM(grid) 112；setup 全过（ddr 134.4086 +0.560、aclk100 124.7972 +1.987、sgm 68.0596 +1.307、pix 163.8538 +0.631、tmds 1012.5694 +0.359、cam1 79.2330 +1.379、cam2 78.2963 +1.228），hold/recovery/removal/MPW 全过；唯一违例仍 OSERDES skew slow −0.274 / fast −0.198（8 endpoints）；bitstream `soc_top_v0p13.sbit` sha256 `1b74b9b3ce0be75da41b278a02ae26c9643f71e2b1f3540adb425d3120683602`；报告 `report_timing_v0p13.rtr`、日志 `pds2025_pnr_v0p13.log`。
- P0 遗留（未做）：PDS Compile Simulation Libraries→`sim/pds_simlib/`、Verilator `sv/` 平台与 `sv/lib/`、UVM/SV 探针 S-1（P3/P4 前提）。P2/P3/P4 未开始。
