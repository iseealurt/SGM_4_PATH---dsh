# pdsflow — PDS 2025.2 project / bitstream facts MCP

Pure Python 3.9 stdlib MCP server for the SGM_4_PATH SoC project. It wraps Pango PDS
2025.2 `pds_shell.exe` builds and parses timing/resource/bitstream facts; it does **not**
edit RTL, launch the GUI, or touch hardware (no JTAG/SPI/flash/eFuse).

## Layout

| File | Purpose |
|---|---|
| `report.py` | Parse `.rtr` (Design Summary, Performance, Setup/Hold/Recovery/Removal/MPW/Skew slow+fast, violated paths) and PnR log resource table (CLMA/DRM/APM/IO/GPLL/PPLL/HSSTLP) |
| `audit.py` | sbit SHA/size, bitstream compare (header-only vs payload change), project freshness audit (`fresh/header_only/content_changed/stale_source/failed`) |
| `jobs.py` | Single-active-build job manager: `subprocess` → `pds_shell.exe -project X.pds -run synthesize\|pnr`, logs/job metadata in `hw/soc/build/pdsflow_jobs/<job_id>/` |
| `mcp_server.py` | stdio JSON-RPC 2.0 (newline) MCP server, serverName `pdsflow` |
| `selftest_offline.py` | Offline fixture checks against existing v0.13/v0.15 reports, logs, sbit samples |
| `harness_bundle/` | `@local/pdsflow-mcp` config-only bundle for DSH (`@deepseek-ai/dsh-mcp-client`) |

## Tools (exposed as `mcp__pdsflow__pdsflow_*`)

- `pdsflow_health` — pds_shell path/size, jobs dir, running `pds_shell.exe` PIDs, active job.
- `pdsflow_list_projects` / `pdsflow_project_info` — discover `.pds` projects + latest report/sbit/log.
- `pdsflow_status` — `{job_id}` → job snapshot; `{project}` → stage-log mtimes, artifacts, active jobs.
- `pdsflow_build_start {project?, flow:"synthesize"|"pnr", wait?:true, timeout_s?, build_timeout_s?}`
  — controlled full build. `pnr` reruns compile→synthesize→device map→place→route→route optimize→
  report timing→generate bitstream (typically ~25 min here); `synthesize` ~7 min. Only one
  active job is allowed; `flow` cannot be "generate bitstream only".
- `pdsflow_wait {job_id, timeout_s?}` / `pdsflow_log {job_id, max_bytes?}` / `pdsflow_cancel {job_id}`
  / `pdsflow_list_jobs {limit?}` — event-driven; no shell sleep.
- `pdsflow_timing_summary {job_id?|report_path?|project?}` — structured timing summary.
- `pdsflow_resources {job_id?|log_path?|project?}` — final resource/PLL table.
- `pdsflow_compare_runs {base, new}` — each may be a job_id or timing report path.
- `pdsflow_skew_detail {job_id?|report_path?|project?, clock_pair?}` — skew rows/violated paths.
- `pdsflow_bitstream_info {job_id?|project?|sbit_path?}` — size/SHA/mtime.
- `pdsflow_audit {job_id?|project?, reference_sbit?, sbit_path?}` — freshness vs RTL/stage logs + sbit compare.

## Safety / behaviour notes

- No `Generate Bitstream`-only mode: `pdsflow_build_start` accepts only `synthesize` or `pnr`.
  (A GUI "Run Generate Bitstream" can rewrite only header time; `pdsflow_audit` detects header-only diffs.)
- A job snapshots the new report/sbit into `hw/soc/build/pdsflow_jobs/<job_id>/` on success
  (`report_timing.rtr`, `bitstream.sbit`, SHA recorded) so `compare_runs` works even though the
  project's latest report is overwritten by the next run.
- Parse failures return `parse_warnings`; never silently treat missing sections as pass.
  Signoff requires all summaries (Setup/Hold/Recovery/Removal/MPW/Skew slow+fast) failing=0,
  not only the `Design Summary` line.
- `pdsflow_cancel` kills the process tree owned by this job; PDS databases may need regeneration
  afterward. External GUI runs are not managed; `pdsflow_status` reports running `pds_shell.exe`
  PIDs for awareness.
- Build job dirs live under `hw/soc/build/` (git-ignored). Running jobs are tracked in `job.json`;
  if the server restarts while a job is non-terminal it is marked `error/interrupted`.
- **PDS behaviour observed 2026-12-24**: running `-run synthesize` on `soc_top` while PnR outputs
  exist makes PDS treat downstream `prj_tasks/pnr_1` outputs as outdated and clear/move them under
  `bak`; versioned top-level copies (`report_timing_v0p15_clk4.rtr`, `soc_top_v0p15_clk4.sbit`)
  and `release/v0p15_clk4/` remain. A later `pnr` run rebuilds the full chain; do not conclude
  v0.15 bitstream was lost from missing `prj_tasks` files.

## Install / reload (DSH)

```powershell
# from workspace root, once (or use plugin_manager tool):
# plugin_manager install_bundle target=<this dir>\harness_bundle
```

After code changes: restart the `pdsflow` MCP server process (kill python `-m pdsflow.mcp_server`;
DSH mcp-client reconnects/spawns a new process), then verify with `pdsflow_health` and `tools/list`.

## Manual test

```powershell
$py='C:\Users\iseealurt\AppData\Local\Programs\Python\Python39\python.exe'
& $py hw\soc\tools\pdsflow\selftest_offline.py
# stdio smoke: spawn -m pdsflow.mcp_server with PYTHONPATH=<...\tools> and call tools/list.
```
