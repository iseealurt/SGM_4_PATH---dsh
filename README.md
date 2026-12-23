# SGM 4-Path Stereo Disparity Accelerator (SystemVerilog, AXI4-Full)

**English** | [简体中文](README.zh-CN.md)

A **SystemVerilog** implementation of a 4-path Semi-Global Matching (SGM) stereo
disparity accelerator with an on-chip 5×5 census front end, a post-processing
backend (winner-margin confidence, parabolic sub-pixel interpolation, hole
filling and an optional 3×3 median filter), and standard **AXI4-Full** data /
**AXI4-Lite** control slave interfaces for DMA-driven SoC integration.

The design takes a raw 8-bit grayscale stereo pair from a DMA, computes the
census transform and the disparity map on chip, and streams 64-bit packed result
words back to memory. It targets 640×480 with 32 disparity levels, is written
entirely in behavioural RTL without vendor IP, and ships with a bit-exact MATLAB
golden model.

**Headline result:** on a full 640×480 real-image frame (`D = 32`), every stage
of the RTL — census, integer WTA disparity, confidence, sub-pixel disparity and
hole-filled disparity — is **bit-exact with MATLAB on all 307,200 / 307,200
pixels (0 mismatches)**, including the frame-end pixel that the old Verilog-2001
prototype got wrong.

**30 fps performance closure (PG2L50H-FBG484, speed -5):** the SGM core and
FPGA backend were re-architected for throughput and timing closure.  The
default 640x480, D=32 full streaming datapath (FPGA census + FPGA backend +
core) now takes **1,853,408 cycles = 6.0332 cycles/pixel = 29.65 ms = 33.72 fps**
at a timing-closed **62.5 MHz** `sgm_clk`; PDS reports **All Constraints Met**
with estimated `sgm_clk` Fmax **72.07 MHz** and the AXI bus still closed at
100 MHz.  The compact deployment top was also measured end-to-end with a
streaming AXI-Lite master: **29.81 ms / 33.54 fps** at 100 MHz AXI / 62.5 MHz
SGM.  Details: [`docs/PERFORMANCE_30FPS.md`](docs/PERFORMANCE_30FPS.md) and
[`pango/README.md`](pango/README.md).

**2026-12-17 optimization update (D=64 deployment):** the row buffers in
`sgm_core` now store normalised q values saturated at P2 (5 bits/entry), which
makes D=64 fit on the PG2L50H (PDS total DRM 72.5/85).  The update also fixes
the left-border/confidence semantics, retimes the pmin tree and pipelines
non-streaming AXI-Lite control reads.  The 640x480 D=64 FPGA datapath remains
bit-exact with MATLAB on 307,200/307,200 pixels at **1,853,416 cycles =
6.0333 cycles/pixel = 33.72 fps** (62.5 MHz); AXI-Lite streaming is **33.54 fps**.
On the Middlebury 2014 Adirondack ground truth, final `|err|>2 px` drops from
37.66% to **11.01%** and high-confidence errors from 27.93% to **6.89%**.
See [`docs/OPTIMIZATION_2026-12-17_D64.md`](docs/OPTIMIZATION_2026-12-17_D64.md).

**2026-12-21 tool migration rebuild:** the unchanged D=64 RTL was rebuilt end to end
with **Pango Design Suite 2025.2-ads (build 211867)**.  The final PnR/timing report
is **All Constraints Met** (`aclk` 100 MHz, estimated 107.5038 MHz, WNS +0.698 ns;
`sgm_clk` 62.5 MHz, estimated 65.4236 MHz, WNS +0.715 ns; zero failing endpoints),
with 23,082 LUTs, 10,960 FFs and 72.5 equivalent DRM36K blocks, and a fresh bitstream,
post-fit netlist/SDF and power report.  PDS 2025.2 requires explicit I/O constraints
for bitstream generation; the pin file added here freezes the 2022.2 tool's
auto-selected locations and is **not a board-validated pinout** (see
[`docs/PDS_2025_2_REBUILD.md`](docs/PDS_2025_2_REBUILD.md)).

Specification and design records:

- [`docs/SPEC_backend_axi_sv.md`](docs/SPEC_backend_axi_sv.md) — confirmed
  specification (backend algorithms, AXI protocol, SV migration, acceptance
  criteria);
- [`docs/INTERFACES.md`](docs/INTERFACES.md) — frozen interface contract used to
  build the design in parallel;
- [`docs/IMPLEMENTATION_REPORT.md`](docs/IMPLEMENTATION_REPORT.md) — final
  implementation and verification report;
- [`docs/PERFORMANCE_30FPS.md`](docs/PERFORMANCE_30FPS.md) — PG2L50H 30 fps
  throughput/timing closure report (core + FPGA backend optimization);
- [`docs/OPTIMIZATION_2026-12-17_D64.md`](docs/OPTIMIZATION_2026-12-17_D64.md)
  — D=64 compressed-q deployment, confidence/border fixes and timing closure;
- [`docs/DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md`](docs/DIAGNOSIS_HIGH_CONFIDENCE_ERRORS.md)
  — high-confidence error root-cause analysis with Middlebury GT evidence;
- [`docs/RELEASE_REPORT_D128.md`](docs/RELEASE_REPORT_D128.md) — D=128 full-image
  raw-bitmap Verilator release report;
- [`Update-disparity/`](Update-disparity/) — old (unoptimized) vs new (optimized)
  disparity comparison figure and generation script;
- [`Bench/axi/README.md`](Bench/axi/README.md) and
  [`Bench/datapath/REPORT.md`](Bench/datapath/REPORT.md) — detailed per-module
  test reports;
- [`Verification_model/README_backend.md`](Verification_model/README_backend.md)
  — MATLAB golden-model notes.

---

## Features

- **On-chip census front end** — a 5×5 census transform per camera from raw
  8-bit grayscale, strict `>` comparison, bit order `bit23 = p11 … bit0 = p55`
  (centre excluded), outer two rows/columns forced to zero, matching MATLAB
  bit-for-bit.
- **4-path SGM + WTA** — paths left, up-left, up and up-right with `P1 = 3`,
  `P2 = 24`; smallest-disparity tie break. The new SV core uses three independent
  dual-port row-buffer RAMs and a six-state balanced-tree pipeline
  (6 cycles/pixel; stored `pmin` per row-buffer word), and has valid/ready
  backpressure through every stage.
- **Backend (new)** —
  - winner-margin confidence: `clamp(second_min − best, 0, 255)`, default
    threshold 8, runtime programmable;
  - sub-pixel parabola fit on `Ssum[d*−1], Ssum[d*], Ssum[d*+1]`, **Q12.4**
    (16-bit, 1/16-pixel) with exact integer rounding;
  - hole filling: **two synchronous 3×3 distance-weighted interpolation passes**
    (orthogonal weight 2, diagonal weight 1, kernel `[[1,2,1],[2,0,2],[1,2,1]]`)
    followed by an in-row bidirectional nearest/linear fallback for residual
    holes (fallback mode and max search distance are programmable);
  - optional 3×3 median filter over valid filled neighbours (off by default).
- **AXI4-Full slave (64-bit data)** — 16 MB input/output streaming windows,
  INCR bursts up to 256 beats, W-before-AW support, full backpressure, strict
  error responses (`SLVERR`) for illegal accesses.
- **AXI4-Lite slave (32-bit)** — CSR block for frame control, backend
  configuration, status/errors, frame counter and capability registers.
- **Bit-exact MATLAB golden model** — integer-exact implementation of all four
  stages, independent verification script and reproducible hex vectors for the
  small 32×12 configuration and the 640×480 real image.
- **SystemVerilog migration** — all RTL is now `.sv`; legacy modules
  (`sgm_new_4`, `sgm_new_3`, `sgm_new_5`) keep their old ports as compatibility
  wrappers, and the previously missing FIFO black boxes are implemented in SV so
  the whole repository compiles standalone.
- **Thorough regression** — waveform-free Verilator BFM for AXI4-Full/Lite
  protocol plus data checks, randomized backpressure stress, a 37-test datapath
  suite, Icarus Verilog 4-state smoke tests, and all legacy regressions passing.

---

## Architecture

```
                +------------------------- sgm_top.sv --------------------------+
 AXI4-Lite      |  sgm_axil_slave.sv                                            |
 slave (32-bit) |   CTRL / STATUS / CONF_THRESH / BACKEND_CFG / ...             |
      =========>|   START -> frame_open, BUSY/DONE, FRAME_COUNT                 |
                |                                                               |
 AXI4-Full      |  sgm_axi_slave.sv                                             |
 slave (64-bit) |   AW/W/B/AR/R protocol, INPUT/OUTPUT streaming windows,       |
   INPUT  window|   input/output FIFOs, W-before-AW, overflow/underflow checks    |
   OUTPUT window|          | raw gray pair (16 bit/beat)        ^ 64-bit result   |
                |          v                                    |               |
                |  +---------------------------- sgm_datapath.sv ------------+   |
                |  | census_5x5_stream (left / right cameras)                |   |
                |  |        | 24-bit census pair (valid/ready)              |   |
                |  |        v                                                |   |
                |  | sgm_core.sv : 4-path SGM + WTA (6 cycles/pixel)         |   |
                |  |        | out_disp (d*) + full Ssum vector              |   |
                |  |        v                                                |   |
                |  | sgm_backend.sv : confidence -> sub-pixel -> fill        |   |
                |  |        | (optional 3x3 median) -> 64-bit packed word    |   |
                |  +--------|------------------------------------------------+   |
                +-----------|----------------------------------------------------+
                            v  out_valid/out_ready, W*H words per frame
```

- **Data plane** is streaming: no full-frame BRAM. The DMA writes W×H raw gray
  pair beats into the INPUT window while the pipeline consumes them, and reads
  W×H result beats from the OUTPUT window; all internal stages are valid/ready
  lossless with backpressure.
- **Control plane** is a separate AXI4-Lite slave. `START` arms one frame;
  `STATUS.BUSY` stays high from `START` until the last result beat is accepted on
  the AXI read channel, when `STATUS.DONE` is set and `FRAME_COUNT` increments.
- **One frame in flight**: the next frame starts only after the previous frame's
  W×H output beats have been read (or after `ABORT` / `SOFT_RESET`).

---

## Repository layout

```
RTL/                         SystemVerilog sources (all synthesizable, no vendor IP)
  sgm_top.sv                 AXI4-Full + AXI4-Lite top, frame controller
  sgm_axi_slave.sv           AXI4-Full protocol slave + input/output FIFOs
  sgm_axil_slave.sv          AXI4-Lite CSR slave
  sgm_fifo_axi.sv            synchronous FWFT FIFO used by the AXI front end
  sgm_datapath.sv            census -> core -> backend streaming wrapper
  census_5x5_stream.sv       dual-camera grayscale -> 5x5 census stream
  sgm_core.sv                4-path SGM + WTA core (valid/ready, 6 cycles/pixel)
  sgm_backend.sv             confidence / sub-pixel / hole fill / median / packing
  sgm_pkg.sv                 shared constants and CSR/status bit definitions
  sgm_new_4.sv               legacy-port wrapper (integer disparity) around sgm_core
  sgm_new_3.sv, sgm_new_5.sv legacy compatibility wrappers
  sdp_ram.sv                 simple dual-port RAM
  census_5x5.sv, matrix_5x5.sv, rgb2gray.sv, signal_sync.sv   legacy VESA modules
  sgm_data_engine.sv, VESA_AXI_v_3_0.sv                       legacy camera data engine
  sgm_fifo_legacy.sv         self-written FIFO replacements for the legacy flow

Bench/
  axi/                       Verilator AXI4-Full/Lite BFM, stub, 4-state Icarus smoke
  datapath/                  Verilator datapath/census/wrapper tests + Python ref model
  tb_sgm_new_4_algo.v        legacy algo check (32x12, D=32)
  tb_sgm_new_4_img.v         legacy real-image check (640x480, D=32)
  tb_sgm_new_4.v             legacy control/state-machine regression
  tb_sgm_data_engine_func.v  legacy data-engine check
  tb_rgb2gray.v              legacy RGB-to-gray check
  tb_sgm_data_engine.v       superseded early bench, kept for reference

Simulation/
  axi/run_axi.sh             one-command Verilator AXI4-Full/Lite regression
  run_verilator.sh           legacy image regression with Verilator
  run_iverilog.sh            legacy image regression with Icarus Verilog
  compare_result.py          compare packed/stage hex outputs with MATLAB golden
  compile*.do, run_img_640x480.do, run_sim.bat   ModelSim scripts (updated to .sv)
  verilator/sim_main.cpp     legacy Verilator C++ top
  verify_outputs.py          legacy numeric cross-check

Verification_model/          MATLAB golden model and generated vectors
  sgm_img_flow.m             real-image flow (census + SGM + backend + hex)
  small_flow.m               32x12 deterministic gray pair + full reference
  sgm_backend_ref.m          integer-exact backend reference
  sgm_4path_ref.m, sgm_matching_cost_ref.m, census_5x5_ref.m
  sgm_pack_ref.m, write_hex_file.m, backend_stats_text.m
  verify_vectors.m           independent self-check of every vector
  run_golden_all.m           one-command golden regeneration
  run_golden_d128.m          D=128 full-image golden (img_d128_* files)
  small_pix.hex, small_exp_*.hex, img_pix.hex, img_exp_*.hex
  backend_stats.md, README_backend.md, test_*.hex (legacy vectors)

docs/
  SPEC_backend_axi_sv.md     confirmed specification
  INTERFACES.md              frozen interface contract
  IMPLEMENTATION_REPORT.md   implementation + verification report
  RELEASE_REPORT_D128.md     D=128 full-image release report
  BRAM_RESOURCE_ANALYSIS.md  block-RAM / search-range analysis (english)

formal/                      SymbiYosys address-bounds demo (models the legacy
                             shared row-buffer addressing scheme; see notes below)

test_img/                    input stereo pair and recorded reports/images
Update-disparity/            old-vs-new disparity comparison figure + script + README
```

> The large `Verification_model/img_*.hex` and `*.mat` files are generated and
> kept out of git by the existing `.gitignore`; regenerate them with
> `run_golden_all`. The small `small_*.hex` vectors are tracked.

---

## Algorithm

### 1. On-chip 5×5 census

Input is a raw 8-bit grayscale pair (`left_gray`, `right_gray`) at the same pixel
coordinate. For each camera the 5×5 window is taken in row-major order
`p11 … p55`; the centre `p33` is excluded and

```text
bit23 = (p11 > p33), bit22 = (p12 > p33), ..., bit0 = (p55 > p33)
```

The comparison is strict `>`. Pixels in the outer two rows or columns have
`census = 0`. Both cameras are delayed identically and produce exactly W×H
census vectors per frame, including the last two rows/columns (boundary zeros).

### 2. Matching cost and 4-path SGM

- Matching cost: Hamming distance of the two 24-bit census vectors; left-mask
  region `col < d` gets `SGM_INVALID_COST = 48`.
- Paths: `Lr0 = (r,c−1)`, `Lr1 = (r−1,c−1)`, `Lr2 = (r−1,c)`,
  `Lr3 = (r−1,c+1)`; previous vector at a frame boundary is all zeros (`Lr = C`).
- Recurrence: `Lr(p,d) = C(p,d) + min(Lr(prev,d), Lr(prev,d−1)+P1,
  Lr(prev,d+1)+P1, min_k Lr(prev,k)+P2) − min_k Lr(prev,k)`.
- `Ssum = Lr0 + Lr1 + Lr2 + Lr3`; WTA takes `d* = argmin_d Ssum[d]`, ties to the
  **smallest** disparity.

### 3. Confidence (winner margin)

`second = min_{d ≠ d*} Ssum[d]` (counting ties with the winner), so

```text
confidence = clamp(second − best, 0, 255)          (8-bit)
valid_raw  = confidence >= CONF_THRESH             (default 8, CSR programmable)
```

### 4. Sub-pixel interpolation (parabola, Q12.4)

With `c0 = Ssum[d*]`, `c− = Ssum[d*−1]`, `c+ = Ssum[d*+1]`:

```text
den   = 2 * (c− + c+ − 2*c0)                       (>= 0)
num   = (c− − c+) * 2^4
delta = sign(num) * floor((|num| + den/2) / den)   (den even; half away from zero)
delta = clamp(delta, −8, +8)
disp_sub = clamp((d* << 4) + delta, 0, (D−1) << 4) (16-bit unsigned Q12.4)
```

At `d* = 0` or `d* = D−1`, or when `den = 0`, `delta = 0`. With
`SUBPIXEL_EN = 0`, `disp_sub = d* << 4`.

### 5. Hole filling

With `HOLE_FILL_EN = 1`:

1. Start with `cur_val = disp_sub`, `cur_valid = valid_raw`.
2. Run **two globally synchronous 3×3 distance-weighted interpolation passes**.
   In each pass every invalid pixel uses only the previous pass state (not values
   just filled in the same pass). For an invalid pixel, among the 8 neighbours
   with `cur_valid = 1` (outside-frame neighbours ignored), assign weight 2 to
   orthogonal neighbours and weight 1 to diagonal neighbours
   (`[[1,2,1],[2,0,2],[1,2,1]]`, centre excluded). With
   `num = Σ w_i*cur_val_i` and `den = Σ w_i`:

   ```text
   den > 0: next_val = floor((2*num + den) / (2*den))   (round half up, Q12.4)
            next_valid = 1
   den = 0: next_val = 0, next_valid = 0
   ```

   Valid pixels keep their value in every pass.
3. Residual holes still invalid after the two passes fall back to in-row
   bidirectional nearest/linear filling, using the pass-2 `cur_valid/cur_val`
   as the validity definition: `d_L`/`d_R` nearest valid on left/right,
   `FILL_MAX_DIST` limit if nonzero; none → `valid_filled=0, disp_final=0`;
   one side → that side; both sides → nearest (`FILL_MODE=0`, tie → left) or
   linear `floor((v_L*d_R + v_R*d_L + (d_L+d_R)/2) / (d_L+d_R))`
   (`FILL_MODE=1`).

With `HOLE_FILL_EN = 0`, `valid_filled = valid_raw` and `disp_final =
valid_raw ? disp_sub : 0`. In the default real-image runs the two 3×3 passes
fill 150,572 / 137,788 pixels (D=32 / D=128); only 1,361 / 1,377 pixels
(0.4430 % / 0.4482 %) remain for the row fallback.

### 6. Optional 3×3 median (`MEDIAN_EN`, default 0)

For each pixel, collect `disp_final` of the 3×3 neighbours whose
`valid_filled = 1`. Zero candidates → invalid/0; odd count → middle value; even
count → `(a+b+1) >> 1` (round half up). Adds about two rows of buffering/latency.

### 7. Output word format (64-bit, one word per pixel)

| Bits | Field | Meaning |
|---|---|---|
| `[15:0]` | `disp_int` | integer WTA disparity `d*` |
| `[31:16]` | `disp_sub` | sub-pixel disparity Q12.4, before filling |
| `[39:32]` | `confidence` | winner margin, saturated to 255 |
| `[40]` | `valid_raw` | `confidence >= CONF_THRESH` |
| `[41]` | `valid_filled` | valid after fill/median |
| `[47:42]` | reserved | 0 |
| `[63:48]` | `disp_final` | filled (and median-filtered) Q12.4 disparity |

### Default parameters

| Parameter / register | Default | Meaning |
|---|---|---|
| `IMG_WIDTH` / `IMG_HEIGHT` | 640 / 480 | frame size (synthesis-time; readable via CSR) |
| `MAX_MATCH_DEPTH_WIDTH` | 5 | `D = 32` (6 / 7 supported, tested on small frames) |
| `SGM_P1` / `SGM_P2` / `SGM_INVALID_COST` | 3 / 24 / 48 | matching penalties / masked cost |
| `SUB_FRAC_BITS` | 4 | sub-pixel fractional bits (Q12.4) |
| `CONF_THRESH` | 8 | confidence threshold (CSR) |
| `SUBPIXEL_EN` / `HOLE_FILL_EN` / `MEDIAN_EN` | 1 / 1 / 0 | backend enables (CSR `BACKEND_CFG`) |
| `FILL_MODE` / `FILL_MAX_DIST` | 0 / 0 | residual-hole row fallback: nearest (0) / linear (1); search distance 0 = whole row |

---

## AXI4-Full / AXI4-Lite interface

### Ports and clocking

- Single clock `aclk`, active-low reset `aresetn`.
- AXI4-Full slave `s_axi_*`: 64-bit data, 32-bit address, 4-bit ID, standard
  AW/W/B/AR/R signals (`awlock`, `awcache`, `awprot`, `awqos`, `awregion`, etc.
  are present and have standard meanings; unsupported attributes return
  `SLVERR`). `VALID`/`READY` rules, one write burst and one read burst in
  flight, `BID/RID` echo, `RLAST`, one `B` per write burst.
- AXI4-Lite slave `s_axil_*`: 32-bit data, 8-bit address, single-beat CSR
  accesses, byte `WSTRB`, arbitrary `AW`/`W` order.

### AXI4-Full address windows

| Region | Address range | Direction | Content |
|---|---|---|---|
| INPUT | `0x0100_0000 – 0x01FF_FFFF` | write only | gray pair stream, one 64-bit beat per pixel |
| OUTPUT | `0x0200_0000 – 0x02FF_FFFF` | read only | 64-bit result words, one per pixel |

- Only `INCR`, `SIZE = 3` (8 bytes), 8-byte aligned, `LEN = 0..255`, `LOCK = 0`,
  `WSTRB = 0xFF` are accepted; the burst must not cross the window end.
- Address offsets inside a window are ignored; beats are consumed/produced in
  raster order. A frame always consists of exactly W×H input beats and W×H
  output beats, starting at any 8-byte-aligned address in the window. DMA may
  use incrementing addresses and normal 4 KB burst splitting.
- Writes to OUTPUT, reads from INPUT, unmapped addresses, bad attributes,
  wrong-direction/unaligned/oversize transfers: `SLVERR`.
- Input beat: `[7:0] = left gray`, `[15:8] = right gray`, `[63:16]` ignored.
- Output beat: the 64-bit word of section 7.
- W-before-AW is supported by a 256-beat front-end FIFO; output and input FIFOs
  decouple the AXI master from the datapath; WREADY/RVALID backpressure is
  propagated end-to-end without losing or duplicating beats.

### AXI4-Lite CSR map (32-bit, 4-byte aligned)

| Offset | Name | Access | Default | Fields |
|---|---|---|---|---|
| `0x00` | `CTRL` | W1S | 0 | `[0] START` (self-clearing); `[1] SOFT_RESET`; `[2] ABORT` |
| `0x04` | `STATUS` | R/W1C | 0 | `[0] BUSY`; `[1] DONE`; `[2] ERR_PROTOCOL`; `[3] ERR_OVERFLOW`; `[4] ERR_UNDERFLOW`; `[5] ERR_FRAME_ABORT` |
| `0x08` | `CONF_THRESH` | RW | 8 | `[7:0]` confidence threshold |
| `0x0C` | `BACKEND_CFG` | RW | `0x3` | `[0] SUBPIXEL_EN`; `[1] HOLE_FILL_EN`; `[2] MEDIAN_EN`; `[3] FILL_MODE` |
| `0x10` | `FILL_MAX_DIST` | RW | 0 | `[11:0]` max fill distance, 0 = whole row |
| `0x14` | `FRAME_COUNT` | RO | 0 | completed frames (32-bit wrap) |
| `0x18` | `CAP0` | RO | – | `[15:0] IMG_WIDTH`, `[31:16] IMG_HEIGHT` |
| `0x1C` | `CAP1` | RO | – | `[7:0] MAX_MATCH_DEPTH_WIDTH`, `[15:8] SUB_FRAC_BITS`, `[31:24] VERSION = 0x01` |
| `0x20` | `CAP2` | RO | – | `[7:0] AXI_DATA_WIDTH/8`, `[15:8] AXI_ID_WIDTH` |
| `0x24` | `ERR_INFO` | RO | 0 | last error code/write flag/address bits |

- `START` accepts only when idle (no frame in flight); writing `START` while
  busy sets `ERR_PROTOCOL`. `STATUS.BUSY` stays 1 from `START` until the last
  W×H result beat has been accepted on the R channel; at that handshake
  `STATUS.DONE` sets and `FRAME_COUNT` increments.
- Configuration registers are sampled at `START`; writes during `BUSY` affect
  the next frame only.
- Writing `INPUT` before `START` → `SLVERR` + `ERR_PROTOCOL`. More than W×H
  input beats in a frame → `SLVERR` + `ERR_OVERFLOW`. Reading more than W×H
  output beats (or with no frame) → `SLVERR` + `ERR_UNDERFLOW`.
- `SOFT_RESET` resets datapath/FIFOs/status while keeping the configuration
  registers and `FRAME_COUNT`; `ABORT` stops the active frame, sets
  `ERR_FRAME_ABORT`, and flushes in-flight AXI transactions cleanly.
- Writes to RO registers are ignored (`OKAY`); unaligned or undefined CSR
  offsets return `SLVERR`.

Recommended software flow:

```text
write CSR (CONF_THRESH / BACKEND_CFG / FILL_MAX_DIST if needed)
write CTRL.START = 1
write W*H input beats to the INPUT window (AXI4-Full), and stream-read W*H
result beats from the OUTPUT window (concurrently or after enough input has
been accepted — for large frames concurrent reading is recommended)
poll STATUS.DONE / wait for completion
read FRAME_COUNT / clear STATUS via W1C
```

For large frames the DMA must read outputs while writing inputs: the datapath
runs in streaming mode and output FIFO space is finite.

---

## Verification

All results below were produced with **Verilator 5.020**, **Icarus Verilog
12.0** and **MATLAB R2023a** on the current SystemVerilog RTL. ModelSim `.do`
scripts were updated to the `.sv` file list but were not re-run (no valid
ModelSim licence on the development machine).

### Summary

| Suite | Scope | Result |
|---|---|---|
| MATLAB golden self-check (`run_golden_all`) | small 32×12 + 640×480; census/SGM/4 stages/packing | all checks 0 mismatches, exit 0 (68 s) |
| AXI4-Full/Lite regression (`Simulation/axi/run_axi.sh all`) | stub protocol suite + real datapath small + full image, 4-state Icarus smoke | PASS; 359 checks stub, small 384/384 exact, img 307,200/307,200 exact |
| **D=128 full-image release** (`Simulation/axi/run_axi.sh img128`, raw gray bitmap) | real datapath 640×480, `MAX_MATCH_DEPTH_WIDTH=7`, AXI4-Full raw gray input | **PASS: 307,200/307,200 bit-exact (0 mismatches), 0 protocol failures** |
| Datapath suite (`Bench/datapath/run_all.sh`) | census, small/full image, 9 config switches, stress/backpressure, abort, D=64/128, wrapper, lint | **37 PASS / 0 FAIL** |
| Legacy regression | `tb_sgm_new_4_algo`, `tb_sgm_new_4_img`, `tb_sgm_new_4`, `tb_sgm_data_engine_func`, `tb_rgb2gray` | all PASS |
| Verilator lint | top + AXI (strict `-Wall`) | clean (datapath has documented width/unused warnings, no errors) |

### Bit-exact golden comparison (default config: CONF_THRESH=8, SUBPIXEL_EN=1, HOLE_FILL_EN=1, MEDIAN_EN=0, FILL_MODE=0)

| Output | small 32×12 (384 px) | full 640×480 (307,200 px) |
|---|---|---|
| packed 64-bit word mismatch | 0 / 384 | **0 / 307,200** |
| `disp_int` mismatch | 0 | 0 |
| `confidence` mismatch | 0 | 0 |
| `valid_raw` mismatch | 0 | 0 |
| `disp_sub` Q12.4 | 0 mismatch, MAE 0, max 0 LSB | **0 mismatch, MAE 0, max 0 LSB** |
| `disp_final` Q12.4 | 0 mismatch, MAE 0, max 0 LSB | **0 mismatch, MAE 0, max 0 LSB** |
| `valid_filled` mismatch | 0 | 0 |

The old frame-end defect at `(r=479,c=639)` is gone: the new core keeps the last
pixel's full four-path aggregate and WTA result in the pipeline before
completing the frame. `tb_sgm_new_4_img` (legacy wrapper) now reports
`mismatching pixels: 0 / 307200`, MAE 0, max abs error 0 (`RESULT: PASS
(bit-exact)`).

Golden-model statistics for the real image (default config): `disp_int` range
0..31, mean 18.4785; confidence mean 11.0572; low-confidence (<8) 151,933 /
307,200 = 49.46 %; `valid_raw` 155,267 (50.54 %); filled pixels 151,933
(49.46 %); `valid_filled` 307,200 (100 %); `disp_final` mean 18.6962 px
(two 3×3 passes fill 150,572 pixels; 1,361 residual pixels use row fallback).
The small 32×12 vector has 255/384 low-confidence pixels and exercises hole
filling and threshold filtering; `D = 64` and `D = 128` small-frame runs are also
bit-exact. The default threshold 8 is intentionally conservative and can be
tuned via `CONF_THRESH` for different noise/quality trade-offs.

### D = 128 full-image release run (raw grayscale bitmap, Verilator)

The same 640×480 raw grayscale pair was also run end-to-end through the AXI4-Full
slave with `MAX_MATCH_DEPTH_WIDTH = 7` (`D = 128`). The golden vectors are
generated with `matlab -batch "cd('Verification_model'); run_golden_d128"`
into separate `img_d128_*` files, so the default D=32 vectors are untouched.

| Check | Result |
|---|---|
| packed 64-bit word mismatch | **0 / 307,200** |
| `disp_int` / `confidence` / `valid_raw` / `valid_filled` | 0 / 0 / 0 / 0 |
| `disp_sub` / `disp_final` Q12.4 | MAE 0 LSB, max 0 LSB (bit-exact) |
| frame cycles (`START` write → golden compare) | 1,236,080 (4.0237 cycles/pixel) |
| AXI protocol/backpressure scenario | 222 checks, 0 failures (AW stall 1,201,086; W stall 915,548; AR stall 1,234,131) |
| golden `disp_int` | range 0..127, mean 24.3587, only 12 pixels at d=127 (0.00391%) |
| golden `disp_final` | mean 24.3710 px; 1,377 residual pixels (0.4482%) use row fallback |

The full release report, including golden statistics, hashes and comparison with
D=32, is in [`docs/RELEASE_REPORT_D128.md`](docs/RELEASE_REPORT_D128.md); the log
is `Simulation/axi/logs/run_axi_d128.log`.

### AXI protocol and robustness

`Simulation/axi/run_axi.sh all` covers:

- AXI4-Lite CSR reset defaults, RW, byte WSTRB, RO writes, unaligned/unmapped
  errors, arbitrary AW/W order and B/R backpressure;
- `START/BUSY/DONE/FRAME_COUNT` semantics, including a dedicated test that
  holds the final read beat (`RREADY=0`) and verifies that `DONE` stays 0 and
  `BUSY` stays 1 until that handshake, and that a second `START` is rejected;
- illegal AXI4-Full accesses (wrong direction, unmapped, unaligned, wrong
  SIZE/BURST/LOCK, burst crossing window, WSTRB errors, early/late WLAST),
  W-before-AW, random burst lengths;
- overflow (extra input beats), underflow (extra output reads), partial read
  budgets, zero-budget reads, `SOFT_RESET` during a write burst, `ABORT` during
  a read burst;
- lossless random backpressure on both channels: the full-image run exercised
  about 1.2 M AW stalls, 0.9 M W stalls and 1.2 M AR stalls with 0 errors;
- 4-state Icarus smoke test checking no X/Z on top-level outputs after reset and
  during CSR/START/ABORT traffic;
- data comparison for small and full frames (bit-exact).

### Datapath and parameterization

`Bench/datapath/run_all.sh` runs 37 tests: census comparison on small and full
images, default small/full, three random input-bubble/output-backpressure stress
levels, abort/restart, mid-frame CSR change, all backend switch combinations
(no backend, sub-pixel off, fill off, linear fallback, median, threshold 0/20,
`FILL_MAX_DIST=2`, linear+median), heavy backpressure with median/linear/fill
distance, `D=64` and `D=128` parameterizations, legacy wrapper checks and
lint/Icarus compile checks. All 37 pass with 0 pixel mismatches.

Measured throughput after the balanced-tree core and pipelined-backend update
(behavioural datapath, `USE_FPGA_BACKEND=0`): full frame `start → last_out` =
1,850,246 cycles (6.0229 cycles/pixel), steady state 5.9750 cycles/pixel. The
small frame's steady state is 5.0104 cycles/pixel; overall (including startup
and drain) 6.9323 cycles/pixel.  For the PG2L50H deployment datapath (FPGA
census + FPGA backend + optimized core) the full-image measurement is
1,853,408 cycles (6.0332 cycles/pixel).  At the timing-closed 62.5 MHz SGM
clock this is **29.65 ms / 33.72 fps** for 640x480, D=32; see
[`docs/PERFORMANCE_30FPS.md`](docs/PERFORMANCE_30FPS.md).

### Legacy regressions

| Test | Result |
|---|---|
| `tb_sgm_new_4_algo` (32×12, D=32) | 0 / 384 mismatch, PASS |
| `tb_sgm_new_4_img` (640×480, D=32) | **0 / 307,200** mismatch, bit-exact PASS |
| `tb_sgm_new_4` (640×480 control/FSM) | 12 PASS / 0 FAIL, ALL TESTS PASSED |
| `tb_sgm_data_engine_func` | PASS (4 bursts/camera, correct lengths/steps) |
| `tb_rgb2gray` | PASS (FAIL=0) |

### Running the regressions

All Verilator/Icarus flows run in WSL Ubuntu (the checkout path may contain
spaces; the scripts copy sources into a scratch directory):

```bash
# AXI4-Full/Lite + real datapath + full-image + Icarus smoke (about 25 s)
bash "Simulation/axi/run_axi.sh" all

# D=128 full-image raw-bitmap release regression
bash "Simulation/axi/run_axi.sh" img128
# ...or the complete release suite: all + img128
bash "Simulation/axi/run_axi.sh" release

# Datapath/census/config/wrapper suite (37 tests)
bash "Bench/datapath/run_all.sh"

# Legacy Verilator full-image regression (D=32, 640x480, ~25 s)
bash "Simulation/run_verilator.sh"

# Legacy Icarus small/full regression
bash "Simulation/run_iverilog.sh" 5 640 480
```

MATLAB golden regeneration (Windows, from the repository root):

```powershell
matlab -batch "cd('Verification_model'); run_golden_all"
# D=128 full-image golden (writes img_d128_*):
matlab -batch "cd('Verification_model'); run_golden_d128"
```

This regenerates `small_pix.hex`, `small_exp_*.hex`, `img_pix.hex`,
`img_exp_*.hex`, the legacy `img_l/r_census.hex` / `img_exp_disp.hex` and the
statistics/self-check report. The large generated files are git-ignored.

Comparison helper for arbitrary packed/stage outputs:

```bash
python Simulation/compare_result.py --got-output <out.hex> --ref-dir Verification_model --prefix img
```

### Requirements

- Verilator 5.020 (primary), Icarus Verilog 12.0 (`-g2012`), g++, GNU make;
- MATLAB R2023a with Image Processing Toolbox for the golden model (optional
  if the generated hex vectors are already present);
- ModelSim/QuestaSim `.do` scripts are updated to `.sv` for users who have a
  working licence, but are not required.
- No FPGA vendor tools are needed.

---

## Implementation notes and limitations

- **SV core rewrite** — `sgm_core.sv` was rewritten in SystemVerilog rather than
  mechanically translated. The timing-optimized version uses a six-state
  pipeline (`WAIT→READ→TR→LR→SUM→WTA`, 6 cycles/pixel), three independent
  dual-port row-buffer RAMs (previous/current row banks) and valid/ready
  handshakes. Each stored Lr vector carries its `pmin` (231-bit row-buffer word
  for D=32), removing the serial 32-entry minimum from the horizontal feedback
  loop; all remaining 32-entry reductions are balanced trees. The frame-end
  pixel is processed after its full four-path aggregation. The three row-buffer
  RAMs hold `3 paths × 2 banks × 640 × 231 bit = 887,040 bit` at D=32.
- **Backend line buffers** — `sgm_backend.sv` uses behaviourally described
  array buffers (pre/fill/median rows). They simulate and verify correctly, but
  synthesis may infer registers/distributed RAM rather than block RAM; a
  production implementation should map them to `sdp_ram`-style block RAM and
  retime the wide combinational paths (popcount, linear-fill divider, median
  sort) if faster clocks are required. No synthesis/Fmax results are claimed.
- **Census front end** — `census_5x5_stream.sv` uses five-row ring buffers per
  camera (5 rows × 640 × 8 bit × 2 cameras ≈ 51 kbit ≈ 3 × 18 Kb BRAM plus shift
  registers), and adds about two rows of latency. The full-image end-to-end
  latency is included in the `start → last_out` cycle counts above.
- **AXI4-Full is a streaming-window slave** — inside the INPUT/OUTPUT windows
  address offsets are ignored; it is not random-access memory. The DMA must
  stream W×H beats in order per frame and read W×H results; a frame in flight
  consumes output budget when its last beat is read.
- **DONE timing** — `DONE` is set when the final W×H output beat is accepted on
  the AXI R channel, not when the datapath internally finishes; `BUSY` covers
  the whole interval. This matches the spec and avoids accepting a new frame
  before the previous output is drained.
- **Legacy `VESA_AXI_v_3_0.sv`** — an existing quirk for `WIDTH = 640`
  (`AFIFO_WR_EN_WIDTH` makes only one address word per row) was preserved
  unchanged by the migration; it is not part of the new AXI flow. The legacy
  data engine / RGB / census regressions pass as before.
- **`formal/`** — the SymbiYosys demo models the historical Verilog-2001 shared
  row-buffer address arithmetic (`sgm_new_4.v`, now removed from the tree but
  preserved in git history). The new `sgm_core.sv` uses per-path RAMs with
  `bank*IMG_WIDTH + col` addressing; the formal demo remains as a record of the
  original address-bounds bug and fix.
- **Historical reports** — the older Verilog-2001 prototype results (including
  the single frame-end mismatch and the old D=128 rerun) are kept under
  `test_img/disparity/` for reference. The current SystemVerilog design has its
  own D=128 full-image release run documented in
  [`docs/RELEASE_REPORT_D128.md`](docs/RELEASE_REPORT_D128.md); all current
  results above are from the new design.

---

## License

This project is released under the [MIT License](LICENSE).

Copyright (c) 2026 iseealurt

MATLAB and ModelSim/QuestaSim are commercial products of their respective
owners; they are only used here as development tools and are not distributed
with this repository.
