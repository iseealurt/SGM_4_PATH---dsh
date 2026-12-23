#!/usr/bin/env python3
"""P1-01 runner: soc_sccb_wr + soc_ov5640_init (+ table + sccb_wr).

Contract:
  cd hw/soc/sim/cocotb && python3 p1_sccb_init/run.py [--seed N]

The script copies the RTL sources into ~/sgm_sim/p1/p1_sccb_init/src, builds
three Icarus Verilog elaborations inside ~/sgm_sim/p1/p1_sccb_init/sim_build,
runs the cocotb 2.1.0 test modules on them, parses the results XML files
returned by runner.test() and prints exactly one summary line:

  TEST_RESULT P1-01 PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=p1_sccb_init

Everything (build output, cocotb logs, summary) is written to
p1_sccb_init/run.log as well as to stdout.  Exit code 0 = PASS, 1 = FAIL.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import threading
import time
import traceback
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL_DIR = HERE.parents[2] / "rtl"
WORK_ROOT = Path.home() / "sgm_sim" / "p1" / HERE.name
BUILD_ROOT = WORK_ROOT / "sim_build"
SRC_DIR = WORK_ROOT / "src"


class TeeFD:
    """Redirect OS-level fd 1/2 into run.log while still echoing to the console."""

    def __init__(self, path: Path):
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
        # join the pump before closing the saved fds: the pump may still be
        # echoing the last chunk to the console when the pipe write ends close
        if self._thread is not None:
            self._thread.join(timeout=10)
        os.close(self._saved_out)
        os.close(self._saved_err)
        if self._r is not None:
            os.close(self._r)
        if self._f is not None:
            self._f.close()
        return False


def copy_sources(names):
    SRC_DIR.mkdir(parents=True, exist_ok=True)
    out = []
    for n in names:
        shutil.copy2(RTL_DIR / n, SRC_DIR / n)
        out.append(SRC_DIR / n)
    return out


def parse_results(xml_path):
    """Return (list of (testcase, passed), error_string_or_None)."""
    cases = []
    try:
        root = ET.parse(xml_path).getroot()
    except Exception as e:  # noqa: BLE001
        return cases, f"cannot parse {xml_path}: {e}"
    for tc in root.iter("testcase"):
        name = tc.get("name") or tc.get("classname") or "?"
        bad = [c.tag for c in tc if c.tag in ("failure", "error", "skipped")]
        cases.append((name, not bad, bad))
    if not cases:
        return cases, f"no testcase in {xml_path}"
    return cases, None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--seed", type=int, default=20261222, help="deterministic seed (default 20261222)")
    args = ap.parse_args()
    seed = args.seed
    t_wall0 = time.time()
    overall = False
    sim_ns_total = 0
    failure_notes: list[str] = []

    with TeeFD(HERE / "run.log"):
        try:
            import cocotb
            from cocotb_tools.runner import get_runner

            print("=== P1-01 soc_sccb_wr + soc_ov5640_init cocotb regression ===", flush=True)
            print(f"seed={seed} default_seed=20261222 cocotb={cocotb.__version__} python={sys.version.split()[0]}", flush=True)
            print(f"test_dir={HERE}", flush=True)
            print(f"rtl_dir={RTL_DIR}", flush=True)
            print(f"build_root={BUILD_ROOT}", flush=True)

            SCCB_FAST_TICK = 4
            INIT_PARAMS = {
                "CLK_HZ": 1_000_000,      # US = CLK_HZ/1e6 = 1 -> SCCB tick = 1 clk
                "RST_LOW_US": 10,         # 10 clk
                "RST_WAIT_US": 20,        # 20 clk
                "WR_GAP_US": 2,           # 2 clk between entries
                "RESET_GAP_US": 6,        # 6 clk after 0x3008=0x82
                "RETRY_MAX": 3,           # 3 attempts per entry
            }
            specs = [
                {
                    "name": "sccb_fast",
                    "toplevel": "soc_sccb_wr",
                    "sources": copy_sources(["soc_sccb_wr.sv"]),
                    "parameters": {"TICK_DIV": SCCB_FAST_TICK},
                    "test_module": "test_sccb_wr",
                },
                {
                    "name": "sccb_250k",
                    "toplevel": "soc_sccb_wr",
                    "sources": copy_sources(["soc_sccb_wr.sv"]),
                    "parameters": {"TICK_DIV": 100},
                    "test_module": "test_sccb_250k",
                },
                {
                    "name": "ov5640_init",
                    "toplevel": "soc_ov5640_init",
                    "sources": copy_sources(["soc_ov5640_table.sv", "soc_sccb_wr.sv", "soc_ov5640_init.sv"]),
                    "parameters": INIT_PARAMS,
                    "test_module": "test_ov5640_init",
                },
            ]

            all_cases: list[tuple[str, str, bool]] = []
            for spec in specs:
                name = spec["name"]
                print(f"\n--- [{name}] build hdl_toplevel={spec['toplevel']} parameters={spec['parameters']} ---", flush=True)
                runner = get_runner("icarus")
                build_dir = BUILD_ROOT / name
                if build_dir.exists():
                    shutil.rmtree(build_dir)
                runner.build(
                    sources=[str(s) for s in spec["sources"]],
                    hdl_toplevel=spec["toplevel"],
                    build_dir=str(build_dir),
                    build_args=["-g2012"],
                    parameters=spec["parameters"],
                    timescale=("1ns", "1ps"),
                    always=True,
                )
                meta = build_dir / "meta.json"
                results_xml = HERE / f"results_{name}.xml"
                if results_xml.exists():
                    results_xml.unlink()
                print(f"--- [{name}] run cocotb test_module={spec['test_module']} ---", flush=True)
                xml_path = runner.test(
                    test_module=spec["test_module"],
                    hdl_toplevel=spec["toplevel"],
                    build_dir=str(build_dir),
                    test_dir=str(HERE),
                    results_xml=str(results_xml),
                    seed=seed,
                    timescale=("1ns", "1ps"),
                    extra_env={"A2_META": str(meta)},
                )
                cases, perr = parse_results(Path(xml_path))
                if perr:
                    failure_notes.append(f"[{name}] {perr}")
                if meta.exists():
                    try:
                        sim_ns_total += int(json.loads(meta.read_text())["sim_time_ns"])
                    except Exception as e:  # noqa: BLE001
                        failure_notes.append(f"[{name}] cannot read meta: {e}")
                else:
                    failure_notes.append(f"[{name}] meta.json missing (no sim time recorded)")
                for cname, ok, bad in cases:
                    all_cases.append((name, cname, ok))
                    print(f"RESULT [{name}] {cname}: {'PASS' if ok else 'FAIL ' + ','.join(bad)}", flush=True)

            # ---- aggregate ----
            has_case = len(all_cases) > 0
            all_ok = has_case and all(ok for _, _, ok in all_cases) and not failure_notes
            overall = all_ok
            print("\n=== P1-01 summary ===", flush=True)
            for name, cname, ok in all_cases:
                print(f"  {name:12s} {cname:32s} {'PASS' if ok else 'FAIL'}", flush=True)
            if failure_notes:
                for n in failure_notes:
                    print(f"  NOTE: {n}", flush=True)
            print(f"  testcases={len(all_cases)} passed={sum(1 for _, _, ok in all_cases if ok)} sim_ns={sim_ns_total}", flush=True)
        except Exception:  # noqa: BLE001
            traceback.print_exc()
            overall = False
        wall = time.time() - t_wall0
        result_line = (
            f"TEST_RESULT P1-01 {'PASS' if overall else 'FAIL'} seed={seed} "
            f"cycles={sim_ns_total} wall_s={wall:.2f} test=p1_sccb_init"
        )
        print(result_line, flush=True)
    return 0 if overall else 1


if __name__ == "__main__":
    sys.exit(main())
