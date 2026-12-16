# M2 SV 数据通路实施与验证报告（rtl-datapath）

日期：2026-12-14（2026-12-15 按 SPEC v0.3 新空洞填充更新，task-7）
范围：`task-2`（`RTL/sgm_pkg.sv`、`sgm_core.sv`、`sgm_backend.sv`、
`census_5x5_stream.sv`、`sgm_datapath.sv`、`sgm_new_4.sv`、`sdp_ram.sv`、`Bench/datapath/`）。

> **2026-12-16 更新（30 fps 性能收敛）**：`sgm_core.sv` 已优化为六状态平衡树流水线
> （6 拍/像素，行缓冲字携带 `pmin`；`RTL/sgm_backend_fpga.sv` 同步优化为三遍行扫描
> + 并发发射器）。 本报告 3.6 节及下文中的“4 拍/像素”“1,235,846 拍”“3.9875 拍/像素”
> 是优化前基线的历史记录，已由本次回归日志覆盖更新：优化后实图 `start→last_out` =
> 1,850,246 拍（6.0229 拍/像素，稳态 5.9750），全 37 项仍 PASS=37 FAIL=0；PG2L50H
> 部署数据通路实图 1,853,408 拍，62.5 MHz 下 33.72 fps。 最新数据见
> [`docs/PERFORMANCE_30FPS.md`](../../docs/PERFORMANCE_30FPS.md)。

> 2026-12-15 更新（SPEC v0.3 §2.5）：空洞填充改为 2 轮全局同步 3×3 距离加权插值
> （正交权重 2、对角权重 1，`floor((2*num+den)/(2*den))`）+ 残留空洞行内最近/线性回退；
> `FILL_MODE`/`FILL_MAX_DIST` 只作用于残留回退；可选 3×3 中值仍在填充之后。
> 本节起所有测试数据均为该版本 RTL/ref_model/新 MATLAB golden 的实测结果。

## 1. 文件清单

| 文件 | 说明 |
|---|---|
| `RTL/sgm_pkg.sv` | 按 `docs/INTERFACES.md` §1 的常量/CSR 偏移/位定义（另加 CTRL 位与默认配置常量） |
| `RTL/census_5x5_stream.sv` | 双相机 8-bit 灰度 → 5×5 census，valid/ready，5 行环形行缓冲，帧尾完整输出 W*H 对 |
| `RTL/sgm_core.sv` | 4 路径 SGM + WTA（由 `sgm_new_4.v` 重写），valid/ready + `ce`，六状态平衡树流水线（6 拍/像素），输出 `d*` 与完整 `Ssum` 向量 |
| `RTL/sgm_backend.sv` | winner margin 置信度、Q12.4 亚像素、2 轮 3×3 距离加权空洞填充 + 残留行内最近/线性回退、可选 3×3 中值，64-bit 打包 |
| `RTL/sgm_datapath.sv` | 冻结端口（INTERFACES §2），集成 census→core→backend + 32 深输出 FIFO，start/abort/done/busy，配置采样 |
| `RTL/sgm_new_4.sv` | 旧端口兼容包装（旧 FIFO 握手、旧内部信号名 `curr_state/row_cnt/col_cnt`），内部例化 `sgm_core` |
| `RTL/sdp_ram.sv` | 简单双端口 RAM 的 SV 版（端口/参数与旧 `.v` 一致；异步复位仅清 `rd_data`，不再整块清 RAM） |
| `Bench/datapath/sim_datapath.cpp` | Verilator 数据通路测试平台：空泡/反压/abort/配置采样/协议与逐字段比对 |
| `Bench/datapath/sim_new4.cpp` | Verilator 旧包装回归平台（FIFO 时序与旧 testbench 一致） |
| `Bench/datapath/sim_census.cpp` | Verilator census 单元比对平台（含空泡/反压/输出稳定性） |
| `Bench/datapath/ref_model.py` | 独立整数参考模型（census/SGM/WTA/后端 Python 实现；含 SPEC v0.3 §2.5 的 2 轮 3×3 加权填充 + 残留行内回退），用于校验 MATLAB 黄金文件及生成非默认配置期望 |
| `Bench/datapath/run_all.sh` | 一键构建 + 37 项回归（WSL 中运行，构建在 `$HOME/work/sgm_dp_build`，日志回拷 `Bench/datapath/logs/`） |
| `Bench/datapath/check_ref_vs_golden.sh` | `ref_model.py` 对 MATLAB 黄金文件的全 stage + 打包字比对（small/img D=32/img_d128 D=128），结果写入 `logs/ref_golden_check.log` |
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
- 空洞填充（SPEC v0.3 §2.5）：`HOLE_FILL_EN=0` 时
  `valid_filled = valid_raw`，`disp_final = valid_raw ? disp_sub : 0`（行为不变）。
  `HOLE_FILL_EN=1` 时：
  - 输入写入级把 `{valid_raw, conf, disp_sub, disp_int}`（41-bit pre 字段）写入
    4 行原始 ring `pre_buf`；填充引擎每迭代处理一行 `k`（原始行就绪时约 `3W` 拍/行，
    低于 core 的 4 拍/像素，可被流水隐藏）：
    `S_INIT`（第 0 行 pass 1）→ `r1_buf[0]`；`S_R1`（第 `k+1` 行 pass 1，读
    `pre_buf` 行 `k..k+2`）→ `r1_buf[(k+1)%3]`；`S_R2`（第 `k` 行 pass 2，读
    `r1_buf` 行 `k-1..k+1`）→ `r2_buf`，同时前向扫描左最近有效值/距离 → `left_buf`；
    `S_BWD`（后向右最近扫描 + 残留回退）→ `fill_ring[k%4]`。
    每轮只读上一轮结果（pass 1 读原始 `disp_sub/valid_raw`，pass 2 只读 pass 1 的
    `r1_buf`），因此是全局同步的两轮；3×3 权重正交=2、对角=1，中心不参与，越界邻点忽略；
    `num=Σw*val, den=Σw`，`den>0` 时 `val=floor((2*num+den)/(2*den))`（round half up）、
    valid=1，`den=0` 时 0/无效。
  - 步骤 3 以 pass 2 的 `r2_buf` valid/value 为有效定义做行内回退：前向 `left_buf`
    记录左最近，后向扫描得右最近；`FILL_MODE=0` 取最近（平局取左），`FILL_MODE=1`
    两侧都有时线性 `floor((vL*dR+vR*dL+((dL+dR)>>1))/(dL+dR))`；`FILL_MAX_DIST>0`
    时超距候选视为不存在；单侧取该侧；两侧都无 → `valid_filled=0, disp_final=0`。
    `FILL_MODE`/`FILL_MAX_DIST` 仅影响这一步残留回退。
- 可选 3×3 中值（`MEDIAN_EN`）仍在填充之后：只统计 `valid_filled=1` 邻点；0 个 → 0/无效；
  奇数取中位，偶数取中间两值 `(a+b+1)>>1`（四舍五入）；读 `fill_ring` 的 4 行 ring，
  约 2 行延迟，用 ring 安全条件（输出引擎读完该槽后才允许覆盖）防止覆盖仍在使用的槽。
- 输出字严格按 SPEC 2.7：
  `{disp_final[15:0], 6'b0, valid_filled, valid_raw, conf[7:0], disp_sub[15:0], disp_int[15:0]}`。
- 反压：输入写入/填充引擎/输出发射（含中值）各阶段用 valid/ready 与 ring 余量流控
  （`pre_buf` 4 行、`r1_buf` 3 行、`fill_ring` 4 行）；输出阻塞时 `fill_ring` 满则
  填充引擎停顿，`pre_buf` 满则输入写入停顿并反压 `in_ready`，不丢拍、不重复，
  stall 期间 `out_data/out_valid` 保持稳定。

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
- `Bench/datapath/ref_model.py`（独立 Python 整数实现，新 2 轮 3×3 加权填充 + 残留行内回退）
  对比 MATLAB 重新生成的黄金文件（`Bench/datapath/check_ref_vs_golden.sh`，日志
  `logs/ref_golden_check.log`），全部 6 个阶段 hex 与 64-bit 打包输出逐行 diff 均为 **0 失配**：
  - small 32×12 D=32：全部 stage + packed **MATCH**；
  - img 640×480 D=32：全部 stage + packed **MATCH**（307,200 字）；
  - img_d128 640×480 D=128：全部 stage + packed **MATCH**（307,200 字）。
- 填充算法另用一份独立编写的 Python 实现做随机自检（17×9 随机 `disp_sub/valid_raw`，
  nearest/linear/`FILL_MAX_DIST`=0..5/中值组合）：与 `ref_model.py` 逐像素一致。
- 默认配置数据统计与 gold 一致：
  - small：valid_raw=129/384，2 轮 3×3 后 380/384 有效（填充 251、残留 4 由行内回退补齐），
    valid_filled=384/384；
  - img D=32：valid_raw=155,267/307,200，2 轮 3×3 后 305,839（99.5570%），残留无效 1,361
    （0.4430%）由行内回退补齐，valid_filled=307,200；
  - img D=128：valid_raw=168,035/307,200，2 轮 3×3 后 305,823（99.5518%），残留无效 1,377
    （0.4482%）由行内回退补齐，valid_filled=307,200
    （见 `Verification_model/*_backend_stats.txt`、`backend_stats.md`）。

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
| 随机空泡 0.3 + 反压 0.3 seed=11 | 0/384，errors=0，周期 1973 |
| 随机空泡 0.7 + 反压 0.8 seed=12 | 0/384，errors=0，周期 2649 |
| 强反压 空泡 0.2 + out_ready 0.9 seed=13 | 0/384，errors=0，周期 4342（全链路阻塞后恢复） |
| abort 测试（帧中途 abort 后重启） | abort 在 cycle 97 置位，abort 后 busy/in_ready/out_valid/done=0，重启输出 0/384，无 done 残留，周期 2006 |
| start 后中途改 CSR 输入 | 0/384（配置在 start 采样并保持整帧），周期 1903 |
| 吞吐（默认，无空泡/反压） | start→last_out=1894 拍，first_out→last_out=1343 拍；稳态 3.5065 拍/像素，整体 4.9323 拍/像素（小图含启动/排空；输入 W*H 在 1252 拍接收完，3.2526 拍/像素） |

说明：新后端（`pre_buf` 4 行、pass1 `r1_buf` 3 行、pass2/回退、`fill_ring` 4 行）使稳态
吞吐由旧算法 3.7572 降到 3.5065 拍/像素；小图整体 4.9323 拍/像素比旧 4.4349 多约 0.50 拍/像素，
来自填充流水线的排空延迟（输出发射器在最后一个输入后需再排空约 20 行，小图占比明显）。

### 3.4 后端配置开关（小配置，期望由 Python 参考模型生成）
以下全部 **0/384 字失配**（各阶段 0 失配，MAE=RMS=max=0）：

| 用例 | conf | cfg | fmd | 说明 |
|---|---|---|---|---|
| nobackend | 8 | 0 (0000) | 0 | SUBPIXEL/FILL/MEDIAN 全关 |
| subpix_off | 8 | 2 (0010) | 0 | 仅填充，无亚像素 |
| fill_off | 8 | 1 (0001) | 0 | 仅亚像素，无填充 |
| linear | 8 | 11 (1011) | 0 | 2 轮 3×3 + 残留行内线性回退（FILL_MODE=1） |
| median | 8 | 7 (0111) | 0 | 3×3 中值 |
| threshold0 | 0 | 3 | 0 | 阈值 0（全部 valid_raw=1） |
| threshold20 | 20 | 3 | 0 | 高阈值（填充分支覆盖） |
| fmd2 | 8 | 3 | 2 | 3×3 两轮 + 行内回退最大距离 2（覆盖 valid_filled=0 分支） |
| linear_median | 8 | 15 (1111) | 0 | 残留行内线性 + 中值 |
| stress median / linear / fmd2（带空泡+反压） | 8 | 7/11/3 | 0/0/2 | 全部 0 失配，errors=0（周期 2033 / 2055 / 1962） |
| stress median heavy（空泡 0.2, bp 0.9） | 8 | 7 | 0 | 0/384，errors=0，周期 4439；覆盖中值 ring 槽反压安全 |
| stress linear heavy（空泡 0.2, bp 0.9） | 8 | 11 | 0 | 0/384，errors=0，周期 4340 |
| stress abort + median | 8 | 7 | 0 | abort 后重启输出 0/384，errors=0，周期 2040 |

各配置期望全部由更新后的 `ref_model.py`（新算法）生成；`cfg_nobackend`/`cfg_fill_off` 等
不受新填充影响的配置与旧语义一致。MATLAB `verify_vectors.m`（`backend_stats.md`）对同一组
开关变体（0000/0001/0010/1011/0011+fmd2/0111/1111 等）做了独立实现交叉检查，全部 0 失配。

### 3.5 参数化 D=64 / D=128（小图 32×12）
| 用例 | 结果 |
|---|---|
| D=64（MAX_MATCH_DEPTH_WIDTH=6）vs Python 参考 | 0/384 字失配，全阶段 0，周期 1903 |
| D=128（MAX_MATCH_DEPTH_WIDTH=7）vs Python 参考 | 0/384 字失配，全阶段 0，周期 1903 |

### 3.6 全图 640×480（D=32）
| 测试 | 结果 |
|---|---|
| 默认配置 vs MATLAB `img_exp_out.hex` | **0/307200 字失配**；disp_int/conf/valid_raw/valid_filled/rsv=0；disp_sub/disp_final 0 失配，MAE=RMS=max=0 LSB |
| 吞吐（默认，30 fps 优化后） | start→last_out=1,850,246 拍（6.0229 拍/像素），first_out→last_out=1,835,519 拍（稳态 5.9750 拍/像素），输入 W*H 在 1,833,602 拍接收完；结果周期 1,850,255 |
| 随机压力（空泡 0.2, bp 0.4 seed=31） | 0/307200，errors=0，start→last_out=1,850,999 拍（稳态 5.9765，整体 6.0254 拍/像素） |
| 强反压（空泡 0.3, bp 0.85 seed=32） | 0/307200，errors=0，start→last_out=2,062,641 拍（稳态 6.6646，整体 6.7143 拍/像素；无丢拍/重复/死锁，输出稳定检查通过） |

吞吐/延迟说明（30 fps 优化后）：行为级 `sgm_datapath` 的 `sgm_core` 为 6 拍/像素
平衡树流水线，行为级后端约 3 拍/像素，实图稳态 5.9750 拍/像素、整体（含启动/排空）
6.0229 拍/像素；`first_out→last_out`=1,835,519 拍。 `run_all.sh` 未放宽 `sim_datapath.cpp`
的 `max-cycles`：实测 `img_stress_heavy` 2,062,650 拍（上限 12,000,000），
`img_default` 1,850,255（上限 4,000,000），余量充足。 旧包装回归平台
`Bench/datapath/sim_new4.cpp` 的等待上限从 `4*PIX_NUM+200000` 调整为
`8*PIX_NUM+200000`，以适应 6 拍/像素 core 的全图运行时间；这只是测试平台超时参数，
不影响比对判据，`wrapper_img` 实测 0/307,200 失配、PASS。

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
    2×WIDTHTRUNC（新填充 pass1/pass2 的 32-bit 加权平均赋值给 16-bit `r1_val_out/r2_val_out`，
    结果 ≤ `(D-1)<<4`，不溢出）、9×UNUSEDSIGNAL（如 `core_out_last`、int 临时量高位、
    新 ring 邻点未用的字段位、`bwd_q_i[31:16]`、`med_avg[0]`）、
    1×SYMRSVDWORD（冻结端口名 `abort` 与 C++ 常用词重名；Verilator 生成的 C++ 成员名为 `__SYM__abort`，
    我们的 C++ 平台已适配；SV 内例化不受影响）。
  - `--top-module sgm_new_4`：无 Error；6×WIDTHEXPAND（计数器与 int 常量比较）、
    4×UNUSEDSIGNAL（`out_ssum/out_last` 及 int 临时量高位）、3×UNUSEDPARAM（旧参数
    `CONFIDENCE_THRE/CONFIDENCE_WIDTH/SGM_LR_WIDTH` 为兼容保留）。
  - 无 LATCH / BLKLOOPINIT / SYNCASYNCNET 告警（已修复调试过程中的问题）。

## 4. 已知问题 / 风险

1. **后端行缓冲为行为级寄存器阵列**（新填充：`pre_buf[4][W]×41b`、`r1_buf[3][W]×58b`、
   `r2_buf[W]×58b`、`left_buf[W]×28b`、`fill_ring[4][W]×58b`，中值复用 `fill_ring`），
   仿真与功能正确，但 FPGA 综合时不会自动推断为 BRAM（资源可能明显大于 SPEC 第 6 节估计）。
   如需控制 BRAM/时序，可把 `pre_buf/r1_buf/r2_buf/left_buf/fill_ring` 换成 `sdp_ram`；
   填充引擎每行约 3W 拍，相对 core 4 拍/像素仍有余量。
2. **组合关键路径较大**：core 的 32×24-bit popcount 汉明代价与 4×D 转移向量在单拍内组合完成；
   backend 的 3×3 两轮加权平均各用组合除法（`/ (2*den)`，`den≤12`）、残留线性回退用 32-bit
   组合除法、中值用 9 值组合排序。功能/吞吐达标，但未为 Fmax 优化，若综合频率不足可加流水级
   （每像素有 4 拍余量，填充引擎行迭代约 3W 拍）。
3. **`sgm_datapath.err_flags` 恒为 0**：数据通路内部无协议错误；溢出/欠帧/协议错误由 AXI/CSR
   层统计。若上层希望 datapath 上报内部错误，需另行约定。
4. **非默认配置的期望来自 Python 独立参考模型**（`Bench/datapath/ref_model.py`）。新算法下
   该模型已与 MATLAB 重新生成的 small/img(D=32)/img_d128(D=128) 全部 6 个 stage 及打包字逐行
   核对 0 失配（`logs/ref_golden_check.log`）；MATLAB `verify_vectors.m` 也对相同开关变体
   （0000/0001/0010/1011/0011+fmd2/0111/1111 等）做了独立实现交叉检查，均为 0 失配
   （`Verification_model/backend_stats.md`）。MATLAB 未为每个变体单独输出 hex，若需要可另行
   生成做二次交叉验证。
5. **Icarus 全图像回归耗时过长**：Icarus 12 跑 640×480 旧图回归未在可接受时间内完成，实际用
   Verilator 完成 0/307200 回归；Icarus 仅用于语法/小配置回归。`tb_sgm_new_4.v` 用
   Verilator `--binary --timing` 通过（Icarus 全帧耗时亦较长）。
6. **旧 `.v` 文件仍在**：`RTL/sgm_new_4.v`、`RTL/sdp_ram.v` 未删除，由 Lead 最终处理；注意
   文件列表不要同时包含同名 `.v` 和 `.sv` 版本。新 `sdp_ram.sv` 复位仅清 `rd_data` 不清阵列
   （依赖 core 行 0 不读、行 r 先写后读的保证；旧 `sdp_ram.v` 保持原样）。
7. Verilator 对 `sgm_datapath` 的 `abort` 端口名会生成 `__SYM__abort` C++ 成员；只影响直接
   把 `sgm_datapath` 作为 Verilator top 的 C++ 平台（本仓库 `sim_datapath.cpp` 已处理）。
8. **新填充带来固定排空延迟**：输出发射器在最后输入后需排空约 20 行（小图整体吞吐
   4.9323 拍/像素、实图 4.0229 拍/像素），稳态仍满足 4 拍/像素的目标（实图 3.9875）。
   这是为支持 2 轮全局 3×3（跨行）与 4 行 fill ring 的代价；若系统对帧延迟敏感，可评估
   减少 ring 深度/行延迟或让中值路径与直通路径共享更多流水，但需保持逐像素一致。
