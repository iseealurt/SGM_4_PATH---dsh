#!/usr/bin/env python3
"""P1-09 ``p1_misc`` regression runner (cocotb 2.1.0 + Icarus Verilog 12.0).

Usage (from the ``hw/soc/sim/cocotb`` directory, WSL Ubuntu):

    python3 p1_misc/run.py [--seed N]

Contract:
  * builds/runs inside WSL ``~/sgm_sim/p1/p1_misc/sim_build`` (never on /mnt/e);
  * each cocotb suite's ``results.xml`` is parsed; a suite passes only when it
    produced at least one testcase and every testcase passed;
  * prints exactly one ``TEST_RESULT P1-09 PASS|FAIL seed=<seed>
    cycles=<sim ns integer> wall_s=<x.xx> test=p1_misc`` line on stdout at the
    end and exits 0 (all passed) / 1 (anything failed);
  * full console output is mirrored into ``p1_misc/run.log``.

The parent process (no ``P1_MISC_CHILD`` in the environment) re-executes this
same file as a child with stdout piped, tees every line to stdout + run.log,
sums the ``SIM_NS <n>`` lines printed by each testcase (total simulated time
in ns, used for ``cycles=``) and computes the final verdict from the child
exit code, the per-suite ``SUITE_RESULT`` lines and any ``CHECK ... FAIL``.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL_DIR = HERE.parents[2] / "rtl"
DEFAULT_SEED = 20261222
TEST_ID = "P1-09"
TEST_NAME = "p1_misc"
LOG_PATH = HERE / "run.log"


def _build_root() -> Path:
    override = os.environ.get("P1_MISC_BUILD_ROOT")
    if override:
        return Path(override)
    return Path.home() / "sgm_sim" / "p1" / "p1_misc" / "sim_build"


# ---------------------------------------------------------------------------
# Suite table.  ``params`` are passed to iverilog as -P<top>.<name>=<value>.
# ``env`` items are handed to the cocotb vvp process (in addition to P1_SEED).
# ---------------------------------------------------------------------------
SUITES = [
    {
        "name": "fifo_w16_a10",
        "top": "soc_async_fifo",
        "rtl": "soc_async_fifo.sv",
        "module": "test_fifo",
        "params": {"WIDTH": 16, "ADDR_BITS": 10},
        "env": {"P1_FIFO_WIDTH": "16", "P1_FIFO_ADDR_BITS": "10", "P1_FIFO_TAG": "fifo_w16_a10"},
    },
    {
        "name": "fifo_w8_a3",
        "top": "soc_async_fifo",
        "rtl": "soc_async_fifo.sv",
        "module": "test_fifo",
        "params": {"WIDTH": 8, "ADDR_BITS": 3},
        "env": {"P1_FIFO_WIDTH": "8", "P1_FIFO_ADDR_BITS": "3", "P1_FIFO_TAG": "fifo_w8_a3"},
    },
    {
        "name": "fifo_w32_a5",
        "top": "soc_async_fifo",
        "rtl": "soc_async_fifo.sv",
        "module": "test_fifo",
        "params": {"WIDTH": 32, "ADDR_BITS": 5},
        "env": {"P1_FIFO_WIDTH": "32", "P1_FIFO_ADDR_BITS": "5", "P1_FIFO_TAG": "fifo_w32_a5"},
    },
    {
        "name": "event_n1",
        "top": "soc_event_sync",
        "rtl": "soc_event_sync.sv",
        "module": "test_event_sync",
        "params": {"N": 1},
        "env": {"P1_ES_N": "1", "P1_ES_TAG": "event_n1"},
    },
    {
        "name": "event_n8",
        "top": "soc_event_sync",
        "rtl": "soc_event_sync.sv",
        "module": "test_event_sync",
        "params": {"N": 8},
        "env": {"P1_ES_N": "8", "P1_ES_TAG": "event_n8"},
    },
    {
        "name": "reset_sync",
        "top": "soc_reset_sync",
        "rtl": "soc_reset_sync.sv",
        "module": "test_reset_sync",
        "params": {},
        "env": {},
    },
    {
        "name": "tick_125m",
        "top": "soc_ms_tick",
        "rtl": "soc_ms_tick.sv",
        "module": "test_ms_tick",
        "params": {"CLK_HZ": 125000000},
        "env": {"P1_TICK_CLK_HZ": "125000000", "P1_TICK_TAG": "tick_125m"},
    },
    {
        "name": "tick_1m",
        "top": "soc_ms_tick",
        "rtl": "soc_ms_tick.sv",
        "module": "test_ms_tick",
        "params": {"CLK_HZ": 1000000},
        "env": {"P1_TICK_CLK_HZ": "1000000", "P1_TICK_TAG": "tick_1m"},
    },
]


def parse_results(xml_path: Path):
    """Return (number_of_testcases, list_of_failed_testcase_names)."""
    try:
        root = ET.parse(xml_path).getroot()
    except Exception as e:  # noqa: BLE001 - report any XML problem as a failure
        return 0, [f"<xml_parse_error:{type(e).__name__}:{e}>"]
    cases = list(root.iter("testcase"))
    failed = []
    for tc in cases:
        name = tc.get("name", "?")
        if any(tc.find(tag) is not None for tag in ("failure", "error", "skipped")):
            failed.append(name)
    return len(cases), failed


def run_child(seed: int) -> int:
    """Build + simulate every suite in this (child) process."""
    from cocotb_tools.runner import get_runner

    build_root = _build_root()
    all_ok = True
    total_cases = 0
    all_failed: list[str] = []

    for s in SUITES:
        name = s["name"]
        rtl = RTL_DIR / s["rtl"]
        print(f"=== SUITE {name} top={s['top']} params={s['params']} module={s['module']} seed={seed}", flush=True)
        if not rtl.is_file():
            print(f"SUITE_RESULT {name} FAIL testcases=0 failed=['missing_rtl'] rtl={rtl}", flush=True)
            all_ok = False
            all_failed.append(f"{name}::missing_rtl")
            continue

        suite_dir = build_root / name
        build_dir = suite_dir / "build"
        test_dir = suite_dir / "run"
        xml_path = suite_dir / "results.xml"
        build_dir.mkdir(parents=True, exist_ok=True)
        test_dir.mkdir(parents=True, exist_ok=True)
        if xml_path.exists():
            xml_path.unlink()

        build_ok = True
        try:
            runner = get_runner("icarus")
            runner.build(
                sources=[rtl],
                hdl_toplevel=s["top"],
                parameters=dict(s["params"]),
                build_args=["-g2012"],
                timescale=("1ns", "1ps"),
                always=True,
                build_dir=str(build_dir),
            )
        except (Exception, SystemExit) as e:  # noqa: BLE001
            build_ok = False
            print(f"SUITE_BUILD_FAILED {name}: {type(e).__name__}: {e}", flush=True)

        sim_exit = 0
        n_cases = 0
        failed: list[str] = []
        if build_ok:
            env = {"P1_SEED": str(seed)}
            env.update(s.get("env", {}))
            try:
                runner.test(
                    test_module=s["module"],
                    hdl_toplevel=s["top"],
                    build_dir=str(build_dir),
                    test_dir=str(test_dir),
                    results_xml=str(xml_path),
                    seed=seed,
                    extra_env=env,
                    timescale=("1ns", "1ps"),
                )
            except SystemExit as e:
                sim_exit = e.code if isinstance(e.code, int) else 1
                print(f"SUITE_SIM_EXIT {name} code={e.code}", flush=True)
            except Exception as e:  # noqa: BLE001
                sim_exit = 1
                print(f"SUITE_SIM_ERROR {name}: {type(e).__name__}: {e}", flush=True)
            if xml_path.exists():
                n_cases, failed = parse_results(xml_path)
            else:
                n_cases, failed = 0, ["<no results.xml>"]

        ok = build_ok and sim_exit == 0 and n_cases > 0 and not failed
        print(
            f"SUITE_RESULT {name} {'PASS' if ok else 'FAIL'} testcases={n_cases} "
            f"failed={failed} results_xml={xml_path}",
            flush=True,
        )
        total_cases += n_cases
        all_failed.extend(f"{name}::{f}" for f in failed)
        all_ok = all_ok and ok

    print(
        f"P1_MISC_SUMMARY suites={len(SUITES)} testcases={total_cases} "
        f"failed={len(all_failed)} failed_list={all_failed} all_ok={all_ok}",
        flush=True,
    )
    return 0 if all_ok else 1


def run_parent(seed: int) -> int:
    """Re-exec as a child, tee output to run.log, emit the TEST_RESULT line."""
    build_root = _build_root()
    wall0 = time.monotonic()
    env = os.environ.copy()
    env["P1_MISC_CHILD"] = "1"
    env["P1_SEED"] = str(seed)
    cmd = [sys.executable, str(HERE / "run.py"), "--seed", str(seed)]

    total_ns = 0
    suite_results: dict[str, str] = {}
    check_fails: list[str] = []
    rc: int | None = None

    with open(LOG_PATH, "w", encoding="utf-8") as logf:
        def emit(line: str) -> None:
            nonlocal total_ns
            sys.stdout.write(line)
            sys.stdout.flush()
            logf.write(line)
            logf.flush()
            if line.startswith("SIM_NS "):
                try:
                    total_ns += int(line.split()[1])
                except (ValueError, IndexError):
                    pass
            elif line.startswith("SUITE_RESULT "):
                parts = line.split()
                if len(parts) >= 3:
                    suite_results[parts[1]] = parts[2]
            elif line.startswith("CHECK ") and line.rstrip().endswith(" FAIL"):
                check_fails.append(line.strip())

        emit(f"# P1-09 p1_misc run: seed={seed}\n")
        emit(f"# cwd={Path.cwd()}\n")
        emit(f"# cmd={' '.join(cmd)}\n")
        emit(f"# build_root={build_root}\n")
        proc = None
        try:
            proc = subprocess.Popen(
                cmd,
                cwd=str(Path.cwd()),
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                bufsize=1,
            )
        except Exception as e:  # noqa: BLE001
            emit(f"# failed to launch child: {type(e).__name__}: {e}\n")
        if proc is not None and proc.stdout is not None:
            for line in proc.stdout:
                emit(line)
            rc = proc.wait()

    wall = time.monotonic() - wall0
    expected = [s["name"] for s in SUITES]
    not_passed = [n for n in expected if suite_results.get(n) != "PASS"]
    passed = (
        rc == 0
        and not not_passed
        and not check_fails
        and len(suite_results) == len(expected)
    )
    status = "PASS" if passed else "FAIL"
    result_line = (
        f"TEST_RESULT {TEST_ID} {status} seed={seed} cycles={total_ns} "
        f"wall_s={wall:.2f} test={TEST_NAME}"
    )
    with open(LOG_PATH, "a", encoding="utf-8") as logf:
        logf.write(result_line + "\n")
    print(result_line, flush=True)
    return 0 if passed else 1


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="P1-09 p1_misc cocotb regression runner")
    ap.add_argument("--seed", type=int, default=DEFAULT_SEED, help="fixed random seed (default 20261222)")
    args = ap.parse_args(argv)
    seed = int(args.seed)
    if os.environ.get("P1_MISC_CHILD") == "1":
        return run_child(seed)
    return run_parent(seed)


if __name__ == "__main__":
    sys.exit(main())
