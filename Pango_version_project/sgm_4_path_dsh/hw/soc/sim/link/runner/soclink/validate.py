"""Read-only scenario validation for soclink.

Checks YAML load, supported kind/profile, input image presence + 640x480 RGB PNG
format, pair counts, golden RGB565 CRC32s and the current build cache status.
It never compiles, never runs a simulation and never writes anything.
"""
from __future__ import annotations

import hashlib
from pathlib import Path

from PIL import Image

from . import build, imageproc, scenario, wsl

EXPECTED_W, EXPECTED_H = imageproc.IMG_W, imageproc.IMG_H
KNOWN_KINDS = ("boot_check", "e2e_raw", "e2e_full")
KNOWN_PROFILES = build.PROFILES
# kind -> allowed profile(s) (None: any profile)
KIND_PROFILE = {"boot_check": None, "e2e_raw": "raw_axiram",
                "e2e_full": ("full_stub", "full_rtl", "full_rtl_calib")}
MAX_PAIRS = 4  # imageproc.prepare_e2e limit


def _validate_image(raw, label: str, problems: list[str]) -> dict:
    info: dict = {"path": raw if isinstance(raw, str) else str(raw)}
    if not isinstance(raw, str) or not raw.strip():
        problems.append(f"{label}: input path is empty or not a string")
        info["exists"] = False
        return info
    try:
        p = imageproc.resolve_input(raw)
    except Exception as e:
        problems.append(f"{label}: cannot resolve path '{raw}': {type(e).__name__}: {e}")
        info["exists"] = False
        return info
    info["resolved_path"] = str(p)
    info["exists"] = p.is_file()
    if not info["exists"]:
        problems.append(f"{label}: file not found: {p}")
        return info
    try:
        info["size_bytes"] = int(p.stat().st_size)
        info["sha256"] = hashlib.sha256(p.read_bytes()).hexdigest()
    except OSError as e:
        problems.append(f"{label}: cannot read file {p}: {e}")
        return info
    try:
        with Image.open(p) as im:
            info["format"] = im.format
            info["width"], info["height"] = int(im.size[0]), int(im.size[1])
            info["mode"] = im.mode
            im.load()  # fully decode to catch truncated/corrupt files
    except Exception as e:
        problems.append(f"{label}: not a readable image ({p}): {type(e).__name__}: {e}")
        return info
    if info["format"] != "PNG":
        problems.append(f"{label}: expected PNG format, got {info['format']}")
    size_ok = (info["width"], info["height"]) == (EXPECTED_W, EXPECTED_H)
    if not size_ok:
        problems.append(
            f"{label}: expected {EXPECTED_W}x{EXPECTED_H}, got {info['width']}x{info['height']} ({p})"
        )
    if info["mode"] != "RGB":
        problems.append(f"{label}: expected RGB PNG, got mode {info['mode']} ({p})")
    if size_ok:
        try:
            pix = imageproc.load_rgb565(p)
            info["crc32_rgb888"] = f"{imageproc.golden_crc(pix):08x}"
        except Exception as e:
            problems.append(f"{label}: RGB565/golden CRC computation failed ({p}): {type(e).__name__}: {e}")
    return info


def _build_info(profile: str, problems: list[str]) -> dict:
    info: dict = {"profile": profile, "source_hash": None, "outdir": None, "cache_status": "unknown"}
    try:
        h = build.source_hash(profile)
    except Exception as e:
        problems.append(f"build sources: cannot compute source_hash: {type(e).__name__}: {e}")
        return info
    info["source_hash"] = h
    info["source_hash_short"] = h[:12]
    info["outdir"] = build.outdir_for(profile, h)
    info["sgm_stub"] = build.PROFILE_STUB.get(profile)
    try:
        cp = wsl.run_wsl(
            ["bash", "-c", f"test -x '{info['outdir']}/obj/Vtb_soc_link' && echo OK"],
            timeout=20,
        )
        cached = cp.returncode == 0 and "OK" in (cp.stdout or "")
        info["cache_status"] = "cached" if cached else "not_built"
        info["cached"] = bool(cached)
    except Exception as e:
        info["cache_status"] = "unknown"
        info["cached"] = None
        info["cache_check_error"] = f"{type(e).__name__}: {e}"
    return info


def validate_scenario(name) -> dict:
    """Validate a scenario without building or simulating.

    Raises scenario.ScenarioError for unknown scenarios / invalid YAML.
    Returns a dict ``{ok, problems, warnings, inputs, kind, profile, ...}``.
    """
    scen = scenario.load(name)

    problems: list[str] = []
    warnings: list[str] = []

    yaml_file = scen.get("_file")
    yaml_path = Path(yaml_file) if isinstance(yaml_file, str) and yaml_file else None
    yaml_exists = bool(yaml_path and yaml_path.is_file())
    if not yaml_exists:
        problems.append(f"scenario YAML file not found: {yaml_file}")

    kind = scen.get("kind", "boot_check")
    profile = scen.get("profile", "raw_axiram")
    if scen.get("schema") != "soclink/scenario/1":
        problems.append(f"schema: expected 'soclink/scenario/1', got {scen.get('schema')!r}")
    if not isinstance(scen.get("name"), str) or not scen.get("name"):
        problems.append("name: scenario name is missing")
    if kind not in KNOWN_KINDS:
        problems.append(f"kind: unsupported scenario kind {kind!r} (supported: {', '.join(KNOWN_KINDS)})")
    if profile not in KNOWN_PROFILES:
        problems.append(f"profile: unknown profile {profile!r} (available: {', '.join(KNOWN_PROFILES)})")
    elif kind in KIND_PROFILE and KIND_PROFILE[kind]:
        _allowed = KIND_PROFILE[kind]
        _allowed = (_allowed,) if isinstance(_allowed, str) else tuple(_allowed)
        if profile not in _allowed:
            problems.append(f"profile: kind {kind!r} requires profile {' or '.join(repr(a) for a in _allowed)}, got {profile!r}")
    verify = scen.get("verify")
    if verify is not None:
        if not isinstance(verify, dict):
            problems.append(f"verify: expected a mapping, got {type(verify).__name__}")
        else:
            pm = verify.get("pseudo_golden")
            if pm is not None and pm not in ("stub", "slot", "expected"):
                problems.append(f"verify.pseudo_golden: expected 'stub', 'expected' or 'slot', got {pm!r}")
            elif pm == "stub" and profile != "full_stub":
                problems.append("verify.pseudo_golden='stub' requires profile 'full_stub'")
            elif pm == "expected":
                pc = verify.get("pseudo_crc32")
                _nin = len((scen.get("inputs") or {}).get("left") or [])
                if (not isinstance(pc, list) or len(pc) != _nin
                        or not all(isinstance(x, str) and len(x) == 8 for x in pc)
                        or not all(all(ch in "0123456789abcdefABCDEF" for ch in x) for x in pc)):
                    problems.append("verify.pseudo_crc32: expected a list of 8-hex-digit CRC32 strings, one per pair")
            elif kind == "e2e_full" and pm is None and profile in ("full_rtl", "full_rtl_calib"):
                warnings.append("verify.pseudo_golden not set: full_rtl defaults to 'slot' (committed PSEUDO slot CRC, no SGM golden)")

    limits = scen.get("limits") or {}
    if not isinstance(limits, dict):
        problems.append(f"limits: expected a mapping, got {type(limits).__name__}")
        limits = {}
    for key in ("max_wall_s", "max_sim_time_ms"):
        v = limits.get(key)
        if v is None:
            warnings.append(f"limits.{key} is not set (defaults apply)")
        elif isinstance(v, bool) or not isinstance(v, (int, float)) or v <= 0:
            problems.append(f"limits.{key}: expected a positive number, got {v!r}")

    inputs_out: dict = {}
    npairs = 0
    expected_inputs = 0

    if kind in ("e2e_raw", "e2e_full"):
        inputs = scen.get("inputs")
        if not isinstance(inputs, dict):
            problems.append("inputs: expected a mapping with 'left' and 'right' image lists")
            inputs = {}
        left = inputs.get("left")
        right = inputs.get("right")
        if not isinstance(left, list) or not left:
            problems.append("inputs.left: expected a non-empty list of image paths")
            left = left if isinstance(left, list) else []
        if not isinstance(right, list) or not right:
            problems.append("inputs.right: expected a non-empty list of image paths")
            right = right if isinstance(right, list) else []
        if len(left) != len(right):
            problems.append(
                f"inputs: left ({len(left)}) and right ({len(right)}) must have the same number of images"
            )
        else:
            npairs = len(left) if left else 0
        expected_inputs = len(left) + len(right)
        if len(left) > MAX_PAIRS or len(right) > MAX_PAIRS:
            problems.append(
                f"inputs: v1 supports at most {MAX_PAIRS} pairs (got left={len(left)}, right={len(right)})"
            )
        for side, lst in (("left", left), ("right", right)):
            items = []
            for i, raw in enumerate(lst):
                info = _validate_image(raw, f"inputs.{side}[{i}]", problems)
                info["side"] = side
                info["pair"] = i
                items.append(info)
            inputs_out[side] = items
    elif kind == "boot_check":
        if isinstance(scen.get("inputs"), dict) and (scen["inputs"].get("left") or scen["inputs"].get("right")):
            warnings.append("inputs: boot_check ignores inputs (only e2e_raw/e2e_full use image inputs)")
    else:
        # unsupported kind already reported; still expose raw inputs if present
        if isinstance(scen.get("inputs"), dict):
            inputs_out = {"left": scen["inputs"].get("left") or [], "right": scen["inputs"].get("right") or []}

    build_info = _build_info(profile, problems)

    golden_crc = None
    if kind in ("e2e_raw", "e2e_full") and inputs_out.get("left") and inputs_out.get("right"):
        lcrcs = [i.get("crc32_rgb888") for i in inputs_out["left"]]
        rcrcs = [i.get("crc32_rgb888") for i in inputs_out["right"]]
        if all(lcrcs) and all(rcrcs) and len(lcrcs) == len(rcrcs):
            golden_crc = [
                {"pair": k, "left": lcrcs[k], "right": rcrcs[k]} for k in range(len(lcrcs))
            ]

    return {
        "ok": not problems,
        "scenario": name,
        "kind": kind,
        "profile": profile,
        "yaml": {"path": str(yaml_path) if yaml_path else None, "exists": yaml_exists},
        "npairs": npairs,
        "expected_inputs": expected_inputs,
        "inputs": inputs_out,
        "golden_crc": golden_crc,
        "build": build_info,
        "problems": problems,
        "warnings": warnings,
    }
