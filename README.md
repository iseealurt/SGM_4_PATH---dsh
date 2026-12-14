# SGM 4-Path Stereo Disparity Engine

**English** | [简体中文](README.zh-CN.md)

A Verilog-2001 implementation of a **4-path Semi-Global Matching (SGM)** disparity
processing element, together with the camera data engine that feeds it, a
bit-exact MATLAB reference model and a regression suite that runs on ModelSim,
Icarus Verilog and Verilator.

The design targets a 640×480 stereo image pair with 32 disparity levels and is
written entirely in behavioural RTL — **no vendor IP** is instantiated, so it
simulates in any Verilog simulator and ports to any FPGA.

The core result: the RTL output matches the MATLAB reference **bit-exactly on
307,199 of 307,200 pixels** for a full 640×480 real-image frame.

```
                 +---------------------+     +---------------------------+
   cameras ----> |   sgm_data_engine   | --> |        sgm_new_4          |
   (AXI / VESA)  |  timing + unpack    |     |  4-path SGM + WTA + timing|
                 +---------------------+     +---------------------------+
```

## Highlights

- **4-path cost aggregation** — horizontal left, up-left, up and up-right, with
  `P1 = 3`, `P2 = 24` penalties and the standard SGM recurrence.
- **Single shared row buffer** — the three RAM-backed paths time-share one
  self-written dual-port RAM using a `{path_id, bank, col}` address space,
  instead of instantiating three separate memories.
- **Log-depth reduction trees** — the WTA minimum and the `min_k Lr(prev, k)`
  terms use pairwise minimum trees rather than serial priority chains, keeping
  the critical path shallow.
- **Bit-exact golden model** — a MATLAB prototype reproduces the RTL arithmetic
  including the invalid-cost mask, the boundary behaviour and the smallest-`d`
  tie-break, so any RTL change can be regression-checked numerically.
- **Self-contained verification** — four ModelSim testbenches covering algorithm
  equivalence, data-engine behaviour, full-frame control timing and a real-image
  run, all driven by one-command `.do` scripts.

## Repository layout

```
README.md             English documentation (this file)
README.zh-CN.md       Chinese documentation
RTL/                  synthesizable Verilog sources
  sgm_new_4.v          4-path SGM PE: census matching cost, aggregation, WTA, output timing
  sgm_new_3.v          compatibility wrapper around sgm_new_4
  sgm_new_5.v          compatibility wrapper around sgm_new_4
  sgm_data_engine.v    VESA timing, pixel unpack, AXI read FSM, per-camera burst quota
  census_5x5.v         5x5 census transform top level
  matrix_5x5.v         5x5 window generator (used by census_5x5)
  rgb2gray.v           RGB to grayscale converter
  sdp_ram.v            self-written simple dual-port RAM (no vendor IP)
  signal_sync.v        vsync pulse clock-domain-crossing synchronizer
  VESA_AXI_v_3_0.v     VESA/AXI glue used by the data engine

Bench/                ModelSim testbenches
  tb_sgm_new_4_algo.v          RTL vs MATLAB, pixel by pixel (32x12, D=32)
  tb_sgm_new_4_img.v           real-image frame verification (640x480, D=32)
  tb_sgm_new_4.v               640x480 control / state-machine regression
  tb_sgm_data_engine_func.v    data-engine functional check
  tb_rgb2gray.v                RGB to grayscale check
  tb_sgm_data_engine.v         earlier auto-generated bench, superseded - kept for reference
  rgb2gray.f                   AutoVSP bench script for rgb2gray + sgm_data_engine

Verification_model/   MATLAB golden model and generators
  sgm_4path_prototype.m        bit-exact SGM reference for the small configuration
  sgm_img_flow.m              census stimulus + reference generator for the real image
  sgm_img_export.m            DUT hex to PNG conversion and comparison metrics
  test_l_census.hex           32x12 stimulus produced by sgm_4path_prototype.m
  test_r_census.hex
  test_exp_disp.hex           32x12 expected disparity
  test_got_disp.hex           captured DUT output for that configuration
  axi_mem_test_model.v        optional AXI memory model (not instantiated by default)

Simulation/           simulation flows and helper scripts
  compile.do                 compile everything, load tb_sgm_new_4
  compile_algo.do            algorithm check against the MATLAB reference
  compile_data_engine.do     data-engine check
  compile_img.do             640x480 real-image run
  run_img_640x480.do         re-run the already compiled real-image test
  run_sim.bat                one-click Windows launcher
  run_iverilog.sh            open-source flow: build and run with Icarus Verilog
  run_verilator.sh           open-source flow: build and run with Verilator
  verilator/sim_main.cpp     C++ top level used by the Verilator flow
  wave.do                    waveform setup
  verify_outputs.py          compare DUT hex against the MATLAB hex
  modelsim.ini               minimal project library mapping (see note below)

test_img/             input stereo pair and recorded results
  gray/left_gray_resize.png    640x480 left image
  gray/right_gray_resize.png   640x480 right image
  disparity/                   PNG renders, diff maps and the verification reports

docs/                 supporting analysis
  BRAM_RESOURCE_ANALYSIS.md    block RAM budget and max search range per device

formal/               SymbiYosys properties
  sgm_addr_bounds.sv           formal model of the row-buffer address arithmetic
  sgm_legacy_addr.sv           pre-fix address expression, kept as a counterexample demo
  README.md                    how to run and what is proved
```

## Algorithm

### Census transform

Both images are converted to 24-bit census vectors over a 5×5 window. The bit
order matches the RTL: `bit23` is window position `p11`, `bit0` is `p55`, and the
centre pixel `p33` is excluded. The outer two rows and columns are forced to
zero, mirroring the boundary behaviour of `census_5x5`.

### Matching cost

The matching cost is the Hamming distance between the left and right census
vectors. For the left-mask, any `col < d` is assigned the invalid cost
`SGM_INVALID_COST = 48`.

### 4-path aggregation

Each path refers to the position of the *previous* pixel relative to the current
one:

| Path | Direction | Storage |
|---|---|---|
| `Lr0` | `(r, c-1)` horizontal left | registers |
| `Lr1` | `(r-1, c-1)` up-left | shared dual-port RAM, ping-pong row banks |
| `Lr2` | `(r-1, c)` up | shared dual-port RAM, ping-pong row banks |
| `Lr3` | `(r-1, c+1)` up-right | shared dual-port RAM, ping-pong row banks |

When the previous vector is at an image boundary it is taken as all zeros, which
degenerates to `Lr = C`. The recurrence is the standard SGM one:

```text
Lr(p,d) = C(p,d)
          + min( Lr(prev,d),
                 Lr(prev,d-1) + P1,
                 Lr(prev,d+1) + P1,
                 min_k Lr(prev,k) + P2 )
          - min_k Lr(prev,k)
```

The aggregated cost is `Lr0 + Lr1 + Lr2 + Lr3`. The winner-take-all stage selects
the smallest cost and breaks ties by choosing the **smallest** disparity.

### RTL configuration

| Parameter | Default | Meaning |
|---|---|---|
| `IMG_WIDTH` | 640 | frame width in pixels |
| `IMG_HEIGHT` | 480 | frame height in pixels |
| `MAX_MATCH_DEPTH_WIDTH` | 5 | log2 of the number of disparity levels (`D = 32`) |
| `SGM_P1` | 3 | small-disparity-change penalty |
| `SGM_P2` | 24 | large-disparity-change penalty |
| `SGM_INVALID_COST` | 48 | cost for the left-masked region |

## Verification

All results below were produced with ModelSim SE-64 2020.4; the reference data
was generated with MATLAB R2023a.

### Algorithm equivalence — `tb_sgm_new_4_algo`

Streams a 32×12, `D = 32` census pair through `sgm_new_4` and compares every
output disparity against `test_exp_disp.hex`.

```text
pixels captured           : 384 / 384
disparity_hsync pulses    : 12 (expect 12)
disparity_vsync pulses    : 1 (expect 1)
mismatching pixels        : 0 / 384
mismatch rate             : 0.000 %
MAE                       : 0.0000
max abs error             : 0
RESULT: PASS (error <= 5%)
```

### Data engine — `tb_sgm_data_engine_func`

```text
camera1 AXI bursts  : 4 (expect 4)
camera2 AXI bursts  : 4 (expect 4)
wrong burst length  : 0
wrong address step  : 0
camera1 rd_req beats: 8 (expect 8)
camera2 rd_req beats: 8 (expect 8)
first frame FSM -> IDLE: yes
first pixel RGB     : F8 00 00 (expect F8 00 00)
RESULT: PASS
```

### Full-frame control regression — `tb_sgm_new_4`

```text
census_rd_en pulses       : 307200 / 307200
FSM IDLE->FRAME_START->FRAME_BUSY->FRAME_END->IDLE : pass
second frame re-trigger   : pass
PASS: 12, FAIL: 0
RESULT: ALL TESTS PASSED!
```

### Real-image verification — `tb_sgm_new_4_img`

```text
sgm_new_4 real-image check : W=640 H=480 D=32
pixels captured           : 307200
disparity_hsync pulses    : 480 (expect 480)
disparity_vsync pulses    : 1 (expect 1)
mismatching pixels        : 1 / 307200
mismatch rate             : 0.000 %
MAE                       : 0.0001
max abs error             : 27
RESULT: PASS (error <= 1%)
```

The single mismatch is the last pixel of the frame `(r = 479, c = 639)`. Every
other pixel is bit-exact against MATLAB. The metrics are recorded in
[`test_img/disparity/comparison_metrics.txt`](test_img/disparity/comparison_metrics.txt)
and discussed in
[`test_img/disparity/simulation_report.md`](test_img/disparity/simulation_report.md).

| MATLAB reference | RTL output |
|---|---|
| ![MATLAB disparity](test_img/disparity/matlab_disparity_color.png) | ![RTL disparity](test_img/disparity/dut_disparity_color.png) |

| Pixel difference |
|---|
| ![Difference heat map](test_img/disparity/disparity_diff_heatmap.png) |

### Why parts of the disparity map are smeared

The renders are sharp over most of the frame but fade into smooth, flat patches
over the foreground objects. That is **search-range saturation, not a matching
error**.

The reference configuration uses `D = 32` (`MAX_MATCH_DEPTH_WIDTH = 5`), so the
only representable disparities are `0 … 31`. Wherever the true disparity of the
scene is larger — anything closer than the distance the 31-pixel offset
corresponds to — the winner-take-all stage cannot report the real value and
returns the largest legal one, `31`. Those pixels collapse onto a constant
plateau, which renders as an even block of colour instead of a depth gradient.

The disparity histogram shows it directly:

| Observation | Value |
|---|---|
| Pixels pinned at the maximum `d = 31` | 26,233 — **8.54 %** of the frame |
| Histogram bins `d = 26 … 31` | 9,908 → 12,227 → 14,021 → 16,150 → 19,452 → **26,233** |
| `d = 31` pixels fully surrounded by `d = 31` | 25.1 % — solid plateaus, not speckle |
| Histogram mode | `d = 11` at 29,532 pixels |

A natural disparity distribution decays after its mode. Here it **climbs
monotonically toward the boundary**, gaining 165 % from `d = 26` to `d = 31`:
the tail of the true distribution has nowhere to go and is piled up on the last
legal value. The `P2 = 24` smoothness penalty then spreads each plateau across
object boundaries, which is why the saturated regions look soft rather than hard
clipped.

**This is a configuration limit, not an implementation defect.** RTL and the
MATLAB reference agree on 307,199 of 307,200 pixels, so both produce exactly the
same saturated map. Raising `MAX_MATCH_DEPTH_WIDTH` from 5 to 6 or 7 doubles or
quadruples the range (`D = 64` / `D = 128`); the block RAM analysis shows even
`D = 128` fits the smallest listed device, so 32 levels is a deliberate default
chosen to keep the regression small, not a hardware ceiling. The full discussion
is in
[`test_img/disparity/simulation_report.md`](test_img/disparity/simulation_report.md).

### Re-running the frame with `D = 128`

The same pair was re-run with `MAX_MATCH_DEPTH_WIDTH = 7` (`D = 128`) — the MATLAB
reference was regenerated with `sgm_img_flow(640, 480, 128)` and the RTL
simulated again. The clipping was the only problem:

| Metric | `D = 32` | `D = 128` |
|---|---|---|
| Disparity range used | 0 … 31 | 0 … 127 |
| Mean disparity | 18.479 | 24.359 |
| Pixels pinned at the maximum | 26,233 (8.54 %) | 12 (0.004 %) |
| Histogram near the top | climbs toward 31 | decays: 125 → 20, 126 → 16, 127 → 12 |
| RTL vs MATLAB mismatch | 1 / 307,200 | 1 / 307,200 |

Scored against the `D = 128` reference, the `D = 32` result is wrong over a third
of the frame — far more than the 8.54 % that were visibly pinned, because the
clipped costs also perturb their neighbours:

| `D = 32` versus `D = 128` reference | Value |
|---|---|
| Identical pixels | 199,688 (65.0 %) |
| Mean absolute error | 5.917 disparity |
| Error > 8 disparity | 70,703 (23.0 %) |
| Error > 16 disparity | 46,005 (15.0 %) |

![D = 32 versus D = 128](test_img/disparity/comparison_d32_vs_d128.png)

All four panels share a **common 0–64 disparity colour scale**, so a given
disparity has the same colour everywhere: the left column is the exhausted
search range, the right column the full range, and the two rows agreeing is the
RTL reproducing the reference.

> The `D = 128` RTL run was executed with **Icarus Verilog 12.0** and repeated on
> **Verilator 5.020**, because the ModelSim licence on the development machine is
> no longer valid; the `D = 32` runs used ModelSim. All three report a single
> mismatch, on the same frame-end pixel `(r = 479, c = 639)`.

## Getting started

### Requirements

- **Simulation** — any Verilog simulator that can run the testbench. Three flows
  are provided:
  - ModelSim / QuestaSim (`.do` scripts; the original verification environment),
  - Icarus Verilog (`bash Simulation/run_iverilog.sh`), open source,
  - Verilator (`bash Simulation/run_verilator.sh`), open source and the fastest
    of the three.

  No FPGA vendor tools are required.
- **Reference model** (optional) — MATLAB R2023a with Image Processing Toolbox.

### Run the regressions

The `.do` scripts reference sources through relative paths such as `../RTL`, so
they must be run **from the `Simulation` directory**:

```bat
cd Simulation
vsim -do compile_algo.do           :: algorithm check vs. MATLAB
vsim -do compile_data_engine.do    :: data-engine check
vsim -do compile.do                :: 640x480 control regression
```

On Windows, `Simulation\run_sim.bat` does the same thing in one step and adds
waveforms.

### Simulator support and speed

The testbench is plain Verilog and every flow writes the same `img_got_disp.hex`,
so `sgm_img_export.m` and `verify_outputs.py` work unchanged. Measured on the
640×480 frame at `D = 128` (307,200 pixels):

| Simulator | Command | Time | Result |
|---|---|---|---|
| Icarus Verilog 12.0 | `bash run_iverilog.sh 7` | 2,105 s | 1 / 307,200 mismatch |
| Verilator 5.020 | `bash run_verilator.sh 7` | 25–27 s | 1 / 307,200 mismatch |
| ModelSim SE-64 2020.4 | `vsim -do compile_img.do` | original environment | 1 / 307,200 mismatch |

Both scripts take the testbench parameter `MAX_MATCH_DEPTH_WIDTH` (default `5`,
i.e. `D = 32`) plus optional frame width and height, for example
`bash run_verilator.sh 7 640 480`. Verilator needs a C++ top level, which is
provided in `Simulation/verilator/sim_main.cpp`; it also builds in a scratch
directory so that a checkout path containing spaces still works.

### About `Simulation/modelsim.ini`

The repository ships a **minimal** project-local `modelsim.ini` that only maps
the logical library `work` to the relative directory `./work`. It contains no
absolute paths.

ModelSim always loads the `modelsim.ini` from its own installation directory
first — that file defines the pre-compiled `std`, `ieee`, … libraries — and then
applies the local one. Because library locations differ per installation, the
local file deliberately does **not** redefine them:

1. Leave `Simulation/modelsim.ini` as it is, and ModelSim will use its own
   standard libraries. This is the recommended setup.
2. If you need extra or relocated libraries, add them to `Simulation/modelsim.ini`.
3. To use your existing library configuration unchanged, point the simulator at
   your own file and ignore the project one:

   ```bat
   vsim -ini <path-to-your-modelsim.ini> -do compile.do
   ```

If ModelSim reports an `INIVersion` mismatch, update or delete the `[Version]`
entry at the top of the file; the tool will rewrite it to match your release.

### Regenerating the reference and stimulus data

The large generated files are **not stored in this repository**. Regenerate them
before running the real-image flow:

1. Small configuration (32×12) — produces `test_l_census.hex`, `test_r_census.hex`
   and `test_exp_disp.hex`:

   ```matlab
   run('Verification_model/sgm_4path_prototype.m')
   ```

2. Real-image configuration (640×480) — produces `img_l_census.hex`,
   `img_r_census.hex`, `img_exp_disp.hex`, the MATLAB render PNGs and
   `img_reference.mat`. All paths are resolved relative to the script:

   ```matlab
   sgm_img_flow
   ```

3. Run the DUT, then turn its hex dump into images and metrics:

   ```bat
   cd Simulation
   vsim -do compile_img.do
   cd ..
   matlab -batch "sgm_img_export"      :: DUT hex -> PNG + metrics
   python Simulation\verify_outputs.py :: optional numeric cross-check
   ```

`sgm_img_export.m` overwrites the PNG renders and `comparison_metrics.txt` in
`test_img/disparity`.

## Implementation notes

### Row-buffer address fix for non-power-of-two widths

`sgm_new_4` originally formed the three path-RAM addresses as
`{ram_row_bank, stage4_col_d1}`. For a non-power-of-two `IMG_WIDTH` that bit
concatenation adds `bank * 2^COL_CNT_WIDTH` instead of `bank * IMG_WIDTH`, which
overflows `MEM_DEPTH = 2*IMG_WIDTH`; for 640×480 the address could reach 1663
with a depth of 1280. The address logic now uses an explicit
`PATH_RAM_BANK_OFFSET = IMG_WIDTH` with every operand extended to `PATH_RAM_AW`
bits:

```verilog
lr1_wr_addr = (ram_row_bank ? PATH_RAM_BANK_OFFSET : 0) + stage4_col_d1_ext;
lr1_rd_addr = ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : 0)
            + (stage4_col_d1_ext - 1);
```

Regression after the fix: `tb_sgm_new_4_algo` 0/384 mismatches,
`tb_sgm_new_4_img` at 640×12 0/7680, `tb_sgm_new_4_img` at 640×480 1/307200 —
all PASS.

### Critical-path optimisation

- `Lr1`/`Lr2`/`Lr3` share one `sdp_ram` instead of three, addressed as
  `{path_id, bank, col}` (`MEM_DEPTH = 3 * 2 * IMG_WIDTH`) and selected by the
  existing stage4/stage6 one-hot time slots.
- The WTA minimum is a log2(`D`)-level pairwise tree instead of a `D`-level
  serial priority chain.
- `path_prev_min`, `lr0_prev_min`, `lr0_curr_min` are log2(`D`)-level minimum
  trees, and the 4-way `R_min` is a two-level pairwise compare.
- Every pairwise node uses `<=` with the lower index preferred, which reproduces
  the original first-minimum `<` semantics bit-exactly.

The optimised and original `img_got_disp.hex` are byte-identical. The full
report is in
[`test_img/disparity/optimization_report.md`](test_img/disparity/optimization_report.md).

### Compatibility wrappers

`sgm_new_3` and `sgm_new_5` are thin wrappers around `sgm_new_4` so that existing
top-level instantiations keep working. `tb_sgm_data_engine.v` is an earlier
auto-generated bench that referenced undeclared localparams and did not drive
`pix_clk`/`axi_clk`; it is superseded by `tb_sgm_data_engine_func.v` and kept only
for reference.

### Verilator compatibility of the register arrays

Verilator rejects non-blocking assignments to unpacked arrays inside procedural
`for` loops (`BLKLOOPINIT`). The pipeline registers (`xor_window`, `xor_outcome`,
`popcount_s1`, `popcount_s2`, `hamming_dist`, `Lr0_prev`) are therefore written
from per-element `always` blocks created by an implicit `generate` loop, and the
memory reset in `sdp_ram` uses a blocking assignment.

Keeping the non-blocking semantics is the point: converting those assignments to
blocking changes same-cycle visibility between `always` blocks and produces a
result that is off by one disparity almost everywhere. With the generate form the
output stays bit-exact — 1 mismatch in 307,200, on the same frame-end pixel as
ModelSim and Icarus.

## Formal verification

A small SymbiYosys demo lives in [`formal/`](formal/). It proves that every
enabled shared row-buffer address stays inside the RAM for any legal column
value, and it shows the pre-fix `{bank, col}` bit-concatenation expression
failing with a counterexample (`bank = 1`, `col = 512` gives `1536 > 1280`).

```bash
cd formal
sby -f sgm_addr_bounds.sby     # PASS (k-induction)
sby -f sgm_legacy_addr.sby     # FAIL with the counterexample - this is the demo
```

See [`formal/README.md`](formal/README.md) for the property, the assumptions and
the tool setup.

## Resource footprint and porting

The reference configuration (640×480, `D = 32`) needs
`3 paths × 2 row banks × 640 × 32 × 6 bit = 737,280 bit` of row buffer — exactly
**40 × 18 Kb block RAMs**. The aggregation itself needs no DSP blocks.

If the cost buffer is instead organised as **one disparity level per 18 Kb block
RAM** (one 6-bit cost word per pixel, carried in the block's 9-bit mode), the
largest VESA resolution that keeps a level inside a single block is
**2048×1152 (QWXGA)** — 2048 words × 9 bit = 18,432 bit, exactly 100 % of the
block. At that resolution the theoretical maximum search range, capped at 90 %
block RAM utilisation, is:

| Device | Vendor | 18 Kb blocks | Max `D` (2^k) | Range / frame width |
|---|---|---|---|---|
| PG2L50H | Pango Logos-2 | 170 | 128 | 6.25 % |
| PG2L100H | Pango Logos-2 | 310 | 256 | 12.5 % |
| PG2L200H | Pango Logos-2 | 830 | 512 | 25 % |
| XC7Z020 | AMD Zynq-7000 | 280 | 128 | 6.25 % |
| XC7K325T | AMD Kintex-7 | 890 | 512 | 25 % |

All five parts support splitting a 36 Kb block into two independent 18 Kb
blocks, so the 18 Kb accounting above applies directly. The full derivation,
the 1920×1080 and 3840×2160 cases and the assumptions behind them are in
[`docs/BRAM_RESOURCE_ANALYSIS.md`](docs/BRAM_RESOURCE_ANALYSIS.md).

## License

This project is released under the [MIT License](LICENSE).

Copyright (c) 2026 iseealurt

MATLAB and ModelSim/QuestaSim are commercial products of their respective
owners; they are only used here as development tools and are not distributed
with this repository.
