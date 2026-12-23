#!/usr/bin/env python3
"""Pure-Python self-test for the cocotb/lib verification library.

Run (from anywhere; needs only python3, no simulator):
    python3 hw/soc/sim/cocotb/lib/selftest.py
Exit code 0 = all tests passed.  The recorded result is in lib/SELFTEST.log.

Covers: crc32, jet32, tmds_ref, uart (pure helpers), sccb_slave model,
dvp (waveform + RTL-faithful decoder), golden (images/beats/headers/export),
axi_vip import & factory surface.  The 256-bit AXI behaviour of AxiRam /
AxiMaster / AxiLiteMaster and the RTL equivalence of tmds_ref are exercised
under cocotb in p0_smoke and lib/rtl_checks respectively.
"""

from __future__ import annotations

import os
import platform
import random
import sys
import tempfile
import time
import traceback
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

RESULTS: list[tuple[str, bool, float, str]] = []


def test_case(fn):
    """Decorator registering a test function."""
    fn._is_selftest = True
    return fn


def run_all() -> int:
    tests = [(name, obj) for name, obj in sorted(globals().items())
             if callable(obj) and getattr(obj, "_is_selftest", False)]
    t_all = time.time()
    for name, fn in tests:
        t0 = time.time()
        try:
            fn()
            RESULTS.append((name, True, time.time() - t0, ""))
            print(f"PASS {name} ({time.time() - t0:.2f}s)")
        except Exception:
            tb = traceback.format_exc()
            RESULTS.append((name, False, time.time() - t0, tb))
            print(f"FAIL {name} ({time.time() - t0:.2f}s)\n{tb}")
    n_pass = sum(1 for r in RESULTS if r[1])
    n_fail = len(RESULTS) - n_pass
    print(f"SELFTEST SUMMARY pass={n_pass} fail={n_fail} total={len(RESULTS)} "
          f"wall_s={time.time() - t_all:.2f}")
    return 0 if n_fail == 0 else 1


# ===========================================================================
# crc32
# ===========================================================================
@test_case
def test_crc32():
    import crc32 as C
    assert C.crc32(b"123456789") == 0xCBF43926           # standard check vector
    assert C.crc32(b"") == 0x00000000
    assert C.crc32(b"a") == 0xE8B7BE43
    assert C.crc32(bytes(614400)) == 0xC656B350          # identity LUT in soc_lut_preload_src
    # incremental == one-shot, also equals zlib
    rng = random.Random(7)
    data = rng.randbytes(5000)
    inc = 0
    for i in range(0, len(data), 37):
        inc = C.crc32(data[i:i + 37], inc)
    assert inc == C.crc32(data) == (zlib.crc32(data) & 0xFFFFFFFF)
    # raw register vs finalised
    reg = C.crc32_register(data)
    assert (reg ^ 0xFFFFFFFF) == C.crc32(data) == C.crc32_final(reg)
    # iterable of ints accepted
    assert C.crc32([0x31, 0x32, 0x33]) == C.crc32(b"123")
    # header CRC of the shipped identity preload header (soc_lut_preload_src.sv)
    hdr60 = bytes.fromhex(
        "53474c54 0100 4000 8002 e001 0100 0000"
        "00100001 00600900 50b356c6 00700901 00600900 50b356c6" + "00" * 20)
    assert len(hdr60) == 60
    assert C.crc32(hdr60) == 0x80D5C876
    assert hdr60 + (0x80D5C876).to_bytes(4, "little") == bytes.fromhex(
        "53474c54 0100 4000 8002 e001 0100 0000"
        "00100001 00600900 50b356c6 00700901 00600900 50b356c6"
        + "00" * 20 + "76c8d580")


# ===========================================================================
# jet32
# ===========================================================================
@test_case
def test_jet32():
    import jet32 as J
    assert len(J.JET32) == 32
    assert J.jet_rgb(0) == 0x0010 and J.jet_rgb(31) == 0x8000
    assert J.jet_rgb(12) == 0x1FFA and J.jet_rgb(20) == 0xF7C0
    for d in range(32):
        assert 0 <= J.jet_rgb(d) <= 0xFFFF
    for bad in (-1, 32, 64):
        try:
            J.jet_rgb(bad)
        except ValueError:
            pass
        else:
            raise AssertionError(f"jet_rgb({bad}) should raise")
    assert J.jet_rgb_or_invalid(99) == 0x0000
    # d_raw = (disp_final + 8) >> 4, clamped to 31
    assert J.disparity_index(0) == 0
    assert J.disparity_index(7) == 0
    assert J.disparity_index(8) == 1
    assert J.disparity_index(15) == 1
    assert J.disparity_index(16) == 1
    assert J.disparity_index(495) == 31
    assert J.disparity_index(496) == 31
    assert J.disparity_index(1023) == 31
    assert J.disparity_index(0xFFFF) == 31
    for d in range(32):
        assert J.disparity_index(J.disp_final_from_d(d)) == d
    # cross-check against the RTL table when the RTL source is available
    rtl = os.path.join(HERE, "..", "..", "..", "rtl", "soc_pseudo_writer.sv")
    rtl = os.path.normpath(rtl)
    if os.path.exists(rtl):
        import re
        src = open(rtl, encoding="utf-8", errors="replace").read()
        m = re.search(r"function automatic \[15:0\] jet_rgb.*?endfunction", src, re.S)
        assert m, "jet_rgb function not found in RTL"
        table = {int(d): int(v, 16) for d, v in
                 re.findall(r"5'd(\d+)\s*:\s*jet_rgb\s*=\s*16'h([0-9A-Fa-f]{4})", m.group(0))}
        # d=0..30 are explicit case items; d=31 is the RTL `default:` branch (0x8000)
        md = re.search(r"default\s*:\s*jet_rgb\s*=\s*16'h([0-9A-Fa-f]{4})", m.group(0))
        assert md, "default branch not found"
        table.setdefault(31, int(md.group(1), 16))
        assert len(table) == 32, f"RTL table entries: {len(table)}"
        for d in range(32):
            assert table[d] == J.JET32[d], f"JET32[{d}] mismatch: RTL {table[d]:04x} vs lib {J.JET32[d]:04x}"
    else:
        print("  (note: RTL soc_pseudo_writer.sv not found; skipped RTL table cross-check)")


# ===========================================================================
# tmds_ref
# ===========================================================================
@test_case
def test_tmds_ref():
    import tmds_ref as T
    assert T.CTRL_TOKENS == (0b1101010100, 0b0010101011, 0b0101010100, 0b1010101011)
    assert T.control_token(0, 0) == 0x354
    assert T.control_token(1, 0) == 0x0AB
    assert T.control_token(0, 1) == 0x154
    assert T.control_token(1, 1) == 0x2AB

    # RGB565 -> RGB888 zero extension
    assert T.rgb565_to_rgb888(0x0000) == 0x000000
    assert T.rgb565_to_rgb888(0xFFFF) == 0xF8FCF8
    assert T.rgb565_to_rgb888(0xF800) == 0xF80000
    assert T.rgb565_to_rgb888(0x07E0) == 0x00FC00
    assert T.rgb565_to_rgb888(0x001F) == 0x0000F8
    assert T.rgb565_to_rgb888(0x8410) == 0x808080
    assert T.rgb888_channels(0x123456) == (0x12, 0x34, 0x56)

    # blanking/control period through the pipeline
    m = T.TmdsEncoder()
    for _ in range(4):
        m.step(0, 0, 0, 0)
    assert m.dout == 0x354
    for (c0, c1, tok) in ((1, 0, 0x0AB), (0, 1, 0x154), (1, 1, 0x2AB)):
        for _ in range(4):
            out = m.step(0x5A, c0, c1, 0)
        assert out == tok, f"control token {c0},{c1}: got {out:03x}"

    # reset: dout and cnt go to 0, pipeline keeps shifting
    out = m.step(0xFF, 0, 0, 1, rstn=0)
    assert out == 0 and m.cnt == 0
    out = m.step(0, 0, 0, 0, rstn=0)
    assert out == 0

    # data period: random bytes, steady stream.  Check every output is a legal
    # 10-bit data symbol with small running disparity, determinism, and the
    # one-step relation to the DVI algorithm computed independently below.
    rng = random.Random(1234)
    stream = [rng.randrange(256) for _ in range(20000)]
    a = T.TmdsEncoder()
    b = T.TmdsEncoder()
    for _ in range(4):
        a.step(0, 0, 0, 0)
        b.step(0, 0, 0, 0)
    outs_a, outs_b = [], []
    # independent, non-pipelined reference of the DVI data-path using the
    # public control token constants (written directly from the DVI spec)
    n1d = 0; din_q = 0; n1q = 0; n0q = 0; qreg = 0; de_q = 0; de_reg = 0; cnt = 0; dout = 0
    for din in stream:
        # old values for output stage
        old = (qreg, n1q, n0q, cnt, de_reg)
        # output stage result for the previous pipeline contents
        q8 = (old[0] >> 8) & 1; qlow = old[0] & 0xFF
        if old[4]:
            if old[3] == 0 or old[1] == old[2]:
                d9, d8, dlow = 1 - q8, q8, (qlow if q8 else (~qlow) & 0xFF)
                ncnt = old[3] + (old[2] - old[1] if not q8 else old[1] - old[2])
            elif ((old[3] >= 0 and old[1] > old[2]) or (old[3] < 0 and old[2] > old[1])):
                d9, d8, dlow = 1, q8, (~qlow) & 0xFF
                ncnt = old[3] + 2 * q8 + (old[2] - old[1])
            else:
                d9, d8, dlow = 0, q8, qlow
                ncnt = old[3] - 2 * (1 - q8) + (old[1] - old[2])
            exp = (d9 << 9) | (d8 << 8) | dlow
            cnt = ((ncnt + 16) % 32) - 16
        else:
            exp = 0x354
            cnt = 0
        # stage 1 from old din_q / n1d -> new qreg etc (inputs at this edge)
        dec1 = n1d > 4 or (n1d == 4 and (din_q & 1) == 0)
        qm = din_q & 1
        for i in range(1, 8):
            qm |= ((((qm >> (i - 1)) & 1) ^ ((din_q >> i) & 1) ^ (1 if dec1 else 0)) & 1) << i
        qm |= (0 if dec1 else 1) << 8
        n1q = bin(qm & 0xFF).count("1"); n0q = 8 - n1q; qreg = qm
        de_reg = de_q; de_q = 1
        n1d = bin(din).count("1"); din_q = din
        dout = exp
        # actual DUT model step
        oa = a.step(din, 0, 0, 1)
        ob = b.step(din, 0, 0, 1)
        outs_a.append(oa); outs_b.append(ob)
        assert oa == ob
        assert oa == dout, f"tmds pipeline mismatch: {oa:03x} vs {dout:03x}"
        assert 0 <= oa < 1024
        # individual data symbols may be unbalanced (e.g. byte 0x01 -> -6); the
        # cnt mechanism only balances over a stream, checked below on the sum.
    assert abs(a.cnt) <= 16
    # first 2 outputs after the blanking prefix are still blanking-latency effects;
    # from index 3 onward every symbol belongs to the data stream
    assert all(o not in (0x354, 0x0AB, 0x154, 0x2AB) for o in outs_a[3:])
    disp_sum = sum(T.run_disparity(o) for o in outs_a[3:])
    assert abs(disp_sum) <= 40, f"DC balance drift over 20000 symbols: {disp_sum}"
    # encode_pixels wrapper
    pix = [0x00, 0xFF, 0x55, 0xAA]
    syms = T.encode_pixels(pix)
    assert len(syms) == 4
    # encode_stream == manual
    enc = T.TmdsEncoder()
    got = enc.encode_stream([(p, 0, 0, 1) for p in pix])
    assert got == syms


# ===========================================================================
# uart (pure Python parts)
# ===========================================================================
@test_case
def test_uart_pure():
    import uart as U
    assert abs(U.bit_time_ns(115200) - 8680.555555555555) < 1e-6
    for v in (0x00, 0x01, 0x80, 0x55, 0xAA, 0x3C, 0xFF, 0x7E):
        bits = U.encode_uart_byte(v)
        assert len(bits) == 10
        assert bits[0] == 0 and bits[9] == 1
        got, ok = U.decode_uart_bits(bits)
        assert ok and got == v
    # LSB first: 0x01 -> start=0, d0=1, d1..d7=0, stop=1
    assert U.encode_uart_byte(0x01) == [0, 1, 0, 0, 0, 0, 0, 0, 0, 1]
    assert U.encode_uart_byte(0x80) == [0, 0, 0, 0, 0, 0, 0, 0, 1, 1]
    # two stop bits
    b2 = U.encode_uart_byte(0xAA, stop_bits=2)
    assert len(b2) == 11 and b2[9] == 1 and b2[10] == 1
    got, ok = U.decode_uart_bits(b2)
    assert ok and got == 0xAA
    # framing error (stop bit low)
    bad = U.encode_uart_byte(0x3C, stop_level=0)
    got, ok = U.decode_uart_bits(bad)
    assert got == 0x3C and ok is False
    try:
        U.decode_uart_bits([0, 0, 0])
    except ValueError:
        pass
    else:
        raise AssertionError("short bit list should raise")
    # LineParser: CRLF, LF, split feeds, partial pending
    p = U.LineParser()
    s = b"OK PONG\r\nOK VERSION 0.12\nPAR"
    out = []
    for i in range(0, len(s), 3):
        out += p.feed(s[i:i + 3])
    assert out == ["OK PONG", "OK VERSION 0.12"]
    assert p.pending == b"PAR"
    out = p.feed(b"TIAL\r\n")
    assert out == ["PARTIAL"]
    assert p.raw_lines == [b"OK PONG\r\n", b"OK VERSION 0.12\n", b"PARTIAL\r\n"]
    assert p.pending == b""
    # empty line with skip_empty
    p2 = U.LineParser(skip_empty=True)
    assert p2.feed(b"\r\n\r\nOK\r\n") == ["OK"]
    # feed one int at a time
    p3 = U.LineParser()
    for ch in b"$STAT rxL=1\r\n":
        p3.feed(ch)
    assert p3.lines == ["$STAT rxL=1"]
    # classes importable in a non-simulator context
    assert hasattr(U, "UartHost") and hasattr(U, "UartMonitor")


# ===========================================================================
# sccb_slave model
# ===========================================================================
class _SccbBus:
    """Open-drain bus with a master (pull-down enables) and the slave model."""

    def __init__(self, model, tick_ns=1000):
        self.model = model
        self.tick = tick_ns
        self.t = 0.0
        self.master_scl = 1     # 1 = released (line high), 0 = pulled low
        self.master_sda = 1
        self.line_scl = 1
        self.line_sda = 1
        model.set_lines(1, 1, 0.0)

    def _update(self):
        scl = 0 if self.master_scl == 0 else 1
        sda = 0 if (self.master_sda == 0 or self.model.drive_low) else 1
        self.model.set_lines(scl, sda, self.t)
        # slave drive may have changed the resolved line: feed that back too
        sda2 = 0 if (self.master_sda == 0 or self.model.drive_low) else 1
        if sda2 != sda:
            self.model.set_lines(scl, sda2, self.t)
        self.line_scl, self.line_sda = scl, sda2

    def _step(self, scl=None, sda=None, ticks=1):
        if scl is not None:
            self.master_scl = scl
        if sda is not None:
            self.master_sda = sda
        for _ in range(ticks):
            self.t += self.tick
            self._update()

    def write_txn(self, data, *, stop=True, start=True, release_after=True):
        """Emulate soc_sccb_wr's 4-phase bit timing for ``data`` bytes."""
        data = list(data)
        if start:
            if self.master_scl == 0:
                # bring the bus back to idle (SCL high, SDA high) before a (repeated) START
                self._step(scl=1, sda=1)
            # START: SDA falls while SCL high
            self._step(scl=1, sda=0)
            self._step(scl=0, sda=0)
        for bi, byte in enumerate(data):
            for k in range(7, -1, -1):
                self._step(scl=0, sda=(byte >> k) & 1)      # ph0 data while SCL low
                self._step(scl=1)                           # ph1 SCL rises
                self._step(scl=1)                           # ph2 SCL high
                self._step(scl=0)                           # ph3 SCL falls
            # ACK clock (bit 9): release SDA while SCL low
            self._step(scl=0, sda=1)
            self._step(scl=1)                               # ACK rising
            self._step(scl=1)                               # ACK high
            self._step(scl=0)                               # ACK falling: slave releases
            self._step(scl=0)                               # ph0 of next bit/STOP
        if stop:
            self._step(scl=0, sda=0)                        # SDA low while SCL low
            self._step(scl=1, sda=0)                        # SCL rises
            self._step(scl=1, sda=1)                        # SDA rises -> STOP
            self._step(scl=1, sda=1)


@test_case
def test_sccb_slave():
    from sccb_slave import SccbSlaveModel
    m = SccbSlaveModel(addr=0x3C, ack=True)
    bus = _SccbBus(m, tick_ns=1000)
    assert m.writes == [] and m.transactions == []

    bus.write_txn([0x78, 0x31, 0x03, 0x11])
    assert len(m.transactions) == 1, m.transactions
    t = m.transactions[0]
    assert t.bytes == [0x78, 0x31, 0x03, 0x11], t.bytes
    assert t.acks == [True, True, True, True]
    assert t.stopped is True and t.repeated_start is False
    assert m.writes == [(0x3103, 0x11)]
    assert m.attempted_writes == [(0x3103, 0x11)]
    assert m.ack_mismatches == 0
    # 250 kHz @ tick=1us: 4 ticks per SCL period = 4000 ns
    assert len(m.scl_periods_ns) > 20
    # inside a byte the SCL period is 4 ticks = 4000 ns; inter-transaction idle
    # gaps (SCL held high) are longer, so check the median/mode == 250 kHz.
    assert m.scl_periods_ns.count(4000.0) >= 30, sorted(set(m.scl_periods_ns))[:8]
    assert min(m.scl_periods_ns) == 4000.0
    assert abs(m.scl_frequency_hz() - 250_000.0) < 1.0

    # second write, MSB-first checked via 0x81 / 0x5A
    bus.write_txn([0x78, 0x30, 0x08, 0x82])
    bus.write_txn([0x78, 0x12, 0x34, 0xA5])
    assert m.writes[1:] == [(0x3008, 0x82), (0x1234, 0xA5)]
    assert len(m.transactions) == 3

    # NACK injection on one byte index: still recorded as attempted, not in writes
    m.nack_bytes = {2}
    bus.write_txn([0x78, 0x50, 0x00, 0x01])
    t = m.transactions[-1]
    assert t.bytes == [0x78, 0x50, 0x00, 0x01]
    assert t.acks == [True, True, False, True], t.acks
    assert m.attempted_writes[-1] == (0x5000, 0x01)
    assert (0x5000, 0x01) not in m.writes
    m.nack_bytes = set()

    # ack=False -> NACK every byte, no writes
    n_w = len(m.writes)
    m.ack = False
    bus.write_txn([0x78, 0x30, 0x00, 0x02])
    assert m.transactions[-1].acks == [False, False, False, False]
    assert len(m.writes) == n_w
    assert m.attempted_writes[-1] == (0x3000, 0x02)
    m.ack = True

    # nack_next(1): next txn NACKed, following one ACKed
    m.nack_next(1)
    bus.write_txn([0x78, 0x30, 0x01, 0x03])
    assert not any(m.transactions[-1].acks)
    bus.write_txn([0x78, 0x30, 0x02, 0x04])
    assert all(m.transactions[-1].acks)
    assert m.writes[-1] == (0x3002, 0x04)

    # wrong device address: address byte not ACKed, nothing recorded as write
    n_tx = len(m.transactions)
    bus.write_txn([0x7A, 0x30, 0x00, 0x05])
    assert len(m.transactions) == n_tx + 1
    assert m.transactions[-1].acks[0] is False
    assert (0x3000, 0x05) not in m.writes

    # explicit ack_fn: NACK only byte 3 of transaction index 0 (fresh model)
    m2 = SccbSlaveModel(addr=0x3C, ack=True)
    m2.ack_fn = lambda ti, bi, b: not (ti == 0 and bi == 3)
    bus2 = _SccbBus(m2, tick_ns=1000)
    bus2.write_txn([0x78, 0x11, 0x22, 0x33])
    bus2.write_txn([0x78, 0x11, 0x23, 0x44])
    assert m2.transactions[0].acks == [True, True, True, False]
    assert m2.transactions[1].acks == [True, True, True, True]
    assert m2.writes == [(0x1123, 0x44)]

    # repeated START (no STOP between the two writes)
    m3 = SccbSlaveModel(addr=0x3C, ack=True)
    bus3 = _SccbBus(m3, tick_ns=1000)
    bus3.write_txn([0x78, 0x01, 0x00, 0xAA], stop=False)
    assert len(m3.transactions) == 0
    bus3.write_txn([0x78, 0x01, 0x01, 0xBB], stop=True)
    assert len(m3.transactions) == 2
    assert m3.transactions[0].stopped is False and m3.transactions[0].repeated_start is True
    assert m3.transactions[1].stopped is True
    assert m3.writes == [(0x0100, 0xAA), (0x0101, 0xBB)]

    # read-addressed byte (LSB=1) is recorded with is_read True
    m4 = SccbSlaveModel(addr=0x3C, ack=True)
    m4.ack_addr_check = False
    bus4 = _SccbBus(m4, tick_ns=1000)
    bus4.write_txn([0x79, 0x12], stop=True)
    assert m4.transactions[0].is_read is True
    assert m4.writes == []


# ===========================================================================
# dvp (generators + RTL-faithful decoder)
# ===========================================================================
@test_case
def test_dvp():
    import dvp as D
    frame = D.make_frame("random", seed=5, width=32, height=2)
    assert len(frame) == 2 and len(frame[0]) == 32
    flat = D.flatten_frame(frame)
    beats = D.frame_beats(frame)
    assert len(beats) == 4
    assert D.beat_pixels(beats[0]) == flat[:16]
    assert D.beat_pixels(beats[3]) == flat[48:64]
    # pixel packing: pixel0 in [15:0], pixel15 in [255:240]
    assert beats[0] & 0xFFFF == flat[0]
    assert (beats[0] >> 240) == flat[15]
    assert D.pixels_to_bytes([0xA55A, 0x1234]) == bytes([0xA5, 0x5A, 0x12, 0x34])

    # determinism / kinds
    assert D.make_frame("random", seed=5, width=32, height=2) == frame
    assert D.make_frame("random", seed=6, width=32, height=2) != frame
    s = D.make_frame("solid", value=0x1234, width=4, height=2)
    assert s == [[0x1234] * 4] * 2
    c = D.make_frame("checker", value=0x1111, width=4, height=2)
    assert c[0][0] == 0x1111 and c[0][1] == 0xEEEE and c[1][0] == 0xEEEE

    # ---- normal capture: 1 warm-up frame, then one 2x32 frame, trailing vref
    warm = 1
    samples = []
    for f in [None, frame]:
        samples += D.pulse_samples(4, 4)
        if f is not None:
            samples += D.frame_line_samples(f, hblank_cycles=2)
    samples += D.pulse_samples(4, 4)       # trailing vref closes the frame
    # check the waveform byte order: first href byte is the high byte of pixel(0,0)
    first_href = samples[[i for i, s in enumerate(samples) if s[1] == 1][0]]
    assert first_href[2] == (flat[0] >> 8) & 0xFF
    entries = D.decode_dvp_samples(samples, warmup_frames=warm)
    types = [e["type"] for e in entries]
    assert types[0] == "sof" and entries[0]["seq"] == 1
    assert types[-1] == "sof" and entries[-1]["seq"] == 2
    assert types[1:5] == ["beat"] * 4
    eof = entries[5]
    assert eof["type"] == "eof"
    assert (eof["pix"], eof["lines"], eof["beats"], eof["err"]) == (64, 2, 4, 0), eof
    for i, e in enumerate(entries[1:5]):
        assert e["data"] == beats[i], f"beat {i} mismatch"
        assert e["pixels"] == flat[16 * i:16 * (i + 1)]
    # RTL 264-bit entry words: {tag[7:0], data}
    words = D.entries_to_words(entries)
    assert words[0] == (0x01 << 256) | 1
    assert words[1] == beats[0]
    assert words[5] >> 256 == 0x02
    assert (words[5] >> 20) & 0xFFFF == 2 and (words[5] >> 36) & 0xFFFF == 4
    assert (words[5] & 0xFFFFF) == 64 and ((words[5] >> 52) & 0xFF) == 0

    # warm-up frames are skipped: no SOF/beats/EOF for frame 0
    entries0 = D.decode_dvp_samples(samples, warmup_frames=2)
    assert [e["seq"] for e in entries0 if e["type"] == "sof"] == [2]

    def run(frame_spec, warmup=0):
        smp = []
        for f, kw in frame_spec:
            smp += D.pulse_samples(4, 4)
            if f is not None:
                smp += D.frame_line_samples(f, **kw)
        smp += D.pulse_samples(4, 4)
        return D.decode_dvp_samples(smp, warmup_frames=warmup)

    def eof_of(entries):
        return [e for e in entries if e["type"] == "eof"][0]

    # short line: line 0 has 20 pixels instead of 32 -> 52 pixels -> 3 beats
    e = run([(frame, dict(line_lengths={0: 20}))])
    eof = eof_of(e)
    assert (eof["pix"], eof["lines"], eof["beats"], eof["err"]) == (52, 2, 3, 0), eof
    assert sum(1 for x in e if x["type"] == "beat") == 3
    # long line: 40 pixels on line 0 (wraps row data) -> 72 pixels -> 4 beats
    e = run([(frame, dict(line_lengths={0: 40}))])
    eof = eof_of(e)
    assert (eof["pix"], eof["lines"], eof["beats"], eof["err"]) == (72, 2, 4, 0), eof
    # missing line 1 -> 32 pixels, 1 line, 2 beats
    e = run([(frame, dict(missing_lines={1}))])
    eof = eof_of(e)
    assert (eof["pix"], eof["lines"], eof["beats"], eof["err"]) == (32, 1, 2, 0), eof
    # early vref after only the first line (max_lines=1) -> 32 pixels, 1 line
    e = run([(frame, dict(max_lines=1))])
    eof = eof_of(e)
    assert (eof["pix"], eof["lines"], eof["beats"], eof["err"]) == (32, 1, 2, 0), eof
    # odd pixel count leaves an incomplete beat (not pushed): 31+32 = 63 px -> 3 beats
    e = run([(frame, dict(line_lengths={0: 31}))])
    eof = eof_of(e)
    assert (eof["pix"], eof["lines"], eof["beats"]) == (63, 2, 3), eof
    # overflow injection: wfull high when beats are pushed -> EOF err bit0
    smp = D.pulse_samples(4, 4) + D.frame_line_samples(frame, hblank_cycles=2) + D.pulse_samples(4, 4)
    e = D.decode_dvp_samples(smp, warmup_frames=0, wfull=[i > len(smp) // 2 for i in range(len(smp))])
    eof = eof_of(e)
    assert eof["err"] == 1, eof
    # no warm-up, single frame: SOF seq 0 and a beat for every 16 pixels
    e = D.decode_dvp_samples(smp, warmup_frames=0)
    assert e[0] == {"type": "sof", "seq": 0}


# ===========================================================================
# golden
# ===========================================================================
@test_case
def test_golden_raw_corr():
    import golden as G
    import dvp as D
    frame = D.make_frame("random", seed=11)          # full 640x480
    flat = D.flatten_frame(frame)
    bts = G.raw_frame_beats(frame)
    assert len(bts) == G.RAW_BEATS == 19200
    assert G.unpack_raw_beats(bts) == flat
    raw_bytes = G.raw_frame_bytes(frame)
    assert len(raw_bytes) == G.RAW_BYTES == 614400
    assert raw_bytes[:2] == bytes([flat[0] & 0xFF, flat[0] >> 8])   # LE pixel
    assert G.unpack_raw_bytes(raw_bytes) == flat
    assert G.beats_to_bytes_le(bts) == raw_bytes
    assert G.bytes_to_beats_le(raw_bytes) == bts
    assert G.raw_frame_beats(raw_bytes) == bts
    # 32-bit word helpers
    w = G.beats_to_words32(bts[:2])
    assert len(w) == 16 and G.words32_to_beats(w) == bts[:2]
    # gray / mask plane format
    gray = bytes((i * 7 + 3) & 0xFF for i in range(G.PIXELS))
    gb = G.corr_gray_beats(gray)
    assert len(gb) == G.CORR_GRAY_BEATS == 9600
    assert (gb[0] & 0xFF) == gray[0] and ((gb[0] >> 8) & 0xFF) == gray[1]
    assert ((gb[9599] >> 248) & 0xFF) == gray[307199]
    valid = lambda x, y: (x * 3 + y * 5) % 7 != 0
    mb = G.corr_mask_bytes(valid)
    assert len(mb) == G.MASK_BYTES == 38400
    mbts = G.corr_mask_beats(valid)
    assert len(mbts) == G.CORR_MASK_BEATS == 1200
    gbts, mbts2 = G.corr_beats(gray, valid)
    assert gbts == gb and mbts2 == mbts
    for p in (0, 1, 7, 8, 639, 640, 307199, 153599):
        x, y = p % 640, p // 640
        assert G.mask_bit(mb, x, y) == valid(x, y)
        assert bool((mb[p >> 3] >> (p & 7)) & 1) == valid(x, y)
        assert bool((mbts[p >> 8] >> (p & 255)) & 1) == valid(x, y)
    # out-of-range mask reads are invalid
    assert G.mask_bit(mb, -1, 0) is False and G.mask_bit(mb, 640, 0) is False
    assert G.mask_bit(mb, 0, 480) is False
    # mask from rows / flat / bytes agree
    rows = [[valid(x, y) for x in range(640)] for y in range(480)]
    assert G.corr_mask_bytes(rows) == mb
    assert G.corr_mask_bytes(mb) == mb
    flat_v = [v for row in rows for v in row]
    assert G.corr_mask_bytes(flat_v) == mb
    # channel helpers
    assert G.rgb565_pack(31, 63, 31) == 0xFFFF and G.rgb565_unpack(0xFFFF) == (31, 63, 31)
    assert G.rgb565_to_rgb888(0xF800) == 0xF80000


@test_case
def test_golden_pseudo():
    import golden as G
    from jet32 import JET32
    words = G.pseudo_result_words_oldtb()
    assert len(words) == G.PIXELS
    # word field positions
    w0 = G.result_word(123 * 16, True)
    assert ((w0 >> 48) & 0xFFFF) == 123 * 16 and ((w0 >> 41) & 1) == 1
    assert G.result_word(5, False) == 5 << 48
    # old-TB masks
    lmask, rmask = G.pseudo_masks("oldtb")
    assert len(lmask) == G.MASK_BYTES and len(rmask) == G.MASK_BYTES
    assert G.mask_bit(lmask, 100, 0) is False and G.mask_bit(lmask, 99, 0) is True
    assert G.mask_bit(lmask, 7, 1) is False and G.mask_bit(lmask, 8, 1) is True
    assert G.mask_bit(rmask, 2, 0) is False and G.mask_bit(rmask, 3, 0) is True
    assert G.mask_bit(rmask, 637, 1) is False and G.mask_bit(rmask, 636, 1) is True
    # full-frame expected pixels vs an independently written loop
    exp = G.pseudo_expected_pixels(words, lmask, rmask)
    assert len(exp) == G.PIXELS
    lb = G.corr_mask_bytes(lmask)
    rb = G.corr_mask_bytes(rmask)
    def mbit(mb, x, y):
        if not (0 <= x < 640 and 0 <= y < 480):
            return False
        p = y * 640 + x
        return bool((mb[p >> 3] >> (p & 7)) & 1)
    mismatch = 0
    valid_count = 0
    for y in range(0, 480, 1):
        for x in range(0, 640, 1):
            i = y * 640 + x
            d = ((x + y) % 32) if (x < 99999) else 0
            # recompute d_raw from word, not from test pattern
            dr = ((words[i] >> 48) + 8) >> 4
            dd = min(dr, 31)
            v = (((words[i] >> 41) & 1) == 1 and mbit(lb, x, y) and x >= dd and mbit(rb, x - dd, y))
            e = int(JET32[dd]) if v else 0
            if e:
                valid_count += 1
            if exp[i] != e:
                mismatch += 1
                if mismatch < 5:
                    print(f"  pseudo mismatch at ({x},{y}): got {exp[i]:04x} exp {e:04x}")
    assert mismatch == 0, f"{mismatch} pixel mismatches"
    assert valid_count > 100000, valid_count
    # pixels created from words/masks as flat bools agree with mask bytes
    exp2 = G.pseudo_expected_pixels(words, lmask, rmask)
    assert exp2 == exp
    # bytes <-> beats
    bts = G.pseudo_frame_beats(exp)
    assert len(bts) == 19200 and G.unpack_raw_beats(bts) == exp
    assert G.pseudo_frame_bytes(exp) == G.raw_frame_bytes(exp)
    # random result words exercise the d>31 clamp (disp_final 0x3FF -> d=31)
    rw = G.pseudo_result_words("random", seed=3)
    assert len(rw) == G.PIXELS
    assert any((((w >> 48) + 8) >> 4) > 31 for w in rw[:1000])
    exp_r = G.pseudo_expected_pixels(rw[:1000] + [0] * (G.PIXELS - 1000), None, None)
    for i in range(1000):
        if (rw[i] >> 41) & 1:
            d = min((((rw[i] >> 48) & 0xFFFF) + 8) >> 4, 31)
            e = JET32[d] if i % 640 >= d else 0
            assert exp_r[i] == e, (i, d, exp_r[i], e)
    # clamp pattern must only use d=31 in its high columns
    cl = G.pseudo_result_words("clamp", seed=1)
    assert all(min((((w >> 48) & 0xFFFF) + 8) >> 4, 31) == 31 for w in cl[28:32])
    # random masks deterministic
    assert G.pseudo_masks("random", seed=9) == G.pseudo_masks("random", seed=9)
    assert G.pseudo_masks("random", seed=9) != G.pseudo_masks("random", seed=10)


@test_case
def test_golden_lut():
    import golden as G
    import crc32 as C
    # 1) identity image header must equal soc_lut_preload_src.sv's hard-coded header
    ident = G.build_lut_image()
    assert ident.left == bytes(G.LUT_BYTES) == ident.right
    expected_header = bytes.fromhex(
        "53474c54 0100 4000 8002 e001 0100 0000"
        "00100001 00600900 50b356c6 00700901 00600900 50b356c6"
        + "00" * 20 + "76c8d580")
    assert ident.header == expected_header, ident.header.hex()
    f = ident.fields
    assert f["magic"] == "SGLT" and f["version"] == 1 and f["header_size"] == 64
    assert f["width"] == 640 and f["height"] == 480 and f["lut_format"] == 1
    assert f["reserved0"] == 0 and f["reserved"] == bytes(20)
    assert f["left_offset"] == 0x01001000 and f["right_offset"] == 0x01097000
    assert f["left_size"] == 614400 and f["right_size"] == 614400
    assert f["left_crc32"] == 0xC656B350 and f["right_crc32"] == 0xC656B350
    assert f["header_crc32"] == 0x80D5C876 == ident.header_crc_computed
    assert ident.header_ok() and ident.data_ok()
    assert ident.left_crc == C.crc32(bytes(614400))
    # 2) random image: CRCs, header and flash addressing
    img = G.build_lut_image(seed=21)
    assert len(img.left) == len(img.right) == G.LUT_BYTES
    assert img.left != img.right
    assert img.header_ok() and img.data_ok()
    assert img.left_crc == C.crc32(img.left) and img.right_crc == C.crc32(img.right)
    assert img.fields["left_crc32"] == img.left_crc and img.fields["right_crc32"] == img.right_crc
    assert img.flash_byte(0x01000000) == 0x53 and img.flash_byte(0x01000003) == 0x54
    assert img.flash_byte(0x01001000) == img.left[0]
    assert img.flash_byte(0x01001000 + 614399) == img.left[-1]
    assert img.flash_byte(0x01097000) == img.right[0]
    assert img.flash_byte(0x01097000 + 614399) == img.right[-1]
    assert img.flash_byte(0x0112D000) == 0     # holes read 0 like soc_lut_preload_src
    assert img.flash_read(0x01000000, 4) == b"SGLT"
    assert img.flash_read(0x0100003C, 4) == img.header[60:64]
    assert img.flash_read(0x01000FFC, 8) == bytes(4) + img.left[0:4]   # 4-byte hole
    lb, rb = img.lut_beats()
    assert len(lb) == len(rb) == 19200
    assert G.beats_to_bytes_le(lb) == img.left and G.beats_to_bytes_le(rb) == img.right
    # 3) header overrides produce well-formed negative tests
    bad_magic = G.build_lut_image(seed=22, header_overrides={"magic": b"XGLT"})
    assert not bad_magic.header_ok() and bad_magic.data_ok()
    assert bad_magic.fields["header_crc32"] == C.crc32(bad_magic.header[:60])
    bad_ver = G.build_lut_image(seed=22, header_overrides={"version": 2})
    assert not bad_ver.header_ok()
    bad_rsv = G.build_lut_image(seed=22, header_overrides={"reserved": bytes([1]) + bytes(19)})
    assert not bad_rsv.header_ok()
    bad_crc = G.build_lut_image(seed=22, header_overrides={"header_crc": 0x12345678})
    assert not bad_crc.header_ok()
    bad_lut = G.build_lut_image(seed=22, header_overrides={"left_crc": 0xDEADBEEF})
    assert bad_lut.header_ok() and not bad_lut.data_ok()
    # header override with wrong offset/size
    assert not G.build_lut_image(header_overrides={"left_offset": 0x01002000}).header_ok()
    assert not G.build_lut_image(header_overrides={"right_size": 1}).header_ok()
    # build_lut_header standalone: bad header CRC is simply stored
    h = G.build_lut_header(1, 2, header_crc=0)
    assert len(h) == 64 and G.LutImage(h, bytes(G.LUT_BYTES), bytes(G.LUT_BYTES)).fields["header_crc32"] == 0
    # identity left/right bytes are accepted positionally
    im2 = G.build_lut_image(bytes(G.LUT_BYTES), bytes(G.LUT_BYTES))
    assert im2.header == expected_header


@test_case
def test_golden_display_and_export():
    import golden as G
    import dvp as D
    raw_l = [(y * 640 + x) for y in range(480) for x in range(640)]  # up to 307199 & 0xFFFF
    raw_l = [v & 0xFFFF for v in raw_l]
    raw_r = [v ^ 0x5A5A for v in raw_l]
    pseudo = [(v + 0x1234) & 0xFFFF for v in raw_l]
    assert G.display_expected_pixel(0, 0, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == 0
    assert G.display_expected_pixel(159, 32, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == 0
    assert G.display_expected_pixel(160, 32, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == raw_l[0]
    assert G.display_expected_pixel(799, 511, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == raw_l[639 + 479 * 640]
    assert G.display_expected_pixel(800, 511, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == 0
    assert G.display_expected_pixel(1119, 32, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == 0
    assert G.display_expected_pixel(1120, 32, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == raw_r[0]
    assert G.display_expected_pixel(1759, 511, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == raw_r[-1]
    assert G.display_expected_pixel(160, 561, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == 0
    assert G.display_expected_pixel(160, 562, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == pseudo[0]
    assert G.display_expected_pixel(320, 600, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == pseudo[(600 - 562) * 640 + (320 - 160)]
    assert G.display_expected_pixel(799, 1041, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == pseudo[-1]
    assert G.display_expected_pixel(800, 1041, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo) == 0
    # hold_valid gating -> black
    assert G.display_expected_pixel(160, 32, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo, valid_l=False) == 0
    assert G.display_expected_pixel(1120, 32, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo, valid_r=False) == 0
    assert G.display_expected_pixel(160, 562, raw_l=raw_l, raw_r=raw_r, pseudo=pseudo, valid_p=False) == 0
    # None frame -> black
    assert G.display_expected_pixel(160, 32, raw_l=None, raw_r=raw_r, pseudo=pseudo) == 0
    # regions are inside the 1920x1080 active area
    for (x0, y0, w, h) in G.DISPLAY_REGIONS.values():
        assert 0 <= x0 and x0 + w <= 1920 and 0 <= y0 and y0 + h <= 1080

    # memh roundtrip
    with tempfile.TemporaryDirectory() as td:
        mp = os.path.join(td, "x.mem")
        words = [0, 1, (1 << 256) - 1, 0x1234_5678_9ABC_DEF0]
        assert G.write_memh(mp, words, width=256) == 4
        assert G.read_memh(mp) == words
        lines = open(mp).read().splitlines()
        assert len(lines[0]) == 64 and lines[2] == "f" * 64
        # export_golden_set: full image set + manifest self-consistency
        man = G.export_golden_set(os.path.join(td, "golden"), seed=3)
        out = os.path.join(td, "golden")
        for name in ("raw_l.mem", "raw_r.mem", "corr_l_gray.mem", "corr_l_mask.mem",
                     "corr_r_gray.mem", "corr_r_mask.mem", "pseudo_result_words.mem",
                     "pseudo_expected.mem", "lut_header.bin", "lut_left.bin",
                     "lut_right.bin", "lut_left.mem", "lut_right.mem", "manifest.json"):
            assert os.path.exists(os.path.join(out, name)), name
        raw_l_mem = G.read_memh(os.path.join(out, "raw_l.mem"))
        assert len(raw_l_mem) == 19200
        assert G.beats_to_bytes_le(raw_l_mem) == open(os.path.join(out, "raw_l.bin"), "rb").read()
        exp_mem = G.read_memh(os.path.join(out, "pseudo_expected.mem"))
        words_mem = G.read_memh(os.path.join(out, "pseudo_result_words.mem"))
        lmask = G.beats_to_bytes_le(G.read_memh(os.path.join(out, "corr_l_mask.mem")))
        rmask = G.beats_to_bytes_le(G.read_memh(os.path.join(out, "corr_r_mask.mem")))
        assert len(words_mem) == 307200 and len(lmask) == 38400 and len(rmask) == 38400
        exp = G.pseudo_expected_pixels(words_mem, lmask, rmask)
        assert exp_mem == G.pseudo_frame_beats(exp)
        import crc32 as C
        hdr = open(os.path.join(out, "lut_header.bin"), "rb").read()
        lutl = open(os.path.join(out, "lut_left.bin"), "rb").read()
        lutr = open(os.path.join(out, "lut_right.bin"), "rb").read()
        li = G.LutImage(hdr, lutl, lutr)
        assert li.header_ok() and li.data_ok()
        assert man["lut_left_crc32"] == li.left_crc == C.crc32(lutl)
        assert man["pseudo_expected_crc32"] == C.crc32(open(os.path.join(out, "pseudo_expected.bin"), "rb").read())
        assert man["pseudo_valid_pixels"] == sum(1 for p in exp if p)
        assert man["raw_l_crc32"] == C.crc32(open(os.path.join(out, "raw_l.bin"), "rb").read())
        assert G.read_memh(os.path.join(out, "lut_left.mem")) == G.bytes_to_beats_le(lutl)


# ===========================================================================
# axi_vip import / factory surface (real 256-bit tests run in p0_smoke)
# ===========================================================================
@test_case
def test_axi_vip_surface():
    import axi_vip as A
    import cocotbext.axi as X
    import cocotb
    assert cocotb.__version__ == "2.1.0", cocotb.__version__
    assert A.COCOTBEXT_AXI_TESTED_VERSION == "0.1.28"
    ver = getattr(X, "__version__", None)
    assert ver == "0.1.28", f"cocotbext-axi version {ver}"
    for name in ("make_axi_bus", "attach_axi_ram", "attach_axi_master",
                 "attach_axil_master", "attach_axil_ram", "AxiMonitor"):
        assert callable(getattr(A, name)), name
    for name in ("AxiBus", "AxiMaster", "AxiRam", "AxiLiteMaster", "AxiLiteRam"):
        assert hasattr(X, name), name
    # _MappedEntity proxies canonical names onto actual DUT attrs (no simulator needed)
    class _Sig:
        def __init__(self, v): self.value = v
        def __repr__(self): return f"_Sig({self.value})"
    class _Dut:
        _name = "dut"; _log = None
        awid = _Sig(1); awaddr = _Sig(2)
    m = A._MappedEntity(_Dut(), {"awid": "awid", "awaddr": "awaddr"})
    assert m.awid.value == 1 and "awid" in dir(m) and m._name == "dut"
    try:
        A._MappedEntity(_Dut(), {"awid": "does_not_exist"})
    except AttributeError:
        pass
    else:
        raise AssertionError("missing DUT signal in mapping must raise")


def main() -> int:
    print(f"cocotb/lib selftest  {time.strftime('%Y-%m-%d %H:%M:%S')}  "
          f"python={platform.python_version()}  platform={platform.platform()}")
    print(f"lib dir: {HERE}")
    rc = run_all()
    print(f"RESULT: {'PASS' if rc == 0 else 'FAIL'} exit={rc}")
    return rc


if __name__ == "__main__":
    sys.exit(main())
