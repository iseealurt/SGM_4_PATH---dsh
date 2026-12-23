#!/usr/bin/env python3
"""P1-06 soc_lut_loader + soc_lut_preload_src cocotb runner.

Run from the cocotb/ directory (position independent):
    python3 p1_lut_loader/run.py [--seed N]

Builds with Icarus Verilog into ~/sgm_sim/p1/p1_lut_loader/sim_build (WSL
internal filesystem) and a second build sim_build_preload for the
soc_lut_preload_src wrapper top, runs the two cocotb test modules, parses the
results.xml files and prints exactly one machine-readable line:
    TEST_RESULT P1-06 PASS|FAIL seed=<seed> cycles=<total sim ns> wall_s=<x.xx> test=p1_lut_loader
All cocotb logs and the runner output are written to p1_lut_loader/run.log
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


def last_sim_end_since(log_path, offset):
    """Last SIM_END_NS value printed in the log after byte offset (0 if none)."""
    try:
        data = Path(log_path).read_bytes()[offset:]
    except OSError:
        return 0
    vals = []
    for line in data.decode("utf-8", "replace").splitlines():
        if "SIM_END_NS" in line:
            try:
                vals.append(int(line.split("SIM_END_NS", 1)[1].split()[0]))
            except (ValueError, IndexError):
                pass
    return vals[-1] if vals else 0


def stage_sources(build_dir, extra_sources):
    src_dir = build_dir / "sources"
    if src_dir.exists():
        shutil.rmtree(src_dir)
    src_dir.mkdir(parents=True, exist_ok=True)
    staged = []
    for name in ("soc_lut_loader.sv", "soc_lut_preload_src.sv"):
        src = RTL_DIR / name
        if not src.is_file():
            raise FileNotFoundError("missing RTL source: %s" % src)
        dst = src_dir / name
        shutil.copy2(str(src), str(dst))
        staged.append(str(dst))
    for src in extra_sources:
        src = Path(src)
        dst = src_dir / src.name
        shutil.copy2(str(src), str(dst))
        staged.append(str(dst))
    return staged


def main(argv=None):
    ap = argparse.ArgumentParser(description="P1-06 LUT loader + preload source cocotb test")
    ap.add_argument("--seed", type=int, default=DEFAULT_SEED, help="fixed random seed (default %d)" % DEFAULT_SEED)
    ap.add_argument("--testcase", default=None, help="optional: run only this testcase of test_lut_loader (debug)")
    args = ap.parse_args(argv)
    seed = int(args.seed)

    base = Path.home() / "sgm_sim" / "p1" / "p1_lut_loader"
    build_dir = base / "sim_build"
    build_preload = base / "sim_build_preload"
    log_path = HERE / "run.log"
    wall0 = time.time()
    tests = 0
    failures = 1
    sim_ns = 0
    ok = False
    with TeeFD(log_path):
        try:
            print("=== P1-06 soc_lut_loader + soc_lut_preload_src cocotb test ===", flush=True)
            print("time_utc=%s" % datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"), flush=True)
            print("seed=%d" % seed, flush=True)
            print("here=%s" % HERE, flush=True)
            print("rtl_dir=%s" % RTL_DIR, flush=True)
            print("build_dir=%s" % build_dir, flush=True)
            print("build_preload=%s" % build_preload, flush=True)
            env = {"PYTHONPATH": str(HERE) + ":" + str(HERE.parent) + ":" + str(HERE.parent / "lib"), "SEED": str(seed)}
            runner = get_runner("icarus")
            total_tests = 0
            total_failures = 0
            total_sim = 0
            for tag, bdir, toplevel, test_module, extra in (
                ("loader", build_dir, "soc_lut_loader", "test_lut_loader", []),
                ("preload", build_preload, "preload_tb_top", "test_lut_preload", [HERE / "preload_tb_top.sv"]),
            ):
                sources = stage_sources(bdir, extra)
                print("--- build/run %s: toplevel=%s module=%s sources=%s" %
                      (tag, toplevel, test_module, [Path(s).name for s in sources]), flush=True)
                runner.build(
                    sources=sources,
                    hdl_toplevel=toplevel,
                    build_dir=str(bdir),
                    build_args=["-g2012"],
                    timescale=("1ns", "1ps"),
                    always=True,
                )
                results_xml = bdir / "results.xml"
                if results_xml.exists():
                    results_xml.unlink()
                try:
                    log_off = log_path.stat().st_size
                except OSError:
                    log_off = 0
                tkw = {}
                if args.testcase and tag == "loader":
                    tkw["testcase"] = args.testcase
                res = runner.test(
                    hdl_toplevel=toplevel,
                    test_module=test_module,
                    test_dir=str(HERE),
                    build_dir=str(bdir),
                    extra_env=env,
                    results_xml=str(results_xml),
                    seed=str(seed),
                    **tkw,
                )
                if res:
                    results_xml = Path(res)
                t, f = parse_results(results_xml)
                time.sleep(0.4)  # let the tee pump flush the child output
                s = last_sim_end_since(log_path, log_off)
                print("--- %s: tests=%d failures=%d sim_ns=%d" % (tag, t, f, s), flush=True)
                total_tests += t
                total_failures += f
                total_sim += s
            tests, failures, sim_ns = total_tests, total_failures, total_sim
        except Exception as exc:  # noqa: BLE001
            print("RUNNER_EXCEPTION: %r" % (exc,), flush=True)
            import traceback
            traceback.print_exc(file=sys.stdout)
            tests, failures = 0, 1
        wall_s = time.time() - wall0
        ok = tests > 0 and failures == 0
        status = "PASS" if ok else "FAIL"
        print("tests=%d failures=%d" % (tests, failures), flush=True)
        print("TEST_RESULT P1-06 %s seed=%d cycles=%d wall_s=%.2f test=p1_lut_loader" %
              (status, seed, int(sim_ns or 0), wall_s), flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
