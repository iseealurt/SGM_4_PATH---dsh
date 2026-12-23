# P1-04 `soc_frame_mgr` cocotb 验证（A3）

cocotb 2.1.0 + Icarus Verilog 12.0（仅 cocotb + iverilog；无 Verilator/SV TB）。

> **状态：PASS（RTL v0.13，含 BUG-01 FIX）**。A0 裁决 BUG-01 为真实 RTL 缺陷并授权 A3 修复：
> 仅改 `hw/soc/rtl/soc_frame_mgr.sv`（acquire 同槽重取 refcnt 保持、threshold==0 注释对齐），
> 同步更新 `model.py` / `test_frame_mgr.py` / `BUG.md` / 本 README。详见 `BUG.md`（FIXED + 原现象历史证据）。

## 运行

```bash
cd hw/soc/sim/cocotb                       # 仓库内 cocotb/ 目录
python3 p1_frame_mgr/run.py                # 默认 seed=20261222
python3 p1_frame_mgr/run.py --seed 1       # 指定 seed
python3 p1_frame_mgr/run.py --testcase test_rerelease_refcnt_fixed   # 可选：只跑一个用例（调试）
```

- 退出码 0=PASS，1=FAIL；stdout 最后一行固定为
  `TEST_RESULT P1-04 PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=p1_frame_mgr`
  （`cycles` 为本次仿真累计时长 ns，由测试末尾 `SIM_END_NS` 行统计）。
- `run.log`：本目录下完整运行日志（OS 级 fd tee，含 cocotb/vvp 子进程输出与全部 `CHECK ... PASS/FAIL`）。
- 构建目录：`~/sgm_sim/p1/p1_frame_mgr/sim_build`（WSL 内部文件系统；源文件先拷入 `sim_build/sources`）。
- 文件：`run.py`（runner/契约）、`model.py`（Python 参考状态模型，v0.13 语义）、`test_frame_mgr.py`（7 个 cocotb testcase）、
  `README.md`、`BUG.md`（BUG-01/02 FIXED + 历史证据）、`run.log`。
- 旧 iverilog TB 回归：`hw/soc/sim/cam_tb/tb_frame_mgr.sv` 在 `~/sgm_sim/p1_frame_mgr_legacy/` 下用修复后 RTL 编译运行：
  `iverilog -g2012 -o tb_frame_mgr.vvp tb_frame_mgr.sv soc_frame_mgr.sv && vvp tb_frame_mgr.vvp`
  → `TB_FRAME_MGR_PASS (paired=4 rej=1 dropbusy=1 sup=1 starve=1 start=2)`。

## 方法

- **参考模型**：`model.py::FrameMgrModel` 按 SOC_SPEC 语义 / RTL 的寄存器传输描述独立转写（不是调用 RTL）：
  每相机 4 槽 `FREE/FILL/READY/OLD` + 2-bit `refcnt` + `seq`/`timestamp_ms`、latest READY、
  pending/candidate/processing、dt 窗口（32-bit 回绕绝对差、`dt<threshold`、`threshold==0` 不配对且丢较旧 pending）、
  pseudo 三缓冲（`pst/pref/p_latest/cur_pslot`）、display acquire→hold（dhold_l/r/p）、ABORT、pair_done。
  非阻塞赋值保持“读旧状态、同字段后写覆盖”的语义；**v0.13 修复后 acquire 分支按规格语义**：
  当本次 acquire 的 latest 槽 == 当前 hold 槽时 ref 保持不变（净 0），不同槽时释放旧 hold（-1）并 acquire 新 latest（+1）。
- **逐周期比对**：`test_frame_mgr.py::Bench` 在每个下降沿驱动下一拍输入、每周期把 DUT 的
  **全部输出**（21 个端口）与**内部状态**（`st1/st2/sq1/sq2/ts1/ts2/ref1/ref2/pst/pref` 打包数组逐槽解包，
  以及 `latest*/pend*/cand*/proc*/pair_pseudo_slot_r/p_latest*/cur_pslot/acq_pend/abort_pend/proc_active/dhold*`
  等单信号，共 40+ 项）与模型比对，任何不一致立即报 cycle 与字段（实测 Icarus/cocotb 可层次化读取这些内部 packed 信号）。
- **不变量检查**（`ref_invariant_errors`）：raw `refcnt == 显示 hold + pending + candidate + processing`（逐相机逐槽）、
  pseudo `pref == hold_p + proc_active`；BUG-01 修复前该不变量会被“同槽重取 ref=old+1”破坏，修复后在重取用例与
  18 轮交替压力用例每轮断言成立。
- **定向场景 + 约束随机**：7 个 testcase 覆盖下表各验收点；随机用例（`test_random_model_equiv`，固定 seed，
  6000 周期）用协议感知的相机 DMA 流 + 随机 threshold/timestamp（含 32-bit 回绕与大跳变）/compute_busy/
  compute_enabled/pair_done/disp_acq/abort_pulse + 少量 chaos 事件，逐周期对照模型并统计覆盖率（见 run.log
  `RANDOM COVERAGE` 行）。

## 覆盖对照（§5 P1-04 Acceptance）

| 验收点 | 用例 / CHECK（run.log 中均 PASS） |
|---|---|
| 复位：4 槽 FREE、hold 无效、pair_pseudo_slot=0 | `test_reset_alloc_and_starve`: `reset_slots_free`, `reset_hold_invalid` |
| alloc_ok 组合规则（FREE→可；FILL/最新 READY/ref>0 的 OLD 或非最新 READY→不可；OLD ref=0 可） | `fresh_slots_alloc_ok`, `fill_slots_not_allocatable`, `latest_ready_not_allocatable`, `old_ref0_allocatable`, `free_slot1_alloc_ok` |
| 4 槽状态机、latest 移动、旧 latest→OLD/FREE、seq/ts 写入 | `latest_moves_to_slot3`, `seq_ts_stored`, `latest_moves_to_slot0_old_kept`, `ts_stored` |
| ev_bad：FILL→FREE；READY 上忽略 | `ev_bad_fill_to_free`, `ev_bad_ready_ignored` |
| 无 FREE 槽 raw_starve（两相机共享 `ev_raw_starve` 单拍脉冲） | `fill_slots_not_allocatable`+`raw_starve_pulse`, `raw_starve_single_cycle`, `raw_starve_cam2`, `ev_raw_starve_only_pulse` |
| 配对：dt<threshold → ev_paired/start_pair/pair_slot/pair_seq/last_dt | `first_pair_paired`, `first_pair_start`, `first_pair_slots_seqs`, `first_pair_pulse_clears` |
| 候选形成 / 替换 → drop_busy / 旧候选引用释放 | `second_pair_paired_candidate`, `candidate_slots_seqs`, `third_pair_paired`, `candidate_replaced_drop_busy`, `candidate_old_refs_released`, `no_start_while_compute_busy` |
| 计算空闲候选启动；compute_enabled=0 不启动、恢复后启动 | `candidate_launch_start`, `cand_valid_cleared_after_launch`, `compute_disabled_no_start`, `compute_enabled_launches_candidate` |
| `pair_pseudo_slot` 为寄存器（旧组合 bug 回归） | `pair_pseudo_slot_registered_stable`, `p2_pseudo_slot_reg_stays_1`, `p1_pseudo_slot_reg_stays_0`, `candidate_launches_pseudo_slot2`（值保持且与当前组合 pfree 不同） |
| 显示 acquire→hold；新 READY 只在下一次 disp_acq 生效 | `disp_hold_raw_valid`, `disp_hold_p_invalid_before_commit`, `display_acquire_after_pair_done`, `hold_refs_updated`, `new_ready_not_visible_until_next_acquire`, `next_acquire_switches_to_latest` |
| dt 越界拒绝并丢较旧 pending、保留较新；L/R 先后顺序两向 | `dt_100_rejected`, `rej_older_pending_dropped_newer_kept`, `kept_pending_pairs_with_new_frame`, `l_newer_reject_drops_older_r_keeps_l` |
| threshold 修改即时生效；恰好等于阈值为拒绝；32-bit 时间戳回绕 | `dt_equal_threshold_rejected`, `threshold_raise_effective`, `timestamp_wrap_dt_9` |
| THRESH=0 永不配对（含 dt=0 也不配对），ev_rej_window/last_dt；丢较旧 pending、留较新（BUG-02 注释对齐） | `thresh0_drops_older_keeps_newer`, `thresh0_no_pair`, `thresh0_dt0_rejected` |
| drop_superseded（同相机新 good 顶替 pending，旧引用释放） | `drop_superseded_pulse`, `superseded_pending_released`, `superseded_second`, `superseded_third`, `drop_superseded_on_good` |
| ABORT：清 candidate/pending；释放处理中槽；伪彩槽回 FREE；清 pending 并阻止同拍配对；优先于 acq | `abort_pend_not_immediate`, `abort_clears_candidate`, `abort_candidate_refs_released`, `abort_clears_pending`, `abort_releases_processing`, `abort_pseudo_slot_back_free_registered`, `abort_on_commit_clears_both_pendings`, `abort_on_commit_keeps_latest_frames`, `abort_priority_over_acq`, `acq_executes_after_abort` |
| pair_done：只对 proc_active 生效；pseudo 提交 READY/latest，前 latest→OLD/FREE；display 释放旧 hold | `pair_done_commits_pseudo_slot1`, `pair_done_gated_by_proc_active`, `pair_done_pseudo_ready`, `display_release_old_hold_to_free` |
| pseudo 三缓冲槽轮转（pfree 0→1→0→2→0…）、三槽耗尽时配对只能成为 candidate、pair_done 释放后启动 | `p1_start_pseudo0` … `p5_done_latest_0`, `no_pseudo_avail_candidate`, `p4_done_frees_slot0`, `candidate_launches_when_pseudo_available` |
| **BUG-01 回归**：同槽重取 ref 保持不变（×10）、L/R/pseudo 三路、新帧后旧槽 FREE 且 alloc_ok=1、不变量 | `test_rerelease_refcnt_fixed`: `first_acquire_refs_are_1`, `ten_reacquires_same_latest_refs_stay_1`, `new_L_frame_old_slot_old_ref1`, `new_L_frame_old_slot_released_to_free`, `unchanged_R_and_pseudo_keep_refs`, `freed_old_slot0_alloc_ok`, `L_R_pair_forms_candidate`, `new_R_frame_old_slot_released_keep_L`, `freed_old_R_slot0_alloc_ok`, `pair_done_pseudo1_latest`, `pseudo_old_hold_p0_released_to_free`, `ten_more_reacquires_L_R_pseudo_refs_stay_1` |
| **BUG-01 压力回归**：18 轮交替（无新帧/L/R/双相机/先配对再取/连取 3 次），每轮不变量+hold 槽、无泄漏、三路 `acq_same>=10` | `test_rerelease_acquire_stress`: `stress_initial_hold_all_three`, `stress_18_rounds_ref_invariant_and_holds`, `stress_end_acquires_ref_invariant`, `stress_no_leaked_refs` |
| 逐周期 DUT↔模型全输出+内部状态一致（定向 + 6000 周期随机） | `random_model_equiv_6000_cycles` + 每个用例内 `Bench.compare()` 0 差异；`random_cov_*` 全 PASS |

事件计数：`ev_paired`/`ev_rej_window`/`ev_drop_busy`/`ev_drop_superseded`/`ev_raw_starve`/`start_pair` 均在模型
`cov` 中计数（run.log `RANDOM COVERAGE` 行）；随机用例的硬断言只针对每个 seed 都稳定命中的类别
（alloc1/2、paired、rej_window、drop_superseded、raw_starve、ev_good1/2、acq_exec），其余类别
（rej_zero、pair_done、pair_launch、cand_launch、drop_busy、abort_proc、abort_cand、cand_no_pseudo 等）
由上面的定向用例确定性覆盖，随机里作为 `RANDOM COVERAGE extra` 附加统计打印（随 seed 变化；
`--seed 1` 与默认 seed 20261222 均已实跑 PASS）。

## RTL 问题（FIXED，详见 `BUG.md`）

- **BUG-01（高，功能性）——FIXED（RTL v0.13）**：修复前 `disp_acq` 重复 acquire 同一 latest 槽时
  `ref<=ref-1` 与 `ref<=ref+1` 两条 NBA 都读旧值、后写覆盖 → ref=old+1（1→2→3→0→1），旧槽 OLD ref=1 永不释放、
  `alloc_ok` 被卡。修复：`dhold==latest` 时不做释放/加一（净 0），L/R/pseudo 三路同构；仅改
  `hw/soc/rtl/soc_frame_mgr.sv`。原现象与证据保留在 `BUG.md`（历史），修复前 run.log 已被修复后 run.log 覆盖。
- **BUG-02（低）——FIXED（仅注释）**：`threshold_ms==0` 分支原注释写“drop the newer pending”，实现丢较旧 pending；
  A0 裁决按注释对齐：文件头与分支注释改为 “drop the older pending (same rule as out-of-window)”，行为不变；
  测试 CHECK 更名 `thresh0_drops_older_keeps_newer`。
- 回归：`run.py --seed 20261222`（exit 0，`TEST_RESULT P1-04 PASS seed=20261222 cycles=51180 wall_s=3.65 test=p1_frame_mgr`，
  tests=7 failures=0）、`--seed 1`（exit 0，`cycles=51180 wall_s=4.07`，7/7 PASS）、旧 iverilog `tb_frame_mgr.sv`
  `TB_FRAME_MGR_PASS`。

## LIMITATION

- 本 DUT 为纯寄存器控制逻辑，测试直接以 8 ns 周期驱动事件脉冲（输入时序按 RTL 的 125 MHz 单周期事件语义），
  未覆盖 CDC/toggle 同步（在 `soc_event_sync` / `soc_top` 中）。
- 参考模型是按 RTL 语义转写的，因此它能抓实现/接口/回归差异，但“RTL 整体偏离规格”类问题依赖定向规格断言
  （BUG-01、BUG-02 已由定向检查发现并修复回归）。
- 未遍历所有 2^N 状态空间；随机用例固定 seed 6000 周期（默认总运行 ≈3–4 s，含构建）。可用 `--seed N` 复现/换种子。
- 测试中个别协议外组合（如 compute_busy=0 且 proc_active=1 时启动新 pair）按 RTL 实际语义建模，属有意覆盖的边界。
- 其余 `soc_top` 集成级（含 `disp_acq` 60Hz / 相机 30fps 实际帧率、CDC）不在 P1 本目录范围；由 P3/P4 整机回归覆盖。
