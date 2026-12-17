#!/usr/bin/env python3
"""Independent integer reference model for the SGM 4-path datapath.

Implements docs/SPEC_backend_axi_sv.md section 2 directly in Python (integer
arithmetic only):
  raw gray pair -> 5x5 census (strict >, outer 2 rows/cols = 0) -> Hamming cost
  with left mask -> 4-path SGM (P1=3, P2=24, INVALID=48) -> WTA -> backend
  (winner-margin confidence, Q12.4 parabola, 2-pass 3x3 distance-weighted hole
  filling + in-row nearest/linear fallback for the remaining holes, optional
  3x3 median) -> 64-bit packed word.

Used to cross-check the MATLAB golden vectors and to generate expected outputs
for non-default backend configuration tests (config switch coverage).

Usage:
  python3 ref_model.py --pix small_pix.hex --w 32 --h 12 --out exp.hex
                       [--conf 8] [--cfg 3] [--fmd 0] [--stages prefix]
"""
import argparse
import sys

P1 = 3
P2 = 24
INVALID = 48
SUB_FRAC_BITS = 4


def load_hex(path):
    vals = []
    with open(path) as f:
        for line in f:
            s = line.strip()
            if not s or s.startswith("//"):
                continue
            vals.append(int(s, 16))
    return vals


def census_5x5(L, W, H):
    # pad with zeros, window p11..p55 relative to centre (r,c)
    P = [[0] * (W + 4) for _ in range(H + 4)]
    for r in range(H):
        for c in range(W):
            P[r + 2][c + 2] = L[r][c]
    C = [[0] * W for _ in range(H)]
    for r in range(H):
        if r < 2 or r >= H - 2:
            continue
        for c in range(W):
            if c < 2 or c >= W - 2:
                continue
            cen = P[r + 2][c + 2]
            bits = 0
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    if dr == 0 and dc == 0:
                        continue
                    bits = (bits << 1) | (1 if P[r + 2 + dr][c + 2 + dc] > cen else 0)
            C[r][c] = bits
    return C


def popcount(x):
    return bin(x).count("1")


def match_cost(Lc, Rc, W, H, D):
    C = [[[0] * D for _ in range(W)] for _ in range(H)]
    for r in range(H):
        for c in range(W):
            for d in range(D):
                if c < d:
                    C[r][c][d] = INVALID
                else:
                    C[r][c][d] = popcount(Lc[r][c] ^ Rc[r][c - d])
    return C


def transition(prev):
    mn = min(prev)
    D = len(prev)
    out = [0] * D
    for d in range(D):
        t = prev[d] - mn
        if d > 0:
            t = min(t, prev[d - 1] - mn + P1)
        else:
            t = min(t, INVALID)
        if d < D - 1:
            t = min(t, prev[d + 1] - mn + P1)
        else:
            t = min(t, INVALID)
        t = min(t, P2)
        out[d] = t  # always >= 0
    return out


def sgm_4path(C, W, H, D):
    S = [[[0] * D for _ in range(W)] for _ in range(H)]
    zero = [0] * D
    # Lr0 horizontal left
    prev = zero
    for r in range(H):
        for c in range(W):
            p = zero if c == 0 else prev
            t = transition(p)
            cur = [C[r][c][d] + t[d] for d in range(D)]
            prev = cur
            for d in range(D):
                S[r][c][d] += cur[d]
    # Lr1 up-left
    prevrow = [zero[:] for _ in range(W)]
    for r in range(H):
        newrow = []
        for c in range(W):
            p = zero if (r == 0 or c == 0) else prevrow[c - 1]
            t = transition(p)
            cur = [C[r][c][d] + t[d] for d in range(D)]
            newrow.append(cur)
            for d in range(D):
                S[r][c][d] += cur[d]
        prevrow = newrow
    # Lr2 up
    prevrow = [zero[:] for _ in range(W)]
    for r in range(H):
        newrow = []
        for c in range(W):
            p = zero if r == 0 else prevrow[c]
            t = transition(p)
            cur = [C[r][c][d] + t[d] for d in range(D)]
            newrow.append(cur)
            for d in range(D):
                S[r][c][d] += cur[d]
        prevrow = newrow
    # Lr3 up-right
    prevrow = [zero[:] for _ in range(W)]
    for r in range(H):
        newrow = []
        for c in range(W):
            p = zero if (r == 0 or c == W - 1) else prevrow[c + 1]
            t = transition(p)
            cur = [C[r][c][d] + t[d] for d in range(D)]
            newrow.append(cur)
            for d in range(D):
                S[r][c][d] += cur[d]
        prevrow = newrow
    return S


def wta(Ssum, W, H, D):
    disp = [[0] * W for _ in range(H)]
    for r in range(H):
        for c in range(W):
            best = Ssum[r][c][0]
            bi = 0
            for d in range(1, D):
                if Ssum[r][c][d] < best:
                    best = Ssum[r][c][d]
                    bi = d
            disp[r][c] = bi
    return disp


def backend(Ssum, disp, W, H, D, conf_thresh, cfg, fill_max_dist):
    subpix_en = bool(cfg & 1)
    fill_en = bool(cfg & 2)
    median_en = bool(cfg & 4)
    linear = bool(cfg & 8)
    Q = 1 << SUB_FRAC_BITS
    clamp_q = Q // 2
    left_guard = min(D - 1, 24) if (W >= 2 * D) else 2

    conf = [[0] * W for _ in range(H)]
    vraw = [[0] * W for _ in range(H)]
    dsub = [[0] * W for _ in range(H)]
    for r in range(H):
        for c in range(W):
            S = Ssum[r][c]
            d0 = disp[r][c]
            best = S[d0]
            if D >= 2:
                # Only candidates d <= column are feasible for the left mask;
                # invalid-cost candidates must not inflate the margin.
                feasible = [S[d] for d in range(D) if (d != d0) and (d <= c)]
                second = min(feasible) if feasible else None
                if second is None:
                    conf[r][c] = 0
                    margin = 0
                else:
                    margin = second - best
                if margin < 0:
                    margin = 0
                if margin > 255:
                    margin = 255
                if second is not None:
                    conf[r][c] = margin
            else:
                conf[r][c] = 0
            # Outer 2 rows/cols: zero census; first D-1 cols: full disparity
            # range extends beyond the left edge of the right image.
            border = (r < 2) or (r >= (H - 2)) or (c < left_guard) or (c >= (W - 2))
            vraw[r][c] = 1 if (conf[r][c] >= conf_thresh and not border) else 0
            delta = 0
            if subpix_en and 0 < d0 < D - 1:
                cm = S[d0 - 1]
                cp = S[d0 + 1]
                den = 2 * (cm + cp - 2 * best)
                num = (cm - cp) * Q
                if den != 0:
                    # floor((abs(num) + den/2) / den), half away from zero
                    mag = (abs(num) + den // 2) // den
                    delta = mag if num >= 0 else -mag
                if delta < -clamp_q:
                    delta = -clamp_q
                if delta > clamp_q:
                    delta = clamp_q
            v = d0 * Q + delta
            if v < 0:
                v = 0
            if v > (D - 1) * Q:
                v = (D - 1) * Q
            dsub[r][c] = v

    # hole filling (SPEC 2.5)
    dfinal = [[0] * W for _ in range(H)]
    vfill = [[0] * W for _ in range(H)]
    if not fill_en:
        for r in range(H):
            for c in range(W):
                if vraw[r][c]:
                    dfinal[r][c] = dsub[r][c]
                    vfill[r][c] = 1
    else:
        # Steps 1-2: FILL_PASSES=2 synchronous 3x3 distance-weighted passes.
        # Orthogonal neighbours weight 2, diagonal neighbours weight 1.
        # Every pixel of a pass reads only the previous pass' cur_val/cur_valid.
        cur_val = [row[:] for row in dsub]
        cur_valid = [row[:] for row in vraw]
        for _pass in range(2):
            nxt_val = [[0] * W for _ in range(H)]
            nxt_valid = [[0] * W for _ in range(H)]
            for r in range(H):
                for c in range(W):
                    if cur_valid[r][c]:
                        nxt_val[r][c] = cur_val[r][c]
                        nxt_valid[r][c] = 1
                        continue
                    num = 0
                    den = 0
                    for dr, dc, w in ((-1, 0, 2), (1, 0, 2),
                                      (0, -1, 2), (0, 1, 2),
                                      (-1, -1, 1), (-1, 1, 1),
                                      (1, -1, 1), (1, 1, 1)):
                        rr = r + dr
                        cc = c + dc
                        if 0 <= rr < H and 0 <= cc < W and cur_valid[rr][cc]:
                            num += w * cur_val[rr][cc]
                            den += w
                    if den > 0:
                        # round half up: floor((2*num + den) / (2*den))
                        nxt_val[r][c] = (2 * num + den) // (2 * den)
                        nxt_valid[r][c] = 1
                    else:
                        nxt_val[r][c] = 0
                        nxt_valid[r][c] = 0
            cur_val = nxt_val
            cur_valid = nxt_valid

        # Step 3: in-row fallback for holes still invalid after 2 passes.
        for r in range(H):
            # left distances / values
            dL = [None] * W
            vL = [0] * W
            last = -1
            for c in range(W):
                if last >= 0:
                    dL[c] = c - last
                    vL[c] = cur_val[r][last]
                if cur_valid[r][c]:
                    last = c
            dR = [None] * W
            vR = [0] * W
            last = -1
            for c in range(W - 1, -1, -1):
                if last >= 0:
                    dR[c] = last - c
                    vR[c] = cur_val[r][last]
                if cur_valid[r][c]:
                    last = c
            for c in range(W):
                if cur_valid[r][c]:
                    dfinal[r][c] = cur_val[r][c]
                    vfill[r][c] = 1
                    continue
                a = dL[c]
                b = dR[c]
                if fill_max_dist > 0:
                    if a is not None and a > fill_max_dist:
                        a = None
                    if b is not None and b > fill_max_dist:
                        b = None
                if a is None and b is None:
                    dfinal[r][c] = 0
                    vfill[r][c] = 0
                elif b is None or (a is not None and a <= b):
                    dfinal[r][c] = vL[c]
                    vfill[r][c] = 1
                else:
                    dfinal[r][c] = vR[c]
                    vfill[r][c] = 1
                if linear and a is not None and b is not None:
                    den = a + b
                    num = vL[c] * b + vR[c] * a + (den // 2)
                    dfinal[r][c] = num // den
                    vfill[r][c] = 1

    if median_en:
        of = dfinal
        ov = vfill
        dfinal = [[0] * W for _ in range(H)]
        vfill = [[0] * W for _ in range(H)]
        for r in range(H):
            for c in range(W):
                vals = []
                for rr in range(max(0, r - 1), min(H, r + 2)):
                    for cc in range(max(0, c - 1), min(W, c + 2)):
                        if ov[rr][cc]:
                            vals.append(of[rr][cc])
                vals.sort()
                n = len(vals)
                if n == 0:
                    dfinal[r][c] = 0
                    vfill[r][c] = 0
                elif n % 2 == 1:
                    dfinal[r][c] = vals[n // 2]
                    vfill[r][c] = 1
                else:
                    dfinal[r][c] = (vals[n // 2 - 1] + vals[n // 2] + 1) // 2
                    vfill[r][c] = 1

    return conf, vraw, dsub, dfinal, vfill


def pack(disp, conf, vraw, dsub, dfinal, vfill):
    return ((dfinal << 48) | (vfill << 41) | (vraw << 40) |
            (conf << 32) | (dsub << 16) | disp)


def run(pix, W, H, D, conf_thresh, cfg, fill_max_dist):
    L = [[0] * W for _ in range(H)]
    R = [[0] * W for _ in range(H)]
    for i, p in enumerate(pix[:W * H]):
        r, c = divmod(i, W)
        L[r][c] = p & 0xFF
        R[r][c] = (p >> 8) & 0xFF
    Lc = census_5x5(L, W, H)
    Rc = census_5x5(R, W, H)
    C = match_cost(Lc, Rc, W, H, D)
    S = sgm_4path(C, W, H, D)
    disp = wta(S, W, H, D)
    conf, vraw, dsub, dfinal, vfill = backend(S, disp, W, H, D, conf_thresh, cfg, fill_max_dist)
    words = []
    for r in range(H):
        for c in range(W):
            words.append(pack(disp[r][c], conf[r][c], vraw[r][c],
                              dsub[r][c], dfinal[r][c], vfill[r][c]))
    return words, (disp, conf, vraw, dsub, dfinal, vfill)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pix", required=True)
    ap.add_argument("--w", type=int, default=32)
    ap.add_argument("--h", type=int, default=12)
    ap.add_argument("--d", type=int, default=32)
    ap.add_argument("--conf", type=int, default=8)
    ap.add_argument("--cfg", type=lambda x: int(x, 0), default=3)
    ap.add_argument("--fmd", type=int, default=0)
    ap.add_argument("--out", default="")
    ap.add_argument("--stages", default="", help="prefix for stage hex output")
    ap.add_argument("--census-out", default="", help="prefix for left/right census hex")
    args = ap.parse_args()

    pix = load_hex(args.pix)
    if args.census_out:
        L = [[0] * args.w for _ in range(args.h)]
        R = [[0] * args.w for _ in range(args.h)]
        for i, p in enumerate(pix[:args.w * args.h]):
            r, c = divmod(i, args.w)
            L[r][c] = p & 0xFF
            R[r][c] = (p >> 8) & 0xFF
        Lc = census_5x5(L, args.w, args.h)
        Rc = census_5x5(R, args.w, args.h)
        with open(args.census_out + "_l.hex", "w", newline="\n") as f:
            for r in range(args.h):
                for c in range(args.w):
                    f.write("%06X\n" % Lc[r][c])
        with open(args.census_out + "_r.hex", "w", newline="\n") as f:
            for r in range(args.h):
                for c in range(args.w):
                    f.write("%06X\n" % Rc[r][c])
    words, (disp, conf, vraw, dsub, dfinal, vfill) = run(
        pix, args.w, args.h, args.d, args.conf, args.cfg, args.fmd)
    if args.out:
        with open(args.out, "w", newline="\n") as f:
            for w in words:
                f.write("%016X\n" % w)
    if args.stages:
        def write(path, fmt, mat):
            with open(path, "w", newline="\n") as f:
                for r in range(args.h):
                    for c in range(args.w):
                        f.write(fmt % mat[r][c] + "\n")
        write(args.stages + "_disp_int.hex", "%04X", disp)
        write(args.stages + "_conf.hex", "%02X", conf)
        write(args.stages + "_disp_sub.hex", "%04X", dsub)
        write(args.stages + "_disp_final.hex", "%04X", dfinal)
        write(args.stages + "_valid_raw.hex", "%01X", vraw)
        write(args.stages + "_valid_filled.hex", "%01X", vfill)
    print("pixels=%d conf=%d cfg=%d fmd=%d valid_raw=%d valid_filled=%d" % (
        len(words), args.conf, args.cfg, args.fmd,
        sum(sum(row) for row in vraw), sum(sum(row) for row in vfill)))


if __name__ == "__main__":
    main()
