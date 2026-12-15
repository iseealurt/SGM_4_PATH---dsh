# PG2L50H-FBG484 dual-clock deployment (official-IP copy, 100 MHz AXI)

This directory is the Pango Design Suite 2022.2-SP6.4 deployment copy of the
project.  The original behavioural project remains in the repository `RTL/`
directory; both the main `sgm_top` body and this deployment copy separate the
AXI bus clock from the SGM core clock (see `docs/CLOCK_DOMAINS.md`).

The AXI side has been optimized to run at **100 MHz**, matching the PG2L50H
`ddr3ctrl` IP AXI bus frequency.  The SGM core clock is intentionally left at
10 MHz; SGM timing performance is not a target of this iteration.

## Final result summary

| Item | Result |
|---|---|
| Tool | Pango Design Suite 2022.2-SP6.4 (build 146967) |
| Part | PG2L50H, package FBG484, speed grade -5 |
| Top | `sgm_axil_top` |
| Image | 640 x 480, D = 32 (`MAX_MATCH_DEPTH_WIDTH = 5`, default) |
| AXI/bus clock | `aclk`, period 10.000 ns (**100 MHz**) |
| SGM core clock | `sgm_clk`, period 100.000 ns (10 MHz) |
| Clock crossing | `aclk` and `sgm_clk` are declared asynchronous in the FDC and reported as separate asynchronous clock groups |
| Timing status | **All Constraints Met** (multi-corner, slow + fast) |
| Estimated Fmax | aclk **113.4301 MHz**; sgm_clk 11.3869 MHz |
| DRM (BRAM) total | **55.5 / 85 = 65.29 %** (< 70 %) |
| DRM in SGM disparity row buffers | **39 / 85 = 45.88 %** (< 70 %) |
| LUT | 14,721 / 35,800 = 41.12 % |
| Flip-flops | 3,754 / 71,600 = 5.24 % |
| Distributed RAM | 29 / 9,500 = 0.31 % |
| APM | 2 / 120 = 1.67 % |
| IO | 92 / 250 = 36.8 % |

Primary PDS timing report:
`pango/eda/report_timing/sgm_axil_top.rtr` (complete PDS report, both corners):

```
Design Summary : All Constraints Met.

Clock Summary
  aclk     10.0000 ns {0.0000  5.0000} Declared
  sgm_clk 100.0000 ns {0.0000 50.0000} Declared

Clock Groups
  async_aclk_sgm_clk   asynchronous
    async_aclk_sgm_clk_0  aclk
    async_aclk_sgm_clk_1  sgm_clk

Performance Summary
  aclk    100.0000 MHz requested, 113.4301 MHz estimated, slack 1.184 ns
  sgm_clk  10.0000 MHz requested,  11.3869 MHz estimated, slack 12.180 ns

Setup Summary(Slow Corner)
  aclk     WNS  1.184 ns  TNS 0.000 ns  failing 0 / 938 endpoints
  sgm_clk  WNS 12.180 ns  TNS 0.000 ns  failing 0 / 13838 endpoints
Hold Summary(Slow Corner)
  aclk     WHS  0.253 ns  THS 0.000 ns  failing 0 / 938 endpoints
  sgm_clk  WHS  0.216 ns  THS 0.000 ns  failing 0 / 13838 endpoints
Recovery Summary(Slow Corner)
  aclk     WNS  3.714 ns  failing 0 / 112 endpoints
  sgm_clk  WNS 94.027 ns  failing 0 / 2007 endpoints
Removal Summary(Slow Corner)
  aclk     WHS  2.264 ns  failing 0 / 112 endpoints
  sgm_clk  WHS  0.306 ns  failing 0 / 2007 endpoints
Minimum Pulse Width Summary(Slow Corner)
  aclk     WPWS 4.040 ns  failing 0 / 343 endpoints
  sgm_clk  WPWS 49.040 ns failing 0 / 2076 endpoints
Fast corner: all setup/hold/recovery/removal/pulse-width summaries also have
0 failing endpoints (aclk setup WNS +3.203 ns, hold WHS +0.100 ns; sgm_clk
setup WNS +49.027 ns, hold WHS +0.100 ns).
```

No `VIOLATED` slack appears in the final report.  PDS reported
`GTP_DRM36K_E1 39 uses`, `GTP_DRM18K_E1 33 uses`, and
`Total DRM = 55.5 of 85 (65.29%)`.  The 39 DRM36K instances are exactly the
three SGM disparity row buffers (3 x 13 blocks = 39, 45.88% of the chip); the
33 DRM18K instances are 16.5 DRM36K-equivalents used by the official-IP line
buffers and the two async FIFO memories.  Both the row-buffer-only figure and
the whole-design total are below the 70% limit.

## 100 MHz AXI-side optimization

The first dual-clock implementation met 50 MHz on `aclk` with +2.76 ns slack
but its pad-to-LUT-to-pad AXI-Lite paths and I/O register placement would not
close at 10 ns.  The AXI-side changes are:

1. `sgm_axil_ctrl` is rewritten as registered AXI-Lite channels:
   - `s_axil_awready`, `s_axil_wready`, `s_axil_arready`, `s_axil_bvalid`,
     `s_axil_bresp`, `s_axil_rvalid`, `s_axil_rdata`, `s_axil_rresp` are direct
     flip-flop outputs (no LUT on the output path);
   - AWADDR/WDATA/WSTRB and ARADDR are captured in dedicated registers before
     decode; decode/response registration breaks the pad-to-decode-to-pad path.
2. `dev_map -packing_io` is used so the registered AXI inputs/outputs are
   packed into the I/O cells.
3. The AXI constraints are set for a 100 MHz on-chip interface
   (`constraint/sgm_axil_100m.fdc`):
   - `aclk` = 10.000 ns, waveform 0/5 ns;
   - `sgm_clk` = 100.000 ns (10 MHz);
   - setup/hold uncertainty 0.5/0.2 ns on both clocks;
   - AXI input delay max/min = 4.5/4.0 ns (the 4.0 ns minimum matches the
     packed input-register clock insertion and closes hold);
   - AXI output delay max/min = 0.0/0.0 ns (internal on-chip AXI capture);
   - `set_clock_groups -asynchronous -group {aclk} -group {sgm_clk}`.

The 100 MHz target is specifically on `aclk`; no attempt was made to make
`sgm_clk` faster than its existing 10 MHz target.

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
`RTL/sgm_datapath_dualclk.sv`; see `docs/CLOCK_DOMAINS.md` for its structure
and regression results.  The original behavioural `sgm_datapath` remains
single-clock internally and is instantiated inside the `sgm_clk` domain.

## AXI-Lite-only deployment top and register map

The original `sgm_top` exposes a 64-bit AXI4-Full slave plus a 32-bit
AXI4-Lite slave (396 top-level pins; more than the 250 user I/O of
PG2L50H-FBG484).  This deployment copy replaces both with a single 32-bit
AXI4-Lite slave and a small controller, `sgm_axil_ctrl`:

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
The output stream is naturally back-pressured.  Software should interleave
`DATA_IN` writes with `DATA_OUT_LO/HI` reads while a frame is running; the
datapath has a 32-entry internal output FIFO plus the 512-word output async
FIFO and one controller prefetch word.  If all inputs are written without ever
draining outputs, the output FIFOs eventually fill and the AXI-Lite write
channel applies normal back-pressure.

## Official IP version

The official Pango IP Compiler (DRM-based Simple Dual Port RAM, version 1.10,
`ipm2l_sdpram`, generated with `ip_generate.exe` for Logos2 / PG2L50H / FBG484
/ -5) generated the following IPs; generated Verilog, `.idf` and generation
logs are included under `pango/ip/`:

| Generated IP | Width x depth | Instances and use |
|---|---|---|
| `sgm_sdp_w41` | 41 x 1024 | 4: raw pre-field row ring in the fill backend |
| `sgm_sdp_w17` | 17 x 1024 | 12: 8 census row banks + 3 pass-1 ring rows + 1 pass-2 row |
| `sgm_sdp_w28` | 28 x 1024 | 1: forward left-nearest row |
| `sgm_sdp_w58` | 58 x 1024 | 1: final filled row output buffer |
| `sgm_fifo_in` | 16 x 512 (addr width 9) | 1: AXI-to-core input async FIFO memory |
| `sgm_fifo_out` | 64 x 512 (addr width 9) | 1: core-to-AXI output async FIFO memory |
| `sgm_rowbuf_ip` | 224 x 2048 | Generated and included as optional row-buffer IP; the final top keeps the `sdp_ram` behavioural row buffer inferred by ADS as DRM36K |

The FPGA-specific source modules are:

- `RTL/census_5x5_stream_fpga.sv`: 8-bank streaming 5x5 census using official
  IP row banks;
- `RTL/sgm_backend_fpga.sv`: two-pass 3x3 fill and fallback backend using
  official IP line buffers;
- `RTL/sgm_pango_ram_pango.sv` / `RTL/sgm_pango_ram_2clk_pango.sv`: wrappers
  around the generated single-clock and dual-clock IP;
- `RTL/sgm_async_fifo.sv`: Gray-pointer async FIFO + FWFT read wrapper;
- `RTL/sgm_axil_top.sv`, `RTL/sgm_axil_ctrl.sv`: dual-clock, 100 MHz
  AXI4-Lite-only top and registered-channel controller;
- `RTL/sgm_datapath_dualclk.sv`: dual-clock wrapper for the main `sgm_top`;
- `RTL/sgm_datapath.sv`: supports `USE_FPGA_BACKEND`/`USE_FPGA_CENSUS`
  generate selection; defaults remain the original behavioural path.

`sgm_backend_fpga` supports the default configuration
(`backend_cfg=4'b0011`) and the fill-off / linear-fallback switches;
`cfg_median` is not implemented in the FPGA backend (default 0).

## Project and output files

Primary project generated on this machine:

`C:/pds_sgm_100m2/out_100m/sgm_axil_top.pds`

The final project tree is mirrored into `pango/eda/`:

- `pango/eda/sgm_axil_top.pds` - PDS project (top `sgm_axil_top`, part
  PG2L50H-FBG484 speed -5);
- `pango/eda/report_timing/sgm_axil_top.rtr` - final 100 MHz AXI / 10 MHz SGM
  dual-clock, zero-violation timing report;
- `pango/eda/report_timing/rtr.db` - timing report database;
- `pango/eda/generate_bitstream/sgm_axil_top.sbit` - configuration bitstream;
- `pango/eda/generate_bitstream/sgm_axil_top.smsk` - masks;
- `pango/eda/generate_netlist/sgm_axil_top_sim.v` - post-implementation
  simulation netlist;
- `pango/eda/generate_netlist/sgm_axil_top_sta.sdf` - SDF timing data;
- `pango/eda/place_route/sgm_axil_top_pnr.netlist`, `..._pnr.adf` and
  `..._prr.prt` - routed netlist/database and placement report;
- `pango/eda/synthesize/sgm_axil_top_syn.vm` - synthesized Verilog netlist;
- `pango/eda/pds.log` - complete PDS log with resource table and timing.

Sources and scripts in this directory:

- `pango/rtl/` - final deployment RTL sources (dual-clock, registered AXI
  controller);
- `pango/ip/` - generated official IP Verilog, `.idf`, templates, logs;
- `pango/constraint/sgm_axil_100m.fdc` - final 100 MHz AXI / 10 MHz SGM
  constraints;
- `pango/scripts/flow_100m.tcl` - PDS batch flow (compile -> synthesize ->
  `dev_map -packing_io` -> pnr -> report_timing -> gen_bit_stream ->
  gen_netlist -> report_power).

The flow was run with:

```
C:\pango\PDS_2022.2-SP6.4\bin\pds.exe -file C:\pds_sgm_100m2\flow.tcl ^
  -work_dir C:\pds_sgm_100m2\out_100m -project_name sgm_axil_top
```

## Functional checks performed

- `Bench/fpga/tb_axil_top.sv` against 32 x 12 golden vectors:
  384/384 output words matched, `errors=0`, `PASS`, with `aclk` 50 MHz in
  simulation and `sgm_clk` 10 MHz independent clocks.  Log:
  `Bench/fpga/logs/tb_axil_dualclock.log`.
- `Simulation/axi/run_axi.sh stub` (main `sgm_top`, stub datapath, SGM clock one
  full period per 6 AXI cycles): PASS, 361 checks, 0 failures.  Log:
  `Bench/fpga/logs/axi_stub_dualclock.log`.
- `Simulation/axi/run_axi.sh small` (main `sgm_top`, real behavioural datapath,
  same independent clock ratio): PASS, 276 checks, 0 failures, 384/384 golden
  words exact, `exact_word_mismatch=0`.  Log:
  `Bench/fpga/logs/axi_small_dualclock.log`.
- `Simulation/axi/run_axi.sh img` (main `sgm_top`, real behavioural datapath,
  640 x 480): PASS, 222 checks, 0 failures, 307,200/307,200 golden words exact,
  `exact_word_mismatch=0`.  Log:
  `Bench/fpga/logs/axi_img_dualclock.log`.
- `Bench/fpga/tb_backend_compare.sv`: pseudo-random 16 x 8 frame comparing
  `sgm_backend` and `sgm_backend_fpga`: `mismatches=0 of 128`, `PASS` (log
  `Bench/fpga/logs/tb_fpga.log`).

The Verilator tests use `sgm_pango_ram_sim.sv` / `sgm_pango_ram_2clk_sim.sv`,
behavioural stand-ins with the same synchronous 1-cycle read latency as the
generated official IP; the implemented PDS netlist uses the generated Pango
IP modules.
