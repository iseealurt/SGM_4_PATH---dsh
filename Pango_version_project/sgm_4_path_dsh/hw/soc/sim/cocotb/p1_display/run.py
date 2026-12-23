#!/usr/bin/env python3
"""P1-08 display subsystem (HDMI timing / display_out / display_fetch /
display_linebuf / rgb2tmds / tmds_encoder / outputserdes) cocotb runner.

Run from the cocotb/ directory (position independent):
    python3 p1_display/run.py [--seed N] [--jobs N]

  * Builds with Icarus Verilog into ~/sgm_sim/p1/p1_display/sim_build (WSL
    internal filesystem), then runs each test module in its own subprocess
    (fresh simulator per module) in parallel (default jobs=4, --jobs 1 for
    sequential).  Every test module has a single @cocotb.test().
  * All build / cocotb / test logs are collected into p1_display/run.log.
  * After parsing every results.xml, prints to stdout EXACTLY ONE line:
        TEST_RESULT P1-08 PASS|FAIL seed=<seed> cycles=<total sim ns> wall_s=<x.xx> test=p1_display
    Exit code 0 on PASS, 1 on FAIL.
  * Every validation point prints a `CHECK <name> PASS|FAIL` line in run.log.
"""
from __future__ import annotations

import argparse
import datetime
import os
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
COCOTB_DIR = HERE.parent
SOC_DIR = HERE.parents[2]                # .../hw/soc
RTL_DIR = SOC_DIR / "rtl"
STUB_SERDES = SOC_DIR / "sim" / "cam_tb" / "stub_serdes.v"
DEFAULT_SEED = 20261222
HW_TOP = "p1_display_dut"
TEST_MODULES = [
    "test_full_frame",
    "test_slots_frames",
    "test_disabled",
    "test_stall_ready",
]
RTL_SOURCES = [
    "soc_hdmi_timing.sv",
    "soc_display_out.sv",
    "soc_display_fetch.sv",
    "soc_display_linebuf.sv",
    "rgb2tmds.v",
    "tmds_encoder.v",
    "outputserdes.v",
]


def source_list():
    srcs = [RTL_DIR / name for name in RTL_SOURCES]
    srcs.append(STUB_SERDES)
    srcs.append(HERE / "tb_top.sv")
    missing = [str(p) for p in srcs if not p.is_file()]
    if missing:
        raise FileNotFoundError("missing source(s): %s" % ", ".join(missing))
    return [str(p) for p in srcs]


def sim_paths():
    home = Path.home()
    base = home / "sgm_sim" / "p1" / "p1_display"
    build_dir = base / "sim_build"
    work_dir = base / "work"
    return base, build_dir, work_dir


def worker_env():
    env = dict(os.environ)
    py = [str(HERE), str(COCOTB_DIR / "lib")]
    if env.get("PYTHONPATH"):
        py.append(env["PYTHONPATH"])
    env["PYTHONPATH"] = os.pathsep.join(py)
    return env


def run_worker(module, seed, results_xml):
    """Child mode: run one cocotb test module against the already built sim."""
    from cocotb_tools.runner import get_runner

    _, build_dir, _ = sim_paths()
    os.environ["PYTHONPATH"] = worker_env()["PYTHONPATH"]
    os.environ["SEED"] = str(seed)
    runner = get_runner("icarus")
    # always=False: the parent has just built the simulator; this call only
    # restores the Runner fields for test() (compilation is skipped when the
    # sim binary is newer than the sources).
    runner.build(
        sources=source_list(),
        hdl_toplevel=HW_TOP,
        build_dir=str(build_dir),
        build_args=["-g2012"],
        timescale=("1ns", "1ps"),
        always=False,
    )
    rxml = Path(results_xml)
    if rxml.exists():
        rxml.unlink()
    runner.test(
        hdl_toplevel=HW_TOP,
        test_module=module,
        test_dir=str(HERE),
        build_dir=str(build_dir),
        seed=str(seed),
        timescale=("1ns", "1ps"),
        results_xml=str(rxml),
        extra_env={"SEED": str(seed)},
    )
    return 0


def parse_results(xml_path):
    """Return (tests, failures, sim_ns, details) from a cocotb results.xml."""
    if not xml_path.is_file():
        return 0, 1, 0, ["results.xml missing: %s" % xml_path]
    try:
        root = ET.parse(str(xml_path)).getroot()
    except ET.ParseError as exc:
        return 0, 1, 0, ["results.xml parse error: %s" % exc]
    tests = 0
    failures = 0
    sim_ns = 0
    details = []
    for tc in root.iter("testcase"):
        tests += 1
        bad = [c.tag for c in tc if c.tag in ("failure", "error")]
        if bad:
            failures += 1
            msg = ""
            for c in tc:
                if c.tag in ("failure", "error"):
                    msg = (c.get("message") or "")[:200]
                    break
            details.append("FAIL %s: %s" % (tc.get("name"), msg))
        # cocotb 2.1 stores the simulation duration (unit from the
        # sim_time_unit property, "ns" in our runs) in the <properties> block
        # of each testcase; older/newer formats may use a sim_time_ns attr.
        got = None
        for prop in tc.iter("property"):
            if prop.get("name") == "sim_time_duration":
                got = prop.get("value")
                break
            if prop.get("name") == "sim_time_stop":
                got = prop.get("value")
        if got is None:
            got = tc.get("sim_time_ns")
        if got is not None:
            try:
                sim_ns += int(float(got))
            except ValueError:
                pass
    return tests, failures, sim_ns, details


def main(argv=None):
    ap = argparse.ArgumentParser(description="P1-08 display cocotb test runner")
    ap.add_argument("--seed", type=int, default=DEFAULT_SEED,
                    help="fixed random seed (default %d)" % DEFAULT_SEED)
    ap.add_argument("--jobs", type=int, default=4,
                    help="parallel test-module subprocesses (default 4; 1=sequential)")
    ap.add_argument("--_worker", default=None, help=argparse.SUPPRESS)
    ap.add_argument("--_results", default=None, help=argparse.SUPPRESS)
    args = ap.parse_args(argv)
    seed = int(args.seed)

    if args._worker:
        return run_worker(args._worker, seed, args._results)

    here_log = HERE / "run.log"
    base, build_dir, work_dir = sim_paths()
    build_dir.mkdir(parents=True, exist_ok=True)
    work_dir.mkdir(parents=True, exist_ok=True)
    logs_dir = work_dir / "logs"
    if logs_dir.exists():
        shutil.rmtree(logs_dir)
    logs_dir.mkdir(parents=True, exist_ok=True)

    # Redirect fd 1/2 to run.log; keep the real stdout fd for the single
    # TEST_RESULT line.  This captures cocotb/runner/vvp output as well.
    sys.stdout.flush()
    sys.stderr.flush()
    orig_stdout_fd = os.dup(1)
    logf = open(here_log, "w", encoding="utf-8")
    os.dup2(logf.fileno(), 1)
    os.dup2(logf.fileno(), 2)
    wall0 = time.time()
    ok = False
    total_tests = 0
    total_failures = 1
    total_sim_ns = 0
    try:
        print("=== P1-08 display subsystem cocotb test (cocotb + iverilog) ===")
        print("time_utc=%s" % datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"))
        print("seed=%d" % seed)
        print("here=%s" % HERE)
        print("rtl_dir=%s" % RTL_DIR)
        print("stub_serdes=%s" % STUB_SERDES)
        print("build_dir=%s" % build_dir)
        print("test_modules=%s" % ",".join(TEST_MODULES))
        sys.stdout.flush()
        try:
            import cocotb
            print("cocotb_version=%s" % getattr(cocotb, "__version__", "?"))
        except Exception as exc:  # noqa: BLE001
            print("cocotb import warning: %r" % (exc,))

        from cocotb_tools.runner import get_runner

        srcs = source_list()
        print("--- build: toplevel=%s sources=%s" % (HW_TOP, [Path(s).name for s in srcs]))
        sys.stdout.flush()
        runner = get_runner("icarus")
        runner.build(
            sources=srcs,
            hdl_toplevel=HW_TOP,
            build_dir=str(build_dir),
            build_args=["-g2012"],
            timescale=("1ns", "1ps"),
            always=True,
        )
        print("--- build done, running %d test modules (jobs=%d)" % (len(TEST_MODULES), max(1, args.jobs)))
        sys.stdout.flush()

        env = worker_env()
        results = {}
        worker_logs = {}
        for m in TEST_MODULES:
            rxml = build_dir / ("results_%s.xml" % m)
            if rxml.exists():
                rxml.unlink()
            results[m] = rxml
            worker_logs[m] = logs_dir / ("%s.log" % m)

        def launch(m):
            lf = open(worker_logs[m], "w", encoding="utf-8")
            cmd = [sys.executable, str(HERE / "run.py"), "--_worker", m,
                   "--seed", str(seed), "--_results", str(results[m])]
            p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT,
                                 env=env, cwd=str(COCOTB_DIR))
            return p, lf

        jobs = max(1, int(args.jobs))
        pending = list(TEST_MODULES)
        running = []
        rc = {}
        while pending or running:
            while pending and len(running) < jobs:
                m = pending.pop(0)
                p, lf = launch(m)
                running.append((m, p, lf))
                print("--- started %s (pid %d) at +%.1fs" % (m, p.pid, time.time() - wall0))
                sys.stdout.flush()
            still = []
            for (m, p, lf) in running:
                ret = p.poll()
                if ret is None:
                    still.append((m, p, lf))
                else:
                    lf.close()
                    rc[m] = ret
                    print("--- finished %s rc=%d at +%.1fs" % (m, ret, time.time() - wall0))
                    sys.stdout.flush()
            running = still
            if running:
                time.sleep(0.2)

        # append worker logs to run.log in a deterministic order
        for m in TEST_MODULES:
            print("\n===== worker log: %s (rc=%s) =====" % (m, rc.get(m)))
            try:
                txt = worker_logs[m].read_text(encoding="utf-8", errors="replace")
            except OSError as exc:
                txt = "<<cannot read worker log: %r>>\n" % (exc,)
            sys.stdout.write(txt)
            if not txt.endswith("\n"):
                sys.stdout.write("\n")
            sys.stdout.flush()

        print("\n===== results summary =====")
        all_ok = True
        total_tests = 0
        total_failures = 0
        total_sim_ns = 0
        for m in TEST_MODULES:
            t, f, s, det = parse_results(results[m])
            print("%-18s tests=%d failures=%d sim_ns=%d rc=%s %s" %
                  (m, t, f, s, rc.get(m), "; ".join(det)))
            total_tests += t
            total_failures += f
            total_sim_ns += s
            if t < 1 or f != 0 or rc.get(m) != 0:
                all_ok = False
            try:
                txt = worker_logs[m].read_text(encoding="utf-8", errors="replace")
            except OSError:
                txt = ""
            if "CHECK " in txt:
                for line in txt.splitlines():
                    ls = line.strip()
                    if "CHECK " in ls and " FAIL" in ls:
                        all_ok = False
                        print("CHECK_FAIL_IN_LOG %s: %s" % (m, ls[-160:]))
            else:
                print("WARNING: no CHECK lines found in worker log of %s" % m)
                all_ok = False
        ok = all_ok and total_tests == len(TEST_MODULES) and total_failures == 0
        print("total_tests=%d total_failures=%d total_sim_ns=%d all_ok=%s" %
              (total_tests, total_failures, total_sim_ns, ok))
    except Exception as exc:  # noqa: BLE001
        import traceback
        print("RUNNER_EXCEPTION: %r" % (exc,))
        traceback.print_exc(file=sys.stdout)
        ok = False
        total_failures = max(total_failures, 1)
    finally:
        wall_s = time.time() - wall0
        status = "PASS" if ok else "FAIL"
        print("TEST_RESULT P1-08 %s seed=%d cycles=%d wall_s=%.2f test=p1_display" %
              (status, seed, int(total_sim_ns or 0), wall_s))
        try:
            sys.stdout.flush()
            sys.stderr.flush()
        except Exception:  # noqa: BLE001
            pass
        os.dup2(orig_stdout_fd, 1)
        os.dup2(orig_stdout_fd, 2)
        os.close(orig_stdout_fd)
        logf.close()
        # the ONLY line written to the real stdout:
        print("TEST_RESULT P1-08 %s seed=%d cycles=%d wall_s=%.2f test=p1_display" %
              (status, seed, int(total_sim_ns or 0), wall_s))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
