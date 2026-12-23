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
from datetime import datetime
from pathlib import Path

from . import build, imageproc, paths, scenario, wsl

TERMINAL = {"passed", "failed", "error", "cancelled", "timeout"}


def _now() -> str:
    return datetime.now().strftime("%Y-%m-%dT%H:%M:%S")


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
        if kind not in ("boot_check", "e2e_raw"):
            raise ValueError(f"scenario kind '{kind}' not implemented")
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
        if scen.get("kind", "boot_check") == "e2e_raw":
            self._execute_e2e(job)
            return
        self._execute_boot(job)

    def _execute_boot(self, job: dict) -> None:
        jid = job["job_id"]
        job_dir = self._job_path(jid)
        sim_log = job_dir / "sim.log"
        self._set_locked(job, status="building", stage="build", started_at=_now())

        try:
            b = build.ensure_built(job_dir)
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
        import re
        jid = job["job_id"]
        job_dir = self._job_path(jid)
        sim_log = job_dir / "sim.log"
        scen = job.get("spec") or {}
        self._set_locked(job, status="building", stage="prepare", started_at=_now())
        try:
            info = imageproc.prepare_e2e(scen, job_dir)
        except Exception as e:
            self._e2e_error(job, "IMAGE_ERROR", f"image prepare failed: {type(e).__name__}: {e}")
            return
        npairs = info["pairs"]
        self._set_locked(job, stage="build")
        try:
            b = build.ensure_built(job_dir)
        except Exception as e:
            self._e2e_error(job, "BUILD_ERROR", f"build failed: {e}")
            return
        with self.cv:
            job["build"] = b
        self._set_locked(job, status="running", stage="sim")

        job_dir_wsl = wsl.win_to_wsl(job_dir)
        wj = f"/root/sgm_sim/link/jobs/{jid}"
        try:
            cp = wsl.run_wsl(["bash", "-c",
                f"rm -rf '{wj}' && mkdir -p '{wj}' && cp '{job_dir_wsl}/frames_left.hex' '{job_dir_wsl}/frames_right.hex' '{job_dir_wsl}/golden_crc.hex' '{job_dir_wsl}/meta.json' '{wj}/'"], timeout=300)
            if cp.returncode != 0:
                self._e2e_error(job, "SYSTEM_ERROR", f"copy inputs to WSL failed: {(cp.stdout or '')[-500:]}")
                return
        except Exception as e:
            self._e2e_error(job, "SYSTEM_ERROR", f"copy inputs to WSL exception: {e}")
            return

        wall = float((scen.get("limits") or {}).get("max_wall_s", 1200) or 1200)
        # make sure the latency profile is available in WSL (Gate E lat_profile_v1)
        try:
            hexsrc = wsl.win_to_wsl(self.root / "mem_equiv" / "lat_profile_v1.hex")
            wsl.run_wsl(["bash", "-c", f"mkdir -p /root/sgm_sim/link/mem_equiv && cp '{hexsrc}' /root/sgm_sim/link/mem_equiv/lat_profile_v1.hex"], timeout=60)
        except Exception:
            pass
        cmdstr = (f"cd '{b['outdir']}/obj' && timeout {max(1, int(wall))} stdbuf -oL -eL ./Vtb_soc_link +E2E "
                  f"+NPAIRS={npairs} +JOB_DIR={wj} +MEM_LAT_HEX=/root/sgm_sim/link/mem_equiv/lat_profile_v1.hex")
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

        # copy capture dumps back (best-effort)
        try:
            wsl.run_wsl(["bash", "-c",
                f"cp '{wj}'/cap_left_*.hex '{wj}'/cap_right_*.hex '{job_dir_wsl}/' 2>/dev/null || true"], timeout=300)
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
                         r"\s+lowbit_err=(\d+)\s+pix_l=(\d+)\s+pix_r=(\d+)\s+active_pixels=(\d+)")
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
                })
        m = re.search(r"E2E_DONE\s+pairs_seen=([01]+)\s+dumped=([01]+)\s+frames=(\d+)\s+errors=(\d+)\s+at\s+(\d+)", text)
        e2e_done = bool(m)
        e2e_errs = int(m.group(4)) if m else None
        sim_ps = int(m.group(5)) if m else None

        IMG_PIX, DISP_PIX = imageproc.IMG_PIX, 1920 * 1080

        def is_shape_ok(f):
            return (f["active_pixels"] == DISP_PIX and f["pix_l"] == IMG_PIX and f["pix_r"] == IMG_PIX
                    and f["lowbit_err"] == 0)

        def is_blank(f):
            return (f["pair_l"] == -1 and f["pair_r"] == -1 and f["nonblack_pseudo"] == 0
                    and f["nonblack_other"] == 0 and is_shape_ok(f))

        def is_valid(f):
            return (f["pair_l"] == f["pair_r"] and 0 <= f["pair_l"] < npairs
                    and f["nonblack_pseudo"] == 0 and f["nonblack_other"] == 0 and is_shape_ok(f))

        valid = [f for f in frames if is_valid(f)]
        bad = [f for f in frames if not (is_valid(f) or is_blank(f))]
        observed = [f["pair_l"] for f in valid]
        norm = []
        for v in observed:
            if not norm or norm[-1] != v:
                norm.append(v)
        seq_ok = (norm == list(range(npairs)))

        # pixel-exact compare of the dumped pair frames against golden RGB565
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

        checks.append({"id": "hdmi_e2e_done", "ok": e2e_done, "detail": f"E2E_DONE seen={e2e_done} errors={e2e_errs}"})
        checks.append({"id": "hdmi_frame_shape", "ok": len(frames) > 0 and all(is_shape_ok(f) for f in frames),
                       "detail": f"frames={len(frames)} (expect active_pixels=2073600, region pixels=307200, lowbit_err=0)"})
        checks.append({"id": "hdmi_no_bad_frames", "ok": len(bad) == 0,
                       "detail": f"bad_frames={len(bad)}"})
        checks.append({"id": "hdmi_blank_regions_black", "ok": len(frames) > 0 and all(f["nonblack_pseudo"] == 0 and f["nonblack_other"] == 0 for f in frames),
                       "detail": "nonblack_pseudo/other must be 0 in every display frame (v1 pseudo region black)"})
        checks.append({"id": "hdmi_sequence_strict", "ok": seq_ok and all(k in observed for k in range(npairs)),
                       "detail": f"observed={observed} normalized={norm} expected={list(range(npairs))}"})
        checks.append({"id": "hdmi_regions_pixel_exact", "ok": caps_ok and len(cap_checks) == 2 * npairs,
                       "detail": f"dumped={sum(1 for c in cap_checks if c.get('ok'))}/{2*npairs} region frames pixel-exact RGB565"})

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

        warnings = [
            "cam_init: fast shim (real SCCB init is covered by P1 unit test; not exercised in v1 link bench)",
        ]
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
