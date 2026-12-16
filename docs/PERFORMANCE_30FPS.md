# 30 fps performance closure on PG2L50H (640x480, D = 32)

## Objective and result

The previous deployment closed the AXI bus at 100 MHz but left the SGM core
clock at 10 MHz.  Its estimated `sgm_clk` Fmax was 11.39 MHz, so a full
640x480 frame took 2,165,622 cycles (7.05 cycles/pixel including start-up) and
the accelerator was far from real-time.

This iteration closes the default 640x480, D = 32 deployment at:

| Metric | Before | After |
|---|---:|---:|
| `sgm_clk` constraint | 100.0 ns (10 MHz) | **16.0 ns (62.5 MHz)** |
| `sgm_clk` estimated Fmax | 11.3869 MHz | **72.0669 MHz** |
| SGM slow setup WNS | +12.180 ns | **+2.124 ns** |
| SGM slow hold WHS | +0.216 ns | **+0.241 ns** |
| Full-frame datapath cycles (640x480, D=32) | 2,165,622 | **1,853,408** |
| Cycles/pixel including start-up | 7.0496 | **6.0332** |
| Frame period at the timing-closed clock | 216.56 ms @ 10 MHz | **29.65 ms @ 62.5 MHz** |
| Frame rate at the timing-closed clock | 4.62 fps | **33.72 fps** |

The datapath cycle count includes the census front end, SGM core, FPGA
backend, start-up fill and 307,200 accepted output words.  At the PDS
estimated Fmax of 72.07 MHz the same measured frame is 25.72 ms (38.88 fps);
62.5 MHz is the frequency actually guaranteed by the closed constraint
(+2.124 ns setup slack, zero failing endpoints at slow and fast corners).
The core itself is exactly 6.0000 cycles/pixel; the complete streaming
datapath adds only 10,208 cycles (0.55%) of pipeline fill/drain latency over
the theoretical `640*480*6 = 1,843,200` cycles.

`aclk` remains closed at 100 MHz: estimated Fmax 113.4301 MHz, slow setup WNS
+1.184 ns, slow hold WHS +0.257 ns, zero failing endpoints.  The two clocks
remain asynchronous clock groups.

## Where the time went

The baseline PDS SGM critical path was 72 logic levels (~87.8 ns): a serial
32-entry minimum reduction inside `trans_vec`, followed by the path and sum
adders.  The same style of serial loop was also present in the WTA, in the
24-bit popcount and in the backend's confidence/sub-pixel pre-computation.
Separately, the FPGA backend ran five serial row sweeps plus an emitter that
took about three cycles per output pixel, so the backend alone measured
7.02 cycles/pixel.

### SGM core (`RTL/sgm_core.sv`)

- Six registered states per pixel:
  `WAIT -> READ -> TR -> LR -> SUM -> WTA`.
- All 32-entry reductions are explicit balanced trees instead of serial
  loops: 24-bit popcount (5 adder levels), WTA (log-depth tree with
  smallest-disparity tie-break), and the four Lr minima.
- The 32-way previous-vector minimum is removed from the horizontal feedback
  loop.  Each stored `{Lr}` row-buffer word carries its own `pmin`
  (RAM width 224 -> 231 bits for D=32); the horizontal `pmin` is carried in a
  register.  `TR` only normalizes `q[d] = prev[d] - pmin`, `LR` builds the
  two-level four-way transition min plus cost, `SUM` forms `Ssum` with two
  balanced adder levels, and `WTA` finishes the final three levels of the
  pmin/WTA trees in parallel.
- All four paths remain bit-exact: D=32 small/full-image vectors are
  384/384 and 307,200/307,200 exact; D=64 and D=128 small vectors are also
  exact.

### FPGA backend (`RTL/sgm_backend_fpga.sv`)

- Pass 1, pass 2 + merged forward-left scan, and backward scan are the only
  remaining row sweeps.  The old separate `S_FW` sweep is gone.
- The output emitter is now independent: the backward scan writes a two-row
  ping-pong ring (two 1024x58 `sgm_pango_ram` instances) and the emitter
  drains it at one pixel/cycle into a 4-entry register FIFO.  The fill engine
  stalls in `S_BWW` if the emitter has not freed the target bank, so
  backpressure cannot overwrite unread output.
- The combinational `div_u24` was replaced by an exact pipelined restoring
  divider (9 quotient bits for the default Q12.4 format, one bit per
  registered stage, shared by pass 1/pass 2/linear fallback).  The 16x12
  linear-fallback multipliers are registered on both sides and are not on
  the default path.
- Input pre-computation is a registered pipeline: balanced second-min tree,
  confidence, parabola denominator/numerator, rounding, clamp and raw-RAM
  commit.  `rows_written` counts committed rows so pass 1 never reads a row
  whose pixels are still in the pipeline.
- Standalone backend throughput measured 3.0719 cycles/pixel (943,687 cycles
  for 640x480), down from 7.02.  Seven configurations (default, fill off,
  subpix off, linear fallback, fill_max_dist, and two backpressure stress
  variants) matched the behavioural reference bit-for-bit on 16x8, 64x24 and
  640x480 random frames, with zero data instability during stalls.

### Shared FPGA implementation

- The extra output row and the wider row-buffer words raise DRM usage to
  57.5/85 = 67.65%, still below the 70% limit.  LUT 13,787/35,800 = 38.51%,
  FF 7,541/71,600 = 10.53%, APM 2/120, IO 92/250.
- The final FDC (`pango/constraint/sgm_axil_62m5.fdc`) keeps `aclk` at
  10 ns / 100 MHz, sets `sgm_clk` to 16 ns / 62.5 MHz and declares the clocks
  asynchronous.  The AXI I/O delays are unchanged from the 100 MHz closure.

## Verification summary

1. `Bench/fpga/run_fpga_datapath.sh` (FPGA census + FPGA backend + optimized
   core, Verilator):
   - 32x12 small golden: **384/384 exact, 0 errors, PASS**;
   - 640x480 full image golden: **307,200/307,200 exact, 0 errors, PASS**;
   - full-image start-to-last-output **1,853,408 cycles = 6.0332 cyc/pixel**.
   Logs: `Bench/fpga/logs/fpga_datapath_small.log` and
   `Bench/fpga/logs/fpga_datapath_img.log`.
2. `Bench/datapath/run_all.sh` (behavioural datapath, 37 cases including
   stress, abort/restart, all configuration switches, D=64/128 and legacy
   wrappers): **PASS=37 FAIL=0**.  Logs in `Bench/datapath/logs/`.
3. `Bench/fpga/tb_backend_compare.sv` / extended backend bench: bit-exact on
   seven configurations for 16x8, 64x24 and 640x480 (see backend section).
4. `Bench/fpga/tb_axil_top.sv` with final clocks (100 MHz AXI, 62.5 MHz
   SGM): 384/384 golden words exact, `errors=0`, PASS.  Log:
   `Bench/fpga/logs/tb_axil_dualclock.log`.
5. End-to-end `Bench/fpga/tb_axil_stream.sv` with the final clocks: the
   compact AXI4-Lite deployment top streams all 307,200 input pixels and
   drains all 307,200 output words concurrently; START -> last output word =
   **2,981,096 AXI clocks at 100 MHz = 29.81 ms = 33.54 fps**, DONE sticky
   status set, PASS.  Log: `Bench/fpga/logs/tb_axil_stream.log`.
6. `Simulation/axi/run_axi.sh small` and `img` (main `sgm_top` AXI4-Full +
   AXI4-Lite with real datapath) with the optimized core: both PASS, 0
   failures, 307,200/307,200 golden words exact; logs updated under
   `Bench/fpga/logs/axi_*_dualclock.log`.
7. PDS 2022.2-SP6.4 place-and-route on PG2L50H-FBG484 speed -5:
   `Design Summary : All Constraints Met.`, no violated endpoints, slow/fast
   setup/hold/recovery/removal all clean.  Final reports are mirrored in
   `pango/eda/`.

## Rate calculation

```
frame_cycles = 1,853,408   (measured, 640x480, D=32, full streaming datapath)
frame_time   = 1,853,408 / 62,500,000 = 0.0296545 s = 29.65 ms
frame_rate   = 62,500,000 / 1,853,408 = 33.72 fps   (> 30 fps)
core-only    : 6.0000 cycles/pixel -> 33.91 fps at 62.5 MHz
```

The 30 fps target is met at a timing-closed 62.5 MHz SGM clock with the
compatibility default configuration (sub-pixel + two-pass 3x3 fill + nearest
residual fallback, threshold 8, no median).  The compact deployment top's
AXI4-Lite streaming path was measured end-to-end at **33.54 fps** (29.81 ms
for START -> last output word, 100 MHz AXI, 62.5 MHz SGM) when the master
streams DATA_IN writes and DATA_OUT_LO/HI reads concurrently; software must
stream the registers rather than polling STATUS once per word.
