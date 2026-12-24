"""Spawn pdsflow MCP server over stdio and call offline tools (no PDS build)."""
from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

PKG = Path(__file__).resolve().parent
TOOLS = PKG.parent
SGM = TOOLS.parents[2]  # hw/soc/tools -> hw/soc -> hw -> sgm_4_path_dsh? verify below
# PKG.parent = tools; parents: [0]=tools, [1]=soc, [2]=hw, [3]=sgm_4_path_dsh
SGM = PKG.parents[3]
BUILD = SGM / "hw" / "soc" / "build" / "soc_top"


def main() -> int:
    py = sys.executable
    env = dict(os.environ)
    env["PYTHONPATH"] = str(TOOLS) + os.pathsep + env.get("PYTHONPATH", "")
    env["PDSFLOW_SGM_ROOT"] = str(SGM)
    env["PYTHONIOENCODING"] = "utf-8"
    p = subprocess.Popen([py, "-u", "-m", "pdsflow.mcp_server"], cwd=str(TOOLS),
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    mid = [0]

    def rpc(method, params=None):
        mid[0] += 1
        msg = {"jsonrpc": "2.0", "id": mid[0], "method": method}
        if params is not None:
            msg["params"] = params
        p.stdin.write((json.dumps(msg) + "\n").encode("utf-8"))
        p.stdin.flush()
        line = p.stdout.readline()
        if not line:
            raise RuntimeError("server closed; stderr=" + p.stderr.read().decode("utf-8", "replace"))
        return json.loads(line.decode("utf-8"))

    fails = []

    def check(name, cond, detail=""):
        print(("PASS " if cond else "FAIL ") + name + ((" :: " + str(detail)[:240]) if detail and not cond else ""))
        if not cond:
            fails.append(name)

    init = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "selftest", "version": "0"}})
    check("initialize", init.get("result", {}).get("serverInfo", {}).get("name") == "pdsflow", init)
    tl = rpc("tools/list", {})
    names = [t["name"] for t in tl.get("result", {}).get("tools", [])]
    check("tools/list count", len(names) == 15, names)
    check("tools/list includes audit", "pdsflow_audit" in names and "pdsflow_build_start" in names, names)

    def call(name, args=None):
        r = rpc("tools/call", {"name": name, "arguments": args or {}})
        res = r.get("result") or {}
        sc = res.get("structuredContent") or {}
        if res.get("isError"):
            return None, res, sc
        return res.get("content", [{}])[0].get("text", ""), res, sc

    t, r, sc = call("pdsflow_health")
    check("health", t is not None and sc.get("ok") is True and "pds_shell_exists" in sc, r)
    t, r, sc = call("pdsflow_list_projects")
    check("list_projects", t is not None and any("soc_top" in x.get("name", "") for x in (sc.get("projects") or [])), r)
    t, r, sc = call("pdsflow_status", {"project": "soc_top"})
    check("status project", t is not None and "project" in sc, r)

    rpt4 = str(BUILD / "report_timing_v0p15_clk4.rtr")
    t, r, sc = call("pdsflow_timing_summary", {"report_path": rpt4})
    ok = t is not None and sc.get("parsed", {}).get("design_summary", "").find("All Constraints Met") >= 0 and sc.get("parsed", {}).get("violated_paths") == []
    check("timing_summary v0.15-clk4", ok, t)
    t, r, sc = call("pdsflow_timing_summary", {"report_path": str(BUILD / "report_timing_v0p13.rtr")})
    parsed = sc.get("parsed") or {}
    ok = t is not None and "Some Constraints Violated" in parsed.get("design_summary", "") and len(parsed.get("violated_paths") or []) > 0
    check("timing_summary v0.13 violation", ok, t)

    t, r, sc = call("pdsflow_resources", {"log_path": str(BUILD / "pds2025_pnr_v0p15_clk4.log")})
    pll = (sc.get("parsed") or {}).get("pll") or {}
    check("resources GPLL 4/10", t is not None and pll.get("gpll_used") == 4 and pll.get("gpll_total") == 10, (t, pll))
    t, r, sc = call("pdsflow_skew_detail", {"report_path": str(BUILD / "report_timing_v0p15_clk4.rtr"), "clock_pair": "soc_pix_clk148m5->soc_tmds_clk742m5"})
    check("skew_detail", t is not None and len((sc.get("summaries") or {}).get("slow") or []) > 0, (t, sc.get("summaries")))

    t, r, sc = call("pdsflow_compare_runs", {"base": str(BUILD / "report_timing_v0p13.rtr"), "new": rpt4})
    check("compare_runs path", t is not None and sc.get("verdict") == "improved", (t, sc.get("verdict")))
    t, r, sc = call("pdsflow_bitstream_info", {"sbit_path": str(BUILD / "soc_top_v0p15_clk4.sbit")})
    check("bitstream_info", t is not None and str(sc.get("sha256", "")).upper().startswith("C1C7C98C"), t)
    t, r, sc = call("pdsflow_audit", {"project": "soc_top", "reference_sbit": str(BUILD / "soc_top_v0p13.sbit")})
    check("audit", t is not None and sc.get("status") in ("fresh", "header_only", "content_changed", "stale_source", "failed"), (t, sc.get("status")))
    p.stdin.close()
    try:
        p.wait(timeout=10)
    except Exception:
        p.kill()
    print("RESULT:", "PASS" if not fails else "FAIL " + ",".join(fails))
    return 0 if not fails else 1


if __name__ == "__main__":
    sys.exit(main())
