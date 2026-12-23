# P1-03 findings (soc_cam_dma)

Originally written during P1-03 (no RTL modified).  Under task-10 (P1-FIX-3,
authorised by A0) **FINDING-DMA-2 was fixed in `hw/soc/rtl/soc_cam_dma.sv`**
and the test was switched from "characterise the bug" to the spec expectation;
the DVP overflow comment (FINDING-DVP-1) was corrected in
`hw/soc/rtl/soc_dvp_capture.sv`.  FINDING-DMA-1 is a design/spec wording
issue and was NOT changed.  Original evidence from the buggy RTL is preserved
below.

## FINDING-DMA-1 (prompt/plan expectation vs RTL): EOF-bad frames DO write memory; only publication is suppressed — OPEN (design/spec wording, RTL not changed)

* Expectation in SIM_PLAN / task text: "坏帧（EOF err/计数不符）→ 不写内存、释放槽".
* Actual RTL: data beats are streamed to AXI as they are popped (D_AW/D_W/D_B);
  the EOF marker is only examined in D_MARK **after** all 2400 bursts were
  written.  On EOF count mismatch / overflow flag / any BRESP error the DUT
  pulses `ev_bad` and does **not** pulse `ev_good`, keeping `frame_seq`/`slot`
  outputs at the previous good frame.  The slot content is overwritten with the
  bad frame's data, but the slot is never published to `soc_frame_mgr`
  (which only moves a slot to READY on `ev_good` and frees FILL on `ev_bad`).
* Zero AXI bursts happen only for **alloc-denied** frames: `alloc_ok=0` in
  D_ALLOC sends the FSM to D_DROP which discards the whole frame up to EOF and
  pulses `ev_starve`.
* Old golden `hw/soc/sim/cam_tb/tb_cam_dma.sv` likewise only checks `ev_bad`,
  the unchanged `frame_seq` and the absence of bursts for the alloc-denied
  case; it never required zero writes for EOF-bad frames.
* Evidence (run.log, `test_bad_frames_not_published_and_alloc_denied` PASS):
  * `CHECK bad_pix_mismatch_rtl_wrote_2400_bursts_19200_beats_before_EOF PASS`
    (same for lines_mismatch / beats_mismatch / overflow_flag)
  * `CHECK bad_pix_mismatch_slot1_written_data_unpublished_rtl_behavior PASS`
  * `CHECK bad_pix_mismatch_not_published_no_ev_good_frame_seq_slot_unchanged PASS`
  * `CHECK bad_pix_mismatch_slot1_released_FREE_by_ev_bad PASS`
  * `CHECK alloc_denied_no_AXI_bursts_no_W_beats_frame_dropped PASS`
* Assessment: this matches the DVP -> DMA streaming architecture and is
  harmless to the SoC as long as slots are only consumed after `ev_good`;
  the plan wording / acceptance text should be corrected to "bad frames are
  not published (no ev_good, frame_seq/slot unchanged, slot freed via ev_bad);
  data beats were already written".  If zero-write-on-bad is truly required, the
  RTL needs an entirely different buffering scheme (cannot know EOF counts
  before writing 19200 beats).  Not modified by this agent.

## FINDING-DMA-2 (RTL bug, abnormal stream): new SOF mid-frame bypassed the alloc handshake and ev_bad was attributed to the new seq/slot — **FIXED** (task-10 / P1-FIX-3)

### Original symptom (buggy RTL, evidence preserved)

* Trigger: a new SOF marker (tag 0x01) arrives while a frame is in flight
  (instead of its EOF) - e.g. the DVP FIFO overflowed and dropped the previous
  frame's EOF entry (P1-02 overflow test shows the EOF can be dropped when the
  FIFO is full; here the marker is simply missing from the stream).
* RTL path: in D_MARK, `tag==0x01` branch:
  `ev_bad<=1; seq_q<=new seq; slot_q<=new slot; beat_idx<=0; ...; st<=D_AW;`
  (soc_cam_dma.sv lines 206-215)
  1. It jumps straight to D_AW: **no `alloc_req`/`alloc_ok` handshake** for the
     new frame, so `soc_frame_mgr` never marks the new slot FILL.
  2. `seq_q`/`slot_q` are updated in the same cycle as `ev_bad`, so the
     `ev_bad` pulse carries the **new** `cur_seq`/`cur_slot`.  `soc_frame_mgr`
     does `if (st[cur_slot]==FILL) st[cur_slot]<=FREE;` on `ev_bad`
     (soc_frame_mgr.sv lines 203/230), so it fails to free the **old** slot
     (which stays FILL forever = leaked) and instead looks at the new slot
     (not FILL, no effect).  When the new frame finishes, `ev_good` marks the
     un-allocated new slot READY.
* Original evidence (run.log of the pre-fix run; the test was then named
  `test_sof_restart_mid_frame_alloc_handshake` and PASSed while asserting the
  buggy behaviour):
  * stream: SOF(seq=6) + 100 beats + SOF(seq=7) + 19200 beats + EOF(good fields)
  * `CHECK sof_restart_ev_bad_pulse_carries_NEW_cur_seq7_cur_slot3 PASS`
  * `CHECK sof_restart_only_ONE_alloc_request_for_TWO_frames PASS`
  * `CHECK sof_restart_frame_mgr_models_slot2_leaked_FILL_slot3_READY PASS`
  * `CHECK sof_restart_ev_good_seq7_slot3_outputs PASS`
  * 2413 bursts / 19304 W beats: 13 bursts (100 beats + 4 zero pad) + 2400 bursts.
* Impact: in the SoC this can only be reached when a FIFO overflow drops the
  EOF marker (DVP keeps capturing; SOF of next frame arrives mid-frame).  Then
  a slot state leaks (camera starves for that slot until reset) and a frame is
  written without ownership tracking.

### Root cause

The `D_MARK` new-SOF branch pulsed `ev_bad` in the same cycle as
`seq_q <= new seq; slot_q <= new slot` and jumped to `D_AW`, bypassing
`D_ALLOC`.  The frame manager therefore saw `ev_bad` for the new slot (not
FILL -> no release of the old FILL slot) and never saw `alloc_req` for the new
frame.

### Fix applied (task-10, `hw/soc/rtl/soc_cam_dma.sv`, minimal changes)

1. New state `D_SOF2ALLOC` added to `dst_t` (4-bit enum, now 10 states).
2. `D_MARK`, `tag==0x01` branch: only `ev_bad <= 1'b1; st <= D_SOF2ALLOC;`
   - `seq_q`/`slot_q` are **not** updated in this cycle, so the `ev_bad` pulse
     carries the OLD `cur_seq`/`cur_slot` and `soc_frame_mgr` frees the old
     FILL slot.  The new SOF stays in `marker_q`.
3. `D_SOF2ALLOC`: `seq_q <= marker_q[15:0]; slot_q <= marker_q[1:0];`
   clears `beat_idx/bad_q/w_cnt/wvalid_r/marker_valid`, then `st <= D_ALLOC`.
   The frame now goes through the normal `alloc_req`/`alloc_ok` handshake:
   granted -> `D_AW`; denied -> `D_DROP` -> `ev_starve` at the frame's EOF.
4. Optional resync in `D_DROP` (implemented): if, while dropping, the next
   marker is a new SOF (`tag_in == 8'h01`) instead of the dropped frame's EOF,
   pulse `ev_starve` (old `seq_q`/`slot_q` still hold the dropped frame in this
   cycle), save the new SOF in `marker_q` and go to `D_SOF2ALLOC` -> `D_ALLOC`.
   The EOF case (`tag 0x02` -> `ev_starve`, `D_IDLE`) is unchanged.
5. Normal paths untouched: `D_IDLE` SOF -> `D_ALLOC`, EOF handling in
   `D_MARK` (good/bad), `D_EOFW`, AXI channel assigns, `rpop`.

### Regression after the fix (evidence)

`python3 p1_cam_dma/run.py --seed 20261222` in `hw/soc/sim/cocotb`:
exit code 0, 6/6 testcases, 190 `CHECK … PASS`, 0 `CHECK … FAIL`, sim time
7,409,296 ns, wall 109.48 s:

```
TEST_RESULT P1-03 PASS seed=20261222 cycles=7409296 wall_s=109.48 test=p1_cam_dma
```

`test_sof_restart_mid_frame_alloc_handshake` (switched to the spec expectation;
18 CHECKs, run.log):
* `CHECK sof_restart_ev_bad_pulse_carries_OLD_cur_seq6_cur_slot2 PASS`
* `CHECK sof_restart_ev_good_seq7_slot3_outputs PASS`
* `CHECK sof_restart_TWO_alloc_requests_old6_2_and_new7_3_each_granted PASS`
  (`requests=[{seq6,slot2,granted:True},{seq7,slot3,granted:True}]`)
* `CHECK sof_restart_new_frame_alloc_req_AFTER_old_ev_bad PASS`
  (t_req(6/2) < t_ev_bad(6/2) < t_req(7/3))
* `CHECK sof_restart_frame_mgr_old_slot2_FREE_new_slot3_READY_no_leak PASS`
  (state == [FREE, FREE, FREE, READY]; previously [FREE, FREE, FILL, READY])
* `CHECK sof_restart_2413_AW_19304_W_2413_B PASS`, slot 3 memory bit-exact,
  slot 2 has the 100-beat prefix + 4 zero-pad of the bad old frame,
  `after_sof_restart_normal_frame_alloc_and_publish` (seq=8/slot=0, 3rd request)
  and `final_counts_good2_bad1_starve0` PASS.

New test `test_sof_restart_alloc_denied_and_drop_resync` (26 CHECKs, run.log):
* Part 1 - new frame's alloc denied: slot 3 READY (held) from a good seq=3
  frame; stream SOF(6)+100 beats+SOF(7)+19200 beats+EOF.  Checks:
  `deny_events_good_then_bad6_2_then_starve7_3 PASS`,
  `deny_requests_3_3_granted_6_2_granted_7_3_denied PASS`
  (`{seq7,slot3,granted:False}`),
  `deny_frame6_ev_bad_carries_OLD_seq6_slot2 PASS`,
  `deny_only_13_bursts_for_frame6_no_bursts_for_denied_frame7 PASS`
  (2413 AW / 19304 W; frame 7 dropped by D_DROP with zero bursts),
  `deny_slot2_released_FREE_slot3_still_READY_no_leak PASS`,
  `deny_slot3_content_untouched_still_beats3 PASS`,
  `deny_slot2_partial_frame6_100_beats_golden_then_4_zero_pad PASS`,
  `deny_fifo_drained_after_D_DROP PASS`.
* Part 2 - D_DROP resync on a new SOF: slot 1 READY (held from good seq=1);
  stream SOF(5) [denied] + 50 beats + SOF(8) [slot 0 FREE] + 19200 beats + EOF.
  Checks: `drop_resync_events_starve5_1_then_good8_0 PASS`,
  `drop_resync_requests_5_1_denied_then_8_0_granted PASS`,
  `drop_resync_new_frame_alloc_req_after_old_ev_starve PASS`,
  `drop_resync_outputs_seq8_slot0 PASS`,
  `drop_resync_total_7213_AW_57704_W_7213_B PASS`,
  `drop_resync_slot0_memory_bit_exact_beats8 PASS`,
  `drop_resync_slot1_content_untouched_still_beats1 PASS`,
  `drop_resync_slot_states_slot0_READY_slot1_READY_slot3_READY_no_leak PASS`,
  `final_counts_good3_bad1_starve2 PASS`, all 7213 bursts well-formed/OKAY.
* All other P1-03 tests unchanged and PASS (good frames/slot cycle 58,
  bad frames + forced deny 51, premature EOF zero-pad 17, BRESP sticky +
  backpressure 20 CHECKs).

Legacy golden regression (iverilog 12.0, `-g2012`, fixed RTL):

```
$ cd ~/sgm_sim/p1/p1_fix3_legacy && iverilog -g2012 -o tb.vvp tb_cam_dma.sv soc_cam_dma.sv && vvp tb.vvp
INFO good frame: bursts=2400 wbeats=19200 last_addr=00595f00
TB_CAM_DMA_PASS (good=3 bad=3 starve=1 bursts=12013 wbeats=96104 alloc_req=7)
```

### Remaining note

* `D_EOFW` (after all 19200 beats were written, waiting for the EOF marker) is
  unchanged: it still discards any non-EOF entry (including a stray SOF) while
  waiting for tag 0x02.  The task-10 fix targets the confirmed mid-frame-SOF
  paths in `D_MARK` and `D_DROP`; `D_EOFW` was left as-is to keep the change
  minimal.
* FINDING-DVP-1 (comment only) was corrected in
  `hw/soc/rtl/soc_dvp_capture.sv` line 14: `bit1 (data[53]) = FIFO overflow`.
  No behaviour change in `soc_dvp_capture`; `p1_dvp_capture` was therefore not
  re-run (its `BUG.md`/README still describe the pre-fix comment wording;
  those files were outside the task-10 write scope).

## Notes (not bugs, verified)

* `err` output is sticky: set only by `m_axi_bresp != OKAY` (or reset), never
  cleared by `ev_good`.  `test_bresp_error_sticky_and_backpressure` PASS:
  `CHECK after_bresp_err_err_output_remains_1_sticky PASS`.
* BRESP error on one burst marks the frame bad (bad_q -> ev_bad at EOF) but the
  DUT continues the remaining bursts (all 2400 AW/W handshakes happen).
* `D_EOFW` silently discards stray data entries while waiting for the EOF
  marker; `D_IDLE` discards leading non-SOF entries.  Not separately tested
  (not required for the acceptance), read from RTL.
* `D_SOF2ALLOC` is entered from `D_MARK` (new SOF mid-frame -> ev_bad old frame)
  or from `D_DROP` (new SOF while dropping -> ev_starve old frame).  `rpop` is
  0 while in `D_SOF2ALLOC`/`D_ALLOC`; `alloc_req = (st == D_ALLOC)`.
* A slot is `seq[1:0]` taken directly from SOF data bits [1:0]
  (`slot_q <= rdata[1:0]`), not from a separate slot-assignment input; 0..3
  cycling only happens because seq increments (P1-02 DVP emits seq = frame
  index).  The alloc handshake `alloc_req/alloc_ok` uses `cur_seq`/`cur_slot`
  = the frame's seq and seq[1:0].
* `cur_slot`/`cur_seq` change at the SOF in D_IDLE (before D_ALLOC), so the
  handshake presents the frame's seq/slot as expected.

## LIMITATION

* AXI slave memory is the local `AxiWriteRam` in `cam_dma_model.py` (not
  cocotbext-axi).  It was chosen to have full control over 256-bit data,
  per-burst BRESP injection and backpressure; `cocotb/lib/axi_vip.py` became
  available only after this model was written and tested.
* Framing: the DMA is fed synthetic entry streams in the same 264-bit format
  as P1-02's capture (not a live loop from the DVP DUT); SOF seq is chosen by
  the test (0..9).  Entry payloads are 256-bit random beats; EOF field checks
  use the RTL's fixed constants 307200/480/19200/0.
* Backpressure is deterministic periodic (AWREADY low 2/5 cycles, WREADY low
  1/3 cycles), not constrained-random per seed.
* `slots 0..3` "free/ready" ownership is modelled locally following
  `soc_frame_mgr.sv` (FREE->FILL on alloc_req&&alloc_ok, FILL->READY on
  ev_good, FILL->FREE on ev_bad for cur_slot); actual frame_mgr is P1-04.
