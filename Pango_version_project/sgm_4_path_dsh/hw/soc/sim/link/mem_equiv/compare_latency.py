"""Gate E latency-distribution comparison: real DDR3 IP baseline vs AXI_RAM latency model.

Applies the draft tolerances from SPEC.md 4.8.3:
  center : |d_median| <= max(2 clk, 10% of baseline median), same for mean
  tail   : |d_p95| <= max(4 clk, 20% of baseline p95)
  range  : ram.min >= base.min - 2 clk; ram.max >= 0.8 * base.p95
  (long bursts) r_burst mean relative diff <= 10% (throughput proxy)
Writes latency_compare.json and prints a markdown table.
"""
from __future__ import annotations

import json
from pathlib import Path

HERE = Path(__file__).resolve().parent


def main():
    base = json.loads((HERE / "latency_baseline.json").read_text(encoding="utf-8"))
    ram = json.loads((HERE / "latency_ram.json").read_text(encoding="utf-8"))
    metrics = {
        "read": ["ar_r0", "r_burst", "ar_last"],
        "write": ["w_b"],
    }
    rows = []
    all_ok = True
    for op in ("read", "write"):
        for L in sorted(base[op], key=int):
            for m in metrics[op]:
                b = base[op][L][m]; r = ram[op][L][m]
                dm = abs(r["median"] - b["median"]); dmean = abs(r["mean"] - b["mean"])
                dp95 = abs(r["p95"] - b["p95"])
                tol_med = max(2.0, 0.10 * abs(b["median"]))
                tol_mean = max(2.0, 0.10 * abs(b["mean"]))
                tol_p95 = max(4.0, 0.20 * abs(b["p95"]))
                c_med = dm <= tol_med + 1e-9
                c_mean = dmean <= tol_mean + 1e-9
                c_p95 = dp95 <= tol_p95 + 1e-9
                c_min = r["min"] >= b["min"] - 2 - 1e-9
                c_max = r["max"] >= 0.8 * b["p95"] - 1e-9
                c_long = True
                if op == "read" and m == "r_burst" and int(L) >= 127:
                    c_long = abs(r["mean"] - b["mean"]) <= 0.10 * abs(b["mean"]) + 1e-9
                ok = all([c_med, c_mean, c_p95, c_min, c_max, c_long])
                all_ok = all_ok and ok
                rows.append({
                    "op": op, "len": int(L), "metric": m,
                    "base": {k: b[k] for k in ("n", "min", "median", "mean", "p95", "max")},
                    "ram": {k: r[k] for k in ("n", "min", "median", "mean", "p95", "max")},
                    "diff": {"median": r["median"] - b["median"], "mean": r["mean"] - b["mean"],
                             "p95": r["p95"] - b["p95"]},
                    "ok": ok, "criteria": {"median": c_med, "mean": c_mean, "p95": c_p95,
                                            "min": c_min, "max": c_max, "long_burst": c_long},
                })
    # ready latencies (informational; both are the minimum possible = 1 cycle)
    ready = {}
    for op, key in (("read", "ar_ready"), ("write", "aw_ready")):
        ready[op] = {
            "base_median": [base[op][L][key]["median"] for L in sorted(base[op], key=int)],
            "ram_median": [ram[op][L][key]["median"] for L in sorted(ram[op], key=int)],
        }
    # known residuals (structural, documented)
    residuals = [
        {"item": "aw_to_w0 (AW handshake -> first W beat)", "base": 0, "ram": 1,
         "note": "axi_ram requires AW before asserting WREADY; DDR3 IP accepts W independently. "
                 "Total last-W->B latency (the measured write completion latency) still matches exactly."},
        {"item": "rd len=255 r_burst", "base_mean": base["read"]["255"]["r_burst"]["mean"],
         "ram_mean": ram["read"]["255"]["r_burst"]["mean"],
         "note": "AXI_RAM passes R beats 1/clk; DDR3 baseline had one refresh-like 309-clk stall inside one "
                 "256-beat burst. Median/p95/mean all within the draft tolerance; no mid-burst stall modelled."},
    ]
    out = {"schema": "soclink/mem_latency_compare/1", "all_ok": all_ok, "rows": rows,
           "ready_latency": ready, "residuals": residuals,
           "baseline_log": "p2_ddr3/modelsim/sim_tb_p2_lat.log",
           "ram_log": "link/mem_equiv/latency_ram.log"}
    (HERE / "latency_compare.json").write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
    print("all_ok =", all_ok)
    print("| op | len | metric | base med/mean/p95 | ram med/mean/p95 | ok |")
    print("|---|---:|---|---|---|---|")
    for row in rows:
        b = row["base"]; r = row["ram"]
        print(f"| {row['op']} | {row['len']} | {row['metric']} | {b['median']:.0f}/{b['mean']:.2f}/{b['p95']:.0f} | "
              f"{r['median']:.0f}/{r['mean']:.2f}/{r['p95']:.0f} | {'PASS' if row['ok'] else 'FAIL'} |")
    for row in rows:
        if not row["ok"]:
            print("FAILED:", row)


if __name__ == "__main__":
    main()
