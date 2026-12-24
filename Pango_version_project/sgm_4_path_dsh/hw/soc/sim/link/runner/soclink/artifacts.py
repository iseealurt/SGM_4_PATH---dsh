"""Job artifact helpers for soclink: listing, safe text reads, frame PNGs, cleanup.

Everything in this module is read-only on existing evidence, except for:
  * frame_image() writes tool-generated ``frameimg_<side>_<pair>_<mode>.png`` files
    inside the job's own artifact directory (never touches original dumps).
  * cleanup_jobs(apply=True) removes old job directories after safety checks.
"""
from __future__ import annotations

import codecs
import json
import os
import posixpath
import re
import shutil
from datetime import datetime
from pathlib import Path

import numpy as np
from PIL import Image

from . import imageproc, paths
from .jobs import TERMINAL

MAX_READ_BYTES = 262144
MIN_READ_BYTES = 256
DEFAULT_READ_BYTES = 65536
MAX_KEEP = 500

_JOB_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

TEXT_EXTS = {
    ".json", ".jsonl", ".log", ".txt", ".hex", ".md", ".yaml", ".yml", ".csv",
    ".sv", ".v", ".py", ".sh", ".cfg", ".ini", ".xml", ".crc",
}
BINARY_EXTS = {
    ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".zip", ".gz", ".tar",
    ".bin", ".pdf", ".o", ".exe", ".so", ".dll",
}

SIDE_LEFT = "left"
SIDE_RIGHT = "right"
VALID_SIDES = (SIDE_LEFT, SIDE_RIGHT)
VALID_MODES = ("golden", "captured", "diff")


class ArtifactError(Exception):
    """Domain error with a stable machine-readable code (mapped to MCP ToolError)."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


# ---------------------------------------------------------------------------
# job directory resolution (strictly confined to <link>/artifacts/jobs)
# ---------------------------------------------------------------------------
def jobs_base_dir() -> Path:
    return paths.jobs_dir().resolve()


def resolve_job_dir(job_id) -> Path:
    if not isinstance(job_id, str) or not job_id.strip():
        raise ArtifactError("BAD_REQUEST", "job_id is required")
    if not _JOB_ID_RE.match(job_id) or ".." in job_id or ":" in job_id:
        raise ArtifactError("BAD_REQUEST", f"invalid job_id '{job_id}'")
    base = jobs_base_dir()
    d = (base / job_id).resolve()
    if d.parent != base:
        raise ArtifactError("BAD_REQUEST", f"invalid job_id '{job_id}' (outside the jobs directory)")
    if not d.is_dir():
        raise ArtifactError("NOT_FOUND", f"unknown job_id '{job_id}'")
    return d


def _rel_posix(p: Path, root: Path) -> str:
    return p.relative_to(root).as_posix()


def _is_binary_file(path: Path, size: int | None = None) -> bool:
    ext = path.suffix.lower()
    if ext in TEXT_EXTS:
        return False
    if ext in BINARY_EXTS:
        return True
    try:
        if size is None:
            size = path.stat().st_size
        with open(path, "rb") as f:
            head = f.read(4096)
    except OSError:
        return True
    if b"\x00" in head:
        return True
    dec = codecs.getincrementaldecoder("utf-8")("strict")
    try:
        dec.decode(head, final=(size <= len(head)))
        return False
    except UnicodeDecodeError:
        return True


# ---------------------------------------------------------------------------
# 1) link_list_artifacts
# ---------------------------------------------------------------------------
def list_artifacts(job_id) -> dict:
    d = resolve_job_dir(job_id)
    files: list[dict] = []
    for root, dirs, names in os.walk(d, followlinks=False):
        rootp = Path(root)
        # never descend into symlinked directories
        dirs[:] = sorted(n for n in dirs if not (rootp / n).is_symlink())
        for n in sorted(names):
            p = rootp / n
            try:
                if p.is_symlink() or not p.is_file():
                    continue
                st = p.stat()
            except OSError:
                continue
            rel = _rel_posix(p, d)
            files.append({
                "name": rel,
                "size": int(st.st_size),
                "type": "binary" if _is_binary_file(p, st.st_size) else "text",
                "ext": p.suffix.lower().lstrip("."),
                "modified": datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%dT%H:%M:%S"),
            })
    files.sort(key=lambda f: f["name"])
    total = sum(f["size"] for f in files)
    return {
        "ok": True,
        "job_id": job_id,
        "dir": str(d),
        "count": len(files),
        "total_bytes": total,
        "files": files,
    }


# ---------------------------------------------------------------------------
# 2) link_read_artifact
# ---------------------------------------------------------------------------
def _safe_artifact_path(job_dir: Path, name) -> tuple[str, Path]:
    if not isinstance(name, str) or not name.strip():
        raise ArtifactError("BAD_REQUEST", "name is required")
    if "\x00" in name:
        raise ArtifactError("BAD_REQUEST", "invalid artifact name (NUL byte)")
    raw = name.strip().replace("\\", "/")
    if ":" in raw:
        raise ArtifactError("BAD_REQUEST", f"artifact name must be a plain relative path inside the job directory: '{name}'")
    if raw.startswith("/") or raw.startswith("~"):
        raise ArtifactError("BAD_REQUEST", f"artifact name must be relative to the job directory: '{name}'")
    # normalize './x', 'a/./b', 'a/../b' etc., then require the result to stay inside
    norm = posixpath.normpath(raw)
    if norm in ("", ".", "..") or norm.startswith("../") or norm.startswith("/"):
        raise ArtifactError("BAD_REQUEST", f"artifact name must stay inside the job directory: '{name}'")
    joined = (job_dir / Path(*norm.split("/"))).resolve()
    try:
        joined.relative_to(job_dir)
    except ValueError:
        raise ArtifactError("BAD_REQUEST", f"artifact name escapes the job directory: '{name}'")
    if joined == job_dir:
        raise ArtifactError("BAD_REQUEST", f"artifact name must point to a file inside the job directory: '{name}'")
    return norm, joined


def read_artifact(job_id, name, max_bytes=DEFAULT_READ_BYTES) -> dict:
    d = resolve_job_dir(job_id)
    norm, p = _safe_artifact_path(d, name)
    if not p.is_file():
        raise ArtifactError("NOT_FOUND", f"artifact '{name}' not found in job {job_id}")
    try:
        mb = int(max_bytes)
    except (TypeError, ValueError):
        raise ArtifactError("BAD_REQUEST", f"max_bytes must be an integer (got {max_bytes!r})")
    mb = max(MIN_READ_BYTES, min(mb, MAX_READ_BYTES))
    try:
        size = int(p.stat().st_size)
        with open(p, "rb") as f:
            data = f.read(mb)
    except OSError as e:
        raise ArtifactError("ARTIFACT_ERROR", f"cannot read artifact '{name}': {e}")
    truncated = size > len(data)
    dec = codecs.getincrementaldecoder("utf-8")("strict")
    try:
        content = dec.decode(data, final=not truncated)
    except UnicodeDecodeError:
        raise ArtifactError(
            "BINARY_FILE",
            f"artifact '{name}' is not valid UTF-8 text ({size} bytes); only text artifacts can be read "
            "(use link_list_artifacts for metadata or link_get_frame_image for capture images)",
        )
    return {
        "ok": True,
        "job_id": job_id,
        "name": norm,
        "path": str(p),
        "encoding": "utf-8",
        "size": size,
        "bytes_read": len(data),
        "max_bytes": mb,
        "truncated": truncated,
        "content": content,
    }


# ---------------------------------------------------------------------------
# 3) link_get_frame_image
# ---------------------------------------------------------------------------
def _parse_pair(pair) -> int:
    if isinstance(pair, bool) or pair is None:
        raise ArtifactError("BAD_REQUEST", f"pair must be a non-negative integer (got {pair!r})")
    if isinstance(pair, int):
        k = pair
    elif isinstance(pair, float) and pair.is_integer():
        k = int(pair)
    elif isinstance(pair, str) and re.fullmatch(r"[+-]?\d+", pair.strip()):
        k = int(pair.strip())
    else:
        raise ArtifactError("BAD_REQUEST", f"pair must be a non-negative integer (got {pair!r})")
    if k < 0:
        raise ArtifactError("BAD_REQUEST", f"pair must be >= 0 (got {k})")
    return k


def _job_meta(d: Path, job_id: str) -> tuple[dict, int]:
    mp = d / "meta.json"
    if not mp.is_file():
        raise ArtifactError("NOT_FOUND", f"meta.json is missing for job {job_id}; cannot determine pair count")
    try:
        meta = json.loads(mp.read_text(encoding="utf-8"))
        pairs = meta.get("pairs") if isinstance(meta, dict) else None
        n = len(pairs)
    except Exception as e:
        raise ArtifactError("ARTIFACT_ERROR", f"meta.json is unreadable for job {job_id}: {type(e).__name__}: {e}")
    if n <= 0:
        raise ArtifactError("ARTIFACT_ERROR", f"meta.json for job {job_id} lists no pairs")
    return meta, n


def _load_golden565(d: Path, meta: dict, job_id: str, pair: int, side: str, npairs: int) -> tuple[np.ndarray, str]:
    """Golden RGB565 pixels for one pair/side, from the job's frames hex (or the input PNG)."""
    hexp = d / f"frames_{side}.hex"
    if hexp.is_file():
        arr = imageproc.parse_hex_u16(hexp).astype(np.uint16)
        expect = npairs * imageproc.IMG_PIX
        if arr.size != expect:
            raise ArtifactError(
                "ARTIFACT_ERROR",
                f"{hexp.name} has {arr.size} pixels, expected {npairs} pairs * {imageproc.IMG_PIX} = {expect}",
            )
        sl = arr[pair * imageproc.IMG_PIX:(pair + 1) * imageproc.IMG_PIX].copy()
        return sl, "frames_hex"
    # fallback: original input image referenced by meta.json (if still present)
    try:
        rel = meta["pairs"][pair][side]["path"]
    except Exception:
        raise ArtifactError("ARTIFACT_ERROR", f"meta.json has no input path for pair {pair} side {side}")
    p = imageproc.resolve_input(rel)
    if not p.is_file():
        raise ArtifactError(
            "INPUT_MISSING",
            f"golden input for pair {pair} side {side} not found: {p} (frames_{side}.hex is also missing)",
        )
    try:
        return imageproc.load_rgb565(p).astype(np.uint16), "input_png"
    except imageproc.ImageError as e:
        raise ArtifactError("IMAGE_ERROR", str(e))


def _load_capture565(d: Path, job_id: str, pair: int, side: str) -> tuple[np.ndarray, Path]:
    p = d / f"cap_{side}_{pair}.hex"
    if not p.is_file():
        raise ArtifactError(
            "NOT_FOUND",
            f"capture dump '{p.name}' not found in job {job_id} (the simulation may not have produced it)",
        )
    arr = imageproc.parse_hex_u16(p).astype(np.uint16)
    if arr.size != imageproc.IMG_PIX:
        raise ArtifactError(
            "ARTIFACT_ERROR",
            f"{p.name} has {arr.size} pixels, expected {imageproc.IMG_W}x{imageproc.IMG_H}={imageproc.IMG_PIX}",
        )
    return arr, p


def _rgb888(pix565: np.ndarray) -> np.ndarray:
    """RGB565 -> (480, 640, 3) uint8, matching the displayed golden RGB888 expansion."""
    raw = imageproc.golden_bytes(pix565)
    return np.frombuffer(raw, dtype=np.uint8).reshape(imageproc.IMG_H, imageproc.IMG_W, 3)


def _write_png(rgb: np.ndarray, out: Path) -> None:
    tmp = out.with_name(out.name + ".tmp")
    try:
        Image.fromarray(rgb, "RGB").save(tmp, format="PNG")
        os.replace(tmp, out)
    finally:
        try:
            if tmp.exists():
                tmp.unlink()
        except OSError:
            pass


def frame_image(job_id, pair, side, mode="diff") -> dict:
    if not isinstance(side, str) or side not in VALID_SIDES:
        raise ArtifactError("BAD_REQUEST", f"side must be one of {list(VALID_SIDES)} (got {side!r})")
    if not isinstance(mode, str) or mode not in VALID_MODES:
        raise ArtifactError("BAD_REQUEST", f"mode must be one of {list(VALID_MODES)} (got {mode!r})")
    k = _parse_pair(pair)
    d = resolve_job_dir(job_id)
    meta, npairs = _job_meta(d, job_id)
    if k >= npairs:
        raise ArtifactError("BAD_REQUEST", f"pair {k} out of range for job {job_id}: valid pairs are 0..{npairs - 1}")

    width, height = imageproc.IMG_W, imageproc.IMG_H
    total = imageproc.IMG_PIX
    obj: dict = {
        "ok": True, "job_id": job_id, "pair": k, "side": side, "mode": mode,
        "width": width, "height": height, "pixel_format": "RGB565", "png_mode": "RGB",
    }

    if mode == "golden":
        golden, src = _load_golden565(d, meta, job_id, k, side, npairs)
        rgb = _rgb888(golden)
        obj["golden_source"] = src
    elif mode == "captured":
        cap, _ = _load_capture565(d, job_id, k, side)
        rgb = _rgb888(cap)
    else:  # diff
        golden, src = _load_golden565(d, meta, job_id, k, side, npairs)
        cap, _ = _load_capture565(d, job_id, k, side)
        diff = (cap != golden).reshape(imageproc.IMG_H, imageproc.IMG_W)
        cap_rgb = _rgb888(cap)
        # same pixels: grayscale of the captured image; differing pixels: pure red
        cap_luma = cap_rgb.astype(np.uint32)
        gray = ((cap_luma[..., 0] * 77 + cap_luma[..., 1] * 150 + cap_luma[..., 2] * 29) >> 8).astype(np.uint8)
        rgb = np.repeat(gray[:, :, None], 3, axis=2)
        rgb[diff] = (255, 0, 0)
        mism = int(diff.sum())
        obj["golden_source"] = src
        obj["mismatches"] = mism
        obj["total"] = int(total)
        obj["match"] = mism == 0
        if mism:
            idx = int(np.nonzero(diff.reshape(-1))[0][0])
            obj["first_index"] = idx
            obj["first_xy"] = [idx % width, idx // width]
            obj["first_expected"] = int(golden[idx])
            obj["first_got"] = int(cap[idx])

    name = f"frameimg_{side}_{k}_{mode}.png"
    out = d / name
    _write_png(rgb, out)
    obj["name"] = name
    obj["path"] = str(out)
    obj["size_bytes"] = int(out.stat().st_size)
    return obj


# ---------------------------------------------------------------------------
# 4) link_cleanup_jobs
# ---------------------------------------------------------------------------
def _dir_size(d: Path) -> int:
    total = 0
    for root, dirs, names in os.walk(d, followlinks=False):
        rootp = Path(root)
        dirs[:] = [n for n in dirs if not (rootp / n).is_symlink()]
        for n in names:
            p = rootp / n
            try:
                if p.is_symlink() or not p.is_file():
                    continue
                total += int(p.stat().st_size)
            except OSError:
                pass
    return total


def _job_status(d: Path):
    """Status from the on-disk job.json, or None if missing/unreadable/invalid."""
    jp = d / "job.json"
    if not jp.is_file():
        return None
    try:
        j = json.loads(jp.read_text(encoding="utf-8"))
    except Exception:
        return None
    if not isinstance(j, dict):
        return None
    st = j.get("status")
    return st if isinstance(st, str) and st else None


def _parse_keep(keep) -> int:
    if isinstance(keep, bool) or keep is None:
        raise ArtifactError("BAD_REQUEST", f"keep must be an integer between 1 and {MAX_KEEP} (got {keep!r})")
    if isinstance(keep, float):
        if not keep.is_integer():
            raise ArtifactError("BAD_REQUEST", f"keep must be an integer between 1 and {MAX_KEEP} (got {keep!r})")
        k = int(keep)
    elif isinstance(keep, str):
        try:
            k = int(keep.strip())
        except ValueError:
            raise ArtifactError("BAD_REQUEST", f"keep must be an integer between 1 and {MAX_KEEP} (got {keep!r})")
    else:
        try:
            k = int(keep)
        except (TypeError, ValueError):
            raise ArtifactError("BAD_REQUEST", f"keep must be an integer between 1 and {MAX_KEEP} (got {keep!r})")
    if k < 1:
        raise ArtifactError("BAD_REQUEST", f"keep must be >= 1 (got {k}); refusing to remove all jobs")
    if k > MAX_KEEP:
        raise ArtifactError("BAD_REQUEST", f"keep={k} is unreasonably large (max {MAX_KEEP})")
    return k


def cleanup_jobs(keep=5, apply=False, live_status=None) -> dict:
    """Prune old job artifact directories.

    Candidates are all job directories except the newest ``keep`` (sorted by
    directory name / job id). Non-terminal jobs (on disk job.json or live
    manager state) and directories without a readable job.json are never removed.
    """
    keep_n = _parse_keep(keep)
    base = jobs_base_dir()
    dirs = [c for c in base.iterdir() if c.is_dir() and not c.is_symlink()]
    dirs.sort(key=lambda p: p.name, reverse=True)
    keep_dirs = dirs[:keep_n]
    kept = []
    for p in keep_dirs:
        kept.append({"job_id": p.name, "status": _job_status(p), "size_bytes": _dir_size(p)})

    def _live(jid):
        if live_status is None:
            return None
        try:
            return live_status(jid)
        except Exception:
            return None

    candidates: list[tuple[Path, dict]] = []
    skipped: list[dict] = []
    for p in dirs[keep_n:]:
        st = _job_status(p)
        lv = _live(p.name)
        if st is None:
            skipped.append({"job_id": p.name, "status": lv, "reason": "job.json missing or unreadable; skipped for safety"})
            continue
        if st not in TERMINAL or (lv is not None and lv not in TERMINAL):
            skipped.append({"job_id": p.name, "status": st, "live_status": lv,
                            "reason": "job is not terminal (queued/running/building); not deleted"})
            continue
        candidates.append((p, {"job_id": p.name, "status": st, "size_bytes": _dir_size(p)}))

    would = [meta for _, meta in candidates]
    estimate = sum(m["size_bytes"] for m in would)
    result = {
        "ok": True,
        "apply": bool(apply),
        "dry_run": not bool(apply),
        "keep": keep_n,
        "jobs_dir": str(base),
        "jobs_total": len(dirs),
        "kept": [p.name for p in keep_dirs],
        "kept_jobs": kept,
        "would_delete": would,
        "would_delete_count": len(would),
        "skipped": skipped,
        "deleted": [],
        "deleted_count": 0,
        "freed_bytes": estimate if not apply else 0,
        "freed_bytes_estimate": estimate,
        "errors": [],
    }
    if not apply:
        return result

    freed = 0
    deleted: list[dict] = []
    errors: list[dict] = []
    for p, meta in candidates:
        # Final safety checks immediately before deletion.
        try:
            rp = p.resolve()
        except OSError as e:
            errors.append({"job_id": p.name, "error": f"cannot resolve path: {e}"})
            continue
        if p.is_symlink() or rp.parent != base:
            errors.append({"job_id": p.name, "error": "path is not a direct child directory of the jobs directory; not deleted"})
            continue
        st2 = _job_status(p)
        lv2 = _live(p.name)
        if st2 is None or st2 not in TERMINAL or (lv2 is not None and lv2 not in TERMINAL):
            skipped.append({"job_id": p.name, "status": st2, "live_status": lv2,
                            "reason": "job became non-terminal or unreadable before deletion; not deleted"})
            continue
        try:
            shutil.rmtree(p)
        except Exception as e:
            errors.append({"job_id": p.name, "error": f"{type(e).__name__}: {e}"})
            continue
        freed += int(meta["size_bytes"])
        deleted.append(meta)

    result.update({
        "deleted": deleted,
        "deleted_count": len(deleted),
        "freed_bytes": freed,
        "errors": errors,
    })
    return result
