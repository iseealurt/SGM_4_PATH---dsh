"""Offline self-test for pdsflow's pure-Python report/audit modules.

Run from anywhere:
    C:\\Users\\iseealurt\\AppData\\Local\\Programs\\Python\\Python39\\python.exe ^
        Pango_version_project\\sgm_4_path_dsh\\hw\\soc\\tools\\pdsflow\\selftest_offline.py

No network, no PDS invocation, no third-party packages.  It uses the real
archived PDS 2025.2 timing reports / bitstreams in
``hw/soc/build/soc_top`` (read-only) and creates tiny synthetic bitstreams in
a temporary directory for length/status-precedence checks.  Missing real
samples are reported as SKIP; any FAIL makes the process exit non-zero.
"""

from __future__ import annotations

import datetime
import hashlib
import json
import os
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from pdsflow import audit, report  # noqa: E402

# HERE = <sgm>/hw/soc/tools/pdsflow -> parents[1] = <sgm>/hw/soc
BUILD_DIR = HERE.parents[1] / "build" / "soc_top"

VALID_STATUSES = ("fresh", "header_only", "content_changed", "stale_source", "failed")

PASS_COUNT = 0
FAIL_COUNT = 0
SKIP_COUNT = 0
FAILURES = []


def chk(name: str, cond: bool, detail: str = "") -> bool:
    global PASS_COUNT, FAIL_COUNT
    ok = bool(cond)
    suffix = (" - " + detail) if detail else ""
    if ok:
        PASS_COUNT += 1
        print("PASS %s%s" % (name, suffix))
    else:
        FAIL_COUNT += 1
        FAILURES.append(name + suffix)
        print("FAIL %s%s" % (name, suffix))
    return ok


def skip(name: str, why: str) -> None:
    global SKIP_COUNT
    SKIP_COUNT += 1
    print("SKIP %s - %s" % (name, why))


def approx(a, b, tol: float = 1e-9) -> bool:
    if a is None or b is None:
        return False
    return abs(float(a) - float(b)) <= tol


def perf_row(parsed, clock):
    for row in parsed["performance"]:
        if row["clock"] == clock:
            return row
    return None


def section_row(parsed, section, from_clock, to_clock):
    for row in parsed["summaries"][section]["rows"]:
        if row["from_clock"] == from_clock and row["to_clock"] == to_clock:
            return row
    return None


def json_ok(value) -> bool:
    try:
        json.dumps(value)
        return True
    except (TypeError, ValueError):
        return False


# ---------------------------------------------------------------------------
# 1. Timing reports
# ---------------------------------------------------------------------------

TIMING_NAMES = [
    "report_timing_v0p13.rtr",
    "report_timing_v0p14_link.rtr",
    "report_timing_v0p15_clk.rtr",
    "report_timing_v0p15_clk2.rtr",
    "report_timing_v0p15_clk3.rtr",
    "report_timing_v0p15_clk4.rtr",
]
parsed_reports = {}
for name in TIMING_NAMES:
    path = BUILD_DIR / name
    if not path.is_file():
        skip("parse %s" % name, "sample missing: %s" % path)
        continue
    parsed_reports[name] = report.parse_timing_report(path)

for name in TIMING_NAMES:
    parsed = parsed_reports.get(name)
    if parsed is None:
        continue
    chk(
        "%s: parses cleanly (12 summaries, 8 performance rows, no warnings)" % name,
        len(parsed["summaries"]) == 12
        and list(parsed["summaries"].keys()) == list(report.SUMMARY_KEYS)
        and len(parsed["performance"]) == 8
        and parsed["parse_warnings"] == []
        and json_ok(parsed),
        "performance_rows=%d warnings=%d"
        % (len(parsed["performance"]), len(parsed["parse_warnings"])),
    )

# ---- v0.13 oracle ---------------------------------------------------------
p13 = parsed_reports.get("report_timing_v0p13.rtr")
if p13 is not None:
    chk(
        "v0p13: design_summary contains 'Some Constraints Violated'",
        "Some Constraints Violated" in p13["design_summary"],
        repr(p13["design_summary"]),
    )

    row = section_row(p13, "skew_slow", "soc_pix_clk148m5", "soc_tmds_clk742m5")
    chk(
        "v0p13: skew_slow row is pix->tmds WNS -0.274 TNS -2.192 failing 8/8",
        row is not None
        and approx(row["worst_slack_ns"], -0.274)
        and approx(row["tns_ns"], -2.192)
        and row["failing_endpoints"] == 8
        and row["total_endpoints"] == 8,
        "row=%r" % (row,),
    )
    ss = p13["summaries"]["skew_slow"]
    chk(
        "v0p13: skew_slow all_met=False failing_sum=8 worst=-0.274",
        ss["all_met"] is False
        and ss["failing_endpoints_sum"] == 8
        and approx(ss["worst_slack_ns"], -0.274),
    )

    row = section_row(p13, "skew_fast", "soc_pix_clk148m5", "soc_tmds_clk742m5")
    chk(
        "v0p13: skew_fast row is pix->tmds WNS -0.198 TNS -1.584 failing 8/8",
        row is not None
        and approx(row["worst_slack_ns"], -0.198)
        and approx(row["tns_ns"], -1.584)
        and row["failing_endpoints"] == 8
        and row["total_endpoints"] == 8,
        "row=%r" % (row,),
    )
    sf = p13["summaries"]["skew_fast"]
    chk(
        "v0p13: skew_fast all_met=False failing_sum=8 worst=-0.198",
        sf["all_met"] is False
        and sf["failing_endpoints_sum"] == 8
        and approx(sf["worst_slack_ns"], -0.198),
    )

    other_sections_met = all(
        p13["summaries"][key]["all_met"] is True
        and p13["summaries"][key]["failing_endpoints_sum"] == 0
        for key in report.SUMMARY_KEYS
        if key not in ("skew_slow", "skew_fast")
    )
    chk(
        "v0p13: the other 10 sections are met with 0 failing endpoints",
        other_sections_met,
    )

    v = p13["violated_paths"]
    slow_v = [x for x in v if x["corner"] == "slow"]
    fast_v = [x for x in v if x["corner"] == "fast"]
    chk(
        "v0p13: violated_paths = 6 (3 slow -0.274 + 3 fast -0.198, all skew)",
        len(v) == 6
        and len(slow_v) == 3
        and len(fast_v) == 3
        and all(approx(x["slack_ns"], -0.274) for x in slow_v)
        and all(approx(x["slack_ns"], -0.198) for x in fast_v)
        and all(
            x["path_class"] == "skew timing path" and x["path_type"] == "skew"
            for x in v
        ),
        "violated=%d" % len(v),
    )

    first = slow_v[0] if slow_v else None
    chk(
        "v0p13: slow skew violated path detail (exact strings and skew values)",
        first is not None
        and first["startpoint"]
        == "u_disp_out/u_rgb2tmds/clockserializer/OutputBuffer/opit_2/OCLKDIV"
        and first["endpoint"]
        == "u_disp_out/u_rgb2tmds/clockserializer/OutputBuffer/opit_2/SERCLK"
        and first["path_group"] == "soc_tmds_clk742m5"
        and approx(first.get("required_skew_ns"), 0.280)
        and approx(first.get("actual_skew_ns"), 0.554),
        "startpoint=%s" % (first["startpoint"] if first else None),
    )
    chk(
        "v0p13: fast skew violated paths have required/actual skew 0.163/0.361",
        len(fast_v) == 3
        and all(
            approx(x.get("required_skew_ns"), 0.163)
            and approx(x.get("actual_skew_ns"), 0.361)
            for x in fast_v
        ),
    )

    summary = report.summarize_timing(p13)
    chk(
        "v0p13: summarize_timing ok=False with skew_slow/skew_fast failing groups",
        summary["ok"] is False
        and [g["section"] for g in summary["failing_groups"]]
        == ["skew_slow", "skew_fast"],
        "ok=%r failing=%d" % (summary["ok"], len(summary["failing_groups"])),
    )
    chk(
        "v0p13: format_timing_text returns readable text with design summary",
        isinstance(report.format_timing_text(p13), str)
        and "Some Constraints Violated" in report.format_timing_text(p13),
    )

# ---- v0.15-clk4 oracle ----------------------------------------------------
p4 = parsed_reports.get("report_timing_v0p15_clk4.rtr")
if p4 is not None:
    chk(
        "v0p15-clk4: design_summary contains 'All Constraints Met'",
        "All Constraints Met" in p4["design_summary"],
        repr(p4["design_summary"]),
    )
    chk(
        "v0p15-clk4: all 12 summaries have failing_endpoints_sum=0 and all_met=True",
        all(
            p4["summaries"][key]["failing_endpoints_sum"] == 0
            and p4["summaries"][key]["all_met"] is True
            for key in report.SUMMARY_KEYS
        ),
    )
    chk("v0p15-clk4: violated_paths == []", p4["violated_paths"] == [])

    pix = perf_row(p4, "soc_pix_clk148m5")
    tmds = perf_row(p4, "soc_tmds_clk742m5")
    chk(
        "v0p15-clk4: performance has soc_pix_clk148m5 148.5/164.3115 MHz and "
        "soc_tmds_clk742m5 742.5/1012.5694 MHz",
        pix is not None
        and tmds is not None
        and approx(pix["requested_mhz"], 148.5001)
        and approx(pix["estimated_mhz"], 164.3115)
        and approx(tmds["requested_mhz"], 742.5007)
        and approx(tmds["estimated_mhz"], 1012.5694),
    )
    chk(
        "v0p15-clk4: performance periods/slack for pix and tmds match report",
        pix is not None
        and tmds is not None
        and approx(pix["requested_period_ns"], 6.7340)
        and approx(pix["estimated_period_ns"], 6.0860)
        and approx(pix["slack_ns"], 0.648)
        and approx(tmds["requested_period_ns"], 1.3468)
        and approx(tmds["estimated_period_ns"], 0.9876)
        and approx(tmds["slack_ns"], 0.359),
    )
    mpw_rows = (
        p4["summaries"]["mpw_slow"]["rows"] + p4["summaries"]["mpw_fast"]["rows"]
    )
    chk(
        "v0p15-clk4: MPW rows use the clock as both from_clock and to_clock",
        len(mpw_rows) == 24 and all(r["from_clock"] == r["to_clock"] for r in mpw_rows),
        "mpw_rows=%d" % len(mpw_rows),
    )
    summary4 = report.summarize_timing(p4)
    chk(
        "v0p15-clk4: summarize_timing ok=True and failing_groups=[]",
        summary4["ok"] is True and summary4["failing_groups"] == [],
        "ok=%r" % (summary4["ok"],),
    )

# ---- other reports --------------------------------------------------------
OTHER_EXPECT = {
    "report_timing_v0p14_link.rtr": {
        "slow": -0.274,
        "fast": -0.198,
        "violated": 6,
        "setup": None,
    },
    "report_timing_v0p15_clk.rtr": {
        "slow": -0.274,
        "fast": -0.198,
        "violated": 7,
        "setup": -0.005,
    },
    "report_timing_v0p15_clk2.rtr": {
        "slow": -0.274,
        "fast": -0.198,
        "violated": 7,
        "setup": -0.005,
    },
    "report_timing_v0p15_clk3.rtr": {
        "slow": -0.021,
        "fast": -0.048,
        "violated": 6,
        "setup": None,
    },
}
for name, exp in OTHER_EXPECT.items():
    parsed = parsed_reports.get(name)
    if parsed is None:
        continue
    label = name.replace("report_timing_", "").replace(".rtr", "")
    chk(
        "%s: design summary says constraints violated, no parse warnings" % label,
        "Some Constraints Violated" in parsed["design_summary"]
        and parsed["parse_warnings"] == [],
        repr(parsed["design_summary"]),
    )
    row_s = section_row(
        parsed, "skew_slow", "soc_pix_clk148m5", "soc_tmds_clk742m5"
    )
    row_f = section_row(
        parsed, "skew_fast", "soc_pix_clk148m5", "soc_tmds_clk742m5"
    )
    chk(
        "%s: skew slow failing 8 endpoints at %.3f ns, all_met=False"
        % (label, exp["slow"]),
        row_s is not None
        and row_s["failing_endpoints"] == 8
        and row_s["total_endpoints"] == 8
        and approx(row_s["worst_slack_ns"], exp["slow"])
        and parsed["summaries"]["skew_slow"]["all_met"] is False,
        "row=%r" % (row_s,),
    )
    chk(
        "%s: skew fast failing 8 endpoints at %.3f ns, all_met=False"
        % (label, exp["fast"]),
        row_f is not None
        and row_f["failing_endpoints"] == 8
        and row_f["total_endpoints"] == 8
        and approx(row_f["worst_slack_ns"], exp["fast"])
        and parsed["summaries"]["skew_fast"]["all_met"] is False,
        "row=%r" % (row_f,),
    )
    violated = parsed["violated_paths"]
    n_ok = len(violated) == exp["violated"]
    detail = "violated=%d" % len(violated)
    if exp["setup"] is not None:
        setup_slow = parsed["summaries"]["setup_slow"]
        setup_rows = [
            r for r in setup_slow["rows"] if approx(r["worst_slack_ns"], exp["setup"])
        ]
        setup_paths = [
            v
            for v in violated
            if v["path_class"] == "sequential timing path"
            and approx(v["slack_ns"], exp["setup"])
            and v["corner"] == "slow"
            and v["path_type"] == "max"
        ]
        n_ok = n_ok and bool(setup_rows) and len(setup_paths) == 1
        detail += ", setup_slow=%.3f failing=%s" % (
            exp["setup"],
            setup_rows[0]["failing_endpoints"] if setup_rows else None,
        )
    chk("%s: violated_paths count/classes match report" % label, n_ok, detail)


# ---------------------------------------------------------------------------
# 2. PnR resource utilization (pds2025_pnr_v0p15_clk4.log, UTF-16LE)
# ---------------------------------------------------------------------------

pnr_log = BUILD_DIR / "pds2025_pnr_v0p15_clk4.log"
if not pnr_log.is_file():
    skip("resources: parse pds2025_pnr_v0p15_clk4.log", "sample missing")
else:
    res = report.parse_pnr_resources(pnr_log)
    rows = res["rows"]
    chk(
        "resources: last utilization table found (4 tables in log, no warnings)",
        res["table_found"] is True
        and res["tables_in_log"] == 4
        and res["parse_warnings"] == []
        and json_ok(res),
        "tables=%d warnings=%d" % (res["tables_in_log"], len(res["parse_warnings"])),
    )
    r = rows.get("CLMA")
    chk(
        "resources: CLMA 11284/30075/38",
        r is not None
        and r["used"] == 11284
        and r["total"] == 30075
        and approx(r["pct"], 38.0),
        "row=%r" % (r,),
    )
    r = rows.get("GPLL")
    chk(
        "resources: GPLL 4/10/40",
        r is not None and r["used"] == 4 and r["total"] == 10 and approx(r["pct"], 40.0),
        "row=%r" % (r,),
    )
    r = rows.get("PPLL")
    chk(
        "resources: PPLL 2/10/20",
        r is not None and r["used"] == 2 and r["total"] == 10 and approx(r["pct"], 20.0),
        "row=%r" % (r,),
    )
    r = rows.get("HSSTLP_PLL")
    chk(
        "resources: HSSTLP_PLL 0/4/0 (from '| + HSSTLP_PLL |' row)",
        r is not None and r["used"] == 0 and r["total"] == 4 and approx(r["pct"], 0.0),
        "row=%r" % (r,),
    )
    pll = res["pll"]
    chk(
        "resources: pll dict has GPLL free=6, PPLL free=8, HSSTLP_PLL free=4",
        pll["gpll_used"] == 4
        and pll["gpll_total"] == 10
        and pll["gpll_free"] == 6
        and pll["ppll_used"] == 2
        and pll["ppll_total"] == 10
        and pll["ppll_free"] == 8
        and pll["hsstlp_pll_used"] == 0
        and pll["hsstlp_pll_total"] == 4
        and pll["hsstlp_pll_free"] == 4,
        "pll=%r" % (pll,),
    )
    checks = {
        "DRM(grid)": (113, 415, 28.0),
        "DRM18K": (39, 830, 5.0),
        "DRM36K": (92, 415, 23.0),
        "APM(grid)": (4, 370, 2.0),
        "APM": (8, 740, 2.0),
        "IOBD": (59, 192, 31.0),
        "IOBS": (58, 208, 28.0),
        "HSSTLP": (0, 2, 0.0),
        "CLMS": (3661, 9875, 38.0),
        "FF": (35918, 240600, 15.0),
        "LUT": (37234, 120300, 31.0),
        "CLMS/FF": (11589, 79000, 15.0),
        "CLMS/LUT": (12288, 39500, 32.0),
    }
    bad = []
    for key, (used, total, pct) in checks.items():
        rr = rows.get(key)
        if (
            rr is None
            or rr["used"] != used
            or rr["total"] != total
            or not approx(rr["pct"], pct)
        ):
            bad.append("%s=%r" % (key, rr))
    chk(
        "resources: DRM/APM/IO/HSSTLP/FF/LUT and duplicate-name rows match report",
        not bad,
        "mismatches=%s" % bad if bad else "13 rows checked",
    )


# ---------------------------------------------------------------------------
# 3. Bitstream info / comparison
# ---------------------------------------------------------------------------

sbit_v13 = BUILD_DIR / "soc_top_v0p13.sbit"
sbit_clk4 = BUILD_DIR / "soc_top_v0p15_clk4.sbit"
sbit_gui = (
    BUILD_DIR
    / "gui_rebuild_20261223"
    / "soc_top_rebuilt_20261223_151447.sbit"
)

chk(
    "audit: HEADER_BYTES constant is 1024",
    audit.HEADER_BYTES == 1024,
    "HEADER_BYTES=%d" % audit.HEADER_BYTES,
)

if sbit_v13.is_file():
    info13 = audit.sbit_info(sbit_v13)
    with open(sbit_v13, "rb") as fh:
        expected_sha = hashlib.sha256(fh.read()).hexdigest()
    expected_iso = datetime.datetime.fromtimestamp(
        os.stat(sbit_v13).st_mtime
    ).strftime("%Y-%m-%dT%H:%M:%S")
    chk(
        "sbit_info(v0p13): size=9188552, sha256/mtime/mtime_iso/path consistent",
        info13["size"] == 9188552
        and info13["sha256"] == expected_sha
        and len(info13["sha256"]) == 64
        and isinstance(info13["mtime"], float)
        and info13["mtime_iso"] == expected_iso
        and info13["path"] == os.path.abspath(str(sbit_v13)),
        "sha256=%s mtime_iso=%s" % (info13["sha256"], info13["mtime_iso"]),
    )
    same = audit.compare_bitstreams(sbit_v13, sbit_v13)
    chk(
        "compare identical self: identical=True, diff_bytes=0, header_only=False",
        same["identical"] is True
        and same["same_length"] is True
        and same["diff_bytes"] == 0
        and same["diff_ranges"] == []
        and same["all_diffs_in_header"] is True
        and same["payload_equal"] is True
        and same["header_only"] is False
        and same["classification"] == "identical"
        and bool(same["note"]),
        "classification=%s" % same["classification"],
    )
else:
    skip("sbit_info(v0p13)", "sample missing")

if sbit_v13.is_file() and sbit_gui.is_file():
    gui = audit.compare_bitstreams(sbit_v13, sbit_gui)
    chk(
        "compare v0p13 vs GUI-rebuild(15:14:45): header_only=True, payload_equal=True, 5 bytes",
        gui["identical"] is False
        and gui["same_length"] is True
        and gui["header_only"] is True
        and gui["all_diffs_in_header"] is True
        and gui["payload_equal"] is True
        and gui["payload_changed"] is False
        and gui["classification"] == "header_only"
        and gui["diff_bytes"] == 5
        and gui["first_diff_offset"] == 84
        and gui["last_diff_offset"] == 99
        and gui["first_payload_diff_offset"] is None,
        "diff_bytes=%d first=%s last=%s"
        % (gui["diff_bytes"], gui["first_diff_offset"], gui["last_diff_offset"]),
    )
    chk(
        "compare v0p13 vs GUI-rebuild: merged diff ranges are [[84,1],[93,1],[96,1],[98,2]]",
        gui["diff_ranges"] == [[84, 1], [93, 1], [96, 1], [98, 2]]
        and gui["diff_range_count"] == 4
        and gui["diff_ranges_truncated"] is False,
        "ranges=%r" % (gui["diff_ranges"],),
    )
else:
    skip(
        "compare header-only pair",
        "one of v0p13/GUI-rebuild sbit missing",
    )

if sbit_v13.is_file() and sbit_clk4.is_file():
    changed = audit.compare_bitstreams(sbit_v13, sbit_clk4)
    chk(
        "compare v0p13 vs v0.15-clk4: content_changed, payload differs, not header_only",
        changed["identical"] is False
        and changed["same_length"] is True
        and changed["header_only"] is False
        and changed["all_diffs_in_header"] is False
        and changed["payload_equal"] is False
        and changed["payload_changed"] is True
        and changed["classification"] == "content_changed"
        and changed["first_payload_diff_offset"] is not None
        and changed["first_payload_diff_offset"] >= audit.HEADER_BYTES
        and changed["first_payload_diff_offset"] == 3718,
        "diff_bytes=%d first_payload_diff_offset=%s range_count=%s"
        % (
            changed["diff_bytes"],
            changed["first_payload_diff_offset"],
            changed["diff_range_count"],
        ),
    )
    chk(
        "compare v0p13 vs v0.15-clk4: exact diff_bytes=2219979, merged_ranges=601234",
        changed["diff_bytes"] == 2219979
        and changed["diff_range_count"] == 601234
        and len(changed["diff_ranges"]) == 601234
        and sum(length for _, length in changed["diff_ranges"])
        == changed["diff_bytes"],
    )
    capped = audit.compare_bitstreams(sbit_v13, sbit_clk4, max_ranges=8)
    chk(
        "compare max_ranges=8 caps list but keeps exact diff_range_count and truncation flag",
        len(capped["diff_ranges"]) == 8
        and capped["diff_range_count"] == 601234
        and capped["diff_ranges_truncated"] is True
        and capped["diff_bytes"] == 2219979
        and capped["diff_ranges"][0] == [84, 1],
        "listed=%d count=%d truncated=%s"
        % (
            len(capped["diff_ranges"]),
            capped["diff_range_count"],
            capped["diff_ranges_truncated"],
        ),
    )
else:
    skip("compare content-changed pair", "one of v0p13/v0.15-clk4 sbit missing")

# synthetic different-length comparison (tiny files in %TEMP%, not in repo)
with tempfile.TemporaryDirectory(prefix="pdsflow_selftest_") as tmpdir:
    tmp = Path(tmpdir)
    a = tmp / "a.bin"
    b = tmp / "b.bin"
    a.write_bytes(bytes(range(256)) * 8)  # 2048 bytes
    b.write_bytes(bytes(range(256)) * 8 + b"XYZ")
    diff_len = audit.compare_bitstreams(a, b)
    chk(
        "compare different lengths: same_length=False, header_only=False, diff_bytes=3 [2048,3]",
        diff_len["same_length"] is False
        and diff_len["identical"] is False
        and diff_len["header_only"] is False
        and diff_len["payload_equal"] is False
        and diff_len["all_diffs_in_header"] is False
        and diff_len["diff_bytes"] == 3
        and diff_len["diff_ranges"] == [[2048, 3]]
        and diff_len["classification"] == "content_changed",
        "diff_bytes=%d ranges=%r" % (diff_len["diff_bytes"], diff_len["diff_ranges"]),
    )

    # ---- synthetic audit_project status-precedence checks ---------------
    magic = b"\x00\x09\x0f\xf0\x0f\xf0\x0f\xf0\x0f\xf0\x00PANGO MICROSYSTEMS, INC."

    def make_sbit(directory: Path, name: str, date_byte: int, payload_byte: int) -> Path:
        data = bytearray(2048)
        data[0 : len(magic)] = magic
        data[84] = date_byte
        data[1200] = payload_byte
        p = directory / name
        p.write_bytes(bytes(data))
        return p

    proj = tmp / "proj"
    (proj / "rtl").mkdir(parents=True)
    rtl_file = proj / "rtl" / "top.v"
    rtl_file.write_text("module top; endmodule\n", encoding="utf-8")
    sbit = make_sbit(proj, "cur.sbit", ord("3"), 0xAA)
    ref_header = make_sbit(proj, "ref_header.sbit", ord("2"), 0xAA)
    ref_payload = make_sbit(proj, "ref_payload.sbit", ord("1"), 0x55)
    now = time.time()
    os.utime(rtl_file, (now - 100, now - 100))
    os.utime(sbit, (now - 50, now - 50))
    os.utime(ref_header, (now - 60, now - 60))
    os.utime(ref_payload, (now - 60, now - 60))
    kwargs = dict(rtl_dirs=[proj / "rtl"])

    r_fresh = audit.audit_project(proj, sbit_path=sbit, **kwargs)
    chk(
        "audit synthetic: valid sbit + no reference + no newer source -> fresh",
        r_fresh["status"] == "fresh" and r_fresh["sbit"] is not None
        and r_fresh["comparison"] is None
        and r_fresh["run_ok"] is None,
        "status=%s" % r_fresh["status"],
    )

    r_head = audit.audit_project(
        proj, sbit_path=sbit, reference_sbit=ref_header, **kwargs
    )
    chk(
        "audit synthetic: header-only reference diff -> header_only (not stale)",
        r_head["status"] == "header_only"
        and r_head["comparison"]["header_only"] is True
        and r_head["comparison"]["payload_equal"] is True
        and r_head["payload_changed"] is False
        and r_head["header_only"] is True,
        "status=%s diff_bytes=%d"
        % (r_head["status"], r_head["comparison"]["diff_bytes"]),
    )

    r_pay = audit.audit_project(
        proj, sbit_path=sbit, reference_sbit=ref_payload, **kwargs
    )
    chk(
        "audit synthetic: payload reference diff -> content_changed",
        r_pay["status"] == "content_changed"
        and r_pay["comparison"]["header_only"] is False
        and r_pay["comparison"]["payload_equal"] is False
        and r_pay["payload_changed"] is True,
        "status=%s" % r_pay["status"],
    )

    os.utime(rtl_file, (now - 10, now - 10))  # source newer than sbit (now-50)
    r_stale = audit.audit_project(
        proj, sbit_path=sbit, reference_sbit=ref_header, **kwargs
    )
    chk(
        "audit synthetic: newer RTL mtime overrides header_only -> stale_source",
        r_stale["status"] == "stale_source"
        and r_stale["source_newer_than_sbit"] is True
        and r_stale["comparison"]["header_only"] is True,
        "status=%s delta=%.1fs"
        % (r_stale["status"], r_stale["source_newer_by_s"]),
    )

    empty_proj = tmp / "empty_proj"
    empty_proj.mkdir()
    r_missing = audit.audit_project(empty_proj)
    chk(
        "audit synthetic: project with no sbit -> failed",
        r_missing["status"] == "failed" and r_missing["sbit"] is None,
        "status=%s" % r_missing["status"],
    )

    os.utime(rtl_file, (now - 100, now - 100))  # back to older than sbit
    log_dir = proj / "prj_tasks" / "pnr_1" / "generate_bitstream"
    log_dir.mkdir(parents=True)
    (log_dir / "run.log").write_text(
        "Generating Programming File done.\nE: Timing-9999: synthetic failure line\n",
        encoding="utf-8",
    )
    r_fail = audit.audit_project(proj, sbit_path=sbit, **kwargs)
    chk(
        "audit synthetic: explicit E: failure marker in stage run.log -> failed",
        r_fail["status"] == "failed"
        and r_fail["run_ok"] is False
        and any(s["ok"] is False for s in r_fail["stage_logs"]),
        "status=%s run_ok=%r" % (r_fail["status"], r_fail["run_ok"]),
    )


# ---------------------------------------------------------------------------
# 4. audit_project on the real project
# ---------------------------------------------------------------------------

if not BUILD_DIR.is_dir():
    skip("audit_project(real build dir)", "build dir missing: %s" % BUILD_DIR)
elif not (sbit_v13.is_file() and sbit_clk4.is_file()):
    skip("audit_project(real build dir)", "v0p13 or v0p15-clk4 sample missing")
else:
    real = audit.audit_project(BUILD_DIR)
    chk(
        "audit_default: real project returns valid status",
        real["status"] in VALID_STATUSES,
        "status=%s reason=%s" % (real["status"], real["status_reason"]),
    )
    chk(
        "audit_default: sbit/newest_source/stage_logs populated and JSON-serializable",
        real["sbit"] is not None
        and real["newest_source"] is not None
        and len(real["stage_logs"]) >= 1
        and real["run_ok"] in (True, False, None)
        and json_ok(real),
        "sbit=%s newest_source=%s stages=%d run_ok=%r"
        % (
            os.path.basename(real["sbit_path"]) if real["sbit_path"] else None,
            os.path.basename(real["newest_source"]["path"])
            if real["newest_source"]
            else None,
            len(real["stage_logs"]),
            real["run_ok"],
        ),
    )
    expected_source_newer = bool(
        real["newest_source"] is not None
        and real["sbit"] is not None
        and real["newest_source"]["mtime"] > real["sbit"]["mtime"] + 1.0
    )
    chk(
        "audit_default: source_newer_than_sbit matches mtime delta with 1.0s tolerance",
        real["source_newer_than_sbit"] is expected_source_newer,
        "source_newer_than_sbit=%s delta=%s"
        % (real["source_newer_than_sbit"], real["source_newer_by_s"]),
    )
    expected_default = (
        "failed"
        if real["run_ok"] is False
        else ("stale_source" if real["source_newer_than_sbit"] else "fresh")
    )
    chk(
        "audit_default: status follows precedence (actual reported above)",
        real["status"] == expected_default,
        "status=%s" % real["status"],
    )

    explicit = audit.audit_project(
        BUILD_DIR, sbit_path=sbit_clk4, reference_sbit=sbit_v13
    )
    cmp = explicit["comparison"]
    chk(
        "audit_explicit: v0.15-clk4 vs v0p13 comparison has old=reference, new=sbit",
        cmp is not None
        and cmp["old"]["path"] == os.path.abspath(str(sbit_v13))
        and cmp["new"]["path"] == os.path.abspath(str(sbit_clk4))
        and cmp["old"]["sha256"]
        == "1b74b9b3ce0be75da41b278a02ae26c9643f71e2b1f3540adb425d3120683602"
        and cmp["identical"] is False
        and cmp["same_length"] is True
        and cmp["header_only"] is False
        and cmp["payload_equal"] is False
        and cmp["payload_changed"] is True
        and cmp["diff_bytes"] == 2219979
        and cmp["diff_range_count"] == 601234
        and len(cmp["diff_ranges"]) == audit.AUDIT_MAX_DIFF_RANGES
        and cmp["diff_ranges_truncated"] is True
        and explicit["payload_changed"] is True
        and explicit["header_only"] is False,
        "diff_bytes=%d diff_ranges_listed=%d/%d"
        % (
            cmp["diff_bytes"],
            len(cmp["diff_ranges"]),
            cmp["diff_range_count"],
        )
        if cmp
        else "comparison=None",
    )
    expected_explicit = (
        "failed"
        if explicit["run_ok"] is False
        else (
            "stale_source"
            if explicit["source_newer_than_sbit"]
            else "content_changed"
        )
    )
    chk(
        "audit_explicit: status follows precedence (content_changed unless source newer)",
        explicit["status"] == expected_explicit,
        "status=%s source_newer_than_sbit=%s"
        % (explicit["status"], explicit["source_newer_than_sbit"]),
    )

    if sbit_gui.is_file():
        gui_audit = audit.audit_project(
            BUILD_DIR, sbit_path=sbit_gui, reference_sbit=sbit_v13
        )
        gcmp = gui_audit["comparison"]
        expected_gui = (
            "failed"
            if gui_audit["run_ok"] is False
            else (
                "stale_source"
                if gui_audit["source_newer_than_sbit"]
                else "header_only"
            )
        )
        chk(
            "audit_gui_vs_v0p13: comparison.header_only=True and status follows precedence",
            gcmp is not None
            and gcmp["header_only"] is True
            and gcmp["payload_equal"] is True
            and gcmp["diff_bytes"] == 5
            and gui_audit["status"] == expected_gui,
            "status=%s (expected %s) source_newer_than_sbit=%s"
            % (
                gui_audit["status"],
                expected_gui,
                gui_audit["source_newer_than_sbit"],
            ),
        )
    else:
        skip("audit_gui_vs_v0p13", "GUI rebuild sbit copy missing")


# ---------------------------------------------------------------------------
# Result
# ---------------------------------------------------------------------------

print(
    "SUMMARY: %d passed, %d failed, %d skipped"
    % (PASS_COUNT, FAIL_COUNT, SKIP_COUNT)
)
if FAIL_COUNT:
    print("FAILED CHECKS:")
    for item in FAILURES:
        print("  - " + item)
    sys.exit(1)
sys.exit(0)
