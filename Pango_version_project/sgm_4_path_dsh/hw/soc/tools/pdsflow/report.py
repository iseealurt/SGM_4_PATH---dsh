"""Pure-stdlib parsers for Pango PDS 2025.2 timing reports (.rtr) and PnR logs.

This module is intentionally dependency-free (Python 3.9, stdlib only) so that it
can be imported both by the ``pdsflow`` MCP server and by offline self-tests.

Observed PDS 2025.2 report formats (hw/soc/build/soc_top/report_timing_*.rtr)
---------------------------------------------------------------------------
* ``Performance Summary:`` table: one row per clock with
  requested/estimated frequency (MHz), requested/estimated period (ns), slack.
* ``Design Summary :`` one line: ``All Constraints Met.`` or
  ``Some Constraints Violated.``.
* Twelve summary tables: Setup/Hold/Recovery/Removal/Skew for Slow and Fast
  corners, plus Minimum Pulse Width (MPW) for Slow and Fast corners.  Each table
  starts with a ``... Summary(<corner> Corner):`` header, followed by a
  ``****`` line, a two-line column header, a ``----`` separator, the data rows,
  and a ``====`` terminator.  The MPW table has one clock column; the others
  have launch/capture (or startpoint/endpoint) clock columns.
* Path detail sections after ``Slow Corner``/``Fast Corner`` headers.  Each path
  block starts with ``Startpoint  :`` ... and ends with
  ``Slack (MET)`` or ``Slack (VIOLATED)``.  Sequential/combinational/async
  blocks carry ``Path Type   : max|min (slow|fast corner)``; skew blocks carry
  ``Corner Type : slow|fast corner`` and ``Path Class : skew timing path``
  plus ``required skew`` / ``actual skew`` values.

Values are taken verbatim from the report; this module never invents a passing
result.  Missing or malformed sections produce ``parse_warnings`` and, for a
missing summary section, ``all_met=None``.

PnR logs
--------
``pds2025_pnr_*.log`` files are UTF-16LE with a BOM (detected automatically).
They contain several ``Device Utilization Summary :`` tables; only the LAST
one (the final post-route/route-optimize utilization) is returned.
"""

from __future__ import annotations

import os
import re
from typing import Any, Dict, List, Optional, Tuple

# Order required by the pdsflow schema.
SUMMARY_KEYS = (
    "setup_slow",
    "setup_fast",
    "hold_slow",
    "hold_fast",
    "recovery_slow",
    "recovery_fast",
    "removal_slow",
    "removal_fast",
    "mpw_slow",
    "mpw_fast",
    "skew_slow",
    "skew_fast",
)

_SECTION_TITLES = {
    "Setup": "setup",
    "Hold": "hold",
    "Recovery": "recovery",
    "Removal": "removal",
    "Skew": "skew",
    "Minimum Pulse Width": "mpw",
}

_SECTION_RE = re.compile(
    r"^\s*(Setup|Hold|Recovery|Removal|Skew|Minimum Pulse Width)"
    r" Summary\((Slow|Fast) Corner\):\s*$"
)
_DASH_RE = re.compile(r"^\s*-{10,}\s*$")
_NUM_RE = r"-?\d+(?:\.\d+)?"
_PERF_RE = re.compile(
    r"^\s*(\S+)\s+(" + _NUM_RE + r")\s+MHz\s+(" + _NUM_RE + r")\s+MHz"
    r"\s+(" + _NUM_RE + r")\s+(" + _NUM_RE + r")\s+(" + _NUM_RE + r")\s*$"
)
_ROW_TWO_CLOCKS_RE = re.compile(
    r"^\s*(\S+)\s+(\S+)\s+(" + _NUM_RE + r")\s+(" + _NUM_RE + r")"
    r"\s+(\d+)\s+(\d+)\s*$"
)
_ROW_MPW_RE = re.compile(
    r"^\s*(\S+)\s+(" + _NUM_RE + r")\s+(" + _NUM_RE + r")"
    r"\s+(\d+)\s+(\d+)\s*$"
)
_PATH_FIELD_RE = {
    "startpoint": re.compile(r"^Startpoint\s*:\s*(.*?)\s*$"),
    "endpoint": re.compile(r"^Endpoint\s*:\s*(.*?)\s*$"),
    "path_group": re.compile(r"^Path Group\s*:\s*(.*?)\s*$"),
    "path_type_raw": re.compile(r"^Path Type\s*:\s*(.*?)\s*$"),
    "corner_type_raw": re.compile(r"^Corner Type\s*:\s*(.*?)\s*$"),
    "path_class": re.compile(r"^Path Class\s*:\s*(.*?)\s*$"),
}
_REQUIRED_SKEW_RE = re.compile(r"^required skew\s+(" + _NUM_RE + r")\s*$")
_ACTUAL_SKEW_RE = re.compile(r"^actual skew\s+(" + _NUM_RE + r")\s*$")
_SLACK_RE = re.compile(r"^Slack\s+\((VIOLATED|MET)\)\s+(" + _NUM_RE + r")\s*$")


# ---------------------------------------------------------------------------
# Text decoding helpers
# ---------------------------------------------------------------------------

def _decode_bytes(raw: bytes) -> str:
    """Decode PDS text files: UTF-8 (with/without BOM) or UTF-16 (with/without BOM).

    ``.rtr`` files are ASCII/UTF-8; ``pds2025_pnr_*.log`` files on this machine
    are UTF-16LE with a BOM.  A NUL-byte heuristic handles BOM-less UTF-16.
    """
    if raw.startswith(b"\xff\xfe") or raw.startswith(b"\xfe\xff"):
        return raw.decode("utf-16", errors="replace")
    if raw.startswith(b"\xef\xbb\xbf"):
        return raw.decode("utf-8-sig", errors="replace")
    sample = raw[:4096]
    if sample and sample.count(b"\x00") > len(sample) // 4:
        # BOM-less UTF-16: ASCII characters have a zero high byte.
        even_zero = sum(1 for i in range(0, len(sample), 2) if sample[i] == 0)
        odd_zero = sum(1 for i in range(1, len(sample), 2) if sample[i] == 0)
        encoding = "utf-16-le" if odd_zero >= even_zero else "utf-16-be"
        return raw.decode(encoding, errors="replace")
    return raw.decode("utf-8", errors="replace")


def _read_text(path: Any) -> str:
    with open(os.fspath(path), "rb") as handle:
        return _decode_bytes(handle.read())


# ---------------------------------------------------------------------------
# Timing report parsing
# ---------------------------------------------------------------------------

def _empty_section() -> Dict[str, Any]:
    return {
        "rows": [],
        "failing_endpoints_sum": 0,
        "worst_slack_ns": None,
        "all_met": None,
    }


def _build_section(rows: List[Dict[str, Any]]) -> Dict[str, Any]:
    failing = sum(int(row["failing_endpoints"]) for row in rows)
    worst = min(float(row["worst_slack_ns"]) for row in rows) if rows else None
    all_met: Optional[bool]
    if not rows:
        all_met = None
    else:
        all_met = failing == 0 and (worst is None or worst >= 0.0)
    return {
        "rows": rows,
        "failing_endpoints_sum": failing,
        "worst_slack_ns": worst,
        "all_met": all_met,
    }


def _parse_performance(lines: List[str], warnings: List[str]) -> List[Dict[str, Any]]:
    rows: List[Dict[str, Any]] = []
    start = None
    for idx, line in enumerate(lines):
        if line.strip() == "Performance Summary:":
            start = idx
            break
    if start is None:
        warnings.append("performance: 'Performance Summary:' section not found")
        return rows

    idx = start + 1
    while idx < len(lines) and not _DASH_RE.match(lines[idx]):
        if lines[idx].strip().startswith("===="):
            break
        idx += 1
    if idx >= len(lines) or not _DASH_RE.match(lines[idx]):
        warnings.append("performance: column separator ('----') not found")
        return rows
    idx += 1

    while idx < len(lines):
        raw = lines[idx]
        stripped = raw.strip()
        if not stripped:
            if rows:
                break
            idx += 1
            continue
        if stripped.startswith("====") or set(stripped) <= {"="}:
            break
        if _SECTION_RE.match(raw) or stripped.startswith("Design Summary"):
            break
        match = _PERF_RE.match(raw)
        if not match:
            warnings.append(
                "performance: unparsed line %d: %r" % (idx + 1, stripped[:160])
            )
            break
        rows.append(
            {
                "clock": match.group(1),
                "requested_mhz": float(match.group(2)),
                "estimated_mhz": float(match.group(3)),
                "requested_period_ns": float(match.group(4)),
                "estimated_period_ns": float(match.group(5)),
                "slack_ns": float(match.group(6)),
            }
        )
        idx += 1
    if not rows:
        warnings.append("performance: no data rows parsed")
    return rows


def _parse_summaries(
    lines: List[str], warnings: List[str]
) -> Dict[str, Dict[str, Any]]:
    parsed: Dict[str, Dict[str, Any]] = {}
    seen: set = set()

    for idx, line in enumerate(lines):
        header = _SECTION_RE.match(line)
        if not header:
            continue
        kind = _SECTION_TITLES[header.group(1)]
        corner = header.group(2).lower()
        key = kind + "_" + corner
        if key in seen:
            warnings.append("summary: duplicate section %r ignored (line %d)" % (key, idx + 1))
            continue
        seen.add(key)

        # Skip the '****' line and the two column-header lines to the dashed
        # separator.  Stop if we hit a terminator or another section first.
        j = idx + 1
        while j < len(lines) and not _DASH_RE.match(lines[j]):
            candidate = lines[j].strip()
            if candidate.startswith("====") or _SECTION_RE.match(lines[j]):
                break
            j += 1
        if j >= len(lines) or not _DASH_RE.match(lines[j]):
            warnings.append("summary %s: column separator ('----') not found" % key)
            continue
        j += 1

        rows: List[Dict[str, Any]] = []
        terminated = False
        while j < len(lines):
            raw = lines[j]
            stripped = raw.strip()
            if not stripped:
                j += 1
                continue
            if stripped.startswith("====") or set(stripped) <= {"="}:
                terminated = True
                break
            if _SECTION_RE.match(raw):
                # Next section started before our '====' terminator.
                break
            if stripped.startswith("****"):
                warnings.append("summary %s: unexpected '****' line at line %d" % (key, j + 1))
                break
            if kind == "mpw":
                match = _ROW_MPW_RE.match(raw)
                if not match:
                    warnings.append(
                        "summary %s: unparsed row at line %d: %r"
                        % (key, j + 1, stripped[:160])
                    )
                    break
                clock = match.group(1)
                rows.append(
                    {
                        "from_clock": clock,
                        "to_clock": clock,
                        "worst_slack_ns": float(match.group(2)),
                        "tns_ns": float(match.group(3)),
                        "failing_endpoints": int(match.group(4)),
                        "total_endpoints": int(match.group(5)),
                    }
                )
            else:
                match = _ROW_TWO_CLOCKS_RE.match(raw)
                if not match:
                    warnings.append(
                        "summary %s: unparsed row at line %d: %r"
                        % (key, j + 1, stripped[:160])
                    )
                    break
                rows.append(
                    {
                        "from_clock": match.group(1),
                        "to_clock": match.group(2),
                        "worst_slack_ns": float(match.group(3)),
                        "tns_ns": float(match.group(4)),
                        "failing_endpoints": int(match.group(5)),
                        "total_endpoints": int(match.group(6)),
                    }
                )
            j += 1

        if not terminated and rows:
            # We stopped because of a parse error or an early section header.
            # Only warn about a missing terminator if we actually reached the
            # next section/end of file without seeing '===='.
            warnings.append("summary %s: section ended without '====' terminator" % key)
        if not rows:
            warnings.append("summary %s: section contains no data rows" % key)
            parsed[key] = _empty_section()
            continue
        parsed[key] = _build_section(rows)

    summaries: Dict[str, Dict[str, Any]] = {}
    for key in SUMMARY_KEYS:
        if key in parsed:
            summaries[key] = parsed[key]
        else:
            summaries[key] = _empty_section()
            warnings.append("summary section missing: %s" % key)
    return summaries


def _finalize_violated_path(
    current: Dict[str, str], slack_ns: float, warnings: List[str], line_no: int
) -> Dict[str, Any]:
    missing = [
        field
        for field in ("startpoint", "endpoint", "path_group", "path_class")
        if not current.get(field)
    ]
    if missing:
        warnings.append(
            "violated path ending at line %d is missing field(s): %s"
            % (line_no, ", ".join(missing))
        )

    corner: Optional[str] = None
    if current.get("corner_type_raw"):
        raw_corner = current["corner_type_raw"].strip().lower()
        raw_corner = raw_corner.replace(" corner", "").strip()
        corner = raw_corner or None

    path_type: Optional[str] = None
    if current.get("path_type_raw"):
        raw_type = current["path_type_raw"].strip()
        type_match = re.match(r"^(max|min)\b", raw_type)
        if type_match:
            path_type = type_match.group(1)
        else:
            path_type = raw_type
            warnings.append(
                "violated path at line %d has unrecognized Path Type %r"
                % (line_no, raw_type)
            )
        if corner is None:
            corner_match = re.search(r"\((slow|fast)\s+corner\)", raw_type, re.I)
            if corner_match:
                corner = corner_match.group(1).lower()

    path_class = current.get("path_class")
    if path_type is None and path_class and "skew" in path_class.lower():
        path_type = "skew"

    if corner is None:
        warnings.append("violated path at line %d has no corner information" % line_no)

    record: Dict[str, Any] = {
        "startpoint": current.get("startpoint"),
        "endpoint": current.get("endpoint"),
        "path_group": current.get("path_group"),
        "corner": corner,
        "path_class": path_class,
        "path_type": path_type,
        "slack_ns": slack_ns,
    }
    if "required_skew_ns" in current:
        record["required_skew_ns"] = current["required_skew_ns"]
    if "actual_skew_ns" in current:
        record["actual_skew_ns"] = current["actual_skew_ns"]
    return record


def _parse_violated_paths(
    lines: List[str], warnings: List[str]
) -> List[Dict[str, Any]]:
    violated: List[Dict[str, Any]] = []
    violated_lines = 0
    current: Optional[Dict[str, Any]] = None
    current_start_line = 0

    for idx, line in enumerate(lines):
        stripped = line.strip()

        slack_match = _SLACK_RE.match(stripped)
        if slack_match:
            verdict = slack_match.group(1)
            slack_ns = float(slack_match.group(2))
            if verdict == "VIOLATED":
                violated_lines += 1
                if current is None:
                    warnings.append(
                        "violated path near line %d has no Startpoint header" % (idx + 1)
                    )
                else:
                    violated.append(
                        _finalize_violated_path(current, slack_ns, warnings, idx + 1)
                    )
            current = None
            continue

        field_captured = False
        for field, regex in _PATH_FIELD_RE.items():
            field_match = regex.match(stripped)
            if not field_match:
                continue
            field_captured = True
            if field == "startpoint":
                # Some path blocks (e.g. unconstrained combinational paths with
                # 'Path Group : (none)' / 'Path Class : combinational timing
                # path') end with 'Data arrival time' and have no 'Slack (...)'
                # line at all.  A new Startpoint therefore simply begins a new
                # block; only lines with 'Slack (VIOLATED)' are reported.
                current = {"startpoint": field_match.group(1)}
                current_start_line = idx + 1
            elif current is not None:
                current[field] = field_match.group(1)
            break
        if field_captured:
            continue

        if current is not None:
            req_match = _REQUIRED_SKEW_RE.match(stripped)
            if req_match:
                current["required_skew_ns"] = float(req_match.group(1))
                continue
            act_match = _ACTUAL_SKEW_RE.match(stripped)
            if act_match:
                current["actual_skew_ns"] = float(act_match.group(1))
                continue

    if violated_lines != len(violated):
        warnings.append(
            "violated paths: found %d 'Slack (VIOLATED)' lines but parsed %d"
            % (violated_lines, len(violated))
        )
    return violated


def parse_timing_report(path: Any) -> Dict[str, Any]:
    """Parse a PDS ``report_timing_*.rtr`` file into a JSON-serializable dict.

    Returns keys:
      * ``path``: absolute path string.
      * ``design_summary``: text after ``Design Summary :`` ('' + warning if absent).
      * ``performance``: list of clock performance rows.
      * ``summaries``: the 12 fixed keys from ``SUMMARY_KEYS``; each value is
        ``{rows, failing_endpoints_sum, worst_slack_ns, all_met}`` where
        ``all_met`` is ``None`` if the section is missing/empty.
      * ``violated_paths``: one dict per ``Slack (VIOLATED)`` path with
        ``startpoint, endpoint, path_group, corner, path_class, path_type,
        slack_ns`` (+ ``required_skew_ns``/``actual_skew_ns`` for skew paths).
        ``corner`` is ``'slow'`` or ``'fast'``; ``path_type`` is ``'max'``,
        ``'min'`` or ``'skew'``.
      * ``parse_warnings``: list of strings; anything not confidently parsed.
    """
    abs_path = os.path.abspath(os.fspath(path))
    text = _read_text(abs_path)
    lines = text.splitlines()
    warnings: List[str] = []

    design_summary = ""
    for line in lines:
        match = re.match(r"^\s*Design Summary\s*:\s*(.*?)\s*$", line)
        if match:
            design_summary = match.group(1).strip()
            break
    if not design_summary:
        warnings.append("design summary line ('Design Summary :') not found")

    performance = _parse_performance(lines, warnings)
    summaries = _parse_summaries(lines, warnings)
    violated_paths = _parse_violated_paths(lines, warnings)

    return {
        "path": abs_path,
        "design_summary": design_summary,
        "performance": performance,
        "summaries": summaries,
        "violated_paths": violated_paths,
        "parse_warnings": warnings,
    }


def summarize_timing(parsed: Dict[str, Any]) -> Dict[str, Any]:
    """Compact, MCP-friendly summary of :func:`parse_timing_report` output.

    ``ok`` is conservative: True only when the design summary explicitly says
    ``All Constraints Met`` AND every one of the 12 summary sections has
    ``all_met is True`` AND there are no violated paths.  False if the design
    summary says constraints were violated, or any failing row / violated path
    exists.  None when it cannot be determined (missing data, parse warnings).
    """
    summaries = parsed.get("summaries") or {}
    violated = parsed.get("violated_paths") or []
    design_summary = parsed.get("design_summary") or ""
    declared: Optional[bool]
    if "All Constraints Met" in design_summary:
        declared = True
    elif "Some Constraints Violated" in design_summary:
        declared = False
    else:
        declared = None

    failing_groups: List[Dict[str, Any]] = []
    for key in SUMMARY_KEYS:
        section = summaries.get(key) or {}
        for row in section.get("rows") or []:
            worst = row.get("worst_slack_ns")
            if int(row.get("failing_endpoints", 0)) > 0 or (
                worst is not None and float(worst) < 0.0
            ):
                failing_groups.append(
                    {
                        "section": key,
                        "summary": key,  # alias used by the MCP timing_summary text
                        "from_clock": row.get("from_clock"),
                        "to_clock": row.get("to_clock"),
                        "worst_slack_ns": row.get("worst_slack_ns"),
                        "tns_ns": row.get("tns_ns"),
                        "failing_endpoints": row.get("failing_endpoints"),
                        "total_endpoints": row.get("total_endpoints"),
                    }
                )

    all_sections_met = all(
        (summaries.get(key) or {}).get("all_met") is True for key in SUMMARY_KEYS
    )
    if declared is False or failing_groups or violated:
        ok: Optional[bool] = False
    elif declared is True and all_sections_met:
        ok = True
    else:
        ok = None

    result: Dict[str, Any] = {
        "design_summary": design_summary,
        "ok": ok,
        "all_constraints_met": declared,
        "failing_groups": failing_groups,
        "violated_path_count": len(violated),
        "parse_warnings": list(parsed.get("parse_warnings") or []),
    }
    for key in SUMMARY_KEYS:
        section = summaries.get(key) or {}
        result[key + "_worst"] = section.get("worst_slack_ns")
        result[key + "_failing_endpoints"] = section.get("failing_endpoints_sum")
    return result


def format_timing_text(parsed: Dict[str, Any]) -> str:
    """Human-readable multi-line rendering of a parsed timing report."""
    out: List[str] = []
    out.append("Timing report: %s" % parsed.get("path", ""))
    out.append("Design Summary: %s" % (parsed.get("design_summary") or "(missing)"))
    out.append("")
    perf = parsed.get("performance") or []
    if perf:
        out.append("Clock performance (MHz / ns):")
        for row in perf:
            out.append(
                "  %-24s req %.4f est %.4f | period %.4f -> %.4f | slack %.3f"
                % (
                    row.get("clock"),
                    float(row.get("requested_mhz", 0.0)),
                    float(row.get("estimated_mhz", 0.0)),
                    float(row.get("requested_period_ns", 0.0)),
                    float(row.get("estimated_period_ns", 0.0)),
                    float(row.get("slack_ns", 0.0)),
                )
            )
    else:
        out.append("Clock performance: (none parsed)")
    out.append("")
    out.append("Summary sections:")
    summaries = parsed.get("summaries") or {}
    for key in SUMMARY_KEYS:
        section = summaries.get(key) or {}
        worst = section.get("worst_slack_ns")
        worst_text = "n/a" if worst is None else "%.3f ns" % float(worst)
        out.append(
            "  %-14s worst=%s failing_endpoints=%s all_met=%s"
            % (
                key,
                worst_text,
                section.get("failing_endpoints_sum", 0),
                section.get("all_met"),
            )
        )
    out.append("")
    violated = parsed.get("violated_paths") or []
    out.append("Violated paths: %d" % len(violated))
    for path in violated:
        extra = ""
        if "required_skew_ns" in path or "actual_skew_ns" in path:
            extra = " (required_skew=%s actual_skew=%s)" % (
                path.get("required_skew_ns"),
                path.get("actual_skew_ns"),
            )
        out.append(
            "  [%s/%s/%s] %s -> %s : slack %.3f ns%s"
            % (
                path.get("corner"),
                path.get("path_class"),
                path.get("path_type"),
                path.get("startpoint"),
                path.get("endpoint"),
                float(path.get("slack_ns", 0.0)),
                extra,
            )
        )
    warnings = parsed.get("parse_warnings") or []
    if warnings:
        out.append("")
        out.append("Parse warnings (%d):" % len(warnings))
        for warning in warnings:
            out.append("  - %s" % warning)
    return "\n".join(out)


# ---------------------------------------------------------------------------
# PnR resource / utilization parsing
# ---------------------------------------------------------------------------

_UTIL_ROW_RE = re.compile(
    r"^\s*\|\s*([^|]+?)\s*\|\s*([\d,]*)\s*\|\s*([\d,]*)\s*\|\s*([\d.]*)\s*\|?\s*$"
)
_TABLE_TITLE = "Device Utilization Summary"


def _to_int(token: str) -> Optional[int]:
    token = token.replace(",", "").strip()
    if not token:
        return None
    try:
        return int(token)
    except ValueError:
        return None


def _to_float(token: str) -> Optional[float]:
    token = token.replace(",", "").strip()
    if not token:
        return None
    try:
        return float(token)
    except ValueError:
        return None


def parse_pnr_resources(log_path: Any) -> Dict[str, Any]:
    """Parse the LAST ``Device Utilization Summary`` table from a PnR log.

    ``rows`` maps resource names to ``{used, total, pct}``.  Names are the
    report's row labels with leading ``+`` / spaces stripped (so
    ``| + HSSTLP_PLL |`` is exposed as ``rows['HSSTLP_PLL']``).  Breakdown rows
    with no ''Available''/''Util(%)'' values (e.g. ``+ LUT as Logic``) are not
    capacity resources; they are omitted from ``rows`` but preserved in
    ``rows_all`` with ``total=None, pct=None``.

    Child rows whose leaf name duplicates an earlier row under a different
    parent (e.g. ``+ FF`` under both ``CLMA`` and ``CLMS``) keep the first
    occurrence at the bare key and are additionally exposed under a
    parent-qualified key ``<parent>/<leaf>`` (e.g. ``CLMS/FF``); every row in
    original order is in ``rows_all``.

    ``pll`` reports GPLL, PPLL and HSSTLP_PLL used/total/free counts (``None``
    when the row is absent from the table, with a parse warning).
    """
    abs_path = os.path.abspath(os.fspath(log_path))
    text = _read_text(abs_path)
    lines = text.splitlines()
    warnings: List[str] = []

    titles = [
        idx for idx, line in enumerate(lines) if _TABLE_TITLE in line
    ]
    rows: Dict[str, Dict[str, Any]] = {}
    rows_all: List[Dict[str, Any]] = []
    table_found = False

    if not titles:
        warnings.append("utilization: 'Device Utilization Summary' table not found")
    else:
        start = titles[-1]
        # Find the table's dashed borders and parse rows between them.
        idx = start + 1
        border_re = re.compile(r"^\s*\+-+\+\s*$")
        while idx < len(lines) and not border_re.match(lines[idx]):
            if _TABLE_TITLE in lines[idx] and idx != start:
                break
            idx += 1
        if idx < len(lines) and border_re.match(lines[idx]):
            idx += 1
            # Header row, then a border, then data rows until the closing border.
            while idx < len(lines) and not border_re.match(lines[idx]):
                idx += 1
            if idx < len(lines) and border_re.match(lines[idx]):
                idx += 1

            stack: List[Optional[str]] = []  # name at each nesting depth
            while idx < len(lines):
                line = lines[idx]
                if border_re.match(line):
                    break
                match = _UTIL_ROW_RE.match(line)
                if not match:
                    if line.strip():
                        warnings.append(
                            "utilization: unparsed line %d: %r"
                            % (idx + 1, line.strip()[:160])
                        )
                        break
                    idx += 1
                    continue
                raw_name = match.group(1).strip()
                used = _to_int(match.group(2))
                total = _to_int(match.group(3))
                pct = _to_float(match.group(4))
                if used is None:
                    warnings.append(
                        "utilization: row %r has non-numeric Used value %r"
                        % (raw_name, match.group(2))
                    )
                    idx += 1
                    continue
                depth = 0
                rest = raw_name
                while True:
                    stripped_rest = rest.lstrip()
                    if stripped_rest.startswith("+"):
                        depth += 1
                        rest = stripped_rest[1:]
                    else:
                        break
                name = rest.strip()
                # Maintain the parent chain (depth is 1-based for '+' rows).
                while len(stack) > depth:
                    stack.pop()
                parent = stack[-1] if depth > 0 and stack else None
                if len(stack) < depth:
                    stack.extend([None] * (depth - len(stack)))
                if len(stack) == depth:
                    stack.append(name)
                else:
                    stack[depth] = name
                chain: List[str] = []
                for level in range(depth + 1):
                    if level < len(stack) and stack[level]:
                        chain.append(str(stack[level]))
                record = {
                    "name": name,
                    "raw_name": raw_name,
                    "depth": depth,
                    "parent": parent,
                    "used": used,
                    "total": total,
                    "pct": pct,
                }
                rows_all.append(record)
                if total is not None and pct is not None:
                    entry = {"used": used, "total": total, "pct": float(pct)}
                    if name not in rows:
                        rows[name] = entry
                        record["key"] = name
                    else:
                        qualified = "/".join(chain) if chain else name
                        candidate = qualified
                        suffix = 2
                        while candidate in rows:
                            candidate = "%s#%d" % (qualified, suffix)
                            suffix += 1
                        rows[candidate] = entry
                        record["key"] = candidate
                idx += 1

        table_found = bool(rows)
        if not table_found:
            warnings.append("utilization: table found but no data rows parsed")

    def _pll_values(key: str) -> Tuple[Optional[int], Optional[int], Optional[int]]:
        entry = rows.get(key)
        if entry is None:
            warnings.append("pll: resource row %r not found in utilization table" % key)
            return None, None, None
        used = int(entry["used"])
        total = int(entry["total"])
        return used, total, total - used

    gpll_used, gpll_total, gpll_free = _pll_values("GPLL")
    ppll_used, ppll_total, ppll_free = _pll_values("PPLL")
    hsstlp_pll_used, hsstlp_pll_total, hsstlp_pll_free = _pll_values("HSSTLP_PLL")

    return {
        "path": abs_path,
        "table_found": table_found,
        "tables_in_log": len(titles),
        "rows": rows,
        "rows_all": rows_all,
        "pll": {
            "gpll_used": gpll_used,
            "gpll_total": gpll_total,
            "gpll_free": gpll_free,
            "ppll_used": ppll_used,
            "ppll_total": ppll_total,
            "ppll_free": ppll_free,
            "hsstlp_pll_used": hsstlp_pll_used,
            "hsstlp_pll_total": hsstlp_pll_total,
            "hsstlp_pll_free": hsstlp_pll_free,
        },
        "parse_warnings": warnings,
    }
