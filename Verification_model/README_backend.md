# MATLAB 黄金模型后端（M1）说明

依据 `docs/SPEC_backend_axi_sv.md`（v0.3）第 2 节与 `docs/INTERFACES.md` 第 4 节实现。
所有算术均为整数（`int64`/`uint64`），不经过任何浮点量化路径；唯一使用浮点的
`sgm_4path_ref.m` 是原有已与 RTL 位精确对齐的整数 SGM 前级（数值均远小于 2^53，精确表示）。

## 一键复现

在 MATLAB R2023a 中：

```matlab
cd('Verification_model');
run_golden_all          % = small_flow; sgm_img_flow(640,480,32); verify_vectors
```

也可单独运行：

```matlab
small_flow              % 32x12, D=32 小配置灰度对 + 全部输出
sgm_img_flow(640,480,32)% 640x480 实图（同时保留旧 img_l/r_census、img_exp_disp 输出）
verify_vectors          % 独立自检，生成 backend_stats.md；任何失配都会 error
```

### D=128 全幅实图黄金（release 回归）

```matlab
run_golden_d128         % = sgm_img_flow(640,480,128,'img_d128')
```

`sgm_img_flow` 新增可选第 4 个参数作为输出文件名前缀（默认 `img`，旧调用行为不变）。
D=128 使用独立前缀 `img_d128`，生成 `img_d128_pix.hex`、`img_d128_exp_out.hex`、
`img_d128_exp_*.hex`、`img_d128_backend_stats.txt`、`img_d128_reference.mat` 以及
`test_img/disparity/img_d128_matlab_disparity_*.png`，不会覆盖 D=32 的 `img_*` 向量。
运行日志：`d128_golden_run.log`；哈希清单：`golden_hex_sha256_d128.txt`。
统计（默认配置）：`disp_int` 范围 0..127、均值 24.3587；低置信度 139,165（45.3011%）；
`valid_raw` 168,035（54.6989%）；`valid_filled` 307,200（100%）；`disp_sub` 均值
24.3790 px；`disp_final` 均值 24.3710 px；2 轮 3×3 后残留无效 1,377 像素（0.4482%），
由行内回退补齐（填充像素均值 25.5128 px）。详见
[`docs/RELEASE_REPORT_D128.md`](../docs/RELEASE_REPORT_D128.md)。

本次实际运行日志：`golden_all_run.log`（约 70 s，退出码 0）；统计与自检报告：`backend_stats.md`。

## 文件与职责

| 文件 | 说明 |
|---|---|
| `census_5x5_ref.m` | 5x5 census（严格 `>`，p11→bit23 ... p55→bit0，中心排除，外两行两列置 0），从 `sgm_img_flow.m` 原样抽取为公共函数 |
| `sgm_matching_cost_ref.m` | 24-bit 汉明代价 + 左掩码 `col < d` 置 `INVALID=48`，原逻辑不变 |
| `sgm_4path_ref.m` | 4 路径 SGM + WTA（P1=3, P2=24, 最小 d 优先），原逻辑不变；返回 `dispMat, Ssum` |
| `sgm_backend_ref.m` | 整数后端：winner margin 置信度、抛物线 Q12.4 亚像素、2 轮全局同步 3×3 距离加权空洞填充 + 行内残留回退、可选 3x3 中值；含 `SUBPIXEL_EN/HOLE_FILL_EN/MEDIAN_EN/FILL_MODE/FILL_MAX_DIST` 开关及可选 `fill_passes`（默认 2）；返回诊断字段 `valid_after_passes` |
| `sgm_pack_ref.m` | 按 SPEC 2.7 打包 64-bit 输出字 |
| `write_hex_file.m` | 十六进制文件写出；64-bit 值按高/低 32-bit 两半输出（避免 uint64→double 精度丢失） |
| `backend_stats_text.m` | 阶段统计文本（范围/均值、有效/填充计数、置信度、低置信度比例、视差直方图） |
| `small_flow.m` | 小配置（32x12, D=32）确定性合成灰度对 + 全流程参考 + hex/统计/mat |
| `sgm_img_flow.m` | 实图流程（保留全部旧输出语义），新增后端与 `img_pix/img_exp_*` 等输出 |
| `verify_vectors.m` | 独立实现自检（见下），写 `backend_stats.md` |
| `run_golden_all.m` | 一键入口 |

`sgm_img_flow.m` 只是把原来的本地函数替换为上述公共函数（逐行相同），
并在末尾追加后端步骤；已在 48x24 小尺寸下对比重构前后
`img_l_census.hex` / `img_r_census.hex` / `img_exp_disp.hex`，SHA256 完全一致。
`sgm_4path_prototype.m` 未改动（保持 `test_exp_disp.hex` 等旧语义）。

## 默认配置（SPEC 2.8）

`CONF_THRESH=8`，`BACKEND_CFG=4'b0011`（SUBPIXEL_EN=1, HOLE_FILL_EN=1, MEDIAN_EN=0,
FILL_MODE=0 nearest residual），`FILL_MAX_DIST=0`（整行搜索），`SUB_FRAC_BITS=4`，
FILL_PASSES=2（固定 2 轮 3×3 加权），
`D=32, P1=3, P2=24, INVALID=48`。

64-bit 字：`{disp_final[15:0], 6'b0, valid_filled, valid_raw, confidence[7:0], disp_sub[15:0], disp_int[15:0]}`。

## 空洞填充算法（SPEC v0.3 2.5）

`HOLE_FILL_EN=0` 时跳过全部填充：`valid_filled=valid_raw`，`disp_final=valid_raw?disp_sub:0`。
`HOLE_FILL_EN=1` 时：

1. 初始化 `cur_val=disp_sub`、`cur_valid=valid_raw`。
2. 执行 `FILL_PASSES=2` 轮全局同步 3×3 距离加权插值：每轮中所有无效像素只使用上一轮
   的 `cur_val/cur_valid`（不使用本轮刚填入的值）。有效像素保持不变；无效像素取 8 邻域
   中 `cur_valid=1` 的邻点，权重正交（上下左右）=2、对角=1（卷积核
   `[1 2 1; 2 0 2; 1 2 1]`，中心不参与，越界忽略），`num=Σw*val`、`den=Σw`；
   `den>0` 时 `next_val=floor((2*num+den)/(2*den))`（int64 精确整数，半值向上）、
   `next_valid=1`；`den=0` 时 `next_val=0`、`next_valid=0`。
3. 两轮后对仍无效的残留像素按行内双向最近有效邻点回退（以两轮后的 `cur_valid/cur_val`
   为有效定义）：`FILL_MAX_DIST>0` 时超过该距离的候选取不存在；两侧都无 ->
   `valid_filled=0, disp_final=0`；只有一侧取该侧；两侧都存在时 `FILL_MODE=0` 取最近
   （`d_L==d_R` 取左），`FILL_MODE=1` 取
   `floor((vL*dR + vR*dL + (dL+dR)/2)/(dL+dR))`。其余 `cur_valid` 像素
   `disp_final=cur_val, valid_filled=1`。
4. 可选 3×3 中值（`MEDIAN_EN=1`）在填充之后执行，行为不变。

`FILL_MODE` 仅影响步骤 3 的残留回退；前两轮固定为 3×3 加权插值。

## 生成的文件（均位于 `Verification_model/`）

小配置（384 行）与实图（307,200 行），每文件行数 = `W*H`，行尾 LF，无 `0x` 前缀，大写十六进制：

- `small_pix.hex` / `img_pix.hex`：16-bit，`[7:0]=left gray, [15:8]=right gray`
- `*_exp_out.hex`：64-bit（16 hex digits）打包输出字
- `*_exp_disp_int.hex`(4) / `*_exp_conf.hex`(2) / `*_exp_disp_sub.hex`(4) /
  `*_exp_disp_final.hex`(4) / `*_exp_valid_raw.hex`(1) / `*_exp_valid_filled.hex`(1)
- 旧输出保持不变：`img_exp_disp.hex`（16-bit 整数视差）、`img_l_census.hex`、
  `img_r_census.hex`、`img_reference.mat`（新增保存 `res`/`words`）
- 统计：`small_backend_stats.txt`、`img_backend_stats.txt`、`backend_stats.md`（汇总 + 自检）
- 中间量：`small_reference.mat`（含 `L,R,Lc,Rc,C,Ssum,dispMat,res,words,gtRow`）

## 小配置灰度对

`small_flow.m` 固定 `rng(20261214,'twister')`：生成 `H x (W+D-1)` 随机纹理 `scene`，
`left(c)=scene(c)`，`right(c)=scene(c+gt(r))`，其中逐行真实视差
`gtRow=[4 6 8 10 12 14 16 18 20 22 24 26]`（见 `small_gt_row.txt`）。
外两行/两列 census 为 0，因此自然产生低置信度与待填充像素：

- `disp_int` 范围 0..16，均值 2.9661（非零 220/384）
- confidence 均值 12.7682，低置信度（<8）255/384 = 66.41%
- `valid_raw` 129（33.59%），被填充像素 255（66.41%），`valid_filled` 384（100%）
- 2 轮 3×3 后残留无效 4 像素（1.04%），由行内回退补齐；`disp_sub` 均值 2.9570 px，
  `disp_final` 均值 3.9761 px，填充像素 `disp_final` 均值 4.3385 px

实图统计（默认配置）：

- `disp_int` 范围 0..31，均值 18.4785
- confidence 均值 11.0572，低置信度 151,933/307,200 = 49.46%
- `valid_raw` 155,267（50.54%），被填充 151,933（49.46%），`valid_filled` 307,200（100%）
- 2 轮 3×3 填充 150,572 像素（49.01%），残留无效 1,361 像素（0.4430%），由行内回退补齐；
  填充像素 `disp_final` 均值 19.2656 px
- `disp_sub` 均值 18.5039 px，`disp_final` 均值 18.6962 px（Q12.4 范围 0..496）

## 自检（`verify_vectors.m`，全部应为 0）

- 文件格式：逐文件检查行数 = `W*H`、hex 位宽、LF 行尾、无 CR；
- 打包字：独立解包 6 个字段与阶段文件比对，保留位 `[47:42]` 为 0，独立重打包与 `*_exp_out.hex` 逐字比对；
- 小配置：从 `small_pix.hex` 出发，用完全独立的标量实现
  （逐像素 census → 代价 → 4 路径 SGM → WTA → 后端）重算四阶段，与全部阶段文件比对，
  并与 `small_reference.mat` 的 `Lc/Rc/C/Ssum/dispMat` 比对；
- 实图：独立后端实现（排序法求最小/次小值、标量抛物线、逐像素标量 2 轮 3×3 加权、
  `cummax/cummin` 残留行回退）从 `img_reference.mat` 的 `Ssum` 重算四阶段，与全部阶段文件比对；
  `img_exp_disp_int.hex` 与旧 `img_exp_disp.hex`、`dispMat` 比对；
  `img_pix.hex` 与源 PNG 逐字节比对；census 边界与 1000 点标量抽查；
- 后端开关组合（在小配置上跑 `sgm_backend_ref` 对照独立模型）：
  `0000` 无后端、`0001` 仅亚像素、`0010` 仅填充（最近邻残留回退）、
  `1011` 线性残留回退、`0011 + FILL_MAX_DIST=2`、`0111` 中值、
  `1111` 线性残留+中值、`1011 + FILL_MAX_DIST=2`、
  `0011 + FILL_MAX_DIST=1`（产生 1 个 `valid_filled=0` 像素，覆盖未填充分支），全部 0 失配。

本次运行结果：`PASS - all checks 0 mismatches`（详见 `backend_stats.md`）。

## 说明 / 风险点

1. 默认配置下两份数据的 `valid_filled` 均为 100%，即 `valid_filled=0` 分支未被默认向量覆盖：
   由于 census 外两列为 0 且左掩码，第 0 列像素恒为有效（最小视差 0、次优代价远大于阈值），
   每行至少有一个有效像素，整行回退后全部有效。改用 2 轮 3×3 后，小配置在
   `FILL_MAX_DIST=2` 下已无 `valid_filled=0` 像素；`FILL_MAX_DIST=1` 产生 1 个
   `valid_filled=0` 像素（`BACKEND_CFG=0011`），该分支已由模型自检覆盖；
   若 RTL 测试需要默认配置以外的覆盖向量，可用 `FILL_MAX_DIST=1/2` 重新生成（当前只提供默认配置 hex）。
2. 线性残留回退、3x3 中值与 `FILL_MAX_DIST` 只在 `verify_vectors.m` 的小配置变体自检中验证，
   未生成默认配置以外的 hex 文件。中值偶数个取中间两个的平均、四舍五入（半值向上），
   候选数为 0 时输出 `valid_filled=0, disp_final=0`。
3. 运行 `sgm_img_flow` 会按原流程重写 `test_img/disparity/matlab_disparity_*.png`
   （D=128 为 `img_d128_matlab_disparity_*.png`）；像素内容完全一致，但 PNG 元数据使文件字节
   变化，本次已把这些被跟踪文件恢复到 HEAD。后续重跑后若 `git status` 出现这些文件，
   检查像素一致后恢复即可。
4. `write_hex_file` 对 64-bit 值不能用 `fprintf('%016X',uint64)`/`dec2hex(uint64)`：
   MATLAB 会转成 double 并丢低位（本机实测得到 `FEDCBA9876543000`）。因此改为高/低 32-bit 分别输出，
   写入后再由 `verify_vectors` 独立读回校验。
5. 实图整数阶段（census/cost/SGM/WTA）没有在自检中重复实现一份完整标量 SGM（耗时原因），
   而是复用已与 RTL 位精确对齐的旧参考并交叉比对 `img_exp_disp.hex`/`img_reference.mat`；
   新增后端四阶段均由独立实现重算校验。小配置则包含从原始灰度开始的独立全链路校验。
6. `img_reference.mat` 为 `-v7.3`（约 24 MB），`small_reference.mat` 为 `-v7`。
7. 验证脚本按 `D>=2` 编写（SPEC 当前默认 D=32）；`sgm_backend_ref` 对 D=1 按规范将 confidence 置 0。
