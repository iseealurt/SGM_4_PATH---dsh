"""Image -> RGB565 frames + golden region CRC32 for the e2e_raw scenario (v1)."""
from __future__ import annotations

import hashlib
import json
import zlib
from pathlib import Path

import numpy as np
from PIL import Image

from . import paths

IMG_W, IMG_H = 640, 480
IMG_PIX = IMG_W * IMG_H


class ImageError(ValueError):
    pass


def resolve_input(p: str) -> Path:
    q = Path(p)
    if q.is_absolute():
        return q
    return (paths.link_root() / q).resolve()


def load_rgb565(path: Path) -> np.ndarray:
    """640x480 RGB PNG -> row-major uint16 RGB565 array (len 307200)."""
    if not Path(path).is_file():
        raise ImageError(f"image not found: {path}")
    with Image.open(path) as im:
        if im.size != (IMG_W, IMG_H):
            raise ImageError(f"{path}: expected {IMG_W}x{IMG_H}, got {im.size[0]}x{im.size[1]}")
        arr = np.asarray(im.convert("RGB"), dtype=np.uint16)
    r5 = arr[..., 0] >> 3
    g6 = arr[..., 1] >> 2
    b5 = arr[..., 2] >> 3
    return ((r5 << 11) | (g6 << 5) | b5).reshape(-1).astype(np.uint16)


def golden_bytes(pix565: np.ndarray) -> bytes:
    """RGB565 -> RGB888 zero-extended bytes (R,G,B per pixel, row-major) as displayed."""
    p = pix565.astype(np.uint32)
    r8 = ((p >> 11) & 0x1F) << 3
    g8 = ((p >> 5) & 0x3F) << 2
    b8 = (p & 0x1F) << 3
    out = np.empty((p.size, 3), dtype=np.uint8)
    out[:, 0] = r8
    out[:, 1] = g8
    out[:, 2] = b8
    return out.tobytes()


def golden_crc(pix565: np.ndarray) -> int:
    return zlib.crc32(golden_bytes(pix565)) & 0xFFFFFFFF


def prepare_e2e(scen: dict, job_dir: Path, full: bool = False, pseudo_golden: bool = True,
                pseudo_expected_crcs: list[str] | None = None) -> dict:
    """Validate images, write frames_left/right.hex, golden_crc.hex and meta.json to job_dir.

    full=True additionally computes the M2 full_stub goldens (identity-LUT rect +
    deterministic SGM stub + pseudo writer).  With pseudo_golden=True it writes
    golden_pseudo.hex: one zlib CRC32 per pair of the expected RGB565 pseudo region
    (little-endian uint16 bytes), used by the bench to identify which pair's pseudo
    frame is displayed.  pseudo_expected_crcs (full_rtl + an external reference golden,
    e.g. real_pair_golden.json sgm_real_pair_d64_golden) writes those CRCs instead of
    computing the stub formula.  pseudo_golden=False without expected CRCs (full_rtl
    slot mode) leaves that file out; the bench then takes the expected CRC from the
    PSEUDO slot the pseudo writer committed (+PSEUDO_AUTOCRC).
    """
    inputs = scen.get("inputs") or {}
    left = inputs.get("left") or []
    right = inputs.get("right") or []
    if not left or len(left) != len(right):
        raise ImageError("inputs.left and inputs.right must be non-empty lists of equal length")
    if len(left) > 4:
        raise ImageError("v1 supports at most 4 pairs")
    job_dir = Path(job_dir)
    job_dir.mkdir(parents=True, exist_ok=True)
    L, R = [], []
    meta = {"pairs": [], "schema": "soclink/meta/1"}
    pseudo_crcs: list[str] = []
    formula = None
    for k, (lp, rp) in enumerate(zip(left, right)):
        lpath, rpath = resolve_input(lp), resolve_input(rp)
        l565 = load_rgb565(lpath)
        r565 = load_rgb565(rpath)
        L.append(l565)
        R.append(r565)
        lcrc, rcrc = golden_crc(l565), golden_crc(r565)
        entry = {
            "index": k,
            "left": {"path": str(lp), "sha256": hashlib.sha256(lpath.read_bytes()).hexdigest(),
                     "crc32_rgb888": f"{lcrc:08x}"},
            "right": {"path": str(rp), "sha256": hashlib.sha256(rpath.read_bytes()).hexdigest(),
                      "crc32_rgb888": f"{rcrc:08x}"},
        }
        if full and pseudo_expected_crcs is not None:
            entry["pseudo_crc32_rgb565"] = str(pseudo_expected_crcs[k]).lower()
            entry["pseudo_source"] = "scenario verify.pseudo_crc32 (external reference golden)"
            pseudo_crcs.append(str(pseudo_expected_crcs[k]).lower())
        elif full and pseudo_golden:
            from . import fullgolden
            _pix, pcrc = fullgolden.pseudo_golden(l565, r565)
            formula = fullgolden.STUB_FORMULA
            entry["pseudo_crc32_rgb565"] = f"{pcrc:08x}"
            entry["pseudo_formula"] = formula
            pseudo_crcs.append(f"{pcrc:08x}")
        elif full:
            entry["pseudo_mode"] = "slot_commit"
        meta["pairs"].append(entry)
    Lall = np.concatenate(L)
    Rall = np.concatenate(R)
    with open(job_dir / "frames_left.hex", "w", encoding="ascii", newline="\n") as f:
        f.write("\n".join(f"{int(v):04x}" for v in Lall) + "\n")
    with open(job_dir / "frames_right.hex", "w", encoding="ascii", newline="\n") as f:
        f.write("\n".join(f"{int(v):04x}" for v in Rall) + "\n")
    with open(job_dir / "golden_crc.hex", "w", encoding="ascii", newline="\n") as f:
        for k in range(len(L)):
            f.write(f"{golden_crc(L[k]):08x}\n")
            f.write(f"{golden_crc(R[k]):08x}\n")
    if full and pseudo_expected_crcs is not None:
        with open(job_dir / "golden_pseudo.hex", "w", encoding="ascii", newline="\n") as f:
            f.write("\n".join(pseudo_crcs) + "\n")
        meta["golden"] = {
            "profile": "full_rtl",
            "pseudo_mode": "expected_crc",
            "pseudo": "expected pseudo CRCs from scenario verify.pseudo_crc32 (external D64 SGM "
                      "reference golden, e.g. assets/real_pair_golden.json sgm_real_pair_d64_golden)",
            "pseudo_crc": "zlib.crc32 over RGB565 pixels as little-endian uint16 bytes",
        }
    elif full and pseudo_golden:
        with open(job_dir / "golden_pseudo.hex", "w", encoding="ascii", newline="\n") as f:
            f.write("\n".join(pseudo_crcs) + "\n")
        meta["golden"] = {
            "profile": "full_stub",
            "stub_formula": formula,
            "rect": "identity LUT (soc_lut_preload_src); gray = RGB565->gray8 of soc_rect_engine; "
                    "rect_valid = (x<639 && y<479)",
            "pseudo": "soc_pseudo_writer.sv semantics via cocotb golden.pseudo_expected_pixels "
                      "with the identity-LUT rect mask planes (not pseudo_masks defaults)",
            "pseudo_crc": "zlib.crc32 over RGB565 pixels as little-endian uint16 bytes",
        }
    elif full:
        meta["golden"] = {
            "profile": "full_rtl",
            "pseudo_mode": "slot_commit",
            "pseudo": "expected pseudo CRC = zlib.crc32 of the PSEUDO slot the pseudo writer "
                      "committed (real SGM RTL output; no SGM algorithm golden is applied)",
            "pseudo_crc": "zlib.crc32 over RGB565 pixels as little-endian uint16 bytes",
        }
    (job_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=1), encoding="utf-8")
    return {"pairs": len(L), "meta": meta}


def parse_hex_u16(path: Path) -> np.ndarray:
    txt = Path(path).read_text(encoding="ascii", errors="replace")
    vals = np.array([int(x, 16) for x in txt.split()], dtype=np.uint32)
    return vals & 0xFFFF


def compare_capture(path: Path, golden565: np.ndarray) -> dict:
    got = parse_hex_u16(path)
    n = min(got.size, golden565.size)
    neq = np.nonzero(got[:n] != golden565[:n])[0]
    return {
        "count": int(n),
        "expected_count": int(golden565.size),
        "mismatches": int(neq.size + abs(int(got.size) - int(golden565.size))),
        "first_index": int(neq[0]) if neq.size else None,
        "first_xy": [int(neq[0] % IMG_W), int(neq[0] // IMG_W)] if neq.size else None,
        "expected": int(golden565[neq[0]]) if neq.size else None,
        "got": int(got[neq[0]]) if neq.size else None,
        "ok": bool(n == int(golden565.size) and got.size == golden565.size and neq.size == 0),
    }
