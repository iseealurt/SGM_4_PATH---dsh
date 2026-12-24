"""Path / project discovery helpers for pdsflow (pure stdlib)."""
from __future__ import annotations

import os
from pathlib import Path
from typing import Dict, List, Optional

PACKAGE_DIR = Path(__file__).resolve().parent


def sgm_root() -> Path:
    """Root of the SoC project (directory containing hw/soc)."""
    env = os.environ.get("PDSFLOW_SGM_ROOT")
    if env:
        return Path(env).resolve()
    # .../hw/soc/tools/pdsflow/paths.py -> parents[4] = sgm_4_path_dsh
    return PACKAGE_DIR.parents[4]


def tools_root() -> Path:
    return PACKAGE_DIR.parent


def jobs_root() -> Path:
    env = os.environ.get("PDSFLOW_JOBS_DIR")
    if env:
        return Path(env).resolve()
    return sgm_root() / "hw" / "soc" / "build" / "pdsflow_jobs"


def pds_shell_path() -> Path:
    env = os.environ.get("PDSFLOW_PDS_SHELL")
    if env:
        return Path(env)
    return Path(r"D:\pango\PDS_2025.2-ads\bin\pds_shell.exe")


def default_project_dir() -> Path:
    env = os.environ.get("PDSFLOW_PROJECT_DIR")
    if env:
        return Path(env).resolve()
    return sgm_root() / "hw" / "soc" / "build" / "soc_top"


def _project_dirs_from_pattern(pattern: str) -> List[Path]:
    out: List[Path] = []
    try:
        for p in sgm_root().glob(pattern):
            if p.is_file() and p.suffix.lower() == ".pds":
                parent = p.parent
                if "prj_tasks" in [x.lower() for x in parent.parts]:
                    continue
                if parent not in out:
                    out.append(parent)
    except Exception:
        pass
    return out


def discover_projects() -> List[Path]:
    """Known PDS project directories under this SoC project (small, fast patterns)."""
    pats = [
        "hw/soc/build/*/*.pds",
        "hw/soc/build/*/*/*.pds",
        "hw/sgm_d64/build/*.pds",
        "hw/sgm_d64/build/*/*.pds",
        "hw/axi_lib_probe/build/*.pds",
        "hw/soc/ip_try/*/rev_*/ipc_ads.pds",
        "hw/soc/ip_try/*/*.pds",
    ]
    out: List[Path] = []
    for pat in pats:
        for d in _project_dirs_from_pattern(pat):
            if d not in out:
                out.append(d)
    return sorted(out, key=lambda p: str(p).lower())


def project_pds(project_dir: Path) -> Optional[Path]:
    """Pick the .pds belonging to a project directory."""
    d = Path(project_dir)
    if not d.is_dir():
        return None
    preferred = d / (d.name + ".pds")
    if preferred.is_file():
        return preferred
    cands = sorted([p for p in d.glob("*.pds") if p.is_file()], key=lambda p: p.name.lower())
    return cands[0] if cands else None


def resolve_project(ref: Optional[str] = None) -> Path:
    """Resolve a project reference: directory, .pds path, or short name (soc_top)."""
    if ref is None or str(ref).strip() == "":
        d = default_project_dir()
        if not d.is_dir():
            raise FileNotFoundError(f"default project dir not found: {d}")
        return d
    s = str(ref).strip()
    p = Path(s)
    if p.exists():
        p = p.resolve()
        return p.parent if p.is_file() else p
    # relative to sgm root / workspace cwd
    for base in (sgm_root(), Path.cwd(), sgm_root().parent.parent):
        q = (base / s).resolve() if not Path(s).is_absolute() else None
        if q is not None and q.exists():
            return q.parent if q.is_file() else q
    # short name match against known projects
    matches = []
    for d in discover_projects():
        pds = project_pds(d)
        if d.name.lower() == s.lower() or (pds is not None and pds.stem.lower() == s.lower()):
            matches.append(d)
    if len(matches) == 1:
        return matches[0]
    if len(matches) > 1:
        raise ValueError(f"ambiguous project '{s}': " + ", ".join(str(x) for x in matches))
    raise FileNotFoundError(f"unknown PDS project reference: {ref}")


def latest_file(paths: List[Path], name_pattern: str = "*") -> Optional[Path]:
    cands = [p for p in paths if p.is_file()]
    if not cands:
        return None
    return max(cands, key=lambda p: p.stat().st_mtime)


def project_artifacts(project_dir: Path) -> Dict[str, Optional[Path]]:
    """Return latest report / sbit / pnr log candidates for a project."""
    d = Path(project_dir)
    prj = d / "prj_tasks"
    rpt_cands: List[Path] = []
    sbit_cands: List[Path] = []
    log_cands: List[Path] = []
    try:
        rpt_cands += list((prj / "pnr_1" / "report_timing").glob("*.rtr"))
        rpt_cands += list(d.glob("report_timing*.rtr"))
    except Exception:
        pass
    try:
        sbit_cands += list((prj / "pnr_1" / "generate_bitstream").glob("*.sbit"))
        sbit_cands += list(d.glob("*.sbit"))
    except Exception:
        pass
    try:
        pnr_logs = list(d.glob("pds2025_pnr*.log"))
        if pnr_logs:
            log_cands = pnr_logs
        else:
            log_cands = list(d.glob("pds*.log")) + list(d.glob("flow.log"))
    except Exception:
        pass
    return {
        "report": latest_file(rpt_cands),
        "sbit": latest_file(sbit_cands),
        "pnr_log": latest_file(log_cands),
    }


def file_info(p: Optional[Path]) -> Optional[Dict[str, object]]:
    if p is None:
        return None
    try:
        st = p.stat()
        import datetime
        return {
            "path": str(p),
            "name": p.name,
            "size": st.st_size,
            "mtime": st.st_mtime,
            "mtime_iso": datetime.datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%dT%H:%M:%S"),
        }
    except Exception:
        return None
