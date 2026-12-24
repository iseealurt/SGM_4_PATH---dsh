"""Bitstream inspection and project freshness audit for pdsflow (pure stdlib).

Why the header/payload distinction matters
-------------------------------------------
PDS ``.sbit`` files produced for this project from the same routed database
differ only in a few header date/time bytes (ASCII ``MM/DD/YY`` and
``HH:MM:SS`` fields).  A naive SHA-256/mtime comparison therefore reports
"changed" for a pure re-export, while a real logic change alters the payload.
This module separates the two.

Observed layout of the Pango PDS 2025.2 ``.sbit`` samples in
``hw/soc/build/soc_top`` (all 9,188,552 bytes):

* bytes 0x00..0x90: tag/length/value metadata: magic/prefix, vendor
  ``PANGO MICROSYSTEMS, INC.``, design name, device ``Logos2-PG2L200H--6-FBB676``,
  date (tag ``c``, 9 bytes, e.g. ``12/23/26``), time (tag ``d``, 9 bytes, e.g.
  ``20:36:14``), tool ``Fabric Compiler``, version ``2025.2<211867>``, tags
  ``g``/``h``/``i`` and zero padding.
* bytes 0x91..0x660: zero padding in the inspected samples (first non-zero
  configuration word at offset 0x661 = 1633).
* from 0x661 onward: configuration payload; a logic change (e.g. v0.13 vs
  v0.15-clk4) differs at thousands of offsets starting at 3718.

``HEADER_BYTES = 1024`` is a conservative, round constant that covers all
metadata fields and zero padding and stops well before the first non-zero
payload word (0x661).  ``header_only`` is reported only when the files have
the same length, are not identical, and every differing byte lies at an offset
``< HEADER_BYTES`` (in practice: differences in the date/time/name fields or
padding).  A different length is never ``header_only``.

Status precedence in :func:`audit_project`
------------------------------------------
1. ``failed``         -- project dir missing, no sbit found, sbit invalid/empty
                         (heuristic: size > HEADER_BYTES and the Pango magic
                         string occurs within the first 64 bytes), or a stage
                         ``run.log`` contains an explicit failure marker.
2. ``stale_source``   -- newest RTL source mtime > sbit mtime + 1.0 s.
3. ``header_only``    -- reference given and comparison.header_only is True.
4. ``content_changed``-- reference given, not identical, and payload differs
                         (or lengths differ).
5. ``fresh``          -- valid sbit, no newer RTL source, no explicit failure
                         evidence, and either no reference or byte-identical
                         to the reference.

``fresh`` without a reference only means "no newer source mtime detected and
no failure marker seen"; it does not prove the bitstream matches current RTL.
When a reference is supplied, ``comparison`` compares reference (old) against
the selected sbit (new).

Limitations: mtime is not content evidence (copying a file, VCS checkout or
clock skew can mislead); ``run_ok`` is a crude marker scan because stage
``run.log`` files do not record a ``pds_exit`` code (only the older top-level
``pds2025_pnr_v0p13.log`` contained ``pds_exit=0``); vendor ``ipcore`` RTL is
not scanned by default; only files with common HDL extensions are considered
RTL and hidden files/directories are ignored.
"""

from __future__ import annotations

import datetime
import hashlib
import os
import re
import stat as stat_module
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple, Union

#: Bytes [0, HEADER_BYTES) are treated as the metadata header region.
#: See module docstring for the observed layout and rationale.
HEADER_BYTES = 1024

#: Magic text found in the metadata header of Pango bitstreams.
_SBIT_MAGIC = b"PANGO MICROSYSTEMS, INC."

#: audit_project embeds a compact comparison dict; full content-changed
#: comparisons can have hundreds of thousands of diff ranges.  64 is plenty
#: for evidence while diff_bytes / diff_range_count remain exact and
#: diff_ranges_truncated is set when more ranges exist.  Call
#: compare_bitstreams() directly (max_ranges=None) for the complete list.
AUDIT_MAX_DIFF_RANGES = 64

#: RTL source extensions considered when looking for the newest source file.
RTL_EXTS = frozenset(
    (".v", ".sv", ".vh", ".svh", ".vhd", ".vhdl", ".vp", ".vg", ".vm", ".inc")
)

#: Directories under a stage that hold backups, not the current stage log.
_BACKUP_DIR_NAMES = frozenset(("bak", "logbackup", "report_db"))

_DEFAULT_RTL_RELS = (
    "hw/soc/rtl",
    "hw/sgm_d64/rtl",
    "third_party/verilog-axi/rtl",
)

_CHUNK = 1024 * 1024
_STATUSES = ("fresh", "header_only", "content_changed", "stale_source", "failed")


# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

def _iso(mtime: float) -> str:
    """Local-time ISO-8601 string (seconds precision), matching paths.file_info."""
    return datetime.datetime.fromtimestamp(mtime).strftime("%Y-%m-%dT%H:%M:%S")


def _decode_text_bytes(raw: bytes) -> str:
    if raw.startswith(b"\xff\xfe") or raw.startswith(b"\xfe\xff"):
        return raw.decode("utf-16", errors="replace")
    if raw.startswith(b"\xef\xbb\xbf"):
        return raw.decode("utf-8-sig", errors="replace")
    sample = raw[:4096]
    if sample and sample.count(b"\x00") > len(sample) // 4:
        even_zero = sum(1 for i in range(0, len(sample), 2) if sample[i] == 0)
        odd_zero = sum(1 for i in range(1, len(sample), 2) if sample[i] == 0)
        encoding = "utf-16-le" if odd_zero >= even_zero else "utf-16-be"
        return raw.decode(encoding, errors="replace")
    return raw.decode("utf-8", errors="replace")


def _read_text(path: Union[str, os.PathLike]) -> str:
    with open(os.fspath(path), "rb") as handle:
        return _decode_text_bytes(handle.read())


# ---------------------------------------------------------------------------
# Bitstream info / comparison
# ---------------------------------------------------------------------------

def sbit_info(path: Union[str, os.PathLike]) -> Dict[str, Any]:
    """Return ``{path, size, sha256, mtime_iso, mtime}`` for a bitstream file.

    ``path`` is absolute; ``mtime`` is seconds since the epoch (float);
    ``mtime_iso`` is local time formatted ``%Y-%m-%dT%H:%M:%S``.  Raises
    ``OSError``/``FileNotFoundError`` if the path cannot be stat'ed/read.
    """
    abs_path = os.path.abspath(os.fspath(path))
    st = os.stat(abs_path)
    digest = hashlib.sha256()
    with open(abs_path, "rb") as handle:
        while True:
            chunk = handle.read(_CHUNK)
            if not chunk:
                break
            digest.update(chunk)
    return {
        "path": abs_path,
        "size": int(st.st_size),
        "sha256": digest.hexdigest(),
        "mtime": float(st.st_mtime),
        "mtime_iso": _iso(st.st_mtime),
    }


def compare_bitstreams(
    old_path: Union[str, os.PathLike],
    new_path: Union[str, os.PathLike],
    max_ranges: Optional[int] = None,
) -> Dict[str, Any]:
    """Compare two bitstreams, separating metadata-header changes from payload.

    Returns:
      * ``old`` / ``new``: :func:`sbit_info` dicts.
      * ``identical``, ``same_length``, ``old_size``, ``new_size``.
      * ``diff_bytes``: number of differing bytes (for different lengths, the
        differing bytes in the common prefix plus the length difference).
      * ``diff_ranges``: merged, adjacent-coalesced ``[start, length]`` ranges
        of differing bytes.  By default every range is returned; pass
        ``max_ranges`` to cap the list (``diff_range_count`` still reports the
        total and ``diff_ranges_truncated`` becomes True).
      * ``all_diffs_in_header``: True iff there are no differences outside
        ``[0, HEADER_BYTES)`` (vacuously True for identical files).
      * ``payload_equal``: True iff the files have the same length and no byte
        at offset >= ``HEADER_BYTES`` differs.  True for identical/header-only
        pairs.
      * ``header_only``: True only when ``same_length and not identical and
        all_diffs_in_header``.
      * ``classification``: ``identical`` | ``header_only`` |
        ``content_changed``.
      * ``first_diff_offset`` / ``last_diff_offset``: first/last differing
        byte offset (None if identical).
      * ``first_payload_diff_offset``: first difference at offset >=
        ``HEADER_BYTES`` (None if none).
      * ``note``: human-readable explanation.
    """
    old = sbit_info(old_path)
    new = sbit_info(new_path)
    old_size = old["size"]
    new_size = new["size"]
    same_length = old_size == new_size

    diff_bytes = 0
    diff_ranges: List[List[int]] = []
    diff_range_count = 0
    first_diff: Optional[int] = None
    last_diff: Optional[int] = None
    first_payload_diff: Optional[int] = None
    truncated = False

    # Active contiguous run of differing bytes; flushed when a gap occurs or
    # at end of scan.  Keeping this separate from ``diff_ranges`` lets
    # ``diff_range_count`` stay exact even when ``max_ranges`` truncates the
    # returned list.
    run_start: Optional[int] = None
    run_end: Optional[int] = None

    def flush_run() -> None:
        nonlocal run_start, run_end, diff_range_count, truncated
        if run_start is None or run_end is None:
            run_start = run_end = None
            return
        diff_range_count += 1
        if max_ranges is None or len(diff_ranges) < max_ranges:
            diff_ranges.append([run_start, run_end - run_start])
        else:
            truncated = True
        run_start = run_end = None

    def mark_offset(offset: int) -> None:
        nonlocal run_start, run_end
        if run_start is not None and run_end == offset:
            run_end = offset + 1
        else:
            flush_run()
            run_start = offset
            run_end = offset + 1

    def mark_block(start: int, length: int) -> None:
        nonlocal run_start, run_end
        if length <= 0:
            return
        if run_start is not None and run_end == start:
            run_end = start + length
        else:
            flush_run()
            run_start = start
            run_end = start + length

    position = 0
    with open(old["path"], "rb") as fa, open(new["path"], "rb") as fb:
        while True:
            chunk_a = fa.read(_CHUNK)
            chunk_b = fb.read(_CHUNK)
            if not chunk_a and not chunk_b:
                break
            common = min(len(chunk_a), len(chunk_b))
            if chunk_a[:common] != chunk_b[:common]:
                for index in range(common):
                    if chunk_a[index] == chunk_b[index]:
                        continue
                    offset = position + index
                    diff_bytes += 1
                    if first_diff is None:
                        first_diff = offset
                    last_diff = offset
                    if offset >= HEADER_BYTES and first_payload_diff is None:
                        first_payload_diff = offset
                    mark_offset(offset)
            if len(chunk_a) != len(chunk_b):
                tail_start = position + common
                tail_length = abs(len(chunk_a) - len(chunk_b))
                diff_bytes += tail_length
                if first_diff is None:
                    first_diff = tail_start
                last_diff = tail_start + tail_length - 1
                if tail_start >= HEADER_BYTES and first_payload_diff is None:
                    first_payload_diff = tail_start
                mark_block(tail_start, tail_length)
            position += max(len(chunk_a), len(chunk_b))
    flush_run()

    identical = diff_bytes == 0 and same_length
    all_diffs_in_header = bool(
        identical
        or (
            same_length
            and last_diff is not None
            and last_diff < HEADER_BYTES
        )
    )
    header_only = bool(same_length and not identical and all_diffs_in_header)
    payload_equal = bool(identical or (same_length and all_diffs_in_header))
    if identical:
        classification = "identical"
        note = (
            "identical: files are byte-for-byte identical "
            "(size %d, sha256 %s)" % (old_size, old["sha256"])
        )
    elif header_only:
        classification = "header_only"
        note = (
            "header_only: %d differing byte(s) in %d merged range(s), all within "
            "the first %d-byte metadata header (offsets %d..%d); payload from "
            "offset %d is identical, so this is NOT a logic change"
            % (
                diff_bytes,
                diff_range_count,
                HEADER_BYTES,
                first_diff if first_diff is not None else -1,
                last_diff if last_diff is not None else -1,
                HEADER_BYTES,
            )
        )
    elif same_length:
        classification = "content_changed"
        note = (
            "content_changed: %d differing byte(s) in %d merged range(s); first "
            "difference outside the %d-byte header at offset %s; payload differs, "
            "so the bitstreams are NOT logically equivalent"
            % (
                diff_bytes,
                diff_range_count,
                HEADER_BYTES,
                first_payload_diff,
            )
        )
    else:
        classification = "content_changed"
        note = (
            "content_changed: sizes differ (old %d bytes, new %d bytes); "
            "%d differing byte(s) counted (common-prefix differences + length "
            "difference); payload cannot be equal"
            % (old_size, new_size, diff_bytes)
        )

    return {
        "old": old,
        "new": new,
        "identical": identical,
        "same_length": same_length,
        "old_size": old_size,
        "new_size": new_size,
        "diff_bytes": diff_bytes,
        "diff_ranges": diff_ranges,
        "diff_range_count": diff_range_count,
        "diff_ranges_truncated": truncated,
        "all_diffs_in_header": all_diffs_in_header,
        "payload_equal": payload_equal,
        "payload_changed": not payload_equal,
        "header_only": header_only,
        "classification": classification,
        "header_bytes": HEADER_BYTES,
        "first_diff_offset": first_diff,
        "last_diff_offset": last_diff,
        "first_payload_diff_offset": first_payload_diff,
        "note": note,
    }


# ---------------------------------------------------------------------------
# Project audit
# ---------------------------------------------------------------------------

_FAIL_LINE_RE = re.compile(
    r"^(?:E:\s|ERROR\b|FATAL\b|Error:\s|Fatal:\s|Failed to\b)"
)
_FAIL_HINT_RE = re.compile(
    r"\b(?:run|execution|process|task|flow)\s+failed\b", re.IGNORECASE
)
# Lines beginning with these prefixes are warnings/info/critical warnings, not
# failures (PDS prints e.g. "C: Bitstream-2001: SCBV has not been set." on a
# successful generate_bitstream run).
_NONFAIL_PREFIXES = ("W:", "I:", "NOTE:", "C:")

_SUCCESS_RES = (
    re.compile(r"^Action\s+[A-Za-z][A-Za-z0-9 _-]*:\s*Export DB successfully\.\s*$", re.M),
    re.compile(r"^Report timing is finished successfully\.\s*$", re.M),
    re.compile(r"^Generating Programming File done\.\s*$", re.M),
    re.compile(r"^Generate programming file done\.\s*$", re.M),
    re.compile(r"^Device mapping done\.\s*$", re.M),
)


def _classify_run_log(path: Union[str, os.PathLike]) -> Tuple[Optional[bool], Optional[str], Optional[str]]:
    """Return ``(ok, success_marker, failure_line)`` for one stage run.log."""
    try:
        text = _read_text(path)
    except OSError:
        return None, None, None
    for lineno, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith(_NONFAIL_PREFIXES):
            continue
        if _FAIL_LINE_RE.match(stripped) or _FAIL_HINT_RE.search(stripped):
            return False, None, "line %d: %s" % (lineno, stripped[:200])
    for regex in _SUCCESS_RES:
        match = regex.search(text)
        if match:
            return True, match.group(0).strip(), None
    return None, None, None


def _collect_stage_logs(
    pdir: Path, warnings: List[str]
) -> List[Dict[str, Any]]:
    prj = pdir / "prj_tasks"
    logs: List[Dict[str, Any]] = []
    if not prj.is_dir():
        warnings.append("prj_tasks directory not found: %s" % prj)
        return logs
    for stage_root in ("syn_1", "pnr_1"):
        base = prj / stage_root
        if not base.is_dir():
            continue
        try:
            candidates = list(base.rglob("run.log"))
        except OSError:
            candidates = []
        for path in candidates:
            try:
                rel_parts = path.relative_to(prj).parts
            except ValueError:
                rel_parts = path.parts
            if any(part.startswith(".") for part in rel_parts):
                continue
            if any(part.lower() in _BACKUP_DIR_NAMES for part in rel_parts[:-1]):
                continue
            try:
                if not path.is_file():
                    continue
                st = path.stat()
            except OSError:
                continue
            ok, marker, failure = _classify_run_log(path)
            entry: Dict[str, Any] = {
                "path": str(path),
                "stage": "/".join(rel_parts[:-1]) if len(rel_parts) > 1 else stage_root,
                "mtime": float(st.st_mtime),
                "mtime_iso": _iso(st.st_mtime),
                "ok": ok,
            }
            if ok is True and marker:
                entry["ok_evidence"] = marker
            elif ok is False and failure:
                entry["ok_evidence"] = failure
            logs.append(entry)
    logs.sort(key=lambda item: (item["mtime"], item["stage"]))
    return logs


def _find_sgm_root(pdir: Path) -> Optional[Path]:
    candidates: List[Path] = [pdir] + list(pdir.parents)
    env = os.environ.get("PDSFLOW_SGM_ROOT")
    if env:
        candidates.append(Path(env))
    cwd = Path.cwd()
    candidates.extend([cwd] + list(cwd.parents))
    for base in candidates:
        try:
            if (base / "hw" / "soc" / "rtl").is_dir():
                return base
        except OSError:
            continue
    return None


def _resolve_user_path(
    value: Union[str, os.PathLike], pdir: Path, extra_bases: Sequence[Path] = ()
) -> Tuple[Path, bool]:
    q = Path(os.fspath(value))
    if q.is_absolute():
        abs_q = Path(os.path.abspath(os.fspath(q)))
        return abs_q, abs_q.exists()
    bases: List[Path] = [pdir, Path.cwd()] + list(extra_bases)
    for base in bases:
        candidate = base / q
        if candidate.exists():
            return Path(os.path.abspath(os.fspath(candidate))), True
    return Path(os.path.abspath(os.fspath(pdir / q))), False


def _collect_rtl_dirs(
    pdir: Path,
    rtl_dirs: Optional[Iterable[Union[str, os.PathLike]]],
    warnings: List[str],
) -> Tuple[List[Path], Optional[Path]]:
    root = _find_sgm_root(pdir)
    chosen: List[Path] = []
    seen = set()

    def add(path: Path) -> None:
        try:
            key = str(path.resolve()).lower()
        except OSError:
            key = str(path).lower()
        if key in seen:
            return
        seen.add(key)
        chosen.append(path)

    if rtl_dirs is None:
        if root is None:
            warnings.append(
                "RTL root not found (looked for hw/soc/rtl above project_dir, "
                "PDSFLOW_SGM_ROOT and cwd); pass rtl_dirs to enable source "
                "freshness checking"
            )
            return chosen, root
        for rel in _DEFAULT_RTL_RELS:
            candidate = root / rel
            if candidate.is_dir():
                add(candidate)
            else:
                warnings.append("default rtl dir not found: %s" % candidate)
        return chosen, root

    if isinstance(rtl_dirs, (str, bytes, os.PathLike)):
        entries: Iterable[Union[str, os.PathLike]] = [rtl_dirs]
    else:
        entries = list(rtl_dirs)
    for entry in entries:
        path, exists = _resolve_user_path(entry, pdir, extra_bases=[root] if root else [])
        if not exists:
            warnings.append("rtl dir/file not found: %s" % entry)
            continue
        add(path)
    return chosen, root


def _scan_newest_rtl(
    rtl_dir_paths: List[Path], warnings: List[str]
) -> Optional[Dict[str, Any]]:
    newest_mtime: Optional[float] = None
    newest_path: Optional[str] = None

    def consider(filepath: str) -> None:
        nonlocal newest_mtime, newest_path
        try:
            st = os.stat(filepath)
        except OSError:
            return
        if not stat_module.S_ISREG(st.st_mode):
            return
        mtime = float(st.st_mtime)
        if (
            newest_mtime is None
            or mtime > newest_mtime
            or (mtime == newest_mtime and (newest_path is None or filepath < newest_path))
        ):
            newest_mtime = mtime
            newest_path = filepath

    for base in rtl_dir_paths:
        try:
            if base.is_file():
                if base.suffix.lower() in RTL_EXTS and not base.name.startswith("."):
                    consider(str(base))
                continue
            for current_dir, dirnames, filenames in os.walk(str(base)):
                dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
                for filename in sorted(filenames):
                    if filename.startswith("."):
                        continue
                    if os.path.splitext(filename)[1].lower() not in RTL_EXTS:
                        continue
                    consider(os.path.join(current_dir, filename))
        except OSError as exc:
            warnings.append("rtl scan failed for %s: %s" % (base, exc))

    if newest_mtime is None or newest_path is None:
        warnings.append("no RTL source files (HDL extensions) found under rtl dirs")
        return None
    return {
        "path": os.path.abspath(newest_path),
        "mtime": newest_mtime,
        "mtime_iso": _iso(newest_mtime),
    }


def _inspect_sbit_validity(path: str) -> Tuple[bool, str]:
    try:
        st = os.stat(path)
    except OSError as exc:
        return False, "cannot stat sbit: %s" % exc
    if st.st_size <= 0:
        return False, "sbit is empty (0 bytes)"
    if st.st_size <= HEADER_BYTES:
        return False, "sbit too small (%d bytes <= HEADER_BYTES=%d)" % (
            st.st_size,
            HEADER_BYTES,
        )
    try:
        with open(path, "rb") as handle:
            head = handle.read(64)
    except OSError as exc:
        return False, "cannot read sbit header: %s" % exc
    if _SBIT_MAGIC not in head:
        return False, "Pango magic string not found in first 64 bytes (not a valid .sbit?)"
    return True, ""


def audit_project(
    project_dir: Union[str, os.PathLike],
    sbit_path: Optional[Union[str, os.PathLike]] = None,
    reference_sbit: Optional[Union[str, os.PathLike]] = None,
    rtl_dirs: Optional[Iterable[Union[str, os.PathLike]]] = None,
) -> Dict[str, Any]:
    """Audit bitstream freshness/identity for a PDS project directory.

    ``project_dir`` is e.g. ``hw/soc/build/soc_top``.  If ``sbit_path`` is
    omitted, the newest ``*.sbit`` under ``prj_tasks/pnr_1/generate_bitstream``
    or top-level ``soc_top*.sbit`` (by mtime) is selected.  If ``rtl_dirs`` is
    omitted, ``hw/soc/rtl``, ``hw/sgm_d64/rtl`` and ``third_party/verilog-axi/rtl``
    are resolved under the discovered SoC-project root (vendor
    ``ipcore/ddr3_std/rtl`` is deliberately not included; pass ``rtl_dirs`` to
    include it or any other tree).

    ``reference_sbit`` is the optional baseline; ``comparison`` is
    ``compare_bitstreams(reference, selected_sbit)`` (old=reference, new=sbit).

    Returns a JSON-serializable dict; see the module docstring for the status
    precedence (``failed`` > ``stale_source`` > ``header_only`` >
    ``content_changed`` > ``fresh``).  All human-readable reasons are in
    ``evidence``; heuristic limitations are in ``notes`` and anything not
    confidently determined is in ``parse_warnings``.

    Key fields: ``status, project_dir, sbit, reference_sbit, comparison,
    newest_source, source_newer_than_sbit, source_newer_by_s,
    source_freshness_known, rtl_dirs, stage_logs, latest_stage_mtime,
    latest_stage_mtime_iso, latest_stage, run_ok, run_ok_detail, payload_changed,
    header_only, evidence, notes, parse_warnings``.
    """
    pdir = Path(os.path.abspath(os.fspath(project_dir)))
    warnings: List[str] = []
    evidence: List[str] = []
    notes: List[str] = [
        "status precedence: failed > stale_source > header_only > content_changed > fresh.",
        "header_only requires same file length, non-identical bytes, and every differing "
        "byte at offset < HEADER_BYTES (%d); payload is compared from offset %d onward."
        % (HEADER_BYTES, HEADER_BYTES),
        "stale_source uses mtime only: newest non-hidden HDL source under rtl dirs > "
        "sbit mtime + 1.0 s tolerance. mtime is not content evidence.",
        "comparison is computed as compare_bitstreams(reference_sbit, selected_sbit): "
        "old=reference, new=sbit. Its diff_ranges list is capped at %d entries for a "
        "compact MCP response (diff_ranges_truncated=True); diff_bytes and "
        "diff_range_count are always exact. Call compare_bitstreams() directly for the "
        "full list." % AUDIT_MAX_DIFF_RANGES,
        "fresh without reference_sbit only means: valid sbit, no newer RTL mtime, no "
        "explicit stage failure marker. It does not prove the bitstream matches current RTL.",
        "run_ok is a crude marker scan of stage run.log files; no PDS exit code is "
        "recorded there (only the old pds2025_pnr_v0p13.log had 'pds_exit=0'). "
        "run_ok=None means indeterminate; explicit failure markers force failed.",
        "default sbit = newest (mtime) of prj_tasks/pnr_1/generate_bitstream/*.sbit and "
        "top-level soc_top*.sbit.",
        "default rtl dirs: hw/soc/rtl, hw/sgm_d64/rtl, third_party/verilog-axi/rtl under "
        "the discovered SoC root; vendor ipcore/ddr3_std/rtl is not scanned unless passed.",
        "sbit validity heuristic: non-empty, size > HEADER_BYTES, and the ASCII magic "
        "'PANGO MICROSYSTEMS, INC.' within the first 64 bytes.",
        "relative sbit/reference paths are tried against project_dir then cwd; relative "
        "rtl_dirs against project_dir, cwd, then the SoC root.",
    ]

    result: Dict[str, Any] = {
        "status": "failed",
        "status_reason": "",
        "project_dir": str(pdir),
        "sbit": None,
        "sbit_path": None,
        "reference_sbit": None,
        "comparison": None,
        "payload_changed": None,
        "header_only": None,
        "newest_source": None,
        "rtl_dirs": [],
        "source_newer_than_sbit": False,
        "source_newer_by_s": None,
        "source_freshness_known": False,
        "stage_logs": [],
        "latest_stage_mtime": None,
        "latest_stage_mtime_iso": None,
        "latest_stage": None,
        "run_ok": None,
        "run_ok_detail": "",
        "evidence": evidence,
        "notes": notes,
        "parse_warnings": warnings,
    }

    if not pdir.is_dir():
        warnings.append("project_dir not found or not a directory: %s" % pdir)
        result["status"] = "failed"
        result["status_reason"] = "project_dir not found or not a directory: %s" % pdir
        evidence.append("status=failed: %s" % result["status_reason"])
        return result

    # --- selected bitstream ------------------------------------------------
    chosen_path: Optional[Path] = None
    if sbit_path is not None:
        resolved, exists = _resolve_user_path(sbit_path, pdir)
        if exists and resolved.is_file():
            chosen_path = resolved
        else:
            warnings.append("sbit_path not found or not a file: %s" % sbit_path)
            evidence.append("sbit_path not found: %s (resolved %s)" % (sbit_path, resolved))
    else:
        candidates: List[Path] = []
        gb_dir = pdir / "prj_tasks" / "pnr_1" / "generate_bitstream"
        if gb_dir.is_dir():
            candidates.extend(p for p in gb_dir.glob("*.sbit") if p.is_file())
        candidates.extend(p for p in pdir.glob("soc_top*.sbit") if p.is_file())
        if candidates:
            chosen_path = max(
                candidates, key=lambda p: (p.stat().st_mtime, str(p).lower())
            )

    sbit_info_dict: Optional[Dict[str, Any]] = None
    sbit_valid = False
    sbit_invalid_reason = ""
    if chosen_path is None:
        if sbit_path is None:
            warnings.append(
                "no .sbit found (looked in prj_tasks/pnr_1/generate_bitstream/*.sbit "
                "and top-level soc_top*.sbit)"
            )
            evidence.append("sbit: none found under %s" % pdir)
    else:
        result["sbit_path"] = str(chosen_path)
        try:
            sbit_info_dict = sbit_info(chosen_path)
            result["sbit"] = sbit_info_dict
            evidence.append(
                "sbit: %s | size=%d | sha256=%s | mtime=%s"
                % (
                    sbit_info_dict["path"],
                    sbit_info_dict["size"],
                    sbit_info_dict["sha256"],
                    sbit_info_dict["mtime_iso"],
                )
            )
            sbit_valid, sbit_invalid_reason = _inspect_sbit_validity(
                sbit_info_dict["path"]
            )
            if not sbit_valid:
                evidence.append("sbit invalid: %s" % sbit_invalid_reason)
        except OSError as exc:
            warnings.append("cannot read sbit info for %s: %s" % (chosen_path, exc))
            evidence.append("sbit unreadable: %s (%s)" % (chosen_path, exc))
            sbit_invalid_reason = "cannot read sbit: %s" % exc

    # --- RTL source freshness ---------------------------------------------
    rtl_paths, sgm_root = _collect_rtl_dirs(pdir, rtl_dirs, warnings)
    result["rtl_dirs"] = [str(p) for p in rtl_paths]
    newest_source = _scan_newest_rtl(rtl_paths, warnings)
    result["newest_source"] = newest_source
    result["source_freshness_known"] = newest_source is not None
    if newest_source is not None:
        evidence.append(
            "newest_source: %s | mtime=%s"
            % (newest_source["path"], newest_source["mtime_iso"])
        )
    else:
        evidence.append(
            "newest_source: none (rtl dirs scanned: %d; freshness unknown)"
            % len(rtl_paths)
        )

    if newest_source is not None and sbit_info_dict is not None:
        delta = float(newest_source["mtime"]) - float(sbit_info_dict["mtime"])
        result["source_newer_by_s"] = delta
        result["source_newer_than_sbit"] = bool(delta > 1.0)
        evidence.append(
            "source_newer_than_sbit: %s (newest_source - sbit = %.3fs; tolerance 1.0s)"
            % (result["source_newer_than_sbit"], delta)
        )
    elif sbit_info_dict is not None:
        evidence.append(
            "source_newer_than_sbit: False (freshness unknown: no RTL source found)"
        )

    # --- stage run.log files ----------------------------------------------
    stage_logs = _collect_stage_logs(pdir, warnings)
    result["stage_logs"] = stage_logs
    run_ok: Optional[bool]
    if stage_logs:
        failed_logs = [entry for entry in stage_logs if entry["ok"] is False]
        latest = max(stage_logs, key=lambda e: (e["mtime"], e["stage"]))
        result["latest_stage_mtime"] = latest["mtime"]
        result["latest_stage_mtime_iso"] = latest["mtime_iso"]
        result["latest_stage"] = latest["stage"]
        if failed_logs:
            run_ok = False
            detail = "explicit failure marker in %s: %s" % (
                failed_logs[0]["stage"],
                failed_logs[0].get("ok_evidence"),
            )
        elif latest["ok"] is True:
            run_ok = True
            detail = "latest stage %s run.log contains completion marker %r; no failure markers in any stage log" % (
                latest["stage"],
                latest.get("ok_evidence"),
            )
        else:
            run_ok = None
            detail = "latest stage %s run.log has no recognized completion marker and no failure marker" % latest["stage"]
        evidence.append(
            "stage_logs: %d run.log(s) under prj_tasks/syn_1 and prj_tasks/pnr_1; "
            "latest=%s @ %s; run_ok=%s (%s)"
            % (len(stage_logs), latest["stage"], latest["mtime_iso"], run_ok, detail)
        )
    else:
        run_ok = None
        detail = "no stage run.log files found"
        evidence.append("stage_logs: none found under prj_tasks/syn_1 and prj_tasks/pnr_1")
    result["run_ok"] = run_ok
    result["run_ok_detail"] = detail

    # --- optional reference comparison ------------------------------------
    if reference_sbit is not None:
        ref_path, ref_exists = _resolve_user_path(reference_sbit, pdir)
        result["reference_sbit"] = str(ref_path)
        if not ref_exists:
            warnings.append("reference_sbit not found: %s" % reference_sbit)
            evidence.append("reference_sbit not found: %s" % reference_sbit)
        elif chosen_path is None:
            evidence.append(
                "comparison skipped: no selected sbit (reference exists: %s)" % ref_path
            )
        else:
            try:
                comparison = compare_bitstreams(
                    ref_path, chosen_path, max_ranges=AUDIT_MAX_DIFF_RANGES
                )
                result["comparison"] = comparison
                result["payload_changed"] = bool(comparison["payload_changed"])
                result["header_only"] = bool(comparison["header_only"])
                evidence.append(
                    "comparison: classification=%s identical=%s same_length=%s "
                    "payload_equal=%s payload_changed=%s header_only=%s "
                    "diff_bytes=%d diff_range_count=%d"
                    % (
                        comparison["classification"],
                        comparison["identical"],
                        comparison["same_length"],
                        comparison["payload_equal"],
                        comparison["payload_changed"],
                        comparison["header_only"],
                        comparison["diff_bytes"],
                        comparison["diff_range_count"],
                    )
                )
                evidence.append("comparison.note: %s" % comparison["note"])
            except OSError as exc:
                warnings.append(
                    "bitstream comparison failed (%s vs %s): %s"
                    % (ref_path, chosen_path, exc)
                )

    # --- status -----------------------------------------------------------
    failed_reasons: List[str] = []
    if chosen_path is None:
        if sbit_path is not None:
            failed_reasons.append("selected sbit not found: %s" % sbit_path)
        else:
            failed_reasons.append("no .sbit found in project")
    elif sbit_info_dict is None:
        failed_reasons.append("selected sbit unreadable: %s" % sbit_invalid_reason)
    elif not sbit_valid:
        failed_reasons.append("sbit invalid: %s" % sbit_invalid_reason)
    if run_ok is False:
        failed_reasons.append("explicit failure evidence in stage run.log: %s" % detail)

    comparison = result["comparison"]
    if failed_reasons:
        status = "failed"
        reason = "; ".join(failed_reasons)
    elif result["source_newer_than_sbit"]:
        status = "stale_source"
        reason = (
            "newest RTL source %s (%s) is newer than sbit (%s) by %.3fs (> 1.0s tolerance)"
            % (
                result["newest_source"]["path"],
                result["newest_source"]["mtime_iso"],
                result["sbit"]["mtime_iso"],
                result["source_newer_by_s"],
            )
        )
    elif comparison is not None and comparison["header_only"]:
        status = "header_only"
        reason = (
            "selected sbit differs from reference_sbit only within the first %d-byte "
            "header (%d differing bytes in %d range(s)); payload is equal"
            % (
                HEADER_BYTES,
                comparison["diff_bytes"],
                comparison["diff_range_count"],
            )
        )
    elif comparison is not None and not comparison["identical"]:
        status = "content_changed"
        reason = (
            "selected sbit differs from reference_sbit in payload (diff_bytes=%d, "
            "first_payload_diff_offset=%s, same_length=%s)"
            % (
                comparison["diff_bytes"],
                comparison["first_payload_diff_offset"],
                comparison["same_length"],
            )
        )
    else:
        status = "fresh"
        if comparison is not None:
            reason = (
                "sbit is byte-identical to reference_sbit and no newer RTL source "
                "was detected"
            )
        elif reference_sbit is not None and result["reference_sbit"] is not None:
            reason = (
                "valid sbit, no newer RTL source, no explicit failure evidence; "
                "reference_sbit comparison unavailable (reference missing or unreadable)"
            )
        elif newest_source is None:
            reason = (
                "valid sbit, no explicit failure evidence; source freshness could "
                "not be checked (no RTL source found) and no reference_sbit was given"
            )
        elif run_ok is not True:
            reason = (
                "valid sbit, no newer RTL source detected, no explicit failure evidence; "
                "run_ok is %s and no reference_sbit was given" % run_ok
            )
        else:
            reason = (
                "valid sbit, no newer RTL source detected, latest stage run.log shows "
                "completion, no explicit failure evidence, no reference_sbit given "
                "(payload not compared)"
            )

    result["status"] = status
    result["status_reason"] = reason
    evidence.append("status=%s: %s" % (status, reason))
    return result
