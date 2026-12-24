"""pdsflow MCP server - minimal JSON-RPC 2.0 over stdio (newline-delimited).

Registered in DSH through @deepseek-ai/dsh-mcp-client (serverName=pdsflow) as a
config-only bundle: ./harness_bundle/cordis.patch.yml.

The server only exposes project/bitstream facts and controlled PDS builds; it never
flashes hardware, edits RTL or runs a bitstream-only "rebuild".
"""
from __future__ import annotations

import datetime
import hashlib
import json
import os
import sys
import traceback
from pathlib import Path
from typing import Any, Dict, List, Optional

from . import __version__, audit, paths, report
from .jobs import FLOW_TIMEOUTS, TERMINAL, PdsJobManager, pds_processes

SERVER_NAME = "pdsflow"
SERVER_VERSION = __version__

INSTRUCTIONS = (
    "pdsflow exposes Pango PDS 2025.2 project facts and controlled builds for the "
    "SGM_4_PATH SoC project. Use pdsflow_list_projects / pdsflow_project_info / pdsflow_status "
    "to inspect project state, pdsflow_build_start(flow='pnr'|'synthesize') for a full "
    "controlled build (pnr runs compile..bitstream, ~25 min; wait defaults true), then "
    "pdsflow_timing_summary / pdsflow_resources / pdsflow_audit / pdsflow_compare_runs. "
    "Never use a Generate-Bitstream-only run as a rebuild; never flash hardware. "
    "Parse failures are reported as parse_warnings, not as pass."
)

_manager: Optional[PdsJobManager] = None


def _mgr() -> PdsJobManager:
    global _manager
    if _manager is None:
        _manager = PdsJobManager()
    return _manager


class ToolError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


def _clamp_timeout(v: Any, default: float, maximum: float = 3600.0) -> float:
    try:
        x = float(v)
    except Exception:
        x = float(default)
    if x <= 0:
        x = float(default)
    return max(1.0, min(x, maximum))


def _now() -> str:
    return datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S")


def _resolve_path(ref: str) -> Path:
    p = Path(str(ref))
    if p.exists():
        return p.resolve()
    for base in (paths.sgm_root(), Path.cwd(), paths.sgm_root().parent.parent):
        q = (base / str(ref))
        if q.exists():
            return q.resolve()
    return p


def _snapshot_text(s: dict) -> str:
    if s.get("status") in TERMINAL:
        return (f"job={s.get('job_id')} project={Path(str(s.get('project_dir', ''))).name} "
                f"flow={s.get('flow')} status={s.get('status')} exit={s.get('exit_code')} "
                f"wall={s.get('wall_s')}s")
    return (f"job={s.get('job_id')} project={Path(str(s.get('project_dir', ''))).name} "
            f"flow={s.get('flow')} status={s.get('status')} stage={s.get('stage')}")


def _project_summary(d: Path) -> dict:
    pds = paths.project_pds(d)
    arts = paths.project_artifacts(d)
    return {
        "name": d.name,
        "dir": str(d),
        "project_file": str(pds) if pds else None,
        "report": paths.file_info(arts.get("report")),
        "sbit": paths.file_info(arts.get("sbit")),
        "pnr_log": paths.file_info(arts.get("pnr_log")),
    }


# ---------------------------------------------------------------------------
# handlers
# ---------------------------------------------------------------------------
def _h_health(args):
    shell = paths.pds_shell_path()
    pids = pds_processes()
    active = None
    for j in _mgr().list_jobs(100):
        if j.get("status") not in TERMINAL:
            active = j.get("job_id")
            break
    obj = {
        "ok": True, "server": SERVER_NAME, "server_version": SERVER_VERSION,
        "sgm_root": str(paths.sgm_root()), "pds_shell": str(shell),
        "pds_shell_exists": shell.is_file(),
        "pds_shell_size": shell.stat().st_size if shell.is_file() else None,
        "jobs_dir": str(_mgr().jobs_dir), "default_project": str(paths.default_project_dir()),
        "pds_shell_processes": pids, "active_job": active,
    }
    text = (f"pdsflow {SERVER_VERSION}: sgm_root={paths.sgm_root()} pds_shell={'OK' if shell.is_file() else 'MISSING'} "
            f"pds_procs={len(pids)} active_job={active}")
    return text, obj


def _h_list_projects(args):
    items = [_project_summary(d) for d in paths.discover_projects()]
    lines = []
    for it in items:
        sb = it.get("sbit") or {}
        rp = it.get("report") or {}
        lines.append(f"{it['name']}: pds={Path(it['project_file']).name if it.get('project_file') else '-'} "
                     f"sbit={sb.get('mtime_iso', '-')} report={rp.get('mtime_iso', '-')}")
    return ("\n".join(lines) if lines else "(no PDS projects found)"), {"projects": items}


def _h_project_info(args):
    pd = paths.resolve_project(args.get("project"))
    pds_files = sorted([str(p.name) for p in pd.glob("*.pds") if p.is_file()])
    obj = _project_summary(pd)
    obj["pds_files"] = pds_files
    obj["latest_jobs"] = [j for j in _mgr().list_jobs(100) if os.path.normcase(j.get("project_dir", "")) == os.path.normcase(str(pd))][:5]
    text = (f"project {pd.name}: dir={pd} pds={pds_files} "
            f"report={(obj.get('report') or {}).get('name', '-')} sbit={(obj.get('sbit') or {}).get('name', '-')}")
    return text, obj


def _h_status(args):
    jid = args.get("job_id")
    if jid:
        try:
            snap = _mgr().snapshot(jid)
        except KeyError as e:
            raise ToolError("NOT_FOUND", str(e))
        return _snapshot_text(snap), snap
    pd = paths.resolve_project(args.get("project"))
    arts = paths.project_artifacts(pd)
    logs: List[dict] = []
    prj = pd / "prj_tasks"
    for pat in ("pnr_1/**/run.log", "syn_1/**/run.log", "syn_1/**/*.log"):
        try:
            for p in prj.glob(pat):
                if p.is_file():
                    st = p.stat()
                    logs.append({"path": str(p), "rel": str(p.relative_to(pd)), "size": st.st_size,
                                 "mtime": st.st_mtime,
                                 "mtime_iso": datetime.datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%dT%H:%M:%S")})
        except Exception:
            pass
    # de-duplicate
    seen = set()
    uniq = []
    for l in sorted(logs, key=lambda x: x["mtime"], reverse=True):
        if l["path"] in seen:
            continue
        seen.add(l["path"])
        uniq.append(l)
    active = [j["job_id"] for j in _mgr().list_jobs(100) if j.get("status") not in TERMINAL]
    pids = pds_processes()
    obj = {
        "project": str(pd), "project_file": str(paths.project_pds(pd)) if paths.project_pds(pd) else None,
        "artifacts": {k: paths.file_info(v) for k, v in arts.items()},
        "stage_logs": uniq[:20], "active_jobs": active, "pds_shell_processes": pids,
        "checked_at": _now(),
    }
    rp_info = paths.file_info(arts.get("report")) or {}
    sb_info = paths.file_info(arts.get("sbit")) or {}
    text = (f"project {pd.name}: latest report={rp_info.get('name', '-')} ({rp_info.get('mtime_iso', '-')}) "
            f"latest sbit={sb_info.get('name', '-')} "
            f"active_jobs={active} pds_procs={len(pids)}")
    return text, obj


def _h_build_start(args):
    flow = args.get("flow", "pnr")
    if flow not in FLOW_TIMEOUTS:
        raise ToolError("BAD_REQUEST", "flow must be 'synthesize' or 'pnr'")
    pd = paths.resolve_project(args.get("project"))
    wait = bool(args.get("wait", True))
    bto = args.get("build_timeout_s")
    timeout_s = args.get("timeout_s")
    try:
        job = _mgr().submit(pd, flow, build_timeout_s=bto, wait_timeout=(float(timeout_s) if timeout_s is not None else None))
    except (ValueError, FileNotFoundError) as e:
        raise ToolError("BAD_REQUEST", str(e))
    jid = job["job_id"]
    if not wait:
        snap = _mgr().snapshot(jid)
        return _snapshot_text(snap), snap
    default_to = (float(bto) if bto is not None else FLOW_TIMEOUTS[flow]) + 30.0
    to = _clamp_timeout(timeout_s if timeout_s is not None else default_to, default_to, 3600.0)
    snap = _mgr().wait(jid, to)
    return _snapshot_text(snap), snap


def _h_wait(args):
    jid = args.get("job_id")
    if not jid:
        raise ToolError("BAD_REQUEST", "job_id is required")
    to = _clamp_timeout(args.get("timeout_s", 240), 240.0)
    try:
        snap = _mgr().wait(jid, to)
    except KeyError as e:
        raise ToolError("NOT_FOUND", str(e))
    return _snapshot_text(snap), snap


def _h_log(args):
    jid = args.get("job_id")
    job = _mgr().get(jid) if jid else None
    if job is None:
        raise ToolError("NOT_FOUND", f"unknown job_id '{jid}'")
    p = Path(job.get("log_path") or (_mgr().jobs_dir / jid / "run.log"))
    if not p.is_file():
        return f"no run.log yet for {jid}", {"job_id": jid, "text": "", "truncated": False, "path": str(p)}
    n = int(args.get("max_bytes", 8192) or 8192)
    n = max(256, min(n, 262144))
    data = p.read_bytes()
    truncated = len(data) > n
    tail = data[-n:].decode("utf-8", errors="replace")
    return tail, {"job_id": jid, "text": tail, "truncated": truncated, "path": str(p), "size": len(data)}


def _h_cancel(args):
    jid = args.get("job_id")
    if not jid:
        raise ToolError("BAD_REQUEST", "job_id is required")
    try:
        snap = _mgr().cancel(jid)
    except KeyError as e:
        raise ToolError("NOT_FOUND", str(e))
    return _snapshot_text(snap), snap


def _h_jobs(args):
    lim = int(args.get("limit", 20) or 20)
    js = _mgr().list_jobs(lim)
    lines = [f"{j['job_id']} {Path(str(j.get('project_dir', ''))).name} {j.get('flow')} {j.get('status')} exit={j.get('exit_code')}" for j in js]
    return ("\n".join(lines) if lines else "(no jobs)"), {"jobs": js}


# ---------------------------------------------------------------------------
# report / analysis helpers
# ---------------------------------------------------------------------------
def _resolve_report_path(args) -> (Path, str):
    if args.get("report_path"):
        p = _resolve_path(args["report_path"])
        if not p.is_file():
            raise ToolError("NOT_FOUND", f"report not found: {p}")
        return p, "report_path"
    if args.get("job_id"):
        job = _mgr().get(args["job_id"])
        if job is None:
            raise ToolError("NOT_FOUND", f"unknown job_id '{args['job_id']}'")
        for k, src in (("report_copy", "job_snapshot"), ("report_path", "job_report")):
            v = job.get(k)
            if v and Path(v).is_file():
                return Path(v), src
        # fall back to project latest report (note the source)
        pd = Path(job["project_dir"])
        arts = paths.project_artifacts(pd)
        rp = arts.get("report")
        if rp and rp.is_file():
            return rp, "project_latest_fallback"
        raise ToolError("NOT_FOUND", f"no timing report found for job {args['job_id']}")
    pd = paths.resolve_project(args.get("project"))
    arts = paths.project_artifacts(pd)
    rp = arts.get("report")
    if rp is None or not rp.is_file():
        raise ToolError("NOT_FOUND", f"no timing report found in {pd}")
    return rp, "project_latest"


def _compact_summary(parsed: dict) -> dict:
    try:
        return report.summarize_timing(parsed)
    except Exception:
        pass
    sums = parsed.get("summaries") or {}
    failing = []
    for k, v in sums.items():
        if v.get("failing_endpoints_sum", 0) > 0 or (v.get("all_met") is False):
            failing.append({"summary": k, "failing_endpoints": v.get("failing_endpoints_sum"),
                            "worst_slack_ns": v.get("worst_slack_ns")})
    return {"design_summary": parsed.get("design_summary"), "ok": (parsed.get("design_summary") or "").find("All Constraints Met") >= 0 and not failing,
            "failing_groups": failing, "violated_paths": len(parsed.get("violated_paths") or [])}


def _h_timing_summary(args):
    rp, src = _resolve_report_path(args)
    try:
        parsed = report.parse_timing_report(str(rp))
    except Exception as e:
        raise ToolError("PARSE_ERROR", f"{type(e).__name__}: {e}")
    summary = _compact_summary(parsed)
    ds = parsed.get("design_summary", "")
    fg = summary.get("failing_groups") or []
    vp = parsed.get("violated_paths") or []
    text = f"{rp.name}: {ds} | failing_groups={len(fg)} violated_paths={len(vp)}"
    for g in fg[:8]:
        text += f" | {g.get('summary')}: failing={g.get('failing_endpoints')} worst={g.get('worst_slack_ns')}"
    obj = {"report_path": str(rp), "report_source": src, "parsed": parsed, "summary": summary}
    return text, obj


def _resolve_resources_log(args) -> (Path, str):
    if args.get("log_path"):
        p = _resolve_path(args["log_path"])
        if not p.is_file():
            raise ToolError("NOT_FOUND", f"log not found: {p}")
        return p, "log_path"
    if args.get("job_id"):
        job = _mgr().get(args["job_id"])
        if job is None:
            raise ToolError("NOT_FOUND", f"unknown job_id '{args['job_id']}'")
        p = Path(job.get("log_path") or "")
        if not p.is_file():
            raise ToolError("NOT_FOUND", f"no run.log for job {args['job_id']}")
        return p, "job_run_log"
    pd = paths.resolve_project(args.get("project"))
    arts = paths.project_artifacts(pd)
    p = arts.get("pnr_log")
    if p is None or not p.is_file():
        raise ToolError("NOT_FOUND", f"no PnR log found in {pd}")
    return p, "project_latest_pnr_log"


def _h_resources(args):
    lp, src = _resolve_resources_log(args)
    try:
        parsed = report.parse_pnr_resources(str(lp))
    except Exception as e:
        raise ToolError("PARSE_ERROR", f"{type(e).__name__}: {e}")
    pll = parsed.get("pll") or {}
    text = (f"{lp.name}: table_found={parsed.get('table_found')} "
            f"GPLL={pll.get('gpll_used')}/{pll.get('gpll_total')} (free {pll.get('gpll_free')}) "
            f"PPLL={pll.get('ppll_used')}/{pll.get('ppll_total')} "
            f"HSSTLP_PLL={pll.get('hsstlp_pll_used')}/{pll.get('hsstlp_pll_total')}"
            + (f" warnings={len(parsed.get('parse_warnings', []))}" if parsed.get("parse_warnings") else ""))
    return text, {"log_path": str(lp), "log_source": src, "parsed": parsed}


def _resolve_run_for_compare(ref: str, report_arg: Optional[str], label: str) -> dict:
    """Resolve a job_id or report path (or job + explicit report) into a comparable run."""
    if report_arg:
        rp = _resolve_path(report_arg)
        if not rp.is_file():
            raise ToolError("BAD_REQUEST", f"{label}: report not found: {rp}")
        parsed = report.parse_timing_report(str(rp))
        return {"ref": ref, "kind": "report_path", "report_path": str(rp), "timing": parsed,
                "resources": None, "sbit": None}
    if not ref:
        raise ToolError("BAD_REQUEST", f"{label} is required")
    job = _mgr().get(ref)
    if job is not None:
        rp = None
        for k in ("report_copy", "report_path"):
            if job.get(k) and Path(job[k]).is_file():
                rp = Path(job[k]); break
        if rp is None:
            arts = paths.project_artifacts(Path(job["project_dir"]))
            rp = arts.get("report")
        if rp is None or not Path(rp).is_file():
            raise ToolError("NOT_FOUND", f"{label}: no timing report available for job {ref}")
        parsed = report.parse_timing_report(str(rp))
        resources = None
        try:
            lp = Path(job.get("log_path") or "")
            if lp.is_file():
                resources = report.parse_pnr_resources(str(lp))
        except Exception:
            resources = None
        sbit = None
        for k in ("sbit_copy", "sbit_path"):
            if job.get(k) and Path(job[k]).is_file():
                try:
                    sbit = audit.sbit_info(str(job[k]))
                except Exception:
                    sbit = None
                break
        return {"ref": ref, "kind": "job", "job_id": ref, "project_dir": job.get("project_dir"),
                "flow": job.get("flow"), "status": job.get("status"), "report_path": str(rp),
                "timing": parsed, "resources": resources, "sbit": sbit,
                "log_path": job.get("log_path")}
    p = _resolve_path(ref)
    if p.is_file():
        parsed = report.parse_timing_report(str(p))
        return {"ref": ref, "kind": "report_path", "report_path": str(p), "timing": parsed,
                "resources": None, "sbit": None}
    raise ToolError("NOT_FOUND", f"{label}: not a known job_id or report path: {ref}")


def _h_compare_runs(args):
    base_ref = args.get("base") or args.get("base_job")
    new_ref = args.get("new") or args.get("new_job")
    base = _resolve_run_for_compare(base_ref, args.get("base_report") or args.get("base_path"), "base")
    new = _resolve_run_for_compare(new_ref, args.get("new_report") or args.get("new_path"), "new")
    bt = base["timing"]; nt = new["timing"]
    changes: Dict[str, Any] = {"summaries": {}, "resources": {}, "notes": []}
    regressed: List[str] = []
    improved: List[str] = []
    keys = sorted(set((bt.get("summaries") or {}).keys()) | set((nt.get("summaries") or {}).keys()))
    for k in keys:
        brow = (bt.get("summaries") or {}).get(k) or {}
        nrow = (nt.get("summaries") or {}).get(k) or {}
        bf = brow.get("failing_endpoints_sum", 0) or 0
        nf = nrow.get("failing_endpoints_sum", 0) or 0
        bw = brow.get("worst_slack_ns"); nw = nrow.get("worst_slack_ns")
        d = None
        if isinstance(bw, (int, float)) and isinstance(nw, (int, float)):
            d = round(float(nw) - float(bw), 4)
        changes["summaries"][k] = {"base_failing": bf, "new_failing": nf, "base_worst_ns": bw,
                                   "new_worst_ns": nw, "worst_delta_ns": d,
                                   "base_all_met": brow.get("all_met"), "new_all_met": nrow.get("all_met")}
        if nf > bf or (nf > 0 and bf == 0):
            regressed.append(f"{k}: failing endpoints {bf}->{nf}")
        elif nf < bf:
            improved.append(f"{k}: failing endpoints {bf}->{nf}")
        elif nf > 0 and d is not None and d < -1e-9:
            # already failing in both runs and got worse
            regressed.append(f"{k}: failing worst slack {bw}->{nw} ({d})")
        elif d is not None and abs(d) > 1e-9:
            if d > 0:
                improved.append(f"{k}: worst slack {bw}->{nw} (+{d})")
            elif nf == 0 and bf == 0:
                # both pass; a positive-but-smaller slack is informational, not a regression
                changes["notes"].append(f"{k}: worst slack {bw}->{nw} ({d}), both runs met")
    # resources diff
    bres = (base.get("resources") or {}).get("rows") or {}
    nres = (new.get("resources") or {}).get("rows") or {}
    for k in sorted(set(bres) | set(nres)):
        bv = (bres.get(k) or {}).get("used"); nv = (nres.get(k) or {}).get("used")
        if bv != nv:
            changes["resources"][k] = {"base_used": bv, "new_used": nv}
    # sbit compare
    bsb = base.get("sbit") or {}; nsb = new.get("sbit") or {}
    cmp_bit = None
    bp = bsb.get("path"); np_ = nsb.get("path")
    if bp and np_ and Path(bp).is_file() and Path(np_).is_file():
        try:
            # Cap embedded diff ranges; diff_bytes/diff_range_count stay exact.
            cmp_bit = audit.compare_bitstreams(str(bp), str(np_), max_ranges=64)
        except Exception as e:
            changes["notes"].append(f"bitstream compare failed: {e}")
    changes["bitstream"] = {"base": bsb or None, "new": nsb or None, "compare": cmp_bit}
    verdict = "regressed" if regressed else ("improved" if improved else "unchanged")
    obj = {"base": {k: v for k, v in base.items() if k != "timing"},
           "new": {k: v for k, v in new.items() if k != "timing"},
           "base_design_summary": bt.get("design_summary"), "new_design_summary": nt.get("design_summary"),
           "changes": changes, "regressions": regressed, "improvements": improved, "verdict": verdict}
    bds = bt.get("design_summary"); nds = nt.get("design_summary")
    text = f"compare {base['ref']} -> {new['ref']}: verdict={verdict} | base='{bds}' new='{nds}'"
    if regressed:
        text += " | REGRESSIONS: " + "; ".join(regressed[:5])
    if improved:
        text += " | IMPROVEMENTS: " + "; ".join(improved[:5])
    return text, obj


def _h_skew_detail(args):
    rp, src = _resolve_report_path(args)
    parsed = report.parse_timing_report(str(rp))
    clock_pair = args.get("clock_pair") or ""
    parts = [x.strip() for x in clock_pair.replace("->", "→").split("→") if x.strip()] if clock_pair else []
    def match(c: str) -> bool:
        if not parts:
            return True
        s = c.lower()
        return all(p.lower() in s for p in parts)
    out_s = {}
    for corner in ("slow", "fast"):
        rows = []
        for r in ((parsed.get("summaries") or {}).get("skew_" + corner) or {}).get("rows") or []:
            fc = str(r.get("from_clock") or ""); tc = str(r.get("to_clock") or "")
            if match(fc + " " + tc):
                rows.append(r)
        out_s[corner] = rows
    vps = []
    for vp in parsed.get("violated_paths") or []:
        if vp.get("path_class") and "skew" in str(vp.get("path_class", "")).lower():
            if clock_pair and not match(str(vp.get("path_group", "")) + " " + str(vp.get("startpoint", ""))):
                continue
            vps.append(vp)
    # extract clock network lines for violated skew paths (best effort)
    chains = []
    try:
        lines = Path(rp).read_text(encoding="utf-8", errors="replace").splitlines()
        for vp in vps:
            sp = vp.get("startpoint") or ""
            blk = []
            for i, ln in enumerate(lines):
                if ln.strip().startswith("Startpoint") and sp and sp in ln:
                    for j in range(i, min(i + 70, len(lines))):
                        s = lines[j].strip()
                        if any(tok in s for tok in ("CLKOUT", "USCM_", "GPLL_", "net (fanout=", "clock pessimism", "required skew", "actual skew")):
                            blk.append({"line": j + 1, "text": s[:200]})
                        if "Slack (" in s:
                            break
                    break
            if blk:
                chains.append({"startpoint": sp, "lines": blk})
    except Exception:
        pass
    summary = {"slow": out_s.get("slow", []), "fast": out_s.get("fast", [])}
    obj = {"report_path": str(rp), "report_source": src, "clock_pair": clock_pair,
           "summaries": summary, "violated_skew_paths": vps, "clock_chains": chains}
    parts_txt = []
    for corner in ("slow", "fast"):
        for r in out_s[corner]:
            parts_txt.append(f"{corner} {r.get('from_clock')}->{r.get('to_clock')} worst={r.get('worst_slack_ns')} failing={r.get('failing_endpoints')}")
    text = f"skew detail {rp.name}" + ((" | " + "; ".join(parts_txt[:6])) if parts_txt else " | no matching skew rows")
    if vps:
        text += f" | violated_skew_paths={len(vps)}"
    return text, obj


def _h_bitstream_info(args):
    if args.get("sbit_path"):
        p = _resolve_path(args["sbit_path"])
    elif args.get("job_id"):
        job = _mgr().get(args["job_id"])
        if job is None:
            raise ToolError("NOT_FOUND", f"unknown job_id '{args['job_id']}'")
        p = Path(job.get("sbit_copy") or job.get("sbit_path") or "")
        if not p.is_file():
            arts = paths.project_artifacts(Path(job["project_dir"]))
            p = arts.get("sbit")
    else:
        pd = paths.resolve_project(args.get("project"))
        p = paths.project_artifacts(pd).get("sbit")
    if p is None or not Path(p).is_file():
        raise ToolError("NOT_FOUND", f"sbit not found: {p}")
    info = audit.sbit_info(str(p))
    text = f"{Path(p).name}: size={info.get('size')} sha256={info.get('sha256')} mtime={info.get('mtime_iso')}"
    return text, info


def _h_audit(args):
    job = _mgr().get(args.get("job_id")) if args.get("job_id") else None
    if args.get("job_id") and job is None:
        raise ToolError("NOT_FOUND", f"unknown job_id '{args['job_id']}'")
    pd = Path(job["project_dir"]) if job is not None else paths.resolve_project(args.get("project"))
    sbit = args.get("sbit_path")
    if not sbit and job is not None:
        sbit = job.get("sbit_copy") or job.get("sbit_path")
    ref = args.get("reference_sbit")
    try:
        res = audit.audit_project(str(pd), sbit_path=sbit, reference_sbit=ref)
    except Exception as e:
        raise ToolError("AUDIT_ERROR", f"{type(e).__name__}: {e}")
    text = f"audit {pd.name}: status={res.get('status')} sbit={Path(str(res.get('sbit', {}).get('path', ''))).name if isinstance(res.get('sbit'), dict) else res.get('sbit')}"
    if res.get("comparison"):
        c = res["comparison"]
        text += f" | vs_ref: identical={c.get('identical')} header_only={c.get('header_only')} diff_bytes={c.get('diff_bytes')}"
    return text, res


# ---------------------------------------------------------------------------
# tool definitions
# ---------------------------------------------------------------------------
_TOOLS: List[dict] = [
    {"name": "pdsflow_health", "description": "pdsflow health: pds_shell path/size, jobs dir, running pds_shell PIDs, active job.",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "pdsflow_list_projects", "description": "List PDS projects under the SoC project with latest report/sbit/log timestamps.",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "pdsflow_project_info", "description": "Project info: pds file(s), latest report/sbit/pnr log and recent jobs.",
     "inputSchema": {"type": "object", "properties": {"project": {"type": "string", "description": "Project dir, .pds path, or short name (default soc_top)."}}}},
    {"name": "pdsflow_status", "description": "If job_id is given: job snapshot. Else project status: stage log mtimes, artifacts, active jobs.",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "project": {"type": "string"}}}},
    {"name": "pdsflow_build_start", "description": "Start a controlled PDS build (flow 'synthesize' or 'pnr'; pnr runs compile..bitstream, ~25 min). Blocks until terminal by default; wait=false returns job_id.",
     "inputSchema": {"type": "object", "properties": {
         "project": {"type": "string"}, "flow": {"type": "string", "enum": ["synthesize", "pnr"], "default": "pnr"},
         "wait": {"type": "boolean", "default": True},
         "timeout_s": {"type": "number", "description": "Max server wait seconds (<=3600)."},
         "build_timeout_s": {"type": "number", "description": "Max build seconds before kill (defaults: synthesize 1500, pnr 2700)."}},
         "additionalProperties": False}},
    {"name": "pdsflow_wait", "description": "Event-driven wait for a pdsflow job to reach a terminal state or timeout.",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "timeout_s": {"type": "number", "default": 240}}, "required": ["job_id"], "additionalProperties": False}},
    {"name": "pdsflow_log", "description": "Return the tail of a pdsflow job's PDS run.log.",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "max_bytes": {"type": "integer", "default": 8192}}, "required": ["job_id"], "additionalProperties": False}},
    {"name": "pdsflow_cancel", "description": "Cancel a queued/running pdsflow job (kills only the process tree owned by the job; PDS DB may be left unclean).",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}}, "required": ["job_id"], "additionalProperties": False}},
    {"name": "pdsflow_list_jobs", "description": "List recent pdsflow jobs (newest first).",
     "inputSchema": {"type": "object", "properties": {"limit": {"type": "integer", "default": 20}}, "additionalProperties": False}},
    {"name": "pdsflow_timing_summary", "description": "Parse a timing report (.rtr): Design Summary, Setup/Hold/Recovery/Removal/MPW/Skew (slow/fast) WNS/TNS/failing endpoints, violating paths.",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "report_path": {"type": "string"}, "project": {"type": "string"}}, "additionalProperties": False}},
    {"name": "pdsflow_resources", "description": "Parse final PnR resource table: CLMA/FF/LUT/DRM/APM/IO/GPLL/PPLL/HSSTLP (used/total/pct and free PLLs).",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "log_path": {"type": "string"}, "project": {"type": "string"}}, "additionalProperties": False}},
    {"name": "pdsflow_compare_runs", "description": "Compare two runs (each a pdsflow job_id or a timing report path): failing endpoints/worst slack per summary, resources, sbit SHA/payload; verdict improved/regressed/unchanged.",
     "inputSchema": {"type": "object", "properties": {"base": {"type": "string", "description": "job_id or timing report path"}, "new": {"type": "string", "description": "job_id or timing report path"}, "base_job": {"type": "string"}, "new_job": {"type": "string"}, "base_report": {"type": "string"}, "new_report": {"type": "string"}}, "additionalProperties": False}},
    {"name": "pdsflow_skew_detail", "description": "Skew Summary detail for a clock pair (Required/Actual/Slack slow+fast, violated skew paths, clock network lines).",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "report_path": {"type": "string"}, "project": {"type": "string"}, "clock_pair": {"type": "string", "description": "e.g. 'soc_pix_clk148m5->soc_tmds_clk742m5'"}}, "additionalProperties": False}},
    {"name": "pdsflow_bitstream_info", "description": "sbit size / SHA-256 / mtime for a project, job, or explicit sbit path.",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "project": {"type": "string"}, "sbit_path": {"type": "string"}}, "additionalProperties": False}},
    {"name": "pdsflow_audit", "description": "Audit bitstream/RTL freshness: source mtime vs sbit, stage log mtimes, sbit header-only vs payload change; status fresh/header_only/content_changed/stale_source/failed.",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}, "project": {"type": "string"}, "reference_sbit": {"type": "string"}, "sbit_path": {"type": "string"}}, "additionalProperties": False}},
]

_HANDLERS = {
    "pdsflow_health": _h_health, "pdsflow_list_projects": _h_list_projects,
    "pdsflow_project_info": _h_project_info, "pdsflow_status": _h_status,
    "pdsflow_build_start": _h_build_start, "pdsflow_wait": _h_wait, "pdsflow_log": _h_log,
    "pdsflow_cancel": _h_cancel, "pdsflow_list_jobs": _h_jobs,
    "pdsflow_timing_summary": _h_timing_summary, "pdsflow_resources": _h_resources,
    "pdsflow_compare_runs": _h_compare_runs, "pdsflow_skew_detail": _h_skew_detail,
    "pdsflow_bitstream_info": _h_bitstream_info, "pdsflow_audit": _h_audit,
}


# ---------------------------------------------------------------------------
# JSON-RPC over stdio
# ---------------------------------------------------------------------------
def _send(obj) -> None:
    data = json.dumps(obj, ensure_ascii=False).encode("utf-8")
    sys.stdout.buffer.write(data + b"\n")
    sys.stdout.buffer.flush()


def _call_tool(name: str, args: dict) -> dict:
    if name not in _HANDLERS:
        return {"content": [{"type": "text", "text": f"ERROR [UNKNOWN_TOOL]: {name}"}],
                "structuredContent": {"error": {"code": "UNKNOWN_TOOL", "message": name}}, "isError": True}
    try:
        text, structured = _HANDLERS[name](args or {})
        return {"content": [{"type": "text", "text": text}], "structuredContent": structured, "isError": False}
    except ToolError as e:
        return {"content": [{"type": "text", "text": f"ERROR [{e.code}]: {e.message}"}],
                "structuredContent": {"error": {"code": e.code, "message": e.message}}, "isError": True}
    except KeyError as e:
        return {"content": [{"type": "text", "text": f"ERROR [NOT_FOUND]: {e}"}],
                "structuredContent": {"error": {"code": "NOT_FOUND", "message": str(e)}}, "isError": True}
    except Exception as e:
        tb = traceback.format_exc()[-2000:]
        return {"content": [{"type": "text", "text": f"ERROR [INTERNAL]: {type(e).__name__}: {e}"}],
                "structuredContent": {"error": {"code": "INTERNAL", "message": str(e)}, "trace": tb},
                "isError": True}


def _handle(msg: dict):
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}
    is_notification = ("id" not in msg)
    try:
        if method == "initialize":
            pv = params.get("protocolVersion")
            result = {"protocolVersion": pv or "2025-06-18",
                      "capabilities": {"tools": {"listChanged": False}},
                      "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
                      "instructions": INSTRUCTIONS}
        elif method == "tools/list":
            result = {"tools": _TOOLS}
        elif method == "tools/call":
            result = _call_tool(params.get("name"), params.get("arguments") or {})
        elif method == "ping":
            result = {}
        elif method == "resources/list":
            result = {"resources": []}
        elif method == "prompts/list":
            result = {"prompts": []}
        else:
            if is_notification:
                return None
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"Method not found: {method}"}}
    except Exception as e:
        if is_notification:
            return None
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": f"{type(e).__name__}: {e}"}}
    if is_notification:
        return None
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    for raw in sys.stdin.buffer:
        line = raw.strip()
        if not line:
            continue
        try:
            msg = json.loads(line.decode("utf-8", errors="replace"))
        except Exception:
            try:
                _send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
            except Exception:
                pass
            continue
        msgs = msg if isinstance(msg, list) else [msg]
        for m in msgs:
            if not isinstance(m, dict):
                continue
            resp = _handle(m)
            if resp is not None:
                _send(resp)
    return 0


if __name__ == "__main__":
    try:
        rc = main()
    except KeyboardInterrupt:
        rc = 0
    sys.exit(rc)
