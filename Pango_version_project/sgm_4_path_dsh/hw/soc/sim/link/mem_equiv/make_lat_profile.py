"""Build lat_profile_v1.json + lat_profile_v1.hex from latency_baseline.json (real DDR3 IP).

Tables are kept in measurement order so that the same per-class BFM sequence on the
latency-layer AXI_RAM model reproduces the DDR3 IP's empirical latency samples (including
rare long-tail samples such as refresh stalls). The model also uses them as a cyclic
representative distribution for arbitrary traffic of the same class.

lat_profile_v1.hex layout (256 x 32-bit words, Verilator $readmemh):
  0..31    read  len=0   : ar_to_r0 (first-beat latency, core_clk cycles)
  32..63   read  len=7   : ar_to_r0
  64..95   read  len=15  : ar_to_r0
  96..111  read  len=255 : ar_to_r0
  112..127 unused (0)
  128..159 write len=0   : last-W -> B latency
  160..191 write len=7   : last-W -> B
  192..223 write len=15  : last-W -> B
  224..239 write len=255 : last-W -> B
  240..255 unused (0)
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline", default=str(HERE / "latency_baseline.json"))
    ap.add_argument("--outdir", default=str(HERE))
    ap.add_argument("--name", default="lat_profile_v1")
    args = ap.parse_args()
    base = json.loads(Path(args.baseline).read_text(encoding="utf-8"))
    outdir = Path(args.outdir)
    outdir.mkdir(parents=True, exist_ok=True)

    tables = {"rd": {}, "wr": {}}
    for L, e in base["read"].items():
        rows = sorted(e["rows"], key=lambda r: r["idx"])
        tables["rd"][L] = {"n": len(rows), "values": [int(r["ar_r0"]) for r in rows],
                           "metric": "ar_to_r0"}
    for L, e in base["write"].items():
        rows = sorted(e["rows"], key=lambda r: r["idx"])
        tables["wr"][L] = {"n": len(rows), "values": [int(r["w_b"]) for r in rows],
                           "metric": "last_w_to_b"}
    prof = {
        "schema": "soclink/mem_latency/1",
        "name": args.name,
        "source": "ModelSim SE-64 2020.4, real ddr3_std (HMIC_S v1.16a) + 2x Micron DDR3 x16, 125 MHz ref/core_clk",
        "baseline_file": "latency_baseline.json",
        "units": "core_clk cycles (8 ns @125 MHz)",
        "tables": tables,
        "model_notes": {
            "read": "AR handshake accepted immediately; first R beat delayed by tables.rd[len] value (sample order); subsequent beats 1 per core_clk through axi_ram pass-through.",
            "write": "AW/W accepted immediately; B delayed by tables.wr[len] value (last W handshake -> B), sample order.",
            "ready_latency": "measured ar_ready/aw_ready were 1 cycle (minimal) in DDR3 baseline; passthrough gives the same minimum",
            "unmeasured_lengths": "read lengths other than 0/7/15/255 use 37 sample; write lengths use 13 sample",
        },
    }
    (outdir / f"{args.name}.json").write_text(json.dumps(prof, ensure_ascii=False, indent=1), encoding="utf-8")

    # flattened hex
    arr = [0] * 256
    def put(off, L, key):
        vals = tables[key].get(str(L), {}).get("values", [])
        n = 32 if L != 255 else 16
        for i, v in enumerate(vals[:n]):
            arr[off + i] = int(v)
    put(0, 0, "rd"); put(32, 7, "rd"); put(64, 15, "rd"); put(96, 255, "rd")
    put(128, 0, "wr"); put(160, 7, "wr"); put(192, 15, "wr"); put(224, 255, "wr")
    with open(outdir / f"{args.name}.hex", "w", encoding="ascii", newline="\n") as f:
        for v in arr:
            f.write(f"{v:08x}\n")
    print("wrote", outdir / f"{args.name}.json", "and", outdir / f"{args.name}.hex")
    for k in ("rd", "wr"):
        for L, t in tables[k].items():
            v = t["values"]
            print(f"{k} len={L}: n={len(v)} min={min(v)} max={max(v)} first8={v[:8]}")


if __name__ == "__main__":
    main()
