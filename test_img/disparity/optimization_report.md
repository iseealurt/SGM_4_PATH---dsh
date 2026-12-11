# SGM 4-Path RTL 优化报告

## 1. 优化目标与结论

| 优化项 | 实现 | 数据一致性 |
|---|---|---|
| Lr1/Lr2/Lr3 三个方向共享一块双端口 RAM | 同一块 `sdp_ram` 按 `{path_id, bank, col}` 地址空间分时访问，RAM 实例由 3 个减为 1 个 | 输出逐字节一致 |
| WTA 比较树两两比较 | D 级串行优先链改为 log2(D) 级两两比较树 | 输出逐字节一致 |
| 其他长组合逻辑关键路径 | `lr0_prev_min`、`lr0_curr_min`、`path_prev_min` 改为 log2(D) 级最小值树；`R_min` 改为两级两两比较 | 输出逐字节一致 |
| DUT 输出保持不变 | 640×480 实图回归 + 32×12 算法回归 + D=128 小图回归 | 与原实现 `img_got_disp.hex` SHA-256 完全一致 |

优化后的 RTL 已固化到 `RTL/sgm_new_4.v`。

## 2. 优化内容

### 2.1 三个方向分时共享一块双端口 RAM

原实现为 Lr1/Lr2/Lr3 各例化一块 `sdp_ram`（每块深度 `2*IMG_WIDTH`）。
优化后：

- 新增地址空间划分：
  `SHARED_RAM_DEPTH = 3 * 2 * IMG_WIDTH`，
  地址 = `path_id * (2*IMG_WIDTH) + bank * IMG_WIDTH + col`。
- 三个方向的 `stage4` 读使能 / `stage6` 写使能本身在时间上天然错开，
  通过 MUX 选择当前方向对应的读写地址，共用同一块 `sdp_ram` 的读口和写口。
- `sdp_ram` 实例数：**3 → 1**；总存储深度不变（3 个方向各 2 行缓冲等价于
  单 RAM 中 3 个地址段）。

### 2.2 WTA 两两比较树

原实现：

```verilog
for (i = 0; i < MAX_MATCH_DEPTH; i = i + 1)
    if (Lr_sum[i] < wta_min_cost) { ... }   // D 级串行优先级链
```

优化后为 `WTA_TREE_LEVELS = MAX_MATCH_DEPTH_WIDTH` 级二叉树：

- 叶子节点：`(cost[i], disp[i])`
- 每级：`left.cost <= right.cost` 时选左节点（平局取较小视差），否则选右节点
- D=32 时关键路径由 32 级比较+mux 链降为 **5 级**。

### 2.3 其他长组合路径多级切分

排查结果与处理：

| 路径 | 原实现 | 优化 |
|---|---|---|
| `path_prev_min`（Lr1/Lr2/Lr3 的 prev 向量最小值） | D 级串行 `if (<)` 链 | log2(D) 级两两比较树 |
| `lr0_prev_min_comb`（Lr0 寄存器向量最小值） | D 级串行链 | log2(D) 级两两比较树 |
| `lr0_curr_min_comb`（当前 Lr 向量最小值） | D 级串行链 | log2(D) 级两两比较树 |
| `R_min_comb`（R 四选一最小值） | 4 级串行 `if (<)` | 2 级两两比较 |
| WTA 最小值 | D 级串行链 | log2(D) 级比较树 |

所有比较树均使用 `<=` 且左节点为较小 index，与原串行 `<` 链的首个最小值
语义一致（bit-exact）。Census popcount 已为两级流水，`xor_window`、
`hamming_dist` 等计算保持原有寄存器切分不变。

## 3. 验证结果

### 3.1 算法回归（MATLAB 随机激励，32×12, D=32）

```text
pixels captured        : 384 / 384
mismatching pixels     : 0 / 384
RESULT: PASS (error <= 5%)
```

### 3.2 控制/状态机全帧回归（tb_sgm_new_4, 640×480）

```text
census_rd_en pulses    : 307200 / 307200
FSM IDLE->FRAME_START->FRAME_BUSY->FRAME_END->IDLE : pass
second frame re-trigger: pass
PASS: 12, FAIL: 0
RESULT: ALL TESTS PASSED!
```

### 3.3 640×480 实图逐像素回归（tb_sgm_new_4_img）

```text
pixels captured        : 307200
mismatching pixels     : 1 / 307200   (仅帧末像素 r=479 c=639)
RESULT: PASS (error <= 1%)
```

该唯一帧末像素差异在原实现与优化实现中**完全相同**
（`got=27 exp=0`，见上一轮仿真报告的帧尾 WTA 时序分析）。

### 3.4 D=128 小图回归

```text
W=64 H=12 D=128
mismatching pixels     : 1 / 768      (仅帧末像素，与原实现一致)
RESULT: PASS (error <= 1%)
```

### 3.5 输出逐字节一致证明

优化前与优化后的 DUT 输出分别保存为：

- `Verification_model/img_got_disp_orig.hex`（优化前）
- `Verification_model/img_got_disp_opt.hex`（优化后）

SHA-256：

```text
06F0AC7AA0B3F98D72765D4F4CDDC31CE7010EB83CED43E22B1A50BD89485019
```

两文件哈希完全相同，证明优化后 DUT 处理输出与优化前逐字节一致。

## 4. 验证日志与产物

- `test_img/disparity/modelsim_transcript_opt.txt`：优化后 640×480 实图仿真日志
- `test_img/disparity/simulation_report.md`：实图仿真对比报告（指标与图像产物不变）
- `RTL/sgm_new_4.v`：优化后 DUT RTL
- `Simulation/compile_img.do`：优化后实图仿真一键脚本
