"""DVP 8-bit RGB565 camera source, pattern generators and stream decoder.

Matches soc_dvp_capture.sv (SOC_SPEC 7.2):
  * pclk domain; DUT samples din/href/vref on rising pclk edges.
  * vref RISING edge = frame boundary: it closes the previous captured frame
    (EOF entry) and starts a new one (SOF entry when past WARMUP_FRAMES).
  * href high = valid bytes; two bytes per pixel, FIRST byte = RGB565 high byte.
  * 16 pixels per 256-bit beat, pixel 0 in bits [15:0] (little-endian stream).

Signal timing used by :class:`DvpSource`: inputs are driven on the FALLING
edge of pclk so they are stable for the next rising sampling edge.  Each
``(vref, href, din)`` sample produced by the pure generators here corresponds
to exactly one pclk rising edge.

Frame plan semantics (see old cam_tb/tb_dvp_capture.sv):
    frame 0 = vref pulse only (warm-up) -> frame 1 = lines -> vref pulse ...
A vref pulse *starts* the frame whose lines follow, and *ends* the previous
one.  Use ``await src.send_frames([None]*WARMUP + [frame], trailing_vref=True)``
to emit WARMUP empty frames, one real frame, and a final vref pulse that
flushes its EOF/SOF.  See also ``DvpSource.send_frame`` / ``pulse_vref``.

Pure-Python helpers (selftest / offline golden):
    make_frame(kind, seed, width, height, ...)  -> list[list[int]] rows of RGB565
    pulse_samples(vref_cycles, vblank_cycles)   -> [(vref, href, din), ...]
    line_samples(row, n_pixels, hblank_cycles)  -> samples for one href line
    frame_line_samples(frame, ...)              -> samples for all lines
    frame_beats(frame)                          -> 19200 256-bit ints (pixel0 in [15:0])
    decode_dvp_samples(samples, warmup_frames)  -> list of SOF/beat/EOF entries
                                                   (mirrors the RTL exactly)

Anomaly injection (DvpSource.send_frame / send_lines):
    line_lengths={y: n}  : override pixel count of line y (short or long line;
                           long lines wrap the row data).
    missing_lines={y,..} : omit those href lines entirely (no bytes, no line++).
    hblank_cycles / vref_cycles / vblank_cycles : shrink/stretch blanking.
    max_lines=k          : stop after k lines (then let the caller pulse vref
                           early to test "early vref").
"""

from __future__ import annotations

import random
from typing import Callable, Iterable, Optional, Sequence

import cocotb
from cocotb.triggers import FallingEdge, RisingEdge

__all__ = [
    "WIDTH", "HEIGHT", "PIXELS", "PIXELS_PER_BEAT", "BEATS_PER_FRAME", "BEATS_PER_ROW",
    "make_frame", "flatten_frame", "frame_beats", "beat_pixels", "pixels_to_bytes",
    "pulse_samples", "line_samples", "frame_line_samples", "decode_dvp_samples",
    "DvpSource",
]

WIDTH = 640
HEIGHT = 480
PIXELS = WIDTH * HEIGHT
PIXELS_PER_BEAT = 16
BEATS_PER_ROW = WIDTH // PIXELS_PER_BEAT      # 40
BEATS_PER_FRAME = PIXELS // PIXELS_PER_BEAT   # 19200


# ----------------------------------------------------------------------------
# patterns / packing
# ----------------------------------------------------------------------------
def make_frame(kind: str = "random", seed: int = 0, width: int = WIDTH,
               height: int = HEIGHT, value: int = 0x0000) -> list[list[int]]:
    """Build a ``height`` x ``width`` frame of RGB565 ints.

    kinds:
      random   -- random.Random(seed) uniform 0..0xFFFF (deterministic per seed)
      solid    -- every pixel = value
      gradient -- px = ((y * 16 + x) & 0xFFFF)  (ramp through all 16-bit values)
      rows     -- px = (((y & 31) << 11) | ((x & 63) << 5) | ((x + y) & 31))
      checker  -- two alternating colours (value and value ^ 0xFFFF)
      ramp     -- px = (y * width + x) & 0xFFFF
    """
    kind = kind.lower()
    rng = random.Random(seed)
    frame: list[list[int]] = []
    for y in range(height):
        if kind == "random":
            row = [rng.randrange(0x10000) for _ in range(width)]
        elif kind == "solid":
            row = [value & 0xFFFF] * width
        elif kind == "gradient":
            row = [((y * 16 + x) & 0xFFFF) for x in range(width)]
        elif kind == "rows":
            row = [(((y & 31) << 11) | ((x & 63) << 5) | ((x + y) & 31)) for x in range(width)]
        elif kind == "checker":
            row = [(value if ((x + y) & 1) == 0 else (value ^ 0xFFFF)) & 0xFFFF
                   for x in range(width)]
        elif kind == "ramp":
            row = [(y * width + x) & 0xFFFF for x in range(width)]
        else:
            raise ValueError(f"unknown frame kind: {kind!r}")
        frame.append(row)
    return frame


def flatten_frame(frame: Sequence[Sequence[int]]) -> list[int]:
    out: list[int] = []
    for row in frame:
        out.extend(int(p) & 0xFFFF for p in row)
    return out


def pixels_to_bytes(pixels: Iterable[int]) -> bytes:
    """RGB565 pixel list -> DVP byte stream, high byte first per pixel."""
    buf = bytearray()
    for p in pixels:
        p = int(p) & 0xFFFF
        buf.append((p >> 8) & 0xFF)
        buf.append(p & 0xFF)
    return bytes(buf)


def frame_beats(frame: Sequence[Sequence[int]], width: int = WIDTH) -> list[int]:
    """Pack a frame into 256-bit beat ints, 16 px/beat, pixel0 in bits[15:0]."""
    flat = flatten_frame(frame) if frame and isinstance(frame[0], (list, tuple)) else list(frame)
    beats: list[int] = []
    for k in range(0, len(flat) - len(flat) % PIXELS_PER_BEAT, PIXELS_PER_BEAT):
        v = 0
        for j in range(PIXELS_PER_BEAT):
            v |= (int(flat[k + j]) & 0xFFFF) << (16 * j)
        beats.append(v)
    return beats


def beat_pixels(beat: int, n: int = PIXELS_PER_BEAT) -> list[int]:
    """Unpack 16 RGB565 pixels from a 256-bit beat (pixel0 in [15:0])."""
    return [(int(beat) >> (16 * j)) & 0xFFFF for j in range(n)]


# ----------------------------------------------------------------------------
# pure waveform generators: one tuple per pclk rising edge
# ----------------------------------------------------------------------------
def pulse_samples(vref_cycles: int = 4, vblank_cycles: int = 4):
    """vref high for vref_cycles, then all-low for vblank_cycles."""
    out = [(1, 0, 0)] * int(vref_cycles) + [(0, 0, 0)] * int(vblank_cycles)
    return out


def line_samples(row: Sequence[int], n_pixels: Optional[int] = None,
                 hblank_cycles: int = 2, vref_level: int = 0):
    """One href line: 2 cycles per pixel (hi, lo), then href low blanking."""
    row = list(row)
    if not row:
        raise ValueError("empty row")
    n = len(row) if n_pixels is None else int(n_pixels)
    out = []
    for x in range(n):
        p = int(row[x % len(row)]) & 0xFFFF
        out.append((vref_level, 1, (p >> 8) & 0xFF))
        out.append((vref_level, 1, p & 0xFF))
    out.extend([(vref_level, 0, 0)] * int(hblank_cycles))
    return out


def frame_line_samples(
    frame: Sequence[Sequence[int]],
    *,
    line_lengths: Optional[dict[int, int]] = None,
    missing_lines: Iterable[int] = (),
    hblank_cycles: int = 2,
    max_lines: Optional[int] = None,
    vblank_between_lines: int = 0,
):
    """All ``(vref=0, href, din)`` samples for the lines of a frame."""
    missing = set(int(y) for y in missing_lines)
    line_lengths = line_lengths or {}
    out: list[tuple[int, int, int]] = []
    for y, row in enumerate(frame):
        if max_lines is not None and y >= int(max_lines):
            break
        if y in missing:
            # a missing line produces no href and no bytes
            out.extend([(0, 0, 0)] * int(hblank_cycles))
            continue
        out.extend(line_samples(row, line_lengths.get(y), hblank_cycles))
        out.extend([(0, 0, 0)] * int(vblank_between_lines))
    return out


# ----------------------------------------------------------------------------
# RTL-faithful decoder (pure Python, used by selftest and offline checks)
# ----------------------------------------------------------------------------
def decode_dvp_samples(samples: Iterable[Sequence[int]], warmup_frames: int = 0,
                       wfull: Optional[Iterable[bool]] = None) -> list[dict]:
    """Decode per-pclk ``(vref, href, din)`` samples like soc_dvp_capture.sv.

    Assumes ``enable`` has been high for >= 2 pclk cycles before the stream
    (en2=1) and rst_n released.  Returns a list of entries in wpush order:
        {"type": "sof", "seq": frame_index}
        {"type": "beat", "data": 256-bit int, "pixels": [16 RGB565]}
        {"type": "eof", "pix": n, "lines": n, "beats": n, "err": ovf_flag}
    ``wfull`` is an optional per-sample iterable of FIFO-full levels (checked
    when a beat is pushed, as in the RTL: ``if (wfull) ovf <= 1``).
    """
    wf_iter = iter(wfull) if wfull is not None else None
    vref_d = 0
    href_d = 0
    next_idx = 0
    capturing = False
    pix_cnt = 0
    line_cnt = 0
    beat_cnt = 0
    ovf = False
    byte_phase = False
    hi_byte = 0
    beat_sr = 0
    pix_in_beat = 0
    sof_pend = False
    sof_val = 0
    entries: list[dict] = []

    for sample in samples:
        vref, href, din = int(sample[0]) & 1, int(sample[1]) & 1, int(sample[2]) & 0xFF
        full = bool(next(wf_iter, False)) if wf_iter is not None else False
        vref_rise = bool(vref and not vref_d)
        href_rise = bool(href and not href_d)
        # RTL order: vref_d/href_d update every cycle before the branch logic
        vref_d, href_d = vref, href

        if sof_pend:
            entries.append({"type": "sof", "seq": sof_val})
            sof_pend = False
        elif vref_rise:
            if capturing:
                entries.append({"type": "eof", "pix": pix_cnt, "lines": line_cnt,
                                "beats": beat_cnt, "err": 1 if ovf else 0})
            # start of frame `next_idx`
            capturing = next_idx >= warmup_frames
            if next_idx >= warmup_frames:
                sof_pend = True
                sof_val = next_idx
            next_idx += 1
            pix_cnt = 0
            line_cnt = 0
            beat_cnt = 0
            ovf = False
            beat_sr = 0
            pix_in_beat = 0
            byte_phase = False
        elif capturing:
            if href_rise:
                line_cnt += 1
            if href:
                if not byte_phase:
                    hi_byte = din
                    byte_phase = True
                else:
                    byte_phase = False
                    pix_cnt += 1
                    pixel = (hi_byte << 8) | din
                    if pix_in_beat == 15:
                        # RTL: wdata = {tag, hi, lo, beat_sr[255:16]}
                        data = (pixel << 240) | (beat_sr >> 16)
                        entries.append({"type": "beat", "data": data,
                                        "pixels": beat_pixels(data)})
                        if full:
                            ovf = True
                        beat_sr = 0
                        pix_in_beat = 0
                        beat_cnt += 1
                    else:
                        beat_sr = (pixel << 240) | (beat_sr >> 16)
                        pix_in_beat += 1
            else:
                byte_phase = False
    return entries


def entries_to_words(entries: list[dict]) -> list[int]:
    """Convert decoded entries to the 264-bit FIFO wdata ints ({tag[7:0], data})."""
    words = []
    for e in entries:
        if e["type"] == "sof":
            words.append((0x01 << 256) | (e["seq"] & 0xFFFF))
        elif e["type"] == "beat":
            words.append(e["data"] & ((1 << 256) - 1))
        elif e["type"] == "eof":
            payload = ((e["err"] & 0xFF) << 52) | ((e["beats"] & 0xFFFF) << 36) | \
                      ((e["lines"] & 0xFFFF) << 20) | (e["pix"] & 0xFFFFF)
            words.append((0x02 << 256) | payload)
    return words


# ----------------------------------------------------------------------------
# cocotb source
# ----------------------------------------------------------------------------
class DvpSource:
    """Drive pclk/vref/href/din of soc_dvp_capture (parallel camera input)."""

    def __init__(self, pclk, vref, href, din, *, vref_cycles: int = 4,
                 vblank_cycles: int = 4, hblank_cycles: int = 2):
        self.pclk = pclk
        self.vref = vref
        self.href = href
        self.din = din
        self.vref_cycles = int(vref_cycles)
        self.vblank_cycles = int(vblank_cycles)
        self.hblank_cycles = int(hblank_cycles)
        self.frames_started = 0
        self.cycles_driven = 0
        self._started = False

    def _idle_now(self) -> None:
        self.vref.value = 0
        self.href.value = 0
        self.din.value = 0

    async def _send_samples(self, samples: Iterable[Sequence[int]]) -> None:
        """Drive samples; each one is applied at the falling edge before its rising edge."""
        if not self._started:
            # set initial idle levels, then align to the next falling edge
            self._idle_now()
            self._started = True
            await RisingEdge(self.pclk)
        for (v, h, d) in samples:
            await FallingEdge(self.pclk)
            self.vref.value = int(v) & 1
            self.href.value = int(h) & 1
            self.din.value = int(d) & 0xFF
            self.cycles_driven += 1

    async def pulse_vref(self) -> None:
        """One vref pulse: ends the previous frame and starts the next (empty) one."""
        await self._send_samples(pulse_samples(self.vref_cycles, self.vblank_cycles))
        self.frames_started += 1

    async def send_lines(self, frame: Sequence[Sequence[int]], *,
                         line_lengths: Optional[dict[int, int]] = None,
                         missing_lines: Iterable[int] = (),
                         hblank_cycles: Optional[int] = None,
                         max_lines: Optional[int] = None,
                         vblank_between_lines: int = 0) -> None:
        samples = frame_line_samples(
            frame,
            line_lengths=line_lengths,
            missing_lines=missing_lines,
            hblank_cycles=self.hblank_cycles if hblank_cycles is None else hblank_cycles,
            max_lines=max_lines,
            vblank_between_lines=vblank_between_lines,
        )
        await self._send_samples(samples)

    async def send_frame(self, frame: Optional[Sequence[Sequence[int]]], *,
                         vref_pulse: bool = True,
                         line_lengths: Optional[dict[int, int]] = None,
                         missing_lines: Iterable[int] = (),
                         hblank_cycles: Optional[int] = None,
                         max_lines: Optional[int] = None,
                         vblank_between_lines: int = 0) -> None:
        """Optionally pulse vref (starts this frame) then send its lines.

        ``frame=None`` sends only the vref pulse (an empty/warm-up frame).
        """
        if vref_pulse:
            await self.pulse_vref()
        if frame is not None:
            await self.send_lines(frame, line_lengths=line_lengths,
                                  missing_lines=missing_lines,
                                  hblank_cycles=hblank_cycles,
                                  max_lines=max_lines,
                                  vblank_between_lines=vblank_between_lines)

    async def send_frames(self, frames: Iterable[Optional[Sequence[Sequence[int]]]],
                          *, trailing_vref: bool = True,
                          **per_frame_kwargs) -> None:
        """Send a sequence of frames, each preceded by a vref pulse.

        With ``trailing_vref=True`` (default) a final vref pulse is emitted so
        the last frame's EOF (and next SOF) is produced by the DUT.
        """
        for f in frames:
            await self.send_frame(f, **per_frame_kwargs)
        if trailing_vref:
            await self.pulse_vref()

    def finish(self):
        """Stop driving: return lines to idle (call after all frames are sent)."""
        self._idle_now()
