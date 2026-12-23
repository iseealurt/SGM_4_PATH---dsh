#!/usr/bin/env python3
"""RTL cross-check runner for cocotb/lib references (cocotb + Icarus, real RTL).

Checks (each builds the unmodified RTL source in ~/sgm_sim/rtl_checks/<name>/):
  1. tmds  : tmds_ref.TmdsEncoder vs hw/soc/rtl/tmds_encoder.v  (random 20k cycles)
  2. dvp   : dvp.DvpSource + decode_dvp_samples vs hw/soc/rtl/soc_dvp_capture.sv
  3. sccb  : sccb_slave.SccbSlave vs hw/soc/rtl/soc_sccb_wr.sv (via sccb_wrap.sv)

Run via `make rtlcheck` from cocotb/ (or `python3 lib/rtl_checks/run_rtl_check.py`).
Last stdout line: TEST_RESULT RTLCHECK PASS|FAIL seed=<seed> cycles=<ns> wall_s=<s> tests=3 ...
Per-check logs: lib/rtl_checks/run_<name>.log ; combined summary: lib/rtl_checks/run_rtl.log
"""

from __future__ import annotations

import argparse
import datetime as _dt
import sys
import time
import traceback
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
LIB_DIR = HERE.parent
COCOTB_DIR = LIB_DIR.parent
RTL_DIR = COCOTB_DIR.parent.parent / "rtl"  # hw/soc/sim/cocotb -> hw/soc/rtl

for p in (str(LIB_DIR), str(HERE)):
    if p not in sys.path:
        sys.path.insert(0, p)

from cocotb_tools.runner import get_runner  # noqa: E402

CHECKS = [
    {
        "name": "tmds", "top": "tmds_encoder", "test_module": "test_tmds_rtl",
        "sources": [RTL_DIR / "tmds_encoder.v"],
    },
    {
        "name": "dvp", "top": "soc_dvp_capture", "test_module": "test_dvp_rtl",
        "sources": [RTL_DIR / "soc_dvp_capture.sv"],
    },
    {
        "name": "sccb", "top": "sccb_wrap", "test_module": "test_sccb_rtl",
        "sources": [RTL_DIR / "soc_sccb_wr.sv", HERE / "sccb_wrap.sv"],
    },
]


def _parse_xml(xml_path: Path) -> dict:
    out = {"tests": 0, "failures": 0, "errors": 0, "sim_ns": 0.0}
    if not xml_path.exists():
        return out
    root = ET.parse(xml_path).getroot()
    for tc in root.iter("testcase"):
        out["tests"] += 1
        out["failures"] += tc.find("failure") is not None
        out["errors"] += tc.find("error") is not None
        for prop in tc.iter("property"):
            if prop.attrib.get("name") in ("sim_time_stop", "sim_time_duration"):
                try:
                    out["sim_ns"] = max(out["sim_ns"], float(prop.attrib.get("value", "0")))
                except ValueError:
                    pass
    return out


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--only", default="", help="comma-separated subset of check names (tmds,dvp,sccb)")
    args = ap.parse_args(argv)
    seed = args.seed
    only = {s.strip() for s in args.only.split(",") if s.strip()}
    wall0 = time.time()
    rows = []
    all_ok = True
    total_sim_ns = 0.0
    lines = []
    for chk in CHECKS:
        if only and chk["name"] not in only:
            continue
        name = chk["name"]
        build_dir = Path.home() / "sgm_sim" / "rtl_checks" / name / "sim_build"
        build_dir.mkdir(parents=True, exist_ok=True)
        results_xml = HERE / f"results_{name}.xml"
        log_file = HERE / f"run_{name}.log"
        info = {"tests": 0, "failures": 0, "errors": 0, "sim_ns": 0.0}
        err = ""
        t0 = time.time()
        try:
            missing = [str(s) for s in chk["sources"] if not Path(s).exists()]
            if missing:
                raise FileNotFoundError(f"missing RTL source: {missing}")
            runner = get_runner("icarus")
            runner.build(sources=chk["sources"], hdl_toplevel=chk["top"], build_dir=build_dir,
                         build_args=["-g2012"], timescale=("1ns", "1ps"), always=True,
                         log_file=str(HERE / f"build_{name}.log"))
            try:
                runner.test(hdl_toplevel=chk["top"], test_module=chk["test_module"],
                            test_dir=str(HERE), build_dir=build_dir, seed=seed,
                            timescale=("1ns", "1ps"), results_xml=str(results_xml),
                            log_file=str(log_file))
            except SystemExit:
                pass
            info = _parse_xml(results_xml)
        except Exception as exc:  # noqa: BLE001
            err = f"{type(exc).__name__}: {exc}"
            traceback.print_exc()
        ok = (not err) and info["tests"] > 0 and info["failures"] == 0 and info["errors"] == 0
        all_ok = all_ok and ok
        total_sim_ns += info["sim_ns"]
        w = time.time() - t0
        row = (f"RTLCHECK {name}: {'PASS' if ok else 'FAIL'} tests={info['tests']} "
               f"failures={info['failures']} errors={info['errors']} sim_ns={info['sim_ns']:.0f} "
               f"wall_s={w:.2f} seed={seed} log={log_file}" + (f" error={err}" if err else ""))
        rows.append(row)
        lines.append(row)
        print(row, flush=True)
    wall = time.time() - wall0
    summary = [
        f"# lib RTL cross-check {_dt.datetime.now(_dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')} "
        f"seed={seed} tests={len(rows)} wall_s={wall:.2f}",
        *lines,
        f"# result: {'PASS' if all_ok else 'FAIL'}",
    ]
    try:
        (HERE / "run_rtl.log").write_text("\n".join(summary) + "\n", encoding="utf-8")
    except OSError:
        pass
    print(f"TEST_RESULT RTLCHECK {'PASS' if all_ok else 'FAIL'} seed={seed} cycles={total_sim_ns:.0f} "
          f"wall_s={wall:.2f} test=lib/rtl_checks tests={len(rows)} "
          f"failures={0 if all_ok else 1} errors=0 log={HERE / 'run_rtl.log'}", flush=True)
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
