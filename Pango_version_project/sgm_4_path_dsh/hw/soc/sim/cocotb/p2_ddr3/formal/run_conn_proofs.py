#!/usr/bin/env python3
"""Run Yosys SAT proofs for the plaintext ddr3_std.v wrapper connection properties.

Scope: ONLY wrapper connectivity (ports <-> submodule ports, tie-offs, clocks)
with `ips2l_mcdq_wrapper_v1_9` and `ddr3_std_ddrphy_top` replaced by
unconstrained stubs.  This says NOTHING about the AXI behaviour inside the
encrypted mcdq controller.  Requires a previously elaborated RTLIL file
(see elab.ys: read_verilog -formal -sv -> hierarchy -> proc -> async2sync ->
dffunmap -> flatten -> write_rtlil elab3.il).

Each property is `<lhs> <rhs>` (signal names or 1'b0/1'b1/32'h... constants)
from conn_props.txt.  `yosys sat -seq 1 -prove lhs rhs -verify` must print
"SAT proof finished - no model found: SUCCESS!" and exit 0.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
import time
from pathlib import Path


def norm_const(tok: str) -> str:
    if tok == "1'b1":
        return "1"
    if tok == "1'b0":
        return "0"
    m = re.match(r"^\d+'h([0-9a-fA-F]+)$", tok)
    if m:
        return str(int(m.group(1), 16))
    return tok


def read_pairs(path: Path):
    pairs = []
    for ln in path.read_text(encoding="utf-8").splitlines():
        s = ln.strip()
        if not s or s.startswith("#"):
            continue
        a, b = s.split()
        pairs.append((a, b))
    return pairs


def prove(il: Path, a: str, b: str, tag: str):
    ys_file = il.parent / f"_{tag}.ys"
    ys_file.write_text(
        f"read_rtlil {il}\n"
        f"sat -seq 1 -prove {norm_const(a)} {norm_const(b)} -verify\n",
        encoding="utf-8",
    )
    t0 = time.time()
    r = subprocess.run(["yosys", "-s", str(ys_file)], capture_output=True, text=True, timeout=600)
    txt = r.stdout + "\n" + r.stderr
    ok = ("no model found: SUCCESS" in txt) and r.returncode == 0
    fail_model = "model found: FAIL" in txt
    detail = ""
    for ln in txt.splitlines():
        ls = ln.strip()
        if ("SAT proof finished" in ls or ls.startswith("ERROR") or "Failed to" in ls
                or "no wire" in ls.lower() or "Solving problem" in ls):
            detail += ls + " | "
    return ok, fail_model, r.returncode, time.time() - t0, detail.strip(), ys_file


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True, help="dir containing elab3.il")
    ap.add_argument("--props", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--negative", default="")
    ap.add_argument("--prefix", default="p")
    args = ap.parse_args()
    work = Path(args.work).expanduser().resolve()
    il = work / "elab3.il"
    props = read_pairs(Path(args.props))
    neg = read_pairs(Path(args.negative)) if args.negative else []
    lines = []
    lines.append(f"# Yosys SAT wrapper-connection proofs  {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}")
    lines.append(f"# work={work} props={args.props} total={len(props)}")
    n_ok = 0
    for i, (a, b) in enumerate(props):
        ok, fail_model, rc, dt, detail, ys = prove(il, a, b, f"{args.prefix}{i}")
        if ok:
            n_ok += 1
        lines.append(f"{'PROVEN' if ok else 'FAILED'} {a} == {b}  rc={rc} t={dt:.2f}s :: {detail}")
        ys.unlink(missing_ok=True)
        if not ok:
            print(f"FAILED {a} == {b}: rc={rc} {detail}")
    lines.append(f"# POSITIVE_SUMMARY total={len(props)} proven={n_ok} failed={len(props)-n_ok}")
    # negative controls: these are deliberately wrong and MUST NOT be proven
    n_neg_rejected = 0
    for i, (a, b) in enumerate(neg):
        ok, fail_model, rc, dt, detail, ys = prove(il, a, b, f"{args.prefix}_neg{i}")
        rejected = not ok
        if rejected:
            n_neg_rejected += 1
        lines.append(f"{'REJECTED(as expected)' if rejected else 'UNEXPECTEDLY_PROVEN'} {a} == {b}  rc={rc} t={dt:.2f}s :: {detail}")
        ys.unlink(missing_ok=True)
    lines.append(f"# NEGATIVE_SUMMARY total={len(neg)} correctly_rejected={n_neg_rejected}")
    Path(args.out).write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"wrote {args.out}: positive {n_ok}/{len(props)} proven; negative {n_neg_rejected}/{len(neg)} rejected")
    return 0 if (n_ok == len(props) and n_neg_rejected == len(neg)) else 1


if __name__ == "__main__":
    sys.exit(main())
