"""Analyze ModelSim LAT lines from tb_p2_ddr3_lat.sv -> per-class latency stats.

Usage: python analyze_latency.py <sim_tb_p2_lat.log> [-o latency_baseline.json]
"""
from __future__ import annotations

import json
import re
import statistics
import sys
from collections import defaultdict
from pathlib import Path

RE_WR = re.compile(
    r"^LAT wr len=(\d+) idx=(\d+) addr=([0-9a-fA-F]+) c_req=(-?\d+) c_aw=(-?\d+) c_w0=(-?\d+) "
    r"c_wl=(-?\d+) c_b=(-?\d+) to=(\d+)")
RE_RD = re.compile(
    r"^LAT rd len=(\d+) idx=(\d+) addr=([0-9a-fA-F]+) c_req=(-?\d+) c_ar=(-?\d+) c_r0=(-?\d+) "
    r"c_rl=(-?\d+) beats=(\d+) mism=(\d+) to=(\d+)")


def stats(vals):
    if not vals:
        return None
    v = sorted(float(x) for x in vals)
    n = len(v)

    def pct(p):
        # nearest-rank percentile
        k = max(0, min(n - 1, int(round((p / 100.0) * (n - 1)))))
        return v[k]
    return {"n": n, "min": min(v), "p05": pct(5), "median": statistics.median(v),
            "mean": sum(v) / n, "p95": pct(95), "max": max(v),
            "samples": [int(x) if float(x).is_integer() else x for x in v]}


def main():
    log = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 and not sys.argv[2].startswith("-") else log.parent / "latency_baseline.json"
    wr = defaultdict(list)
    rd = defaultdict(list)
    bad = []
    for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if s.startswith("#"):
            s = s[1:].strip()
        m = RE_WR.match(s)
        if m:
            L = int(m.group(1)); i = int(m.group(2)); c_req, c_aw, c_w0, c_wl, c_b = map(int, m.groups()[3:8]); to = int(m.group(9))
            if to:
                bad.append(s)
                continue
            wr[L].append({
                "idx": i, "addr": m.group(3),
                "aw_ready": c_aw - c_req,
                "w0_from_req": c_w0 - c_req,
                "aw_to_w0": c_w0 - c_aw,
                "w_b": c_b - c_wl,
                "aw_to_b": c_b - c_aw,
                "raw": {"c_req": c_req, "c_aw": c_aw, "c_w0": c_w0, "c_wl": c_wl, "c_b": c_b},
            })
            continue
        m = RE_RD.match(s)
        if m:
            L = int(m.group(1)); i = int(m.group(2)); c_req, c_ar, c_r0, c_rl = map(int, m.groups()[3:7]); beats = int(m.group(8)); mism = int(m.group(9)); to = int(m.group(10))
            if to or mism:
                bad.append(s)
                continue
            d = {
                "idx": i, "addr": m.group(3), "beats": beats, "mism": mism,
                "ar_ready": c_ar - c_req,
                "ar_r0": c_r0 - c_ar,
                "r_burst": c_rl - c_r0,
                "ar_last": c_rl - c_ar,
                "raw": {"c_req": c_req, "c_ar": c_ar, "c_r0": c_r0, "c_rl": c_rl},
            }
            if L > 0:
                d["r_beat_avg"] = (c_rl - c_r0) / float(L)
            rd[L].append(d)
            continue

    res = {"schema": "soclink/mem_latency_baseline/1", "source_log": log.name,
           "cycles_unit": "core_clk (125 MHz, 8 ns)", "bad_lines": len(bad),
           "write": {}, "read": {}}
    for L in sorted(wr):
        rows = wr[L]
        res["write"][str(L)] = {
            "n": len(rows),
            "aw_ready": stats([r["aw_ready"] for r in rows]),
            "aw_to_w0": stats([r["aw_to_w0"] for r in rows]),
            "w_b": stats([r["w_b"] for r in rows]),
            "aw_to_b": stats([r["aw_to_b"] for r in rows]),
            "rows": rows,
        }
    for L in sorted(rd):
        rows = rd[L]
        entry = {
            "n": len(rows),
            "ar_ready": stats([r["ar_ready"] for r in rows]),
            "ar_r0": stats([r["ar_r0"] for r in rows]),
            "r_burst": stats([r["r_burst"] for r in rows]),
            "ar_last": stats([r["ar_last"] for r in rows]),
            "rows": rows,
        }
        if L > 0:
            entry["r_beat_avg"] = stats([r["r_beat_avg"] for r in rows])
        res["read"][str(L)] = entry

    out.write_text(json.dumps(res, ensure_ascii=False, indent=1), encoding="utf-8")
    print("wrote", out)
    print("write classes:", {k: v["n"] for k, v in res["write"].items()})
    print("read classes :", {k: v["n"] for k, v in res["read"].items()})
    for L, e in res["read"].items():
        print(f"rd len={L}: n={e['n']} ar_r0 med={e['ar_r0']['median']} mean={e['ar_r0']['mean']:.2f} p95={e['ar_r0']['p95']} min={e['ar_r0']['min']} max={e['ar_r0']['max']} r_burst med={e['r_burst']['median']}")
    for L, e in res["write"].items():
        print(f"wr len={L}: n={e['n']} w_b med={e['w_b']['median']} mean={e['w_b']['mean']:.2f} p95={e['w_b']['p95']} min={e['w_b']['min']} max={e['w_b']['max']} aw_ready med={e['aw_ready']['median']}")


if __name__ == "__main__":
    main()
