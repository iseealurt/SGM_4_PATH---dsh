"""Path helpers for the SoC Link Bench runner."""
from __future__ import annotations

import os
from pathlib import Path


def link_root() -> Path:
    """Root of the link bench (hw/soc/sim/link)."""
    env = os.environ.get("SOCLINK_ROOT")
    if env:
        return Path(env).resolve()
    # .../link/runner/soclink/paths.py -> .../link
    return Path(__file__).resolve().parents[2]


def bench_dir() -> Path:
    return link_root() / "bench"


def artifacts_dir() -> Path:
    p = link_root() / "artifacts"
    p.mkdir(parents=True, exist_ok=True)
    return p


def jobs_dir() -> Path:
    p = artifacts_dir() / "jobs"
    p.mkdir(parents=True, exist_ok=True)
    return p


def scenarios_dir() -> Path:
    return link_root() / "scenarios"
