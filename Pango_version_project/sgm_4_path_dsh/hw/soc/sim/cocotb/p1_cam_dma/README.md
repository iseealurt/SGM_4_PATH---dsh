# P1-03 — Camera raw-frame DMA writer (`soc_cam_dma`) + AXI4 write memory (cocotb)

Cocotb 2.1.0 + Icarus Verilog 12.0 verification of `soc_cam_dma` with a 264-bit
FIFO entry stream, a 256-bit AXI4 write memory slave and a frame-manager-style
alloc handshake.  No Verilator / SystemVerilog TB is used.  The RTL contains
the task-10 (P1-FIX-3) fix for FINDING-DMA-2 (new SOF mid-frame); see `BUG.md`.

## Files

| file | purpose |
|---|---|
| `cam_dma_model.py` | local models: `EntryFifo` (264-bit read side, rpop/rempty/rdata), `AxiWriteRam` (AXI4 write-only 256-bit memory slave: AW/W/B handshakes, AW field checks, WSTRB/WLAST checks, AW/W payload-stability checks under backpressure, per-burst BRESP injection, word memory), `AllocModel` (soc_frame_mgr FREE/FILL/READY slot ownership + alloc_req/alloc_ok/cur_seq/cur_slot + ev_good/ev_bad/ev_starve logging), SOF/EOF entry builders, `Checker` |
| `test_cam_dma.py` | 6 cocotb tests: good frames + slot cycle + alloc grant/deny/release; bad frames + forced alloc deny; premature EOF zero-pad; SOF restart mid-frame (old ev_bad + new frame via D_ALLOC); SOF restart with denied alloc + D_DROP resync; BRESP SLVERR + sticky err + AW/W backpressure |
| `run.py` | runner: copies `soc_cam_dma.sv` to `~/sgm_sim/p1/p1_cam_dma/src`, builds one Icarus elaboration under `~/sgm_sim/p1/p1_cam_dma/sim_build/dma`, runs the test module, parses `results_dma.xml`, writes `run.log`, prints the single `TEST_RESULT` line |
| `run.log` | last real run (default seed 20261222) |
| `results_dma.xml` | cocotb xUnit results of the last run |
| `BUG.md` | FINDING-DMA-1 (EOF-bad frames write memory, only publication is suppressed — open design/spec wording), FINDING-DMA-2 (new SOF mid-frame bypassed alloc handshake + ev_bad carried new seq/slot → frame_mgr slot leak — **FIXED** task-10; original evidence preserved), notes |

Self-contained local models (the shared `cocotb/lib/axi_vip.py` arrived after
this model was written and tested; nothing outside this directory is imported).

## DUT elaboration

`soc_cam_dma` is built with the **camera-2 parameters of `soc_top.sv`**:
`CAM_BASE = 30'h0040_0000`, `AXI_ID = 8'h62` (the RTL defaults are
`CAM_BASE=0`, `AXI_ID=8'h61` = camera 1).  Slot stride is `0x10_0000`
(4 slots, slot = `seq[1:0]` taken from SOF data bits [1:0]); beat address =
`CAM_BASE + slot*0x10_0000 + beat_idx*32`; one 8-beat burst = 256 bytes =
128 pixels; 40 beats / 5 bursts per 640-pixel line, 2400 bursts / 19,200
W beats per frame.

## How to run

```bash
# WSL Ubuntu; from hw/soc/sim/cocotb
python3 p1_cam_dma/run.py                # default seed 20261222
python3 p1_cam_dma/run.py --seed 1       # any integer seed
echo $?                                  # 0 = PASS, 1 = FAIL
```

All output is duplicated into `p1_cam_dma/run.log`; the last stdout line is the
single summary:

```
TEST_RESULT P1-03 PASS seed=20261222 cycles=7409296 wall_s=109.48 test=p1_cam_dma
```

## What is exercised

Entry stream format = output of `soc_dvp_capture` (P1-02): SOF `tag=1`
data[15:0]=seq (data[1:0]=slot); data `tag=0` 256-bit beat; EOF `tag=2`
pix[19:0], lines[35:20], beats[51:36], flags[59:52].  Full frames are 19,200
random 256-bit beats (no reduced-length frame accepted as good).

`AllocModel` mirrors `soc_frame_mgr` semantics on the handshake pins:
`alloc_ok` is driven combinationally (at the falling edge) from
`alloc_req && cur_slot` and the slot state FREE→FILL on grant; `ev_good` moves
the slot to READY; `ev_bad` frees a FILL slot back to FREE using the
`cur_slot` present during the pulse; READY slots are not allocatable until
the test calls `release(slot)` (stand-in for the display consuming a frame).

### `test_good_frames_slot_cycle_and_alloc` (58 CHECKs)
* Frames seq 0, 1, 2, 3 → slots 0, 1, 2, 3, each: one `ev_good` with
  `(seq, slot)`, `frame_seq`/`slot` outputs updated, one granted `alloc_req`
  with matching `cur_seq`/`cur_slot`, 2400 AW / 19,200 W / 2400 B / 2400
  WLAST, burst addresses `CAM_BASE + slot*0x10_0000 + j*256` for all j=0..2399,
  slot memory **bit-exact to the 19,200 golden beats**, slot READY, FIFO
  drained.
* All 4 slots READY, then frame seq=4 (slot 0) → alloc denied: `ev_starve`
  with (seq=4, slot=0), request logged but ungranted, **no AXI bursts**, whole
  frame (SOF+19,200 beats+EOF) dropped, not counted as ev_bad/ev_good,
  outputs stay (3,3), slot 0 still READY.
* `release(0)` → retry seq=4 with new beats: granted, 2400 bursts, slot 0
  memory overwritten bit-exact with the new golden, `ev_good` (4,0), slot 0
  READY again.
* Global: exactly 12,000 AW / 96,000 W / 12,000 B / 12,000 WLAST; every burst
  AWLEN=7, AWSIZE=5, AWBURST=INCR(1), AWID=0x62, 8 W beats, WLAST on beat 8,
  WSTRB=0xFFFF_FFFF on every beat, BRESP OKAY, no field violations, no
  protocol errors; counts good=5, bad=0, starve=1; 6 alloc requests, 5
  granted; `err=0`.

### `test_bad_frames_not_published_and_alloc_denied` (51 CHECKs)
* Four full-length bad frames (seq 5..8 → slots 1,2,3,0):
  `pix=307199`, `lines=479`, `beats=19199`, `flags=0x02` overflow.
* Each: `ev_bad` with its (seq, slot); `ev_good` never pulses; `frame_seq`/
  `slot` outputs stay 0; alloc request granted once; slot released back to
  FREE by ev_bad; **RTL wrote all 2400 bursts / 19,200 beats into the slot
  before evaluating the EOF** (asserted explicitly, documented in BUG.md
  FINDING-DMA-1); slot memory equals the bad frame's data (unpublished);
  `err` stays 0 (only non-OKAY BRESP sets err); FIFO drained.
* Forced alloc denial on a FREE slot (`force_deny=True`, frame seq=9 → slot
  1): `ev_starve`, zero AXI bursts, frame dropped, not counted as bad/good,
  request logged ungranted, slot still FREE, outputs unchanged.
* Clear `force_deny`, resend seq=9: granted, 2400 bursts, addresses, slot 1
  memory bit-exact, `ev_good` (9,1), slot READY.
* Global: 12,000 well-formed bursts, no violations/protocol errors; counts
  good=1, bad=4, starve=1.

### `test_premature_eof_mid_burst_zero_pad` (17 CHECKs)
* SOF(2) + 100 beats + EOF(full-frame expected counts): the 13th burst starts
  with beats 96..99 then meets the EOF marker in D_W → remaining 4 W beats
  are zero-padded; total 13 bursts / 104 W beats / 13 B.
* First 100 words bit-exact golden, words 100..103 zero; `ev_bad` (2,2), slot
  2 released to FREE, not published, FIFO drained; 13 bursts well-formed.
* Recovery: full good frame seq=2 → 2413 total bursts / 19,304 W beats, 2400
  new bursts at slot 2 addresses, slot 2 memory bit-exact new golden,
  `ev_good` (2,2); counts good=1, bad=1.

### `test_sof_restart_mid_frame_alloc_handshake` (18 CHECKs) — FIXED expectation (was FINDING-DMA-2)
* Stream SOF(6) + 100 beats + **SOF(7)** + 19,200 beats + EOF(good counts)
  (no EOF for frame 6).  After the P1-FIX-3 RTL fix (`D_MARK` -> ev_bad with
  old seq/slot -> `D_SOF2ALLOC` -> `D_ALLOC`):
  * `ev_bad` then `ev_good`; **ev_bad carries the OLD cur_seq=6/cur_slot=2**
    (`sof_restart_ev_bad_pulse_carries_OLD_cur_seq6_cur_slot2`), so the frame
    manager frees the old FILL slot 2;
  * **two** alloc requests for the two-frame stream: `(seq 6, slot 2)` granted,
    then `(seq 7, slot 3)` granted, in the order
    `t_req(6/2) < t_ev_bad(6/2) < t_req(7/3)`;
  * frame 7 writes slot 3 (2400 bursts) bit-exact and publishes `ev_good`
    (7,3); frame_mgr model state `[FREE, FREE, FREE, READY]` — old slot 2
    released, slot 3 READY, **no leak**;
  * first 100 beats of slot 2 golden + 4 zero-pad (13 bursts), total 2413
    bursts / 19,304 W.
* A following normal frame seq=8 → slot 0 goes through alloc (3rd request,
  granted), publishes (8,0), memory bit-exact, total 4813 bursts; counts
  good=2, bad=1.

### `test_sof_restart_alloc_denied_and_drop_resync` (26 CHECKs) — new for task-10
* Part 1 (denied new frame): slot 3 is READY (held) from a good seq=3 frame.
  Stream SOF(6)+100 beats+SOF(7)+19,200 beats+EOF.  Frame 6 is granted on
  slot 2, its `ev_bad` carries old (6,2) and frees slot 2; frame 7 then
  requests slot 3 through the normal `D_ALLOC` handshake, gets **denied**
  (`{seq 7, slot 3, granted: False}`) -> `D_DROP` discards all its beats+EOF
  -> `ev_starve` (7,3).  Checks: zero AXI bursts for frame 7 (2413 AW /
  19,304 W total = seq3 + 13 bursts of frame 6), slot 3 content untouched
  (still beats3), slot 2 partial frame6 golden+zero-pad, states
  `[FREE, FREE, FREE, READY]`, outputs still (3,3), FIFO drained.
* Part 2 (`D_DROP` resync on a new SOF): slot 1 READY (held) from good seq=1.
  Stream SOF(5) (slot 1 -> denied, enters `D_DROP`) + 50 beats + **SOF(8)**
  (slot 0 FREE) + 19,200 beats + EOF.  `D_DROP` sees the new SOF instead of
  frame 5's EOF: pulses `ev_starve` for the old (5,1), saves SOF(8) and goes
  `D_SOF2ALLOC` -> `D_ALLOC` -> request `(8,0)` granted -> frame 8 written
  bit-exact and published `ev_good` (8,0).  Checks: request order
  `t_req(5/1 denied) < t_ev_starve(5/1) < t_req(8/0 granted)`, 7213 AW /
  57,704 W / 7213 B total, frame 8 burst addresses at slot 0, slot 1 content
  still beats1, states `[READY, READY, FREE, READY]`, FIFO drained, counts
  good=3 bad=1 starve=2, all 7213 bursts well-formed/OKAY.

### `test_bresp_error_sticky_and_backpressure` (20 CHECKs)
* AWREADY low 2 of every 5 cycles, WREADY low 1 of every 3 cycles; BRESP
  SLVERR injected on burst index 10 of the first frame.
* Frame seq=5 → slot 1: 2400 bursts / 19,200 beats still issued; only burst 10
  gets BRESP=0b10, all others OKAY; `err=1`; `ev_bad` (5,1), not published,
  slot 1 released FREE, data written (unpublished).
* Next frame seq=6 → slot 2: publishes `ev_good` (6,2) with bit-exact memory,
  while `err` stays 1 (sticky, cleared only by reset).
* Backpressure was really exercised (`aw_stall_cycles>0`, `w_stall_cycles>0`);
  no AW/W payload-stability protocol errors; no field violations; 4800 bursts
  well-formed with exactly 1 non-OKAY BRESP; counts good=1, bad=1; both alloc
  requests granted.

## Result of the recorded run (2026-12-22)

Command (from `hw/soc/sim/cocotb`, WSL Ubuntu 24.04):

```bash
python3 p1_cam_dma/run.py --seed 20261222
# exit code 0
```

```
RESULT [dma] test_good_frames_slot_cycle_and_alloc: PASS
RESULT [dma] test_bad_frames_not_published_and_alloc_denied: PASS
RESULT [dma] test_premature_eof_mid_burst_zero_pad: PASS
RESULT [dma] test_sof_restart_mid_frame_alloc_handshake: PASS
RESULT [dma] test_sof_restart_alloc_denied_and_drop_resync: PASS
RESULT [dma] test_bresp_error_sticky_and_backpressure: PASS
=== P1-03 summary ===
  testcases=6 passed=6 sim_ns=7409296
TEST_RESULT P1-03 PASS seed=20261222 cycles=7409296 wall_s=109.48 test=p1_cam_dma
```

* 6 testcases passed, 190 `CHECK … PASS`, 0 `CHECK … FAIL`; sim time
  7,409,296 ns; wall 109.48 s; exit code 0.
* Legacy golden regression with the fixed RTL (iverilog 12.0 `-g2012`,
  `tb_cam_dma.sv` copied to `~/sgm_sim/p1/p1_fix3_legacy/`):
  `TB_CAM_DMA_PASS (good=3 bad=3 starve=1 bursts=12013 wbeats=96104 alloc_req=7)`.
* `soc_dvp_capture.sv` only got a comment correction (`bit1 (data[53]) = FIFO
  overflow`); behaviour unchanged, so the `p1_dvp_capture` suite was not re-run
  after task-10.
* Full log: `hw/soc/sim/cocotb/p1_cam_dma/run.log`; results:
  `results_dma.xml`.

## Coverage vs SIM_PLAN P1-03 acceptance

| Acceptance item | Status | Where |
|---|---|---|
| Entry stream (P1-02 format) → DMA → AXI4 256-bit memory | PASS | all tests; `EntryFifo` + `AxiWriteRam` in `cam_dma_model.py` |
| alloc_req/alloc_ok/cur_seq/cur_slot handshake (frame_mgr semantics), slots 0..3 cycling | PASS | `test_good_frames_slot_cycle_and_alloc`: per-frame granted request with matching seq/slot, slots 0,1,2,3 then 0 again; READY-slot deny; release+retry |
| AWLEN=7, AWSIZE=5, INCR, WSTRB=all, AWID | PASS | `check_bursts_well_formed` on every burst (12,000 / 12,000 / 2,413 / 4,813 / 4,800 / 7,213 bursts across the six tests) |
| Address = slot base + j×256 (row base + 40 beats/line) | PASS | `check_burst_addresses` all 2400 bursts per frame |
| 16 px/beat data bit-exact vs golden | PASS | `check_slot_memory` 19,200 words per good frame |
| 2400 burst / 19,200 W beat per frame | PASS | per-frame deltas + totals |
| Bad frame (EOF err / count mismatch) → not published, slot released | PASS (actual RTL: written but not published; see FINDING-DMA-1) | `test_bad_frames_not_published_and_alloc_denied`, `test_bresp_error_sticky_and_backpressure` |
| alloc denied → drop whole frame, no bursts, `ev_starve` | PASS | good-frame test seq 4 denied; bad-frame test forced deny; both assert zero bursts and full drop |
| New SOF mid-frame (FINDING-DMA-2 fixed): ev_bad old seq/slot, new frame via alloc handshake, no slot leak; new-frame alloc denied → ev_starve/D_DROP; D_DROP new-SOF resync | PASS (task-10) | `test_sof_restart_mid_frame_alloc_handshake`, `test_sof_restart_alloc_denied_and_drop_resync` |
| Alloc handshake counts | PASS | requests/grants asserted per frame (6/5, 5/4+1, …) |
| Event counts ev_good/ev_bad/ev_starve, handshake counts | PASS | `final_counts_*`, `n_aw/n_w/n_b/n_wlast`, `b_events`, `n_bad_bresp` |
| AW handshake / last B OKAY | PASS | per-burst `b_ok`/`bresp`; SLVERR injection case verifies non-OKAY detection |

## LIMITATION / findings

* FINDING-DMA-1: EOF-bad frames have already streamed their 19,200 beats into
  the slot before the EOF marker is evaluated; the RTL suppresses publication
  (`ev_good`/`frame_seq`/`slot`) and frees the FILL slot via `ev_bad`.  Zero
  writes only for alloc-denied frames.  This differs from the prompt wording
  "不写内存" and is recorded in `BUG.md`.
* FINDING-DMA-2 — **FIXED** in task-10 (`hw/soc/rtl/soc_cam_dma.sv`): new
  state `D_SOF2ALLOC`; `D_MARK` new-SOF pulses `ev_bad` with the OLD
  seq_q/slot_q, then `D_SOF2ALLOC` adopts the new SOF and goes through
  `D_ALLOC` (granted -> `D_AW`, denied -> `D_DROP` -> `ev_starve`); `D_DROP`
  resynchronises when it meets a new SOF instead of the dropped frame's EOF.
  Regression: the two SOF-restart tests above + all previous tests + legacy
  `tb_cam_dma` PASS; the original buggy-RTL evidence is preserved in `BUG.md`.
* `D_EOFW` (waiting for EOF after all 19,200 beats) is unchanged: stray
  non-EOF entries are still discarded there (out of scope for task-10).
* Local AXI slave instead of `cocotbext-axi`/`cocotb/lib/axi_vip.py`
  (self-contained; allows per-burst BRESP injection and payload-stability
  checks).  Backpressure is deterministic periodic, not random per seed.
* The DUT is tested with the camera-2 parameters (`CAM_BASE=0x40_0000`,
  `AXI_ID=0x62`); the default-parameter elaboration (camera 1) is not
  separately built (same RTL, constants only).
* DMA is fed synthetic FIFO entry streams in the P1-02 format, not a live DVP
  DUT loop; entry payloads are seeded random 256-bit beats.
