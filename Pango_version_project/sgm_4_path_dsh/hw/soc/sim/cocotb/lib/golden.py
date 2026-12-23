"""Golden models, test-image generators and expected values for the SGM SoC sims.

Reused by P1 (cocotb), P3/P4 (Verilator) and offline image export.  All
formats/addresses follow SOC_SPEC.md sections 6, 9, 11 and appendix A and
SIM_PLAN.md appendix B.  Pure Python, deterministic with a fixed seed.

Memory map (byte addresses, 256-bit beats = 32 B, little-endian):
    RAW_CAM0  0x0000_0000  4 slots x 0x0010_0000 (payload 0x9_6000)
    RAW_CAM1  0x0040_0000  4 slots x 0x0010_0000
    CORR_L    0x0080_0000  gray 307200 B @+0, mask 38400 B @+0x4B000
    CORR_R    0x0088_0000  same
    LUT_L     0x0090_0000  614400 B  ({dx int8, dy int8} per pixel, Q4.3)
    LUT_R     0x00A0_0000  614400 B
    PSEUDO    0x00B0_0000  3 slots x 0x0010_0000 (payload 0x9_6000)
Flash map:
    header    0x0100_0000  64 B
    LUT_L     0x0100_1000  614400 B
    LUT_R     0x0109_7000  614400 B

Main entry points
-----------------
    raw_frame_bytes(pixels) / raw_frame_beats(pixels) / unpack_raw_beats(beats)
    corr_mask_bytes(valid) / corr_gray_bytes(gray) / corr_beats(gray, valid)
    result_word(disp_final, filled) / pseudo_result_words(kind, seed)
    pseudo_masks(kind, seed) -> (lmask_bytes, rmask_bytes)
    pseudo_expected_pixels(result_words, lmask, rmask) -> [RGB565]*307200
    pseudo_frame_beats(pixels) / pseudo_frame_bytes(pixels)
    build_lut_image(left=None, right=None, seed=None, header_overrides=None) -> LutImage
    build_lut_header(left_crc, right_crc, **overrides) -> bytes (64 B)
    display_expected_pixel(x, y, raw_l=..., raw_r=..., pseudo=..., valid_l=...)
    write_memh(path, words, width=256) / read_memh(path)
    export_golden_set(outdir, seed=1) or CLI: python3 golden.py --out DIR --seed 1
"""

from __future__ import annotations

import argparse
import json
import os
import random
import struct
from dataclasses import dataclass, field
from functools import cached_property
from typing import Callable, Iterable, Optional, Sequence, Union

from crc32 import crc32
from jet32 import JET32, disparity_index

__all__ = [
    # geometry / map constants
    "WIDTH", "HEIGHT", "PIXELS", "BEAT_BYTES", "BEAT_BITS",
    "RAW_CAM0_BASE", "RAW_CAM1_BASE", "RAW_SLOT_STRIDE", "RAW_SLOT_PAYLOAD",
    "RAW_SLOTS", "CORR_L_BASE", "CORR_R_BASE", "CORR_STRIDE", "MASK_OFFSET",
    "LUT_L_BASE", "LUT_R_BASE", "LUT_BYTES", "PSEUDO_BASE", "PSEUDO_SLOT_STRIDE",
    "PSEUDO_SLOTS", "GRAY_BYTES", "MASK_BYTES", "RAW_BYTES", "RAW_BEATS",
    "BEATS_PER_ROW", "BEATS_PER_FRAME", "CORR_GRAY_BEATS", "CORR_MASK_BEATS",
    "FLASH_HDR_ADDR", "FLASH_LUT_L_ADDR", "FLASH_LUT_R_ADDR", "HDR_SIZE",
    # raw
    "raw_frame_bytes", "raw_frame_beats", "unpack_raw_beats", "unpack_raw_bytes",
    # corr
    "corr_mask_bytes", "corr_gray_bytes", "corr_mask_beats", "corr_gray_beats",
    "corr_beats", "mask_bit",
    # pseudo
    "result_word", "pseudo_result_words", "pseudo_result_words_oldtb",
    "pseudo_masks", "pseudo_expected_pixels", "pseudo_frame_beats", "pseudo_frame_bytes",
    # lut
    "LutImage", "build_lut_header", "build_lut_image", "identity_lut", "random_lut",
    # display
    "DISPLAY_REGIONS", "display_expected_pixel",
    # misc
    "rgb565_pack", "rgb565_unpack", "rgb565_to_rgb888", "Rgb565Image",
    "bytes_to_beats_le", "beats_to_bytes_le", "beats_to_words32", "words32_to_beats",
    "write_memh", "read_memh", "export_golden_set",
]

# ---------------------------------------------------------------------------
# constants
# ---------------------------------------------------------------------------
WIDTH = 640
HEIGHT = 480
PIXELS = WIDTH * HEIGHT                       # 307200
PIXELS_PER_BEAT = 16
BEAT_BYTES = 32
BEAT_BITS = 256
BEATS_PER_ROW = WIDTH // PIXELS_PER_BEAT      # 40
BEATS_PER_FRAME = PIXELS // PIXELS_PER_BEAT   # 19200

RAW_CAM0_BASE = 0x0000_0000
RAW_CAM1_BASE = 0x0040_0000
RAW_SLOT_STRIDE = 0x0010_0000
RAW_SLOT_PAYLOAD = 0x0009_6000
RAW_SLOTS = 4
RAW_BYTES = 0x0009_6000                       # 614400
RAW_BEATS = RAW_BYTES // BEAT_BYTES           # 19200

CORR_L_BASE = 0x0080_0000
CORR_R_BASE = 0x0088_0000
CORR_STRIDE = 0x0008_0000
GRAY_BYTES = 307200
MASK_BYTES = 38400                            # 0x9600
MASK_OFFSET = 0x0004_B000
CORR_GRAY_BEATS = GRAY_BYTES // BEAT_BYTES    # 9600
CORR_MASK_BEATS = MASK_BYTES // BEAT_BYTES    # 1200

LUT_L_BASE = 0x0090_0000
LUT_R_BASE = 0x00A0_0000
LUT_BYTES = 614400                            # 0x9_6000
PSEUDO_BASE = 0x00B0_0000
PSEUDO_SLOT_STRIDE = 0x0010_0000
PSEUDO_SLOTS = 3

FLASH_HDR_ADDR = 0x0100_0000
FLASH_LUT_L_ADDR = 0x0100_1000
FLASH_LUT_R_ADDR = 0x0109_7000
HDR_SIZE = 64
HDR_MAGIC = b"SGLT"

# display layout (SOC_SPEC 11.2): (x0, y0, width, height) inside the 1920x1080 active area
DISPLAY_REGIONS = {
    "raw_l": (160, 32, 640, 480),
    "raw_r": (1120, 32, 640, 480),
    "pseudo": (160, 562, 640, 480),
}
DISPLAY_ACTIVE_W = 1920
DISPLAY_ACTIVE_H = 1080


# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------
def rgb565_pack(r: int, g: int, b: int) -> int:
    return ((int(r) & 0x1F) << 11) | ((int(g) & 0x3F) << 5) | (int(b) & 0x1F)


def rgb565_unpack(px: int) -> tuple[int, int, int]:
    px = int(px) & 0xFFFF
    return (px >> 11) & 0x1F, (px >> 5) & 0x3F, px & 0x1F


def rgb565_to_rgb888(px: int) -> int:
    """Zero-extension RGB565 -> 0xRRGGBB (R8={R5,000}, G8={G6,00}, B8={B5,000})."""
    px = int(px) & 0xFFFF
    return (((px >> 11) & 0x1F) << 19) | (((px >> 5) & 0x3F) << 10) | ((px & 0x1F) << 3)


def _flat_pixels(pixels) -> list[int]:
    """Accept a flat list, rows of pixels, or little-endian RGB565 bytes."""
    if isinstance(pixels, (bytes, bytearray, memoryview)):
        data = bytes(pixels)
        if len(data) % 2:
            raise ValueError("RGB565 byte data must have an even length")
        return list(struct.unpack(f"<{len(data) // 2}H", data))
    if len(pixels) and isinstance(pixels[0], (list, tuple)):
        return [int(p) & 0xFFFF for row in pixels for p in row]
    return [int(p) & 0xFFFF for p in pixels]


def _check_pixels(flat: Sequence[int], what: str = "pixels") -> None:
    if len(flat) != PIXELS:
        raise ValueError(f"{what}: expected {PIXELS} pixels (640x480), got {len(flat)}")


class Rgb565Image:
    """Tiny helper: 2D RGB565 frame with flat/list access and byte export."""

    def __init__(self, rows: Sequence[Sequence[int]]):
        self.rows = [[int(p) & 0xFFFF for p in row] for row in rows]
        self.width = len(self.rows[0]) if self.rows else 0
        self.height = len(self.rows)

    def flat(self) -> list[int]:
        return [p for row in self.rows for p in row]

    def to_bytes(self) -> bytes:
        return raw_frame_bytes(self.flat())

    def beats(self) -> list[int]:
        return raw_frame_beats(self.flat())


# ---------------------------------------------------------------------------
# RAW frame (RGB565 640x480)
# ---------------------------------------------------------------------------
def raw_frame_bytes(pixels) -> bytes:
    """640x480 RGB565 -> 614400 bytes, row-major, little-endian per pixel."""
    flat = _flat_pixels(pixels)
    _check_pixels(flat)
    return struct.pack(f"<{PIXELS}H", *flat)


def raw_frame_beats(pixels) -> list[int]:
    """640x480 RGB565 -> 19200 256-bit beats (16 px/beat, pixel0 in bits[15:0])."""
    flat = _flat_pixels(pixels)
    _check_pixels(flat)
    beats: list[int] = []
    for k in range(0, PIXELS, PIXELS_PER_BEAT):
        v = 0
        for j in range(PIXELS_PER_BEAT):
            v |= flat[k + j] << (16 * j)
        beats.append(v)
    return beats


def unpack_raw_beats(beats: Sequence[int]) -> list[int]:
    """Inverse of raw_frame_beats: 256-bit beats -> 307200 RGB565 pixels."""
    out: list[int] = []
    for b in beats:
        b = int(b)
        for j in range(PIXELS_PER_BEAT):
            out.append((b >> (16 * j)) & 0xFFFF)
    return out


def unpack_raw_bytes(data: bytes) -> list[int]:
    data = bytes(data)
    if len(data) != RAW_BYTES:
        raise ValueError(f"RAW payload must be {RAW_BYTES} bytes, got {len(data)}")
    return list(struct.unpack(f"<{PIXELS}H", data))


# ---------------------------------------------------------------------------
# byte <-> beat helpers
# ---------------------------------------------------------------------------
def bytes_to_beats_le(data: bytes, beat_bytes: int = BEAT_BYTES) -> list[int]:
    data = bytes(data)
    if len(data) % beat_bytes:
        data += bytes(beat_bytes - len(data) % beat_bytes)
    return [int.from_bytes(data[i:i + beat_bytes], "little")
            for i in range(0, len(data), beat_bytes)]


def beats_to_bytes_le(beats: Sequence[int], beat_bytes: int = BEAT_BYTES) -> bytes:
    out = bytearray()
    mask = (1 << (beat_bytes * 8)) - 1
    for b in beats:
        out += (int(b) & mask).to_bytes(beat_bytes, "little")
    return bytes(out)


def beats_to_words32(beats: Sequence[int]) -> list[int]:
    out: list[int] = []
    for b in beats:
        b = int(b)
        out.extend((b >> (32 * j)) & 0xFFFFFFFF for j in range(8))
    return out


def words32_to_beats(words: Sequence[int]) -> list[int]:
    words = list(words)
    if len(words) % 8:
        raise ValueError("need a multiple of 8 32-bit words")
    return [sum((int(words[k + j]) & 0xFFFFFFFF) << (32 * j) for j in range(8))
            for k in range(0, len(words), 8)]


# ---------------------------------------------------------------------------
# CORR frame: gray plane + rect-valid mask plane
# ---------------------------------------------------------------------------
def _as_mask_fn(mask, width: int = WIDTH, height: int = HEIGHT) -> Callable[[int, int], bool]:
    """Return f(x,y)->bool for a mask given as bytes, flat bools, rows, or callable."""
    if mask is None:
        return lambda x, y: True
    if callable(mask):
        return lambda x, y: bool(mask(x, y)) if (0 <= x < width and 0 <= y < height) else False
    if isinstance(mask, (bytes, bytearray, memoryview)):
        mb = bytes(mask)
        if len(mb) == MASK_BYTES:
            def from_bits(x, y):
                if not (0 <= x < width and 0 <= y < height):
                    return False
                p = y * width + x
                return bool((mb[p >> 3] >> (p & 7)) & 1)
            return from_bits
        raise ValueError(f"mask bytes must be {MASK_BYTES} bytes, got {len(mb)}")
    # sequence: rows or flat
    if len(mask) == height and isinstance(mask[0], (list, tuple)):
        rows = mask
        return lambda x, y: bool(rows[y][x]) if (0 <= x < width and 0 <= y < height) else False
    flat = list(mask)
    if len(flat) != width * height:
        raise ValueError(f"mask sequence must have {width * height} entries, got {len(flat)}")
    return lambda x, y: bool(flat[y * width + x]) if (0 <= x < width and 0 <= y < height) else False


def _materialize_valid(valid) -> list[bool]:
    if callable(valid):
        return [bool(valid(x, y)) for y in range(HEIGHT) for x in range(WIDTH)]
    if isinstance(valid, (bytes, bytearray, memoryview)):
        mb = bytes(valid)
        if len(mb) != MASK_BYTES:
            raise ValueError(f"mask bytes must be {MASK_BYTES} bytes")
        return [bool((mb[p >> 3] >> (p & 7)) & 1) for p in range(PIXELS)]
    if len(valid) == HEIGHT and isinstance(valid[0], (list, tuple)):
        return [bool(v) for row in valid for v in row]
    flat = [bool(v) for v in valid]
    if len(flat) != PIXELS:
        raise ValueError(f"valid sequence must have {PIXELS} entries, got {len(flat)}")
    return flat


def corr_mask_bytes(valid) -> bytes:
    """Mask plane bytes (38400 B): bit p = valid(x=p%640, y=p//640) at byte p>>3, bit p&7."""
    flat = _materialize_valid(valid)
    buf = bytearray(MASK_BYTES)
    for p, v in enumerate(flat):
        if v:
            buf[p >> 3] |= 1 << (p & 7)
    return bytes(buf)


def corr_gray_bytes(gray) -> bytes:
    """Gray plane bytes (307200 B): 8-bit pixels, row-major."""
    buf = bytes(bytearray((int(g) & 0xFF) for g in gray))
    if len(buf) != GRAY_BYTES:
        raise ValueError(f"gray must be {GRAY_BYTES} bytes, got {len(buf)}")
    return buf


def corr_gray_beats(gray) -> list[int]:
    """Gray plane -> 9600 256-bit beats (32 pixels per beat, pixel 0 in bits[7:0])."""
    gb = corr_gray_bytes(gray)
    return bytes_to_beats_le(gb, BEAT_BYTES)


def corr_mask_beats(valid) -> list[int]:
    """Mask plane -> 1200 256-bit beats (bit p of the plane = bit p&255 of beat p>>8)."""
    return bytes_to_beats_le(corr_mask_bytes(valid), BEAT_BYTES)


def corr_beats(gray, valid) -> tuple[list[int], list[int]]:
    """Return (gray_beats[9600], mask_beats[1200])."""
    return corr_gray_beats(gray), corr_mask_beats(valid)


def mask_bit(mask_bytes, x: int, y: int, width: int = WIDTH, height: int = HEIGHT) -> bool:
    """rect_valid bit at pixel (x, y); out-of-range coordinates read 0."""
    if not (0 <= x < width and 0 <= y < height):
        return False
    p = y * width + x
    return bool((mask_bytes[p >> 3] >> (p & 7)) & 1)


# ---------------------------------------------------------------------------
# PSEUDO expected pixels
# ---------------------------------------------------------------------------
def result_word(disp_final: int, filled: bool = True, extra: int = 0) -> int:
    """64-bit SGM result word: disp_final=[63:48], valid_filled=[41]."""
    return ((int(disp_final) & 0xFFFF) << 48) | ((1 << 41) if filled else 0) | int(extra)


def pseudo_result_words(kind: str = "oldtb", seed: int = 0) -> list[int]:
    """307200 64-bit result words in raster order (x fastest).

    kind='oldtb'  : old tb_pseudo_writer pattern: d=(x+y)%32, disp_final=d*16,
                    vfilled=((x*3+y)%11 != 0).
    kind='random' : random.Random(seed): disp_final uniform 0..1023 (exercises the
                    d>31 clamp), vfilled True 90% of the time; other bits random 0.
    kind='clamp'  : exercises d_raw>(31) at the end of every row, alternating filled.
    """
    rng = random.Random(seed)
    words: list[int] = []
    if kind == "oldtb":
        for y in range(HEIGHT):
            for x in range(WIDTH):
                d = (x + y) % 32
                vf = ((x * 3 + y) % 11) != 0
                words.append(result_word(d * 16, vf))
    elif kind == "random":
        for y in range(HEIGHT):
            for x in range(WIDTH):
                disp = rng.randrange(0, 1024)
                vf = rng.random() < 0.9
                words.append(result_word(disp, vf))
    elif kind == "clamp":
        for y in range(HEIGHT):
            for x in range(WIDTH):
                d = (x + y) % 32
                disp = 0x3FF if (x % 32) >= 28 else min(d * 16 + rng.randrange(0, 5), 0x3FF)
                words.append(result_word(disp, ((x + y) & 1) == 0))
    else:
        raise ValueError(f"unknown pseudo result-word kind: {kind!r}")
    return words


def disp_final_equiv(d: int) -> int:
    """disp_final that maps to disparity class d (d*16; exact for all d<=31)."""
    return (int(d) & 0x1F) * 16


def pseudo_result_words_oldtb() -> list[int]:
    return pseudo_result_words("oldtb")


def pseudo_masks(kind: str = "oldtb", seed: int = 0) -> tuple[bytes, bytes]:
    """Return (lmask_bytes, rmask_bytes) test patterns (CORR mask plane format).

    kind='oldtb': same masks as hw/soc/sim/cam_tb/tb_pseudo_writer.sv
        L even rows invalid for x in 100..110; odd rows invalid for x<=7 or x>=632
        R even rows invalid for x<=2;           odd rows invalid for x>=637
    kind='random': random.Random(seed), each bit valid 85% of the time.
    """
    rng = random.Random(seed)
    lb = bytearray(MASK_BYTES)
    rb = bytearray(MASK_BYTES)
    for y in range(HEIGHT):
        for x in range(WIDTH):
            p = y * WIDTH + x
            if kind == "oldtb":
                if y & 1:
                    lv = not (x <= 7 or x >= 632)
                    rv = not (x >= 637)
                else:
                    lv = not (100 <= x <= 110)
                    rv = not (x <= 2)
            elif kind == "random":
                lv = rng.random() < 0.85
                rv = rng.random() < 0.85
            else:
                raise ValueError(f"unknown mask kind: {kind!r}")
            if lv:
                lb[p >> 3] |= 1 << (p & 7)
            if rv:
                rb[p >> 3] |= 1 << (p & 7)
    return bytes(lb), bytes(rb)


def pseudo_expected_pixels(
    result_words: Sequence[int],
    lmask=None,
    rmask=None,
    *,
    progress: bool = False,
) -> list[int]:
    """Bit-exact expected PSEUDO frame (307200 RGB565 pixels, invalid = 0x0000).

    RTL semantics (soc_pseudo_writer.sv):
        disp_final = word[63:48];  valid_filled = word[41]
        d_raw = (disp_final + 8) >> 4;  d = min(d_raw, 31)
        valid = valid_filled && Lmask(x,y) && x >= d && Rmask(x-d, y)
        px = valid ? JET32[d] : 0x0000

    ``lmask``/``rmask`` may be mask-plane bytes (38400 B), flat bool lists
    (307200), rows, callable(x,y), or None (all valid).  ``x-d`` outside
    [0,640) reads as invalid.
    """
    words = list(result_words)
    if len(words) != PIXELS:
        raise ValueError(f"result_words must have {PIXELS} entries, got {len(words)}")
    lfn = _as_mask_fn(lmask)
    rfn = _as_mask_fn(rmask)
    out = [0] * PIXELS
    for y in range(HEIGHT):
        base = y * WIDTH
        for x in range(WIDTH):
            w = int(words[base + x])
            if not ((w >> 41) & 1):
                continue
            disp_final = (w >> 48) & 0xFFFF
            d = (disp_final + 8) >> 4
            if d > 31:
                d = 31
            if x < d:
                continue
            if not lfn(x, y):
                continue
            if not rfn(x - d, y):
                continue
            out[base + x] = JET32[d]
    return out


def pseudo_frame_beats(pixels) -> list[int]:
    """Expected PSEUDO frame -> 19200 beats (same packing as RAW RGB565)."""
    return raw_frame_beats(pixels)


def pseudo_frame_bytes(pixels) -> bytes:
    return raw_frame_bytes(pixels)


# ---------------------------------------------------------------------------
# LUT image + parameter header (SOC_SPEC 9.2)
# ---------------------------------------------------------------------------
def identity_lut() -> bytes:
    """614400 zero bytes = every pixel {dx=0, dy=0} (Q4.3)."""
    return bytes(LUT_BYTES)


def random_lut(seed: int = 0) -> bytes:
    """614400 random bytes (interleaved dx,dy; valid for any CRC test)."""
    rng = random.Random(seed)
    return rng.randbytes(LUT_BYTES)


def build_lut_header(
    left_crc: int,
    right_crc: int,
    *,
    magic: bytes = HDR_MAGIC,
    version: int = 1,
    header_size: int = 64,
    width: int = WIDTH,
    height: int = HEIGHT,
    lut_format: int = 1,
    reserved0: int = 0,
    left_offset: int = FLASH_LUT_L_ADDR,
    left_size: int = LUT_BYTES,
    right_offset: int = FLASH_LUT_R_ADDR,
    right_size: int = LUT_BYTES,
    reserved: bytes = bytes(20),
    header_crc: Optional[int] = None,
) -> bytes:
    """Build the 64-byte little-endian parameter header.

    Layout (offset: field):
      0x00 magic[4] "SGLT"; 0x04 version u16; 0x06 header_size u16;
      0x08 width u16; 0x0A height u16; 0x0C lut_format u16; 0x0E reserved0 u16;
      0x10 left_offset u32; 0x14 left_size u32; 0x18 left_crc32 u32;
      0x1C right_offset u32; 0x20 right_size u32; 0x24 right_crc32 u32;
      0x28 reserved[20]; 0x3C header_crc32 u32 = CRC32(bytes[0x00:0x3C]).
    Any keyword can be overridden to build corrupted-header negative tests;
    pass ``header_crc=<bad value>`` to corrupt only the header CRC field.
    """
    if isinstance(magic, str):
        magic = magic.encode("latin-1")
    magic = bytes(magic)
    if len(magic) != 4:
        raise ValueError("magic must be exactly 4 bytes")
    reserved = bytes(reserved)
    if len(reserved) != 20:
        raise ValueError("reserved must be exactly 20 bytes")
    body = struct.pack(
        "<4sHHHHHHIIIIII20s",
        magic, version & 0xFFFF, header_size & 0xFFFF, width & 0xFFFF,
        height & 0xFFFF, lut_format & 0xFFFF, reserved0 & 0xFFFF,
        left_offset & 0xFFFFFFFF, left_size & 0xFFFFFFFF, left_crc & 0xFFFFFFFF,
        right_offset & 0xFFFFFFFF, right_size & 0xFFFFFFFF, right_crc & 0xFFFFFFFF,
        reserved,
    )
    assert len(body) == 60
    hcrc = (crc32(body) if header_crc is None else int(header_crc)) & 0xFFFFFFFF
    return body + struct.pack("<I", hcrc)


@dataclass
class LutImage:
    """64-byte header + two 614400-byte LUT images with flash-address helpers."""
    header: bytes
    left: bytes
    right: bytes

    # -- CRC / field views ------------------------------------------------
    @cached_property
    def left_crc(self) -> int:
        return crc32(self.left)

    @cached_property
    def right_crc(self) -> int:
        return crc32(self.right)

    @cached_property
    def fields(self) -> dict:
        (magic, version, header_size, width, height, lut_format, reserved0,
         left_offset, left_size, left_crc, right_offset, right_size, right_crc,
         reserved, header_crc) = struct.unpack("<4sHHHHHHIIIIII20sI", self.header)
        return {
            "magic": magic.decode("latin-1"), "version": version,
            "header_size": header_size, "width": width, "height": height,
            "lut_format": lut_format, "reserved0": reserved0,
            "left_offset": left_offset, "left_size": left_size, "left_crc32": left_crc,
            "right_offset": right_offset, "right_size": right_size, "right_crc32": right_crc,
            "reserved": reserved, "header_crc32": header_crc,
        }

    @property
    def header_crc_computed(self) -> int:
        return crc32(self.header[:60])

    def header_ok(self) -> bool:
        """True iff the header is exactly the v1 canonical header with valid CRC."""
        f = self.fields
        return (f["magic"] == "SGLT" and f["version"] == 1 and f["header_size"] == 64
                and f["width"] == WIDTH and f["height"] == HEIGHT and f["lut_format"] == 1
                and f["reserved0"] == 0 and f["left_offset"] == FLASH_LUT_L_ADDR
                and f["left_size"] == LUT_BYTES and f["right_offset"] == FLASH_LUT_R_ADDR
                and f["right_size"] == LUT_BYTES and f["reserved"] == bytes(20)
                and f["header_crc32"] == self.header_crc_computed)

    def data_ok(self) -> bool:
        f = self.fields
        return self.left_crc == f["left_crc32"] and self.right_crc == f["right_crc32"]

    # -- flash views --------------------------------------------------------
    @property
    def flash_chunks(self) -> dict[int, bytes]:
        """{flash address: bytes} for the three regions."""
        return {FLASH_HDR_ADDR: self.header, FLASH_LUT_L_ADDR: self.left,
                FLASH_LUT_R_ADDR: self.right}

    def flash_byte(self, addr: int) -> int:
        """Byte at a flash address (mirrors soc_lut_preload_src; holes read 0)."""
        addr = int(addr) & 0xFFFFFFFF
        if FLASH_HDR_ADDR <= addr < FLASH_HDR_ADDR + HDR_SIZE:
            return self.header[addr - FLASH_HDR_ADDR]
        if FLASH_LUT_L_ADDR <= addr < FLASH_LUT_L_ADDR + LUT_BYTES:
            return self.left[addr - FLASH_LUT_L_ADDR]
        if FLASH_LUT_R_ADDR <= addr < FLASH_LUT_R_ADDR + LUT_BYTES:
            return self.right[addr - FLASH_LUT_R_ADDR]
        return 0

    def flash_read(self, addr: int, n: int) -> bytes:
        return bytes(self.flash_byte(addr + i) for i in range(int(n)))

    def lut_beats(self) -> tuple[list[int], list[int]]:
        """(left_beats[19200], right_beats[19200]) 256-bit beat views of the LUTs."""
        return bytes_to_beats_le(self.left), bytes_to_beats_le(self.right)


def build_lut_image(
    left: Optional[bytes] = None,
    right: Optional[bytes] = None,
    *,
    seed: Optional[int] = None,
    header_overrides: Optional[dict] = None,
) -> LutImage:
    """Build a complete LUT flash image (header + left + right).

    left/right: bytes or None.  None -> identity (all zero) unless ``seed`` is
    given, in which case left = random_lut(seed), right = random_lut(seed+1).
    ``header_overrides`` is forwarded to :func:`build_lut_header` (e.g.
    ``{"magic": b"XGLT"}``, ``{"version": 2}``, ``{"left_crc32": 0xDEADBEEF}``
    -- note the keyword is ``left_crc`` in build_lut_header / here
    ``{"left_crc": 0xDEADBEEF}``, ``{"header_crc": 0}``).
    """
    if left is None:
        left = random_lut(seed) if seed is not None else identity_lut()
    if right is None:
        right = random_lut(None if seed is None else seed + 1) if seed is not None else identity_lut()
    left = bytes(left)
    right = bytes(right)
    if len(left) != LUT_BYTES or len(right) != LUT_BYTES:
        raise ValueError(f"LUT images must be {LUT_BYTES} bytes each")
    kw = dict(header_overrides or {})
    kw.setdefault("left_crc", crc32(left))
    kw.setdefault("right_crc", crc32(right))
    header = build_lut_header(**kw)
    return LutImage(header=header, left=left, right=right)


# ---------------------------------------------------------------------------
# Display expected pixel (SOC_SPEC 11.2)
# ---------------------------------------------------------------------------
def _frame_pixel_fn(frame):
    if frame is None:
        return None
    if callable(frame):
        return lambda x, y: int(frame(x, y)) & 0xFFFF
    if isinstance(frame, (bytes, bytearray, memoryview)):
        flat = _flat_pixels(frame)
    elif len(frame) and isinstance(frame[0], (list, tuple)):
        flat = [int(p) & 0xFFFF for row in frame for p in row]
    else:
        flat = [int(p) & 0xFFFF for p in frame]
    if len(flat) != PIXELS:
        raise ValueError(f"frame must be {WIDTH}x{HEIGHT} pixels, got {len(flat)}")
    return lambda x, y: flat[y * WIDTH + x]


def display_expected_pixel(x: int, y: int, *, raw_l=None, raw_r=None, pseudo=None,
                           valid_l: bool = True, valid_r: bool = True,
                           valid_p: bool = True) -> int:
    """Expected RGB565 pixel at active-area coordinate (x, y) (black outside regions).

    raw_l / raw_r / pseudo: frames (flat list, rows, bytes, callable or None).
    valid_* mirror hold_valid_l/r/p: when False the corresponding region is black.
    """
    for key, frame, valid in (("pseudo", pseudo, valid_p),
                              ("raw_l", raw_l, valid_l), ("raw_r", raw_r, valid_r)):
        x0, y0, w, h = DISPLAY_REGIONS[key]
        if x0 <= x < x0 + w and y0 <= y < y0 + h:
            if not valid:
                return 0
            fn = _frame_pixel_fn(frame)
            if fn is None:
                return 0
            return fn(x - x0, y - y0)
    return 0


# ---------------------------------------------------------------------------
# .mem export / import and golden set
# ---------------------------------------------------------------------------
def write_memh(path: str, words: Iterable[int], width: int = 256) -> int:
    """Write words as hex lines (one per word, zero padded, $readmemh compatible)."""
    digits = (width + 3) // 4
    mask = (1 << width) - 1
    n = 0
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "w", encoding="ascii", newline="\n") as fh:
        for w in words:
            fh.write(f"{(int(w) & mask):0{digits}x}\n")
            n += 1
    return n


def read_memh(path: str) -> list[int]:
    out: list[int] = []
    with open(path, "r", encoding="ascii") as fh:
        for line in fh:
            line = line.split("//", 1)[0].strip().replace("_", "")
            if not line or line.startswith("@"):
                continue
            out.append(int(line, 16))
    return out


def _gray_pattern(seed: int = 0) -> bytes:
    """Deterministic structured 640x480 8-bit gray image (not all-zero)."""
    buf = bytearray(GRAY_BYTES)
    for y in range(HEIGHT):
        base = y * WIDTH
        for x in range(WIDTH):
            buf[base + x] = (x * 3 + y * 5 + ((x >> 3) ^ (y >> 3)) * 7 + seed) & 0xFF
    return bytes(buf)


def export_golden_set(outdir: str, seed: int = 1) -> dict:
    """Generate the shared golden image set (.mem/.bin + manifest.json).

    Files: raw_l.mem, raw_l.bin, raw_r.mem, raw_r.bin,
           corr_l_gray.mem, corr_l_mask.mem, corr_r_gray.mem, corr_r_mask.mem,
           pseudo_result_words.mem (64-bit), pseudo_expected.mem,
           lut_header.bin, lut_left.bin, lut_right.bin,
           lut_left.mem, lut_right.mem, manifest.json
    Returns the manifest dict.
    """
    from dvp import make_frame  # local import to avoid a hard cycle at import time

    os.makedirs(outdir, exist_ok=True)
    raw_l = make_frame("random", seed=seed)
    raw_r = make_frame("random", seed=seed + 1)
    raw_l_flat = [p for row in raw_l for p in row]
    raw_r_flat = [p for row in raw_r for p in row]

    write_memh(os.path.join(outdir, "raw_l.mem"), raw_frame_beats(raw_l_flat))
    write_memh(os.path.join(outdir, "raw_r.mem"), raw_frame_beats(raw_r_flat))
    with open(os.path.join(outdir, "raw_l.bin"), "wb") as fh:
        fh.write(raw_frame_bytes(raw_l_flat))
    with open(os.path.join(outdir, "raw_r.bin"), "wb") as fh:
        fh.write(raw_frame_bytes(raw_r_flat))

    gray_l = _gray_pattern(seed)
    gray_r = _gray_pattern(seed + 3)
    lmask, rmask = pseudo_masks("random", seed + 2)
    write_memh(os.path.join(outdir, "corr_l_gray.mem"), corr_gray_beats(gray_l))
    write_memh(os.path.join(outdir, "corr_l_mask.mem"), bytes_to_beats_le(lmask))
    write_memh(os.path.join(outdir, "corr_r_gray.mem"), corr_gray_beats(gray_r))
    write_memh(os.path.join(outdir, "corr_r_mask.mem"), bytes_to_beats_le(rmask))

    words = pseudo_result_words("random", seed + 4)
    exp = pseudo_expected_pixels(words, lmask, rmask)
    write_memh(os.path.join(outdir, "pseudo_result_words.mem"), words, width=64)
    write_memh(os.path.join(outdir, "pseudo_expected.mem"), pseudo_frame_beats(exp))
    with open(os.path.join(outdir, "pseudo_expected.bin"), "wb") as fh:
        fh.write(pseudo_frame_bytes(exp))

    lut = build_lut_image(seed=seed + 5)
    with open(os.path.join(outdir, "lut_header.bin"), "wb") as fh:
        fh.write(lut.header)
    with open(os.path.join(outdir, "lut_left.bin"), "wb") as fh:
        fh.write(lut.left)
    with open(os.path.join(outdir, "lut_right.bin"), "wb") as fh:
        fh.write(lut.right)
    lb, rb = lut.lut_beats()
    write_memh(os.path.join(outdir, "lut_left.mem"), lb)
    write_memh(os.path.join(outdir, "lut_right.mem"), rb)

    manifest = {
        "seed": seed,
        "geometry": {"width": WIDTH, "height": HEIGHT, "pixels": PIXELS,
                     "beat_bytes": BEAT_BYTES, "raw_beats": RAW_BEATS},
        "map": {"raw_cam0": RAW_CAM0_BASE, "raw_slot_stride": RAW_SLOT_STRIDE,
                "raw_cam1": RAW_CAM1_BASE, "corr_l": CORR_L_BASE, "corr_r": CORR_R_BASE,
                "mask_offset": MASK_OFFSET, "lut_l": LUT_L_BASE, "lut_r": LUT_R_BASE,
                "pseudo": PSEUDO_BASE, "pseudo_slot_stride": PSEUDO_SLOT_STRIDE},
        "flash": {"hdr": FLASH_HDR_ADDR, "lut_l": FLASH_LUT_L_ADDR, "lut_r": FLASH_LUT_R_ADDR},
        "raw_l_crc32": crc32(raw_frame_bytes(raw_l_flat)),
        "raw_r_crc32": crc32(raw_frame_bytes(raw_r_flat)),
        "corr_l_gray_crc32": crc32(gray_l), "corr_l_mask_crc32": crc32(lmask),
        "corr_r_gray_crc32": crc32(gray_r), "corr_r_mask_crc32": crc32(rmask),
        "pseudo_expected_crc32": crc32(pseudo_frame_bytes(exp)),
        "pseudo_valid_pixels": sum(1 for p in exp if p),
        "lut_left_crc32": lut.left_crc, "lut_right_crc32": lut.right_crc,
        "lut_header_crc32_field": lut.fields["header_crc32"],
        "files": sorted(f for f in os.listdir(outdir) if f != "manifest.json"),
    }
    with open(os.path.join(outdir, "manifest.json"), "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=2, sort_keys=True)
    return manifest


def main(argv: Optional[Sequence[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="SGM SoC golden image generator")
    ap.add_argument("--out", required=True, help="output directory for .mem/.bin images")
    ap.add_argument("--seed", type=int, default=1)
    args = ap.parse_args(argv)
    manifest = export_golden_set(args.out, args.seed)
    print(f"golden set written to {os.path.abspath(args.out)} (seed={args.seed})")
    print(json.dumps({k: manifest[k] for k in (
        "raw_l_crc32", "corr_l_mask_crc32", "pseudo_expected_crc32",
        "pseudo_valid_pixels", "lut_left_crc32", "lut_header_crc32_field")}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
