# AXI4-Full / AXI4-Lite backend + Verilator BFM (M3)

Owner: rtl-axi.  Files in scope:

| File | Role |
|---|---|
| `RTL/sgm_fifo_axi.sv` | synchronous FIFO (FWFT, sync clear, power-of-two depth) |
| `RTL/sgm_axil_slave.sv` | AXI4-Lite 32-bit CSR slave (CSR table of SPEC 3.5) |
| `RTL/sgm_axi_slave.sv` | AXI4-Full 64-bit data slave: address/attribute checks, W/AW/AR/B/R engines, input/output FIFOs, flush handshake |
| `RTL/sgm_top.sv` | frozen-port top: instantiates `sgm_axil_slave`, `sgm_axi_slave`, `sgm_datapath`; frame controller / counters / error status |
| `Bench/axi/sgm_datapath_stub.sv` | behaviour-contract stub of `sgm_datapath` (test only, never in `RTL/`) |
| `Bench/axi/axi_bfm.cpp` | Verilator C++ top: master BFM (AXI4-Full + AXI4-Lite, coroutine scheduler), protocol monitor/assertions, all test scenarios, golden-vector comparison |
| `Bench/axi/tb_axi_smoke.v` | 4-state Icarus smoke test (no-X checks, CSR defaults, START/ABORT) |
| `Simulation/axi/run_axi.sh` | build + run script (lint / stub / small / img / img128 / icarus / all / release) |
| `Simulation/axi/logs/run_axi_all.log` | full regression log of the last `all` run |
| `Simulation/axi/logs/run_axi_d128.log` | full 640x480 D=128 Verilator release regression log |

## How to run (WSL Ubuntu, Verilator 5.020, gcc/make, iverilog)

```bash
bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Simulation/axi/run_axi.sh" all
# or individually: lint | stub | small | img | img128 | icarus | release
# D=128 full-image release run (needs Verification_model/img_d128_* golden):
bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Simulation/axi/run_axi.sh" img128
```

The script copies all sources into `$TMPDIR/sgm_axi.XXXXXX` and builds there
(the repository path contains spaces), copies the golden hex files into the
scratch dir, and runs:

* `lint`   : `verilator --lint-only -Wall --top-module sgm_top` on the AXI/top
             RTL + stub (strict, must be warning-free), plus an informational
             `-Wno-fatal` lint with the real datapath files.
* `stub`   : 32x12 build with `Bench/axi/sgm_datapath_stub.sv`; full protocol,
             error, framing and stub-transform data suite.
* `small`  : real `sgm_datapath`, 32x12 D=32; protocol tests + golden
             `small_pix.hex` / `small_exp_out.hex` (concurrent and sequential
             write-then-read flows).
* `img`    : real `sgm_datapath`, 640x480 D=32; protocol tests + golden
             `img_pix.hex` / `img_exp_out.hex`.
* `img128` : real `sgm_datapath`, 640x480 **D=128** (`-GMAX_MATCH_DEPTH_WIDTH=7`),
             raw gray bitmap input via AXI4-Full; protocol tests + golden
             `img_d128_pix.hex` / `img_d128_exp_out.hex` (generated with
             `matlab -batch "cd('Verification_model'); run_golden_d128"`).
* `release`: `all` plus `img128`.
* `icarus` : `iverilog -g2012` 4-state smoke test with the real datapath
             (checks that no top-level output is X/Z after reset and during
             AXI4-Lite traffic / START / ABORT).

`KEEP_WORK=1` keeps the scratch build directory; `BUILD_ONLY=1` skips runs.
The BFM receives `-DSGM_IMG_W`, `-DSGM_IMG_H`, `-DSGM_MAX_DEPTH_W` so its CSR
CAP0/CAP1 checks follow the build parameters.

## RTL implementation summary

### AXI4-Lite CSR slave (`sgm_axil_slave.sv`)

* Offsets: `0x00 CTRL`, `0x04 STATUS`, `0x08 CONF_THRESH`, `0x0C BACKEND_CFG`,
  `0x10 FILL_MAX_DIST`, `0x14 FRAME_COUNT`, `0x18 CAP0`, `0x1C CAP1`,
  `0x20 CAP2`, `0x24 ERR_INFO` (constants identical to `sgm_pkg.sv`).
* 4-byte aligned; `WSTRB` honored per byte for RW registers
  (`CONF_THRESH`/`BACKEND_CFG` byte 0, `FILL_MAX_DIST` bytes 0..1).
* AW and W are captured independently (either order, simultaneous allowed) and
  committed together once both are present; single outstanding transaction.
* `CTRL` is W1S and reads 0; pulses to the frame controller are self-clearing.
  If several bits are written together the priority is
  `SOFT_RESET > ABORT > START`.
* `STATUS`: bit0 BUSY (RO, = datapath busy), bits [5:1] sticky:
  DONE, ERR_PROTOCOL, ERR_OVERFLOW, ERR_UNDERFLOW, ERR_FRAME_ABORT.
  W1C via byte 0; a hardware set in the same cycle dominates the software W1C.
* `FRAME_COUNT` increments on every `done_set` pulse (32-bit wrap).
* `CAP0 = {IMG_HEIGHT, IMG_WIDTH}`, `CAP1 = {0x01, 0x00, SUB_FRAC_BITS=4,
  MAX_MATCH_DEPTH_WIDTH}`, `CAP2 = {16'b0, AXI_ID_WIDTH, AXI_DATA_WIDTH/8}`.
* Writes to RO registers are ignored with `OKAY`.  Unaligned addresses and
  offsets above `0x24` (including `0x28..0xFC`) return `SLVERR`, read data 0,
  writes ignored (per docs/INTERFACES.md section 3; SPEC 3.5 allows either).
* Reset defaults: `CONF_THRESH = CONF_THRESH_DEFAULT`, `BACKEND_CFG = 0x3`,
  `FILL_MAX_DIST = 0`, `FRAME_COUNT = 0`, `STATUS = 0`.

### AXI4-Full data slave (`sgm_axi_slave.sv`)

* Windows: INPUT `0x0100_0000..0x01FF_FFFF` (write only), OUTPUT
  `0x0200_0000..0x02FF_FFFF` (read only).  Offsets inside a window are ignored:
  beats stream in order (1 pixel/beat input `[15:0] = {right, left}`, 64-bit
  output passed through), only the whole-burst window bounds are checked.
* Legality (write and read): `INCR`, `SIZE=3`, 8-byte aligned, `LEN 0..255`,
  `LOCK=0`, burst end `addr + (LEN+1)*8 <= window_end`; WSTRB must be `0xFF`
  per beat.  Violations return `SLVERR` for the burst; wrong direction or
  unmapped addresses too.  CACHE/PROT/QOS/REGION are ignored.
* Buffers: W frontend FIFO 256 x 25-bit `{wlast,wstrb,wdata[15:0]}` (W may run
  ahead of AW), input pixel FIFO 256 x 16-bit, output FIFO 128 x 64-bit.
  Full-chain backpressure: output FIFO full -> datapath stalls -> input FIFO
  full -> write engine stops popping W -> W FIFO full -> `WREADY=0`.
* One write burst and one read burst in flight; `AWREADY/ARREADY` apply
  backpressure until the previous burst/B/read completes.  `BID/RID` echo the
  ID; one `B` per write burst after its WLAST; reads return exactly `ARLEN+1`
  beats with `RLAST` on the last beat.  VALID/payload are held while stalled.
* Write errors always consume W beats up to WLAST before returning `B`, so the
  W stream stays aligned even for illegal AWs / WLAST errors.  Once a beat of
  a burst fails, the remainder of that burst is discarded; beats accepted
  before the error stay in the input FIFO.  Early WLAST / missing WLAST at the
  expected final beat / late WLAST (extra beats) all end in `SLVERR` +
  `ERR_PROTOCOL` after draining to WLAST.
* Frame-level checks come from the top frame controller:
  - INPUT write when `!frame_open` (not started / frame finished) -> all beats
    of the burst dropped, `SLVERR`, `ERR_PROTOCOL`.
  - legal input beats beyond `W*H` (budget exhausted, or a burst that crosses
    the budget) -> legal prefix beats are accepted, overflow beats dropped,
    whole burst `SLVERR`, `ERR_OVERFLOW`.
  - OUTPUT read when no frame / beyond `W*H` -> beats beyond the remaining
    budget (or all beats when none) return `SLVERR`, `ERR_UNDERFLOW`; the legal
    prefix beats return data with `OKAY`.
* Flush handshake for ABORT/SOFT_RESET (top pulses `flush_req`):
  in-flight write burst is terminated (remaining W drained to WLAST, `B=SLVERR`),
  in-flight read burst finishes with `RLAST` (already accepted beat keeps its
  response, remaining beats become `SLVERR`), then input/output FIFOs are
  cleared and `flush_done` pulses.  The W frontend FIFO is intentionally not
  cleared: W-before-AW beats already accepted stay paired with their AW and
  are terminated with `SLVERR` after the flush, so an in-flight W-first burst
  never loses beats or deadlocks.  A master must not abandon W-only beats
  across a soft reset (no AW ever presented) - see limitations.

### Frame controller (`sgm_top.sv`)

* Top-owned `frame_inflight_q` is set when `START` is accepted and stays 1
  until the W*H-th (last) output beat is accepted on the AXI R channel
  (`out_beat_take && (out_count+1 == W*H)`).  `STATUS.BUSY` mirrors this state,
  so BUSY is 1 from START through the final R handshake and clears at the same
  edge as DONE is set.  The datapath's early `done` pulse and `busy` are NOT
  used for DONE/BUSY (datapath.done is ignored as an internal notification;
  datapath.busy is only used as extra protection for ABORT detection).
* `START` is accepted only when no frame is in flight and no flush is pending
  (`!frame_inflight_q && !flush_pending_q`).  Otherwise the write is rejected
  (`ERR_PROTOCOL`, `ERR_INFO` code 0xA).  START-while-busy and new-frame
  acceptance therefore use the same state as STATUS.BUSY: a new START is never
  accepted while outputs of the previous frame are still unread.
* Input beats accepted only while a frame is in flight (from START acceptance
  until the final output beat is accepted); exactly `W*H` per frame, counted
  on accepted input beats.  After W*H inputs, further input writes are
  overflow errors (`ERR_OVERFLOW`) for as long as the frame is still in flight.
  Output beats counted when an `OKAY` R beat is accepted; the read budget is
  `W*H` per frame and stays open until all outputs are read.
* `DONE` (W1C) is set and `FRAME_COUNT` increments at the exact clock edge
  where the last output beat is accepted on R (same edge that clears BUSY).
  Before that handshake DONE remains 0 and BUSY remains 1, even if the
  datapath has already pulsed `done` / dropped `busy`.
* Configuration is passed straight to `sgm_datapath`, which samples it at
  `START`; writes during BUSY therefore only affect the next frame (verified by
  the stub frame-2 test and the golden runs).
* `ABORT`: if a frame was in flight (or datapath still busy), clears frame
  state, sets `ERR_FRAME_ABORT`, pulses datapath abort and flushes the AXI
  frontend; when completely idle it is a no-op (no error bit).
* `SOFT_RESET`: same reset/flush of datapath, frame state and frontend FIFOs,
  clears the sticky STATUS bits (DONE/errors) but retains the configuration
  registers and `FRAME_COUNT`.
* `ERR_INFO[31:28]` = error code (`1` unmapped, `2` wrong direction,
  `3` size/burst/lock/alignment, `4` burst crosses window, `5` WSTRB,
  `6` WLAST/WLEN mismatch, `7` write before START, `8` overflow,
  `9` underflow, `A` START while busy), `[27]` = 1 for write / 0 for read,
  `[23:0]` = low address bits (`0` for START-while-busy).  Last error wins.

## BFM / test suite

`Bench/axi/axi_bfm.cpp` is a deterministic, single-threaded coroutine
scheduler (one scheduling round = one clock cycle, using `ucontext`).  Separate
AXI4-Full write, AXI4-Full read and AXI4-Lite driver coroutines consume command
queues, so writes and reads overlap and every channel can be randomized:

* pipelined write master: up to 8 bursts queued; AW presented in order and held
  until `AWREADY`; W stream sends beats in burst order and may run ahead of AW
  (W-before-AW); random `AWLEN` 0..255, random per-burst delays/gaps; WLAST can
  be early/late or WSTRB corrupted for error injection; `BREADY` randomized.
* pipelined read master: next AR is presented immediately after the previous AR
  handshake and held until `ARREADY` (exercises single-outstanding ARREADY
  backpressure); random `ARLEN`, AR delay, and per-beat `RREADY` randomization.
* AXI4-Lite master: AW/W independently delayed (either order), randomized
  `BREADY`/`RREADY`, byte strobes.
* Protocol monitor (runs every cycle): VALID/payload hold on both master and
  slave side for B/R and AXI-Lite B/R; B only after AW + WLAST, one B per AW,
  `BID==AWID`; `RID==ARID`, exactly `ARLEN+1` beats, `RLAST` only at the last
  beat; AXI-Lite B only after AW+W, R only after AR; responses only OKAY/SLVERR.
  The build uses Verilator `--x-initial unique --x-assign unique`; 4-state X
  checking is done by the Icarus smoke test.

Test scenarios:

1. AXI4-Lite: reset defaults (CTRL/STATUS/CONF_THRESH/BACKEND_CFG/
   FILL_MAX_DIST/FRAME_COUNT/CAP0/1/2/ERR_INFO), RW + byte WSTRB, 8-bit/4-bit/
   12-bit masking, RO writes ignored OKAY, reserved CTRL bits no pulse,
   unaligned and unmapped SLVERR (reads 0, writes ignored), W-before-AW and
   AW-before-W, randomized BREADY/RREADY.
2. START/ABORT/SOFT_RESET: write-before-START (SLVERR+ERR_PROTOCOL), read
   before START (all SLVERR+ERR_UNDERFLOW), START -> BUSY, START while busy
   (ERR_PROTOCOL+ERR_INFO 0xA), W1C, ABORT active frame (ERR_FRAME_ABORT, no
   DONE, FRAME_COUNT unchanged), ABORT idle no-op, SOFT_RESET (status cleared,
   config + FRAME_COUNT retained, START works afterwards).
3. Illegal AXI4-Full bursts: write to OUTPUT, unmapped write/read, unaligned,
   SIZE=2, FIXED/WRAP, LOCK=1, burst crossing the window end, W-before-AW with
   an illegal AW; each checked for `SLVERR`, correct ID, error flags, and
   stream alignment afterwards.
4. WSTRB error during an active frame -> SLVERR + ERR_PROTOCOL, then ABORT.
5. Early WLAST (fewer beats than AWLEN), late WLAST (extra beats), and idle
   W-before-AW write; alignment verified by the following frame tests.
6. Stub frames (32x12): 4 full frames - W-before-AW bursts, random backpressure;
   config-sampling test (CSR overwritten during BUSY must not affect current
   frame); heavy backpressure with 256-beat bursts; strictly sequential
   write-all-then-read-all.  All words compared with the stub transform.
7. Overflow/underflow: extra input burst while busy (BRESP SLVERR,
   ERR_OVERFLOW, frame still busy); partial over-read burst (2 OKAY + 2 SLVERR,
   ERR_UNDERFLOW); read with zero budget (all SLVERR); output order/data intact
   and frame completes afterwards.
8. In-flight SOFT_RESET during a gapped write burst (B SLVERR termination,
   flush, recovery frame), in-flight ABORT during a slow read burst (RLAST
   termination, some SLVERR beats, recovery frame).
9. DONE/BUSY/FRAME_COUNT timing (small configuration, stub and real datapath):
   START -> write all W*H inputs -> read W*H-1 outputs -> check STATUS
   BUSY=1/DONE=0/FRAME_COUNT unchanged -> present the final output beat with
   RREADY forced low (RVALID/RDATA held, monitor checks stability) and verify
   BUSY is still 1, DONE is still 0, FRAME_COUNT is unchanged, and a new START
   is rejected with ERR_PROTOCOL -> release RREADY so the last beat is
   accepted -> check STATUS DONE=1, BUSY=0, FRAME_COUNT+1 and RRESP=OKAY ->
   W1C DONE returns STATUS to 0.  This explicitly verifies that datapath.done
   arriving before the last R handshake does not set DONE or clear BUSY.
10. Real datapath golden data: `small` (32x12, 384 pixels), `small_sequential`
   (384), `img` (640x480, D=32, 307,200 pixels), and `img128` (640x480,
   D=128, 307,200 pixels, raw gray bitmap) compared against
   `Verification_model/*_exp_out.hex` with SPEC 5.3 metrics.  Both full-image
   runs print the frame cycle count (`START` write -> golden compare).

## Results (last `all` run, `Simulation/axi/logs/run_axi_all.log`)

* Lint AXI/top + stub: PASS (0 warnings with `-Wall`).
* Stub suite: PASS, 359 checks, 0 failures, 9838 cycles.
* Real datapath small: `pixels=384 exact_word_mismatch=0`;
  `disp_int/confidence/valid_raw/valid_filled` mismatches 0;
  `disp_sub MAE=0 max=0`; `disp_final MAE=0 max=0`; PASS (277 checks, 7071
  cycles, includes the DONE/BUSY timing test; frame 1,959 cycles, 5.1016
  cycles/pixel, new 3x3 fill pipeline adds startup/drain latency).
  `small_sequential`: identical 0-mismatch result; frame 1,929 cycles; PASS.
* Real datapath img: `pixels=307200 exact_word_mismatch=0`;
  `disp_int/confidence/valid_raw/valid_filled` mismatches 0;
  `disp_sub MAE=0 max=0`; `disp_final MAE=0 max=0` (0/307,200 mismatches,
  including the frame-end pixel); PASS (222 checks, 1,237,239 cycles;
  frame 1,236,080 cycles = 4.0237 cycles/pixel).
* Real datapath img128 (`bash run_axi.sh img128`, log
  `Simulation/axi/logs/run_axi_d128.log`): `pixels=307200
  exact_word_mismatch=0`; all fields 0 mismatches; `disp_sub` / `disp_final`
  MAE=0 max=0 LSB; frame 1,236,080 cycles = 4.0237 cycles/pixel; PASS
  (222 checks, 1,237,239 cycles).  Release report:
  `docs/RELEASE_REPORT_D128.md`.
* Icarus 4-state smoke with real datapath: 13 checks, 0 errors, 0 X events; PASS.
* Coverage counters from the log show heavy backpressure was exercised:
  img run `aw_stall=1,201,086`, `w_stall=915,548`, `ar_stall=1,234,131`
  (pipelined AW/W/AR stalled by the DUT); stub run `r_stall=2,945`,
  `b_stall=27` (master RREADY/BREADY stalls while RVALID/BVALID held).
* Whole `all` run (lint + stub + small + img + Icarus): ~25 s wall clock.

## Known limitations / notes

* `DONE`/`FRAME_COUNT`/`BUSY` follow SPEC 3.5 literally now: DONE is set and
  FRAME_COUNT incremented only when the last output beat is accepted on R, and
  BUSY stays 1 from START until that same edge.  The datapath's early `done`
  pulse is ignored by the top's CSR timing.  Note that for frames whose output
  is fully produced before the master starts reading, BUSY remains 1 while the
  master drains the output FIFO, so the master must read all W*H outputs to
  finish the frame (as expected from the streaming-window architecture).
* W frontend FIFO is retained across a flush; a master that sends pre-reset W
  beats with no AW and then abandons them (instead of completing the burst)
  would leave stale beats.  A compliant master always pairs W with an AW.
* A burst whose last W beat never asserts WLAST is drained indefinitely (the
  DUT waits for WLAST after the expected beat count); this is a master
  protocol violation.  Early and late WLAST are handled and tested.
* Because the W FIFO depth (256) equals the maximum legal burst length,
  `WREADY` does not drop for a single legal burst; it does drop when multiple
  bursts' W beats are pipelined while AW is backpressured (img coverage).
* Sequential write-all-then-read-all works only when the frame fits in the
  buffering + in-flight datapath consumption (32x12 verified).  Large frames
  require reading concurrently while writing/processing, as intended by the
  streaming-window architecture.
* Verilator is 2-state; "no X" is covered by the 4-state Icarus smoke test and
  by `--x-initial unique --x-assign unique` in the Verilator builds.
* `ERR_INFO` is a debug aid with the format above (SPEC marks it optional).
