"""JET32 RGB565 palette golden (SOC_SPEC appendix A / soc_pseudo_writer.sv).

The 32-entry table is the one hard-coded in ``jet_rgb()`` of
``soc_pseudo_writer.sv`` and listed in SOC_SPEC.md appendix A.  ``d = 0`` is
deep blue, ``d = 31`` deep red; ``d`` is the *clamped* disparity class.

    d_raw = (disp_final + 8) >> 4        # disp_final = result word[63:48]
    d     = min(d_raw, 31)

Usage
-----
    from jet32 import JET32, jet_rgb, disparity_index
    rgb = jet_rgb(disparity_index(disp_final))
"""

from __future__ import annotations

__all__ = [
    "JET32", "JET32_RGB565", "INVALID_PIXEL", "jet_rgb", "jet_rgb_or_invalid",
    "disparity_index", "disp_final_from_d",
]

# Index d = 0..31 -> RGB565
JET32: tuple[int, ...] = (
    0x0010, 0x0014, 0x0019, 0x001D, 0x003F, 0x013F, 0x023F, 0x033F,
    0x045F, 0x055F, 0x065F, 0x075E, 0x1FFA, 0x3FF7, 0x57F4, 0x6FF1,
    0x8FED, 0xA7EA, 0xBFE7, 0xD7E3, 0xF7C0, 0xFEC0, 0xFDE0, 0xFCE0,
    0xFBE0, 0xFB00, 0xFA00, 0xF920, 0xE820, 0xC800, 0xA000, 0x8000,
)
JET32_RGB565 = JET32  # alias
INVALID_PIXEL = 0x0000


def jet_rgb(d: int) -> int:
    """Return the RGB565 entry for disparity class ``d`` (0..31).

    Raises ValueError for d outside 0..31: the RTL's ``default: 16'h8000`` is
    only reachable for X/Z input to the 5-bit function, never for a legal
    ``d = min(d_raw, 31)``; silently mapping out-of-range indices to 31 (or to
    0x8000) would hide a golden bug.
    """
    d = int(d)
    if not 0 <= d < 32:
        raise ValueError(f"JET32 index out of range: {d}")
    return JET32[d]


def jet_rgb_or_invalid(d: int) -> int:
    """JET32 lookup with the invalid-pixel value 0x0000 for bad indices."""
    try:
        return JET32[int(d)]
    except (IndexError, ValueError, TypeError):
        return INVALID_PIXEL


def disparity_index(disp_final: int) -> int:
    """RTL: d_raw = ({1'b0, disp_final} + 8) >> 4; d = min(d_raw, 31).

    ``disp_final`` is the 16-bit result word field [63:48].
    """
    d_raw = ((int(disp_final) & 0xFFFF) + 8) >> 4
    return 31 if d_raw > 31 else d_raw


def disp_final_from_d(d: int) -> int:
    """Convenience for stimulus: disp_final = d * 16 (gives d_raw == d)."""
    d = int(d)
    if not 0 <= d < 32:
        raise ValueError(d)
    return d * 16
