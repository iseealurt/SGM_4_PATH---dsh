# P1-04 soc_frame_mgr — RTL 问题记录（BUG.md）【已修复】

> 状态（2026-12-22，A0 裁决授权 A3 修 RTL）：
> - **BUG-01（高，功能性）：FIXED** —— RTL v0.13 修复 `hw/soc/rtl/soc_frame_mgr.sv`（仅此文件），
>   `model.py`、`test_frame_mgr.py`、README 同步更新，回归 PASS。
> - **BUG-02（低，注释/实现不一致）：FIXED（文档/注释对齐，行为不变）** —— `threshold_ms==0`
>   分支注释与文件头注释改为 “drops the older pending”（与实现及普通越窗一致）。

写作用域：`hw/soc/rtl/soc_frame_mgr.sv`、`hw/soc/sim/cocotb/p1_frame_mgr/`（A0 授权 task-8）。

---

## BUG-01（FIXED，RTL v0.13）：disp_acq 重复 acquire 同一 latest 槽时 refcnt 多 +1 → 旧槽永久泄漏

### 根因（修复前代码，历史）

位置：`soc_frame_mgr.sv` 显示 acquire 分支（旧 lines 281-316），L/R/pseudo 三路相同：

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
READY 槽，例如显示 60 Hz 而相机 30 fps / 无新帧时），两条非阻塞赋值**都读旧 ref**
且后写覆盖前写：最终 `ref1[latest1] <= old + 1`，而不是“释放 1、再加 1”的净 0。
（pseudo 三缓冲的 `pref[dhold_p]` 与 `pref[p_latest]` 同样存在该问题。）

### 修复前实测现象（历史证据，修复前 run.log 摘录）

场景（旧 `test_known_bug_rerelease`）：reset → L slot0 seq0 t=100 good、R slot0 seq1 t=102 good →
配对 candidate → 释放 busy 启动 → `pair_done` → 第 1 次 `disp_acq`（持有 L0/R0/p0，refs=1）→
**无新帧**第 2 次 `disp_acq`：

```
KNOWN_RTL_BUG BUG-01 cycle=11 scenario=disp_acq_twice_same_latest:
    spec_expected ref1[0]=1, rtl_actual ref1[0]=2 (model=2)
KNOWN_RTL_BUG BUG-01 cycle=16 downstream: after display released old slot0 and
    acquired slot1, st1[0]=OLD ref1[0]=1 alloc_ok(slot0)=0
    (spec_expected ref=0 st=FREE alloc_ok=1)
```

- 第 2 次 acquire 后 `ref1[0]=2`（规格期望 1），继续重复会 2→3→0→1 循环（2-bit 回绕）。
- 下游可观察后果：再提交 L slot1 新帧并 acquire 后，旧槽停在 `OLD ref=1` 永不释放，
  `alloc_ok(slot0)=0`（规格期望 `FREE` 且 `alloc_ok=1`）；`soc_top.sv` 中 `disp_acq_w`
  由 `disp_frame_tog` 每显示帧产生（60Hz），相机 30fps ⇒ 重复 acquire 是常态，
  会逐帧泄漏 4 槽后 `ev_raw_starve`，pseudo 三缓冲同理。

### 修复（RTL v0.13）

仅改 `hw/soc/rtl/soc_frame_mgr.sv` 的 acquire 分支，L/R/pseudo 三路同构处理：

1. 同槽保持时不释放：`if (dhold_vl && !(latest1_valid && (latest1 == dhold_l))) begin ... release ... end`
   （`dhold_vr`/`latest2`、`dhold_vp`/`p_latest` 同理）；
2. 同槽保持时不再 +1：
   ```systemverilog
   if (latest1_valid) begin
       dhold_l <= latest1; dhold_vl <= 1'b1;
       if (!(dhold_vl && (dhold_l == latest1)))
           ref1[latest1] <= ref1[latest1] + 2'd1;
   end else dhold_vl <= 1'b0;
   ```
   （`ref2[latest2]`、`pref[p_latest]` 同理）；`dhold_l <= latest1` 仍每拍写入（保持同值）。
3. 不同槽 / 无旧 hold / 无 latest 的路径行为与原设计一致（释放旧 hold → acquire 新 latest +1）。
4. 同步把 `threshold_ms==0` 分支及文件头注释改为 “drops the older pending … same rule as out-of-window”
   （BUG-02，仅注释；不改行为）。新增 2 行 BUG-01 修复注释。

净效果：`dhold == latest` 时 refcnt 净变化 = 0（保持），不同槽时 = `-1（旧槽）+1（新槽）`；
修复后参考不变量 **refcnt == 逻辑持有者数** 恒成立（见测试 `ref_invariant_errors`）。

### 同步更新

- `model.py`：acquire 分支不再转写旧 NBA 覆盖 bug；`latest == 当前 hold` 时保持 ref 不变（`acq_same_l/r/p`
  覆盖率计数保留），不同槽时先释放旧 hold 再 acquire 新槽 +1；`rel_p()` 辅助释放 pseudo。模块 docstring 更新为 v0.13 语义。
- `test_frame_mgr.py`：
  * 旧 `test_known_bug_rerelease`（特征化断言 buggy 行为）**删除**，改为规格期望断言用例
    **`test_rerelease_refcnt_fixed`**：首次 acquire 后 L/R/pseudo 的 ref 均为 1；无新帧连续再 acquire ×10
    仍为 1；提交 L 新帧（旧槽 OLD ref=1）→ acquire 后旧槽 `FREE ref=0`、`hold_slot_l=1`、`ref1[1]=2`
    （pending+hold），`alloc_ok(slot0)=1`；提交 R 新帧 → 配对成 candidate → acquire 后旧 R 槽 `FREE ref=0`、
    L 槽保持（ref 不变）、`ref2[1]=2`、`alloc_ok(slot0)=1`；candidate 处理完 `pair_done` → pseudo slot1
    READY/latest、旧 p0→OLD → acquire 后 `pst[0]=FREE`、`pref[1]=1`、hold_slot_p=1；再连续 acquire ×10
    L/R/pseudo refs 仍全为 1；全程 `refcnt==holders` 不变量成立。
  * 新增 **`test_rerelease_acquire_stress`**：18 轮交替模式（无新帧 / 仅 L / 仅 R / 双相机 / 双相机先配对
    再 acquire / 连续 3 次 acquire），`compute_busy=1`，每轮 acquire 后检查 `ref_invariant_errors(m)`、
    hold 槽 == latest、DUT↔模型逐周期一致；结束再走 candidate 启动 + pair_done + 3 次 acquire，
    检查无泄漏 OLD/FREE 槽 ref>0，且 `acq_same_l/r/p` 覆盖率计数均 ≥10（实测 21/21/29）。
  * 新增 `ref_invariant_errors()`：raw `ref == hold + pending + candidate + proc`（逐相机逐槽）、
    pseudo `pref == hold_p + proc_active`。
  * `thresh0_rejects_newer` 更名 `thresh0_drops_older_keeps_newer`（按 BUG-02 对齐后的注释描述实际行为）。
- `README.md`：状态、用例/CHECK 列表、回归结果更新。

### 回归证据（修复后实跑）

环境：WSL Ubuntu，cocotb 2.1.0 + Icarus Verilog 12.0；命令在 `hw/soc/sim/cocotb/` 下执行。

| 命令 | exit | 结果 |
|---|---|---|
| `python3 p1_frame_mgr/run.py --seed 20261222` | 0 | `TEST_RESULT P1-04 PASS seed=20261222 cycles=51180 wall_s=3.65 test=p1_frame_mgr`（tests=7 failures=0，CHECK PASS 全过，FAIL=0；见 `run.log`） |
| `python3 p1_frame_mgr/run.py --seed 1` | 0 | `TEST_RESULT P1-04 PASS seed=1 cycles=51180 wall_s=4.07 test=p1_frame_mgr`（tests=7 failures=0） |
| 旧 TB：`iverilog -g2012 -o tb_frame_mgr.vvp tb_frame_mgr.sv soc_frame_mgr.sv && vvp tb_frame_mgr.vvp`（在 `~/sgm_sim/p1_frame_mgr_legacy/`，源为修复后的工作区 RTL + 原 `hw/soc/sim/cam_tb/tb_frame_mgr.sv`） | iverilog 0 / vvp 0 | `TB_FRAME_MGR_PASS (paired=4 rej=1 dropbusy=1 sup=1 starve=1 start=2)`（`~/sgm_sim/p1_frame_mgr_legacy/legacy_run.log`） |

修复后 `run.log` 关键 CHECK（均 PASS）：`first_acquire_refs_are_1`、`ten_reacquires_same_latest_refs_stay_1`、
`new_L_frame_old_slot_old_ref1`、`new_L_frame_old_slot_released_to_free`、`unchanged_R_and_pseudo_keep_refs`、
`freed_old_slot0_alloc_ok`、`new_R_frame_old_slot_released_keep_L`、`freed_old_R_slot0_alloc_ok`、
`pair_done_pseudo1_latest`、`pseudo_old_hold_p0_released_to_free`、`ten_more_reacquires_L_R_pseudo_refs_stay_1`、
`stress_initial_hold_all_three`、`stress_18_rounds_ref_invariant_and_holds`、`stress_end_acquires_ref_invariant`、
`stress_no_leaked_refs`。随机 6000 周期回归 DUT↔模型（全输出+内部状态）0 差异。

---

## BUG-02（FIXED，仅注释）：threshold_ms==0 丢弃的是较旧 pending，而旧注释写“较新”

**修复前**：文件头注释 lines 19-20 写 “threshold==0: … the newer pending is dropped and counted as
rej_window”，分支内注释 lines 330 写 “no pairing accepted: drop the newer pending”；但实现
（旧 lines 329-346）为 `if (ts_l <= ts_r) 丢 pend1(L) else 丢 pend2(R)`，即**丢时间戳较小（较旧/相等时 L）**的
pending、保留较新的 pending（与普通越窗分支完全一致）。旧 `SIM_PLAN.md` 措辞同文件头。

**修复前实测**：threshold=0，L pending ts=0x200(512)，R 新帧 ts=0x300(768)，dt=256 →
`ev_rej_window=1, ev_paired=0, last_dt_ms=256, pend_valid=[0,1]`（保留较新的 R）。
“THRESH=0 永不配对”这一 Acceptance 本身满足；仅“丢哪个 pending”与注释相反。

**修复（v0.13）**：A0 裁决按注释修正处理 → 只改注释/文档，不改行为：
- 文件头：`threshold==0: no pairing, the older pending is dropped and counted as rej_window (window-reject; same rule as out-of-window).`
- 分支注释：`// no pairing accepted: drop the older pending (same rule as out-of-window)`
- 测试 CHECK 更名 `thresh0_drops_older_keeps_newer`（断言与实现/注释一致：丢 L 留 R、`last_dt_ms=256`）。

**回归**：见上表（同一 run 中 PASS）。参考模型该分支行为未变（原本即与 RTL 实现一致）。

---

## 备注

- 修复前参考模型逐条转写 RTL 时序语义（含 BUG-01 的 NBA 后写覆盖），因此 DUT↔模型逐周期对比当时全 PASS，
  BUG 由旧 `test_known_bug_rerelease` 的“规格期望 vs RTL 实际”特征化检查暴露（上述历史证据为修复前 run.log 摘录）。
- 修复后参考模型改为规格语义（同槽保持 ref 不变），DUT↔模型逐周期对比 + 不变量断言 + 定向/随机回归全 PASS；
  旧 iverilog TB 亦 PASS。无其他未决 RTL 问题。
