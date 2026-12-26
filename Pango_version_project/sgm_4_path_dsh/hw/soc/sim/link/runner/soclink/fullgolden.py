"""M2 full_stub golden model (rect identity-LUT + deterministic SGM stub + pseudo writer).

Everything here mirrors the RTL exactly:

rect (soc_rect_engine.sv, identity LUT from soc_lut_preload_src.sv -> dx=dy=0):
  * RGB565 -> gray8 on source load:
        gray = ((R5<<3)*19595 + (G6<<2)*38470 + (B5<<3)*7471) >> 16   (bits [23:16])
  * identity LUT: ix=x, iy=y, fx=fy=0, weights w00=64 -> gray_out = (64*gray + 32) >> 6 = gray
  * valid = (x < 639) and (y < 479); invalid pixels have gray_out=0 and rect_valid=0
  * CORR layout per eye: gray plane 307200 B (row-major) at CORR base,
    rect-valid mask plane 38400 B (bit p = valid(x=p%640, y=p//640)) at base+0x4B000.
  * P1 helpers used: golden.corr_gray_bytes / golden.corr_mask_bytes.

SGM stub (hwsim/sgm_axil_top_full_stub.sv) deterministic result word:
  * pixel k = y*640 + x, inputs = {right_gray, left_gray} = rect gray planes
  * d = (left_gray + right_gray + x + y) mod 32        (5 bits)
  * word = result_word(d*16, filled=True): [63:48]=d*16, [41]=1, other bits 0
  * P1 helper used: golden.result_word.

pseudo writer (soc_pseudo_writer.sv):
  * d = min((disp_final + 8) >> 4, 31) = d ; valid = valid_filled && Lmask(x,y) &&
    x >= d && Rmask(x-d,y) ; px = valid ? JET32[d] : 0x0000
  * P1 helper used: golden.pseudo_expected_pixels (mask planes = identity rect mask bytes).

The pseudo capture CRC used by the bench (tb_soc_link.sv) is the zlib CRC32 over the
captured RGB565 pixels as little-endian uint16 bytes (low byte first, pixel 0 first).
"""
from __future__ import annotations

import sys
import zlib
from pathlib import Path

import numpy as np

from . import paths

IMG_W, IMG_H = 640, 480
IMG_PIX = IMG_W * IMG_H
STUB_FORMULA = "d = (left_gray + right_gray + x + y) mod 32; disp_final = d*16; valid_filled = 1; word = {disp_final,6'b0,1'b1,41'b0}"

_LIB = None


def _lib():
    """Import the P1 cocotb golden helpers (hw/soc/sim/cocotb/lib) read-only."""
    global _LIB
    if _LIB is None:
        lib = paths.link_root().parent / "cocotb" / "lib"
        if not (lib / "golden.py").is_file():
            raise RuntimeError(f"P1 golden helpers not found: {lib}")
        if str(lib) not in sys.path:
            sys.path.insert(0, str(lib))
        import golden  # type: ignore
        import jet32  # type: ignore
        _LIB = (golden, jet32)
    return _LIB


def rgb565_to_gray8(pix565: np.ndarray) -> np.ndarray:
    """Exact soc_rect_engine RGB565->gray8 (bits [23:16] of the weighted sum)."""
    p = np.asarray(pix565).astype(np.uint64) & 0xFFFF
    r5 = (p >> 11) & 0x1F
    g6 = (p >> 5) & 0x3F
    b5 = p & 0x1F
    calc = ((r5 << 3) * 19595 + (g6 << 2) * 38470 + (b5 << 3) * 7471) & 0xFFFFFF
    return ((calc >> 16) & 0xFF).astype(np.uint8)


def identity_rect_golden(pix565: np.ndarray):
    """Return (gray[480,640] uint8, valid[480,640] bool) for the identity LUT."""
    pix = np.asarray(pix565).astype(np.uint16).reshape(-1)
    if pix.size != IMG_PIX:
        raise ValueError(f"expected {IMG_PIX} pixels, got {pix.size}")
    gray = rgb565_to_gray8(pix).reshape(IMG_H, IMG_W).copy()
    valid = np.zeros((IMG_H, IMG_W), dtype=bool)
    valid[: IMG_H - 1, : IMG_W - 1] = True
    gray[~valid] = 0
    return gray, valid


def calibrated_rect_golden(pix565: np.ndarray, lut_raw: bytes):
    """Exact soc_rect_engine arithmetic for a Q4.3 int8 [dx,dy] LUT (614400 B).

    lut_raw is the same row-major byte stream loaded by soc_lut_loader:
    byte 2*p = signed dx, byte 2*p+1 = signed dy for output pixel p.
    """
    lut = np.frombuffer(lut_raw, dtype=np.int8)
    if lut.size != IMG_PIX * 2:
        raise ValueError(f"LUT must be {IMG_PIX * 2} bytes, got {lut.size}")
    dx8 = lut[0::2].astype(np.int64).reshape(IMG_H, IMG_W)
    dy8 = lut[1::2].astype(np.int64).reshape(IMG_H, IMG_W)
    gray_src = rgb565_to_gray8(pix565).reshape(IMG_H, IMG_W)
    yy, xx = np.mgrid[0:IMG_H, 0:IMG_W].astype(np.int64)
    sx8 = xx * 8 + dx8
    sy8 = yy * 8 + dy8
    ix = sx8 >> 3
    iy = sy8 >> 3
    fx = sx8 & 7
    fy = sy8 & 7
    valid = (ix >= 0) & (ix <= IMG_W - 2) & (iy >= 0) & (iy <= IMG_H - 2)
    ixc = np.clip(ix, 0, IMG_W - 2).astype(np.int64)
    iyc = np.clip(iy, 0, IMG_H - 2).astype(np.int64)
    g00 = gray_src[iyc, ixc].astype(np.int64)
    g10 = gray_src[iyc, ixc + 1].astype(np.int64)
    g01 = gray_src[iyc + 1, ixc].astype(np.int64)
    g11 = gray_src[iyc + 1, ixc + 1].astype(np.int64)
    w00 = (8 - fx) * (8 - fy)
    w10 = fx * (8 - fy)
    w01 = (8 - fx) * fy
    w11 = fx * fy
    s = w00 * g00 + w10 * g10 + w01 * g01 + w11 * g11 + 32
    gray = np.where(valid, (s >> 6) & 0xFF, 0).astype(np.uint8)
    return gray, valid


def corr_golden(pix565: np.ndarray, lut_raw: bytes | None = None) -> dict:
    """CORR plane bytes + CRCs for one eye (identity or calibrated Q4.3 LUT)."""
    golden, _ = _lib()
    if lut_raw is None:
        gray, valid = identity_rect_golden(pix565)
    else:
        gray, valid = calibrated_rect_golden(pix565, lut_raw)
    gray_bytes = golden.corr_gray_bytes(gray.reshape(-1).tolist())
    mask_bytes = golden.corr_mask_bytes(valid.reshape(-1).tolist())
    return {
        "gray": gray, "valid": valid,
        "gray_bytes": gray_bytes, "mask_bytes": mask_bytes,
        "gray_crc": zlib.crc32(gray_bytes) & 0xFFFFFFFF,
        "mask_crc": zlib.crc32(mask_bytes) & 0xFFFFFFFF,
    }


def stub_result_words(left_gray: np.ndarray, right_gray: np.ndarray) -> list[int]:
    """307200 stub result words in raster order (mirrors sgm_axil_top_full_stub.sv)."""
    golden, _ = _lib()
    lg = np.asarray(left_gray).astype(np.uint32).reshape(IMG_H, IMG_W)
    rg = np.asarray(right_gray).astype(np.uint32).reshape(IMG_H, IMG_W)
    xs = np.arange(IMG_W, dtype=np.uint32)[None, :]
    ys = np.arange(IMG_H, dtype=np.uint32)[:, None]
    d = (lg + rg + xs + ys) & 31
    return [golden.result_word(int(v) * 16, True) for v in d.reshape(-1)]


def pseudo_golden(left565: np.ndarray, right565: np.ndarray) -> tuple[np.ndarray, int]:
    """Return (pseudo_pixels[307200] uint16 RGB565, crc32 over little-endian uint16 bytes)."""
    golden, _ = _lib()
    lc = corr_golden(left565)
    rc = corr_golden(right565)
    words = stub_result_words(lc["gray"], rc["gray"])
    # identity-LUT rect masks: left plane = right plane = valid(x<639, y<479)
    # (golden.pseudo_masks() defaults are the oldtb test patterns, NOT the real rect masks;
    #  we therefore pass the identity mask bytes explicitly.)
    pix = golden.pseudo_expected_pixels(words, lc["mask_bytes"], rc["mask_bytes"])
    arr = np.asarray(pix, dtype=np.uint16)
    return arr, pseudo_crc(arr)


def pseudo_crc(pix565: np.ndarray) -> int:
    """CRC32 of RGB565 pixels as little-endian uint16 bytes (same as the bench FRAME pseudo_crc)."""
    a = np.ascontiguousarray(np.asarray(pix565, dtype="<u2"))
    return zlib.crc32(a.tobytes()) & 0xFFFFFFFF


def full_pair_golden(left565: np.ndarray, right565: np.ndarray,
                     lut_left: bytes | None = None, lut_right: bytes | None = None) -> dict:
    """All M2/M3 goldens for one pair (identity LUT if lut_* are None)."""
    lc = corr_golden(left565, lut_left)
    rc = corr_golden(right565, lut_right)
    if lut_left is None and lut_right is None:
        pseudo, pcrc = pseudo_golden(left565, right565)
        pcrc_hex = f"{pcrc:08x}"
    else:
        pseudo, pcrc_hex = None, None
    return {
        "corr": {"left": lc, "right": rc},
        "rect_expect": {
            "gray_l_crc": f"{lc['gray_crc']:08x}", "mask_l_crc": f"{lc['mask_crc']:08x}",
            "gray_r_crc": f"{rc['gray_crc']:08x}", "mask_r_crc": f"{rc['mask_crc']:08x}",
        },
        "pseudo": pseudo,
        "pseudo_crc": pcrc_hex,
        "formula": STUB_FORMULA,
    }
