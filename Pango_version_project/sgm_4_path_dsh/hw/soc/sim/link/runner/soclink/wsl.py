"""Small WSL bridge: the MCP server runs on Windows; Verilator builds/runs in WSL Ubuntu."""
from __future__ import annotations

import subprocess
from pathlib import Path

WSL_DISTRO = "Ubuntu"


def win_to_wsl(p: Path) -> str:
    s = str(p.resolve()).replace("\\", "/")
    if len(s) >= 2 and s[1] == ":":
        s = "/mnt/" + s[0].lower() + s[2:]
    return s


def run_wsl(args, timeout=None, cwd=None):
    """Run a Linux command through wsl.exe and return CompletedProcess (text, utf-8)."""
    cmd = ["wsl.exe", "-d", WSL_DISTRO]
    if cwd is not None:
        cmd += ["--cd", str(cwd)]
    cmd += ["--"] + list(args)
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          timeout=timeout, text=True, encoding="utf-8", errors="replace")


def wsl_popen(args, stdout, cwd=None):
    cmd = ["wsl.exe", "-d", WSL_DISTRO]
    if cwd is not None:
        cmd += ["--cd", str(cwd)]
    cmd += ["--"] + list(args)
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    return subprocess.Popen(cmd, stdout=stdout, stderr=subprocess.STDOUT, creationflags=flags)
