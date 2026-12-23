# P1-03 findings (soc_cam_dma)

No RTL was modified.  Findings are recorded here with evidence; the tests
assert the **actual** RTL behaviour (see `test_cam_dma.py` docstring/README).

## FINDING-DMA-1 (prompt/plan expectation vs RTL): EOF-bad frames DO write memory; only publication is suppressed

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

## FINDING-DMA-2 (RTL bug, abnormal stream): new SOF mid-frame bypasses the alloc handshake and ev_bad is attributed to the new seq/slot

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
* Evidence (run.log, `test_sof_restart_mid_frame_alloc_handshake` PASS):
  * stream: SOF(seq=6) + 100 beats + SOF(seq=7) + 19200 beats + EOF(good fields)
  * `CHECK sof_restart_ev_bad_pulse_carries_NEW_cur_seq7_cur_slot3 PASS`
  * `CHECK sof_restart_only_ONE_alloc_request_for_TWO_frames PASS`
  * `CHECK sof_restart_frame_mgr_models_slot2_leaked_FILL_slot3_READY PASS`
  * `CHECK sof_restart_ev_good_seq7_slot3_outputs PASS`
  * `CHECK sof_restart_only_ONE_alloc_request_for_TWO_frames PASS` (requests=[seq6 slot2 granted])
  * 2413 bursts / 19304 W beats: 13 bursts (100 beats + 4 zero pad) + 2400 bursts.
* Impact: in the SoC this can only be reached when a FIFO overflow drops the
  EOF marker (DVP keeps capturing; SOF of next frame arrives mid-frame).  Then
  a slot state leaks (camera starves for that slot until reset) and a frame is
  written without ownership tracking.
* Suggested fix (not applied): on a new SOF in D_MARK, pulse ev_bad **before**
  updating seq_q/slot_q (or keep an explicit old-slot output for ev_bad) and
  transition to D_ALLOC (request ownership for the new seq/slot) instead of
  D_AW; if alloc is denied, go to D_DROP like a normal frame start.

## Notes (not bugs, verified)

* `err` output is sticky: set only by `m_axi_bresp != OKAY` (or reset), never
  cleared by `ev_good`.  `test_bresp_error_sticky_and_backpressure` PASS:
  `CHECK after_bresp_err_err_output_remains_1_sticky PASS`.
* BRESP error on one burst marks the frame bad (bad_q -> ev_bad at EOF) but the
  DUT continues the remaining bursts (all 2400 AW/W handshakes happen).
* `D_EOFW` silently discards stray data entries while waiting for the EOF
  marker; `D_IDLE` discards leading non-SOF entries.  Not separately tested
  (not required for the acceptance), read from RTL.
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
