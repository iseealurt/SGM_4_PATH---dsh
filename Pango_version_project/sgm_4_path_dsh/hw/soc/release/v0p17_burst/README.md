# SoC top v0.17-BURST release artifacts (2026-12-26)

This directory freezes the PDS 2025.2 implementation artifacts after the AXI
transaction-granularity optimizations (rect LUT/source row bursts, SGM input DMA
bursts, 4KB-safe pseudo mask bursts) with `axi_interconnect` left untouched.

- `soc_top_v0p17_burst.sbit` — final bitstream, PDS 2025.2, PG2L200H-6-FBB676
  - SHA-256: `49153686ae85883e58348dc0a96d6c295c6f07bb3035fdbc3493f5558aee1d0b`
  - PDS PnR via `pdsflow` job `20261226-021256-518a`: passed, exit 0, wall
    1642.62 s (`Process "Generate Bitstream" done.`). Note: this PnR ran
    concurrently with the full_rtl Verilator regression, hence the longer wall.
- `report_timing_v0p17_burst.rtr` — post-route timing report
  - **Design Summary: All Constraints Met.**, 0 violated paths
  - Setup Slow worst +0.103 ns; all Setup/Hold/Recovery/Removal/MPW/Skew
    slow+fast groups have 0 failing endpoints
  - Skew `soc_pix_clk148m5 → soc_tmds_clk742m5`: slow WNS +0.232, fast +0.102;
    reverse +0.137 / +0.723
  - Resources: CLMA 14,886/30,075 (50%), LUT 45,419/120,300 (38%),
    FF 48,509/240,600 (21%), DRM(grid) 118/415, APM(grid) 4/370,
    GPLL 4/10 (free 6), PPLL 2/10, HSSTLP_PLL 0/4
  - (RTL burst buffers/muxes add ~3,077 CLMA / ~12,086 FF vs v0.16-FULL;
    still ample resource margin.)

## RTL changes in this version

- `soc_rect_engine.sv`: LUT row and source row fetches use 5 × 8-beat
  (ARLEN=7, 256 B) bursts per eye per row instead of 40 single-beat reads.
  Writes remain single-beat AWLEN=0.
- `soc_sgm_in_dma.sv`: reads left/right CORR gray in 8-beat bursts (256 B)
  per 256 pixels, buffering in lbuf/rbuf then pushing 256 pixel pairs;
  19,200 single-beat ARs/pair → 2,400 bursts.
- `soc_pseudo_writer.sv`: mask row reads use 3-beat bursts (96 B) where safe;
  `mask_burst_safe` checks (address[11:0] + 96) <= 4096 and falls back to three
  single-beat reads for rows crossing a 4 KB boundary (48 single-beat ARs left).
- `axi_interconnect.v` was **not** modified.
- 4 KB boundary check: 4,800 rect LUT bursts + 4,800 rect source bursts +
  2,400 SGM input bursts checked offline with `(addr & 0xFFF)+len <= 4096`:
  0 violations. The pseudo mask burst has an explicit 4KB-safe gate.

## Verification evidence (same RTL)

- `e2e_full_stub_real_1pair` PASS (11/11 checks), job `20261226-010651-d0c0`,
  wall 432.58 s, sim 174.87 ms, **0 incomplete frames** (before optimization:
  624.9 s, 258.13 ms, 8 incomplete frames).
  - 160 ms perf probe job `20261226-000159-a876`: AR 134,496 → 59,572;
    AR len0 91,296 → 48; display m_ar_stall 1,597,480 → 776,749 cycles;
    incomplete frames 8 → 0; average bytes ≈231 MB/s (still ~5.6% of peak).
- `e2e_full_rtl_1pair` PASS (11/11 checks), job `20261226-021256-b427`,
  wall 866.2 s, sim 191.52 ms, **0 incomplete frames**; PSEUDO CRC `7844cafb`
  matches the independent real-pair D64 reference golden; valid 301626.
- Raw baseline/regressions: `boot_check`, `e2e_raw_3pairs`, `e2e_raw_real_1pair`
  unchanged protocol; see job results/artifacts for latest run.
- Detailed diagnosis: `hw/soc/sim/reports/PERF_DDR_BANDWIDTH_DIAGNOSIS.md` §6;
  M2/M3 report: `hw/soc/sim/reports/M2_M3_FULL_CHAIN_REPORT.md`.

Known limits: AXI_RAM+latency model, not real DDR3 concurrency/board; identity
LUT only; pin-level TMDS/real camera electrical/QSPI flash not validated.
Older `v0p16_full` / `v0p15_clk4` are superseded by this release.
