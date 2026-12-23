# SoC top v0.15-CLK4 release artifacts (2026-12-23)

This directory freezes the final checked implementation artifacts of the SoC top
for the session that completed the SoC link bench and the display clock-tree
deskew.  Generated build directories (`hw/soc/build/`, logs, PDS databases) are
intentionally left out of git; the source and scripts regenerating them are
committed.

- `soc_top_v0p15_clk4.sbit` — final bitstream, PDS 2025.2, PG2L200H-6-FBB676
  - SHA-256: `C1C7C98CD470B960FD882E03A9B2646671FF62F3D9BEF5A41374DBC8A024851F`
  - PDS PnR: 2026-12-23 20:11:04 → 20:36:22, rc=0 (`Generate Bitstream` done)
- `report_timing_v0p15_clk4.rtr` — post-route timing report
  - **Design Summary: All Constraints Met.**, 0 violated paths
  - OSERDES OCLKDIV→SERCLK skew: slow actual 0.048 ns (req 0.280, slack +0.232),
    fast actual 0.061 ns (req 0.163, slack +0.102); reverse +0.137/+0.723
  - Setup/Hold/Recovery/Removal/MPW: 0 failing endpoints
  - Resources: CLMA 11,284/30,075 (38%), DRM 113/415, GPLL 4/10, PPLL 2/10,
    HSSTLP_PLL 0/4

Regenerate:

```powershell
Set-Location Pango_version_project\sgm_4_path_dsh\hw\soc\build\soc_top
& 'D:\pango\PDS_2025.2-ads\bin\pds_shell.exe' -project soc_top.pds -run pnr
```

See `hw/soc/sim/reports/M1_RAW_E2E_REPORT.md` §7 for the clock-tree iterations
(CLK1..CLK4) and `hw/soc/sim/reports/CLOCK_TREE_GUIDE.md` for the clock-tree
architecture and future clock-domain checklist.
