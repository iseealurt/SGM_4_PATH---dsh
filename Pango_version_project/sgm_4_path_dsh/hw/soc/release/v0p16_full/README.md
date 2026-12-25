# SoC top v0.16-FULL release artifacts (2026-12-25)

This directory freezes the PDS 2025.2 implementation artifacts after the full-chain
integration fix (SGM bridge boot-time auto-init). It includes the RTL change in
`hw/soc/rtl/soc_sgm_bridge.sv` and the M2/M3 full-chain verification baseline.

- `soc_top_v0p16_full.sbit` — final bitstream, PDS 2025.2, PG2L200H-6-FBB676
  - SHA-256: `0C1FFDF39EFD78CC5F5B3EBD37593C6008F180177BCB44B654EAA5CDC19C8164`
  - PDS PnR via `pdsflow` job `20261225-161243-f215`: passed, exit 0, wall 1128.71 s
    (`Process "Generate Bitstream" done.`); 2026-12-25 16:12:43 → 16:31:28
  - Build snapshot: `hw/soc/build/pdsflow_jobs/20261225-161243-f215/`
- `report_timing_v0p16_full.rtr` — post-route timing report
  - **Design Summary: All Constraints Met.**, 0 violated paths
  - Setup (Slow) worst slack rows: `rst_clk` +4.437, `ddrphy_sysclk` +0.625,
    `ddrphy_sysclk→phy_dq_sysclk_0` +0.127, `→phy_dq_sysclk_1` +0.099,
    `soc_aclk100` +2.273, `soc_sgm_clk` +1.708, `soc_pix_clk148m5` +0.902,
    `soc_tmds_clk742m5` +0.359, `cam1_pclk` +1.953, `cam2_pclk` +1.093 ns
  - Skew (`soc_pix_clk148m5 → soc_tmds_clk742m5`): Slow WNS +0.232, Fast WNS +0.102;
    reverse +0.137 / +0.723; all 0 failing endpoints
  - Hold/Recovery/Removal/MPW: 0 failing endpoints (worst hold slow +0.055,
    hold fast +0.041, MPW +0.035, recovery slow +2.697 / fast +4.239,
    removal slow +0.348 / fast +0.233 ns)
  - Resources: CLMA 11,809/30,075 (40%), LUT 37,590/120,300 (32%),
    FF 36,423/240,600 (16%), DRM(grid) 112/415, APM(grid) 4/370,
    IOBD 59/192, IOBS 58/208, GPLL 4/10 (free 6), PPLL 2/10, HSSTLP_PLL 0/4
  - Performance (estimated): pix 171.47 MHz @148.5, tmds 1012.57 MHz @742.5,
    aclk100 129.42 @100, sgm 69.97 @62.5

## Full-chain verification evidence (same RTL, Verilator link bench)

- `e2e_full_stub_real_1pair` PASS, job `20261225-160032-f4ec` (624.9 s):
  real rect(identity LUT) → sgm input DMA → bridge → compliant deterministic stub →
  pseudo writer → HDMI; CORR gray/mask CRCs and PSEUDO pixel-exact golden pass.
- `e2e_full_stub_2pairs` PASS, job `20261225-161220-f59d` (1049.0 s):
  real pair + pair B; two rect events, pseudo lag/convergence for both pairs.
- `e2e_full_rtl_1pair` numeric PASS (post-hoc re-verify with fixed parser),
  job `20261225-155110-d658` (1062.4 s): frozen D64 real SGM RTL + workspace
  `RTL/sgm_pango_ram*_sim.sv`; PSEUDO CRC `7844cafb` equals independent D64
  reference golden; valid pixels 301626.
- raw regressions after RTL fix: `boot_check`, `e2e_raw_3pairs`, `e2e_raw_real_1pair` PASS.
- Known open issue: display fetch underrun under compute load (~56 zero lines in right RAW
  on some frames, reported as `incomplete_frames`; goldens checked on complete frames and the
  final converged frame). See `hw/soc/sim/reports/M2_M3_FULL_CHAIN_REPORT.md` §5.
- Real board/DDR3 concurrency/pin-level TMDS/QSPI flash not validated; do not treat this
  release as board sign-off. Old `v0p15_clk4` bitstream predates the bridge boot-init fix.

Regenerate:

```powershell
Set-Location Pango_version_project\sgm_4_path_dsh\hw\soc\build\soc_top
& 'D:\pango\PDS_2025.2-ads\bin\pds_shell.exe' -project soc_top.pds -run pnr
```

See `hw/soc/sim/reports/M2_M3_FULL_CHAIN_REPORT.md` and `skills/soclink-mcp-verification/SKILL.md`.
