#!/usr/bin/env python3
"""P1-07 UART / command shell / statistics / ms_tick cocotb runner.

Run from the cocotb/ directory (position independent):
    python3 p1_uart_cmd/run.py [--seed N]

Builds with Icarus Verilog into ~/sgm_sim/p1/p1_uart_cmd/sim_build (WSL internal
filesystem), runs the cocotb test module, parses results.xml and prints exactly
one machine-readable line:
    TEST_RESULT P1-07 PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=p1_uart_cmd
All cocotb logs and the runner output are also written to p1_uart_cmd/run.log.
Exit code 0 on PASS, 1 on FAIL.
"""
import argparse
import datetime
import os
import shutil
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

from cocotb_tools.runner import get_runner

HERE = Path(__file__).resolve().parent
SOC_DIR = HERE.parents[2]            # .../hw/soc
RTL_DIR = SOC_DIR / "rtl"
TOPLEVEL = "tb_uart_cmd_top"
RTL_SOURCES = [
    "soc_uart_rx.sv",
    "soc_uart_tx.sv",
    "soc_uart_line_rx.sv",
    "soc_cmd_shell.sv",
    "soc_stats.sv",
    "soc_ms_tick.sv",
]
DEFAULT_SEED = 20261222


def parse_results(xml_path: Path):
    """Return (tests, failures, sim_time_ns or None) from cocotb results.xml."""
    if not xml_path or not Path(xml_path).is_file():
        return 0, 1, None
    root = ET.parse(str(xml_path)).getroot()
    cases = root.iter("testcase")
    tests = 0
    failures = 0
    sim_ns = None
    for tc in cases:
        tests += 1
        bad = [c for c in tc if c.tag in ("failure", "error")]
        if bad:
            failures += 1
        for attr in ("sim_time_ns", "sim_time"):
            v = tc.get(attr)
            if v:
                try:
                    v = int(float(v))
                except ValueError:
                    continue
                sim_ns = v if sim_ns is None else max(sim_ns, v)
        # cocotb 2.1 records per-test properties: sim_time_stop is absolute sim time
        for prop in tc.iter("property"):
            if prop.get("name") in ("sim_time_stop", "sim_time_duration"):
                try:
                    v = int(float(prop.get("value", "")))
                except ValueError:
                    continue
                sim_ns = v if sim_ns is None else max(sim_ns, v)
    # fallbacks for a suite-level sim time attribute
    if sim_ns is None:
        for ts in root.iter("testsuite"):
            for attr in ("sim_time_ns", "sim_time"):
                v = ts.get(attr)
                if v:
                    sim_ns = int(float(v))
                    break
            if sim_ns is not None:
                break
    return tests, failures, sim_ns


def main(argv=None):
    ap = argparse.ArgumentParser(description="P1-07 UART/cmd shell/stats/ms_tick cocotb test")
    ap.add_argument("--seed", type=int, default=DEFAULT_SEED, help="fixed random seed (default %d)" % DEFAULT_SEED)
    ap.add_argument("--testcase", default=None, help="optional: run only one cocotb testcase (debug)")
    args = ap.parse_args(argv)
    seed = int(args.seed)

    build_dir = Path.home() / "sgm_sim" / "p1" / "p1_uart_cmd" / "sim_build"
    result_xml = build_dir / "results.xml"
    log_path = HERE / "run.log"

    # copy RTL sources into the WSL-internal build directory (avoid building from /mnt/*)
    src_dir = build_dir / "sources"
    if src_dir.exists():
        shutil.rmtree(src_dir)
    src_dir.mkdir(parents=True, exist_ok=True)
    sources = []
    for name in RTL_SOURCES:
        src = RTL_DIR / name
        if not src.is_file():
            sys.stderr.write("missing RTL source: %s\n" % src)
            return 1
        dst = src_dir / name
        shutil.copy2(str(src), str(dst))
        sources.append(str(dst))
    wrapper = HERE / "tb_uart_cmd_top.sv"
    shutil.copy2(str(wrapper), str(src_dir / wrapper.name))
    sources.append(str(src_dir / wrapper.name))

    # Capture EVERYTHING (runner messages, cocotb log, vvp output, CHECK lines,
    # TEST_RESULT) into run.log at the file-descriptor level, so it also works when
    # the caller redirects stdout/stderr (e.g. Makefile). The complete log is echoed
    # to the original stdout at the end, so the console/stdout still gets the same
    # text and TEST_RESULT is the last line.
    logf = open(log_path, "w", encoding="utf-8")
    saved_out = os.fdopen(os.dup(1), "w", encoding="utf-8")
    saved_err = os.fdopen(os.dup(2), "w", encoding="utf-8")
    os.dup2(logf.fileno(), 1)
    os.dup2(logf.fileno(), 2)
    try:
        sys.stdout.reconfigure(line_buffering=True)
        sys.stderr.reconfigure(line_buffering=True)
    except Exception:  # noqa: BLE001 - best effort
        pass
    wall0 = time.time()
    tests = 0
    failures = 1
    sim_ns = None
    ok = False
    try:
        print("=== P1-07 UART/cmd shell/stats/ms_tick cocotb test ===")
        print("time_utc=%s" % datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"))
        print("seed=%d" % seed)
        print("here=%s" % HERE)
        print("rtl_dir=%s" % RTL_DIR)
        print("build_dir=%s" % build_dir)
        print("sources=%s" % ", ".join(RTL_SOURCES + [wrapper.name]))
        sys.stdout.flush()
        runner = get_runner("icarus")
        runner.build(
            sources=sources,
            hdl_toplevel=TOPLEVEL,
            build_dir=str(build_dir),
            build_args=["-g2012"],
            timescale=("1ns", "1ps"),
            always=True,
        )
        kwargs = dict(
            hdl_toplevel=TOPLEVEL,
            test_module="test_uart_cmd",
            test_dir=str(HERE),
            build_dir=str(build_dir),
            test_args=[],
            extra_env={"PYTHONPATH": str(HERE) + ":" + str(HERE.parent) + ":" + str(SOC_DIR / "sim" / "cocotb"),
                       "P1_SEED": str(seed)},
            results_xml=str(result_xml),
            seed=str(seed),
        )
        if args.testcase:
            kwargs["testcase"] = args.testcase
        res = runner.test(**kwargs)
        if res:
            result_xml = Path(res)
        tests, failures, sim_ns = parse_results(result_xml)
        # fallback: the last cocotb test prints "SIM_END_NS <n>"
        if sim_ns is None:
            try:
                for line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
                    if line.strip().startswith("SIM_END_NS "):
                        sim_ns = int(line.split()[1])
            except OSError:
                pass
        if sim_ns is None:
            sim_ns = 0
    except Exception as exc:  # noqa: BLE001 - report as FAIL, never crash silently
        print("RUNNER_EXCEPTION: %r" % (exc,))
        import traceback
        traceback.print_exc(file=sys.stdout)
        tests, failures = 0, 1
    finally:
        wall_s = time.time() - wall0
        ok = tests > 0 and failures == 0
        status = "PASS" if ok else "FAIL"
        print("tests=%d failures=%d" % (tests, failures))
        print("TEST_RESULT P1-07 %s seed=%d cycles=%d wall_s=%.2f test=p1_uart_cmd" % (status, seed, int(sim_ns or 0), wall_s))
        try:
            sys.stdout.flush()
            sys.stderr.flush()
        except Exception:  # noqa: BLE001
            pass
        logf.flush()
        # restore the original stdout/stderr, then echo the complete run.log to the console
        os.dup2(saved_out.fileno(), 1)
        os.dup2(saved_err.fileno(), 2)
        sys.stdout = saved_out
        sys.stderr = saved_err
        try:
            saved_out.write(log_path.read_text(encoding="utf-8", errors="replace"))
            saved_out.flush()
        except Exception:  # noqa: BLE001
            pass
        logf.close()
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
