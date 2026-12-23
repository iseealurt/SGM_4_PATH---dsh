#!/usr/bin/env python3
"""P1-05 soc_pseudo_writer cocotb runner.

Run from the cocotb/ directory (position independent):
    python3 p1_pseudo_writer/run.py [--seed N]

Builds with Icarus Verilog into ~/sgm_sim/p1/p1_pseudo_writer/sim_build (WSL
internal filesystem), runs the cocotb test module, parses results.xml and
prints exactly one machine-readable line:
    TEST_RESULT P1-05 PASS|FAIL seed=<seed> cycles=<total sim ns> wall_s=<x.xx> test=p1_pseudo_writer
All cocotb logs and the runner output are written to p1_pseudo_writer/run.log
(OS-level fd tee, so the cocotb/vvp child output is captured too).
Exit code 0 on PASS, 1 on FAIL.
"""
import argparse
import datetime
import os
import shutil
import sys
import threading
import time
import xml.etree.ElementTree as ET
from pathlib import Path

from cocotb_tools.runner import get_runner

HERE = Path(__file__).resolve().parent
SOC_DIR = HERE.parents[2]            # .../hw/soc
RTL_DIR = SOC_DIR / "rtl"
TOPLEVEL = "soc_pseudo_writer"
RTL_SOURCES = ["soc_pseudo_writer.sv"]
DEFAULT_SEED = 20261222
sys.path[:0] = [str(HERE.parent / "lib"), str(HERE)]


class TeeFD:
    """Redirect OS-level fd 1/2 into run.log while still echoing to the console."""

    def __init__(self, path):
        self.path = Path(path)
        self._f = None
        self._saved_out = None
        self._saved_err = None
        self._thread = None
        self._r = None

    def __enter__(self):
        sys.stdout.flush()
        sys.stderr.flush()
        self._f = open(self.path, "w", encoding="utf-8", errors="replace", buffering=1)
        self._saved_out = os.dup(1)
        self._saved_err = os.dup(2)
        r, w = os.pipe()
        os.dup2(w, 1)
        os.dup2(w, 2)
        os.close(w)
        self._r = r
        saved_out, f = self._saved_out, self._f

        def pump():
            while True:
                try:
                    data = os.read(r, 65536)
                except OSError:
                    break
                if not data:
                    break
                try:
                    f.write(data.decode("utf-8", "replace"))
                    f.flush()
                except Exception:
                    pass
                try:
                    os.write(saved_out, data)
                except OSError:
                    pass

        self._thread = threading.Thread(target=pump, daemon=True)
        self._thread.start()
        return self

    def __exit__(self, exc_type, exc, tb):
        try:
            sys.stdout.flush()
            sys.stderr.flush()
        except Exception:
            pass
        os.dup2(self._saved_out, 1)
        os.dup2(self._saved_err, 2)
        # drain the pipe BEFORE closing saved_out/saved_err: the pump still
        # echoes the final bytes to the original console fds.
        if self._thread is not None:
            self._thread.join(timeout=10)
        os.close(self._saved_out)
        os.close(self._saved_err)
        if self._r is not None:
            os.close(self._r)
        if self._f is not None:
            self._f.close()
        return False


def parse_results(xml_path):
    """Return (tests, failures) from a cocotb results.xml."""
    if not xml_path or not Path(xml_path).is_file():
        return 0, 1
    root = ET.parse(str(xml_path)).getroot()
    tests = 0
    failures = 0
    for tc in root.iter("testcase"):
        tests += 1
        if any(c.tag in ("failure", "error") for c in tc):
            failures += 1
    return tests, failures


def last_sim_end(log_path):
    try:
        txt = Path(log_path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return 0
    vals = []
    for line in txt.splitlines():
        if "SIM_END_NS" in line:
            try:
                vals.append(int(line.split("SIM_END_NS", 1)[1].split()[0]))
            except (ValueError, IndexError):
                pass
    return vals[-1] if vals else 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="P1-05 pseudo-colour writer cocotb test")
    ap.add_argument("--seed", type=int, default=DEFAULT_SEED, help="fixed random seed (default %d)" % DEFAULT_SEED)
    ap.add_argument("--testcase", default=None, help="optional: run only one cocotb testcase (debug)")
    args = ap.parse_args(argv)
    seed = int(args.seed)

    build_dir = Path.home() / "sgm_sim" / "p1" / "p1_pseudo_writer" / "sim_build"
    result_xml = build_dir / "results.xml"
    log_path = HERE / "run.log"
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

    wall0 = time.time()
    tests = 0
    failures = 1
    sim_ns = 0
    ok = False
    with TeeFD(log_path):
        try:
            print("=== P1-05 soc_pseudo_writer cocotb test ===", flush=True)
            print("time_utc=%s" % datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"), flush=True)
            print("seed=%d" % seed, flush=True)
            print("here=%s" % HERE, flush=True)
            print("rtl_dir=%s" % RTL_DIR, flush=True)
            print("build_dir=%s" % build_dir, flush=True)
            print("sources=%s" % ", ".join(RTL_SOURCES), flush=True)
            runner = get_runner("icarus")
            runner.build(
                sources=sources,
                hdl_toplevel=TOPLEVEL,
                build_dir=str(build_dir),
                build_args=["-g2012"],
                timescale=("1ns", "1ps"),
                always=True,
            )
            if result_xml.exists():
                result_xml.unlink()
            kwargs = dict(
                hdl_toplevel=TOPLEVEL,
                test_module="test_pseudo_writer",
                test_dir=str(HERE),
                build_dir=str(build_dir),
                extra_env={"PYTHONPATH": str(HERE) + ":" + str(HERE.parent) + ":" + str(HERE.parent / "lib"), "SEED": str(seed)},
                results_xml=str(result_xml),
                seed=str(seed),
            )
            if args.testcase:
                kwargs["testcase"] = args.testcase
            res = runner.test(**kwargs)
            if res:
                result_xml = Path(res)
            tests, failures = parse_results(result_xml)
            time.sleep(0.4)
            sim_ns = last_sim_end(log_path)
        except Exception as exc:  # noqa: BLE001
            print("RUNNER_EXCEPTION: %r" % (exc,), flush=True)
            import traceback
            traceback.print_exc(file=sys.stdout)
            tests, failures = 0, 1
        wall_s = time.time() - wall0
        ok = tests > 0 and failures == 0
        status = "PASS" if ok else "FAIL"
        print("tests=%d failures=%d" % (tests, failures), flush=True)
        print("TEST_RESULT P1-05 %s seed=%d cycles=%d wall_s=%.2f test=p1_pseudo_writer" %
              (status, seed, int(sim_ns or 0), wall_s), flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
