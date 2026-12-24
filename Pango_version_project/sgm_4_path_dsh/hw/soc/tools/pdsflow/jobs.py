"""PDS build job manager for pdsflow (single active build, event-driven waits).

Pure Python 3.9 stdlib. Runs pds_shell.exe directly (no PowerShell wrapper) and keeps
per-job logs/metadata under hw/soc/build/pdsflow_jobs/<job_id>/ (git-ignored).
"""
from __future__ import annotations

import hashlib
import json
import os
import queue
import shutil
import subprocess
import sys
import threading
import time
import uuid
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional

from . import paths

TERMINAL = {"passed", "failed", "error", "cancelled", "timeout"}
FLOW_TIMEOUTS = {"synthesize": 1500.0, "pnr": 2700.0}
FLOW_MARKERS = {
    "synthesize": ("Process \"Synthesize\" done.",),
    "pnr": ("Process \"Generate Bitstream\" done.",),
}


def _now() -> str:
    return datetime.now().strftime("%Y-%m-%dT%H:%M:%S")


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _kill_tree(pid: int) -> None:
    if os.name == "nt":
        try:
            subprocess.run(
                ["taskkill", "/F", "/T", "/PID", str(int(pid))],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=20,
            )
            return
        except Exception:
            pass
    try:
        os.kill(int(pid), 9)
    except Exception:
        pass


def pds_processes() -> List[int]:
    """PIDs of currently running pds_shell.exe (best effort, Windows tasklist)."""
    pids: List[int] = []
    if os.name != "nt":
        return pids
    try:
        cp = subprocess.run(
            ["tasklist", "/FI", "IMAGENAME eq pds_shell.exe", "/NH", "/FO", "CSV"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=10,
        )
        txt = cp.stdout.decode("utf-8", errors="replace")
        for line in txt.splitlines():
            line = line.strip()
            if not line or "INFO:" in line or "信息:" in line:
                continue
            parts = [x.strip('"') for x in line.split('","')]
            if parts and parts[0].lower().startswith("pds_shell.exe"):
                try:
                    pids.append(int(parts[1]))
                except Exception:
                    pass
    except Exception:
        pass
    return pids


class PdsJobManager:
    def __init__(self, jobs_dir: Optional[Path] = None):
        self.jobs_dir = Path(jobs_dir) if jobs_dir else paths.jobs_root()
        self.jobs_dir.mkdir(parents=True, exist_ok=True)
        self.cv = threading.Condition()
        self.jobs: Dict[str, dict] = {}
        self.procs: Dict[str, subprocess.Popen] = {}
        self.queue: "queue.Queue[str]" = queue.Queue()
        self._load_existing()
        t = threading.Thread(target=self._worker, name="pdsflow-worker", daemon=True)
        t.start()

    # ------------------------------------------------------------------
    # persistence
    # ------------------------------------------------------------------
    def _job_dir(self, jid: str) -> Path:
        d = self.jobs_dir / jid
        d.mkdir(parents=True, exist_ok=True)
        return d

    def _persist_locked(self, job: dict) -> None:
        d = self._job_dir(job["job_id"])
        try:
            tmp = d / "job.json.tmp"
            tmp.write_text(json.dumps(job, ensure_ascii=False, indent=1), encoding="utf-8")
            os.replace(tmp, d / "job.json")
        except Exception:
            pass

    def _load_existing(self) -> None:
        try:
            dirs = sorted([d for d in self.jobs_dir.iterdir() if d.is_dir()])
        except Exception:
            return
        for d in dirs:
            jp = d / "job.json"
            if not jp.is_file():
                continue
            try:
                j = json.loads(jp.read_text(encoding="utf-8"))
            except Exception:
                continue
            if not isinstance(j, dict) or "job_id" not in j:
                continue
            if j.get("status") not in TERMINAL:
                j["status"] = "error"
                j["stage"] = "interrupted"
                j["ended_at"] = j.get("ended_at") or _now()
                j["error"] = "pdsflow server restarted while job was not terminal"
                try:
                    jp.write_text(json.dumps(j, ensure_ascii=False, indent=1), encoding="utf-8")
                except Exception:
                    pass
            self.jobs[j["job_id"]] = j

    # ------------------------------------------------------------------
    # submit / wait / cancel
    # ------------------------------------------------------------------
    def active_for_project(self, project_dir: Path) -> Optional[dict]:
        key = os.path.normcase(str(Path(project_dir).resolve()))
        with self.cv:
            for j in self.jobs.values():
                if j.get("status") not in TERMINAL:
                    if os.path.normcase(str(Path(j.get("project_dir", "")).resolve())) == key:
                        return j
        return None

    def submit(self, project_dir: Path, flow: str, build_timeout_s: Optional[float] = None,
               wait_timeout: Optional[float] = None) -> dict:
        if flow not in FLOW_TIMEOUTS:
            raise ValueError("flow must be one of: " + ", ".join(sorted(FLOW_TIMEOUTS)))
        pd = Path(project_dir).resolve()
        pds = paths.project_pds(pd)
        if pds is None or not pds.is_file():
            raise FileNotFoundError(f"no .pds found in project dir: {pd}")
        shell = paths.pds_shell_path()
        if not shell.is_file():
            raise FileNotFoundError(f"pds_shell.exe not found: {shell}")
        with self.cv:
            act = None
            for j in self.jobs.values():
                if j.get("status") not in TERMINAL and os.path.normcase(str(Path(j.get("project_dir", "")).resolve())) == os.path.normcase(str(pd)):
                    act = j
                    break
            if act is not None:
                raise ValueError(f"project {pd.name} already has active job {act['job_id']} ({act.get('status')})")
            active_proc = [j for j in self.jobs.values() if j.get("status") not in TERMINAL]
            # PDS normally runs one project per process; allow different projects sequentially only.
            if active_proc:
                raise ValueError("another PDS job is active: " + ", ".join(j["job_id"] for j in active_proc))
            timeout = FLOW_TIMEOUTS[flow] if build_timeout_s is None else float(build_timeout_s)
            timeout = max(30.0, min(timeout, 7200.0))
            jid = time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:4]
            n = 0
            while jid in self.jobs and n < 20:
                jid = time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:4]
                n += 1
            job_dir = self._job_dir(jid)
            job = {
                "job_id": jid, "project_dir": str(pd), "project_file": str(pds),
                "flow": flow, "status": "queued", "stage": "queued",
                "created_at": _now(), "started_at": None, "ended_at": None,
                "timeout_s": timeout, "wait_timeout": wait_timeout,
                "exit_code": None, "wall_s": None,
                "log_path": str(job_dir / "run.log"),
                "report_path": None, "sbit_path": None,
                "report_copy": None, "sbit_copy": None, "sbit_sha256": None,
                "stage_markers": {}, "error": None, "cancel_requested": False,
            }
            self.jobs[jid] = job
            self._persist_locked(job)
            self.cv.notify_all()
        self.queue.put(jid)
        return job

    def get(self, jid: str) -> Optional[dict]:
        with self.cv:
            return self.jobs.get(jid)

    def _snapshot_locked(self, jid: str) -> dict:
        job = self.jobs.get(jid)
        if job is None:
            raise KeyError(f"unknown job_id '{jid}'")
        keys = ("job_id", "project_dir", "project_file", "flow", "status", "stage",
                "created_at", "started_at", "ended_at", "timeout_s", "wait_timeout",
                "exit_code", "wall_s", "log_path", "report_path", "sbit_path",
                "report_copy", "sbit_copy", "sbit_sha256", "stage_markers", "error",
                "warning", "snapshot_error", "cancel_requested")
        out = {k: job.get(k) for k in keys}
        if job.get("status") in TERMINAL:
            out["terminal"] = True
        return out

    def snapshot(self, jid: str) -> dict:
        with self.cv:
            return self._snapshot_locked(jid)

    def wait(self, jid: str, timeout: Optional[float]) -> dict:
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
                job["cancel_requested"] = True
                self._persist_locked(job)
                self.cv.notify_all()
                return self._snapshot_locked(jid)
            job["cancel_requested"] = True
            proc = self.procs.get(jid)
            self.cv.notify_all()
        if proc is not None:
            _kill_tree(proc.pid)
        return self.snapshot(jid)

    def list_jobs(self, limit: int = 20) -> List[dict]:
        with self.cv:
            js = sorted(self.jobs.values(), key=lambda j: j.get("created_at") or "", reverse=True)
            out = []
            for j in js[: max(1, min(int(limit), 200))]:
                s = self._snapshot_locked(j["job_id"])
                s.pop("stage_markers", None)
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
                    self._persist_locked(job)
                    self.cv.notify_all()

    def _read_markers(self, log_path: Path, flow: str) -> dict:
        marks = {"synthesize_done": False, "generate_bitstream_done": False,
                 "all_constraints_met": False, "some_constraints_violated": False}
        try:
            size = log_path.stat().st_size
            with open(log_path, "rb") as f:
                if size > 500000:
                    f.seek(size - 500000)
                txt = f.read().decode("utf-8", errors="replace")
            marks["synthesize_done"] = 'Process "Synthesize" done.' in txt
            marks["generate_bitstream_done"] = 'Process "Generate Bitstream" done.' in txt
            marks["all_constraints_met"] = "All Constraints Met" in txt
            marks["some_constraints_violated"] = "Some Constraints Violated" in txt
        except Exception:
            pass
        return marks

    def _snapshot_artifacts(self, job: dict, started_epoch: float) -> None:
        pd = Path(job["project_dir"])
        arts = paths.project_artifacts(pd)
        jd = self._job_dir(job["job_id"])
        updates: Dict[str, object] = {}
        for kind in ("report", "sbit"):
            p = arts.get(kind)
            if p is None:
                continue
            try:
                st = p.stat()
            except Exception:
                continue
            if st.st_mtime + 2.0 < started_epoch:
                continue  # not produced by this run
            dst = jd / ("report_timing.rtr" if kind == "report" else "bitstream.sbit")
            try:
                shutil.copy2(p, dst)
                if kind == "report":
                    updates["report_path"] = str(p)
                    updates["report_copy"] = str(dst)
                else:
                    updates["sbit_path"] = str(p)
                    updates["sbit_copy"] = str(dst)
                    updates["sbit_sha256"] = _sha256(dst)
            except Exception:
                pass
        if updates:
            with self.cv:
                job.update(updates)
                self._persist_locked(job)
                self.cv.notify_all()

    def _execute(self, job: dict) -> None:
        jid = job["job_id"]
        pd = Path(job["project_dir"])
        pds = Path(job["project_file"])
        log_path = Path(job["log_path"])
        started_epoch = time.time()
        self._set_locked(job, status="running", stage="build", started_at=_now())
        shell = paths.pds_shell_path()
        cmd = [str(shell), "-project", pds.name, "-run", job["flow"]]
        timed_out = False
        with open(log_path, "wb") as logf:
            flags = 0
            if os.name == "nt":
                flags = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
            proc = subprocess.Popen(cmd, cwd=str(pd), stdout=logf, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, creationflags=flags)
            with self.cv:
                self.procs[jid] = proc
            try:
                proc.wait(timeout=float(job.get("timeout_s") or FLOW_TIMEOUTS[job["flow"]]))
            except subprocess.TimeoutExpired:
                timed_out = True
                _kill_tree(proc.pid)
                try:
                    proc.wait(timeout=20)
                except Exception:
                    pass
            finally:
                with self.cv:
                    self.procs.pop(jid, None)
        rc = proc.returncode
        wall = round(time.time() - started_epoch, 2)
        markers = self._read_markers(log_path, job["flow"])
        if timed_out:
            status, stage = "timeout", "timeout"
        elif job.get("cancel_requested"):
            status, stage = "cancelled", "cancelled"
        elif rc == 0:
            status, stage = "passed", "done"
        else:
            status, stage = "failed", "failed"
        err = None
        if status == "timeout":
            err = f"build exceeded timeout_s={job.get('timeout_s')}"
        elif status == "failed":
            err = f"pds_shell exited rc={rc}"
        # For rc==0 flows, warn if the expected stage marker is absent.
        expected_marks = list(FLOW_MARKERS.get(job["flow"], ()))
        missing = [m for m in expected_marks if m not in
                   (("Process \"Synthesize\" done.",) if markers.get("synthesize_done") else ())
                   + (("Process \"Generate Bitstream\" done.",) if markers.get("generate_bitstream_done") else ())]
        warn = None
        if status == "passed" and missing:
            warn = "rc=0 but expected marker(s) not found: " + ", ".join(missing)
        self._set_locked(job, status=status, stage=stage, ended_at=_now(), exit_code=rc,
                         wall_s=wall, stage_markers=markers, error=err, warning=warn)
        if status == "passed":
            try:
                self._snapshot_artifacts(job, started_epoch)
            except Exception as e:
                with self.cv:
                    job["snapshot_error"] = f"{type(e).__name__}: {e}"
                    self._persist_locked(job)
