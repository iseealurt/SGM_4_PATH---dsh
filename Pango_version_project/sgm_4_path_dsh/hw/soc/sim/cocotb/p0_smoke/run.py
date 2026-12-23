#!/usr/bin/env python3
"""P0 cocotb smoke runner (cocotb 2.1.0 + Icarus 12.0 + cocotbext-axi 0.1.28).

Usage (WSL):  cd hw/soc/sim/cocotb && python3 p0_smoke/run.py [--seed N]
Build dir is inside WSL (~/sgm_sim/p0_smoke/sim_build), never on /mnt/e.
Last stdout line:  TEST_RESULT P0 PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=p0_smoke
Exit code 0 on PASS, 1 on FAIL.  Full simulator/cocotb log: p0_smoke/run.log
"""

from __future__ import annotations

import argparse
import re
import sys
import time
import traceback
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
COCOTB_DIR = HERE.parent
for p in (str(COCOTB_DIR / "lib"), str(HERE)):
    if p not in sys.path:
        sys.path.insert(0, p)

from cocotb_tools.runner import get_runner  # noqa: E402

TOP = "p0_smoke_dut"
TEST_MODULE = "test_p0_smoke"


def parse_results_xml(xml_path: Path) -> dict:
    """Return {'tests', 'failures', 'errors', 'skipped', 'time'} from results.xml."""
    out = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0, "time": 0.0, "sim_ns": 0.0}
    if not xml_path.exists():
        return out
    root = ET.parse(xml_path).getroot()
    try:
        out["time"] = float(root.attrib.get("time", 0.0))
    except (TypeError, ValueError):
        pass
    for tc in root.iter("testcase"):
        out["tests"] += 1
        if tc.find("failure") is not None:
            out["failures"] += 1
        if tc.find("error") is not None:
            out["errors"] += 1
        if tc.find("skipped") is not None:
            out["skipped"] += 1
        # cocotb 2.1 stores per-testcase sim time properties (unit ns)
        for prop in tc.iter("property"):
            if prop.attrib.get("name") in ("sim_time_stop", "sim_time_duration"):
                try:
                    out["sim_ns"] = max(out["sim_ns"], float(prop.attrib.get("value", 0.0)))
                except (TypeError, ValueError):
                    pass
    return out


def sim_time_ns_from_log(log_path: Path) -> float:
    """Best-effort simulation end time from the cocotb log (ns)."""
    if not log_path.exists():
        return 0.0
    txt = log_path.read_text(encoding="utf-8", errors="replace")
    # cocotb 2.x summary: "*** ... sim time 1234.00 ns" / "Simulation time: ..."
    pats = [
        r"sim(?:ulation)? time[^0-9]*([0-9]+(?:\.[0-9]+)?)\s*ns",
        r"Time:\s*([0-9]+(?:\.[0-9]+)?)\s*ns",
    ]
    best = 0.0
    for pat in pats:
        for m in re.finditer(pat, txt, re.I):
            best = max(best, float(m.group(1)))
    return best


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="P0 cocotb smoke")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--no-build", action="store_true", help="reuse existing sim_build")
    ap.add_argument("--always-build", action="store_true", default=True)
    args = ap.parse_args(argv)
    seed = int(args.seed)

    wall0 = time.time()
    build_dir = Path.home() / "sgm_sim" / "p0_smoke" / "sim_build"
    build_dir.mkdir(parents=True, exist_ok=True)
    results_xml = HERE / "results.xml"
    log_file = HERE / "run.log"
    build_log = HERE / "build.log"

    status = False
    counts = {"tests": 0, "failures": 0, "errors": 0}
    sim_ns = 0.0
    sim_exit = 0
    try:
        runner = get_runner("icarus")
        if not args.no_build:
            runner.build(
                sources=[HERE / "p0_smoke_dut.sv"],
                hdl_toplevel=TOP,
                build_dir=build_dir,
                build_args=["-g2012"],
                timescale=("1ns", "1ps"),
                always=True,
                log_file=build_log,
            )
        try:
            runner.test(
                hdl_toplevel=TOP,
                test_module=TEST_MODULE,
                test_dir=str(HERE),
                build_dir=build_dir,
                seed=seed,
                timescale=("1ns", "1ps"),
                results_xml=str(results_xml),
                log_file=str(log_file),
            )
        except SystemExit as exc:
            sim_exit = int(exc.code or 0) if isinstance(exc.code, int) else 1
        counts = parse_results_xml(results_xml)
        sim_ns = counts["sim_ns"] or sim_time_ns_from_log(log_file)
        status = (sim_exit == 0 and counts["tests"] > 0 and counts["failures"] == 0
                  and counts["errors"] == 0 and counts["skipped"] == 0)
    except Exception:
        traceback.print_exc()
        status = False
    wall = time.time() - wall0
    line = (f"TEST_RESULT P0 {'PASS' if status else 'FAIL'} seed={seed} "
            f"cycles={sim_ns:.0f} wall_s={wall:.2f} test=p0_smoke "
            f"tests={counts['tests']} failures={counts['failures']} errors={counts['errors']} "
            f"log={log_file}")
    print(line, flush=True)
    return 0 if status else 1


if __name__ == "__main__":
    sys.exit(main())
