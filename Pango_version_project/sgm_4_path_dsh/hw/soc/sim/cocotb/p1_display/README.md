# P1-08 — HDMI / display subsystem cocotb verification (A4)

cocotb 2.1.0 + Icarus Verilog 12.0 (no Verilator, no SV testbench; only a structural
wrapper `tb_top.sv` that instantiates the unmodified RTL and exposes observation probes).

## DUT (all RTL unmodified)

`soc_display_out` (contains `soc_hdmi_timing`, `rgb2tmds`, `tmds_encoder`, `outputserdes`)
+ `soc_display_fetch` + `soc_display_linebuf`, wired exactly like the old golden TB
`hw/soc/sim/cam_tb/tb_display.sv`. `GTP_OSERDES_E2` / `GTP_OUTBUFDS` come from
`hw/soc/sim/cam_tb/stub_serdes.v` (behavioural stubs; see LIMITATION).

Wrapper toplevel: `p1_display_dut` (`tb_top.sv`). Clocks are generated inside the wrapper
(free running: pixel `148.5 MHz` = 6.734 ns period from `#3.367`, fetch/AXI `125 MHz` =
8.000 ns from `#4.000`) so the 2.475M-cycle frame does not pay two Python clock callbacks
per cycle. Resets `rst_pix_n`/`rst_a_n`, `hold_slot_*`/`hold_valid_*` and the AXI4 read-slave
signals (`arready/rdata/rvalid/...`) are driven from cocotb. Packed probes:
`probe0` timing/status, `probe1` dbg/pixel pipeline (rsel, ra, bank, pix565, ...),
`probe2` RGB888 input + 3 TMDS 10-bit encoder outputs, `probe3` fetch/AXI/write-port
signals. Field layouts are documented at the assignments in `tb_top.sv`.

## Files

| file | purpose |
|---|---|
| `run.py` | builds into `~/sgm_sim/p1/p1_display/sim_build`, runs the 4 test modules in parallel subprocesses (default `--jobs 4`, `--jobs 1` sequential), parses `results.xml`, writes `run.log`, prints one `TEST_RESULT` line, exit 0/1 |
| `tb_top.sv` | structural cocotb toplevel wrapper (`p1_display_dut`) + free-running clocks + probes |
| `tb_common.py` | `PatternMemory` (RAW_L/RAW_R/PSEUDO images), event-driven `AxiSlave` (records AR/beats, stall hook), `DisplayTracker` (per-pixel-cycle scoreboard), `Sampler`, AXI log checker, `crosscheck_with_lib_tmds()` |
| `tmds_ref.py` | local bit-exact DVI 1.0 TMDS 8b→10b reference incl. running disparity; lookup tables; cross-checked against `cocotb/lib/tmds_ref.py` |
| `test_full_frame.py` | golden frame 0: all 3 regions enabled, slot 0 — full 2,475,000 pixel cycles |
| `test_slots_frames.py` | 2 frames: mid-frame hold-input change ignored; new slots latched at next frame's `vcnt==68`; frame-1 raw lines from new slot bases |
| `test_disabled.py` | full frame with `hold_valid=(0,1,0)`: left (`en_l=0`) and pseudo (`hold_valid_p=0`) 640×480 black, right correct |
| `test_stall_ready.py` | AXI slave stalls RAW_L row 7 burst 0 for 2200 aclk cycles → line `vcnt=80` black for L/R, then recovery |
| `run.log` | full build + cocotb logs + all `CHECK` lines + `TEST_RESULT` (last run) |
| `BUG.md` | BUG-1 (AXI4 4KB boundary crossing in `soc_display_fetch`): **FIXED** per A0 ruling (task-11) — 270/4320 → 0/7200; includes root cause/fix/regression evidence |
| `old_tb_display.log` | output of the legacy iverilog TB (`cam_tb/tb_display.sv`) re-run on the fixed RTL (`TB_DISPLAY_PASS`) |

## Run

```bash
cd /mnt/e/FPGA\ OBJ/SGM_4_PATH\ -\ dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/cocotb
python3 p1_display/run.py                 # default seed 20261222, jobs=4
python3 p1_display/run.py --seed 1        # any seed; seeds the PSEUDO palette
python3 p1_display/run.py --seed 20261222 --jobs 1   # sequential (~12 min)
```
* Position independent (`__file__`-based paths). Build dir is always WSL-internal
  `~/sgm_sim/p1/p1_display/sim_build` (never builds on `/mnt/e`).
* stdout contains **exactly one line**:
  `TEST_RESULT P1-08 PASS seed=20261222 cycles=54326058 wall_s=192.05 test=p1_display`
  (`cycles` = total simulated time summed over the 4 testcases, in ns; `wall_s` = wall clock).
  Exit code 0 on PASS, 1 on FAIL. Everything else goes to `run.log` (worker logs under
  `~/sgm_sim/p1/p1_display/work/logs/`).
* Every validation point prints `CHECK <name> PASS|FAIL` in `run.log`.
* Seed is passed as `--seed` → env `SEED` → `PatternMemory(seed)` and also to cocotb's
  random seed. Verified with `--seed 1` (stall module re-run PASS).

## Final result (real run in this workspace)

```
$ python3 p1_display/run.py --seed 20261222 --jobs 4        # from cocotb/
TEST_RESULT P1-08 PASS seed=20261222 cycles=54326058 wall_s=192.05 test=p1_display
exit code 0;  run.log: 80 × "CHECK ... PASS", 0 × "CHECK ... FAIL", 4/4 testcases PASS
```
Per module (results.xml `sim_time_duration`):

| module | testcase | sim ns | CHECK PASS | key coverage |
|---|---|---|---|---|
| test_full_frame | p1_display_full_frame | 16,666,697 | 23 | whole frame 2,475,000 cycles; timing, all pixels, all TMDS symbols, AXI 7200 AR / 57,600 beats, 0/7200 4KB crossings |
| test_slots_frames | p1_display_slots_frames | 18,903,731 | 20 | frame 0 full golden + frame 1 raw lines (vcnt 0..150): latch/slot/frame_tog |
| test_disabled | p1_display_disabled_regions | 16,666,697 | 19 | full frame with en=(0,1,0): 307,200 black L + 307,200 black P + 307,200 correct R |
| test_stall_ready | p1_display_stall_ready_toggle | 2,088,933 | 18 | lines 73..79 ok, line 80 all black L/R, recovery lines 83..140 ok, TMDS on actual stream |

`wall_s ≈ 192 s` with 4 parallel workers on this machine (slowest module `test_slots_frames`
~192 s). Sequential estimate: ~175 + 192 + 165 + 25 s ≈ 9.3 min (each module < 4 min).
(Wall times vary with host load; the RTL fix is in `soc_display_fetch.sv`: 5 × 8-beat /
256 B bursts per row, see "FIX-4" below.)

## Acceptance mapping (§5 P1-08) and what was actually checked

**(a) Timing — every pixel cycle of full frames** (2,475,000 samples in `test_full_frame`,
2,807,200 in `test_slots_frames`, 2,475,000 in `test_disabled`, 310,200 in `test_stall_ready`):
* hcnt/vcnt range and sequence; htotal = 2200 (1125 line wraps per frame), vtotal = 1125
  (1 v-wrap per full frame); HSYNC low for hcnt 0..43 then high; VSYNC high for vcnt 0..4;
  DE high for hcnt 192..2111 & vcnt 41..1120; `xpos/ypos` = hcnt-192 / vcnt-41 only in DE;
  `frame_start`, `line_start`; `dbg_x/y/de/hsync/vsync` equal the counters; `frame_tog`;
  `disp_en` values; `fetch_err==0`; all probes have no X after reset.
* checks: `timing_htotal_vtotal_sync_de_positions`, `timing_dbg_x_y_de_sync_line_start`,
  `timing_full_frame_2475000_cycles`, `region_boundaries_vcnt_rows`, ...

**(b) Regions** (full frame, slot 0):
* left `(160,32)` 640×480 = `vcnt 73..552`, right `(1120,32)` same lines, pseudo `(160,562)`
  640×480 = `vcnt 603..1082`: 307,200 pattern pixels each, all 480 rows per region,
  checked every pixel (`pixel_rgb565_vs_golden_patterns` / `regions_each_307200_pattern_pixels`).
* RAW_L pattern `((row&7)<<10)+x`, RAW_R `0x4000+((row&7)<<10)+x` (old golden scenario,
  covers row-dependent mod-8 pattern / bank parity bug regression), PSEUDO = seeded random
  RGB565 32-px blocks varying per row and slot.
* 1,152,000 active pixels outside the regions are black (`black_pixels_outside_regions_1152000`).
* `en_l=0` (hold_valid_l=0): whole 307,200-px left region black, RAW_L never fetched;
  `hold_valid_p=0`: whole 307,200-px pseudo region black, PSEUDO never fetched, while
  right region stays correct (full frame in `test_disabled`).

**(c) Pixel path** (every cycle): region-select `rsel` (comb + registered), `ra == (lx>>2)`,
`pixidx_q`, one-cycle RAM read latency (pix565 compared with previous-cycle pattern),
`bank_q == ~ypos[0]` (odd/even bank), `ok_q` vs `avail_l/r/p` (strict = enabled regions
always available; disabled = unavailable), RGB888 zero-extension
`{R5,000},{G6,00},{B5,000}` on every cycle (from `n≥8`), `de_q/hs_q/vs_q` pipeline.
`ready_toggle`: in `test_stall_ready` the AXI slave holds `arvalid`+`araddr` stable with
`arready=0` for 2200 aclk cycles on `RAW_L row7 burst0 (0x2300)`; line `vcnt=80` (ypos 39,
raw row 7) outputs 640 black pixels in both L and R (avail=0 all line), no tearing — every
line 73..140 is granularly either 640 correct or 640 black; lines 73..79 and 83..140 are
fully correct (black lines measured: 80, 82). AXI log: all 5 bursts of row 7 eventually
served after release, AR stable during stall, all fields `arid=0x51, arlen=7, arsize=5,
arburst=INCR`.
AXI fetch accounting in `test_full_frame`: **7200 AR** (2400 per region = 480 rows × 5 bursts
of 8 beats), `ARLEN=7` (256 B per burst), address = `base + row*1280 + burst*256`
(burst 0..4), **57,600 R beats**, **7200 RLAST**; **0 of 7200 bursts cross a 4KB boundary**
(asserted in `analyze_axi_log` and by `CHECK axi_no_4kb_boundary_crossing_0_of_7200 PASS`;
`test_disabled`: only R, 2400 AR / 19,200 beats / 2400 RLAST; `test_slots_frames` frame 0:
7200 AR / 57,600 beats; frame 1: 79 rows × 5 bursts × 2 regions = 790 AR, addresses from the
new slot bases).

**(d) TMDS** — `probe2` takes `rgb2tmds.pdataoutraw[2:0]` (the `tmds_encoder` 10-bit outputs,
since OSERDES is stubbed): every sampled cycle (from n=8) all 3 lanes are compared against
the reference with the RTL pipeline: 3-cycle latency from `{rgb888, de_q, hs_q, vs_q}`,
per-lane 5-bit wrapping disparity `cnt`, lane 0 = Blue with `c0=hs_q,c1=vs_q`, lanes 1/2
Green/Red with `c0=c1=0`. Full frame: **7,424,976 compared symbols** (= (2,475,000 − 8) × 3, 0 mismatch;
the per-lane sample statistics record 6,220,800 data + 1,204,191 control = 7,424,991 sampled symbols —
the extra 15 are 3 lanes × 5 warm-up samples n=3..7 that are counted but not compared; audit L-3).
All 4 control tokens appear (0x354/0x0AB/0x154/0x2AB counts 49281/341116/220/10780 on lane 0).
`test_slots_frames`: 8,421,576; `test_disabled`:
7,424,976; `test_stall_ready`: 930,576 symbols. The local reference in `tmds_ref.py` is
cross-checked inside `test_full_frame` against A1's `cocotb/lib/tmds_ref.py` (`TmdsEncoder`):
10,240 data/cnt/control cases + 4096-symbol disparity stream agree
(`CHECK tmds_ref_crosscheck_with_cocotb_lib PASS`). (A local fix of the decision-2 disparity
sign was caught immediately by this per-symbol comparison — reference was wrong, RTL right.)

**(e) Frame follow / hold** (`test_slots_frames`): frame 0 starts with slots (0,0,0) /
valids (1,1,1); after the `vcnt==68` latch (at `vcnt=100, hcnt=10`) the TB changes the hold
inputs to slot_l=1, slot_r=2, slot_p=3, hold_valid_p=0. Measured: `disp_raw_*_base` and
`disp_en_*` stay at old values at `vcnt=101/800/1124` (and frame-1 `vcnt=68,hcnt=0`), and
all remaining frame-0 pixels (incl. full pseudo region) are still slot-0 data. `frame_tog`
toggles once per frame at the frame-start `(0,0)` cycle → visible next cycle. At frame 1
`(hcnt=1, vcnt=68)` the bases/en become `0x100000 / 0x600000 / 0xE00000`, `(1,1,0)`.
Frame-1 AXI ARs use new bases (L slot 1, R slot 2, 79 rows fetched, no PSEUDO), frame-1 raw
rows 0..77 (49,920 px each for L/R) display slot-1/slot-2 patterns (2,807,200 samples total).

## FIX-4 (task-11, A0-authorized): soc_display_fetch AXI4 4KB-boundary fix — FIXED

* **Before**: each 1280 B row was read as 3 × 16-beat INCR bursts (`ARLEN=15`, 512 B,
  offsets `burst*512`, 48 beats read, last 8 discarded). Rows with `row%16 ∈ {3,9,15}`
  crossed a 4KB page: full frame **270 of 4320 bursts** violated AXI4 "burst must not cross
  a 4KB boundary" (measured before the fix; see `BUG.md`).
* **Fix** (only `hw/soc/rtl/soc_display_fetch.sv`): each row is read as **5 × 8-beat INCR
  bursts** (`ARLEN=7`, 256 B each, offsets `burst_idx*256`, `burst_idx[2:0]` = 0..4,
  `beat_in_burst[2:0]` = 0..7, `beat_no = burst_idx*8 + beat_in_burst` = 0..39). Row start
  `base + row*1280` is 256B aligned (1280 = 5×256, bases 4KB aligned) → every 256 B burst
  stays inside one 4KB page. State-machine thresholds 15→7 and 2→4, `m_axi_arlen=7`,
  address offset `burst_idx<<8`, `ready_tog` still toggles once per region row after burst 5.
  All 40 beats are written (no discarded beats); data order, pixel values, linebuf write
  addresses (`wa = {beat_no[5:0], slice}`) are unchanged — every pixel/TMDS/linebuf CHECK
  that passed before still passes bit-exactly.
* **Tests updated**: `tb_common.py` (`AxiSlave` expects `ARLEN=7`; `decode_axi_addr` uses
  256B burst units 0..4; `analyze_axi_log` requires bursts 0..4, `ARLEN=7`, and asserts
  4KB crossing count == 0), `test_full_frame.py` (7200 AR / 57,600 beats / 7200 RLAST +
  explicit `axi_no_4kb_boundary_crossing_0_of_7200`), `test_slots_frames.py`,
  `test_disabled.py`, `test_stall_ready.py` (row-7 address 0x2300 unchanged; all 5 bursts
  of row 7 must appear; black lines still [80, 82]).
* **Regression** (real runs):
  * cocotb: `python3 p1_display/run.py --seed 20261222 --jobs 4` → exit 0,
    `TEST_RESULT P1-08 PASS seed=20261222 cycles=54326058 wall_s=192.05 test=p1_display`,
    80 CHECK PASS / 0 FAIL, `INFO AXI 4KB-boundary: 0 of 7200 bursts cross a 4KB boundary`;
    `CHECK axi_bursts_arlen7_addr_4kb_clean PASS :: ar=7200 counts={'L':2400,'R':2400,'P':2400}
    ... cross4k=0`; `CHECK axi_beats_and_rlast_full_frame PASS :: ar=7200 beats=57600
    rlast=7200`.
  * legacy SV TB (`hw/soc/sim/cam_tb/tb_display.sv` via iverilog -g2012 in `~/sgm_sim/disp`,
    generic ARLEN memory model): `TB_DISPLAY_PASS` —
    `INFO display counts: L=307200 R=307200 pseudo=5120 black=474881 errors=0`,
    log saved as `old_tb_display.log`.
* **Result**: 4KB crossings **270/4320 → 0/7200**; functional pixel/TMDS/linebuf results
  unchanged and bit-exact.

## LIMITATION / not covered

* **OSERDES/OUTBUFDS are stubs** (`cam_tb/stub_serdes.v`): `DO=0`, so serial pins
  `tmds_data_p/tmds_clk_p` are constant 0 (`INFO STUB serdes pins: ...`); 10:1 serialisation,
  bit order, `tmds_clk` 742.5 MHz clock, and pin-level `tmds_clk_p/n` are **not** verified.
  TMDS verification is to the `tmds_encoder` 10-bit outputs (`pdataoutraw`), as allowed by
  the plan when using the stub. `tmds_clk` is tied to `pix_clk` in the wrapper (functional
  only). PDS GTP simulation models were not used.
* AXI slave is the cocotb event-driven model (`AxiSlave`), not the real interconnect/DDR3 IP;
  no back-pressure on R beyond the DUT's own `rready`, no SLVERR/out-of-order/multi-ID cases
  (single master, fixed `arid=0x51`). AXI4 4KB-boundary compliance is now asserted
  (`analyze_axi_log` fails on any crossing; 0/7200 measured after the FIX-4 RTL change —
  see `BUG.md` FIXED).
* `frame_mgr` is not in this DUT: `hold_slot_*`/`hold_valid_*` are driven directly by the TB
  (static, or changed mid-frame to test the latch); `frame_tog` is observed but the actual
  acquire implementation is covered by P1-04.
* Reset: `rst_pix_n`/`rst_a_n` are asserted/released directly from cocotb (not through
  `soc_reset_sync`); the 2FF `hold` synchroniser latency and `ready_tog` sync are covered
  only via normal operation, not metastability/CDC jitter.
* Frame 1 in `test_slots_frames` stops at `vcnt=150`, so frame-1 pseudo region (with
  `en_p=0`) and frame-1 `en_p=0` black pixels are **not** displayed; `en_p=0 → black` for the
  pseudo region is covered in full by `test_disabled` (frame 0, 307,200 px).
* Clock periods are rounded to ps (`#3.367` → 148.50 MHz, `#4.000` → 125 MHz); no timing
  checks/CDC analog effects. No random back-pressure/seed-randomised timing (seed only
  randomises the PSEUDO palette); deterministic fixed test images.
* Only one whole frame per full-frame module; 2-frame transition checks 78 raw lines of
  frame 1. Total simulated 54.3 ms across 4 modules (~8.6M pixel-clock cycles sampled).
