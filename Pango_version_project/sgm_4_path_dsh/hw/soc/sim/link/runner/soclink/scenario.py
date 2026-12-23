"""Scenario loading for soclink (M0a supports kind: boot_check; files under <link>/scenarios)."""
from __future__ import annotations

import yaml

from . import paths


class ScenarioError(ValueError):
    pass


def load_all():
    out = []
    for p in sorted(paths.scenarios_dir().glob("*.y*ml")):
        try:
            d = yaml.safe_load(p.read_text(encoding="utf-8"))
        except Exception as e:  # pragma: no cover
            d = {"name": p.stem, "description": f"INVALID YAML: {e}", "_error": str(e)}
        if isinstance(d, dict):
            d.setdefault("name", p.stem)
            d["_file"] = str(p)
            out.append(d)
    return out


def load(name: str) -> dict:
    for d in load_all():
        if d.get("name") == name:
            if d.get("_error"):
                raise ScenarioError(d["_error"])
            return d
    raise ScenarioError(f"unknown scenario '{name}' (available: {', '.join(d.get('name','?') for d in load_all())})")


def summary(d: dict) -> dict:
    return {
        "name": d.get("name"),
        "description": d.get("description", ""),
        "profile": d.get("profile", "raw_axiram"),
        "kind": d.get("kind", "boot_check"),
        "pairs": len(d.get("inputs", {}).get("left", [])) if isinstance(d.get("inputs"), dict) else 0,
    }
