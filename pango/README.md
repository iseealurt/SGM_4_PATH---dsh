# PG2L50H-FBG484 deployment — 100 MHz AXI / 62.5 MHz SGM (30 fps)

> **2026-12-17 update — D=64 deployment.** The deployment RTL now uses the
> compressed normalised-q SGM core and `MAX_MATCH_DEPTH_WIDTH = 6` (D=64),
> covering the ~53.9 px foreground range of the 640x480 benchmark.  PDS
> reports **All Constraints Met** with `aclk` 104.1558 MHz estimated
> (WNS +0.399 ns) and `sgm_clk` 64.7040 MHz estimated (WNS +0.545 ns), total
> **72.5 / 85 DRM**, 22,828 LUTs and 11,082 FFs.  The 640x480 D=64 datapath
> is **bit-exact 307,200/307,200** with MATLAB at **1,853,416 cycles =
> 6.0333 cycles/pixel = 33.72 fps @ 62.5 MHz**; AXI-Lite end-to-end streaming
> is **33.54 fps**.  On Middlebury 2014 Adirondack GT, final `|err|>2 px`
> drops from 37.66% (D=32 baseline) to **11.01%**, and high-confidence errors
> from 27.93% to **6.89%**.  See
> [`docs/OPTIMIZATION_2026-12-17_D64.md`](../docs/OPTIMIZATION_2026-12-17_D64.md)
> for the full change/verification record.  The D=32 result below is the
> previous iteration retained for history.

This directory is the Pango Design Suite 2022.2-SP6.4 deployment copy of the
project.  The original behavioural project remains in the repository `RTL/`
directory; both the main `sgm_top` body and this deployment copy separate the
AXI bus clock from the SGM core clock (see `docs/CLOCK_DOMAINS.md`).

The previous iteration closed `aclk` at 100 MHz but left `sgm_clk` at 10 MHz
(estimated Fmax 11.39 MHz), which limited the 640x480 frame rate to about
4.6 fps.  This iteration optimizes the SGM core and the FPGA backend and closes
the core clock at **62.5 MHz**.  The measured full-frame streaming datapath
takes **1,853,408 cycles = 29.65 ms = 33.72 fps** at 62.5 MHz for the default
640x480, D=32 configuration.  See `docs/PERFORMANCE_30FPS.md` for the complete
analysis and verification record.

## Previous D=32 result summary (retained for history)

| Item | Result |
|---|---|
| Tool | Pango Design Suite 2022.2-SP6.4 (build 146967) |
| Part | PG2L50H, package FBG484, speed grade -5 |
| Top | `sgm_axil_top` |
| Image | 640 x 480, D = 32 (`MAX_MATCH_DEPTH_WIDTH = 5`, default) |
| AXI/bus clock | `aclk`, period 10.000 ns (**100 MHz**) |
| SGM core clock | `sgm_clk`, period 16.000 ns (**62.5 MHz**) |
| Clock crossing | `aclk` and `sgm_clk` are asynchronous clock groups in the FDC |
| Timing status | **All Constraints Met** (multi-corner, slow + fast) |
| Estimated Fmax | `aclk` **113.4301 MHz**; `sgm_clk` **72.0669 MHz** |
| Slow setup WNS | `aclk` +1.184 ns; `sgm_clk` **+2.124 ns** |
| Slow hold WHS | `aclk` +0.257 ns; `sgm_clk` **+0.241 ns** |
| Failing endpoints | **0** in every setup/hold/recovery/removal/pulse-width table |
| Full-frame datapath cycles | **1,853,408** (640x480, D=32, measured in Verilator) |
| Full-frame throughput | **6.0332 cycles/pixel**, **33.72 fps @ 62.5 MHz** |
| End-to-end AXI-Lite streaming | **2,981,096 AXI clocks @ 100 MHz = 29.81 ms = 33.54 fps**, all 307,200 words drained |
| Core-only schedule | 6.0000 cycles/pixel (theoretical 33.91 fps @ 62.5 MHz; full datapath measured above) |
| DRM (BRAM) total | **57.5 / 85 = 67.65 %** (< 70 %) |
| LUT | **13,787 / 35,800 = 38.51 %** |
| Flip-flops | **7,541 / 71,600 = 10.53 %** |
| Distributed RAM | 29 / 9,500 = 0.31 % |
| APM | 2 / 120 = 1.67 % |
| IO | 92 / 250 = 36.8 % |

Primary PDS timing report: `pango/eda/report_timing/sgm_axil_top.rtr`.

```
Design Summary : All Constraints Met.

Clock Summary
  aclk     10.0000 ns {0.0000  5.0000} Declared
  sgm_clk  16.0000 ns {0.0000  8.0000} Declared

Clock Groups
  async_aclk_sgm_clk   asynchronous

Performance Summary
  aclk    100.0000 MHz requested, 113.4301 MHz estimated, slack 1.184 ns
  sgm_clk  62.5000 MHz requested,  72.0669 MHz estimated, slack 2.124 ns

Setup Summary(Slow Corner)
  aclk     WNS  1.184 ns  TNS 0.000 ns  failing 0 / 933 endpoints
  sgm_clk  WNS  2.124 ns  TNS 0.000 ns  failing 0 / 29657 endpoints
Hold Summary(Slow Corner)
  aclk     WHS  0.257 ns  THS 0.000 ns  failing 0 / 933 endpoints
  sgm_clk  WHS  0.241 ns  THS 0.000 ns  failing 0 / 29657 endpoints
Fast corner: all setup/hold/recovery/removal/pulse-width summaries have
0 failing endpoints (aclk setup WNS +3.703 ns, hold WHS +0.101 ns;
sgm_clk setup WNS +7.846 ns, hold WHS +0.098 ns).
```

No `VIOLATED` entry appears in the final report.  The 57.5 DRM blocks are the
three widened SGM disparity row buffers (three 231-bit x 1280-word inferred
DRM banks), the census/backend row rings, the two-row 58-bit backend output
ring, the asynchronous FIFOs and the remaining line buffers.

The frame-rate calculation at the timing-closed clock is:

```
1,853,408 cycles / 62,500,000 Hz = 29.6545 ms  ->  33.72 fps
```

## Performance optimization in this iteration

### SGM core (`rtl/sgm_core.sv`)

The baseline PDS `sgm_clk` path was 72 logic levels / about 87.8 ns, dominated
by a serial 32-entry minimum in `trans_vec`; WTA, popcount and the backend
input pre-computation had similar serial reductions.  The new core:

- uses six registered states per pixel:
  `WAIT -> READ -> TR -> LR -> SUM -> WTA`;
- uses balanced reduction trees for every 32-entry min/WTA and for the 24-bit
  popcount;
- stores each path's `pmin` beside its Lr vector in the row-buffer RAM
  (224 -> 231 bits for D=32) and carries the horizontal path's `pmin` in a
  register, removing the 32-way minimum from the horizontal feedback loop;
- builds `Ssum = (Lr0+Lr1)+(Lr2+Lr3)` with two balanced adder levels and
  evaluates the final three pmin/WTA levels in parallel in `WTA`.

All arithmetic remains bit-exact with the MATLAB golden model.  Small and
full-image D=32 vectors match 384/384 and 307,200/307,200 respectively; D=64
and D=128 small vectors also match exactly.

### FPGA backend (`rtl/sgm_backend_fpga.sv`)

The backend previously ran five serial row sweeps with a roughly 3-cycle
emitter (7.02 cycles/pixel standalone).  The new backend:

- merges the forward-left scan into the pass-2 dequeue token stream
  (eliminating the separate `S_FW` sweep);
- runs an independent emitter concurrently with the fill engine using a
  two-row ping-pong output ring (two `sgm_sdp_w58` 1024x58 RAMs) and a 4-entry
  register FIFO; the fill engine throttles in `S_BWW` if the emitter has not
  freed the target bank, so backpressure cannot corrupt rows;
- uses an exact pipelined restoring divider (9 quotient bits, one registered
  stage per bit, shared by pass 1/pass 2/linear fallback) instead of a
  combinational 24-step divider;
- registers the 16x12 linear-fallback multipliers;
- pipelines input pre-computation (balanced second-min tree, confidence,
  parabola numerator/denominator, rounding and raw-RAM write) and counts
  committed rows so pass 1 never reads an in-flight row.

Standalone backend throughput is **3.0719 cycles/pixel** (943,687 cycles for
640x480), down from 7.02 cycles/pixel.  The default configuration is
bit-exact with `sgm_backend` on 16x8, 64x24 and 640x480 random frames, as are
fill-off, sub-pixel-off, linear-fallback and fill-max-distance variants.

### 100 MHz AXI side (unchanged from the previous closure)

`sgm_axil_ctrl` has completely registered AXI-Lite channels: READY/VALID,
RDATA, BRESP and RRESP are direct flip-flop outputs, address/data are
captured before decode, and the flow uses `dev_map -packing_io`.  The AXI
constraints remain 10 ns period, 0.5/0.2 ns setup/hold uncertainty and
4.0/4.5 ns min/max input delay for the on-chip AXI connection.  The final
slow-corner AXI result is WNS +1.184 ns, hold +0.257 ns, estimated Fmax
113.4301 MHz.

## Clock domains and CDC

The SoC bus clock and the SGM core clock are independent.  The deployment
copy implements the crossing directly in `sgm_axil_top`:

- `aclk` domain: AXI4-Lite slave, `sgm_axil_ctrl`, input async-FIFO write side,
  output async-FIFO read side;
- `sgm_clk` domain: `sgm_datapath` (SGM core + FPGA census + FPGA backend),
  input async-FIFO read side, output async-FIFO write side;
- `sgm_clk` reset is generated from `aresetn` with asynchronous assertion and
  two-flop synchronous release;
- input stream: 16-bit x 512-entry Gray-pointer async FIFO (`sgm_async_fifo_fwft`);
- output stream: 64-bit x 512-entry Gray-pointer async FIFO;
- START/ABORT: AXI-domain pulse -> toggle -> 2-FF synchronizer -> core-domain
  one-cycle pulse;
- configuration: captured at START in the `aclk` domain, then 2-FF
  synchronized; CSR writes during BUSY cannot alter the running frame;
- status BUSY/DONE/ERR: 2-FF synchronizers back to `aclk`; DONE is an
  edge-detected pulse in `aclk`;
- ABORT: a stretched AXI-domain flush resets both sides of both async FIFOs,
  with the core-side copy synchronized to `sgm_clk`.

The main `sgm_top` body has the same split through
`RTL/sgm_datapath_dualclk.sv`; see `docs/CLOCK_DOMAINS.md`.  The original
behavioural `sgm_datapath` remains single-clock internally and is instantiated
inside the `sgm_clk` domain.

## AXI-Lite-only deployment top and register map

The original `sgm_top` exposes a 64-bit AXI4-Full slave plus a 32-bit
AXI4-Lite slave (396 top-level pins; more than the 250 user I/O of
PG2L50H-FBG484).  This deployment copy replaces both with a single 32-bit
AXI4-Lite slave and the compact controller `sgm_axil_ctrl`:

| Address | Register | Access | Meaning |
|---|---|---|---|
| 0x00 | CTRL | WO | [0] START (pulse), [1] ABORT (pulse), [2] clear DONE |
| 0x04 | CONF | RW | [7:0] CONF_THRESH, [11:8] BACKEND_CFG, [23:12] FILL_MAX_DIST |
| 0x08 | STATUS | RO | [0] BUSY, [1] DONE sticky, [2] OUT_WORD_VALID, [15:8] ERR_FLAGS |
| 0x0C | DATA_IN | WO | [15:0] = {right_gray[7:0], left_gray[7:0]}, one write = one pixel beat |
| 0x10 | DATA_OUT_LO | RO | low 32 bits of the current 64-bit output word |
| 0x14 | DATA_OUT_HI | RO | high 32 bits; releases the word after the read |
| 0x18 | CAP0 | RO | {IMG_HEIGHT[15:0], IMG_WIDTH[15:0]} = 32'h01E0_0280 |
| 0x1C | CAP1 | RO | {8'h0, D[15:0], 8'h0, 8'h01} |
| 0x20 | VERSION | RO | 32'h0001_0000 |

Reset defaults: CONF_THRESH=8, BACKEND_CFG=4'b0011 (sub-pixel + fill,
nearest residual fallback, no median), FILL_MAX_DIST=0.
The output stream is naturally back-pressured.  Software should stream
`DATA_IN` writes and `DATA_OUT_LO/HI` reads while a frame is running; the
datapath has a 32-entry internal output FIFO plus the 512-word output async
FIFO and one controller prefetch word.  The registered AXI-Lite read/write
FSMs can sustain about one 64-bit output per six 100 MHz AXI clocks and one
input write per four AXI clocks when the master streams transactions instead
of polling STATUS per word; both exceed the 9.216 M words/s required by
640x480 at 30 fps.  A concurrent streaming master was measured end-to-end at
**33.54 fps** (2,981,096 AXI clocks = 29.81 ms) for the full 640x480 frame
(`Bench/fpga/tb_axil_stream.sv`).

## Official IP version

The Pango IP Compiler (DRM-based Simple Dual Port RAM, version 1.10,
`ipm2l_sdpram`, generated for Logos2 / PG2L50H / FBG484 / -5) generated the
IPs below; generated Verilog, `.idf` and generation logs are under
`pango/ip/`:

| Generated IP | Width x depth | Instances and use |
|---|---|---|
| `sgm_sdp_w41` | 41 x 1024 | 4: raw pre-field row ring in the fill backend |
| `sgm_sdp_w17` | 17 x 1024 | 12: 8 census row banks + 3 pass-1 ring rows + 1 pass-2 row |
| `sgm_sdp_w28` | 28 x 1024 | 1: forward left-nearest row |
| `sgm_sdp_w58` | 58 x 1024 | 2: two-row final filled output ping-pong ring |
| `sgm_fifo_in` | 16 x 512 (addr width 9) | 1: AXI-to-core input async FIFO memory |
| `sgm_fifo_out` | 64 x 512 (addr width 9) | 1: core-to-AXI output async FIFO memory |
| `sgm_rowbuf_ip` | 224 x 2048 | Generated and included as optional row-buffer IP; the final top keeps the `sdp_ram` behavioural row buffer inferred by ADS as DRM36K (D=64 compressed q is 320 bits wide) |

The FPGA-specific source modules are:

- `rtl/census_5x5_stream_fpga.sv`: 8-bank streaming 5x5 census using official
  IP row banks;
- `rtl/sgm_backend_fpga.sv`: two-pass 3x3 fill and fallback backend using
  official IP line buffers and a pipelined divider;
- `rtl/sgm_pango_ram_pango.sv` / `rtl/sgm_pango_ram_2clk_pango.sv`: wrappers
  around the generated single-clock and dual-clock IP;
- `rtl/sgm_async_fifo.sv`: Gray-pointer async FIFO + FWFT read wrapper;
- `rtl/sgm_axil_top.sv`, `rtl/sgm_axil_ctrl.sv`: dual-clock, 100 MHz
  AXI4-Lite-only top and registered-channel controller;
- `rtl/sgm_core.sv`: balanced-tree, six-state SGM core;
- `rtl/sgm_datapath.sv`: supports `USE_FPGA_BACKEND`/`USE_FPGA_CENSUS`
  generate selection; defaults remain the behavioural path;
- `rtl/sgm_datapath_dualclk.sv`: dual-clock wrapper for the main `sgm_top`.

`sgm_backend_fpga` supports the default configuration
(`backend_cfg=4'b0011`) and the fill-off / linear-fallback switches;
`cfg_median` is not implemented in the FPGA backend (default 0).

## Project and output files

Final D=64 PDS project tree (mirrored into `pango/eda/`; the updated 2026-12-17
run replaces the earlier D=32 snapshot in git history):

- `pango/eda/flow_d64.pds` - PDS project (top `sgm_axil_top`, part
  PG2L50H-FBG484 speed -5, constraint `sgm_axil_62m5.fdc`);
- `pango/eda/report_timing/sgm_axil_top.rtr` - final 100 MHz AXI / 62.5 MHz
  SGM dual-clock, zero-violation timing report;
- `pango/eda/report_timing/rtr.db` - timing report database;
- `pango/eda/generate_bitstream/sgm_axil_top.sbit` - configuration bitstream;
- `pango/eda/generate_bitstream/sgm_axil_top.smsk` - masks;
- `pango/eda/generate_netlist/sgm_axil_top_sim.v` - post-implementation
  simulation netlist;
- `pango/eda/generate_netlist/sgm_axil_top_sta.sdf` - SDF timing data;
- `pango/eda/place_route/sgm_axil_top_pnr.netlist`,
  `..._pnr.adf`, `..._prr.prt` - routed netlist/database and placement report;
- `pango/eda/synthesize/sgm_axil_top_syn.vm` - synthesized Verilog netlist;
- `pango/eda/pds.log` - complete PDS log with resource table and timing.

Sources and scripts in this directory:

- `pango/rtl/` - final deployment RTL sources (optimized core and backend);
- `pango/ip/` - generated official IP Verilog, `.idf`, templates and logs;
- `pango/constraint/sgm_axil_62m5.fdc` - final 100 MHz AXI / 62.5 MHz SGM
  constraints;
- `pango/scripts/flow_d64_30fps.tcl` - final D=64 batch flow (compile -> synthesize ->
  `dev_map -packing_io` -> pnr -> report_timing -> gen_bit_stream ->
  gen_netlist -> report_power);
- `pango/scripts/flow_30fps.tcl` - previous D=32 batch flow, kept for history;
- `pango/constraint/sgm_axil_100m.fdc` and `pango/scripts/flow_100m.tcl` -
  previous 10 MHz SGM iteration, kept for history.

The final flow was run with the PDS 2022.2-SP6.4 installation under
`C:\pango\PDS_2022.2-SP6.4\bin\pds.exe`.

## Functional checks performed

- `Bench/fpga/run_fpga_datapath.sh` (FPGA census + FPGA backend + optimized
  core, Verilator):
  - 32x12 small golden: 384/384 exact, 0 errors, PASS (`Bench/fpga/logs/fpga_datapath_small.log`);
  - 640x480 full image golden: 307,200/307,200 exact, 0 errors, PASS
    (`Bench/fpga/logs/fpga_datapath_img.log`);
  - full image start -> last output: **1,853,408 cycles = 6.0332 cycles/pixel**.
- `Bench/datapath/run_all.sh` (behavioural datapath, Verilator + Icarus):
  **PASS=37 FAIL=0** including stress/backpressure, abort/restart, all backend
  configuration switches, D=64/128 and legacy wrappers.  Logs in
  `Bench/datapath/logs/`.
- FPGA backend independent comparison against `RTL/sgm_backend.sv`: seven
  configurations, frames 16x8, 64x24 and 640x480, bit-exact (0 mismatches) and
  zero output-stability errors under random backpressure.
- `Bench/fpga/tb_axil_top.sv` at 100 MHz AXI / 62.5 MHz SGM: 384/384 golden
  words exact, `errors=0`, PASS (`Bench/fpga/logs/tb_axil_dualclock.log`).
- `Bench/fpga/tb_axil_stream.sv` (end-to-end AXI-Lite streaming at 100 MHz
  AXI / 62.5 MHz SGM, 640x480 D=32): 307,200 input pixels written and
  307,200 output words drained concurrently; START -> last output word =
  **2,981,096 AXI clocks = 29.81 ms = 33.54 fps**, DONE status set, PASS
  (`Bench/fpga/logs/tb_axil_stream.log`).
- `Simulation/axi/run_axi.sh small` and `img` (main `sgm_top` AXI4-Full +
  AXI4-Lite with real datapath, optimized core): both PASS, 0 failures,
  307,200/307,200 golden words exact; logs updated under
  `Bench/fpga/logs/axi_*_dualclock.log`.
- PDS implementation flow: `Design Summary : All Constraints Met.` with both
  clocks closed and zero failing endpoints at slow and fast corners.  The
  final timing report is the authoritative result.
- PDS bitstream, post-fit simulation netlist, SDF and power report were
  generated from the final placed and routed database.

The Verilator tests use `sgm_pango_ram_sim.sv` / `sgm_pango_ram_2clk_sim.sv`,
behavioural stand-ins with the same synchronous 1-cycle read latency as the
generated official IP; the implemented PDS netlist uses the generated Pango
IP modules.
