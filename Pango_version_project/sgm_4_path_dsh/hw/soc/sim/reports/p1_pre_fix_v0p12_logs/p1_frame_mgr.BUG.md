# P1-04 soc_frame_mgr — 疑似 RTL 问题记录（BUG.md）

> 测试期间发现 2 处疑似 RTL 问题（未修改 RTL）。证据全部可在本目录 `run.log`
> 的 `test_frame_mgr.test_known_bug_rerelease` / `test_pair_window_display_candidate`
> 输出中复现（命令：`python3 p1_frame_mgr/run.py --seed 20261222`）。

## BUG-01（高优先级，功能性）：disp_acq 重复 acquire 同一 latest 槽时 refcnt 多 +1 → 旧槽永久泄漏

**位置**：`hw/soc/rtl/soc_frame_mgr.sv` lines 281-316（显示 acquire 分支），以及
相同写法的 L/R/pseudo 三路：

```systemverilog
if (dhold_vl) begin
    if (ref1[dhold_l] != 2'd0) ref1[dhold_l] <= ref1[dhold_l] - 2'd1;   // 释放旧 hold
    ...
end
...
if (latest1_valid) begin
    dhold_l <= latest1; dhold_vl <= 1'b1;
    ref1[latest1] <= ref1[latest1] + 2'd1;                              // 再 acquire 最新
end
```

当本次 acquire 的 `latest1 == dhold_l`（显示帧起始再次 acquire 同一个仍是 latest 的
READY 槽，例如显示 60 Hz 而相机 30 fps / 无新帧时）时，两条非阻塞赋值**都读旧 ref**
且后写覆盖前写：最终 `ref1[latest1] <= old + 1`，而不是“释放 1、再加 1”的净 0。
（pseudo 三缓冲的 `pref[dhold_p]` 与 `pref[p_latest]` 同样存在该问题。）

**复现（用当前 RTL 实跑，见 run.log 中 `KNOWN_RTL_BUG BUG-01` 行）**

场景 `test_known_bug_rerelease`（`test_frame_mgr.py`）：
1. reset；`compute_enabled=1, compute_busy=1, threshold=20`。
2. L slot0 seq0 t=100 good；R slot0 seq1 t=102 good → 配对成 candidate；释放 busy 后
   `start_pair` 启动；`pair_done` → pst0 READY、原始槽引用释放；`disp_acq` 一次 →
   `hold_slot_l=0, hold_valid_l=1`。此时 **`ref1[0] = 1`**（正确）。
3. 再无新帧，第 2 次 `disp_acq`（pulse）→ 下一次时钟沿执行 acquire：

| 项目 | 期望（SOC_SPEC §7.3：acquire/release 增减引用，同一帧重复 acquire 净变化 0） | 实际 RTL |
|---|---|---|
| `ref1[0]`（cycle=11，第二次 acquire 后） | **1** | **2** |
| 同周期模型（照抄 RTL NBA 语义） | — | 2（DUT/model 等效，误差 0） |

4. 下游可观察后果（cycle=16，同一用例）：再提交 L slot1 seq2 t=200（slot0  REF=2 → OLD），
   再 `disp_acq` 一次：旧 hold slot0 只减到 `ref1[0]=1`，因释放条件用旧 ref (`<=1`) 判断
   不成立，槽停留在 `OLD ref=1`，永远不会回 FREE：

```
KNOWN_RTL_BUG BUG-01 cycle=11 scenario=disp_acq_twice_same_latest:
    spec_expected ref1[0]=1, rtl_actual ref1[0]=2 (model=2)
KNOWN_RTL_BUG BUG-01 cycle=16 downstream: after display released old slot0 and
    acquired slot1, st1[0]=OLD ref1[0]=1 alloc_ok(slot0)=0
    (spec_expected ref=0 st=FREE alloc_ok=1)
CHECK bug01_downstream_alloc_blocked PASS spec_expected alloc_ok=1, rtl_actual alloc_ok=0 ref1[0]=1
```

**影响**：`soc_top.sv` 中 `disp_acq_w` 由 `disp_frame_tog` 每显示帧产生一次
（soc_top.sv lines 1032-1038，60 Hz），而相机帧率更低/不保证每显示帧都有新帧，因此
同一 latest 槽被重复 acquire 是常态：每重复一次 refcnt 就 +1（1→2→3→0→1 循环，2-bit 回绕）。
旧 latest 变为 OLD 后因 `ref>0` 无法被 `alloc_ok` 选中，逐帧泄漏 4 个槽后 DMA 报
`ev_raw_starve` 丢帧；pseudo 缓冲同理（`pref` 泄漏导致 `pst` 槽不可回收）。

**建议修复方向（未实施，不改 RTL）**：在 acquire 分支里若
`dhold_vl && dhold_l == latest1` 则不做 dec/inc（ref 保持）；L/R/pseudo 三路同样处理；
或先算净引用变化再单次赋值。

## BUG-02（低优先级，文档/实现不一致）：threshold_ms==0 时丢弃的是“较旧”而非注释所说的“较新”pending

**位置**：`soc_frame_mgr.sv` 文件头注释 lines 19-20 与 `SIM_PLAN.md` §5 P1-04 描述为
“threshold==0: … the newer pending is dropped and counted as rej_window”，但
lines 329-346 的实现为：

```systemverilog
if (threshold_ms == 16'd0) begin
    // no pairing accepted: drop the newer pending
    ev_rej_window <= 1'b1; last_dt_ms <= dt_ms;
    if (ts_l <= ts_r) begin ... pend1_valid <= 1'b0; end   // 丢 L（时间戳较小=较旧）
    else              begin ... pend2_valid <= 1'b0; end   // 丢 R
end
```

与普通越窗分支（lines 378-395）完全一致：丢掉 ts 较小（较旧/相等时 L）的那个 pending，
保留较新的 pending（`ev_rej_window=1, last_dt_ms=dt`）。

**实测**（`test_pair_window_display_candidate`）：threshold=0，L pending ts=0x200(512)，
R 新帧 ts=0x300(768)，dt=256 → `ev_rej_window=1, ev_paired=0, last_dt_ms=256,
pend_valid=[0,1]`（保留较新的 R）。日志行：
`CHECK thresh0_rejects_newer PASS last_dt=256 (RTL code drops the older pending, see BUG.md BUG-02 comment/code mismatch)`。

“THRESH=0 永不配对”这一 Acceptance 点本身满足（两种丢法都不配对）；仅“丢哪个 pending”
与注释相反。建议：统一注释/规格，或若确要丢较新者则把条件取反。测试按 RTL 实际行为
断言，参考模型也与 RTL 一致；若 RTL 修正，需同步更新 `model.py` 的 `th==0` 分支与
`thresh0_rejects_newer` 的期望。

## 说明

- 参考模型 `model.py` 逐条转写 RTL 的时序语义（含上述 NBA 后写覆盖），所以
  `Bench.compare` 的 cycle-accurate 对比与随机回归全部通过（差异为 0）；BUG 通过
  `test_known_bug_rerelease` 的“规格期望 vs RTL 实际”特征化检查单独暴露。
- 其他覆盖（4 槽状态机/refcnt/seq/ts、dt 窗口、候选替换/drop_busy/drop_superseded、
  rej_window、raw_starve、acquire→hold、ABORT、pair_pseudo_slot 寄存器、pseudo
  三缓冲）均按规范通过，未见其他异常。
