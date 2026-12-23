#!/usr/bin/env python3
"""P2 DDR3 controller IP (HMIC_S v1.16a ddr3_std) S0 feasibility probe / runner.

What this script does (real execution, no mocks):
  * inventories ipcore/ddr3_std sources (encrypted .vp vs plaintext .v);
  * collects the real IP sources (ddr3_std.v, ddr3_std_ddrphy_top.v, rtl/**),
    the two-device Micron model (hw/soc/sim/ddr3_model/ddr3.v, patched vendor
    copy) and tb_ddr3_top.sv, with -Dden4096Mb -Dx16 -Dsg187E;
  * for each requested cocotb backend (default: icarus AND verilator) calls
    get_runner(backend) and runner.build(...) for real, writing the simulator's
    own log to hw/soc/sim/reports/p2_s0/s0_<backend>_build.log;
  * classifies failures from the real log ([ENCRYPTED_IP] when the compiler
    rejects the IEEE-1735 `pragma protect` / .vp content);
  * if a build ever succeeds (authorised licensed simulator or decrypted
    sources), runs the S0 smoke testcases in test_ddr3_axi.py
    (test_a12_reset_init_status, test_a01_single_beat_write_read) and reports
    GO only if the simulator+cocotb actually ran tests with 0 failures/errors;
  * always ends with one machine-readable last stdout line:
        S0_RESULT GO backend=<b> ...                       (exit 0)
        S0_RESULT NO-GO reason=<REASON> backends=... ...   (exit 2)
    Nothing is reported as PASS when the IP did not compile/run.

Usage (WSL, from hw/soc/sim/cocotb):
    python3 p2_ddr3/run.py                     # icarus + verilator, build probe
    python3 p2_ddr3/run.py --backend icarus
    python3 p2_ddr3/run.py --full              # after GO: also A2..A15 (placeholders fail/skip)
    python3 p2_ddr3/run.py --ip-dir /path/to/decrypted/ddr3_std
    python3 p2_ddr3/run.py --gtp-dir /mnt/d/pango/.../verilog/simulation

Build directories live under ~/sgm_sim/p2_ddr3/ (WSL ext4, never /mnt/e).
Logs/results live in hw/soc/sim/reports/p2_s0/ (s0_inventory.log,
s0_<backend>_build.log, s0_<backend>_sim.log, s0_<backend>_runner.log,
s0_<backend>_results.xml, s0_backend_results.json, S0_RESULT.txt).

Historical note (2026-12-22): the first real run of this script gave
S0_RESULT NO-GO reason=ENCRYPTED_IP for both icarus and verilator; see
S0_FEASIBILITY.md and S0_RESULT.txt next to the logs.
"""
from __future__ import annotations

import argparse
import contextlib
import io
import json
import os
import re
import sys
import time
import traceback
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
COCOTB_DIR = HERE.parent
SIM_DIR = COCOTB_DIR.parent
PROJECT_ROOT = COCOTB_DIR.parents[3]
DEFAULT_IP_ROOT = PROJECT_ROOT / "ipcore" / "ddr3_std"
DDR3_MODEL_DIR = SIM_DIR / "ddr3_model"
REPORTS_DIR = SIM_DIR / "reports" / "p2_s0"

for p in (str(COCOTB_DIR / "lib"), str(HERE)):
    if p not in sys.path:
        sys.path.insert(0, p)

from cocotb_tools.runner import get_runner, Verilog  # noqa: E402

TOP = "tb_ddr3_top"
TEST_MODULE = "test_ddr3_axi"
S0_TESTCASES = ["test_a12_reset_init_status", "test_a01_single_beat_write_read"]
DEFINES = {"den4096Mb": 1, "x16": 1, "sg187E": 1}
DEFAULT_GTP_DIR = Path("/mnt/d/pango/PDS_2025.2-ads/arch/vendor/pango/verilog/simulation")
# GTP primitive simulation sources listed in the vendor
# ipcore/ddr3_std/sim/modelsim/sim_file_list.f lines 121-143.
GTP_FILES = [
    "GTP_DRM36K_E1.v", "GTP_GRS.v", "GTP_PPLL.v", "GTP_GPLL.v", "GTP_DLL_E2.v",
    "GTP_OSERDES_E2.v", "GTP_IODELAY_E2.v", "GTP_ISERDES_E2.v", "GTP_IOCLKDIV_E3.v",
    "GTP_CLKPD.v", "GTP_LUT6.v", "GTP_LUT5.v", "INT_LUTMUX4_UDP.v", "GTP_MUX2LUT6.v",
    "GTP_INBUFDS.v", "INT_LUTMUX2_UDP.v", "GTP_IOBUF.v", "GTP_IOBUFCO.v",
    "GTP_OUTBUFT.v", "GTP_OUTBUFTCO.v", "GTP_CLKBUFR.v", "GTP_CLKBUFG.v",
    "GTP_CLKBUFM.v",
]


class Tee(io.TextIOBase):
    """Mirror Python stdout/stderr into a log file while still printing it."""

    def __init__(self, stream, path: Path):
        self.stream = stream
        self.fh = open(path, "w", encoding="utf-8", errors="replace")

    def write(self, s):
        self.stream.write(s)
        self.fh.write(s)
        return len(s)

    def flush(self):
        self.stream.flush()
        self.fh.flush()

    def close(self):
        self.flush()
        self.fh.close()


def _utc() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def write_inventory(ip_root: Path, log_path: Path) -> dict:
    """List every IP RTL source and flag IEEE-1735-encrypted ones (real file scan)."""
    rtl = ip_root / "rtl"
    entries = []
    for name in ("ddr3_std.v", "ddr3_std_ddrphy_top.v"):
        p = ip_root / name
        if p.exists():
            entries.append(p)
    if rtl.is_dir():
        entries.extend(sorted(p for p in rtl.rglob("*") if p.is_file() and p.suffix in (".v", ".vp", ".vh", ".sv")))
    lines = [f"=== P2 DDR3 IP source inventory ({_utc()}) ===", f"ip_root={ip_root}"]
    n_vp = n_enc = n_plain_v = n_other = 0
    for p in entries:
        rel = p.relative_to(ip_root).as_posix()
        try:
            txt = p.read_text(encoding="utf-8", errors="replace")
        except OSError as exc:
            lines.append(f"UNREADABLE {rel}: {exc}")
            continue
        has_pragma = "pragma protect" in txt
        if p.suffix == ".vp":
            n_vp += 1
            if has_pragma:
                n_enc += 1
                lines.append(f"ENCRYPTED(vp,pragma protect,{len(txt)}B) {rel}")
            else:
                lines.append(f"VP_NO_PRAGMA({len(txt)}B) {rel}")
        elif p.suffix == ".v":
            n_plain_v += 1
            lines.append(f"PLAINTEXT({len(txt)}B) {rel}")
        else:
            n_other += 1
            lines.append(f"OTHER({len(txt)}B) {rel}")
    summary = {"vp_files": n_vp, "vp_with_pragma_protect": n_enc,
               "plaintext_v_files": n_plain_v, "other_files": n_other}
    lines.append("SUMMARY " + json.dumps(summary, sort_keys=True))
    log_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"S0_INVENTORY vp={n_vp} encrypted_vp={n_enc} plaintext_v={n_plain_v} other={n_other} log={log_path}",
          flush=True)
    return summary


def collect_sources(ip_root: Path, gtp_dir: Path | None) -> tuple[list[Path], list[Path], list[Path]]:
    """Return (sources, includes, missing_gtp). Real files only."""
    src: list[Path] = []
    for name in ("ddr3_std.v", "ddr3_std_ddrphy_top.v"):
        p = ip_root / name
        if p.exists():
            src.append(p)
    rtl = ip_root / "rtl"
    if rtl.is_dir():
        src.extend(sorted(p for p in rtl.rglob("*") if p.is_file() and p.suffix in (".v", ".vp")))
    src.append(DDR3_MODEL_DIR / "ddr3.v")
    src.append(HERE / "tb_ddr3_top.sv")
    missing_gtp: list[Path] = []
    if gtp_dir is not None and gtp_dir.is_dir():
        for name in GTP_FILES:
            p = gtp_dir / name
            if p.exists():
                src.append(p)
            else:
                missing_gtp.append(p)
    else:
        missing_gtp = [gtp_dir / n for n in GTP_FILES] if gtp_dir is not None else []
    includes = [ip_root, ip_root / "rtl" / "ddrphy"]
    # cocotb 2.1's runner cannot infer a file type from the ".vp" extension
    # (ValueError before the compiler is invoked).  Tag every Verilog source
    # explicitly with the runner's Verilog wrapper so the real compiler is
    # actually invoked on the encrypted .vp files.
    src = [Verilog(p) for p in src]
    return src, includes, missing_gtp


def classify_log(text: str) -> str:
    """Classify a failed build log from actual compiler diagnostics."""
    if not text:
        return "NO_COMPILER_OUTPUT"
    if re.search(r"BADSTDPRAGMA|pragma\s+protect|protected\s+region|decrypt", text, re.I):
        return "ENCRYPTED_IP"
    if re.search(r"\.vp:\d+:\s*(syntax error|error)", text, re.I):
        return "ENCRYPTED_IP"
    if re.search(r"Unknown module type|Cannot find file containing module", text, re.I):
        return "MISSING_MODULE"
    return "COMPILE_ERROR"


def parse_results_xml(xml_path: Path) -> dict:
    out = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0}
    if not xml_path.exists():
        return out
    try:
        root = ET.parse(xml_path).getroot()
    except ET.ParseError:
        return out
    for tc in root.iter("testcase"):
        out["tests"] += 1
        if tc.find("failure") is not None:
            out["failures"] += 1
        if tc.find("error") is not None:
            out["errors"] += 1
        if tc.find("skipped") is not None:
            out["skipped"] += 1
    return out


def run_backend(backend: str, ip_root: Path, gtp_dir: Path | None, seed: str,
                full: bool, init_timeout_ns: str) -> dict:
    """Really attempt build (+ test if build succeeded) for one cocotb backend."""
    build_log = REPORTS_DIR / f"s0_{backend}_build.log"
    sim_log = REPORTS_DIR / f"s0_{backend}_sim.log"
    runner_log = REPORTS_DIR / f"s0_{backend}_runner.log"
    results_xml = REPORTS_DIR / f"s0_{backend}_results.xml"
    for p in (build_log, sim_log, results_xml, runner_log):
        if p.exists():
            p.unlink()
    build_dir = Path(os.environ.get("P2_DDR3_WORK", str(Path.home() / "sgm_sim" / "p2_ddr3"))) / f"{backend}_build"
    build_dir.mkdir(parents=True, exist_ok=True)

    res = {"backend": backend, "build_ok": False, "build_seconds": 0.0, "reason": "",
           "build_log": str(build_log), "sim_log": str(sim_log), "runner_log": str(runner_log),
           "results_xml": str(results_xml), "tests": {}, "build_dir": str(build_dir)}
    sources, includes, missing_gtp = collect_sources(ip_root, gtp_dir)
    build_args = ["-g2012"] if backend == "icarus" else (["--timing"] if backend == "verilator" else [])

    tee = Tee(sys.stdout, runner_log)
    with contextlib.redirect_stdout(tee), contextlib.redirect_stderr(tee):
        print(f"=== S0 backend={backend} start={_utc()} host_python={sys.version.split()[0]} ===", flush=True)
        print(f"ip_root={ip_root}", flush=True)
        print(f"sources={len(sources)} includes={[str(i) for i in includes]}", flush=True)
        print(f"defines={DEFINES} build_args={build_args} build_dir={build_dir}", flush=True)
        if missing_gtp:
            print(f"WARNING missing {len(missing_gtp)} GTP simulation files, e.g. {missing_gtp[:3]}", flush=True)
        try:
            runner = get_runner(backend)
        except Exception as exc:  # noqa: BLE001
            print(f"get_runner({backend!r}) failed: {type(exc).__name__}: {exc}", flush=True)
            traceback.print_exc()
            res["reason"] = "TOOL_UNAVAILABLE"
            res["error"] = f"{type(exc).__name__}: {exc}"
            tee.close()
            return res

        t0 = time.time()
        try:
            runner.build(
                sources=sources,
                includes=includes,
                defines=DEFINES,
                build_args=build_args,
                hdl_toplevel=TOP,
                build_dir=build_dir,
                always=True,
                timescale=("1ns", "1ps"),
                log_file=build_log,
            )
            res["build_ok"] = True
        except BaseException as exc:  # CalledProcessError / SystemExit / OSError ...
            res["build_seconds"] = time.time() - t0
            print(f"BUILD FAILED backend={backend} after {res['build_seconds']:.2f} s: "
                  f"{type(exc).__name__}: {exc}", flush=True)
            traceback.print_exc()
            text = build_log.read_text(encoding="utf-8", errors="replace") if build_log.exists() else ""
            res["reason"] = classify_log(text)
            res["error"] = f"{type(exc).__name__}: {str(exc)[:300]}"
            print(f"=== S0 backend={backend} end={_utc()} build=FAIL reason={res['reason']} ===", flush=True)
            tee.close()
            return res
        res["build_seconds"] = time.time() - t0
        print(f"BUILD OK backend={backend} in {res['build_seconds']:.2f} s -> running S0 smoke tests", flush=True)

        # Build succeeded: only now may the tests run (real IP + authorised sim).
        testcases = None if full else S0_TESTCASES
        t1 = time.time()
        test_exc = ""
        try:
            runner.test(
                test_module=TEST_MODULE,
                hdl_toplevel=TOP,
                testcase=testcases,
                build_dir=build_dir,
                test_dir=str(HERE),
                seed=seed,
                timescale=("1ns", "1ps"),
                results_xml=str(results_xml),
                log_file=str(sim_log),
                extra_env={"P2_DDR3_S0_GO": "1", "P2_DDR3_INIT_TIMEOUT_NS": str(init_timeout_ns)},
            )
        except BaseException as exc:  # noqa: BLE001
            test_exc = f"{type(exc).__name__}: {exc}"
            print(f"SIM TEST FAILED backend={backend}: {test_exc}", flush=True)
            traceback.print_exc()
        res["test_seconds"] = time.time() - t1
        counts = parse_results_xml(results_xml)
        res["tests"] = counts
        ok = (not test_exc and counts["tests"] > 0 and counts["failures"] == 0
              and counts["errors"] == 0 and counts["skipped"] == 0)
        res["reason"] = "" if ok else ("SIM_TEST_FAILED" if counts["tests"] > 0 else "NO_TEST_RESULTS")
        print(f"=== S0 backend={backend} end={_utc()} build=OK sim_ok={ok} counts={counts} ===", flush=True)
        if not ok and test_exc:
            print(test_exc, flush=True)
    tee.close()
    return res


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="P2 DDR3 IP S0 feasibility probe (real builds only)")
    ap.add_argument("--backend", default="both",
                    help="both (icarus+verilator) | icarus | verilator | another registered cocotb backend")
    ap.add_argument("--ip-dir", default=str(DEFAULT_IP_ROOT), help="ddr3_std IP directory (default repo ipcore/ddr3_std)")
    ap.add_argument("--gtp-dir", default=str(DEFAULT_GTP_DIR), help="Pango GTP primitive simulation dir ('' to disable)")
    ap.add_argument("--seed", default="20261222")
    ap.add_argument("--full", action="store_true", help="after a GO build run all A1-A15 tests (placeholders fail/skip)")
    ap.add_argument("--init-timeout-ns", default="10000000", help="A12/A1 init timeout in sim ns (default 10 ms)")
    args = ap.parse_args(argv)

    wall0 = time.time()
    REPORTS_DIR.mkdir(parents=True, exist_ok=True)
    ip_root = Path(args.ip_dir)
    gtp_dir = Path(args.gtp_dir) if args.gtp_dir else None
    backends = ["icarus", "verilator"] if args.backend == "both" else [args.backend]
    print(f"=== P2 DDR3 S0 probe start={_utc()} backends={backends} ===", flush=True)
    inv = write_inventory(ip_root, REPORTS_DIR / "s0_inventory.log")
    if not ip_root.is_dir():
        print(f"ERROR ip_root missing: {ip_root}", flush=True)

    results = {}
    for b in backends:
        results[b] = run_backend(b, ip_root, gtp_dir, args.seed, args.full, args.init_timeout_ns)
        r = results[b]
        print(f"S0_BACKEND {b} status={'GO' if (r['build_ok'] and not r['reason']) else 'NO-GO'} "
              f"build={'OK' if r['build_ok'] else 'FAIL'} reason={r['reason'] or 'NONE'} "
              f"build_s={r['build_seconds']:.2f} log={r['build_log']}", flush=True)

    go = [b for b, r in results.items() if r["build_ok"] and not r["reason"]]
    reasons = sorted({r["reason"] or "UNKNOWN" for r in results.values()})
    wall = time.time() - wall0
    (REPORTS_DIR / "s0_backend_results.json").write_text(
        json.dumps({"timestamp_utc": _utc(), "inventory": inv, "results": results}, indent=2) + "\n",
        encoding="utf-8")
    if go:
        backend = go[0]
        r = results[backend]
        summary = (f"S0_RESULT GO backend={backend} tests={r['tests']} build_s={r['build_seconds']:.2f} "
                   f"wall_s={wall:.2f} log_dir={REPORTS_DIR}")
        code = 0
    else:
        if all(r["reason"] == "ENCRYPTED_IP" for r in results.values()):
            reason = "ENCRYPTED_IP"
        else:
            reason = "+".join(reasons)
        detail = ",".join(f"{b}:{r['reason']}" for b, r in results.items())
        summary = (f"S0_RESULT NO-GO reason={reason} backends={detail} tests_run=0 "
                   f"encrypted_vp={inv['vp_with_pragma_protect']}/{inv['vp_files']} "
                   f"wall_s={wall:.2f} log_dir={REPORTS_DIR}")
        code = 2
    print(summary, flush=True)
    # Latest S0 probe result (overwritten on each run; per-run details remain in
    # s0_backend_results.json and the logs).
    lines = [f"# P2 DDR3 IP S0 feasibility result -- generated by cocotb/p2_ddr3/run.py at {_utc()}",
             f"# host tools: Icarus 12.0 / Verilator 5.020 / cocotb 2.1.0 (WSL Ubuntu 24.04)",
             summary]
    for b, r in results.items():
        lines.append(f"  backend={b} build={'OK' if r['build_ok'] else 'FAIL'} reason={r['reason']} "
                     f"build_s={r['build_seconds']:.2f} tests={r['tests']} "
                     f"logs={Path(r['build_log']).name},{Path(r['runner_log']).name},{Path(r['sim_log']).name}")
    if code != 0:
        lines.append("  NOTE: no test was run; this is NOT a PASS. See S0_FEASIBILITY.md.")
    (REPORTS_DIR / "S0_RESULT.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return code


if __name__ == "__main__":
    sys.exit(main())
