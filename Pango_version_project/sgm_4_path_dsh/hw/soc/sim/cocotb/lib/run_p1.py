#!/usr/bin/env python3
"""P1 regression driver used by `make p1` (runs in the cocotb/ directory).

For each of the 9 P1 tests (fixed order) it executes

    python3 p1_xxx/run.py --seed <seed>

with cwd = hw/soc/sim/cocotb, shows the output live, captures it into
p1_xxx/run_stdout.log, makes sure a per-test p1_xxx/run.log exists, extracts
the LAST stdout line starting with ``TEST_RESULT``, and aggregates the 9 result
lines into results_cocotb_p1.txt (with UTC timestamp / seed header).

Rules:
  * default seed is 20261222 (same as the P1 tests' default); override --seed N
  * missing directory or run.py -> ``TEST_RESULT P1-0x MISSING ...`` (gate FAIL)
  * exit code != 0 while the test printed PASS -> status forced to FAIL
  * no TEST_RESULT line -> synthesized FAIL line with reason=...
Exit code: 0 only if all 9 tests exist, exit 0 and report PASS.
"""

from __future__ import annotations

import argparse
import datetime as _dt
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

COCOTB_DIR = Path(__file__).resolve().parent.parent

TESTS: list[tuple[str, str]] = [
    ("P1-01", "p1_sccb_init"),
    ("P1-02", "p1_dvp_capture"),
    ("P1-03", "p1_cam_dma"),
    ("P1-04", "p1_frame_mgr"),
    ("P1-05", "p1_pseudo_writer"),
    ("P1-06", "p1_lut_loader"),
    ("P1-07", "p1_uart_cmd"),
    ("P1-08", "p1_display"),
    ("P1-09", "p1_misc"),
]

RESULT_RE = re.compile(r"^TEST_RESULT\s+(?P<id>\S+)\s+(?P<status>PASS|FAIL|MISSING)\b")


def _utc_now() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _check_line(line: str, expected_id: str) -> str:
    """Validate a run.py TEST_RESULT line; return status token or raise."""
    m = RESULT_RE.match(line.strip())
    if not m:
        raise ValueError(f"bad TEST_RESULT line: {line!r}")
    if m.group("id") != expected_id:
        raise ValueError(f"TEST_RESULT id {m.group('id')!r} != expected {expected_id!r}")
    return m.group("status")


def run_one(test_id: str, dirname: str, seed: int, out_dir: Path,
            timeout: float | None) -> tuple[str, str, int]:
    """Run one test dir.  Returns (result_line, status, rc)."""
    test_dir = out_dir / dirname
    run_py = test_dir / "run.py"
    if not run_py.is_file():
        line = (f"TEST_RESULT {test_id} MISSING seed={seed} cycles=0 wall_s=0.00 "
                f"test={dirname} reason=run.py_not_found")
        print(f"--- {test_id} {dirname}: MISSING (no run.py) ---", flush=True)
        return line, "MISSING", 127

    print(f"=== {test_id} {dirname} (seed={seed}) ===", flush=True)
    run_log = test_dir / "run.log"
    stdout_log = test_dir / "run_stdout.log"
    mtime_before = run_log.stat().st_mtime if run_log.exists() else 0.0
    t0 = time.time()
    cmd = [sys.executable, str(run_py.relative_to(out_dir) if run_py.is_relative_to(out_dir) else run_py),
           "--seed", str(seed)]
    lines: list[str] = []
    try:
        proc = subprocess.Popen(cmd, cwd=str(out_dir), stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, bufsize=1,
                                errors="replace")
        try:
            if proc.stdout is not None:
                for raw in proc.stdout:
                    line_out = raw.rstrip("\n")
                    lines.append(line_out)
                    print(line_out, flush=True)
            rc = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            rc = 124
            msg = f"[run_p1] TIMEOUT after {timeout}s: {' '.join(cmd)}"
            lines.append(msg)
            print(msg, flush=True)
    except OSError as exc:
        rc = 126
        msg = f"[run_p1] failed to launch {cmd!r}: {exc}"
        lines.append(msg)
        print(msg, flush=True)
    wall = time.time() - t0

    # keep the raw stdout/stderr of the test dir
    try:
        stdout_log.write_text("\n".join(lines) + "\n", encoding="utf-8")
    except OSError:
        pass
    # guarantee p1_xxx/run.log exists and belongs to this run: if run.py did not
    # write its own runner log (fresh mtime), save the captured output there.
    try:
        fresh = run_log.exists() and (run_log.stat().st_mtime > mtime_before + 1e-6
                                      or run_log.stat().st_mtime >= t0 - 1.0)
        if not fresh:
            with open(run_log, "a", encoding="utf-8") as fh:
                fh.write(f"\n===== [run_p1.py fallback log {_utc_now()}] exit={rc} "
                         f"(run.py did not create/update run.log) =====\n")
                fh.write("\n".join(lines) + "\n")
    except OSError:
        pass

    # extract last TEST_RESULT line
    result_lines = [ln for ln in lines if ln.lstrip().startswith("TEST_RESULT")]
    if not result_lines:
        line = (f"TEST_RESULT {test_id} FAIL seed={seed} cycles=0 wall_s={wall:.2f} "
                f"test={dirname} reason=no_TEST_RESULT_line rc={rc}")
        return line, "FAIL", rc if rc != 0 else 1
    raw_line = result_lines[-1].strip()
    try:
        status = _check_line(raw_line, test_id)
    except ValueError as exc:
        line = (f"TEST_RESULT {test_id} FAIL seed={seed} cycles=0 wall_s={wall:.2f} "
                f"test={dirname} reason={str(exc).replace(' ', '_')} rc={rc}")
        return line, "FAIL", rc if rc != 0 else 1
    if rc != 0 and status == "PASS":
        raw_line = raw_line.replace(" PASS ", " FAIL ", 1) + f" rc={rc}"
        status = "FAIL"
    if status not in ("PASS", "FAIL"):
        raw_line = raw_line.replace(f" {status} ", " FAIL ", 1) + f" rc={rc}"
        status = "FAIL"
    return raw_line, status, rc


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="run all P1 cocotb tests and aggregate TEST_RESULT lines")
    ap.add_argument("--seed", type=int, default=int(os.environ.get("SEED", "20261222")),
                    help="fixed random seed passed to every run.py (default 20261222, same as P1 tests)")
    ap.add_argument("--tests", default="", help="optional comma-separated subset of dir names (partial run; writes results_cocotb_p1_partial.txt)")
    ap.add_argument("--timeout", type=float, default=None, help="per-test timeout seconds (default: none)")
    ap.add_argument("--out", default="", help="results file override")
    args = ap.parse_args(argv)

    selected = TESTS
    partial = False
    if args.tests.strip():
        wanted = {t.strip() for t in args.tests.split(",") if t.strip()}
        selected = [(i, d) for i, d in TESTS if d in wanted or i in wanted]
        unknown = wanted - {d for _, d in selected} - {i for i, _ in selected}
        if unknown:
            print(f"[run_p1] unknown test names: {sorted(unknown)}; known: {[d for _, d in TESTS]}", file=sys.stderr)
            return 2
        partial = True

    out_dir = COCOTB_DIR
    results_path = Path(args.out) if args.out else (
        out_dir / ("results_cocotb_p1_partial.txt" if partial else "results_cocotb_p1.txt"))

    started = _utc_now()
    rows: list[tuple[str, str, str]] = []
    t_all = time.time()
    for test_id, dirname in selected:
        line, status, _rc = run_one(test_id, dirname, args.seed, out_dir, args.timeout)
        rows.append((test_id, dirname, line))
        print(line, flush=True)
        print(flush=True)

    n_pass = sum(1 for _, _, ln in rows if ln.split()[2:3] == ["PASS"])
    n_fail = sum(1 for _, _, ln in rows if ln.split()[2:3] == ["FAIL"])
    n_missing = sum(1 for _, _, ln in rows if ln.split()[2:3] == ["MISSING"])
    ended = _utc_now()
    wall = time.time() - t_all
    header = [
        "# cocotb P1 regression results",
        f"# timestamp_utc: {started} (finished {ended}, wall_s={wall:.1f})",
        f"# host: {socket.gethostname()}  cwd: {out_dir}",
        f"# seed: {args.seed}  command: python3 lib/run_p1.py --seed {args.seed}"
        + (f" --tests {args.tests}" if partial else ""),
        "# format: TEST_RESULT <id> PASS|FAIL|MISSING seed=<seed> cycles=<sim ns> wall_s=<s> test=<dir>",
    ]
    footer = [
        f"# summary: total={len(rows)} pass={n_pass} fail={n_fail} missing={n_missing} seed={args.seed} timestamp_utc={ended}",
    ]
    if partial:
        header.append(f"# PARTIAL RUN: {len(rows)} of {len(TESTS)} P1 tests selected: {[d for _, d in selected]}")
    gate_ok = (not partial and len(rows) == len(TESTS) and n_pass == len(TESTS)
               and n_fail == 0 and n_missing == 0)
    footer.append(f"# gate_p1: {'PASS' if gate_ok else 'FAIL'}")
    results_path.write_text("\n".join(header + [ln for _, _, ln in rows] + footer) + "\n",
                            encoding="utf-8")
    print(f"[run_p1] wrote {results_path}")
    print(f"[run_p1] summary: total={len(rows)} pass={n_pass} fail={n_fail} missing={n_missing} "
          f"gate={'PASS' if gate_ok else 'FAIL'} seed={args.seed}")
    if partial:
        return 0 if (n_fail == 0 and n_missing == 0) else 1
    return 0 if gate_ok else 1


if __name__ == "__main__":
    sys.exit(main())
