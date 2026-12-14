# M2 SV 数据通路实施与验证报告（rtl-datapath）

日期：2026-12-14　范围：`task-2`（`RTL/sgm_pkg.sv`、`sgm_core.sv`、`sgm_backend.sv`、
`census_5x5_stream.sv`、`sgm_datapath.sv`、`sgm_new_4.sv`、`sdp_ram.sv`、`Bench/datapath/`）。

## 1. 文件清单

| 文件 | 说明 |
|---|---|
| `RTL/sgm_pkg.sv` | 按 `docs/INTERFACES.md` §1 的常量/CSR 偏移/位定义（另加 CTRL 位与默认配置常量） |
| `RTL/census_5x5_stream.sv` | 双相机 8-bit 灰度 → 5×5 census，valid/ready，5 行环形行缓冲，帧尾完整输出 W*H 对 |
| `RTL/sgm_core.sv` | 4 路径 SGM + WTA（由 `sgm_new_4.v` 重写），valid/ready + `ce`，4 拍/像素，输出 `d*` 与完整 `Ssum` 向量 |
| `RTL/sgm_backend.sv` | winner margin 置信度、Q12.4 亚像素、行内双向最近/线性填充、可选 3×3 中值，64-bit 打包 |
| `RTL/sgm_datapath.sv` | 冻结端口（INTERFACES §2），集成 census→core→backend + 32 深输出 FIFO，start/abort/done/busy，配置采样 |
| `RTL/sgm_new_4.sv` | 旧端口兼容包装（旧 FIFO 握手、旧内部信号名 `curr_state/row_cnt/col_cnt`），内部例化 `sgm_core` |
| `RTL/sdp_ram.sv` | 简单双端口 RAM 的 SV 版（端口/参数与旧 `.v` 一致；异步复位仅清 `rd_data`，不再整块清 RAM） |
| `Bench/datapath/sim_datapath.cpp` | Verilator 数据通路测试平台：空泡/反压/abort/配置采样/协议与逐字段比对 |
| `Bench/datapath/sim_new4.cpp` | Verilator 旧包装回归平台（FIFO 时序与旧 testbench 一致） |
| `Bench/datapath/sim_census.cpp` | Verilator census 单元比对平台（含空泡/反压/输出稳定性） |
| `Bench/datapath/ref_model.py` | 独立整数参考模型（census/SGM/WTA/后端的 Python 实现），用于校验 MATLAB 黄金文件及生成非默认配置期望 |
| `Bench/datapath/run_all.sh` | 一键构建 + 37 项回归（WSL 中运行，构建在 `$HOME/work/sgm_dp_build`，日志回拷 `Bench/datapath/logs/`） |
| `Bench/datapath/logs/` | 全部运行日志与 `summary.log` |

## 2. 实现要点

### 2.1 census_5x5_stream
- 每相机 5 行 × W × 8-bit 环形行缓冲（`row % 5`），窗口读取为组合逻辑；
  `bit23=(p11>p33) ... bit0=(p55>p33)`，严格 `>`，中心排除；外两行两列及边界中心输出 0。
- 输出调度器按光栅序产生 W*H 对；中心 `(r,c)` 需要输入到 `(min(r+2,H-1), min(c+2,W-1))`，
  因此帧尾两行/两列边界 0 也完整输出，最后几拍输出等待最后一拍输入。
- 输入侧反压条件 `in_row<5 || out_row+2>=in_row` 防止 5 行环形缓冲被覆盖；输出侧在
  `out_valid && !out_ready` 时窗口数据保持稳定。

### 2.2 sgm_core
- 算法与 MATLAB 参考逐位一致：24-bit census 汉明距离 + 左掩码 `col<d → 48`；
  4 路径 Lr0/Lr1/Lr2/Lr3 边界 prev=0；转移式
  `min(prev[d], prev[d-1]+P1, prev[d+1]+P1, P2) - min_k prev[k]`（P1=3,P2=24）；
  `Ssum=Lr0+Lr1+Lr2+Lr3`；WTA 取最小 Ssum，平局取最小 d。
- 3 块独立双端口 RAM 作为 Lr1/Lr2/Lr3 行缓冲（2 bank × W，行奇偶切换），
  每像素 4 拍：`WAIT → READ → AGG → WTA`；稳态 1 像素/4 拍。
- 反压：`in_ready` 仅在接收态有效；输出寄存器 1 深，`out_ready=0` 时在 WTA 态冻结，
  不丢/不重像素；`ce` 可整体冻结。输出 `out_disp`（d*，16-bit）、`out_ssum`
  （D×SUM_WIDTH，d=0 在最低位）、`out_last`。
- **帧末修复**：不再依赖旧 RTL 的共享时隙/提前离开 FRAME_BUSY 逻辑；按输入握手计数
  `(row,col)`，最后一个像素完整走完四路径并经过 WTA 后再返回等待态。旧 640×480 回归中
  唯一失配（帧末 (479,639) got=27/exp=0）消失。

### 2.3 sgm_backend
- 置信度：`second=min_{d!=d*} Ssum[d]`（并列最优 second=best），`conf=clamp(second-best,0,255)`，
  `valid_raw = conf >= conf_thresh`；D=1 时 conf=0。
- 亚像素：按 SPEC 2.4 整数规则，`den=2*(c-+c+-2c0)`，`num=(c--c+)*16`，
  `q=floor((|num|+den/2)/den)`；`q` 用 3 级恢复除法（`T>=8*den` 直接饱和到 8）实现，
  即 clamp ±8；边界 d=0/D-1 或 den<=0 时 delta=0；最终 `disp_sub=(d*<<4)+delta` 钳位到
  `[0,(D-1)<<4]`；`SUBPIXEL_EN=0` 时 delta=0。
- 空洞填充：行内前向记录左最近有效值/距离，后向记录右最近并按规则选择；
  `FILL_MODE=0` 最近（平局取左），`FILL_MODE=1` 线性
  `floor((vL*dR+vR*dL+((dL+dR)>>1))/(dL+dR))`；`FILL_MAX_DIST>0` 时超距视为无候选；
  两侧都无 → `valid_filled=0, disp_final=0`；`HOLE_FILL_EN=0` 时
  `disp_final = valid_raw ? disp_sub : 0`。
- 可选 3×3 中值（`MEDIAN_EN`）：只统计 `valid_filled=1` 邻点；0 个 → 0/无效；
  奇数取中位，偶数取中间两值 `(a+b+1)>>1`（四舍五入）；4 槽环形缓冲加约 1 行延迟，
  通过 `med_slot_ok` 防止覆盖仍在使用的槽。
- 输出字严格按 SPEC 2.7：
  `{disp_final[15:0], 6'b0, valid_filled, valid_raw, conf[7:0], disp_sub[15:0], disp_int[15:0]}`。
- 反压：输入/填充/中值/输出各阶段用 valid/ready 与行缓冲余量流控，输出阻塞时逐级反压
  `in_ready`，不丢拍、不重复。

### 2.4 sgm_datapath
- 冻结端口/参数与 `docs/INTERFACES.md` §2 完全一致。
- `start && !busy && !abort` 接受启动，下一拍 `busy=1`；同拍采样 `conf_thresh`、
  `backend_cfg`、`fill_max_dist` 并锁存整帧。
- 输入侧只接受前 W*H 拍（`in_ready = active && in_count<W*H && census_in_ready`）；
  输出经 32 深 FIFO，`out_data` 在 `out_valid && !out_ready` 期间保持。
- 最后一拍输出握手后一拍：`done=1`（1 拍）、`busy=0`。
- `abort=1`：组合门控 `busy/in_ready/out_valid=0`，同步清空 FIFO、计数器、census/core/backend
  状态；不产生 done，随后可重新 start。
- `err_flags` 恒为 0（内部无协议错误；协议错误由 AXI/CSR 层负责）。
- 外部端口全部同步于 `clk`，未使用门控时钟。

### 2.5 sgm_new_4 兼容包装
- 保留原端口、参数名/默认值和内部层次名 `curr_state/row_cnt/col_cnt`（`tb_sgm_new_4.v`
  层次引用）；FSM 状态编码与旧版一致。
- 2 项预取 FIFO 适配旧 `cmr_census_fifo_rd_en` 时序（posedge 采样 rd_en → negedge 输出数据），
  每帧恰好 W*H 次读脉冲；`cmr_vsync_fifo_rd_en` 在 FRAME_START 维持 1 拍。
- 输出 `disparity_vsync/hsync/href` 与整数视差由 core 结果按光栅序产生，最后一拍正确。

## 3. 验证结果（全部实测，日志见 `Bench/datapath/logs/`）

运行命令（WSL Ubuntu，Verilator 5.020 / Icarus 12）：
```
wsl.exe -d Ubuntu -- bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Bench/datapath/run_all.sh"
```
结果：**37 项 PASS / 0 FAIL**（`logs/summary.log`）。

### 3.1 黄金文件与参考模型自检
- `Bench/datapath/ref_model.py`（独立 Python 整数实现）对 `small_exp_out.hex` 及全部 6 个阶段
  hex（disp_int/conf/disp_sub/disp_final/valid_raw/valid_filled）逐行 diff：**全部一致**。
- 默认小配置数据统计与 gold 一致：valid_raw=129/384，valid_filled=384/384。

### 3.2 census 单元比对
| 测试 | 结果 |
|---|---|
| small 32×12 默认（vs ref_model census） | L/R 失配 **0/384, 0/384**，accepted=emitted=384 |
| small 32×12 空泡 0.3 + 反压 0.5 seed=41 | 失配 **0/384**，无丢拍/死拍，输出稳定检查通过 |
| img 640×480 默认（vs MATLAB `img_l_census.hex/img_r_census.hex`） | L/R 失配 **0/307200, 0/307200** |

### 3.3 datapath 小配置（32×12, D=32）
| 测试 | 结果 |
|---|---|
| 默认配置 vs `small_exp_out.hex` | **0/384 字失配**；disp_int/conf/valid_raw/valid_filled/reserved 均为 0，disp_sub/disp_final 0 失配，MAE=RMS=max=0 LSB |
| 随机空泡 0.3 + 反压 0.3 seed=11 | 0/384，errors=0，周期 1771 |
| 随机空泡 0.7 + 反压 0.8 seed=12 | 0/384，errors=0，周期 2292 |
| 强反压 空泡 0.2 + out_ready 0.9 seed=13 | 0/384，errors=0，周期 4176（全链路阻塞后恢复） |
| abort 测试（帧中途 abort 后重启） | abort 后 busy/in_ready/out_valid/done=0，重启输出 0/384，无 done 残留 |
| start 后中途改 CSR 输入 | 0/384（配置在 start 采样并保持整帧） |
| 吞吐（默认，无空泡/反压） | start→last_out=1703 拍，first_out→last_out 1439 拍；稳态 3.7572 拍/像素，整体 4.4349 拍/像素（小图含启动/排空） |

### 3.4 后端配置开关（小配置，期望由 Python 参考模型生成）
以下全部 **0/384 字失配**（各阶段 0 失配，MAE=RMS=max=0）：

| 用例 | conf | cfg | fmd | 说明 |
|---|---|---|---|---|
| nobackend | 8 | 0 (0000) | 0 | SUBPIXEL/FILL/MEDIAN 全关 |
| subpix_off | 8 | 2 (0010) | 0 | 仅填充，无亚像素 |
| fill_off | 8 | 1 (0001) | 0 | 仅亚像素，无填充 |
| linear | 8 | 11 (1011) | 0 | 线性填充 |
| median | 8 | 7 (0111) | 0 | 3×3 中值 |
| threshold0 | 0 | 3 | 0 | 阈值 0（全部 valid_raw=1） |
| threshold20 | 20 | 3 | 0 | 高阈值（填充分支覆盖） |
| fmd2 | 8 | 3 | 2 | FILL_MAX_DIST=2（覆盖 valid_filled=0 分支） |
| linear_median | 8 | 15 (1111) | 0 | 线性+中值 |
| stress median / linear / fmd2（带空泡+反压） | 8 | 7/11/3 | 0/0/2 | 全部 0 失配，errors=0 |
| stress median heavy（空泡 0.2, bp 0.9） | 8 | 7 | 0 | 0/384，errors=0，周期 4159；覆盖中值槽反压安全 |
| stress linear heavy（空泡 0.2, bp 0.9） | 8 | 11 | 0 | 0/384，errors=0，周期 4081 |
| stress abort + median | 8 | 7 | 0 | abort 后重启输出 0/384，errors=0 |

### 3.5 参数化 D=64 / D=128（小图 32×12）
| 用例 | 结果 |
|---|---|
| D=64（MAX_MATCH_DEPTH_WIDTH=6）vs Python 参考 | 0/384 字失配，全阶段 0 |
| D=128（MAX_MATCH_DEPTH_WIDTH=7）vs Python 参考 | 0/384 字失配，全阶段 0 |

### 3.6 全图 640×480（D=32）
| 测试 | 结果 |
|---|---|
| 默认配置 vs MATLAB `img_exp_out.hex` | **0/307200 字失配**；disp_int/conf/valid_raw/valid_filled/rsv=0；disp_sub/disp_final 0 失配，MAE=RMS=max=0 LSB |
| 吞吐（默认） | start→last_out=1,232,007 拍（4.0104 拍/像素），first_out→last_out=1,226,879 拍（稳态 3.9938 拍/像素），满足 ≥1 像素/4 拍 |
| 随机压力（空泡 0.2, bp 0.4 seed=31） | 0/307200，errors=0，周期 1,233,004 |
| 强反压（空泡 0.3, bp 0.85 seed=32） | 0/307200，errors=0，周期 2,569,206（无丢拍/重复/死锁，输出稳定检查通过） |

### 3.7 旧回归（`sgm_new_4.sv` 包装）
| 测试 | 工具 | 结果 |
|---|---|---|
| `tb_sgm_new_4_algo.v` 等价（32×12） | Verilator | **0/384 失配**，hsync=12，vsync=1，PASS(bit-exact) |
| `tb_sgm_new_4_algo.v` | Icarus 12 -g2012 | **0/384 失配**，pixels=384，hsync=12，vsync=1，FSM 回 IDLE，RESULT: PASS |
| `tb_sgm_new_4_img.v` 等价（640×480） | Verilator | **0/307200 失配**（帧末像素已修复），hsync=480，vsync=1，MAE=0，max=0，PASS(bit-exact) |
| `tb_sgm_new_4.v`（FSM/line FIFO 控制） | Verilator --binary --timing | **ALL TESTS PASSED (PASS 12 / FAIL 0)** |

### 3.8 Icarus / Lint
- Icarus 12 `-g2012`：`sgm_datapath` 层次编译通过；`sgm_new_4 + sgm_core + sdp_ram + tb_sgm_new_4_algo` 编译并回归通过。
  Icarus 对 `always_comb` 中常量选择打印信息性 "sorry: constant selects"（不影响编译/仿真，日志已过滤）。
- Verilator lint（5.020，`--lint-only -Wall -Wno-fatal -Wno-DECLFILENAME`）：
  - `--top-module sgm_datapath`：**无 Error**；告警 10×WIDTHEXPAND（窄位字段赋给 32-bit 组合临时量）、
    8×UNUSEDSIGNAL（如 `core_out_last`、int 临时量高位、`fwd_pre` 未用的字节、`med_avg[0]`）、
    1×SYMRSVDWORD（冻结端口名 `abort` 与 C++ 常用词重名；Verilator 生成的 C++ 成员名为 `__SYM__abort`，
    我们的 C++ 平台已适配；SV 内例化不受影响）。
  - `--top-module sgm_new_4`：无 Error；6×WIDTHEXPAND（计数器与 int 常量比较）、
    4×UNUSEDSIGNAL（`out_ssum/out_last` 及 int 临时量高位）、3×UNUSEDPARAM（旧参数
    `CONFIDENCE_THRE/CONFIDENCE_WIDTH/SGM_LR_WIDTH` 为兼容保留）。
  - 无 LATCH / BLKLOOPINIT / SYNCASYNCNET 告警（已修复调试过程中的问题）。

## 4. 已知问题 / 风险

1. **后端行缓冲为行为级寄存器阵列**（`pre_buf[2][W]×41b`、`left_buf[W]×28b`、`out_buf[W]×58b`、
   `med_buf[4][W]×58b`），仿真与功能正确，但 FPGA 综合时不会自动推断为 BRAM（资源可能明显大于
   SPEC 第 6 节估计）。如需控制 BRAM/时序，可把 `pre_buf/left_buf/out_buf` 换成 `sdp_ram`，
   `med_buf` 换成 4 块按槽独立的 `sdp_ram`；逻辑时序（三遍/行）已经留出足够拍数。
2. **组合关键路径较大**：core 的 32×24-bit popcount 汉明代价与 4×D 转移向量在单拍内组合完成；
   backend 线性填充用 32-bit 组合除法、中值用 9 值组合排序。功能/吞吐达标，但未为 Fmax 优化，
   若综合频率不足可加流水级（每像素有 4 拍余量）。
3. **`sgm_datapath.err_flags` 恒为 0**：数据通路内部无协议错误；溢出/欠帧/协议错误由 AXI/CSR
   层统计。若上层希望 datapath 上报内部错误，需另行约定。
4. **非默认配置的期望来自 Python 独立参考模型**（`Bench/datapath/ref_model.py`），该模型已先与
   MATLAB 小配置全部 7 个黄金文件逐行核对一致；MATLAB 的 `sgm_backend_ref` 本身也支持这些开关，
   如需要可由 Lead 用 MATLAB 生成额外 hex 做二次交叉验证。
5. **Icarus 全图像回归耗时过长**：Icarus 12 跑 640×480 旧图回归未在可接受时间内完成，实际用
   Verilator 完成 0/307200 回归；Icarus 仅用于语法/小配置回归。`tb_sgm_new_4.v` 用
   Verilator `--binary --timing` 通过（Icarus 全帧耗时亦较长）。
6. **旧 `.v` 文件仍在**：`RTL/sgm_new_4.v`、`RTL/sdp_ram.v` 未删除，由 Lead 最终处理；注意
   文件列表不要同时包含同名 `.v` 和 `.sv` 版本。新 `sdp_ram.sv` 复位仅清 `rd_data` 不清阵列
   （依赖 core 行 0 不读、行 r 先写后读的保证；旧 `sdp_ram.v` 保持原样）。
7. Verilator 对 `sgm_datapath` 的 `abort` 端口名会生成 `__SYM__abort` C++ 成员；只影响直接
   把 `sgm_datapath` 作为 Verilator top 的 C++ 平台（本仓库 `sim_datapath.cpp` 已处理）。
