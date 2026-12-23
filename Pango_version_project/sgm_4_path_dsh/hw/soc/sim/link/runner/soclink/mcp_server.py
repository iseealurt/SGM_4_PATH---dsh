"""soclink MCP server — minimal JSON-RPC 2.0 over stdio (newline-delimited).

Registered in DSH through @deepseek-ai/dsh-mcp-client (serverName=soclink) as a
config-only bundle: <link>/harness_bundle/cordis.patch.yml. Tools appear as
mcp__soclink__link_run, mcp__soclink__link_wait, ... .

M0a: link_run(scenario="boot_check") runs the Verilator boot_check and blocks inside the
server (or returns running after a timeout); no shell sleep / polling needed.
"""
from __future__ import annotations

import json
import sys
import time
import traceback

from . import __version__, build, paths, scenario
from .jobs import TERMINAL, JobManager

SERVER_NAME = "soclink"
SERVER_VERSION = __version__

INSTRUCTIONS = (
    "SoC Link Bench (soclink) MCP server for the SoC camera->HDMI data-link verification. "
    "Use link_list_scenarios to discover scenarios and link_run(scenario=...) to start one. "
    "link_run blocks inside the server until the simulation finishes (or returns a job_id with "
    "status 'running' if its wait timeout elapses; then call link_wait). Never use shell sleep "
    "or polling loops. Check link_result / link_log for details. Memory model: AXI_RAM; "
    "Gate E (DDR3 IP equivalence, including latency distribution) is pending until "
    "MEM_EQUIVALENCE.md exists - conclusions are about the AXI_RAM model only."
)

_manager: JobManager | None = None


def _mgr() -> JobManager:
    global _manager
    if _manager is None:
        _manager = JobManager()
    return _manager


class ToolError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


# ---------------------------------------------------------------------------
# tool definitions
# ---------------------------------------------------------------------------
_TOOLS: list[dict] = [
    {"name": "link_health", "description": "Report SoC Link Bench health (root paths, Verilator/WSL availability, active job).",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "link_list_profiles", "description": "List DUT simulation profiles and whether the current build is cached.",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "link_list_scenarios", "description": "List available Link Bench scenarios (name, description, profile, kind).",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "link_run", "description": "Start a Link Bench scenario. By default blocks inside the server until the run is terminal or the wait timeout elapses; returns a job_id and status.",
     "inputSchema": {"type": "object", "properties": {
         "scenario": {"type": "string", "description": "Scenario name from link_list_scenarios (e.g. boot_check)."},
         "wait": {"type": "boolean", "default": True, "description": "true (default): block server-side until terminal or timeout; false: return job_id immediately."},
         "timeout_s": {"type": "number", "description": "Maximum seconds this call waits for the job (job continues if exceeded). Defaults to the scenario max_wall_s."}
     }, "required": ["scenario"], "additionalProperties": False}},
    {"name": "link_wait", "description": "Wait server-side for an existing job to reach a terminal state or the timeout; returns status. Event-driven, not a shell sleep.",
     "inputSchema": {"type": "object", "properties": {
         "job_id": {"type": "string"},
         "timeout_s": {"type": "number", "default": 240, "description": "Max seconds to wait (<=3600)."}
     }, "required": ["job_id"], "additionalProperties": False}},
    {"name": "link_status", "description": "Non-blocking snapshot of a job (status, stage, timing, summary).",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}}, "required": ["job_id"], "additionalProperties": False}},
    {"name": "link_result", "description": "Return the structured result of a job (summary or full). If the job is still running, returns its status.",
     "inputSchema": {"type": "object", "properties": {
         "job_id": {"type": "string"},
         "detail": {"type": "string", "enum": ["summary", "full"], "default": "summary"}
     }, "required": ["job_id"], "additionalProperties": False}},
    {"name": "link_log", "description": "Return the tail of the simulation log of a job (bounded).",
     "inputSchema": {"type": "object", "properties": {
         "job_id": {"type": "string"},
         "max_bytes": {"type": "integer", "default": 8192, "minimum": 256, "maximum": 65536}
     }, "required": ["job_id"], "additionalProperties": False}},
    {"name": "link_cancel", "description": "Cancel a queued or running job (idempotent; terminal jobs are returned unchanged).",
     "inputSchema": {"type": "object", "properties": {"job_id": {"type": "string"}}, "required": ["job_id"], "additionalProperties": False}},
    {"name": "link_list_jobs", "description": "List recent jobs (newest first).",
     "inputSchema": {"type": "object", "properties": {"limit": {"type": "integer", "default": 20, "minimum": 1, "maximum": 100}}, "additionalProperties": False}},
]


# ---------------------------------------------------------------------------
# handlers: return (text, structured dict)
# ---------------------------------------------------------------------------
def _snapshot_text(s: dict) -> str:
    if s.get("status") in TERMINAL or s.get("terminal"):
        return f"{s.get('verdict', s.get('status'))} job={s['job_id']} scenario={s.get('scenario')} — {s.get('summary','')}"
    return f"job={s['job_id']} scenario={s.get('scenario')} status={s.get('status')} stage={s.get('stage')}"


def _h_health(args):
    root = paths.link_root()
    wsl_ok, verilator = False, None
    try:
        from . import wsl as _wsl
        cp = _wsl.run_wsl(["verilator", "--version"], timeout=30)
        if cp.returncode == 0:
            wsl_ok = True
            verilator = (cp.stdout or "").strip().splitlines()[0] if cp.stdout else ""
    except Exception:
        pass
    try:
        h = build.source_hash()[:12]
    except Exception:
        h = None
    active = None
    for j in _mgr().list_jobs(50):
        if j.get("status") not in TERMINAL:
            active = j.get("job_id")
            break
    obj = {"ok": True, "server_version": SERVER_VERSION, "schema": "soclink/result/1",
           "root": str(root), "wsl_ok": wsl_ok, "verilator": verilator,
           "source_hash": h, "active_job": active}
    text = f"soclink {SERVER_VERSION}: root={root} wsl_ok={wsl_ok} verilator={verilator} hash={h}"
    return text, obj


def _h_profiles(args):
    root = paths.link_root()
    try:
        h = build.source_hash()
    except Exception:
        h = ""
    built = False
    try:
        from . import wsl as _wsl
        cp = _wsl.run_wsl(["bash", "-c", f"test -x '{build.BUILD_ROOT}/{h[:12]}/obj/Vtb_soc_link' && echo OK"], timeout=30)
        built = cp.returncode == 0 and "OK" in (cp.stdout or "")
    except Exception:
        pass
    obj = [{"name": "raw_axiram", "description": "v1 basic data link: real soc_top + hwsim (AXI_RAM memory, idle SGM stub); boot_check scenario",
            "built": built, "source_hash": h[:12]}]
    return f"profiles: raw_axiram (built={built})", {"profiles": obj}


def _h_scenarios(args):
    items = [scenario.summary(d) for d in scenario.load_all()]
    return f"scenarios: {', '.join(i['name'] for i in items) or '(none)'}", {"scenarios": items}


def _clamp_timeout(v, default, maximum=3600.0):
    try:
        v = float(v)
    except Exception:
        v = float(default)
    if v <= 0:
        v = float(default)
    return max(1.0, min(v, maximum))


def _h_run(args):
    name = args.get("scenario")
    if not name:
        raise ToolError("BAD_REQUEST", "scenario is required")
    try:
        scen = scenario.load(name)
    except scenario.ScenarioError as e:
        raise ToolError("BAD_REQUEST", str(e))
    wait = bool(args.get("wait", True))
    if wait:
        default_to = (scen.get("limits") or {}).get("max_wall_s", 600) + 30
        to = _clamp_timeout(args["timeout_s"], default_to) if args.get("timeout_s") is not None else _clamp_timeout(default_to, default_to)
    else:
        to = None
    try:
        job = _mgr().submit(scen)
    except ValueError as e:
        raise ToolError("BAD_REQUEST", str(e))
    jid = job["job_id"]
    if not wait:
        snap = _mgr().snapshot(jid)
        return _snapshot_text(snap), snap
    snap = _mgr().wait(jid, to)
    return _snapshot_text(snap), snap


def _h_wait(args):
    jid = args.get("job_id")
    if not jid:
        raise ToolError("BAD_REQUEST", "job_id is required")
    to = _clamp_timeout(args.get("timeout_s", 240), 240)
    try:
        snap = _mgr().wait(jid, to)
    except KeyError as e:
        raise ToolError("NOT_FOUND", str(e))
    return _snapshot_text(snap), snap


def _h_status(args):
    jid = args.get("job_id")
    try:
        snap = _mgr().snapshot(jid)
    except KeyError as e:
        raise ToolError("NOT_FOUND", str(e))
    return _snapshot_text(snap), snap


def _h_result(args):
    jid = args.get("job_id")
    job = _mgr().get(jid) if jid else None
    if job is None:
        raise ToolError("NOT_FOUND", f"unknown job_id '{jid}'")
    res = job.get("result")
    if res is None:
        snap = _mgr().snapshot(jid)
        return f"job {jid} is {snap.get('status')} (no result yet)", {"job_id": jid, "available": False, "status": snap.get("status")}
    detail = args.get("detail", "summary")
    if detail == "full":
        obj = dict(res)
    else:
        obj = {k: res.get(k) for k in ("schema", "job_id", "scenario", "profile", "status", "verdict",
                                       "summary", "mem", "build", "sim", "checks", "warnings", "fail_class", "error")}
        obj = {k: v for k, v in obj.items() if v is not None}
    text = f"{obj.get('verdict')}: {obj.get('summary','')}"
    return text, obj


def _h_log(args):
    jid = args.get("job_id")
    job = _mgr().get(jid) if jid else None
    if job is None:
        raise ToolError("NOT_FOUND", f"unknown job_id '{jid}'")
    p = _mgr().jobs_dir / jid / "sim.log"
    if not p.is_file():
        return f"no sim.log yet for {jid}", {"job_id": jid, "text": "", "truncated": False, "path": str(p)}
    n = int(args.get("max_bytes", 8192) or 8192)
    n = max(256, min(n, 65536))
    data = p.read_bytes()
    truncated = len(data) > n
    tail = data[-n:].decode("utf-8", errors="replace")
    return tail, {"job_id": jid, "text": tail, "truncated": truncated, "path": str(p)}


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
    lines = [f"{j['job_id']} {j.get('scenario')} {j.get('status')} {j.get('verdict') or ''}" for j in js]
    return ("\n".join(lines) if lines else "(no jobs)"), {"jobs": js}


_HANDLERS = {
    "link_health": _h_health, "link_list_profiles": _h_profiles, "link_list_scenarios": _h_scenarios,
    "link_run": _h_run, "link_wait": _h_wait, "link_status": _h_status, "link_result": _h_result,
    "link_log": _h_log, "link_cancel": _h_cancel, "link_list_jobs": _h_jobs,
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
    except Exception as e:
        tb = traceback.format_exc()[-2000:]
        return {"content": [{"type": "text", "text": f"ERROR [INTERNAL]: {type(e).__name__}: {e}"}],
                "structuredContent": {"error": {"code": "INTERNAL", "message": str(e)}, "trace": tb},
                "isError": True}


def _handle(msg: dict) -> dict | None:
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
    except Exception as e:  # protocol-level error
        if is_notification:
            return None
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": f"{type(e).__name__}: {e}"}}
    if is_notification:
        return None
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def main() -> int:
    # make sure protocol traffic is the only thing on stdout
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
        if isinstance(msg, list):
            msgs = msg
        else:
            msgs = [msg]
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
