"""UART 115200 8N1 host driver / monitor and line parser for cocotb tests.

Design (P1-07, SOC_SPEC 13):
  * 115200 baud, 8 data bits LSB-first, no parity, 1 stop bit; idle = 1.
  * ``UartHost`` drives the DUT's ``rxd`` input.  Two timing modes:
      - timer mode (default): ``await Timer(T_bit, unit="ns")`` with
        T_bit = 1e9 / baud = 8680.555... ns.  Works with any DUT clock.
      - clock mode (``clock=..., clks_per_bit=N``): each bit lasts N rising
        edges of the given clock.  Use the DUT's own divider: e.g. for
        soc_uart_rx with CLK_HZ=27e6, BAUD=115200 -> DIV=round(27e6/115200)=234;
        for CLK_HZ=100e6 -> DIV=868.  ``clks_per_bit`` may be a float >= 1
        (a fractional accumulator keeps exact average bit rate).
  * ``UartMonitor`` samples the DUT's ``txd`` at bit centres (Timer-based,
    T_bit from ``baud``), decodes bytes, counts framing errors, and splits the
    byte stream into lines on '\\n' (trailing '\\r' stripped).
  * Pure-Python helpers (no simulator needed): ``encode_uart_byte``,
  ``decode_uart_bits``, ``LineParser`` -- used by selftest.py.

Typical cocotb usage
--------------------
    host = UartHost(dut.rxd, baud=115200)
    mon  = UartMonitor(dut.txd, baud=115200)
    cocotb.start_soon(mon.run())
    await host.send(b"PING\\r\\n")
    line = await mon.get_line(timeout_ns=2_000_000)   # "OK PONG"
    await host.send_line("VERSION?")                   # appends \\r\\n
    await mon.expect_line("OK VERSION 0.12", timeout_ns=2_000_000)

Note: a reply is reported as one line WITHOUT the trailing "\\r\\n"; if the test
must check the exact wire bytes, inspect ``mon.bytes`` / ``mon.raw_lines``
(``raw_lines`` keeps the original terminator, e.g. b"OK PONG\\r\\n").
"""

from __future__ import annotations

import re
from typing import Iterable, Optional, Sequence

import cocotb
from cocotb.triggers import Event, FallingEdge, First, RisingEdge, Timer
from cocotb.utils import get_sim_time

__all__ = [
    "DEFAULT_BAUD", "bit_time_ns", "encode_uart_byte", "decode_uart_bits",
    "LineParser", "UartHost", "UartMonitor",
]

DEFAULT_BAUD = 115200


def bit_time_ns(baud: int = DEFAULT_BAUD) -> float:
    return 1_000_000_000.0 / float(baud)


def encode_uart_byte(value: int, stop_bits: int = 1, stop_level: int = 1) -> list[int]:
    """Return line levels sampled at bit centres: [start, d0..d7, stop...]."""
    value = int(value) & 0xFF
    bits = [0]
    for i in range(8):
        bits.append((value >> i) & 1)
    bits.extend([1 if stop_level else 0] * int(stop_bits))
    return bits


def decode_uart_bits(bits: Sequence[int]) -> tuple[int, bool]:
    """Decode centre-sampled bit levels starting at the start bit.

    Returns ``(value, framing_ok)``; framing_ok is True when the stop bit (the
    first stop bit, bit index 9) is 1.  Raises ValueError if fewer than 10
    levels or the start bit is not 0.
    """
    b = [int(x) & 1 for x in bits]
    if len(b) < 10:
        raise ValueError("need at least 10 bit levels (start + 8 data + stop)")
    if b[0] != 0:
        raise ValueError("start bit is not low")
    value = 0
    for i in range(8):
        value |= b[1 + i] << i
    return value, (b[9] == 1)


class LineParser:
    """Incremental byte-stream -> text line splitter.

    Lines end at '\\n'; one trailing '\\r' is removed.  ``raw_lines`` keeps the
    exact bytes including the terminator.  Non-ASCII bytes are decoded as
    latin-1 so parser state is never lost.
    """

    def __init__(self, skip_empty: bool = False) -> None:
        self._buf = bytearray()
        self.lines: list[str] = []
        self.raw_lines: list[bytes] = []
        self.skip_empty = skip_empty

    def feed(self, data) -> list[str]:
        """Feed a bytes-like object or one int; returns newly completed lines."""
        if isinstance(data, int):
            data = bytes([data & 0xFF])
        new: list[str] = []
        for byte in bytes(data):
            self._buf.append(byte)
            if byte == 0x0A:
                raw = bytes(self._buf)
                self._buf.clear()
                text = raw[:-1].decode("latin-1")
                if text.endswith("\r"):
                    text = text[:-1]
                if self.skip_empty and text == "":
                    continue
                self.lines.append(text)
                self.raw_lines.append(raw)
                new.append(text)
        return new

    @property
    def pending(self) -> bytes:
        return bytes(self._buf)

    def clear(self) -> None:
        self._buf.clear()
        self.lines.clear()
        self.raw_lines.clear()


def _time_ns() -> float:
    return float(get_sim_time(unit="ns"))


class UartHost:
    """Drive a UART RX line (host TX -> DUT RXD)."""

    def __init__(
        self,
        rxd_signal,
        *,
        baud: int = DEFAULT_BAUD,
        bit_time: Optional[float] = None,
        clock=None,
        clks_per_bit: Optional[float] = None,
        idle_level: int = 1,
        echo=None,
    ) -> None:
        self.rxd = rxd_signal
        self.baud = baud
        self.bit_time_ns = float(bit_time) if bit_time is not None else bit_time_ns(baud)
        self.clock = clock
        self.clks_per_bit = float(clks_per_bit) if clks_per_bit is not None else None
        self.idle_level = 1 if idle_level else 0
        self._frac = 0.0
        self.sent_bytes: list[int] = []
        self.rxd.value = self.idle_level

    # -- timing --------------------------------------------------------
    async def _wait_bit(self) -> None:
        if self.clks_per_bit is not None and self.clock is not None:
            n = int(self.clks_per_bit + self._frac)
            self._frac = self.clks_per_bit + self._frac - n
            for _ in range(n):
                await RisingEdge(self.clock)
        else:
            await Timer(self.bit_time_ns, unit="ns")

    async def _align(self) -> None:
        """Align start-bit assertion to a clock edge when in clock mode."""
        if self.clks_per_bit is not None and self.clock is not None:
            await RisingEdge(self.clock)

    # -- driving -------------------------------------------------------
    async def send_byte(self, value: int, *, stop_bits: int = 1, stop_level: int = 1,
                        start_level: int = 0) -> None:
        """Drive one 8N1 frame: start, 8 data bits LSB-first, stop bit(s)."""
        value = int(value) & 0xFF
        # [start (low), d0..d7 LSB-first, stop...]
        bits = [0] + [(value >> i) & 1 for i in range(8)] + [1 if stop_level else 0] * int(stop_bits)
        # drop any fractional residue so every byte starts phase aligned
        self._frac = 0.0
        await self._align()
        for b in bits:
            self.rxd.value = b
            await self._wait_bit()
        self.rxd.value = self.idle_level
        self.sent_bytes.append(value)

    async def send(self, data, *, chunk_size: int = 0) -> None:
        """Send bytes (bytes/bytearray/list[int]) or str (latin-1 encoded)."""
        if isinstance(data, str):
            data = data.encode("latin-1")
        for b in bytes(data):
            await self.send_byte(b)

    async def send_line(self, text: str, eol: str = "\r\n") -> None:
        await self.send((text + eol).encode("latin-1"))

    async def send_bad_frame(self, value: int, *, stop_level: int = 0) -> None:
        """Send a frame with a deliberately wrong stop bit (framing error)."""
        await self.send_byte(value, stop_level=stop_level)

    async def idle(self, bits: float = 1.0) -> None:
        """Keep the line idle for ``bits`` bit times."""
        self.rxd.value = self.idle_level
        await Timer(bits * self.bit_time_ns, unit="ns")


class UartMonitor:
    """Sample a UART TX line (DUT TXD -> host RX) and collect lines/bytes."""

    def __init__(
        self,
        rxd_signal,
        *,
        baud: int = DEFAULT_BAUD,
        bit_time: Optional[float] = None,
        idle_level: int = 1,
        skip_empty: bool = False,
    ) -> None:
        self.rxd = rxd_signal
        self.baud = baud
        self.bit_time_ns = float(bit_time) if bit_time is not None else bit_time_ns(baud)
        self.idle_level = 1 if idle_level else 0
        self.parser = LineParser(skip_empty=skip_empty)
        self.bytes: list[int] = []           # every decoded byte (good or bad stop)
        self.good_bytes: list[int] = []
        self.framing_errors: list[tuple[float, int]] = []  # (time_ns, byte)
        self.glitches: int = 0
        self.on_byte = None                  # optional callback(value, framing_ok)
        self._line_event = Event()
        self._byte_event = Event()
        self._cursor = 0
        self._task = None

    @property
    def lines(self) -> list[str]:
        return self.parser.lines

    @property
    def raw_lines(self) -> list[bytes]:
        return self.parser.raw_lines

    def start(self):
        """Start the background sampler: ``mon.start()`` or ``cocotb.start_soon(mon.run())``."""
        self._task = cocotb.start_soon(self.run())
        return self._task

    async def run(self) -> None:
        rxd = self.rxd
        tbit = self.bit_time_ns
        while True:
            await FallingEdge(rxd)
            # wait to the centre of the start bit
            await Timer(tbit / 2.0, unit="ns")
            if int(rxd.value) != 0:
                self.glitches += 1
                continue
            value = 0
            for i in range(8):
                await Timer(tbit, unit="ns")
                value |= (int(rxd.value) & 1) << i
            await Timer(tbit, unit="ns")
            stop = int(rxd.value) & 1
            ok = stop == 1
            self.bytes.append(value)
            if ok:
                self.good_bytes.append(value)
            else:
                self.framing_errors.append((_time_ns(), value))
            self.parser.feed([value])
            if self.on_byte is not None:
                self.on_byte(value, ok)
            self._byte_event.set()
            self._line_event.set()

    def _reset_events(self) -> None:
        self._line_event.clear()
        self._byte_event.clear()

    async def get_line(self, timeout_ns: Optional[float] = None, predicate=None) -> Optional[str]:
        """Pop the next completed line (optionally matching predicate).

        Returns None on timeout.  Lines are consumed in order; a line that does
        not satisfy ``predicate`` is discarded (use ``wait_line`` to peek).
        """
        deadline = None if timeout_ns is None else _time_ns() + float(timeout_ns)
        while True:
            while self._cursor < len(self.parser.lines):
                line = self.parser.lines[self._cursor]
                self._cursor += 1
                if predicate is None or predicate(line):
                    return line
            if deadline is not None and _time_ns() >= deadline:
                return None
            self._line_event.clear()
            # re-check after clearing to avoid a lost wake-up
            if self._cursor < len(self.parser.lines):
                continue
            if deadline is None:
                await self._line_event.wait()
            else:
                remaining = deadline - _time_ns()
                if remaining <= 0:
                    return None
                await First(self._line_event.wait(), Timer(remaining, unit="ns"))

    async def wait_line(self, predicate=None, timeout_ns: Optional[float] = None) -> Optional[str]:
        """Wait for a line matching predicate.

        Lines before the match are consumed as well; the matching line is
        returned (``None`` on timeout).  ``predicate`` may be a callable, or a
        string prefix.  Use ``predicate=None`` to get the next line.
        """
        if isinstance(predicate, str):
            prefix = predicate
            predicate = lambda s: s.startswith(prefix)
        deadline = None if timeout_ns is None else _time_ns() + float(timeout_ns)
        while True:
            for i in range(self._cursor, len(self.parser.lines)):
                line = self.parser.lines[i]
                if predicate is None or predicate(line):
                    self._cursor = i + 1
                    return line
            if deadline is not None and _time_ns() >= deadline:
                return None
            self._line_event.clear()
            if any((predicate is None or predicate(s))
                   for s in self.parser.lines[self._cursor:]):
                continue
            if deadline is None:
                await self._line_event.wait()
            else:
                remaining = deadline - _time_ns()
                if remaining <= 0:
                    return None
                await First(self._line_event.wait(), Timer(remaining, unit="ns"))

    async def expect_line(self, expected: str, timeout_ns: Optional[float] = None) -> str:
        """Wait for the next line and assert it equals ``expected`` (raises AssertionError)."""
        line = await self.get_line(timeout_ns=timeout_ns)
        if line is None:
            raise AssertionError(f"UART reply timeout; expected {expected!r}; pending={self.parser.pending!r}")
        if line != expected:
            raise AssertionError(f"UART reply mismatch: got {line!r}, expected {expected!r}")
        return line

    async def expect_line_regex(self, pattern: str, timeout_ns: Optional[float] = None) -> str:
        regex = re.compile(pattern)
        line = await self.wait_line(lambda s: regex.search(s) is not None, timeout_ns=timeout_ns)
        if line is None:
            raise AssertionError(f"UART reply timeout; no line matching {pattern!r}")
        return line

    def clear(self) -> None:
        self.bytes.clear()
        self.good_bytes.clear()
        self.framing_errors.clear()
        self.parser.clear()
        self._cursor = 0


if __name__ == "__main__":
    for v in (0x00, 0x55, 0xAA, 0xFF, 0x3C):
        bits = encode_uart_byte(v)
        assert len(bits) == 10
        got, ok = decode_uart_bits(bits)
        assert ok and got == v
    print("uart pure-python self-test OK")
