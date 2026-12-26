"""Verilator build manager for SoC Link Bench.

Profiles (selected by scenario `profile:`):
  raw_axiram : M0a/M1 basic data link, real soc_top + hwsim idle SGM stub.
  full_stub  : M2 full chain (rect / SGM input DMA / bridge / pseudo writer /
               frame manager / display / LUT loader are the real RTL) with the
               compliant deterministic SGM stub hwsim/sgm_axil_top_full_stub.sv.

The build cache key is a SHA-256 over the profile name, the bench/build inputs,
the SoC RTL and the verilog-axi sources, so a profile or any source change
produces a new binary directory.
"""
from __future__ import annotations

import hashlib
import time
from pathlib import Path

from . import paths, wsl

BUILD_ROOT = "/root/sgm_sim/link/build"

# Files that define the build; relative to <link>/bench for hwsim/tb, and relative to project for others.
COMMON_BENCH_FILES = [
    "tb_soc_link.sv",
    "build_verilator.sh",
    "hwsim/gtp_prims_sim.sv",
    "hwsim/soc_pll_sim.sv",
    "hwsim/outputserdes_sim.sv",
    "hwsim/ddr3_std_sim.sv",
    "hwsim/soc_ov5640_init_sim.sv",
]
# Profile-specific SGM core replacement (same module name sgm_axil_top); None = real SGM RTL.
PROFILE_STUB = {
    "raw_axiram": "hwsim/sgm_axil_top_stub.sv",
    "full_stub": "hwsim/sgm_axil_top_full_stub.sv",
    "full_rtl": None,
    "full_rtl_calib": None,
}
# Real frozen D64 SGM RTL (M3 full_rtl): 11 files from hw/sgm_d64/rtl.
SGM_D64_FILES = [
    "sgm_pkg.sv", "sdp_ram.sv", "census_5x5_stream.sv", "census_5x5_stream_fpga.sv",
    "sgm_async_fifo.sv", "sgm_backend.sv", "sgm_backend_fpga.sv", "sgm_core.sv",
    "sgm_datapath.sv", "sgm_axil_ctrl.sv", "sgm_axil_top.sv",
]
# Workspace-root behavioural Pango RAM wrappers (module sgm_pango_ram / sgm_pango_ram_2clk).
SGM_RAM_WRAPPERS = ["sgm_pango_ram_sim.sv", "sgm_pango_ram_2clk_sim.sv"]
PROFILES = tuple(PROFILE_STUB)
DEFAULT_PROFILE = "raw_axiram"


def _project_root() -> Path:
    # bench = <root>/hw/soc/sim/link/bench -> project = <root>/hw/soc/sim/link/bench/../../../../..
    return paths.bench_dir().resolve().parents[4]


def _source_paths(profile: str = DEFAULT_PROFILE):
    if profile not in PROFILE_STUB:
        raise ValueError(f"unknown profile '{profile}' (available: {', '.join(PROFILES)})")
    proj = _project_root()
    bench = paths.bench_dir()
    out = []
    for f in COMMON_BENCH_FILES:
        out.append(bench / f)
    stub = PROFILE_STUB[profile]
    if stub:
        out.append(bench / stub)
    if profile in ("full_rtl", "full_rtl_calib"):
        sgm = proj / "hw" / "sgm_d64" / "rtl"
        out += [sgm / f for f in SGM_D64_FILES]
        ws = proj.parents[1]
        out += [ws / "RTL" / f for f in SGM_RAM_WRAPPERS]
    rtl = proj / "hw" / "soc" / "rtl"
    for f in sorted(rtl.glob("*.sv")):
        if profile == "full_rtl_calib" and f.name == "soc_lut_preload_src.sv":
            continue
        out.append(f)
    if profile == "full_rtl_calib":
        out.append(bench / "hwsim" / "soc_lut_preload_calib.sv")
        out.append(bench / "hwsim" / "lut_calib" / "lut_left.hex")
        out.append(bench / "hwsim" / "lut_calib" / "lut_right.hex")
    out += [rtl / "rgb2tmds.v", rtl / "tmds_encoder.v"]
    vaxi = proj / "third_party" / "verilog-axi" / "rtl"
    for f in ["axi_interconnect.v", "axi_crossbar.v", "axi_crossbar_addr.v", "axi_crossbar_rd.v",
              "axi_crossbar_wr.v", "axi_register.v", "arbiter.v", "priority_encoder.v", "axi_ram.v"]:
        out.append(vaxi / f)
    return out


def source_hash(profile: str = DEFAULT_PROFILE) -> str:
    h = hashlib.sha256()
    h.update(b"soclink-build/" + profile.encode() + b"\n")
    for p in _source_paths(profile):
        if not p.is_file():
            raise FileNotFoundError(str(p))
        h.update(str(p.name).encode())
        h.update(p.read_bytes())
    return h.hexdigest()


def outdir_for(profile: str, h: str | None = None) -> str:
    h = h or source_hash(profile)
    return f"{BUILD_ROOT}/{h[:12]}"


def binary_for(profile: str, h: str | None = None) -> str:
    return f"{outdir_for(profile, h)}/obj/Vtb_soc_link"


def ensure_built(profile: str = DEFAULT_PROFILE, job_dir: Path | None = None) -> dict:
    """Build (or reuse) the Verilator binary for a profile.

    Returns dict with profile/outdir/binary/hash/cache_hit/wall_s/sgm_stub.
    """
    if profile not in PROFILE_STUB:
        raise ValueError(f"unknown profile '{profile}' (available: {', '.join(PROFILES)})")
    bench = paths.bench_dir()
    h = source_hash(profile)
    outdir = outdir_for(profile, h)
    binary = f"{outdir}/obj/Vtb_soc_link"
    stub = PROFILE_STUB[profile]

    t0 = time.time()
    chk = wsl.run_wsl(["bash", "-c", f"test -x '{binary}' && echo OK"], timeout=60)
    cache_hit = chk.returncode == 0 and "OK" in (chk.stdout or "")
    if cache_hit:
        return {"profile": profile, "hash": h, "outdir": outdir, "binary": binary,
                "cache_hit": True, "wall_s": round(time.time() - t0, 2), "sgm_stub": stub}
    # Build in WSL. The script cds to its own directory (the workspace bench dir).
    script = wsl.win_to_wsl(bench / "build_verilator.sh")
    logpath = (job_dir / "build.log") if job_dir is not None else None
    cp = wsl.run_wsl(["bash", script, outdir, profile], timeout=1800)
    if logpath is not None:
        logpath.write_text((cp.stdout or ""), encoding="utf-8", errors="replace")
    if cp.returncode != 0:
        tail = "\n".join((cp.stdout or "").splitlines()[-40:])
        raise RuntimeError(f"verilator build failed (rc={cp.returncode}):\n{tail}")
    return {"profile": profile, "hash": h, "outdir": outdir, "binary": binary,
            "cache_hit": False, "wall_s": round(time.time() - t0, 2), "sgm_stub": stub}
