#!/usr/bin/env python3
"""pin_fdc_validator.py - read-only pin / FDC consistency checker for the SGM SoC.

Checks (without modifying any input file):
  * PAP_IO_LOC duplicate pins across ports, inside one FDC and across the
    PG2L200H project FDCs (soc_top_pg2l200h.fdc + camera_j26_pg2l200h.fdc);
  * one port mapped to several different pins;
  * camera J26 pins: missing LOC / VCCIO / STANDARD / DIRECTION, VCCIO and
    IOSTANDARD distribution;
  * camera_j26_pinmap.csv vs camera_j26_pg2l200h.fdc (LOC / direction);
  * top-level ports of hw/soc/rtl/soc_top.sv (crude ANSI header parse):
    ports without LOC / VCCIO / STANDARD, and FDC ports that do not exist in
    the top module;
  * optional pango/constraint/sgm_axil_62m5_pins.fdc (a different device /
    package: PG2L50H-FBG484) checked standalone, NOT merged with the PG2L200H
    pin space.

Usage:
    python hw/soc/tools/pin_fdc_validator.py [--root DIR] [--json]

--root may be the workspace root (contains Pango_version_project/ and pango/)
or the project root (Pango_version_project/sgm_4_path_dsh).  When omitted the
root is derived from this script's location, so the working directory does not
matter.

Exit status:
    0  the check ran to completion; warnings are allowed (including missing
       files or an incomplete top-level parse - those are reported, not fatal);
    1  clear LOC conflict found (a pin assigned to >1 port, a port assigned to
       >1 pin, or two camera CSV rows mapping to the same pin);
    2  command-line usage error (argparse).
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import re
import sys
from collections import Counter
from pathlib import Path
from typing import Dict, List, Optional, Tuple

ROLE_SOC = "soc_top"
ROLE_CAM = "camera_j26"
ROLE_AUX = "pango_axil_62m5"

DEFINE_ATTR_RE = re.compile(
    r"define_attribute\s+\{\s*p:([^}\s]+)\s*\}\s+\{\s*([A-Za-z0-9_]+)\s*\}\s+\{\s*([^}]*?)\s*\}"
)

CAMERA_DATAS = ("input", "output", "inout")


# --------------------------------------------------------------------------
# helpers
# --------------------------------------------------------------------------
def _read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8-sig", errors="replace")


def _rel(path: Path, root: Path) -> str:
    try:
        return str(path.resolve().relative_to(root.resolve())).replace("\\", "/")
    except Exception:  # noqa: BLE001 - different drive / anchor
        return str(path)


def _default_root() -> Path:
    here = Path(__file__).resolve()
    # prefer the workspace root (it also contains pango/constraint/), then the project root
    for cand in here.parents:
        if (cand / "Pango_version_project" / "sgm_4_path_dsh" / "hw" / "soc").is_dir():
            return cand
    for cand in here.parents:
        if (cand / "hw" / "soc" / "constraints").is_dir():
            return cand
    return here.parent


def _first_file(cands: List[Path]) -> Path:
    for c in cands:
        if c.is_file():
            return c
    return cands[0]


def _dedupe(paths: List[Path]) -> List[Path]:
    seen = set()
    out = []
    for p in paths:
        key = str(p)
        if key not in seen:
            seen.add(key)
            out.append(p)
    return out


# --------------------------------------------------------------------------
# input discovery
# --------------------------------------------------------------------------
def resolve_inputs(root: Path) -> Dict[str, Path]:
    root = root.resolve()
    proj = root / "Pango_version_project" / "sgm_4_path_dsh"
    if not (proj / "hw" / "soc").is_dir():
        if (root / "hw" / "soc").is_dir():
            proj = root

    cam_fdc = _first_file([proj / "constraints" / "camera_j26_pg2l200h.fdc",
                           proj / "hw" / "soc" / "constraints" / "camera_j26_pg2l200h.fdc"])
    cam_csv = _first_file([proj / "constraints" / "camera_j26_pinmap.csv",
                           proj / "hw" / "soc" / "constraints" / "camera_j26_pinmap.csv"])
    soc_fdc = proj / "hw" / "soc" / "constraints" / "soc_top_pg2l200h.fdc"
    soc_sv = proj / "hw" / "soc" / "rtl" / "soc_top.sv"

    aux_cands: List[Path] = []
    if proj.parents and len(proj.parents) >= 2:
        aux_cands.append(proj.parents[1] / "pango" / "constraint" / "sgm_axil_62m5_pins.fdc")
    aux_cands += [root / "pango" / "constraint" / "sgm_axil_62m5_pins.fdc",
                  proj / "pango" / "constraint" / "sgm_axil_62m5_pins.fdc",
                  _default_root() / "pango" / "constraint" / "sgm_axil_62m5_pins.fdc"]
    aux_fdc = _first_file(_dedupe(aux_cands))
    return {
        "project_root": proj,
        "soc_fdc": soc_fdc,
        "cam_fdc": cam_fdc,
        "cam_csv": cam_csv,
        "soc_sv": soc_sv,
        "aux_fdc": aux_fdc,
    }


# --------------------------------------------------------------------------
# FDC parsing
# --------------------------------------------------------------------------
def parse_fdc(role: str, path: Path) -> Dict:
    info: Dict = {
        "role": role,
        "path": str(path),
        "exists": path.is_file(),
        "ports": {},          # port -> {attr: {"value": str, "line": int}}
        "entries": [],        # [{"port", "attr", "value", "line"}]
        "parse_warnings": [],
    }
    if not info["exists"]:
        return info
    text = _read_text(path)
    for m in DEFINE_ATTR_RE.finditer(text):
        port = m.group(1).strip()
        attr = m.group(2).strip()
        val = m.group(3).strip()
        line = text.count("\n", 0, m.start()) + 1
        info["entries"].append({"port": port, "attr": attr, "value": val, "line": line})
        pa = info["ports"].setdefault(port, {})
        if attr in pa:
            info["parse_warnings"].append(
                "%s:%d: port %s attribute %s defined more than once (%r, %r); first value kept"
                % (path.name, line, port, attr, pa[attr]["value"], val))
        else:
            pa[attr] = {"value": val, "line": line}
    if not info["entries"]:
        info["parse_warnings"].append("%s: no 'define_attribute {p:...} {ATTR} {VALUE}' lines found" % path.name)
    return info


def attr_val(fdc: Dict, port: str, attr: str) -> Optional[str]:
    d = fdc["ports"].get(port)
    if not d or attr not in d:
        return None
    return d[attr]["value"]


def loc_entries(fdc: Dict) -> List[Tuple[str, str, int]]:
    return [(e["port"], e["value"].strip().upper(), e["line"])
            for e in fdc["entries"] if e["attr"] == "PAP_IO_LOC"]


def find_loc_conflicts(role_fdcs: List[Tuple[str, Dict]]) -> Tuple[List[Dict], List[Dict], List[Dict]]:
    """Return (pin_conflicts, port_conflicts, identical_duplicates)."""
    pin_map: Dict[str, List[Dict]] = {}
    port_map: Dict[str, List[Dict]] = {}
    for role, fdc in role_fdcs:
        if not fdc["exists"]:
            continue
        for port, pin, line in loc_entries(fdc):
            pin_map.setdefault(pin, []).append(
                {"role": role, "port": port, "file": Path(fdc["path"]).name, "line": line})
            port_map.setdefault(port, []).append(
                {"role": role, "pin": pin, "file": Path(fdc["path"]).name, "line": line})

    pin_conflicts = []
    for pin in sorted(pin_map):
        assigns = pin_map[pin]
        ports = sorted({a["port"] for a in assigns})
        if len(ports) > 1:
            pin_conflicts.append({"pin": pin, "ports": ports, "assignments": assigns})

    port_conflicts = []
    identical = []
    for port in sorted(port_map):
        assigns = port_map[port]
        pins = sorted({a["pin"] for a in assigns})
        if len(pins) > 1:
            port_conflicts.append({"port": port, "pins": pins, "assignments": assigns})
        elif len(assigns) > 1:
            identical.append({"port": port, "pin": pins[0], "assignments": assigns})
    return pin_conflicts, port_conflicts, identical


# --------------------------------------------------------------------------
# camera CSV
# --------------------------------------------------------------------------
def read_camera_csv(path: Path) -> Dict:
    info: Dict = {"path": str(path), "exists": path.is_file(), "rows": [], "warnings": []}
    if not info["exists"]:
        return info
    text = _read_text(path)
    reader = csv.DictReader(io.StringIO(text))
    fields = [(f or "").strip() for f in (reader.fieldnames or [])]
    required = ["cam_mes_signal", "pg2l200h_loc", "direction"]
    missing = [c for c in required if c not in fields]
    if missing:
        info["warnings"].append("%s: missing CSV column(s): %s" % (path.name, ", ".join(missing)))
        return info
    for raw in reader:
        row = {(k or "").strip(): (v or "").strip() for k, v in raw.items() if k is not None}
        sig = row.get("cam_mes_signal", "")
        if not sig:
            continue
        info["rows"].append({
            "signal": sig,
            "loc": row.get("pg2l200h_loc", ""),
            "direction": row.get("direction", "").lower(),
            "j26_pin": row.get("j26_40pin_pin", ""),
            "notes": row.get("notes", ""),
        })
    return info


# --------------------------------------------------------------------------
# camera checks
# --------------------------------------------------------------------------
def evaluate_camera(cam_fdc: Dict, csv_info: Dict) -> Dict:
    cam_ports = sorted(cam_fdc["ports"].keys()) if cam_fdc["exists"] else []
    rows = csv_info["rows"]
    csv_camera_rows = [r for r in rows if r["direction"] in CAMERA_DATAS and r["loc"]]
    expected = sorted({r["signal"] for r in csv_camera_rows})
    expected_source = "csv"
    if not expected:
        expected = list(cam_ports)
        expected_source = "fdc"
        if csv_info["exists"]:
            csv_info["warnings"].append(
                "camera CSV has no rows with direction in input/output/inout and a LOC; expected pins taken from the camera FDC")

    attr_specs = [
        ("PAP_IO_LOC", "missing_loc"),
        ("PAP_IO_VCCIO", "missing_vccio"),
        ("PAP_IO_STANDARD", "missing_standard"),
        ("PAP_IO_DIRECTION", "missing_direction"),
    ]
    missing: Dict[str, List[str]] = {}
    for attr, key in attr_specs:
        missing[key] = [] if not cam_fdc["exists"] else [p for p in expected if attr_val(cam_fdc, p, attr) is None]

    vccio = Counter(attr_val(cam_fdc, p, "PAP_IO_VCCIO") for p in expected if attr_val(cam_fdc, p, "PAP_IO_VCCIO") is not None)
    standard = Counter(attr_val(cam_fdc, p, "PAP_IO_STANDARD") for p in expected if attr_val(cam_fdc, p, "PAP_IO_STANDARD") is not None)
    directions = Counter(attr_val(cam_fdc, p, "PAP_IO_DIRECTION") for p in expected if attr_val(cam_fdc, p, "PAP_IO_DIRECTION") is not None)

    extra_in_fdc = sorted(set(cam_ports) - set(expected)) if csv_info["rows"] else []

    mismatches: List[Dict] = []
    missing_in_fdc: List[str] = []
    seen_csv_pins: Dict[str, str] = {}
    for r in csv_camera_rows:
        sig, loc, direction = r["signal"], r["loc"].upper(), r["direction"]
        prev = seen_csv_pins.get(loc)
        if prev is not None and prev != sig:
            mismatches.append({"signal": sig, "kind": "duplicate_loc_in_csv", "csv": loc,
                               "other_signal": prev, "severity": "error"})
        seen_csv_pins.setdefault(loc, sig)
        if not cam_fdc["exists"]:
            continue
        fdc_loc = attr_val(cam_fdc, sig, "PAP_IO_LOC")
        if fdc_loc is None:
            missing_in_fdc.append(sig)
            continue
        if fdc_loc.upper() != loc:
            mismatches.append({"signal": sig, "kind": "loc", "csv": loc, "fdc": fdc_loc, "severity": "warning"})
        fdc_dir = attr_val(cam_fdc, sig, "PAP_IO_DIRECTION")
        if fdc_dir is not None and fdc_dir.lower() != direction:
            mismatches.append({"signal": sig, "kind": "direction", "csv": direction, "fdc": fdc_dir,
                               "severity": "warning"})

    return {
        "expected_source": expected_source,
        "expected_count": len(expected),
        "ports_with_loc": len(loc_entries(cam_fdc)) if cam_fdc["exists"] else 0,
        "expected_ports": expected,
        "missing_loc": missing["missing_loc"],
        "missing_vccio": missing["missing_vccio"],
        "missing_standard": missing["missing_standard"],
        "missing_direction": missing["missing_direction"],
        "vccio_values": dict(sorted(vccio.items())),
        "standard_values": dict(sorted(standard.items())),
        "direction_values": dict(sorted(directions.items())),
        "extra_in_fdc": extra_in_fdc,
        "csv_rows_total": len(rows),
        "csv_camera_rows": len(csv_camera_rows),
        "csv_missing_in_fdc": sorted(set(missing_in_fdc)),
        "csv_extra_in_fdc": sorted(set(cam_ports) - {r["signal"] for r in csv_camera_rows}) if csv_camera_rows else [],
        "mismatches": mismatches,
    }


# --------------------------------------------------------------------------
# soc_top.sv port list (crude ANSI-header parse)
# --------------------------------------------------------------------------
def _strip_sv_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    text = re.sub(r"//[^\n]*", " ", text)
    return text


def parse_top_ports(sv_path: Path) -> Dict:
    info: Dict = {"path": str(sv_path), "exists": sv_path.is_file(), "ports": [], "warnings": []}
    if not info["exists"]:
        return info
    text = _strip_sv_comments(_read_text(sv_path))
    m = re.search(r"\bmodule\s+soc_top\s*\((.*?)\)\s*;", text, flags=re.S)
    if not m:
        info["warnings"].append("could not locate 'module soc_top (...);' header; top-port check skipped")
        return info
    header = m.group(1)
    cur_dir: Optional[str] = None
    cur_range: Optional[Tuple[int, int]] = None
    ports: List[str] = []
    for part in header.split(","):
        part = " ".join(part.split())
        if not part:
            continue
        dm = re.match(r"^(input|output|inout)\b(.*)$", part, flags=re.S)
        if dm:
            cur_dir = dm.group(1)
            rest = dm.group(2).strip()
            rest = re.sub(r"^(?:(?:wire|reg|logic|signed|unsigned|tri|var)\s+)*", "", rest)
            rm = re.match(r"^\[\s*(\d+)\s*:\s*(\d+)\s*\]\s*(.*)$", rest, flags=re.S)
            if rm:
                cur_range = (int(rm.group(1)), int(rm.group(2)))
                rest = rm.group(3).strip()
            else:
                cur_range = None
            nm = re.match(r"^([A-Za-z_]\w*)", rest)
            if not nm:
                info["warnings"].append("unparsed port declaration: %r" % part[:80])
                continue
            name = nm.group(1)
        else:
            if cur_dir is None:
                info["warnings"].append("port without direction (non-ANSI header?): %r" % part[:80])
                continue
            nm = re.match(r"^([A-Za-z_]\w*)", part)
            if not nm:
                info["warnings"].append("unparsed port continuation: %r" % part[:80])
                continue
            name = nm.group(1)
        if cur_range:
            msb, lsb = cur_range
            step = -1 if msb >= lsb else 1
            for i in range(msb, lsb + step, step):
                ports.append("%s[%d]" % (name, i))
        else:
            ports.append(name)
    info["ports"] = ports
    if not ports:
        info["warnings"].append("no ports parsed from module soc_top header; top-port check skipped")
    return info


def evaluate_top(top_info: Dict, project_fdcs: List[Tuple[str, Dict]]) -> Dict:
    combined: Dict[str, Dict[str, str]] = {}
    for _role, fdc in project_fdcs:
        if not fdc["exists"]:
            continue
        for port, attrs in fdc["ports"].items():
            dest = combined.setdefault(port, {})
            for attr, item in attrs.items():
                dest.setdefault(attr, item["value"])
    fdc_ports = set(combined)

    out: Dict = {
        "checked": False,
        "source": str(top_info["path"]),
        "exists": top_info["exists"],
        "port_count": len(top_info["ports"]),
        "fdc_port_count": len(fdc_ports),
        "missing_loc": [],
        "missing_vccio": [],
        "missing_standard": [],
        "unknown_fdc_ports": [],
        "parse_warnings": list(top_info["warnings"]),
    }
    if not top_info["exists"] or not top_info["ports"]:
        return out
    out["checked"] = True
    top_ports = top_info["ports"]
    top_set = set(top_ports)
    loc_ports = {p for p in fdc_ports if "PAP_IO_LOC" in combined[p]}
    out["missing_loc"] = [p for p in top_ports if p not in loc_ports]
    out["missing_vccio"] = [p for p in top_ports if p in loc_ports and "PAP_IO_VCCIO" not in combined[p]]
    out["missing_standard"] = [p for p in top_ports if p in loc_ports and "PAP_IO_STANDARD" not in combined[p]]
    out["unknown_fdc_ports"] = sorted(fdc_ports - top_set)
    return out


def evaluate_aux(aux_fdc: Dict) -> Dict:
    out: Dict = {
        "path": aux_fdc["path"],
        "exists": aux_fdc["exists"],
        "note": "standalone profile (PG2L50H-FBG484 per file header); NOT merged with PG2L200H LOC checks",
    }
    if not aux_fdc["exists"]:
        return out
    pin_conf, port_conf, identical = find_loc_conflicts([(ROLE_AUX, aux_fdc)])
    ports = sorted(aux_fdc["ports"].keys())
    out.update({
        "ports": len(ports),
        "ports_with_loc": len(loc_entries(aux_fdc)),
        "pin_conflicts": pin_conf,
        "port_conflicts": port_conf,
        "identical_duplicates": identical,
        "missing_vccio": [p for p in ports if attr_val(aux_fdc, p, "PAP_IO_LOC") is not None
                          and attr_val(aux_fdc, p, "PAP_IO_VCCIO") is None],
        "missing_standard": [p for p in ports if attr_val(aux_fdc, p, "PAP_IO_LOC") is not None
                             and attr_val(aux_fdc, p, "PAP_IO_STANDARD") is None],
        "vccio_values": dict(sorted(Counter(
            attr_val(aux_fdc, p, "PAP_IO_VCCIO") for p in ports
            if attr_val(aux_fdc, p, "PAP_IO_VCCIO") is not None).items())),
    })
    return out


# --------------------------------------------------------------------------
# main
# --------------------------------------------------------------------------
def build_report(root: Path) -> Dict:
    paths = resolve_inputs(root)
    warnings: List[str] = []
    errors: List[str] = []

    soc_fdc = parse_fdc(ROLE_SOC, paths["soc_fdc"])
    cam_fdc = parse_fdc(ROLE_CAM, paths["cam_fdc"])
    aux_fdc = parse_fdc(ROLE_AUX, paths["aux_fdc"])
    csv_info = read_camera_csv(paths["cam_csv"])
    top_info = parse_top_ports(paths["soc_sv"])

    for fdc in (soc_fdc, cam_fdc, aux_fdc):
        if not fdc["exists"]:
            warnings.append("FDC missing: %s" % _rel(Path(fdc["path"]), root))
        warnings.extend(fdc["parse_warnings"])
    if not csv_info["exists"]:
        warnings.append("camera CSV missing: %s" % _rel(Path(csv_info["path"]), root))
    warnings.extend(csv_info["warnings"])

    project_fdcs = [(ROLE_SOC, soc_fdc), (ROLE_CAM, cam_fdc)]
    pin_conflicts, port_conflicts, identical_dups = find_loc_conflicts(project_fdcs)

    for c in pin_conflicts:
        detail = ", ".join("%s:%s(%s:%d)" % (a["role"], a["port"], a["file"], a["line"]) for a in c["assignments"])
        errors.append("duplicate LOC pin %s used by ports %s [%s]" % (c["pin"], ", ".join(c["ports"]), detail))
        warnings.append("duplicate LOC pin %s: %s" % (c["pin"], detail))
    for c in port_conflicts:
        detail = ", ".join("%s:%s(%s:%d)" % (a["role"], a["pin"], a["file"], a["line"]) for a in c["assignments"])
        errors.append("port %s has multiple LOC pins %s [%s]" % (c["port"], ", ".join(c["pins"]), detail))
        warnings.append("port %s has multiple LOC pins: %s" % (c["port"], detail))
    for c in identical_dups:
        warnings.append("port %s LOC %s is declared more than once (%s)" % (
            c["port"], c["pin"], ", ".join("%s:%s:%d" % (a["role"], a["file"], a["line"]) for a in c["assignments"])))

    camera = evaluate_camera(cam_fdc, csv_info)
    for key, label in (("missing_loc", "LOC"), ("missing_vccio", "VCCIO"),
                       ("missing_standard", "IOSTANDARD"), ("missing_direction", "DIRECTION")):
        if camera[key]:
            warnings.append("camera pins missing %s (%d): %s" % (label, len(camera[key]), ", ".join(camera[key])))
    if camera["extra_in_fdc"]:
        warnings.append("camera FDC defines pins not expected from CSV (%d): %s" % (
            len(camera["extra_in_fdc"]), ", ".join(camera["extra_in_fdc"])))
    for mm in camera["mismatches"]:
        msg = "camera CSV/FDC mismatch: signal=%s kind=%s csv=%s fdc=%s" % (
            mm["signal"], mm["kind"], mm.get("csv"), mm.get("fdc", mm.get("other_signal", "")))
        if mm.get("severity") == "error":
            errors.append(msg)
        else:
            warnings.append(msg)
    if camera["csv_missing_in_fdc"]:
        warnings.append("camera CSV signals missing LOC in camera FDC (%d): %s" % (
            len(camera["csv_missing_in_fdc"]), ", ".join(camera["csv_missing_in_fdc"])))

    top = evaluate_top(top_info, project_fdcs)
    warnings.extend("soc_top.sv parse: %s" % w for w in top.pop("parse_warnings"))
    if not top_info["exists"]:
        warnings.append("soc_top.sv missing: %s (top-port check skipped)" % _rel(Path(top_info["path"]), root))
    for key, label in (("missing_loc", "LOC"), ("missing_vccio", "VCCIO"), ("missing_standard", "IOSTANDARD")):
        if top.get(key):
            warnings.append("soc_top ports missing %s (%d): %s" % (label, len(top[key]), ", ".join(top[key])))
    if top.get("unknown_fdc_ports"):
        warnings.append("FDC ports not found in soc_top.sv (%d): %s" % (
            len(top["unknown_fdc_ports"]), ", ".join(top["unknown_fdc_ports"])))

    aux = evaluate_aux(aux_fdc)
    if aux["exists"]:
        for c in aux.get("pin_conflicts", []):
            warnings.append("aux FDC: duplicate LOC pin %s used by ports %s" % (c["pin"], ", ".join(c["ports"])))
        for c in aux.get("port_conflicts", []):
            warnings.append("aux FDC: port %s has multiple LOC pins %s" % (c["port"], ", ".join(c["pins"])))
        if aux.get("missing_vccio"):
            warnings.append("aux FDC ports missing VCCIO (%d): %s" % (len(aux["missing_vccio"]), ", ".join(aux["missing_vccio"])))
        if aux.get("missing_standard"):
            warnings.append("aux FDC ports missing IOSTANDARD (%d): %s" % (
                len(aux["missing_standard"]), ", ".join(aux["missing_standard"])))
    else:
        warnings.append("optional aux FDC not found (skipped): %s" % _rel(Path(aux["path"]), root))

    files_out = []
    for fdc in (soc_fdc, cam_fdc, aux_fdc):
        files_out.append({
            "role": fdc["role"],
            "path": _rel(Path(fdc["path"]), root),
            "exists": fdc["exists"],
            "ports": len(fdc["ports"]),
            "ports_with_loc": len(loc_entries(fdc)) if fdc["exists"] else 0,
            "attribute_entries": len(fdc["entries"]),
        })

    report = {
        "tool": "pin_fdc_validator",
        "version": "1.0",
        "root": str(root),
        "project_root": str(paths["project_root"]),
        "files": files_out,
        "camera_csv": {
            "path": _rel(Path(csv_info["path"]), root),
            "exists": csv_info["exists"],
            "rows_total": camera["csv_rows_total"],
            "camera_rows": camera["csv_camera_rows"],
        },
        "loc_conflicts": {
            "scope": "soc_top_pg2l200h.fdc + camera_j26_pg2l200h.fdc combined",
            "pin_conflicts": pin_conflicts,
            "port_conflicts": port_conflicts,
            "identical_duplicates": identical_dups,
        },
        "camera": camera,
        "top": top,
        "aux": aux,
        "warnings": warnings,
        "errors": errors,
        "result": "PASS" if not errors else "FAIL",
    }
    return report


def _fmt_list(items: List[str], limit: int = 24) -> str:
    if not items:
        return "-"
    if len(items) <= limit:
        return ", ".join(items)
    return ", ".join(items[:limit]) + ", ... (+%d more)" % (len(items) - limit)


def print_text(report: Dict) -> None:
    print("pin_fdc_validator %s (read-only; no files modified)" % report["version"])
    print("root: %s" % report["root"])
    print("project: %s" % report["project_root"])
    print("")
    print("[FILES]")
    for f in report["files"]:
        print("  %-16s %-52s exists=%s ports=%d loc=%d attrs=%d" % (
            f["role"], f["path"], f["exists"], f["ports"], f["ports_with_loc"], f["attribute_entries"]))
    c = report["camera_csv"]
    print("  %-16s %-52s exists=%s rows=%d camera_rows=%d" % (
        "camera_csv", c["path"], c["exists"], c["rows_total"], c["camera_rows"]))
    print("")
    lc = report["loc_conflicts"]
    print("[LOC CONFLICTS] (%s)" % lc["scope"])
    print("  pin_conflicts=%d port_conflicts=%d identical_duplicates=%d" % (
        len(lc["pin_conflicts"]), len(lc["port_conflicts"]), len(lc["identical_duplicates"])))
    for it in lc["pin_conflicts"]:
        print("  ERROR pin %s -> ports %s" % (it["pin"], ", ".join(it["ports"])))
        for a in it["assignments"]:
            print("        %s port=%s %s:%d" % (a["role"], a["port"], a["file"], a["line"]))
    for it in lc["port_conflicts"]:
        print("  ERROR port %s -> pins %s" % (it["port"], ", ".join(it["pins"])))
    print("")
    cam = report["camera"]
    print("[CAMERA J26] expected=%d (%s) ports_with_loc=%d" % (
        cam["expected_count"], cam["expected_source"], cam["ports_with_loc"]))
    for key in ("missing_loc", "missing_vccio", "missing_standard", "missing_direction"):
        print("  %-18s %d %s" % (key + ":", len(cam[key]), "" if not cam[key] else _fmt_list(cam[key])))
    print("  vccio_values=%s" % cam["vccio_values"])
    print("  standard_values=%s" % cam["standard_values"])
    print("  direction_values=%s" % cam["direction_values"])
    print("  csv_missing_in_fdc=%d csv_extra_in_fdc=%d mismatches=%d" % (
        len(cam["csv_missing_in_fdc"]), len(cam["csv_extra_in_fdc"]), len(cam["mismatches"])))
    for mm in cam["mismatches"]:
        print("    mismatch signal=%s kind=%s csv=%s fdc=%s" % (
            mm["signal"], mm["kind"], mm.get("csv"), mm.get("fdc", mm.get("other_signal", ""))))
    print("")
    top = report["top"]
    print("[TOP PORTS] checked=%s ports=%d fdc_ports=%d" % (top["checked"], top["port_count"], top["fdc_port_count"]))
    if top["checked"]:
        print("  missing_loc=%d %s" % (len(top["missing_loc"]), "" if not top["missing_loc"] else _fmt_list(top["missing_loc"])))
        print("  missing_vccio=%d %s" % (len(top["missing_vccio"]), "" if not top["missing_vccio"] else _fmt_list(top["missing_vccio"])))
        print("  missing_standard=%d %s" % (len(top["missing_standard"]), "" if not top["missing_standard"] else _fmt_list(top["missing_standard"])))
        print("  unknown_fdc_ports=%d %s" % (len(top["unknown_fdc_ports"]), "" if not top["unknown_fdc_ports"] else _fmt_list(top["unknown_fdc_ports"])))
    print("")
    aux = report["aux"]
    if aux["exists"]:
        print("[AUX PANGO FDC] ports=%d loc=%d pin_conflicts=%d port_conflicts=%d missing_vccio=%d missing_standard=%d" % (
            aux["ports"], aux["ports_with_loc"], len(aux["pin_conflicts"]), len(aux["port_conflicts"]),
            len(aux["missing_vccio"]), len(aux["missing_standard"])))
        print("  note: %s" % aux["note"])
    else:
        print("[AUX PANGO FDC] not found (optional)")
    print("")
    print("[WARNINGS] %d" % len(report["warnings"]))
    for w in report["warnings"]:
        print("  WARN %s" % w)
    print("[ERRORS] %d" % len(report["errors"]))
    for e in report["errors"]:
        print("  ERROR %s" % e)
    print("")
    print("RESULT: %s (errors=%d warnings=%d)" % (report["result"], len(report["errors"]), len(report["warnings"])))
    if report["result"] == "FAIL":
        print("NOTE: exit 1 only means a clear LOC conflict was found; warnings alone do not fail the run.")
    else:
        print("NOTE: warnings are advisory; this script is not a replacement for PDS ConstraintEditor.")


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(
        description="Read-only Pin/FDC consistency checker (PG2L200H soc_top + camera J26).")
    ap.add_argument("--root", default=None,
                    help="workspace root (contains Pango_version_project/ and pango/) or project root; "
                         "default: derived from this script's location")
    ap.add_argument("--json", action="store_true", help="emit the full report as JSON (ASCII-escaped) only")
    args = ap.parse_args(argv)

    root = Path(args.root).resolve() if args.root else _default_root()
    report = build_report(root)
    if args.json:
        print(json.dumps(report, ensure_ascii=True, indent=2, sort_keys=False))
    else:
        print_text(report)
    return 1 if report["errors"] else 0


if __name__ == "__main__":
    sys.exit(main())
