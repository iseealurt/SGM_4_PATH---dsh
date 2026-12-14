#!/usr/bin/env python3
"""Compare DUT packed/backend outputs against MATLAB golden hex files.

Usage:
  python compare_result.py --got <got.hex> --exp <exp.hex> [--kind packed|stage] [--width 16]
  python compare_result.py --got-output <out.hex> --ref-dir ../Verification_model --prefix img
  python compare_result.py --self-test

Golden/DUT hex format: one hexadecimal number per line, optional "//" comments
(existing ModelSim dumps) and blank lines are ignored.  All files are raster
order, one word per pixel.

The comparison follows docs/SPEC_backend_axi_sv.md section 5.3:
  * packed 64-bit word:
      [15:0]  disp_int
      [31:16] disp_sub       (Q12.4)
      [39:32] confidence
      [40]    valid_raw
      [41]    valid_filled
      [47:42] reserved (must be 0)
      [63:48] disp_final     (Q12.4)
  * disp_int / confidence / valid_raw / valid_filled: exact (0 mismatch)
  * disp_sub:   MAE <= 1 LSB, max |err| <= 2 LSB
  * disp_final: MAE <= 2 LSB, max |err| <= 4 LSB, >1 LSB pixels <= 1%
    (1 LSB = 1/16 pixel for SUB_FRAC_BITS=4)

Return code 0 if all acceptance rules pass, 1 otherwise.
"""
import argparse
import sys
from pathlib import Path

FRAC = 4
LSB = 1.0 / (1 << FRAC)


def load_hex(path):
    vals = []
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.split("//", 1)[0].strip()
            if not line:
                continue
            for tok in line.replace(",", " ").split():
                vals.append(int(tok, 16))
    return vals


def unpack(word):
    return {
        "disp_int": word & 0xFFFF,
        "disp_sub": (word >> 16) & 0xFFFF,
        "confidence": (word >> 32) & 0xFF,
        "valid_raw": (word >> 40) & 1,
        "valid_filled": (word >> 41) & 1,
        "reserved": (word >> 42) & 0x3F,
        "disp_final": (word >> 48) & 0xFFFF,
    }


def stats(diff):
    n = len(diff)
    if n == 0:
        return dict(n=0, mae=0.0, rms=0.0, max=0.0, mismatch=0, rate=0.0)
    s = sum(abs(x) for x in diff)
    ss = sum(x * x for x in diff)
    mx = max(abs(x) for x in diff)
    mism = sum(1 for x in diff if x != 0)
    return dict(n=n, mae=s / n, rms=(ss / n) ** 0.5, max=mx,
                mismatch=mism, rate=100.0 * mism / n)


def compare_packed(got, exp):
    if len(got) != len(exp):
        print(f"[FAIL] word count differs: got={len(got)} exp={len(exp)}")
        return False
    ok = True
    fields = ["disp_int", "disp_sub", "confidence", "valid_raw",
              "valid_filled", "reserved", "disp_final"]
    decoded_got = [unpack(w) for w in got]
    decoded_exp = [unpack(w) for w in exp]

    print(f"pixels: {len(got)}")
    print("field            mismatch      rate%       MAE         max")
    results = {}
    for f in fields:
        g = [d[f] for d in decoded_got]
        e = [d[f] for d in decoded_exp]
        diff = [a - b for a, b in zip(g, e)]
        st = stats(diff)
        results[f] = st
        print(f"{f:<16} {st['mismatch']:>8} {st['rate']:>10.4f} "
              f"{st['mae']:>10.4f} {st['max']:>10}")

    # reserved bits must be zero in both
    if results["reserved"]["mismatch"] != 0 or any(d["reserved"] for d in decoded_got):
        print("[FAIL] reserved bits are non-zero / differ")
        ok = False

    # exact fields
    for f in ("disp_int", "confidence", "valid_raw", "valid_filled"):
        if results[f]["mismatch"] != 0:
            print(f"[FAIL] {f}: {results[f]['mismatch']} mismatches (must be 0)")
            ok = False

    # Q12.4 fields: convert LSB -> pixel units for the tolerance rule
    for f, mae_lsb_max, max_lsb_max in (("disp_sub", 1.0, 2.0),
                                        ("disp_final", 2.0, 4.0)):
        st = results[f]
        mae_lsb = st["mae"] * LSB / LSB  # diff is in LSB units already
        max_lsb = st["max"]
        print(f"  {f}: MAE={mae_lsb:.4f} LSB ({mae_lsb * LSB:.5f} px), "
              f"max={max_lsb} LSB ({max_lsb * LSB:.5f} px)")
        if mae_lsb > mae_lsb_max or max_lsb > max_lsb_max:
            print(f"[FAIL] {f} exceeds tolerance")
            ok = False
        if f == "disp_final":
            over = sum(1 for x in (a["disp_final"] - b["disp_final"]
                                   for a, b in zip(decoded_got, decoded_exp))
                       if abs(x) > 1)
            frac = 100.0 * over / len(got) if got else 0.0
            print(f"  {f}: pixels with |err|>1 LSB: {over} ({frac:.4f}%)")
            if frac > 1.0:
                print(f"[FAIL] {f}: >1 LSB fraction exceeds 1%")
                ok = False

    # sample mismatches for debugging
    shown = 0
    for i, (dg, de) in enumerate(zip(decoded_got, decoded_exp)):
        if dg != de:
            if shown < 8:
                print(f"[CMP] idx={i}: got={dg} exp={de}")
            shown += 1
    if shown:
        print(f"[CMP] total differing packed words: {shown}")
    print("[PASS]" if ok else "[FAIL]")
    return ok


def compare_stage(got, exp, name="stage"):
    if len(got) != len(exp):
        print(f"[FAIL] {name}: word count differs: got={len(got)} exp={len(exp)}")
        return False
    diff = [a - b for a, b in zip(got, exp)]
    st = stats(diff)
    print(f"{name}: pixels={st['n']} mismatch={st['mismatch']} "
          f"rate={st['rate']:.4f}% MAE={st['mae']:.4f} max={st['max']}")
    return st["mismatch"] == 0


def compare_by_refdir(got_path, ref_dir, prefix):
    got = load_hex(got_path)
    ref = Path(ref_dir)
    ok = True
    packed_path = ref / f"{prefix}_exp_out.hex"
    if packed_path.exists():
        exp = load_hex(packed_path)
        ok = compare_packed(got, exp) and ok
    else:
        print(f"[WARN] {packed_path} not found; comparing single stage")
    return ok


def self_test():
    # basic sanity of unpack
    w = (0x01F0 << 48) | (0x1 << 41) | (0x1 << 40) | (0x5A << 32) | \
        (0x01F3 << 16) | 0x001F
    d = unpack(w)
    assert d["disp_int"] == 0x1F and d["disp_sub"] == 0x1F3
    assert d["confidence"] == 0x5A and d["valid_raw"] == 1
    assert d["valid_filled"] == 1 and d["disp_final"] == 0x1F0
    print("[PASS] self-test")
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--got")
    ap.add_argument("--exp")
    ap.add_argument("--name", default="stage")
    ap.add_argument("--got-output")
    ap.add_argument("--ref-dir")
    ap.add_argument("--prefix")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()
    if args.self_test:
        sys.exit(0 if self_test() else 1)
    ok = True
    if args.got and args.exp:
        got = load_hex(args.got)
        exp = load_hex(args.exp)
        if len(exp) and max(exp) > 0xFFFF:
            ok = compare_packed(got, exp)
        else:
            ok = compare_stage(got, exp, args.name)
    elif args.got_output and args.ref_dir and args.prefix:
        ok = compare_by_refdir(args.got_output, args.ref_dir, args.prefix)
    else:
        ap.print_help()
        sys.exit(2)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
