"""Reference DVI 1.0 / TMDS 8b->10b encoder for P1-08 (bit-exact model of
hw/soc/rtl/tmds_encoder.v, written independently from the DVI spec algorithm).

The RTL encoder has a 3-cycle pipeline from din/de/c0/c1 to dout, keeps a 5-bit
signed running disparity counter ``cnt`` per lane and emits fixed control
tokens for DE=0.  ``tmds_step(din, de, c0, c1, cnt) -> (dout, next_cnt)`` models
one encoder step.  ``make_tables()`` returns lookup tables used by the cocotb
scoreboard (dout/next_cnt indexed by ``(din << 5) | cnt``).

Note: A1 also maintains cocotb/lib/tmds_ref.py.  P1-08 was developed in parallel
with A1, so this local module is the reference used by run.log (the prompt
allows a local implementation).  It follows DVI 1.0 Figure 3-5 and the exact
RTL pipeline / control tokens.
"""

# Control tokens exactly as parameterised in tmds_encoder.v (case {c1_reg,c0_reg})
CTRL_TOKENS = (
    0b1101010100,  # 2'b00  0x354
    0b0010101011,  # 2'b01  0x0AB
    0b0101010100,  # 2'b10  0x154
    0b1010101011,  # 2'b11  0x2AB
)
CTRL_TOKEN0 = CTRL_TOKENS[0]


def tmds_step(din, de, c0, c1, cnt):
    """One TMDS encoder step.  Returns (dout10, next_cnt5)."""
    din &= 0xFF
    cnt &= 0x1F
    if not de:
        return CTRL_TOKENS[((c1 & 1) << 1) | (c0 & 1)], 0

    # Stage 1: 8b -> 9b (minimise transitions)
    n1d = bin(din).count("1")
    decision1 = (n1d > 4) or (n1d == 4 and ((din & 1) == 0))
    qm = din & 1
    q = qm
    for i in range(1, 8):
        b = (din >> i) & 1
        if decision1:
            q = q ^ b ^ 1          # XNOR
        else:
            q = q ^ b              # XOR
        qm |= q << i
    qm8 = 0 if decision1 else 1
    n1q = bin(qm & 0xFF).count("1")
    n0q = 8 - n1q

    # Stage 2: 9b -> 10b (DC balance via running disparity)
    decision2 = (cnt == 0) or (n1q == n0q)
    cnt_neg = (cnt >> 4) & 1
    decision3 = ((not cnt_neg) and (n1q > n0q)) or (cnt_neg and (n0q > n1q))
    if decision2:
        dout = (((qm8 ^ 1) & 1) << 9) | (qm8 << 8) | ((qm & 0xFF) if qm8 else ((~qm) & 0xFF))
        # RTL: cnt <= (~q_m_reg[8]) ? cnt + n0q_m - n1q_m : cnt + n1q_m - n0q_m
        if qm8:
            new_cnt = cnt + n1q - n0q
        else:
            new_cnt = cnt + n0q - n1q
    elif decision3:
        dout = (1 << 9) | (qm8 << 8) | ((~qm) & 0xFF)
        new_cnt = cnt + 2 * qm8 + (n0q - n1q)
    else:
        dout = (0 << 9) | (qm8 << 8) | (qm & 0xFF)
        new_cnt = cnt - 2 * (1 - qm8) + (n1q - n0q)
    return dout & 0x3FF, new_cnt & 0x1F


def make_tables():
    """Lookup tables for DE=1: index = (din << 5) | cnt."""
    dout_tab = [0] * (256 * 32)
    cnt_tab = [0] * (256 * 32)
    for d in range(256):
        base = d << 5
        for c in range(32):
            o, nc = tmds_step(d, 1, 0, 0, c)
            dout_tab[base | c] = o
            cnt_tab[base | c] = nc
    return dout_tab, cnt_tab


def encode_stream(pixels, seed=20261222):
    """Convenience helper (not used in the hot loop): encode a list of
    (r8,g8,b8, de, hsync, vsync) tuples into [(r10,g10,b10), ...]."""
    dout_tab, cnt_tab = make_tables()
    cnt = [0, 0, 0]
    out = []
    for r8, g8, b8, de, hs, vs in pixels:
        if de:
            ib = (b8 << 5) | cnt[0]
            sym_b = dout_tab[ib]; cnt[0] = cnt_tab[ib]
            ig = (g8 << 5) | cnt[1]
            sym_g = dout_tab[ig]; cnt[1] = cnt_tab[ig]
            ir = (r8 << 5) | cnt[2]
            sym_r = dout_tab[ir]; cnt[2] = cnt_tab[ir]
        else:
            sym_b = CTRL_TOKENS[((vs & 1) << 1) | (hs & 1)]
            sym_g = CTRL_TOKEN0
            sym_r = CTRL_TOKEN0
            cnt = [0, 0, 0]
        out.append((sym_r, sym_g, sym_b))
    return out
