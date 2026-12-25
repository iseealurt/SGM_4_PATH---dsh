# M3 `full_rtl` compile / feasibility probe — result

**Status: PASS (compile + boot-only smoke).** Real frozen D64 SGM core elaborates and builds
inside `tb_soc_link` with Verilator 5.020. No shared RTL or shared scripts were modified.

Probe script (isolated, parameterizable): `bench/build_full_rtl_probe.sh`
(does **not** touch `bench/build_verilator.sh`, `tb_soc_link.sv`, `runner/soclink/*`, `soc_top.sv`,
`soc_sgm_bridge.sv`, `hw/sgm_d64/**`).

## Reproduce

```bash
# WSL Ubuntu, Verilator 5.020, g++ 13.3.0, 16 vCPU
cd "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/bench"
JOBS=4 bash build_full_rtl_probe.sh /root/sgm_sim/link/build/full_rtl_probe
# env: JOBS=4  EXTRA_FLAGS=""  LINT_ONLY=1  KEEP=1 ; arg1 = OUT_DIR
```

Outputs in `/root/sgm_sim/link/build/full_rtl_probe/` (WSL ext4, outside `/mnt/e`):

| file | contents |
|---|---|
| `obj/Vtb_soc_link` | binary, 1,305,808 B (ELF x86-64), `obj/` = 152 MB |
| `build_full_rtl_probe.log` | full verilator/make output |
| `sources.txt` | exact verilator argv + ordered source list |
| `source_sha256.txt` | sha256 of SGM RTL, RAM wrappers, tb, soc_top/bridge, script |
| `timing.txt` | rc + wall time |
| `boot_smoke.log` | no-`+E2E` boot-only run log |
| `lint_sgm_wall.log` | SGM-only `-Wall` lint pass |

## Measured results

| item | result |
|---|---|
| compile #1 (15:32:59, `-j 4`) | rc=0, wall **10.0 s** (rounded to seconds) |
| compile #2 (15:34:48, fresh `obj/`, `-j 4`) | rc=0, wall **13.95 s** (`wall_ms=13954`) |
| binary | `/root/sgm_sim/link/build/full_rtl_probe/obj/Vtb_soc_link` |
| boot-only smoke (no `+E2E`) | rc=0, `SOCLINK_M0A_DONE errors=0 at 4223083000`, **15.24 s** wall, 4.223 ms sim, max RSS 27,984 KB |
| boot checks | `boot_locks PASS`, `boot_uart_ping PASS`, `boot_status_reply PASS` |

Boot smoke is **SGM idle** (reset only): it verifies that the real core does not break SoC
reset/UART/boot, not that a frame computes correctly. No `+E2E` run was performed.

## Source list (full_rtl vs raw/full_stub)

Same SoC set as `build_verilator.sh` (all `hw/soc/rtl/*.sv` except `soc_ov5640_init.sv` and
`soc_ov5640_table.sv`, plus `rgb2tmds.v`, `tmds_encoder.v`, the 9 verilog-axi RTL files and
`hwsim/{gtp_prims_sim,soc_pll_sim,outputserdes_sim,ddr3_std_sim,soc_ov5640_init_sim}.sv`),
with the SGM stub **removed** and these added:

* `hw/sgm_d64/rtl/sgm_pkg.sv` (first)
* `hw/sgm_d64/rtl/sdp_ram.sv`
* `hw/sgm_d64/rtl/census_5x5_stream.sv`, `census_5x5_stream_fpga.sv`
* `hw/sgm_d64/rtl/sgm_async_fifo.sv`
* `hw/sgm_d64/rtl/sgm_backend.sv`, `sgm_backend_fpga.sv`
* `hw/sgm_d64/rtl/sgm_core.sv`, `sgm_datapath.sv`
* `hw/sgm_d64/rtl/sgm_axil_ctrl.sv`, `sgm_axil_top.sv`
* `<workspace>/RTL/sgm_pango_ram_sim.sv` (module `sgm_pango_ram`)
* `<workspace>/RTL/sgm_pango_ram_2clk_sim.sv` (module `sgm_pango_ram_2clk`)

**Deliberately NOT compiled:** `hwsim/sgm_axil_top_stub.sv` (and `sgm_axil_top_full_stub.sv`),
`hw/sgm_d64/rtl/sgm_pango_ram_pango.sv`, `sgm_pango_ram_2clk_pango.sv`, `hw/sgm_d64/ip/**`
(Pango DRM IP), `sgm_datapath_dualclk.sv` (unused: `sgm_axil_top` inlines its own CDC).
`census_5x5_stream.sv` / `sgm_backend.sv` are compiled but not elaborated while
`USE_FPGA_BACKEND=1` selects the `_fpga` branches.

Notes:
* `soc_top.sv` instantiates `sgm_axil_top #(.MAX_MATCH_DEPTH_WIDTH(6), .USE_FPGA_BACKEND(1))`;
  the core's module default is also `USE_FPGA_BACKEND=1`, `MAX_MATCH_DEPTH_WIDTH=6`. No
  parameter change or wrapper change was needed.
* No duplicate module names in the probe list. `outputserdes`, `sgm_axil_top`,
  `soc_ov5640_init` remain resolved by the same hwsim/exclusion rules as the other profiles.
* The behavioral RAM stand-ins are generic over `WIDTH`/`AW` and cover every configuration
  used by the frozen RTL: `sgm_pango_ram` 17/41/28/58 x AW=10 (census rows x8, raw0..3, r1_0..2,
  r2, left, out0/1) and `sgm_pango_ram_2clk` 16/64 x AW=9 (input/output async FIFOs).
  These exact wrappers are already used by the existing `Bench/fpga/run_axil_stream.sh d64`
  and `Bench/datapath/run_fpga_datapath_d64.sh` benches.

Evidence the real core (not a stub) is in the binary: generated
`obj/Vtb_soc_link___024root.h` contains `tb_soc_link.dut.u_sgm.u_datapath.u_core` with
`ssum_r` = 576 bits (D=64 × SUM_WIDTH=9), `g_fpga_census.u_census` with 8 `g_row[0..7].u_row`
RAM instances, and the backend FPGA RAMs; the log's UNOPTFLAT warnings point into
`u_sgm.u_datapath.u_core.g_wta_lvl` / `g_pmin_final_path`.

## Warnings

Full SoC build (`-Wno-fatal -Wno-lint -Wno-style`, same flags as the other profiles): **0 errors**,
**20 × INITIALDLY** (all in `tb_soc_link.sv` `initial` blocks, pre-existing) and
**6 × UNOPTFLAT**:
* 2 × `third_party/verilog-axi/rtl/priority_encoder.v` (`stage_valid`, `stage_enc`) — pre-existing
* 1 × `rtl/tmds_encoder.v` (`q_m`) — pre-existing
* 3 × `hw/sgm_d64/rtl/sgm_core.sv` `widx_lvl`, `wcost_lvl`, `pmin_lvl` (lines 559–561) —
  false combinational-loop reports on the WTA/Pmin tree arrays. Compiles and boots; only a
  possible simulation-speed cost (Verilator settles those blocks iteratively).

SGM-only `verilator --lint-only --top-module sgm_axil_top -Wall -Wno-fatal -Wno-DECLFILENAME`:
0 errors, 27 WIDTHTRUNC + 27 WIDTHEXPAND (constant/parameter width truncations, unused-signal,
etc., typical for this frozen RTL), 9 UNUSEDSIGNAL, 3 UNUSEDPARAM, same 3 UNOPTFLAT.
No latch, UNOPTFLAT, or unsupported-feature blocker. Nothing to fix in shared RTL.

## Runtime risk (estimate, not an E2E measurement)

* Idle SoC boot smoke: 4.223 ms sim / 15.24 s wall ≈ **0.24–0.28 ms simulated time per wall second**.
* Existing standalone D64 AXI-Lite stream bench (`Bench/fpga/logs/tb_axil_stream_d64.log`,
  same frozen RTL + same RAM sim wrappers) reports `STREAM DONE words=307200 cycles=2981101
  fps=33.5447 status=00000002 PASS`, i.e. one 640x480 D64 frame = **2.98 M AXI cycles = 29.8 ms sim**
  at 100 MHz in that standalone setup.
* E2E adds camera/DDR/display/rect/LUT traffic and SGM active switching. At the idle rate above,
  30 ms sim ≈ 110 s wall before SGM logic cost; expect **roughly 2–6 min per pair**, multi-pair
  runs proportionally longer (guard with `max_wall_s`: current e2e scenario uses 1200 s; for
  `full_rtl` set ≥1800–3600 s or run 1-pair only and asynchronously with `wait=false`).
  The E2E watchdog is 400 ms sim (`tb_soc_link.sv`), so a pathological run self-terminates.
* Do **not** put `full_rtl` E2E in the default regression loop; keep it as an opt-in profile.
  Build itself is cheap (~14 s, 152 MB obj, 28 MB RSS at run).

## Recommendation for `build.py` / `build_verilator.sh` integration

Observed state of the shared scripts (read-only): `build_verilator.sh` already takes
`[PROFILE]` and supports `raw_axiram` / `full_stub`; `build.py` already hashes
`soclink-build/<profile>` and calls the script as `outdir profile`. Suggested minimal addition:

1. `build_verilator.sh`: add case `full_rtl)` — `SGM_STUB=""` and append `SGM_SV` + wrappers
   (the exact list above; `$ROOT` / project / workspace-relative paths as in the probe script).
   Guard that the stub array is empty for `full_rtl`; keep `-Wno-fatal -Wno-lint -Wno-style`,
   `-j 4`, `--timescale 1ns/1ps`, `--Mdir "$OUT_DIR/obj"`.
2. `build.py`:
   * `PROFILE_STUB` → allow `"full_rtl": None` (skip the stub entry in `_source_paths`);
   * `_source_paths("full_rtl")`: append the 11 `hw/sgm_d64/rtl/*.sv` files above (project-relative:
     `proj / "hw" / "sgm_d64" / "rtl" / ...`) and the two wrapper files at
     `proj.parents[1] / "RTL" / "sgm_pango_ram_sim.sv"` and `sgm_pango_ram_2clk_sim.sv`
     (`proj.parents[1]` is the workspace root, i.e. `bench_dir.parents[6]`; they live outside
     the project and **must** be hashed because they are part of the build).
   * cache key: the existing `b"soclink-build/" + profile` prefix already separates the profile;
     adding the SGM sources/wrappers to `_source_paths` makes any SGM edit invalidate the cache.
     `outdir = /root/sgm_sim/link/build/<hash[:12]>` remains valid; binary at
     `<outdir>/obj/Vtb_soc_link`. (If a separate dir is preferred:
     `/root/sgm_sim/link/build/full_rtl/<hash[:12]>` — both are on WSL ext4, not `/mnt/e`.)
     Do not include `build_full_rtl_probe.sh` in the hash if the real build is driven by
     `build_verilator.sh`; do include whichever script actually runs.
   * `wsl.run_wsl(["bash", script, outdir, profile], timeout=1800)` already fits (build ~14 s).
3. Runner plumbing still to point at the profile (in flux when probed): `jobs.py` calls
   `build.ensure_built(job_dir)` at lines 276/388 → needs the scenario profile argument;
   `validate.py` `KNOWN_PROFILES` and `mcp_server.py` profile list need `full_rtl`; new
   `scenarios/e2e_full_rtl_1pair.yaml` with `profile: full_rtl`, 1 pair, generous
   `limits.max_wall_s` and `max_sim_time_ms: 400` (keeps the tb watchdog).
4. Optional: keep `bench/build_full_rtl_probe.sh` as the reference/file-list documentation, or
   delete after folding into `build_verilator.sh`.

### Integration snippet (source list only; not applied to shared files)

```bash
# in build_verilator.sh
SGM_FULL_SV=(
  "$PROJ/hw/sgm_d64/rtl/sgm_pkg.sv" "$PROJ/hw/sgm_d64/rtl/sdp_ram.sv"
  "$PROJ/hw/sgm_d64/rtl/census_5x5_stream.sv" "$PROJ/hw/sgm_d64/rtl/census_5x5_stream_fpga.sv"
  "$PROJ/hw/sgm_d64/rtl/sgm_async_fifo.sv"
  "$PROJ/hw/sgm_d64/rtl/sgm_backend.sv" "$PROJ/hw/sgm_d64/rtl/sgm_backend_fpga.sv"
  "$PROJ/hw/sgm_d64/rtl/sgm_core.sv" "$PROJ/hw/sgm_d64/rtl/sgm_datapath.sv"
  "$PROJ/hw/sgm_d64/rtl/sgm_axil_ctrl.sv" "$PROJ/hw/sgm_d64/rtl/sgm_axil_top.sv"
  "$WS/RTL/sgm_pango_ram_sim.sv" "$WS/RTL/sgm_pango_ram_2clk_sim.sv"
)
# full_rtl: SGM_CORE_FILES=("${SGM_FULL_SV[@]}") ; others: SGM_CORE_FILES=("$SGM_STUB")
```

(`PROJ` = project root `.../sgm_4_path_dsh`, `WS` = workspace root that holds `RTL/`.)

## Key input hashes for the passing probe build

```
30feb3abddd4c0602d9ffdbd37fd52614f848cbd3c16f64877cae403520bba1e  sgm_axil_top.sv
453b1dd6ea166494a64ba4089f43e3e7da96a551585029637f5c06385e9442cb  sgm_datapath.sv
bec9af33c7fa12161fc50770b8bb7643574f4f09a51cad25213ec416b3d81fcf  sgm_core.sv
b0bf185cad39cf99c39bbe7d45cf6418b554c4e9dad416b90f9cccc2abaeac4d  sgm_backend_fpga.sv
6ab47f21ac5008e8e5051c3ad0a9b0ef4a1cc244f7fcba558f19213336d27f61  RTL/sgm_pango_ram_sim.sv
e5994ee04fc99ff30f72a2d29d732beee6aaf54194245b554fca4ffc38b40826  RTL/sgm_pango_ram_2clk_sim.sv
1002032e89e4c306fe485ae1a03d229e2b89340d3ff4d149962e02eef6b74f5b  bench/tb_soc_link.sv
118387c8eec8f03ac4031ef7c9b74205deb26a28052933ad867e66c3e2e54d42  hw/soc/rtl/soc_top.sv
e04064c6e05383ead835bccd896f8c1496f9441e6a88ae9f6b85544e2caf47c0  hw/soc/rtl/soc_sgm_bridge.sv
```
