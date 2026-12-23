"""Verilator build manager for SoC Link Bench (M0a: raw_axiram boot_check)."""
from __future__ import annotations

import hashlib
import time
from pathlib import Path

from . import paths, wsl

BUILD_ROOT = "/root/sgm_sim/link/build"

# Files that define the build; relative to <link>/bench for hwsim/tb, and relative to project for others.
BENCH_FILES = [
    "tb_soc_link.sv",
    "build_verilator.sh",
    "hwsim/gtp_prims_sim.sv",
    "hwsim/soc_pll_sim.sv",
    "hwsim/outputserdes_sim.sv",
    "hwsim/sgm_axil_top_stub.sv",
    "hwsim/ddr3_std_sim.sv",
    "hwsim/soc_ov5640_init_sim.sv",
]

# Relative to project root (link/bench/../../../../..)
PROJECT = paths.bench_dir().parents[4] if len(paths.bench_dir().parents) > 4 else paths.bench_dir().parents[-1]


def _project_root() -> Path:
    # bench = <root>/hw/soc/sim/link/bench -> project = <root>/hw/soc/sim/link/bench/../../../../..
    return paths.bench_dir().resolve().parents[4]


def _source_paths():
    proj = _project_root()
    bench = paths.bench_dir()
    out = []
    for f in BENCH_FILES:
        out.append(bench / f)
    rtl = proj / "hw" / "soc" / "rtl"
    out += sorted(rtl.glob("*.sv"))
    out += [rtl / "rgb2tmds.v", rtl / "tmds_encoder.v"]
    vaxi = proj / "third_party" / "verilog-axi" / "rtl"
    for f in ["axi_interconnect.v", "axi_crossbar.v", "axi_crossbar_addr.v", "axi_crossbar_rd.v",
              "axi_crossbar_wr.v", "axi_register.v", "arbiter.v", "priority_encoder.v", "axi_ram.v"]:
        out.append(vaxi / f)
    return out


def source_hash() -> str:
    h = hashlib.sha256()
    for p in _source_paths():
        if not p.is_file():
            raise FileNotFoundError(str(p))
        h.update(str(p.name).encode())
        h.update(p.read_bytes())
    return h.hexdigest()


def ensure_built(job_dir: Path | None = None) -> dict:
    """Build (or reuse) the Verilator binary. Returns dict with objdir/binary/hash/cache_hit/wall_s."""
    bench = paths.bench_dir()
    h = source_hash()
    outdir = f"{BUILD_ROOT}/{h[:12]}"
    binary = f"{outdir}/obj/Vtb_soc_link"

    t0 = time.time()
    chk = wsl.run_wsl(["bash", "-c", f"test -x '{binary}' && echo OK"], timeout=60)
    cache_hit = chk.returncode == 0 and "OK" in (chk.stdout or "")
    if cache_hit:
        return {"profile": "raw_axiram", "hash": h, "outdir": outdir, "binary": binary,
                "cache_hit": True, "wall_s": round(time.time() - t0, 2)}
    # Build in WSL. The script cds to its own directory (the workspace bench dir).
    script = wsl.win_to_wsl(bench / "build_verilator.sh")
    logpath = (job_dir / "build.log") if job_dir is not None else None
    cp = wsl.run_wsl(["bash", script, outdir], timeout=1800)
    if logpath is not None:
        logpath.write_text((cp.stdout or ""), encoding="utf-8", errors="replace")
    if cp.returncode != 0:
        tail = "\n".join((cp.stdout or "").splitlines()[-40:])
        raise RuntimeError(f"verilator build failed (rc={cp.returncode}):\n{tail}")
    return {"profile": "raw_axiram", "hash": h, "outdir": outdir, "binary": binary,
            "cache_hit": False, "wall_s": round(time.time() - t0, 2)}
