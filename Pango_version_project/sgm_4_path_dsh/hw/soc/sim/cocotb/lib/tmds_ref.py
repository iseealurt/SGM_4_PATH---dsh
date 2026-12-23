"""TMDS 8b/10b encoder reference (DVI 1.0) matching hw/soc/rtl/tmds_encoder.v.

The RTL is a 3-stage pipeline around the classic DVI encoder:

    stage 0  din, c0, c1, de  --registered-->  din_q, de_q, c0_q, c1_q, n1d
    stage 1  q_m[8:0] (combinational from din_q/n1d), q_m_reg, n1q_m, n0q_m, de_reg ...
    stage 2  dout[9:0] + 5-bit signed disparity counter `cnt` (reset by rstn / blanking)

``TmdsEncoder`` models the RTL *cycle by cycle* (including the pipeline and the
wrapping 5-bit signed counter), so a cocotb test can compare it directly with
``dut.dout``:

    model = TmdsEncoder()
    # For every sampled pixel clock edge:  inputs = (din, c0, c1, de, rstn) as
    # seen by the DUT *before* the edge;  after the edge (dut.dout updated):
    exp = model.step(*inputs)
    assert int(dut.dout.value) == exp

Reset notes (same as RTL): rstn (active low) resets only ``dout`` (to 0) and
``cnt`` (to 0); the three pipeline registers are *not* reset.  ``TmdsEncoder``
initialises them to zero, which is what the RTL reaches after a few clocks of
reset with idle inputs.  Hold the DUT in reset for >= 3 pixel clocks with
de=0, din=0 before the first comparison, or skip the first 3 samples.

Control periods (de=0):  c0=HSYNC, c1=VSYNC (channel 0);  the other channels
have c0=c1=0.  Symbol select = {c1, c0}:
    00 -> 0b1101010100 (0x354)   01 -> 0b0010101011 (0x0AB)
    10 -> 0b0101010100 (0x154)   11 -> 0b1010101011 (0x2AB)

Higher-level helpers:
    rgb565_to_rgb888(px)  -> 0xRRGGBB (zero-extended, SOC_SPEC 11.2)
    rgb888_channels(rgb)  -> (R, G, B) bytes
    TmdsEncoder.encode_stream(samples) -> list of 10-bit dout per clock
"""

from __future__ import annotations

from typing import Iterable, Sequence

__all__ = [
    "CTRL_TOKENS", "control_token", "TmdsEncoder", "rgb565_to_rgb888",
    "rgb888_channels", "run_disparity", "popcount",
]

# index = (c1 << 1) | c0
CTRL_TOKENS: tuple[int, ...] = (0b1101010100, 0b0010101011, 0b0101010100, 0b1010101011)

# Reset value that the RTL's cnt/dout take (10'h0 is not a legal TMDS symbol).
RESET_SYMBOL = 0x000


def control_token(c0: int, c1: int) -> int:
    """TMDS control-period symbol for {c1, c0}."""
    return CTRL_TOKENS[((int(c1) & 1) << 1) | (int(c0) & 1)]


def popcount(x: int) -> int:
    return int(x).bit_count()


def _s5(x: int) -> int:
    """Wrap to a 5-bit signed integer (RTL `reg signed [4:0] cnt`)."""
    return ((x + 16) % 32) - 16


def run_disparity(symbol: int) -> int:
    """(#ones - #zeros) of a 10-bit symbol (sanity helper for scoreboards)."""
    symbol &= 0x3FF
    ones = popcount(symbol)
    return 2 * ones - 10


def rgb888_channels(rgb888: int) -> tuple[int, int, int]:
    """0xRRGGBB -> (R, G, B)."""
    v = int(rgb888) & 0xFFFFFF
    return (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF


def rgb565_to_rgb888(px: int) -> int:
    """Zero-extension RGB565 -> 24-bit RGB888: R8={R5,000}, G8={G6,00}, B8={B5,000}.

    Returns 0xRRGGBB.  Matches the display path: TMDS channel 2 = R, channel 1
    = G, channel 0 = B (+ c0=hsync, c1=vsync).
    """
    px = int(px) & 0xFFFF
    r5 = (px >> 11) & 0x1F
    g6 = (px >> 5) & 0x3F
    b5 = px & 0x1F
    return ((r5 << 3) << 16) | ((g6 << 2) << 8) | (b5 << 3)


class TmdsEncoder:
    """Cycle-accurate Python reference of tmds_encoder.v.

    Call :meth:`step` once per pixel-clock rising edge with the input values
    that were present at that edge; the return value is the new ``dout``.
    """

    def __init__(self) -> None:
        self.reset_pipeline()

    # -- state ---------------------------------------------------------
    def reset_pipeline(self) -> None:
        """Zero all state, including the (un-reset in RTL) pipeline registers."""
        self.n1d = 0          # ones count of din_q
        self.din_q = 0
        self.q_m_reg = 0
        self.n1q_m = 0
        self.n0q_m = 0
        self.de_q = 0
        self.de_reg = 0
        self.c0_q = 0
        self.c0_reg = 0
        self.c1_q = 0
        self.c1_reg = 0
        self.cnt = 0          # 5-bit signed (-16..15)
        self.dout = 0

    # -- one clock edge --------------------------------------------------
    def step(self, din: int, c0: int = 0, c1: int = 0, de: int = 1, rstn: int = 1) -> int:
        din = int(din) & 0xFF
        c0 = int(c0) & 1
        c1 = int(c1) & 1
        de = int(de) & 1
        rstn = int(rstn) & 1

        # ---- values of the old state (all RHS in the RTL read old values)
        n1d = self.n1d
        din_q = self.din_q
        q_m_reg = self.q_m_reg
        n1q_m = self.n1q_m
        n0q_m = self.n0q_m
        de_q = self.de_q
        de_reg = self.de_reg
        c0_q = self.c0_q
        c0_reg = self.c0_reg
        c1_q = self.c1_q
        c1_reg = self.c1_reg
        cnt = self.cnt

        # ---- stage 1 combinational: 8 -> 9 bit (from din_q / n1d)
        decision1 = (n1d > 4) or (n1d == 4 and (din_q & 1) == 0)
        q0 = din_q & 1
        q_m = q0
        for i in range(1, 8):
            di = (din_q >> i) & 1
            prev = (q_m >> (i - 1)) & 1
            qi = (prev ^ di ^ 1) if decision1 else (prev ^ di)
            q_m |= (qi & 1) << i
        q_m |= (0 if decision1 else 1) << 8
        q_m &= 0x1FF

        # ---- pipeline registers updated at this edge
        self.n1d = popcount(din)
        self.din_q = din
        self.n1q_m = popcount(q_m & 0xFF)       # n1q_m <= sum(q_m[7:0])
        self.n0q_m = 8 - self.n1q_m              # n0q_m <= 8 - sum(q_m[7:0])
        self.q_m_reg = q_m
        self.de_q = de
        self.de_reg = de_q
        self.c0_q = c0
        self.c0_reg = c0_q
        self.c1_q = c1
        self.c1_reg = c1_q

        # ---- stage 2: dout and disparity counter
        if not rstn:
            self.dout = 0
            self.cnt = 0
            return self.dout

        if de_reg:
            q8 = (q_m_reg >> 8) & 1
            qlow = q_m_reg & 0xFF
            decision2 = (cnt == 0) or (n1q_m == n0q_m)
            cnt_neg = cnt < 0
            if cnt_neg:
                decision3 = n0q_m > n1q_m
            else:
                decision3 = n1q_m > n0q_m
            if decision2:
                d9 = 1 - q8
                d8 = q8
                dlow = qlow if q8 else ((~qlow) & 0xFF)
                new_cnt = cnt + (n0q_m - n1q_m if q8 == 0 else n1q_m - n0q_m)
            elif decision3:
                d9 = 1
                d8 = q8
                dlow = (~qlow) & 0xFF
                new_cnt = cnt + 2 * q8 + (n0q_m - n1q_m)
            else:
                d9 = 0
                d8 = q8
                dlow = qlow
                new_cnt = cnt - 2 * (1 - q8) + (n1q_m - n0q_m)
            self.dout = ((d9 & 1) << 9) | ((d8 & 1) << 8) | dlow
            self.cnt = _s5(new_cnt)
        else:
            self.dout = CTRL_TOKENS[(c1_reg << 1) | c0_reg]
            self.cnt = 0
        return self.dout

    # -- convenience -----------------------------------------------------
    def encode_stream(self, samples: Iterable[Sequence[int]]) -> list[int]:
        """Feed ``(din, c0, c1, de)`` or ``(din, c0, c1, de, rstn)`` samples.

        Returns the list of 10-bit ``dout`` values after each clock edge.
        Uses the current internal state as the starting point (call
        :meth:`reset_pipeline` first for a fresh stream).
        """
        out = []
        for s in samples:
            if len(s) == 4:
                din, c0, c1, de = s
                out.append(self.step(din, c0, c1, de, 1))
            else:
                din, c0, c1, de, rstn = s[:5]
                out.append(self.step(din, c0, c1, de, rstn))
        return out


def encode_pixels(
    pixels: Iterable[int],
    *,
    hsync: Iterable[int] | None = None,
    vsync: Iterable[int] | None = None,
    de: int = 1,
    reset_state: bool = True,
) -> list[int]:
    """Encode a run of pixels for one TMDS channel (din = 8-bit pixel component).

    ``hsync``/``vsync`` default to 0.  Returns one 10-bit symbol per clock for
    this channel, including the encoder's 3-clock latency.  This is a thin
    wrapper over :class:`TmdsEncoder` for generating expected symbol streams;
    for per-cycle checking against a DUT use :class:`TmdsEncoder` directly.
    """
    enc = TmdsEncoder() if reset_state else None
    assert enc is not None
    pix = list(pixels)
    hs = list(hsync) if hsync is not None else [0] * len(pix)
    vs = list(vsync) if vsync is not None else [0] * len(pix)
    return [enc.step(p, h, v, de) for p, h, v in zip(pix, hs, vs)]


if __name__ == "__main__":
    m = TmdsEncoder()
    for _ in range(3):
        m.step(0, 0, 0, 0)
    assert m.dout == CTRL_TOKENS[0]
    print("tmds_ref self-test OK; control tokens:", [f"{t:03x}" for t in CTRL_TOKENS])
