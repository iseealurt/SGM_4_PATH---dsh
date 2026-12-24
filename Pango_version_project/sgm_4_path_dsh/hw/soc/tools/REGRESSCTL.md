# regressctl.py — unified unit-regression CLI (Iteration C, CLI first; no MCP yet)

Pure Python 3.9 stdlib, Windows host + WSL Ubuntu (`make`/cocotb/iverilog live in WSL).
It only **drives the existing runners** (`lib/run_p1.py`, `p1_*/run.py`, `p0_smoke/run.py`,
`lib/rtl_checks/run_rtl_check.py`, `lib/selftest.py`, `cam_tb/run_all.sh`) — none of them is
modified. No hardware, no MCP.

```
python hw/soc/tools/regressctl.py --help
```

## Commands

| command | what it does |
|---|---|
| `list-suites [--json]` | discover cocotb `p1_*` dirs (ids/dirs from `lib/run_p1.py`), `p1`, `p1_dir`, `p0_smoke`, `rtlcheck`, `selftest`, `cam_tb` (+ its 9 TB names) |
| `run --kind cocotb\|iverilog --suite S [--dir D] [--seed N] [--timeout-s T] [--wait] [--json]` | submit a job. **Without `--wait` it returns immediately** (`status=queued`/`running`); the job runs in a detached background worker. With `--wait` it blocks until terminal and prints the final snapshot. `suite` for cocotb: `p1`, `p1_dir` (+`--dir p1_display`), or the dir name directly (`p1_display`), or `p0_smoke`/`rtlcheck`/`selftest`; for iverilog: `cam_tb` |
| `status <job_id>` | non-blocking snapshot |
| `wait <job_id> [--timeout-s T] [--json]` | event-driven wait (OS lock / condition wait, no shell sleep loops). Returns terminal snapshot, or the current snapshot if `T` expires |
| `log <job_id> [--max-bytes N]` | tail of the job's captured stdout/stderr (`run.log`, default 8192 bytes) |
| `result <job_id> [--json]` | parse this job's result files/log into structured results; `passed` is derived, never assumed from exit code alone |
| `list-jobs [--limit N] [--json]` | recent jobs, newest first |
| `cancel <job_id>` | queued → `cancelled` immediately; running → `cancel.request` + terminate the process tree (Windows `taskkill /F /T /PID` on `wsl.exe`, WSL-side `kill -TERM/-KILL -- -<pgid>`), waits up to 20 s for terminal |
| `parse-existing --kind cocotb_p1\|cam_tb --path FILE [--json]` | parse an existing `results_cocotb_p1.txt` / `results_iverilog.txt` without running anything |

Global option `--jobs-dir DIR` (or `$REGRESSCTL_JOBS_DIR`) overrides the job root for tests/temp runs.
Default job root: `hw/soc/build/regress_jobs/<job_id>/` (git-ignored build dir) holding `job.json`, `run.log`,
plus the generated `job.sh` (WSL run wrapper that records `$?` / the process-group id) and `kill.sh`
(process-group kill helper); `cancel.request` exists while cancelling; `_worker.log` is the worker's own log.

Defaults: seed `20261222`; timeouts `p1=1800 s`, `p1_dir=600 s`, `p0_smoke=300 s`, `rtlcheck=300 s`,
`selftest=300 s`, `cam_tb=600 s`; `--timeout-s` overrides.

## Job model

* `run` writes `job.json` (`status=queued`), then spawns **one** detached worker
  (`regressctl.py _worker`). The worker holds a per-jobs-dir single-instance lock
  (Windows named mutex `Local\regressctl-<hash>`, POSIX `flock`) and runs queued jobs FIFO,
  one at a time, until the queue is empty, then exits.
* `wait` blocks on that same lock (Windows `WaitForSingleObject`, event driven). If no worker is
  alive and no timeout was given, `wait` runs the queue in-process; with a timeout it lets the
  detached worker run and returns the current snapshot when the timeout expires.
* Job statuses: `queued`, `running`, `passed` (runner exit code 0), `failed` (non-zero exit),
  `error`, `cancelled`, `timeout`. `result.passed` is stricter and is derived from parsed artifacts.
* **Restart recovery**: a `job.json` still in `running` while no worker owns the lock is rewritten
  to `status=error`, `stage=interrupted` when loaded by `status`/`list-jobs`/`result`/`log`/`cancel`/
  `wait` or by a new worker. `queued` jobs are the persistent queue: the next worker (or `wait`)
  picks them up; `cancel` makes a queued job `cancelled`.
* Each WSL job runs as `wsl.exe -d Ubuntu -- setsid -w bash <job_dir>/job.sh` (script FILE, not
  `bash -c`: `$?`/`$p` inside a `bash -c` argument sent through wsl.exe get expanded before bash
  sees them on this host) with the runner output captured to the job's `run.log`. `job.sh` does
  `cd <cocotb|cam_tb>; python3 ...; rc=$?; rm pgid; exit $rc`, so WSL exit codes propagate.
  `p1_display/run.py` redirects its verbose log to `sim/cocotb/p1_display/run.log` itself, so its
  job `run.log` only has the final `TEST_RESULT` line; `result` also reads the fresh
  `p1_display/run.log` (CHECK lines / summary) and the WSL-side `results_test_*.xml`.

## Result JSON (key fields; `result <job_id> --json`)

```
{job_id, kind, suite, dir, seed, status, exit_code, wall_s, timed_out,
 tests:[{name,status,...}], total, pass, fail, missing, errors, skipped,
 gate, passed, log_path, result_paths:[...], warnings:[...],
 source, test_result?, checks?, summary?, xml?, final?}
```

* **cocotb `p1`**: parses `sim/cocotb/results_cocotb_p1.txt` (must be updated by *this* job, mtime >=
  start-3 s; else parses `TEST_RESULT` lines from the job `run.log` and marks `passed=False` with a
  warning). 9 `TEST_RESULT` lines → `tests[{name:P1-0x,dir,status,...}]`; summary/gate lines are
  cross-checked against the counts; fresh per-dir `results*.xml` (Windows dirs + WSL `~/sgm_sim/p1/...` via
  tar) are aggregated into `xml{tests,failures,errors,skipped,failed}`. `gate=PASS` only when all 9 are
  PASS and fail/missing are 0.
* **cocotb single dir / `p0_smoke`**: fresh `results*.xml` in the dir (and WSL
  `~/sgm_sim/p1/<dir>/sim_build/**`, fetched best-effort via `wsl.exe ... tar`) → testcase-level
  `tests`; if no XML, parses `run.log` summary lines (`===== results summary =====`
  `test_x tests=N failures=N ... rc=N`, `RESULT [group] case: PASS|FAIL`, `SUITE_RESULT ...`) ;
  if nothing structured, falls back to exit code + `TEST_RESULT` line and adds an explicit warning.
  `CHECK ... FAIL` lines in `run.log` force failure (`checks.fail`). `passed` requires exit 0,
  `TEST_RESULT ... PASS`, zero failures/errors/skipped and no CHECK FAIL.
* **`rtlcheck`**: `lib/rtl_checks/results_*.xml` or `RTLCHECK <name>: PASS tests=N ...` lines;
  `selftest`: `PASS <name> (x.xxs)` lines + `SELFTEST SUMMARY` + `RESULT: PASS exit=0`.
* **cam_tb (iverilog)**: job `run.log` (or the existing `results_iverilog.txt` via `parse-existing`):
  sections `===== tb_x =====` and the matching `TB_X_PASS` marker per expected TB (list read from
  `run_all.sh`, 9 TBs). Missing section → `missing`, section without marker or with `TB_*_FAIL`/`$fatal`
  → `failed`. `gate=PASS` only if all 9 markers PASS and exit code is 0. Exit code alone never passes.

Example:

```
python hw/soc/tools/regressctl.py run --kind cocotb --suite p1_dir --dir p1_display \
       --seed 20261222 --timeout-s 600 --wait --json
python hw/soc/tools/regressctl.py result <job_id> --json
python hw/soc/tools/regressctl.py parse-existing --kind cocotb_p1 \
       --path hw/soc/sim/cocotb/results_cocotb_p1.txt --json
python hw/soc/tools/regressctl.py parse-existing --kind cam_tb \
       --path hw/soc/sim/cam_tb/results_iverilog.txt --json
```

## Limitations

* Single-TB cam_tb selection is not supported (`run_all.sh` has no argument for it) — `--suite cam_tb` runs all 9.
* MCP wrapper (`unitreg`) not implemented yet (plan: CLI first, wrap later only if usage justifies).
* `p1` full suite is not run by default tests (~17 min); the CLI just drives `lib/run_p1.py`.
* WSL-side XML retrieval is best-effort (Windows→WSL `tar` stream over stdout); if it fails, run.log
  summaries are used and a warning/source field says so.
* Cancel on WSL relies on a best-effort process-group id file written under `/tmp` inside the distro;
  `taskkill` is always applied to `wsl.exe` too.
* `p1_display`'s detailed cocotb log stays in `hw/soc/sim/cocotb/p1_display/run.log` (runner behaviour).
