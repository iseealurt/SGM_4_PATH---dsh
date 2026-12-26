"""Job manager for SoC Link Bench (M0a: single queued worker, event-driven waits)."""
from __future__ import annotations

import json
import os
import queue
import re
import subprocess
import threading
import time
import uuid
import zlib
from datetime import datetime
from pathlib import Path

import numpy as np

from . import build, imageproc, paths, scenario, wsl

TERMINAL = {"passed", "failed", "error", "cancelled", "timeout"}


def _now() -> str:
    return datetime.now().strftime("%Y-%m-%dT%H:%M:%S")


def _parse_kv_stats(line: str) -> dict:
    """Parse key=value tokens from TB DDRSTAT / DDR_STATS lines.

    Comma-separated vectors (per-master arrays) become lists of ints; scalar
    values become ints. Unknown non-numeric tokens are kept as strings.
    """
    out: dict = {}
    for tok in line.split():
        if "=" not in tok:
            continue
        k, v = tok.split("=", 1)
        try:
            if "," in v:
                out[k] = [int(x, 0) for x in v.split(",") if x != ""]
            else:
                out[k] = int(v, 0)
        except ValueError:
            out[k] = v
    return out


class JobManager:
    def __init__(self, root: Path | None = None):
        self.root = Path(root) if root else paths.link_root()
        self.jobs_dir = self.root / "artifacts" / "jobs"
        self.jobs_dir.mkdir(parents=True, exist_ok=True)
        self.cv = threading.Condition()
        self.jobs: dict[str, dict] = {}
        self.queue: "queue.Queue[str]" = queue.Queue()
        self._load_existing()
        t = threading.Thread(target=self._worker, name="soclink-worker", daemon=True)
        t.start()

    # ------------------------------------------------------------------
    # persistence helpers
    # ------------------------------------------------------------------
    def _job_path(self, jid: str) -> Path:
        d = self.jobs_dir / jid
        d.mkdir(parents=True, exist_ok=True)
        return d

    def _persist_locked(self, job: dict) -> None:
        d = self._job_path(job["job_id"])
        try:
            (d / "job.json").write_text(json.dumps(job, ensure_ascii=False, indent=1), encoding="utf-8")
        except Exception:
            pass

    def _load_existing(self) -> None:
        for d in sorted(self.jobs_dir.iterdir()):
            jp = d / "job.json"
            if not d.is_dir() or not jp.is_file():
                continue
            try:
                j = json.loads(jp.read_text(encoding="utf-8"))
            except Exception:
                continue
            if not isinstance(j, dict) or "job_id" not in j:
                continue
            if j.get("status") not in TERMINAL:
                # a previous server process died; do not pretend it still runs
                j["status"] = "error"
                j["stage"] = "interrupted"
                j["error"] = "server restarted while job was not terminal"
            self.jobs[j["job_id"]] = j

    # ------------------------------------------------------------------
    # submit / wait / cancel
    # ------------------------------------------------------------------
    def submit(self, scen: dict, wait_timeout: float | None = None) -> dict:
        kind = scen.get("kind", "boot_check")
        if kind not in ("boot_check", "e2e_raw", "e2e_full"):
            raise ValueError(f"scenario kind '{kind}' not implemented")
        profile = scen.get("profile", "raw_axiram")
        if profile not in build.PROFILES:
            raise ValueError(f"scenario profile '{profile}' not implemented (available: {', '.join(build.PROFILES)})")
        jid = time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:4]
        with self.cv:
            n = 0
            while jid in self.jobs and n < 20:
                jid = time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:4]
                n += 1
            job = {
                "job_id": jid, "scenario": scen.get("name"), "profile": scen.get("profile", "raw_axiram"),
                "status": "queued", "stage": "queued", "created_at": _now(),
                "started_at": None, "ended_at": None,
                "wait_timeout": wait_timeout,
                "spec": scen, "build": None, "result": None, "error": None,
                "sim_wall_s": None,
            }
            self.jobs[jid] = job
            self._persist_locked(job)
            self.cv.notify_all()
        self.queue.put(jid)
        return job

    def get(self, jid: str) -> dict | None:
        with self.cv:
            return self.jobs.get(jid)

    def snapshot(self, jid: str) -> dict:
        with self.cv:
            return self._snapshot_locked(jid)

    def _snapshot_locked(self, jid: str) -> dict:
        job = self.jobs.get(jid)
        if job is None:
            raise KeyError(f"unknown job_id '{jid}'")
        out = {k: job.get(k) for k in
               ("job_id", "scenario", "profile", "status", "stage", "created_at", "started_at",
                "ended_at", "wait_timeout", "build", "error", "sim_wall_s")}
        res = job.get("result")
        if res is not None:
            out["verdict"] = res.get("verdict")
            out["summary"] = res.get("summary")
            out["result"] = res
        if job.get("status") in TERMINAL and job.get("ended_at"):
            out["terminal"] = True
        return out

    def wait(self, jid: str, timeout: float | None) -> dict:
        deadline = None if timeout is None else time.time() + float(timeout)
        with self.cv:
            if jid not in self.jobs:
                raise KeyError(f"unknown job_id '{jid}'")
            while self.jobs[jid].get("status") not in TERMINAL:
                if deadline is None:
                    self.cv.wait(1.0)
                else:
                    rem = deadline - time.time()
                    if rem <= 0:
                        break
                    self.cv.wait(min(rem, 1.0))
            return self._snapshot_locked(jid)

    def cancel(self, jid: str) -> dict:
        with self.cv:
            job = self.jobs.get(jid)
            if job is None:
                raise KeyError(f"unknown job_id '{jid}'")
            st = job.get("status")
            if st in TERMINAL:
                return self._snapshot_locked(jid)
            if st == "queued":
                job["status"] = "cancelled"
                job["stage"] = "cancelled"
                job["ended_at"] = _now()
                job["result"] = self._mk_result(job, "cancelled")
                self._persist_locked(job)
                self.cv.notify_all()
                return self._snapshot_locked(jid)
            proc = job.get("_proc")
        # running: ask WSL to kill the sim binary; the worker will observe return and finish.
        try:
            build_obj = job.get("build") or {}
            objdir = build_obj.get("outdir")
            if objdir:
                subprocess.run(["wsl.exe", "-d", "Ubuntu", "--", "pkill", "-f", f"{objdir}/obj/Vtb_soc_link"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
        except Exception:
            pass
        with self.cv:
            job["cancel_requested"] = True
            self.cv.notify_all()
            return self._snapshot_locked(jid)

    def list_jobs(self, limit: int = 20) -> list[dict]:
        with self.cv:
            js = sorted(self.jobs.values(), key=lambda j: j.get("created_at") or "", reverse=True)
            out = []
            for j in js[:max(1, min(int(limit), 200))]:
                s = self._snapshot_locked(j["job_id"])
                s.pop("result", None)
                s.pop("spec", None)
                out.append(s)
            return out

    # ------------------------------------------------------------------
    # worker
    # ------------------------------------------------------------------
    def _set_locked(self, job: dict, **kw) -> None:
        with self.cv:
            job.update(kw)
            self._persist_locked(job)
            self.cv.notify_all()

    def _worker(self) -> None:
        while True:
            jid = self.queue.get()
            with self.cv:
                job = self.jobs.get(jid)
                if job is None or job.get("status") != "queued":
                    continue
            try:
                self._execute(job)
            except Exception as e:  # never kill the worker
                with self.cv:
                    job["status"] = "error"
                    job["stage"] = "exception"
                    job["error"] = f"{type(e).__name__}: {e}"
                    job["ended_at"] = _now()
                    job["result"] = self._mk_result(job, "error", fail_class="INTERNAL_ERROR", error=str(e))
                    self._persist_locked(job)
                    self.cv.notify_all()

    def _mem_status(self) -> dict:
        p = self.root / "mem_equiv" / "GATE_E_STATUS.json"
        st = {}
        try:
            st = json.loads(p.read_text(encoding="utf-8"))
        except Exception:
            pass
        verified = bool(st.get("verified"))
        return {"model": "axi_ram", "equiv": "verified" if verified else "pending",
                "ref": "MEM_EQUIVALENCE.md",
                "latency_profile": st.get("latency_profile") if verified else None,
                "latency_ok": bool(st.get("latency_ok")) if verified else False}

    def _mk_result(self, job: dict, status: str, fail_class: str | None = None,
                   checks: list | None = None, sim_time_ps: int | None = None,
                   error: str | None = None, warnings: list | None = None) -> dict:
        verdict = {"passed": "PASS", "failed": "FAIL", "error": "ERROR", "cancelled": "CANCELLED",
                   "timeout": "TIMEOUT"}.get(status, status.upper())
        res = {
            "schema": "soclink/result/1",
            "job_id": job["job_id"], "scenario": job.get("scenario"),
            "profile": job.get("profile", "raw_axiram"),
            "status": status, "verdict": verdict,
            "mem": self._mem_status(),
            "build": {k: v for k, v in (job.get("build") or {}).items() if k != "binary"},
            "sim": {"wall_s": job.get("sim_wall_s"), "sim_time_end_ns": (sim_time_ps // 1000) if sim_time_ps else None,
                    "seed": job.get("spec", {}).get("seed")},
            "checks": checks or [],
            "artifacts": {"sim_log": "sim.log", "build_log": "build.log", "job": "job.json", "result": "result.json"},
            "warnings": [],
        }
        w = list(warnings or [])
        if not any("mem_model" in x for x in w):
            if res_mem_ok := (res["mem"]["equiv"] == "verified"):
                w.append("mem_model: axi_ram, Gate E verified (latency_profile=%s)" % res["mem"].get("latency_profile"))
            else:
                w.append("mem_model: axi_ram, Gate E pending (see SPEC 4.8)")
        res["warnings"] = w
        if fail_class:
            res["fail_class"] = fail_class
        if error:
            res["error"] = error
        res["summary"] = self._summary(res)
        return res

    @staticmethod
    def _summary(res: dict) -> str:
        if res["verdict"] == "PASS":
            ids = ", ".join(c.get("id", "?") for c in res.get("checks", []))
            return f"PASS ({res.get('scenario')}): checks [{ids}]"
        if res.get("error"):
            return f"{res['verdict']} ({res.get('scenario')}): {res['error']}"
        bad = [c.get("id") for c in res.get("checks", []) if not c.get("ok")]
        if bad:
            return f"{res['verdict']} ({res.get('scenario')}): failed checks {bad}"
        return f"{res['verdict']} ({res.get('scenario')})"

    def _execute(self, job: dict) -> None:
        scen = job.get("spec") or {}
        if scen.get("kind", "boot_check") in ("e2e_raw", "e2e_full"):
            self._execute_e2e(job)
            return
        self._execute_boot(job)

    def _execute_boot(self, job: dict) -> None:
        jid = job["job_id"]
        job_dir = self._job_path(jid)
        sim_log = job_dir / "sim.log"
        self._set_locked(job, status="building", stage="build", started_at=_now())

        try:
            b = build.ensure_built(job.get("profile", "raw_axiram"), job_dir)
        except Exception as e:
            with self.cv:
                job["error"] = f"build failed: {e}"
                job["ended_at"] = _now()
                job["status"] = "error"
                job["stage"] = "build_error"
                job["result"] = self._mk_result(job, "error", fail_class="BUILD_ERROR", error=str(e))
                self._persist_locked(job)
                self.cv.notify_all()
            return

        with self.cv:
            job["build"] = b
        self._set_locked(job, status="running", stage="sim")
        scen = job.get("spec") or {}
        limits = scen.get("limits") or {}
        wall = float(limits.get("max_wall_s", 600) or 600)
        objdir = b["outdir"]
        cmdstr = f"cd '{objdir}/obj' && timeout {max(1, int(wall))} ./Vtb_soc_link"
        t0 = time.time()
        timedout = False
        proc = None
        with open(sim_log, "wb") as f:
            try:
                flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
                proc = subprocess.Popen(["wsl.exe", "-d", "Ubuntu", "--", "bash", "-c", cmdstr],
                                        stdout=f, stderr=subprocess.STDOUT, creationflags=flags)
                with self.cv:
                    job["_proc"] = proc
                try:
                    rc = proc.wait(timeout=wall + 90)
                except subprocess.TimeoutExpired:
                    timedout = True
                    proc.kill()
                    rc = -9
            finally:
                with self.cv:
                    job["_proc"] = None
        wall_s = round(time.time() - t0, 2)
        text = sim_log.read_text(encoding="utf-8", errors="replace")
        checks = []
        for line in text.splitlines():
            s = line.strip()
            if s.startswith("CHECK "):
                parts = s.split(None, 3)
                if len(parts) >= 3:
                    checks.append({"id": parts[1], "ok": parts[2] == "PASS",
                                   "detail": parts[3] if len(parts) > 3 else ""})
        m = re.search(r"SOCLINK_M0A_DONE\s+errors=(\d+)\s+at\s+(\d+)", text)
        errs = int(m.group(1)) if m else None
        sim_ps = int(m.group(2)) if m else None
        fatal = ("SOCLINK_M0A_DONE" not in text)
        cancel_req = bool(job.get("cancel_requested"))

        if cancel_req:
            status, fail = "cancelled", "CANCELLED"
        elif timedout:
            status, fail = "timeout", "SIM_TIMEOUT"
        elif fatal:
            status, fail = "error", "SIM_CRASH"
        elif checks and all(c["ok"] for c in checks) and errs == 0 and rc == 0:
            status, fail = "passed", None
        else:
            status, fail = "failed", "CHECK_FAILED"

        res = self._mk_result(job, status, fail_class=fail, checks=checks, sim_time_ps=sim_ps,
                              error=None if status == "passed" else (f"rc={rc}, errors={errs}" if status != "cancelled" else None))
        res["sim"].update({"wall_s": wall_s, "returncode": rc})
        res["build"] = {k: v for k, v in b.items() if k != "binary"}
        try:
            (job_dir / "result.json").write_text(json.dumps(res, ensure_ascii=False, indent=1), encoding="utf-8")
        except Exception:
            pass
        with self.cv:
            job["result"] = res
            job["sim_wall_s"] = wall_s
            job["status"] = status
            job["stage"] = "done" if status in TERMINAL else status
            job["ended_at"] = _now()
            self._persist_locked(job)
            self.cv.notify_all()


    # ------------------------------------------------------------------
    # M1: e2e_raw (image pairs -> DVP -> RAW -> HDMI -> TMDS symbol capture)
    # ------------------------------------------------------------------
    def _e2e_error(self, job: dict, fail_class: str, error: str) -> None:
        with self.cv:
            job["error"] = error
            job["ended_at"] = _now()
            job["status"] = "error"
            job["stage"] = "e2e_error"
            job["result"] = self._mk_result(job, "error", fail_class=fail_class, error=error)
            self._persist_locked(job)
            self.cv.notify_all()

    def _execute_e2e(self, job: dict) -> None:
        """M1 e2e_raw and M2 e2e_full: image pairs -> DVP -> RAW -> HDMI -> TMDS capture.

        e2e_raw (profile raw_axiram) keeps the v1 acceptance: raw regions bit-exact, strict
        pair order, pseudo region black (idle SGM stub, compute blocked).
        e2e_full (profile full_stub) additionally verifies the real rect / SGM input DMA /
        bridge / pseudo writer path: CORR gray+mask CRCs against the identity-LUT golden,
        pseudo region pixels+CRC against the stub-formula golden, pseudo lag rule
        (j_P <= i, all pairs eventually shown, final frame converged), and SGM stats/errors.
        """
        jid = job["job_id"]
        job_dir = self._job_path(jid)
        sim_log = job_dir / "sim.log"
        scen = job.get("spec") or {}
        kind = scen.get("kind", "e2e_raw")
        full = (kind == "e2e_full")
        profile = scen.get("profile", "raw_axiram")
        # pseudo verification mode: "stub" = Python golden from the full_stub formula;
        # "expected" = scenario verify.pseudo_crc32 (external D64 reference golden);
        # "slot" = expected CRC taken from the committed PSEUDO slot (full_rtl, no SGM golden).
        verify_cfg = scen.get("verify") or {}
        pseudo_mode = verify_cfg.get("pseudo_golden") or (
            "stub" if profile == "full_stub" else "slot")
        if pseudo_mode not in ("stub", "slot", "expected"):
            self._e2e_error(job, "SCENARIO_ERROR",
                            f"verify.pseudo_golden must be 'stub', 'expected' or 'slot', got {pseudo_mode!r}")
            return
        if full and pseudo_mode == "stub" and profile != "full_stub":
            self._e2e_error(job, "SCENARIO_ERROR", "verify.pseudo_golden='stub' requires profile full_stub")
            return
        if full and profile == "raw_axiram":
            self._e2e_error(job, "SCENARIO_ERROR", "kind e2e_full requires profile full_stub or full_rtl")
            return
        expected_pseudo_crcs = None
        if pseudo_mode == "expected":
            expected_pseudo_crcs = verify_cfg.get("pseudo_crc32")
            n_in = len((scen.get("inputs") or {}).get("left") or [])
            if (not isinstance(expected_pseudo_crcs, list) or len(expected_pseudo_crcs) != n_in
                    or not all(isinstance(x, str) and re.fullmatch(r"[0-9a-fA-F]{8}", x) for x in expected_pseudo_crcs)):
                self._e2e_error(job, "SCENARIO_ERROR",
                                "verify.pseudo_crc32 must be a list of 8-hex-digit CRC32 strings, one per pair")
                return
            expected_pseudo_crcs = [x.lower() for x in expected_pseudo_crcs]
        self._set_locked(job, status="building", stage="prepare", started_at=_now())
        try:
            info = imageproc.prepare_e2e(scen, job_dir, full=full, pseudo_golden=(pseudo_mode == "stub"),
                                         pseudo_expected_crcs=expected_pseudo_crcs)
        except Exception as e:
            self._e2e_error(job, "IMAGE_ERROR", f"image prepare failed: {type(e).__name__}: {e}")
            return
        npairs = info["pairs"]
        self._set_locked(job, stage="build")
        try:
            b = build.ensure_built(profile, job_dir)
        except Exception as e:
            self._e2e_error(job, "BUILD_ERROR", f"build failed: {e}")
            return
        with self.cv:
            job["build"] = b
        self._set_locked(job, status="running", stage="sim")

        job_dir_wsl = wsl.win_to_wsl(job_dir)
        wj = f"/root/sgm_sim/link/jobs/{jid}"
        in_files = ["frames_left.hex", "frames_right.hex", "golden_crc.hex", "meta.json"]
        if full and pseudo_mode in ("stub", "expected"):
            in_files.append("golden_pseudo.hex")
        try:
            cp = wsl.run_wsl(["bash", "-c",
                f"rm -rf '{wj}' && mkdir -p '{wj}' && " +
                " && ".join(f"cp '{job_dir_wsl}/{n}' '{wj}/'" for n in in_files)], timeout=300)
            if cp.returncode != 0:
                self._e2e_error(job, "SYSTEM_ERROR", f"copy inputs to WSL failed: {(cp.stdout or '')[-500:]}")
                return
        except Exception as e:
            self._e2e_error(job, "SYSTEM_ERROR", f"copy inputs to WSL exception: {e}")
            return

        limits = scen.get("limits") or {}
        wall = float(limits.get("max_wall_s", 1200) or 1200)
        max_sim_ms = limits.get("max_sim_time_ms")
        # make sure the latency profile is available in WSL (Gate E lat_profile_v1)
        try:
            hexsrc = wsl.win_to_wsl(self.root / "mem_equiv" / "lat_profile_v1.hex")
            wsl.run_wsl(["bash", "-c", f"mkdir -p /root/sgm_sim/link/mem_equiv && cp '{hexsrc}' /root/sgm_sim/link/mem_equiv/lat_profile_v1.hex"], timeout=60)
        except Exception:
            pass
        sim_args = (f"+E2E +NPAIRS={npairs} +JOB_DIR={wj} +MEM_LAT_HEX=/root/sgm_sim/link/mem_equiv/lat_profile_v1.hex")
        if full:
            sim_args += " +FULL"
        if full and pseudo_mode == "slot":
            sim_args += " +PSEUDO_AUTOCRC"
        if max_sim_ms:
            sim_args += f" +WATCHDOG_NS={int(float(max_sim_ms) * 1000000)}"
        cmdstr = (f"cd '{b['outdir']}/obj' && timeout {max(1, int(wall))} stdbuf -oL -eL ./Vtb_soc_link {sim_args}")
        t0 = time.time()
        timedout = False
        rc = -1
        proc = None
        try:
            with open(sim_log, "wb") as f:
                flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
                proc = subprocess.Popen(["wsl.exe", "-d", "Ubuntu", "--", "bash", "-c", cmdstr],
                                        stdout=f, stderr=subprocess.STDOUT, creationflags=flags)
                with self.cv:
                    job["_proc"] = proc
                try:
                    rc = proc.wait(timeout=wall + 180)
                except subprocess.TimeoutExpired:
                    timedout = True
                    proc.kill()
                    rc = -9
        finally:
            with self.cv:
                job["_proc"] = None
        wall_s = round(time.time() - t0, 2)

        # copy capture dumps back (best-effort; any subset of cap_*.hex)
        try:
            wsl.run_wsl(["bash", "-c",
                f"find '{wj}' -maxdepth 1 -type f -name 'cap_*.hex' -exec cp -t '{job_dir_wsl}/' {{}} +"], timeout=300)
        except Exception:
            pass

        text = sim_log.read_text(encoding="utf-8", errors="replace")
        checks = []
        for line in text.splitlines():
            s = line.strip()
            if s.startswith("CHECK "):
                parts = s.split(None, 3)
                if len(parts) >= 3:
                    checks.append({"id": parts[1], "ok": parts[2] == "PASS",
                                   "detail": parts[3] if len(parts) > 3 else ""})

        frames = []
        fre = re.compile(r"^FRAME\s+disp=(\d+)\s+t_ps=(\d+)\s+left_crc=([0-9a-fA-F]+)\s+right_crc=([0-9a-fA-F]+)"
                         r"\s+pair_l=(-?\d+)\s+pair_r=(-?\d+)\s+nonblack_pseudo=(\d+)\s+nonblack_other=(\d+)"
                         r"\s+lowbit_err=(\d+)\s+pix_l=(\d+)\s+pix_r=(\d+)\s+active_pixels=(\d+)"
                         r"\s+nb_l=(\d+)\s+nb_r=(\d+)"
                         r"(?:\s+pseudo_crc=([0-9a-fA-F]+)\s+pair_p=(-?\d+)\s+pix_p=(\d+))?")
        for line in text.splitlines():
            m = fre.match(line.strip())
            if m:
                frames.append({
                    "disp": int(m.group(1)), "t_ps": int(m.group(2)),
                    "left_crc": m.group(3).lower(), "right_crc": m.group(4).lower(),
                    "pair_l": int(m.group(5)), "pair_r": int(m.group(6)),
                    "nonblack_pseudo": int(m.group(7)), "nonblack_other": int(m.group(8)),
                    "lowbit_err": int(m.group(9)), "pix_l": int(m.group(10)),
                    "pix_r": int(m.group(11)), "active_pixels": int(m.group(12)),
                    "nb_l": int(m.group(13)), "nb_r": int(m.group(14)),
                    "pseudo_crc": m.group(15).lower() if m.group(15) else None,
                    "pair_p": int(m.group(16)) if m.group(16) is not None else None,
                    "pix_p": int(m.group(17)) if m.group(17) is not None else None,
                })
        rect_events = []
        rre = re.compile(r"^RECT\s+pair=(\d+)\s+t_ps=(\d+)\s+gray_l_crc=([0-9a-fA-F]+)\s+mask_l_crc=([0-9a-fA-F]+)"
                         r"\s+gray_r_crc=([0-9a-fA-F]+)\s+mask_r_crc=([0-9a-fA-F]+)")
        for line in text.splitlines():
            m = rre.match(line.strip())
            if m:
                rect_events.append({
                    "pair": int(m.group(1)), "t_ps": int(m.group(2)),
                    "gray_l_crc": m.group(3).lower(), "mask_l_crc": m.group(4).lower(),
                    "gray_r_crc": m.group(5).lower(), "mask_r_crc": m.group(6).lower(),
                })
        pseudo_commits = []
        pcre = re.compile(r"^PSEUDO_COMMIT\s+pair=(\d+)\s+t_ps=(\d+)\s+base=([0-9a-fA-F]+)\s+crc=([0-9a-fA-F]+)")
        for line in text.splitlines():
            m = pcre.match(line.strip())
            if m:
                pseudo_commits.append({"pair": int(m.group(1)), "t_ps": int(m.group(2)),
                                       "base": m.group(3).lower(), "crc": m.group(4).lower()})
        full_done = None
        m = re.search(r"^FULL_DONE\s+pseudo_seen=([01]+)\s+pseudo_dumped=([01]+)\s+rect_events=(\d+)\s+sgm_ready=(\d+)",
                      text, re.M)
        if m:
            full_done = {"pseudo_seen": m.group(1), "pseudo_dumped": m.group(2),
                         "rect_events": int(m.group(3)), "sgm_ready": int(m.group(4))}
        full_stats = None
        m = re.search(r"^FULL_STATS\s+(.*)$", text, re.M)
        if m:
            full_stats = {}
            for tok in m.group(1).split():
                if "=" not in tok:
                    continue
                k, v = tok.split("=", 1)
                try:
                    full_stats[k] = int(v, 16) if k in ("err_flags", "br_err_flags") else int(v)
                except ValueError:
                    full_stats[k] = v
        ddr_frames = []
        ddr_stats = None
        for line in text.splitlines():
            s = line.strip()
            if s.startswith("DDRSTAT "):
                ddr_frames.append(_parse_kv_stats(s))
            elif s.startswith("DDR_STATS "):
                ddr_stats = _parse_kv_stats(s)
        m = re.search(r"E2E_DONE\s+pairs_seen=([01]+)\s+dumped=([01]+)\s+frames=(\d+)\s+errors=(\d+)\s+at\s+(\d+)", text)
        e2e_done = bool(m)
        e2e_errs = int(m.group(4)) if m else None
        sim_ps = int(m.group(5)) if m else None

        IMG_PIX, DISP_PIX = imageproc.IMG_PIX, 1920 * 1080

        def is_shape_ok(f):
            ok = (f["active_pixels"] == DISP_PIX and f["pix_l"] == IMG_PIX and f["pix_r"] == IMG_PIX
                  and f["lowbit_err"] == 0)
            if full:
                ok = ok and f.get("pix_p") == IMG_PIX
            return ok

        def is_blank(f):
            return (f["pair_l"] == -1 and f["pair_r"] == -1 and f["nonblack_pseudo"] == 0
                    and f["nonblack_other"] == 0 and is_shape_ok(f))

        def is_valid(f):
            if not (f["pair_l"] == f["pair_r"] and 0 <= f["pair_l"] < npairs
                    and f["nonblack_other"] == 0 and is_shape_ok(f)):
                return False
            if not full:
                return f["nonblack_pseudo"] == 0
            pp = f.get("pair_p")
            if pp is None:
                return False
            if f["nonblack_pseudo"] == 0:
                # pseudo region still black (before the first pseudo frame is committed, or an
                # all-black golden): either way it must not claim an unknown pair
                return pp == -1 or 0 <= pp <= f["pair_l"]
            return 0 <= pp <= f["pair_l"]          # non-black pseudo must match a golden pair <= raw pair

        valid = [f for f in frames if is_valid(f)]
        # e2e_full: while rect/SGM compute is active the single display fetch engine can fall
        # behind on some frames (observed: ~56 all-zero lines in the right RAW region) -> such
        # a frame is an INCOMPLETE display frame (tolerated, counted), not a data error.
        # Shape / nonblack_other / lowbit errors are still hard "bad frames".
        torn = []
        bad = []
        for f in frames:
            if is_valid(f) or is_blank(f):
                continue
            if full and is_shape_ok(f) and f["nonblack_other"] == 0:
                torn.append(f)
            else:
                bad.append(f)
        torn_disp = [f["disp"] for f in torn]
        observed = [f["pair_l"] for f in valid]
        norm = []
        for v in observed:
            if not norm or norm[-1] != v:
                norm.append(v)
        seq_ok = (norm == list(range(npairs)))

        # pixel-exact compare of the dumped RAW pair frames against golden RGB565
        gt5 = []
        for k in range(npairs):
            lp = (scen.get("inputs") or {}).get("left", [])[k]
            rp = (scen.get("inputs") or {}).get("right", [])[k]
            gt5.append((imageproc.load_rgb565(imageproc.resolve_input(lp)),
                        imageproc.load_rgb565(imageproc.resolve_input(rp))))
        cap_checks = []
        for k in range(npairs):
            for side, gi in (("left", 0), ("right", 1)):
                p = job_dir / f"cap_{side}_{k}.hex"
                if p.is_file():
                    c = imageproc.compare_capture(p, gt5[k][gi])
                else:
                    c = {"ok": False, "mismatches": None, "error": "capture dump missing"}
                c["pair"] = k
                c["side"] = side
                cap_checks.append(c)
        caps_ok = all(c.get("ok") for c in cap_checks)

        checks.append({"id": "hdmi_e2e_done", "ok": e2e_done and (e2e_errs == 0),
                       "detail": f"E2E_DONE seen={e2e_done} errors={e2e_errs}"})
        checks.append({"id": "hdmi_frame_shape", "ok": len(frames) > 0 and all(is_shape_ok(f) for f in frames),
                       "detail": f"frames={len(frames)} (expect active_pixels=2073600, region pixels=307200, lowbit_err=0"
                                 + (", pix_p=307200)" if full else ")")})
        checks.append({"id": "hdmi_no_bad_frames", "ok": len(bad) == 0,
                       "detail": f"bad_frames={len(bad)}" + (f" incomplete_display_frames={len(torn)}" if full else "")})
        checks.append({"id": "hdmi_sequence_strict", "ok": seq_ok and all(k in observed for k in range(npairs)),
                       "detail": f"observed={observed} normalized={norm} expected={list(range(npairs))}"})
        checks.append({"id": "hdmi_regions_pixel_exact", "ok": caps_ok and len(cap_checks) == 2 * npairs,
                       "detail": f"dumped={sum(1 for c in cap_checks if c.get('ok'))}/{2*npairs} region frames pixel-exact RGB565"})

        warnings = [
            "cam_init: fast shim (real SCCB init is covered by P1 unit test; not exercised in v1 link bench)",
        ]
        full_ext = None
        if full:
            from . import fullgolden
            golden = []
            lut_left = lut_right = None
            if profile == "full_rtl_calib":
                rl_l = verify_cfg.get("rect_lut_left")
                rl_r = verify_cfg.get("rect_lut_right")
                if not rl_l or not rl_r:
                    self._e2e_error(job, "SCENARIO_ERROR",
                                    "profile full_rtl_calib requires verify.rect_lut_left/right")
                    return
                try:
                    lut_left = (paths.link_root() / rl_l).read_bytes()
                    lut_right = (paths.link_root() / rl_r).read_bytes()
                except OSError as exc:
                    self._e2e_error(job, "SCENARIO_ERROR", f"cannot read rect LUT: {exc}")
                    return
            for k in range(npairs):
                lp = (scen.get("inputs") or {}).get("left", [])[k]
                rp = (scen.get("inputs") or {}).get("right", [])[k]
                golden.append(fullgolden.full_pair_golden(
                    imageproc.load_rgb565(imageproc.resolve_input(lp)),
                    imageproc.load_rgb565(imageproc.resolve_input(rp)),
                    lut_left=lut_left, lut_right=lut_right))
            rect_fields = ("gray_l_crc", "mask_l_crc", "gray_r_crc", "mask_r_crc")
            rect_checks = []
            for k in range(npairs):
                exp = golden[k]["rect_expect"]
                if k < len(rect_events):
                    ev = rect_events[k]
                    miss = [n for n in rect_fields if ev.get(n) != exp[n]]
                    rect_checks.append({"pair": k, "ok": not miss, "mismatched": miss, "got": ev, "expected": exp})
                else:
                    rect_checks.append({"pair": k, "ok": False, "error": "no RECT event logged for this pair",
                                        "expected": exp})
            extra_rect_ok = True
            for ev in rect_events[npairs:]:
                if not any(all(ev.get(n) == golden[j]["rect_expect"][n] for n in rect_fields)
                           for j in range(npairs)):
                    extra_rect_ok = False
            rect_ok = (len(rect_events) >= npairs and all(c["ok"] for c in rect_checks) and extra_rect_ok)

            pseudo_checks = []
            if pseudo_mode in ("stub", "expected"):
                # expected_crc: stub formula golden (full_stub) or scenario verify.pseudo_crc32
                # (external D64 reference golden, full_rtl).  The captured pseudo pixels must
                # match that CRC, and every display frame whose pseudo matched (pair_p=k) too.
                for k in range(npairs):
                    exp_crc = golden[k]["pseudo_crc"] if pseudo_mode == "stub" else expected_pseudo_crcs[k]
                    p = job_dir / f"cap_pseudo_{k}.hex"
                    if pseudo_mode == "stub":
                        if p.is_file():
                            c = imageproc.compare_capture(p, golden[k]["pseudo"])
                        else:
                            c = {"ok": False, "mismatches": None, "error": "pseudo capture dump missing"}
                        c["pixel_golden_ok"] = bool(c.get("ok"))
                    else:
                        got_crc = None
                        if p.is_file():
                            got = imageproc.parse_hex_u16(p).astype(np.uint16)
                            got_crc = f"{zlib.crc32(np.ascontiguousarray(got, dtype='<u2').tobytes()) & 0xFFFFFFFF:08x}"
                        c = {"capture_crc": got_crc, "crc_golden_ok": got_crc == exp_crc}
                    crc_frames = [f["pseudo_crc"] for f in frames if f.get("pair_p") == k]
                    crc_ok = len(crc_frames) > 0 and all(x == exp_crc for x in crc_frames)
                    c.update({"pair": k, "expected_pseudo_crc": exp_crc, "frames_with_pair_p": len(crc_frames),
                              "crc_frames_ok": crc_ok,
                              "crc_source": "stub_formula_golden" if pseudo_mode == "stub" else "scenario.verify.pseudo_crc32"})
                    if pseudo_mode == "stub":
                        c["ok"] = bool(c.get("pixel_golden_ok") and crc_ok)
                    else:
                        c["ok"] = bool(c.get("crc_golden_ok") and crc_ok)
                    pseudo_checks.append(c)
            else:
                # slot-commit mode (full_rtl): expected = CRC32 of the PSEUDO slot the pseudo
                # writer committed; the captured display pixels must have the same CRC32.
                # This verifies the display path + lag rule but NOT the SGM arithmetic.
                for k in range(npairs):
                    if k < len(pseudo_commits):
                        exp_crc = pseudo_commits[k]["crc"]
                        p = job_dir / f"cap_pseudo_{k}.hex"
                        if p.is_file():
                            got = imageproc.parse_hex_u16(p).astype(np.uint16)
                            got_crc = f"{zlib.crc32(np.ascontiguousarray(got, dtype='<u2').tobytes()) & 0xFFFFFFFF:08x}"
                        else:
                            got_crc = None
                        crc_frames = [f["pseudo_crc"] for f in frames if f.get("pair_p") == k]
                        crc_ok = len(crc_frames) > 0 and all(x == exp_crc for x in crc_frames)
                        dump_ok = got_crc == exp_crc
                        pseudo_checks.append({"pair": k, "expected_pseudo_crc": exp_crc, "dump_crc": got_crc,
                                              "dump_crc_ok": dump_ok, "frames_with_pair_p": len(crc_frames),
                                              "crc_frames_ok": crc_ok, "ok": bool(dump_ok and crc_ok),
                                              "mode": "slot_commit"})
                    else:
                        pseudo_checks.append({"pair": k, "ok": False, "mode": "slot_commit",
                                              "error": "no PSEUDO_COMMIT event logged for this pair"})
            pseudo_golden_ok = (len(pseudo_checks) == npairs and all(c["ok"] for c in pseudo_checks))

            # pseudo lag rule: j_P <= i for every frame, every pair's pseudo shown at least once,
            # and the last display frame converged (raw and pseudo both = last pair).
            viol = [f["disp"] for f in valid if f.get("pair_p") is not None and f["pair_p"] >= 0
                    and not (f["pair_p"] <= f["pair_l"])]
            pseudo_pairs_seen = sorted({f["pair_p"] for f in valid if f.get("pair_p") is not None and f["pair_p"] >= 0})
            # convergence is judged on the last COMPLETE display frame (incomplete/underrun frames are skipped)
            converged = bool(valid) and valid[-1]["pair_l"] == npairs - 1 and valid[-1].get("pair_p") == npairs - 1
            pair_rule_ok = (len(viol) == 0 and pseudo_pairs_seen == list(range(npairs)) and converged
                            and len(bad) == 0)

            stats_ok = False
            stats_detail: dict = {}
            if full_stats is not None:
                st = full_stats
                # compute is one pair at a time: every rect_done starts exactly one SGM stream
                # (sgm_started == rect_done); at the end of the run the next candidate pair may
                # already be in rect (rect started, SGM not yet) so sgm_done may lag by at most 1
                # and rect_done may exceed sgm_done.  All npairs must have completed at least once.
                rect_done_n = st.get("rect_done", 0)
                started_n = st.get("sgm_started", 0)
                done_n = st.get("sgm_done", 0)
                counters_equal = (rect_done_n == started_n)
                in_flight_ok = (started_n - done_n) in (0, 1) and done_n <= started_n
                counters_min = bool(counters_equal and in_flight_ok and rect_done_n >= npairs and done_n >= npairs)
                errors_clean = bool(
                    st.get("sgm_ready") == 1 and st.get("lut_valid") == 1 and st.get("aborts") == 0
                    and st.get("bus_err") == 0 and st.get("br_err_flags") == 0 and st.get("rect_err") == 0
                    and st.get("sink_err") == 0 and st.get("in_dma_err") == 0 and st.get("disp_err") == 0
                    and st.get("bus_err_level") == 0 and st.get("sgm_err_level") == 0
                    and (st.get("err_flags", 0) & ~0x0008) == 0)   # bit3 ERR_RAW_STARVE allowed: slot held by compute
                done_ok = bool(full_done is not None and full_done.get("sgm_ready") == 1
                               and full_done.get("rect_events") == st.get("rect_done"))
                stats_ok = bool(counters_min and errors_clean and done_ok)
                stats_detail = {"counters_equal": counters_equal, "counters_min": counters_min,
                                "in_flight_ok": in_flight_ok,
                                "rect_done": rect_done_n, "sgm_started": started_n, "sgm_done": done_n,
                                "errors_clean": errors_clean, "done_ok": done_ok,
                                "raw_starve_allowed": st.get("raw_starve", 0),
                                "note": "err_flags bit3 (ERR_RAW_STARVE) is tolerated: frames dropped while a "
                                        "compute slot is held are expected back-pressure, not a data error; "
                                        "sgm_done may be rect_done-1 when the next candidate pair is already in rect"}
            checks.append({"id": "full_rect_corr_ok", "ok": rect_ok,
                           "detail": f"RECT events={len(rect_events)} (>= {npairs}); CORR gray+mask CRC32 of "
                                     f"{sum(1 for c in rect_checks if c['ok'])}/{npairs} pairs match identity-LUT golden"
                                     + ("" if extra_rect_ok else "; extra RECT event matches no pair")})
            if pseudo_mode in ("stub", "expected"):
                checks.append({"id": "full_pseudo_golden_ok", "ok": pseudo_golden_ok,
                               "detail": f"pseudo {'pixel-exact+' if pseudo_mode == 'stub' else ''}CRC: "
                                         f"{sum(1 for c in pseudo_checks if c['ok'])}/{npairs} pairs match "
                                         + ("the full_stub formula golden" if pseudo_mode == "stub"
                                            else "verify.pseudo_crc32 (external D64 reference golden)")})
            else:
                checks.append({"id": "full_pseudo_slot_ok", "ok": pseudo_golden_ok,
                               "detail": f"pseudo display == committed PSEUDO slot (CRC32): "
                                         f"{sum(1 for c in pseudo_checks if c['ok'])}/{npairs} pairs; real SGM RTL output, "
                                         f"no SGM algorithm golden applied"})
            checks.append({"id": "full_pseudo_pair_rule_ok", "ok": pair_rule_ok,
                           "detail": f"j_P<=i violations={viol} pseudo_pairs_seen={pseudo_pairs_seen} "
                                     f"converged={converged} bad_frames={len(bad)} incomplete_frames={len(torn)}"})
            stats_detail_txt = ""
            if full_stats is not None:
                stats_detail_txt = (f" sgm_ready={full_stats.get('sgm_ready')} rect_done={full_stats.get('rect_done')} "
                                    f"sgm_started={full_stats.get('sgm_started')} sgm_done={full_stats.get('sgm_done')} "
                                    f"err_flags=0x{full_stats.get('err_flags', 0):04x} "
                                    f"raw_starve={full_stats.get('raw_starve')}")
            checks.append({"id": "full_sgm_stats_ok", "ok": stats_ok,
                           "detail": f"stats_checks={stats_detail} {stats_detail_txt}"})

            full_ext = {
                "pseudo_mode": {"stub": "stub_golden", "expected": "expected_crc", "slot": "slot_commit"}[pseudo_mode],
                "stub_formula": fullgolden.STUB_FORMULA if pseudo_mode == "stub" else None,
                "expected_pseudo_crc32": expected_pseudo_crcs if pseudo_mode == "expected" else None,
                "golden_source": ("runner/soclink/fullgolden.py (P1 golden.result_word/pseudo_expected_pixels/corr_* helpers)"
                                  if pseudo_mode == "stub" else
                                  ("rect: fullgolden.py identity-LUT golden; pseudo: verify.pseudo_crc32 external D64 reference golden"
                                   if pseudo_mode == "expected" else
                                   "rect: fullgolden.py identity-LUT golden; pseudo: CRC32 of the committed PSEUDO slot")),
                "rect_checks": rect_checks,
                "rect_events": rect_events,
                "pseudo_checks": pseudo_checks,
                "pseudo_commits": pseudo_commits,
                "pair_rule": {"ok": pair_rule_ok, "violations": viol, "pseudo_pairs_seen": pseudo_pairs_seen,
                              "converged": converged,
                              "last_complete_frame": ({"disp": valid[-1]["disp"], "pair_l": valid[-1]["pair_l"],
                                                       "pair_p": valid[-1].get("pair_p")} if valid else None)},
                "incomplete_frames": torn_disp,
                "incomplete_frame_count": len(torn),
                "stats": full_stats,
                "stats_checks": stats_detail,
                "full_done": full_done,
            }
            if pseudo_mode == "stub":
                warnings.append("full_stub: SGM result words come from the deterministic AXI-Lite stub "
                                "(hwsim/sgm_axil_top_full_stub.sv), not from the real SGM RTL")
            elif pseudo_mode == "expected":
                warnings.append(f"{profile}: SGM result words come from the real D64 sgm_axil_top RTL; the pseudo "
                                "region is verified against the external D64 reference golden CRC (verify.pseudo_crc32)")
                if profile == "full_rtl_calib":
                    warnings.append("full_rtl_calib: rect golden uses the calibrated Q4.3 LUT from "
                                    "verify.rect_lut_left/right; simulation preload is hwsim/soc_lut_preload_calib.sv")
            else:
                warnings.append(f"{profile}: SGM result words come from the real D64 sgm_axil_top RTL; the pseudo "
                                "region is verified against the committed PSEUDO slot (no SGM algorithm golden)")
            if torn:
                warnings.append(f"display_fetch_underrun: {len(torn)} incomplete display frame(s) during compute "
                                f"(all-zero lines in a region, display fetch fell behind); golden checks use the "
                                f"{len(valid)} complete frame(s) only")
        else:
            checks.append({"id": "hdmi_blank_regions_black", "ok": len(frames) > 0 and all(f["nonblack_pseudo"] == 0 and f["nonblack_other"] == 0 for f in frames),
                           "detail": "nonblack_pseudo/other must be 0 in every display frame (v1 pseudo region black)"})

        cancel_req = bool(job.get("cancel_requested"))
        if cancel_req:
            status, fail = "cancelled", "CANCELLED"
        elif timedout:
            status, fail = "timeout", "SIM_TIMEOUT"
        elif not e2e_done:
            status, fail = "error", "SIM_CRASH"
        elif all(c["ok"] for c in checks) and rc == 0:
            status, fail = "passed", None
        else:
            status, fail = "failed", "CHECK_FAILED"

        res = self._mk_result(job, status, fail_class=fail, checks=checks, sim_time_ps=sim_ps,
                              error=None if status == "passed" else f"rc={rc} e2e_errs={e2e_errs}",
                              warnings=warnings)
        res["sim"].update({"wall_s": wall_s, "returncode": rc})
        res["build"] = {k: v for k, v in b.items() if k != "binary"}
        res["frames"] = frames
        res["sequence"] = {"expected": list(range(npairs)), "observed": observed,
                           "observed_normalized": norm, "ok": bool(seq_ok)}
        res["pixel_checks"] = cap_checks
        res["cam_init"] = "fast_shim"
        if full_ext is not None:
            res["full"] = full_ext
        if ddr_stats is not None or ddr_frames:
            res["perf"] = {"ddr": {"frames": ddr_frames, "totals": ddr_stats}}
        try:
            (job_dir / "result.json").write_text(json.dumps(res, ensure_ascii=False, indent=1), encoding="utf-8")
        except Exception:
            pass
        with self.cv:
            job["result"] = res
            job["sim_wall_s"] = wall_s
            job["status"] = status
            job["stage"] = "done"
            job["ended_at"] = _now()
            self._persist_locked(job)
            self.cv.notify_all()
