#!/usr/bin/env python3
"""Offline golden/reference analysis for the real dual-camera pair (Rect + PSEUDO).

Inputs (default): hw/soc/sim/link/assets/real_left_640x480.png / real_right_640x480.png
Output (default): hw/soc/sim/link/assets/real_pair_golden.json (+ summary on stdout)

What is computed (bit-exact models of the RTL, not approximations):

1) RECT golden, identity LUT (dx=dy=0 for both eyes)
   Mirrors hw/soc/rtl/soc_rect_engine.sv:
     * PNG -> RGB565 exactly as soclink/imageproc.load_rgb565:
           r5 = r>>3, g6 = g>>2, b5 = b>>3, px = (r5<<11)|(g6<<5)|b5
     * RGB565 -> gray on source-row load:
           gray_src = (R8*19595 + G8*38470 + B8*7471) >> 16
           with R8={r5,000} (r5<<3), G8={g6,00} (g6<<2), B8={b5,000} (b5<<3)
           (RTL: gray_calc[23:16]; the 24-bit accumulator never overflows)
     * general LUT pixel (x,y): lut entry = {dy[7:0], dx[7:0]} two's complement Q4.3
           sx8 = x*8 + sxext(dx); sy8 = y*8 + sext(dy)
           ix = sx8 >>> 3 (floor), fx = sx8 & 7;  iy = sy8 >>> 3, fy = sy8 & 7
           valid = 0 <= ix <= 638 and 0 <= iy <= 478   (ix<639, iy<479: BOTH
                   taps in x and y must be inside the image -> last column AND
                   last row are invalid; 306081 valid / 1119 invalid pixels)
           w00=(8-fx)(8-fy), w10=fx(8-fy), w01=(8-fx)fy, w11=fx*fy
           gray_out = valid ? ((w00*g[iy,ix] + w10*g[iy,ix+1] + w01*g[iy+1,ix]
                                + w11*g[iy+1,ix+1] + 32) >> 6) & 0xFF : 0
       Identity (dx=dy=0): fx=fy=0 -> w00=64 -> gray_out = gray_src inside the
       valid rectangle (639 x 479 at top-left), 0 elsewhere.
     * CORR planes per eye (base CORR_L=0x0080_0000, CORR_R=0x0088_0000):
           gray plane: 307200 bytes, row-major y*640+x, 32 px per 256-bit beat
                       (beat = 32 bytes little-endian, pixel 0 in byte 0);
           mask plane: 38400 bytes at +0x4B000 (0x9600), 1200 beats of 256 bits,
                       bit p (p=y*640+x) sits at byte p>>3 bit p&7 (LSB first).
       This is exactly the format consumed by cocotb/lib/golden.py
       (corr_mask_bytes / pseudo_expected_pixels) and soc_pseudo_writer.sv.

2) PSEUDO golden for the full_stub profile (result words -> JET32 frame)
   result word (sgm_pack_ref / sgm_axil_ctrl): [63:48]=disp_final (Q12.4),
   [41]=valid_filled; all other bits are ignored by soc_pseudo_writer.
   RTL: d_raw=(disp_final+8)>>4; d=min(d_raw,31);
        valid = valid_filled && Lmask(x,y) && x>=d && Rmask(x-d,y);
        px = valid ? JET32[d] : 0x0000   (JET32 as in golden.py / jet32.py).
   A deterministic, minimal "meaningful" full_stub formula (other bits 0):
        disp_final = 16*d(x,y); valid_filled = 1
        -> word = (disp_final << 48) | (1 << 41)
   Cases: const_d8 (d=8 everywhere -> word 0x0080020000000000),
          ramp_x_div16 (d=min(x>>4,31): horizontal JET32 bands),
          diag_mod32 (d=(x+y)%32: diagonal rainbow).
   ACTUAL M2 full_stub (hwsim/sgm_axil_top_full_stub.sv, added by the bench
   workstream): d=(left_gray+right_gray+x+y) mod 32, disp_final=d*16,
   valid_filled=1 -> case 'full_stub_actual' (uses the rectified gray pair);
   it was cross-checked pixel-for-pixel against soclink/fullgolden.py.
   With the identity-LUT rect masks: valid pixels are y<=478, x<=638 and x>=d
   (for d<=31), so const_d8 -> 479*(639-8)=302249 valid pixels; the ramp and
   diagonal cases -> 306081 valid pixels (all rect-valid), last row/column black.

3) Audit of Verification_model/img_d64_* (D=64 MATLAB golden, fixed gray pair)
   plus a note that the real-pair numeric SGM golden must be regenerated for
   that pair: MATLAB model in Verification_model/ or the independent Python
   integer model Bench/datapath/ref_model.py (both bit-exact to each other).

Dependencies: numpy + Pillow only (canonical golden.py is imported only for an
optional cross-check).  Deterministic; writes nothing except --out and the
optional --emit-sgm-inputs directory.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import zlib
from pathlib import Path

import numpy as np
from PIL import Image

# ---------------------------------------------------------------------------
# constants (SOC_SPEC / golden.py)
# ---------------------------------------------------------------------------
W, H = 640, 480
PIXELS = W * H
GRAY_BYTES = 307200
MASK_BYTES = 38400
MASK_OFFSET = 0x0004_B000
CORR_L_BASE = 0x0080_0000
CORR_R_BASE = 0x0088_0000

# JET32 RGB565 palette, identical to golden.py JET32 / jet_rgb() in soc_pseudo_writer.sv
JET32 = (
    0x0010, 0x0014, 0x0019, 0x001D, 0x003F, 0x013F, 0x023F, 0x033F,
    0x045F, 0x055F, 0x065F, 0x075E, 0x1FFA, 0x3FF7, 0x57F4, 0x6FF1,
    0x8FED, 0xA7EA, 0xBFE7, 0xD7E3, 0xF7C0, 0xFEC0, 0xFDE0, 0xFCE0,
    0xFBE0, 0xFB00, 0xFA00, 0xF920, 0xE820, 0xC800, 0xA000, 0x8000,
)

REAL_LEFT = "real_left_640x480.png"
REAL_RIGHT = "real_right_640x480.png"

# default paths relative to this script: <proj>/hw/soc/tools/real_pair_golden.py
HERE = Path(__file__).resolve().parent
PROJ = HERE.parents[2]                       # .../sgm_4_path_dsh
ASSETS = PROJ / "hw" / "soc" / "sim" / "link" / "assets"
REPO = PROJ.parents[1]                       # .../SGM_4_PATH - dsh
VERIF = REPO / "Verification_model"


# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------
def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def crc32_bytes(data: bytes) -> int:
    return zlib.crc32(data) & 0xFFFFFFFF


def byte_stats(b: bytes) -> dict:
    a = np.frombuffer(b, dtype=np.uint8)
    return {
        "len": int(a.size),
        "mean": round(float(a.mean()), 6),
        "min": int(a.min()),
        "max": int(a.max()),
        "zero_count": int((a == 0).sum()),
        "sha256": sha256_bytes(b),
        "crc32": "%08x" % crc32_bytes(b),
    }


def rgb565_hex(p: int) -> str:
    return "0x%04x" % (int(p) & 0xFFFF)


def rgb565_to_rgb888(pix: np.ndarray) -> np.ndarray:
    p = pix.astype(np.uint32)
    out = np.empty(p.shape + (3,), dtype=np.uint8)
    out[..., 0] = ((p >> 11) & 0x1F) << 3
    out[..., 1] = ((p >> 5) & 0x3F) << 2
    out[..., 2] = (p & 0x1F) << 3
    return out


# ---------------------------------------------------------------------------
# 1) Rect engine model
# ---------------------------------------------------------------------------
def load_rgb565_png(path: Path):
    """640x480 RGB PNG -> (uint16 RGB565 HxW, uint8 RGB888 HxWx3) like imageproc.load_rgb565."""
    with Image.open(path) as im:
        if im.size != (W, H):
            raise ValueError(f"{path}: expected {W}x{H}, got {im.size}")
        arr = np.asarray(im.convert("RGB"), dtype=np.uint16)
    r5 = arr[..., 0] >> 3
    g6 = arr[..., 1] >> 2
    b5 = arr[..., 2] >> 3
    px = ((r5 << 11) | (g6 << 5) | b5).astype(np.uint16)
    return px, arr.astype(np.uint8)


def rgb565_to_gray(pix: np.ndarray) -> np.ndarray:
    """soc_rect_engine R_LOAD_CONV: (R8*19595 + G8*38470 + B8*7471) >> 16 (24-bit acc)."""
    p = pix.astype(np.uint32)
    r8 = ((p >> 11) & 0x1F) << 3
    g8 = ((p >> 5) & 0x3F) << 2
    b8 = (p & 0x1F) << 3
    acc = r8 * np.uint32(19595) + g8 * np.uint32(38470) + b8 * np.uint32(7471)
    if int(acc.max()) >= (1 << 24):
        raise AssertionError("RGB565->gray accumulator exceeds 24 bits")
    return (acc >> 16).astype(np.uint8)


def rect_apply(gray_src: np.ndarray, dx8=None, dy8=None):
    """Exact model of soc_rect_engine pixel arithmetic for arbitrary Q4.3 LUT.

    dx8/dy8: signed int8 dx,dy per output pixel (HxW) or None (identity 0).
    Returns (gray_out uint8 HxW, valid bool HxW).
    """
    h, w = gray_src.shape
    y, x = np.mgrid[0:h, 0:w].astype(np.int64)
    if dx8 is None:
        dx8 = np.zeros((h, w), dtype=np.int64)
    if dy8 is None:
        dy8 = np.zeros((h, w), dtype=np.int64)
    # sign-extend 8-bit LUT values to integers, then Q4.3 arithmetic
    dx = dx8.astype(np.int64)
    dy = dy8.astype(np.int64)
    sx8 = x * 8 + dx
    sy8 = y * 8 + dy
    ix = sx8 >> 3          # arithmetic shift = floor division by 8
    iy = sy8 >> 3
    fx = sx8 & 7
    fy = sy8 & 7
    # RTL: valid = (ix>=0)&&(ix<639)&&(iy>=0)&&(iy<479)  (both taps must be inside)
    valid = (ix >= 0) & (ix <= w - 2) & (iy >= 0) & (iy <= h - 2)
    ixc = np.clip(ix, 0, w - 2).astype(np.int64)
    iyc = np.clip(iy, 0, h - 2).astype(np.int64)
    g00 = gray_src[iyc, ixc].astype(np.int64)
    g10 = gray_src[iyc, ixc + 1].astype(np.int64)
    g01 = gray_src[iyc + 1, ixc].astype(np.int64)
    g11 = gray_src[iyc + 1, ixc + 1].astype(np.int64)
    w00 = (8 - fx) * (8 - fy)
    w10 = fx * (8 - fy)
    w01 = (8 - fx) * fy
    w11 = fx * fy
    s = w00 * g00 + w10 * g10 + w01 * g01 + w11 * g11 + 32
    out = np.where(valid, (s >> 6) & 0xFF, 0).astype(np.uint8)
    return out, valid


def pack_mask_bits(valid: np.ndarray) -> bytes:
    """bool HxW -> 38400 B mask plane: bit p at byte p>>3, bit p&7 (LSB first)."""
    flat = valid.reshape(-1).astype(np.uint8)
    if flat.size != PIXELS:
        raise ValueError("mask must be 640x480")
    return np.packbits(flat, bitorder="little").tobytes()


def unpack_mask_bits(mask: bytes) -> np.ndarray:
    a = np.unpackbits(np.frombuffer(mask, dtype=np.uint8), bitorder="little")
    return a[:PIXELS].reshape(H, W).astype(bool)


def selftest_tb_patterns() -> dict:
    """Run the built-in patterns of cam_tb/tb_rect_engine.sv through rect_apply.

    Mirrors tb_rect_engine.sv: eye0 raw x<320 = 0x8410 else 0x4208 (gray 128/64),
    eye1 swapped; passes dx=0 (identity), dx=+8 (1 px shift), dx=+4 (0.5 px).
    Expected values are those checked by check_gray()/check_mask() in the TB.
    """
    res = {}
    xs = np.arange(W, dtype=np.int64)[None, :]
    ys = np.arange(H, dtype=np.int64)[:, None]
    for eye, (hi, lo) in enumerate(((0x8410, 0x4208), (0x4208, 0x8410))):
        raw = np.where(xs < 320, hi, lo).astype(np.uint16) * np.ones((H, 1), dtype=np.uint16)
        gsrc = rgb565_to_gray(raw)
        gray_hi = int(gsrc[0, 0])
        gray_lo = int(gsrc[0, 400])
        gpx = np.where(xs < 320, gray_hi, gray_lo) * np.ones((H, 1), dtype=np.int64)
        # pass 0: identity
        out, valid = rect_apply(gsrc)
        exp_valid = (xs <= 638) & (ys <= 478) & np.ones((H, W), dtype=bool)
        exp_gray = np.where((ys <= 478) & (xs <= 638), gpx, 0).astype(np.uint8)
        p0_gray_ok = bool(np.array_equal(out, exp_gray))
        p0_mask_ok = bool(np.array_equal(valid, exp_valid))
        # pass 1: dx=+8 -> one pixel shift, valid x<=637
        out1, valid1 = rect_apply(gsrc, np.full((H, W), 8, dtype=np.int64))
        src_idx = np.clip(xs + 1, 0, W - 1) * np.ones((H, 1), dtype=np.int64)
        exp_v1 = (xs <= 637) & (ys <= 478) & np.ones((H, W), dtype=bool)
        exp_g1 = np.where(exp_v1, gsrc[ys * np.ones_like(xs), src_idx], 0).astype(np.uint8)
        p1_ok = bool(np.array_equal(out1, exp_g1) and np.array_equal(valid1, exp_v1))
        # pass 2: dx=+4 -> 0.5 px bilinear, rounding; valid x<=638
        out2, valid2 = rect_apply(gsrc, np.full((H, W), 4, dtype=np.int64))
        g0 = gpx
        g1 = gsrc[ys * np.ones_like(xs), src_idx].astype(np.int64)
        exp_v2 = (xs <= 638) & (ys <= 478) & np.ones((H, W), dtype=bool)
        exp_g2 = np.where(exp_v2, ((32 * g0 + 32 * g1 + 32) >> 6) & 0xFF, 0).astype(np.uint8)
        p2_ok = bool(np.array_equal(out2, exp_g2) and np.array_equal(valid2, exp_v2))
        res["eye%d" % eye] = {
            "gray_hi_lo": [gray_hi, gray_lo],
            "pass0_identity_gray_and_mask": "PASS" if (p0_gray_ok and p0_mask_ok) else "FAIL",
            "pass1_dx8_shift_gray_and_mask": "PASS" if p1_ok else "FAIL",
            "pass2_dx4_bilinear_gray_and_mask": "PASS" if p2_ok else "FAIL",
        }
        if not (p0_gray_ok and p0_mask_ok and p1_ok and p2_ok):
            raise AssertionError("rect_apply selftest failed: %r" % res)
    return res


def analysis_eye(gray_src: np.ndarray, rgb888: np.ndarray, name: str) -> dict:
    gray_out, valid = rect_apply(gray_src)          # identity LUT
    gray_bytes = gray_out.tobytes()
    mask_bytes = pack_mask_bits(valid)
    # sanity: mask plane round trip and counts
    assert len(gray_bytes) == GRAY_BYTES and len(mask_bytes) == MASK_BYTES
    assert np.array_equal(unpack_mask_bits(mask_bytes), valid)
    valid_count = int(valid.sum())
    invalid_count = PIXELS - valid_count
    gv = gray_out[valid]
    samples = []
    for (x, y) in [(0, 0), (1, 0), (319, 0), (639, 0), (0, 240), (320, 240),
                   (638, 240), (0, 478), (638, 478), (0, 479), (639, 479)]:
        p = int(valid[y, x]) and 1 or 0
        byte_idx = (y * W + x) >> 3
        samples.append({
            "x": x, "y": y,
            "rgb888": [int(v) for v in rgb888[y, x]],
            "rgb565": None,  # filled by caller (needs the RGB565 plane)
            "gray_src": int(gray_src[y, x]),
            "gray_out": int(gray_out[y, x]),
            "valid": bool(valid[y, x]),
            "mask_byte_index": byte_idx,
            "mask_bit_index": (y * W + x) & 7,
            "mask_byte_value": "0x%02x" % mask_bytes[byte_idx],
        })
    # gray / mask word views (256-bit beats)
    gray_beats = [gray_bytes[i:i + 32] for i in range(0, GRAY_BYTES, 32)]
    mask_beats = [mask_bytes[i:i + 32] for i in range(0, MASK_BYTES, 32)]
    beat_hex = lambda b: "%064x" % int.from_bytes(b, "little")
    # row excerpts
    def row_hex(mat_bytes, y, x0, n):
        return mat_bytes[y * W + x0: y * W + x0 + n].hex()
    return {
        "gray": {
            **byte_stats(gray_bytes),
            "valid_pixels_only": {
                "count": valid_count,
                "mean": round(float(gv.mean()), 6),
                "min": int(gv.min()),
                "max": int(gv.max()),
                "zero_count": int((gv == 0).sum()),
            },
            "beat0_hex_le": beat_hex(gray_beats[0]),
            "beat_last_hex_le": beat_hex(gray_beats[-1]),
            "row_excerpts_hex": {
                "y0_x0_15": row_hex(gray_bytes, 0, 0, 16),
                "y0_x624_639": row_hex(gray_bytes, 0, 624, 16),
                "y240_x0_15": row_hex(gray_bytes, 240, 0, 16),
                "y240_x624_639": row_hex(gray_bytes, 240, 624, 16),
                "y478_x0_7": row_hex(gray_bytes, 478, 0, 8),
                "y478_x632_639": row_hex(gray_bytes, 478, 632, 8),
                "y479_x0_15": row_hex(gray_bytes, 479, 0, 16),
            },
        },
        "mask": {
            **byte_stats(mask_bytes),
            "ones": valid_count, "zeros": invalid_count,
            "valid_x_max": 638 if valid_count else -1,
            "valid_y_max": 478 if valid_count else -1,
            "beat0_hex_le": beat_hex(mask_beats[0]),
            "beat1197_hex_le": beat_hex(mask_beats[1197]),
            "beat1198_hex_le": beat_hex(mask_beats[1198]),
            "beat1199_hex_le": beat_hex(mask_beats[-1]),
            "row_240_hex": mask_bytes[240 * (W // 8): 241 * (W // 8)].hex(),
            "row_478_hex": mask_bytes[478 * (W // 8): 479 * (W // 8)].hex(),
            "row_479_hex": mask_bytes[479 * (W // 8): 480 * (W // 8)].hex(),
        },
        "samples": samples,
        "addr": {
            "corr_base": "0x%08x" % (CORR_L_BASE if name == "left" else CORR_R_BASE),
            "gray_offset": 0,
            "mask_offset": "0x%06x" % MASK_OFFSET,
            "gray_beats": len(gray_beats), "mask_beats": len(mask_beats),
        },
        "_gray_out": gray_out, "_valid": valid, "_gray_bytes": gray_bytes,
        "_mask_bytes": mask_bytes,
    }


# ---------------------------------------------------------------------------
# 2) PSEUDO golden (full_stub result-word formulas)
# ---------------------------------------------------------------------------
def unpack_mask_for_pseudo(mask_bytes: bytes) -> np.ndarray:
    return unpack_mask_bits(mask_bytes)


def pseudo_expected(result_words: np.ndarray, lmask: bytes, rmask: bytes) -> np.ndarray:
    """Vectorised golden.py pseudo_expected_pixels (bit-exact), returns RGB565 HxW."""
    if result_words.shape != (H, W):
        raise ValueError("result_words must be 480x640")
    rw = result_words.astype(np.uint64)
    filled = ((rw >> np.uint64(41)) & np.uint64(1)).astype(bool)
    disp_final = ((rw >> np.uint64(48)) & np.uint64(0xFFFF)).astype(np.int64)
    d = np.minimum((disp_final + 8) >> 4, 31)
    lb = unpack_mask_for_pseudo(lmask)
    rb = unpack_mask_for_pseudo(rmask)
    x = np.arange(W, dtype=np.int64)[None, :]
    y = np.arange(H, dtype=np.int64)[:, None]
    xs = x - d
    in_right = xs >= 0
    rval = np.zeros((H, W), dtype=bool)
    rval[in_right] = rb[y.repeat(W, axis=1)[in_right], xs[in_right]]
    valid = filled & lb & (x >= d) & in_right & rval
    pal = np.asarray(JET32, dtype=np.uint16)
    out = np.where(valid, pal[d], np.uint16(0)).astype(np.uint16)
    return out


def frame_hashes(pix: np.ndarray) -> dict:
    le = pix.astype("<u2").tobytes()
    rgb888 = rgb565_to_rgb888(pix).tobytes()
    return {
        "pixels_rgb565_le": {
            "len": len(le), "sha256": sha256_bytes(le), "crc32": "%08x" % crc32_bytes(le),
        },
        "pixels_rgb888_zero_ext": {
            "len": len(rgb888), "sha256": sha256_bytes(rgb888),
            "crc32": "%08x" % crc32_bytes(rgb888),
        },
    }


def pseudo_cases(lmask: bytes, rmask: bytes, l_gray=None, r_gray=None) -> dict:
    x = np.arange(W, dtype=np.int64)[None, :] * np.ones((H, 1), dtype=np.int64)
    y = np.arange(H, dtype=np.int64)[:, None] * np.ones((1, W), dtype=np.int64)
    FILLED = np.uint64(1) << np.uint64(41)
    cases_def = [
        ("const_d8", lambda: np.full((H, W), 8, dtype=np.int64),
         "d(x,y)=8; disp_final=128=0x80; valid_filled=1 -> word=0x0080020000000000"),
        ("ramp_x_div16", lambda: np.minimum(x >> 4, 31),
         "d(x,y)=min(x>>4,31); disp_final=16*d; valid_filled=1 (32 horizontal JET32 bands)"),
        ("diag_mod32", lambda: (x + y) % 32,
         "d(x,y)=(x+y)%32; disp_final=16*d; valid_filled=1 (diagonal rainbow)"),
    ]
    if l_gray is not None and r_gray is not None:
        # ACTUAL M2 full_stub formula (hwsim/sgm_axil_top_full_stub.sv, mirrored by
        # soclink/fullgolden.py): d = (left_gray + right_gray + x + y) mod 32.
        cases_def.insert(0, (
            "full_stub_actual", lambda: (l_gray.astype(np.int64) + r_gray.astype(np.int64) + x + y) & 31,
            "ACTUAL full_stub (hwsim/sgm_axil_top_full_stub.sv): d=(left_gray+right_gray+x+y) mod 32; "
            "disp_final=d*16; valid_filled=1; word=(disp_final<<48)|(1<<41)"))
    out_cases = {}
    for name, dfn, formula in cases_def:
        d = dfn()
        disp_final = d.astype(np.uint64) * np.uint64(16)
        words = (disp_final << np.uint64(48)) | FILLED
        exp = pseudo_expected(words, lmask, rmask)
        valid_mask = exp != 0
        words_le = words.astype("<u8").tobytes()
        vc = int(valid_mask.sum())
        hist = {str(i): int(((exp == JET32[i]) & valid_mask).sum()) for i in range(32)}
        samples = []
        for (sx, sy) in [(0, 0), (1, 0), (7, 0), (8, 0), (63, 0), (100, 0), (320, 240),
                         (496, 240), (638, 478), (639, 0), (0, 479), (639, 479), (400, 300)]:
            samples.append({
                "x": sx, "y": sy, "d": int(d[sy, sx]),
                "disp_final": int(disp_final[sy, sx]),
                "result_word_hex": "%016x" % int(words[sy, sx]),
                "rgb565": rgb565_hex(exp[sy, sx]),
                "valid": bool(valid_mask[sy, sx]),
            })
        out_cases[name] = {
            "formula": formula,
            "result_words": {
                "len": int(words.size), "le_sha256": sha256_bytes(words_le),
                "le_crc32": "%08x" % crc32_bytes(words_le),
                "sample_words_hex": {k: v for k, v in (
                    ("(0,0)", "%016x" % int(words[0, 0])),
                    ("(639,0)", "%016x" % int(words[0, 639])),
                    ("(320,240)", "%016x" % int(words[240, 320])),
                )},
            },
            "expected_rgb565_frame": {
                **frame_hashes(exp),
                "valid_pixels": vc, "black_pixels": PIXELS - vc,
                "jet32_histogram": hist,
                "samples": samples,
            },
            "_words": words, "_exp": exp,
        }
    return out_cases


def canonical_crosscheck(case_name, words, lmask, rmask, exp) -> dict:
    """Compare against cocotb/lib/golden.py pseudo_expected_pixels if importable."""
    try:
        libdir = PROJ / "hw" / "soc" / "sim" / "cocotb" / "lib"
        if str(libdir) not in sys.path:
            sys.path.insert(0, str(libdir))
        import golden as G  # noqa: E402
        import jet32 as J   # noqa: E402
    except Exception as exc:  # pragma: no cover - optional import
        return {"available": False, "reason": repr(exc)}
    ok_pal = tuple(G.JET32) == tuple(JET32) == tuple(JET32)
    ref = np.asarray(G.pseudo_expected_pixels(words.reshape(-1).tolist(), lmask, rmask),
                     dtype=np.uint16).reshape(H, W)
    neq = int((ref != exp).sum())
    return {"available": True, "palette_equal": bool(ok_pal),
            "mismatched_pixels": neq, "result": "PASS" if (ok_pal and neq == 0) else "FAIL"}


# ---------------------------------------------------------------------------
# 3) D64 golden asset audit
# ---------------------------------------------------------------------------
def read_hex_ints(path: Path):
    txt = Path(path).read_text(encoding="ascii", errors="replace")
    vals = np.array([int(s, 16) for s in txt.split()], dtype=np.int64)
    return vals


def read_hex_u64(path: Path):
    txt = Path(path).read_text(encoding="ascii", errors="replace")
    return np.array([int(s, 16) for s in txt.split()], dtype=np.uint64)


def sgm_real_pair_summary(gdir: Path, lmask: bytes, rmask: bytes) -> dict:
    """Summarise a full-frame D=64 numeric golden for the rectified real pair.

    Expected files (generated offline by Bench/datapath/ref_model.py, see 'how'):
      real_pair_d64_exp_out.hex  307200 x 16 hex digits (64-bit result words)
    """
    out = {
        "how": ("cd to Bench/datapath and run: python ref_model.py --pix <dir>/real_pair_pix.hex "
                "--w 640 --h 480 --d 64 --conf 8 --cfg 3 --fmd 0 --out <dir>/real_pair_d64_exp_out.hex "
                "--stages <dir>/real_pair_d64 ; <dir>/real_pair_pix.hex and the rectified gray PNGs are "
                "written by `real_pair_golden.py --emit-sgm-inputs <dir>` (input = identity-LUT rectified "
                "gray pair, low byte=left, high byte=right). The same model reproduces "
                "Verification_model/img_d64_exp_out.hex bit-exactly (sha256 3af89ad2...)."),
        "model": "Bench/datapath/ref_model.py (independent integer Python SGM D=64 + Q12.4 backend + packing)",
        "params": {"D": 64, "P1": 3, "P2": 24, "INVALID": 48, "CONF_THRESH": 8,
                   "BACKEND_CFG": 3, "FILL_MAX_DIST": 0, "SUB_FRAC_BITS": 4},
        "dir": str(gdir),
    }
    p = gdir / "real_pair_d64_exp_out.hex"
    if not p.is_file():
        out["available"] = False
        return out
    words = read_hex_u64(p)
    out["available"] = True
    out["exp_out_hex"] = {
        "file": p.name, "lines": int(words.size), "bytes": p.stat().st_size,
        "sha256_file": sha256_bytes(p.read_bytes()),
        "sha256_words_le": sha256_bytes(words.astype("<u8").tobytes()),
    }
    disp_int = (words & np.uint64(0xFFFF)).astype(np.int64)
    disp_sub = ((words >> np.uint64(16)) & np.uint64(0xFFFF)).astype(np.int64)
    conf = ((words >> np.uint64(32)) & np.uint64(0xFF)).astype(np.int64)
    vraw = ((words >> np.uint64(40)) & np.uint64(1)).astype(np.int64)
    vfill = ((words >> np.uint64(41)) & np.uint64(1)).astype(np.int64)
    dfin = ((words >> np.uint64(48)) & np.uint64(0xFFFF)).astype(np.int64)
    reserved = ((words >> np.uint64(42)) & np.uint64(0x3F)).astype(np.int64)
    out["stats"] = {
        "reserved_bits_47_42_nonzero": int((reserved != 0).sum()),
        "valid_raw_count": int(vraw.sum()), "valid_raw_pct": round(float(vraw.mean()) * 100, 4),
        "valid_filled_count": int(vfill.sum()), "valid_filled_pct": round(float(vfill.mean()) * 100, 4),
        "low_confidence_lt8_count": int((conf < 8).sum()),
        "disp_int_min_max": [int(disp_int.min()), int(disp_int.max())],
        "disp_int_mean": round(float(disp_int.mean()), 4),
        "disp_int_zero_count": int((disp_int == 0).sum()),
        "disp_sub_q12_4_min_max": [int(disp_sub.min()), int(disp_sub.max())],
        "disp_sub_mean_px": round(float(disp_sub.mean()) / 16.0, 4),
        "disp_final_q12_4_min_max": [int(dfin.min()), int(dfin.max())],
        "disp_final_mean_px": round(float(dfin.mean()) / 16.0, 4),
        "confidence_min_max": [int(conf.min()), int(conf.max())],
        "confidence_mean": round(float(conf.mean()), 4),
    }
    # Feed the numeric golden into the pseudo-writer semantics (JET32 clamps d>31 to 31)
    exp = pseudo_expected(words.reshape(H, W), lmask, rmask)
    valid_mask = exp != 0
    out["pseudo_expected_frame"] = {
        **frame_hashes(exp),
        "valid_pixels": int(valid_mask.sum()), "black_pixels": PIXELS - int(valid_mask.sum()),
        "jet32_histogram": {str(i): int(((exp == JET32[i]) & valid_mask).sum()) for i in range(32)},
        "note": "identical to running soc_pseudo_writer on these 307200 result words with the identity-LUT rect masks; d>=31 is saturated to color 31 (0x8000) because JET32 has 32 entries.",
    }
    out["pseudo_expected_frame"]["canonical_golden_py_crosscheck"] = canonical_crosscheck(
        "sgm_real_pair_d64", words.reshape(H, W), lmask, rmask, exp)
    return out


def audit_d64(verif: Path, repo: Path) -> dict:
    out = {"verif_dir": str(verif)}
    def need(name):
        p = verif / name
        return p if p.is_file() else None

    # parameters are hard-coded in sgm_img_flow.m (D is the third argument)
    out["params"] = {
        "dataset": "img_d64", "D": 64, "D_bits": 6, "W": 640, "H": 480,
        "P1": 3, "P2": 24, "INVALID": 48, "CBITS": 24, "census": "5x5, strict >, outer 2 rows/cols=0",
        "CONF_THRESH": 8, "BACKEND_CFG": "4'b0011 (SUBPIX=1, HOLE_FILL=1, MEDIAN=0, FILL_MODE=0)",
        "FILL_MAX_DIST": 0, "SUB_FRAC_BITS": 4, "FILL_PASSES": 2,
        "disp_sub_disp_final_format": "Q12.4 unsigned 16-bit (px*16), max=(D-1)*16=1008",
        "word_layout": "{disp_final[15:0]@63:48, 6'b0@47:42, valid_filled@41, valid_raw@40, confidence[7:0]@39:32, disp_sub[15:0]@31:16, disp_int[15:0]@15:0}",
        "rtl_wiring": "hw/sgm_d64/rtl/sgm_axil_top.sv defaults: MAX_MATCH_DEPTH_WIDTH=6 (D=64), SGM_P1=3, SGM_P2=24, SGM_INVALID_COST=48, CONF_THRESH_DEFAULT=8, USE_FPGA_BACKEND=1; bridge CONF=0x0000_0308, CAP1=0x0040_0001",
    }
    pngs = {}
    letter = {}
    for side in ("left", "right"):
        p = need("img_d64_%s_q.png" % side)
        if p is None:
            continue
        with Image.open(p) as im:
            arr = np.asarray(im)
            pngs[side] = (im.size, im.mode)
            letter[side] = arr
        info = {
            "file": p.name, "size": list(pngs[side][0]), "mode": pngs[side][1],
            "sha256": sha256_bytes(p.read_bytes()),
            "pixel_min": int(arr.min()), "pixel_max": int(arr.max()),
            "pixel_mean": round(float(arr.mean()), 4),
        }
        src = repo / "test_img" / "gray" / ("%s_gray_resize.png" % side)
        if src.is_file():
            with Image.open(src) as sim:
                sarr = np.asarray(sim.convert("L"))
            info["equals_test_img_gray_resize"] = bool(sarr.shape == arr.shape and np.array_equal(sarr, arr))
            info["source_file"] = str(src)
        out.setdefault("input_pngs", {})[side] = info

    pix_p = need("img_d64_pix.hex")
    if pix_p is not None and len(letter) == 2:
        pix = read_hex_ints(pix_p)
        Lp = (pix & 0xFF).astype(np.uint8).reshape(H, W)
        Rp = ((pix >> 8) & 0xFF).astype(np.uint8).reshape(H, W)
        out["pix_hex"] = {
            "file": pix_p.name, "lines": int(pix.size),
            "sha256": sha256_bytes(pix_p.read_bytes()),
            "layout": "[7:0]=left gray, [15:8]=right gray, row-major",
            "matches_left_png": bool(np.array_equal(Lp, letter["left"])),
            "matches_right_png": bool(np.array_equal(Rp, letter["right"])),
            "left_mean": round(float(Lp.mean()), 4), "right_mean": round(float(Rp.mean()), 4),
        }

    out_p = need("img_d64_exp_out.hex")
    stage_files = {
        "disp_int": "img_d64_exp_disp_int.hex", "disp_sub": "img_d64_exp_disp_sub.hex",
        "confidence": "img_d64_exp_conf.hex", "valid_raw": "img_d64_exp_valid_raw.hex",
        "valid_filled": "img_d64_exp_valid_filled.hex", "disp_final": "img_d64_exp_disp_final.hex",
    }
    if out_p is not None:
        words = read_hex_ints(out_p)
        comp = {
            "disp_int": (words & 0xFFFF).astype(np.int64),
            "disp_sub": ((words >> 16) & 0xFFFF).astype(np.int64),
            "confidence": ((words >> 32) & 0xFF).astype(np.int64),
            "valid_raw": ((words >> 40) & 1).astype(np.int64),
            "valid_filled": ((words >> 41) & 1).astype(np.int64),
            "disp_final": ((words >> 48) & 0xFFFF).astype(np.int64),
        }
        reserved = ((words >> 42) & 0x3F).astype(np.int64)
        d = {"file": out_p.name, "lines": int(words.size),
             "sha256": sha256_bytes(out_p.read_bytes()),
             "hex_digits": 16, "reserved_bits_47_42_nonzero": int((reserved != 0).sum()),
             "field_matches_stage_files": {},
             "stage_files_sha256": {}}
        for k, fn in stage_files.items():
            p = need(fn)
            if p is None:
                d["field_matches_stage_files"][k] = "missing"
                continue
            vals = read_hex_ints(p)
            d["field_matches_stage_files"][k] = bool(vals.size == words.size and np.array_equal(vals, comp[k]))
            d["stage_files_sha256"][fn] = sha256_bytes(p.read_bytes())
        df = comp["disp_final"]
        d["derived"] = {
            "valid_raw_count": int(comp["valid_raw"].sum()),
            "valid_filled_count": int(comp["valid_filled"].sum()),
            "disp_int_min_max": [int(comp["disp_int"].min()), int(comp["disp_int"].max())],
            "disp_final_min_max": [int(df.min()), int(df.max())],
            "disp_final_mean_px": round(float(df.mean()) / 16.0, 4),
            "confidence_max": int(comp["confidence"].max()),
            "disp_final_is_q12_4": bool(df.max() <= 1008 and df.min() >= 0),
        }
        out["exp_out"] = d
    for key, fn in (("exp_disp_final", "img_d64_exp_disp_final.hex"),
                    ("exp_valid_filled", "img_d64_exp_valid_filled.hex"),
                    ("exp_disp_int", "img_d64_exp_disp_int.hex"),
                    ("exp_valid_raw", "img_d64_exp_valid_raw.hex")):
        p = need(fn)
        if p is not None:
            out[key] = {"file": fn, "sha256": sha256_bytes(p.read_bytes()), "bytes": p.stat().st_size}
    for fn in ("img_d64_l_census.hex", "img_d64_r_census.hex", "img_d64_reference.mat",
               "img_d64_backend_stats.txt", "run_golden_d64.m"):
        p = need(fn)
        if p is not None:
            out.setdefault("other_d64_files", {})[fn] = {
                "bytes": p.stat().st_size, "sha256": sha256_bytes(p.read_bytes())}
    out["hash_list_d64_present"] = (verif / "golden_hex_sha256_d64.txt").is_file()
    if (verif / "golden_hex_sha256_d64.txt").is_file():
        out["hash_list_d64"] = (verif / "golden_hex_sha256_d64.txt").read_text(errors="replace")
    out["applicability"] = {
        "numeric_golden_for_real_pair": False,
        "reason": "SGM output is a function of the input pixels. img_d64_* expected vectors were generated for the fixed Adirondack gray pair baked into sgm_img_flow.m (img_d64_left_q.png / img_d64_right_q.png = test_img/gray/*_gray_resize.png), not for the real camera pair.",
        "usable_as_second_numeric_pair": True,
        "second_pair_notes": "img_d64_left_q/right_q.png are 640x480 8-bit gray (L mode); img_d64_pix.hex is the exact DATA_IN stream [{right,left} per pixel, raster order]. Feeding it to the frozen sgm_axil_top (D=64, P1=3, P2=24, INVALID=48, CONF=0x0308) must reproduce all 307200 words of img_d64_exp_out.hex and the stage files bit-exactly. Pseudo writer clamps d>31 to color 31, so for D64 the JET32 view saturates; compare 64-bit words / disp_final instead.",
        "independent_reference_models": {
            "matlab": "Verification_model/sgm_img_flow.m + sgm_4path_ref.m + sgm_backend_ref.m + census_5x5_ref.m + sgm_pack_ref.m (MATLAB R2023a; reads gray PNG pairs; can regenerate golden for any 640x480 pair, D=64: sgm_img_flow(640,480,64,'prefix'))",
            "python": "Bench/datapath/ref_model.py (independent integer Python model: census -> Hamming+left mask -> 4-path SGM -> WTA -> Q12.4 backend -> 64-bit words; CLI --pix <16-bit {right,left} hex> --w 640 --h 480 --d 64 --conf 8 --cfg 3 --fmd 0 --out ... ; bit-exact to MATLAB goldens per Bench/datapath/REPORT.md)",
            "not_golden": "matlab_census_repro/ is a mechanism-level research workbench (different census variants, rescaled costs, 160x120); not bit-exact to the RTL and not usable as numeric golden.",
        },
    }
    return out


# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--assets", default=str(ASSETS), help="directory with real_left/right_640x480.png")
    ap.add_argument("--out", default=str(ASSETS / "real_pair_golden.json"), help="output JSON path")
    ap.add_argument("--left", default=None, help="override left PNG path")
    ap.add_argument("--right", default=None, help="override right PNG path")
    ap.add_argument("--no-d64-audit", action="store_true", help="skip Verification_model audit")
    ap.add_argument("--no-canonical-crosscheck", action="store_true",
                    help="skip importing cocotb/lib/golden.py pseudo_expected_pixels")
    ap.add_argument("--emit-sgm-inputs", default=None, metavar="DIR",
                    help="write rectified gray PNGs + real_pair_pix.hex ({right,left}) for SGM golden runs (e.g. %%TEMP%% dir)")
    ap.add_argument("--sgm-golden-dir", default=None, metavar="DIR",
                    help="optional dir with real_pair_d64_exp_out.hex (from Bench/datapath/ref_model.py) to summarise the real-pair D64 numeric golden + pseudo frame")
    args = ap.parse_args(argv)

    assets = Path(args.assets)
    left_path = Path(args.left) if args.left else assets / REAL_LEFT
    right_path = Path(args.right) if args.right else assets / REAL_RIGHT
    out_path = Path(args.out)

    selftest = selftest_tb_patterns()

    lpx, lrgb = load_rgb565_png(left_path)
    rpx, rrgb = load_rgb565_png(right_path)
    lsrc = rgb565_to_gray(lpx)
    rsrc = rgb565_to_gray(rpx)
    left = analysis_eye(lsrc, lrgb, "left")
    right = analysis_eye(rsrc, rrgb, "right")
    # fill rgb565 in samples (analysis_eye cannot see RGB565; add here)
    for eye_name, px, aug in (("left", lpx, left), ("right", rpx, right)):
        for s in aug["samples"]:
            s["rgb565"] = rgb565_hex(int(px[s["y"], s["x"]]))

    lmask, rmask = left["_mask_bytes"], right["_mask_bytes"]
    assert lmask == rmask, "identity-LUT masks must be identical for both eyes"
    cases = pseudo_cases(lmask, rmask, left["_gray_out"], right["_gray_out"])

    # optional canonical golden.py cross-check
    roots = {}
    for (side, p, src, px) in (("left", left_path, lsrc, lpx), ("right", right_path, rsrc, rpx)):
        roots[side] = {"rgb565_mean": round(float(px.mean()), 2),
                       "gray_src_mean": round(float(src.mean()), 4)}

    if not args.no_canonical_crosscheck:
        for name in cases:
            cases[name]["canonical_golden_py_crosscheck"] = canonical_crosscheck(
                name, cases[name]["_words"], lmask, rmask, cases[name]["_exp"])

    meta = {
        "schema": "real_pair_golden/1",
        "generator": "hw/soc/tools/real_pair_golden.py",
        "inputs": {
            "left": {"path": left_path.name, "file_sha256": sha256_bytes(left_path.read_bytes()),
                     "size": [W, H], "png_mode": "RGB", **roots["left"]},
            "right": {"path": right_path.name, "file_sha256": sha256_bytes(right_path.read_bytes()),
                      "size": [W, H], "png_mode": "RGB", **roots["right"]},
            "png_to_rgb565": "r5=r>>3, g6=g>>2, b5=b>>3, rgb565=(r5<<11)|(g6<<5)|b5 (soclink imageproc.load_rgb565)",
            "note": "functional test inputs from a photo of the prototype display (moire/noise/color cast present); not metrology",
        },
        "rect": {
            "lut": "identity: dx=dy=0 for every pixel of both eyes",
            "source_gray_conversion": "gray_src = (R8*19595 + G8*38470 + B8*7471)>>16, R8=r5<<3, G8=g6<<2, B8=b5<<3",
            "identity_result": "gray_out = gray_src where valid else 0; valid=(x<=638 and y<=478): both bilinear taps inside",
            "valid_region": {"x_min": 0, "x_max": 638, "y_min": 0, "y_max": 478,
                             "valid_pixels": 306081, "invalid_pixels": 1119,
                             "invalid_rule": "x==639 (all 480 rows) and y==479 (all 640 cols)"},
            "tb_selftest": selftest,
            "left": {k: v for k, v in left.items() if not k.startswith("_")},
            "right": {k: v for k, v in right.items() if not k.startswith("_")},
            "combined_eyes": {
                "gray_left_then_right": {
                    "len": 2 * GRAY_BYTES,
                    "sha256": sha256_bytes(left["_gray_bytes"] + right["_gray_bytes"]),
                    "crc32": "%08x" % crc32_bytes(left["_gray_bytes"] + right["_gray_bytes"]),
                },
                "mask_left_then_right": {
                    "len": 2 * MASK_BYTES,
                    "sha256": sha256_bytes(left["_mask_bytes"] + right["_mask_bytes"]),
                    "crc32": "%08x" % crc32_bytes(left["_mask_bytes"] + right["_mask_bytes"]),
                },
            },
        },
        "pseudo": {
            "result_word_semantics": "disp_final=word[63:48] (Q12.4), valid_filled=word[41]; d_raw=(disp_final+8)>>4, d=min(d_raw,31); valid=valid_filled && Lmask(x,y) && x>=d && Rmask(x-d,y); px=valid?JET32[d]:0x0000",
            "masks": "the CORR identity-LUT mask plane bytes (38400 B, bit p at byte p>>3 bit p&7) of each eye, exactly what golden.pseudo_expected_pixels(lmask, rmask) expects",
            "stub_word_formula": "word = ((16*d(x,y)) << 48) | (1 << 41)  (all other bits 0); d=8 constant -> 0x0080020000000000",
            "actual_full_stub_note": "hwsim/sgm_axil_top_full_stub.sv now implements d=(left_gray+right_gray+x+y) mod 32 with disp_final=d*16 and valid_filled=1; case 'full_stub_actual' mirrors it from the rectified gray pair and was cross-checked pixel-for-pixel (CRC d7e828e7) against soclink/fullgolden.py.",
            "cases": {k: {kk: vv for kk, vv in v.items() if not kk.startswith("_")} for k, v in cases.items()},
        },
        "pitfalls": {
            "photo_capture": "inputs are photos of the prototype HDMI display (Lanczos-resized to 640x480); moire, color cast and capture noise are present. Functional stimulus only, not image-quality/metrology reference.",
            "identity_lut_is_not_rectification": "identity LUT leaves the pair unrectified; a calibrated LUT would be needed for real stereo rectification.",
            "invalid_border": "x==639 and y==479 are invalid by the RTL rule (both bilinear taps must be inside the image) -> gray=0 and mask=0. Do not expect valid at (639,*) or (*,479).",
            "mask_plane_vs_beats": "golden.pseudo_expected_pixels and soc_pseudo_writer take the 38400-byte mask plane (bit p at byte p>>3, bit p&7). golden.pseudo_masks('oldtb')/('random') are synthetic test masks, NOT the rect masks.",
            "d64_disp_range": "D=64 disp_final is Q12.4 up to 1008; soc_pseudo_writer clamps d to 31 because JET32 has 32 colours. For D64 numeric checks compare the 64-bit result words/stage fields, not pseudo colours.",
            "crc_convention": "pseudo frame hashes are given for RGB565 little-endian bytes (bench FRAME pseudo_crc / golden.pseudo_frame_bytes) and for RGB888 zero-extended bytes (imageproc.golden_crc / link bench region CRC).",
            "d64_vectors_input_specific": "Verification_model/img_d64_* expectations only hold for img_d64_pix.hex (fixed gray pair); they are not valid golden for the real camera pair.",
        },
    }
    if not args.no_d64_audit and VERIF.is_dir():
        meta["d64_audit"] = audit_d64(VERIF, REPO)
    if args.sgm_golden_dir:
        meta["sgm_real_pair_d64_golden"] = sgm_real_pair_summary(Path(args.sgm_golden_dir), lmask, rmask)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(meta, indent=1, sort_keys=False) + "\n", encoding="utf-8")

    if args.emit_sgm_inputs:
        d = Path(args.emit_sgm_inputs)
        d.mkdir(parents=True, exist_ok=True)
        Image.fromarray(left["_gray_out"]).save(d / "real_pair_left_rect_gray.png")
        Image.fromarray(right["_gray_out"]).save(d / "real_pair_right_rect_gray.png")
        pix = left["_gray_out"].astype(np.uint16) | (right["_gray_out"].astype(np.uint16) << 8)
        with open(d / "real_pair_pix.hex", "w", encoding="ascii", newline="\n") as f:
            f.write("\n".join("%04X" % int(v) for v in pix.reshape(-1)) + "\n")
        with open(d / "real_pair_left_gray_rect.bin", "wb") as f:
            f.write(left["_gray_bytes"])
        with open(d / "real_pair_right_gray_rect.bin", "wb") as f:
            f.write(right["_gray_bytes"])
        print("wrote SGM inputs (rectified identity-LUT gray pair) to %s" % d)

    # concise console summary
    print("== Rect golden (identity LUT) ==")
    for side, a in (("L", left), ("R", right)):
        print(" %s gray sha256=%s crc32=%s mean=%.3f min=%d max=%d zeros=%d" % (
            side, a["gray"]["sha256"], a["gray"]["crc32"], a["gray"]["mean"],
            a["gray"]["min"], a["gray"]["max"], a["gray"]["zero_count"]))
        print(" %s mask sha256=%s crc32=%s ones=%d" % (
            side, a["mask"]["sha256"], a["mask"]["crc32"], a["mask"]["ones"]))
    print("== Pseudo golden cases ==")
    for name, c in cases.items():
        e = c["expected_rgb565_frame"]
        print(" %-14s rgb565le crc32=%s sha256=%s valid=%d" % (
            name, e["pixels_rgb565_le"]["crc32"], e["pixels_rgb565_le"]["sha256"][:16] + "...", e["valid_pixels"]))
        for s in e["samples"][:5]:
            print("    (x=%d,y=%d) d=%d word=%s pixel=%s" % (
                s["x"], s["y"], s["d"], s["result_word_hex"], s["rgb565"]))
    if "d64_audit" in meta:
        a = meta["d64_audit"]
        print("== D64 audit ==")
        if "exp_out" in a:
            print(" img_d64_exp_out.hex sha256=%s reserved_nonzero=%d valid_raw=%d valid_filled=%d" % (
                a["exp_out"]["sha256"], a["exp_out"]["reserved_bits_47_42_nonzero"],
                a["exp_out"]["derived"]["valid_raw_count"], a["exp_out"]["derived"]["valid_filled_count"]))
        if "pix_hex" in a:
            print(" img_d64_pix vs PNGs: left=%s right=%s" % (
                a["pix_hex"]["matches_left_png"], a["pix_hex"]["matches_right_png"]))
    if "sgm_real_pair_d64_golden" in meta:
        s = meta["sgm_real_pair_d64_golden"]
        if s.get("available"):
            print("== Real-pair D64 numeric golden (Bench/datapath/ref_model.py) ==")
            print(" exp_out sha256=%s valid_raw=%d valid_filled=%d disp_final mean=%.4f px" % (
                s["exp_out_hex"]["sha256_file"], s["stats"]["valid_raw_count"],
                s["stats"]["valid_filled_count"], s["stats"]["disp_final_mean_px"]))
            pe = s["pseudo_expected_frame"]
            print(" pseudo expected rgb565le crc32=%s sha256=%s valid=%d" % (
                pe["pixels_rgb565_le"]["crc32"], pe["pixels_rgb565_le"]["sha256"][:16] + "...", pe["valid_pixels"]))
        else:
            print("sgm-golden-dir given but real_pair_d64_exp_out.hex not found:", s["dir"])
    print("wrote", out_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
