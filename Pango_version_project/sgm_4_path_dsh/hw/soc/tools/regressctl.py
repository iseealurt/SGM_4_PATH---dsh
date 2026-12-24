#!/usr/bin/env python3
"""regressctl.py - unified regression CLI for the SGM_4_PATH SoC unit regressions.

Pure Python 3.9 stdlib (Windows host + WSL Ubuntu for make/cocotb/iverilog).
Covers:
  * cocotb P1: full 9-dir suite (`--suite p1`) and single dirs (`--suite p1_dir --dir p1_display`
    or directly `--suite p1_display`)
  * cocotb p0_smoke / rtlcheck / selftest
  * cam_tb (9 Icarus Verilog testbenches via sim/cam_tb/run_all.sh)

Architecture (same idea as soclink/pdsflow JobManager, but the queue survives the CLI process):
  * every job is a directory hw/soc/build/regress_jobs/<job_id>/ with job.json + run.log
  * `run` writes job.json (status=queued) and spawns ONE detached background worker
    (`regressctl.py _worker`).  The worker holds a per-jobs-dir single-instance lock
    (named mutex on Windows, flock on POSIX) and executes queued jobs FIFO, one at a time.
  * `wait` is event driven: it blocks on the same OS lock (no sleep/poll loops in the CLI);
    if no worker is alive it either waits for the spawned worker or runs the queue in-process
    (when no timeout was requested).
  * restart recovery: a job.json still in status `running` while no worker owns the lock is
    rewritten to status=error, stage=interrupted.  `queued` jobs are the persistent queue and
    are picked up by the next worker (or cancelled explicitly).

Nothing here runs hardware.  Results are always parsed from the artifacts/log of THIS job
(freshness is checked against the job start timestamp); PASS is never hard-coded.
"""
from __future__ import annotations

import argparse
import ctypes
import datetime
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import threading
import time
import traceback
import uuid
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

TOOLS_DIR = Path(__file__).resolve().parent
SOC_DIR = TOOLS_DIR.parent                       # hw/soc
PROJ_DIR = SOC_DIR.parent                        # sgm_4_path_dsh
COCOTB_DIR = SOC_DIR / "sim" / "cocotb"
CAM_TB_DIR = SOC_DIR / "sim" / "cam_tb"
DEFAULT_JOBS_DIR = SOC_DIR / "build" / "regress_jobs"

TERMINAL = ("passed", "failed", "error", "cancelled", "timeout")
NON_TERMINAL = ("queued", "running")
FRESH_TOL_S = 3.0          # mtime tolerance when deciding "was this artifact written by this job"
DEFAULT_SEED = 20261222
DEFAULT_TIMEOUTS = {"p1": 1800.0, "p1_dir": 600.0, "p0_smoke": 300.0, "rtlcheck": 300.0,
                    "selftest": 300.0, "cam_tb": 600.0}
DEFAULT_CAM_TBS = ["tb_sccb", "tb_ov5640_init", "tb_dvp_capture", "tb_cam_dma", "tb_frame_mgr",
                   "tb_rect_engine", "tb_pseudo_writer", "tb_display", "tb_lut_loader"]

# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------


def _utc_now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _read_text(path: Any, max_bytes: Optional[int] = None) -> str:
    try:
        data = Path(path).read_bytes()
    except OSError:
        return ""
    if max_bytes is not None and max_bytes > 0 and len(data) > max_bytes:
        data = data[-max_bytes:]
    return data.decode("utf-8", errors="replace")


def _int_or_none(v: Any) -> Optional[int]:
    if v is None:
        return None
    try:
        return int(float(str(v).strip()))
    except (TypeError, ValueError):
        return None


def _float_or_none(v: Any) -> Optional[float]:
    if v is None:
        return None
    try:
        return float(str(v).strip())
    except (TypeError, ValueError):
        return None


def wsl_path(p: Path) -> str:
    """Windows absolute path -> WSL /mnt/<drive>/... path."""
    s = str(Path(p).resolve())
    m = re.match(r"^([A-Za-z]):[\\/](.*)$", s)
    if not m:
        return s.replace("\\", "/")
    return "/mnt/%s/%s" % (m.group(1).lower(), m.group(2).replace("\\", "/"))


def sh_quote(s: str) -> str:
    return "'" + str(s).replace("'", "'\\''") + "'"


def _resolve_jobs_dir(arg: Optional[str]) -> Path:
    raw = arg or os.environ.get("REGRESSCTL_JOBS_DIR") or str(DEFAULT_JOBS_DIR)
    return Path(raw).expanduser().resolve()


def _is_fresh(path: Any, started_epoch: Optional[float]) -> bool:
    if started_epoch is None:
        return False
    try:
        return Path(path).stat().st_mtime >= float(started_epoch) - FRESH_TOL_S
    except OSError:
        return False


# ---------------------------------------------------------------------------
# suite discovery
# ---------------------------------------------------------------------------

def discover_p1_dirs() -> List[str]:
    try:
        return sorted(d.name for d in COCOTB_DIR.iterdir() if d.is_dir() and d.name.startswith("p1_"))
    except OSError:
        return []


def read_p1_tests() -> List[Tuple[Optional[str], str]]:
    """[(P1-id, dir)] from lib/run_p1.py; falls back to the p1_* dirs (id=None)."""
    pairs: List[Tuple[Optional[str], str]] = []
    txt = _read_text(COCOTB_DIR / "lib" / "run_p1.py")
    for m in re.finditer(r'\(\s*["\'](P\d+-\d+)["\']\s*,\s*["\'](p1_[A-Za-z0-9_]+)["\']\s*\)', txt):
        if (m.group(1), m.group(2)) not in pairs:
            pairs.append((m.group(1), m.group(2)))
    if pairs:
        return pairs
    return [(None, d) for d in discover_p1_dirs()]


def read_cam_tbs() -> List[str]:
    txt = _read_text(CAM_TB_DIR / "run_all.sh")
    names = re.findall(r"=====\s+(tb_[A-Za-z0-9_]+)\s+=====", txt)
    seen: List[str] = []
    for n in names:
        if n not in seen:
            seen.append(n)
    return seen or list(DEFAULT_CAM_TBS)


def discover_suites() -> dict:
    pairs = read_p1_tests()
    tbs = read_cam_tbs()
    suites: List[dict] = []
    suites.append({
        "name": "p1", "kind": "cocotb", "type": "suite",
        "description": "all %d P1 cocotb tests via lib/run_p1.py --seed N (make p1)" % len(pairs),
        "tests": [{"name": i or d, "dir": d} for i, d in pairs],
        "default_timeout_s": DEFAULT_TIMEOUTS["p1"],
    })
    for i, d in pairs:
        suites.append({
            "name": d, "kind": "cocotb", "type": "p1_dir", "dir": d, "test_id": i,
            "description": "single P1 cocotb dir %s (run.py --seed N)" % d,
            "available": (COCOTB_DIR / d / "run.py").is_file(),
            "default_timeout_s": DEFAULT_TIMEOUTS["p1_dir"],
        })
    suites.append({
        "name": "p1_dir", "kind": "cocotb", "type": "selector", "requires_dir": True,
        "description": "single P1 dir selected with --dir DIR (e.g. --suite p1_dir --dir p1_display)",
        "default_timeout_s": DEFAULT_TIMEOUTS["p1_dir"],
    })
    if (COCOTB_DIR / "p0_smoke" / "run.py").is_file():
        suites.append({"name": "p0_smoke", "kind": "cocotb", "type": "suite",
                       "description": "cocotb environment smoke (p0_smoke/run.py)",
                       "default_timeout_s": DEFAULT_TIMEOUTS["p0_smoke"]})
    if (COCOTB_DIR / "lib" / "rtl_checks" / "run_rtl_check.py").is_file():
        suites.append({"name": "rtlcheck", "kind": "cocotb", "type": "suite",
                       "description": "reference models vs real RTL (lib/rtl_checks/run_rtl_check.py)",
                       "default_timeout_s": DEFAULT_TIMEOUTS["rtlcheck"]})
    if (COCOTB_DIR / "lib" / "selftest.py").is_file():
        suites.append({"name": "selftest", "kind": "cocotb", "type": "suite",
                       "description": "pure-Python cocotb lib self-test (lib/selftest.py)",
                       "default_timeout_s": DEFAULT_TIMEOUTS["selftest"]})
    suites.append({
        "name": "cam_tb", "kind": "iverilog", "type": "suite",
        "description": "%d Icarus Verilog camera-path testbenches (cam_tb/run_all.sh)" % len(tbs),
        "tests": [{"name": t} for t in tbs],
        "default_timeout_s": DEFAULT_TIMEOUTS["cam_tb"],
    })
    return {"cocotb_dir": str(COCOTB_DIR), "cam_tb_dir": str(CAM_TB_DIR), "suites": suites}


# ---------------------------------------------------------------------------
# single-instance worker lock (named mutex on Windows, flock elsewhere)
# ---------------------------------------------------------------------------

class WorkerLock:
    """Per-jobs-dir single-instance lock.  On Windows this is a named kernel mutex, so
    waiting for the worker to finish is a blocking WaitForSingleObject (event driven)."""

    def __init__(self, jobs_dir: Any):
        self.jobs_dir = Path(jobs_dir)
        self.jobs_dir.mkdir(parents=True, exist_ok=True)
        self._owned = False
        self._win = None
        self._fd = None
        self._k = None
        self._fcntl = None
        if os.name == "nt":
            import ctypes.wintypes as wt
            k = ctypes.WinDLL("kernel32", use_last_error=True)
            k.CreateMutexW.argtypes = [ctypes.c_void_p, wt.BOOL, wt.LPCWSTR]
            k.CreateMutexW.restype = wt.HANDLE
            k.WaitForSingleObject.argtypes = [wt.HANDLE, wt.DWORD]
            k.WaitForSingleObject.restype = wt.DWORD
            k.ReleaseMutex.argtypes = [wt.HANDLE]
            k.ReleaseMutex.restype = wt.BOOL
            k.CloseHandle.argtypes = [wt.HANDLE]
            k.CloseHandle.restype = wt.BOOL
            self._k = k
            key = os.path.normcase(os.path.abspath(str(self.jobs_dir)))
            name = "Local\\regressctl-" + hashlib.sha1(key.encode("utf-8")).hexdigest()[:24]
            h = k.CreateMutexW(None, False, name)
            if not h:
                raise OSError("CreateMutexW failed: err=%d" % ctypes.get_last_error())
            self._win = h
        else:
            import fcntl
            self._fcntl = fcntl
            self._fd = open(str(self.jobs_dir / "worker.lock"), "a+b")

    def try_acquire(self) -> bool:
        return self.acquire(0.0)

    def acquire(self, timeout: Optional[float] = None) -> bool:
        """timeout None = block until acquired; 0 = non-blocking; else seconds."""
        if self._owned:
            return True
        if os.name == "nt":
            INFINITE = 0xFFFFFFFF
            ms = INFINITE if timeout is None else int(max(0.0, float(timeout)) * 1000.0)
            res = self._k.WaitForSingleObject(self._win, ms)
            if res in (0, 0x80):          # WAIT_OBJECT_0 / WAIT_ABANDONED
                self._owned = True
                return True
            return False
        fcntl = self._fcntl
        if timeout is None:
            fcntl.flock(self._fd.fileno(), fcntl.LOCK_EX)
            self._owned = True
            return True
        state = {"abandoned": False}
        sl = threading.Lock()
        ev = threading.Event()
        fd = self._fd

        def bg() -> None:
            fcntl.flock(fd.fileno(), fcntl.LOCK_EX)
            with sl:
                if state["abandoned"]:
                    fcntl.flock(fd.fileno(), fcntl.LOCK_UN)
                else:
                    ev.set()

        threading.Thread(target=bg, daemon=True).start()
        if ev.wait(max(0.0, float(timeout))):
            self._owned = True
            return True
        with sl:
            if ev.is_set():
                self._owned = True
                return True
            state["abandoned"] = True
        return False

    def release(self) -> None:
        if not self._owned:
            return
        self._owned = False
        try:
            if os.name == "nt":
                self._k.ReleaseMutex(self._win)
            else:
                self._fcntl.flock(self._fd.fileno(), self._fcntl.LOCK_UN)
        except Exception:
            pass

    def close(self) -> None:
        try:
            self.release()
        finally:
            try:
                if os.name == "nt" and self._win:
                    self._k.CloseHandle(self._win)
                    self._win = None
                elif self._fd is not None:
                    self._fd.close()
                    self._fd = None
            except Exception:
                pass


# ---------------------------------------------------------------------------
# job persistence
# ---------------------------------------------------------------------------

SNAP_KEYS = ("job_id", "kind", "suite", "dir", "seed", "status", "stage", "created_at",
             "started_at", "ended_at", "exit_code", "wall_s", "timeout_s", "log_path",
             "error", "cancel_requested")


def _snapshot(job: dict) -> dict:
    out = {k: job.get(k) for k in SNAP_KEYS}
    out["terminal"] = job.get("status") in TERMINAL
    return out


def _write_job(job: dict) -> None:
    jp = Path(job["log_path"]).parent / "job.json"
    tmp = jp.with_name("job.json.tmp")
    data = json.dumps(job, ensure_ascii=False, indent=1)
    tmp.write_text(data, encoding="utf-8")
    last: Optional[Exception] = None
    for _ in range(30):
        try:
            os.replace(str(tmp), str(jp))
            return
        except PermissionError as exc:   # Windows: reader has the file open momentarily
            last = exc
            time.sleep(0.02)
    if last is not None:
        raise last


def _read_job_file(path: Path) -> Optional[dict]:
    for _ in range(3):
        try:
            j = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(j, dict) and "job_id" in j:
                return j
            return None
        except (OSError, ValueError):
            time.sleep(0.02)
    return None


def _read_job(jobs_dir: Any, jid: str) -> Optional[dict]:
    return _read_job_file(Path(jobs_dir) / str(jid) / "job.json")


def _list_jobs_raw(jobs_dir: Any) -> List[dict]:
    out: List[dict] = []
    try:
        entries = list(Path(jobs_dir).iterdir())
    except OSError:
        return out
    for d in entries:
        if not d.is_dir():
            continue
        jp = d / "job.json"
        if jp.is_file():
            j = _read_job_file(jp)
            if j is not None:
                out.append(j)
    return out


def new_job_id(jobs_dir: Any) -> str:
    for _ in range(50):
        jid = time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:6]
        if not (Path(jobs_dir) / jid).exists():
            return jid
    raise RuntimeError("cannot allocate a unique job id")


def submit_job(jobs_dir: Any, *, kind: str, suite: str, command: List[str],
               cwd: Optional[str] = None, timeout_s: float = 600.0, dir: Optional[str] = None,
               seed: Optional[int] = None, wsl: bool = False,
               description: Optional[str] = None, job_id: Optional[str] = None,
               script: Optional[str] = None, kill_script: Optional[str] = None) -> dict:
    """Persist a queued job (does not start a worker)."""
    jobs_dir = Path(jobs_dir)
    jobs_dir.mkdir(parents=True, exist_ok=True)
    jid = job_id or new_job_id(jobs_dir)
    jd = jobs_dir / jid
    jd.mkdir(parents=True, exist_ok=False)
    if script is not None:
        with open(str(jd / "job.sh"), "w", encoding="utf-8", newline="\n") as fh:
            fh.write(script)
    if kill_script is not None:
        with open(str(jd / "kill.sh"), "w", encoding="utf-8", newline="\n") as fh:
            fh.write(kill_script)
    job = {
        "job_id": jid, "kind": kind, "suite": suite, "dir": dir, "seed": seed,
        "status": "queued", "stage": "queued", "created_at": _utc_now(),
        "created_epoch": time.time(), "started_at": None, "started_epoch": None,
        "ended_at": None, "timeout_s": float(timeout_s), "exit_code": None, "wall_s": None,
        "log_path": str(jd / "run.log"), "command": [str(c) for c in command],
        "cwd": cwd, "wsl": bool(wsl), "pid": None, "error": None,
        "cancel_requested": False, "description": description,
    }
    _write_job(job)
    return job


def recover_running_jobs(jobs_dir: Any) -> List[str]:
    """Non-terminal recovery: `running` jobs without a live worker -> error/interrupted.
    `queued` jobs are the persistent queue and are left for the next worker."""
    recovered: List[str] = []
    now = time.time()
    for job in _list_jobs_raw(jobs_dir):
        if job.get("status") == "running":
            started = job.get("started_epoch")
            job["status"] = "error"
            job["stage"] = "interrupted"
            job["ended_at"] = _utc_now()
            job["pid"] = None
            if started:
                try:
                    job["wall_s"] = round(now - float(started), 2)
                except (TypeError, ValueError):
                    pass
            job["error"] = ("regressctl worker was interrupted/restarted while this job was running "
                            "(stale job.json recovered on load)")
            try:
                _write_job(job)
            except Exception:
                pass
            recovered.append(str(job.get("job_id")))
    return recovered


def maybe_recover_without_worker(jobs_dir: Any) -> None:
    """Read-only commands: if no worker owns the lock, running jobs are stale -> error/interrupted."""
    lock = WorkerLock(jobs_dir)
    try:
        if lock.try_acquire():
            try:
                recover_running_jobs(jobs_dir)
            finally:
                lock.release()
    finally:
        lock.close()


def pick_next_queued(jobs_dir: Any) -> Optional[str]:
    q = [j for j in _list_jobs_raw(jobs_dir) if j.get("status") == "queued"]
    if not q:
        return None
    q.sort(key=lambda j: (float(j.get("created_epoch") or 0.0), str(j.get("job_id") or "")))
    return str(q[0]["job_id"])


# ---------------------------------------------------------------------------
# process tree termination
# ---------------------------------------------------------------------------

def _taskkill_tree(pid: int) -> None:
    if os.name == "nt":
        flags = 0x08000000  # CREATE_NO_WINDOW
        try:
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(int(pid))],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=20, creationflags=flags)
        except Exception:
            pass
    else:
        try:
            os.kill(int(pid), 9)
        except Exception:
            pass


def _wsl_kill_pgid(jobs_dir: Any, jid: str, timeout: float = 30.0) -> None:
    """Kill the WSL-side process group of a job (via its generated kill.sh script file).

    The script is a FILE passed to `bash <path>`: `$...` variables inside a `bash -c` argument
    sent through wsl.exe from Windows get expanded before bash sees them (observed on this host),
    so anything using `$?`/`$p` must live in a script file."""
    if os.name != "nt":
        return
    kill_sh = Path(jobs_dir) / jid / "kill.sh"
    if not kill_sh.is_file():
        return
    try:
        subprocess.run(["wsl.exe", "-d", "Ubuntu", "--", "bash", wsl_path(kill_sh)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       timeout=timeout, creationflags=0x08000000)
    except Exception:
        pass


def _kill_process_tree(jobs_dir: Any, jid: str, pid: int, wsl: bool = False) -> None:
    # WSL-side process group first (while the distro is still up), then the Windows tree.
    if wsl:
        _wsl_kill_pgid(jobs_dir, jid)
    _taskkill_tree(pid)


# ---------------------------------------------------------------------------
# worker
# ---------------------------------------------------------------------------

def _finalize(jobs_dir: Path, jid: str, job: dict, t0: float, rc: Optional[int],
              timed_out: bool, cancel_seen: bool, launch_error: Optional[str]) -> None:
    jd = jobs_dir / jid
    cancel_path = jd / "cancel.request"
    disk = _read_job(jobs_dir, jid) or {}
    cancel_any = bool(cancel_seen or cancel_path.exists() or disk.get("cancel_requested")
                      or disk.get("status") == "cancelled")
    timeout_s = float(job.get("timeout_s") or 600.0)
    if launch_error is not None:
        status, stage, err = "error", "launch_error", launch_error
    elif timed_out:
        status, stage, err = "timeout", "timeout", "job exceeded timeout_s=%gs" % timeout_s
    elif cancel_any:
        status, stage, err = "cancelled", "cancelled", None
    elif rc == 0:
        status, stage, err = "passed", "done", None
    else:
        status, stage, err = "failed", "failed", "command exited with rc=%r" % (rc,)
    job.update(status=status, stage=stage, exit_code=rc, wall_s=round(time.time() - t0, 2),
               ended_at=_utc_now(), error=err, pid=None, cancel_requested=cancel_any)
    _write_job(job)
    try:
        cancel_path.unlink()
    except OSError:
        pass


def execute_job(jobs_dir: Any, jid: str) -> None:
    """Run one queued job synchronously (caller must own the worker lock)."""
    jobs_dir = Path(jobs_dir)
    jd = jobs_dir / jid
    job = _read_job(jobs_dir, jid)
    if job is None or job.get("status") != "queued":
        return
    cancel_path = jd / "cancel.request"
    if cancel_path.exists():
        job.update(status="cancelled", stage="cancelled", ended_at=_utc_now(),
                   cancel_requested=True)
        _write_job(job)
        try:
            cancel_path.unlink()
        except OSError:
            pass
        return
    t0 = time.time()
    job.update(status="running", stage="running", started_at=_utc_now(), started_epoch=t0,
               exit_code=None, wall_s=None, error=None, pid=None)
    _write_job(job)
    log_path = Path(job.get("log_path") or (jd / "run.log"))
    log_path.parent.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env["PYTHONIOENCODING"] = "utf-8"
    env["PYTHONUNBUFFERED"] = "1"
    cmd = [str(c) for c in job.get("command") or []]
    cwd = job.get("cwd") or None
    timeout_s = float(job.get("timeout_s") or 600.0)
    flags = 0
    if os.name == "nt":
        flags = (getattr(subprocess, "CREATE_NO_WINDOW", 0)
                 | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0))
    timed_out = False
    cancel_seen = False
    launch_error: Optional[str] = None
    rc: Optional[int] = None
    proc: Optional[subprocess.Popen] = None
    try:
        with open(str(log_path), "wb") as logf:
            proc = subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.DEVNULL, stdout=logf,
                                    stderr=subprocess.STDOUT, env=env,
                                    creationflags=flags if os.name == "nt" else 0)
            job["pid"] = proc.pid
            _write_job(job)
            deadline = t0 + timeout_s
            while True:
                try:
                    rc = proc.wait(timeout=0.5)
                    break
                except subprocess.TimeoutExpired:
                    pass
                if cancel_path.exists():
                    cancel_seen = True
                    _kill_process_tree(jobs_dir, jid, proc.pid, bool(job.get("wsl")))
                    try:
                        rc = proc.wait(timeout=20)
                    except subprocess.TimeoutExpired:
                        _taskkill_tree(proc.pid)
                        rc = proc.poll()
                    break
                if time.time() >= deadline:
                    timed_out = True
                    _kill_process_tree(jobs_dir, jid, proc.pid, bool(job.get("wsl")))
                    try:
                        rc = proc.wait(timeout=20)
                    except subprocess.TimeoutExpired:
                        _taskkill_tree(proc.pid)
                        rc = proc.poll()
                    break
    except OSError as exc:
        launch_error = "%s: %s" % (type(exc).__name__, exc)
    except Exception as exc:  # never lose the job
        launch_error = "%s: %s" % (type(exc).__name__, exc)
    _finalize(jobs_dir, jid, job, t0, rc, timed_out, cancel_seen, launch_error)


def _run_queue_until(jobs_dir: Any, target_jid: str) -> None:
    """Drain queued jobs FIFO until `target_jid` is terminal (caller owns the lock)."""
    jobs_dir = Path(jobs_dir)
    while True:
        cur = _read_job(jobs_dir, target_jid)
        if cur is None or cur.get("status") in TERMINAL:
            break
        nid = pick_next_queued(jobs_dir)
        if nid is None:
            break
        execute_job(jobs_dir, nid)


def worker_main(jobs_dir: Any) -> int:
    jobs_dir = Path(jobs_dir)
    jobs_dir.mkdir(parents=True, exist_ok=True)
    try:
        logf = open(str(jobs_dir / "_worker.log"), "a", encoding="utf-8", buffering=1)
        sys.stdout = logf
        sys.stderr = logf
    except OSError:
        pass
    try:
        print("[%s] worker start pid=%d jobs_dir=%s" % (_utc_now(), os.getpid(), jobs_dir),
              flush=True)
    except Exception:
        pass
    lock = WorkerLock(jobs_dir)
    try:
        lock.acquire(None)
        try:
            recover_running_jobs(jobs_dir)
            while True:
                jid = pick_next_queued(jobs_dir)
                if jid is None:
                    break
                try:
                    execute_job(jobs_dir, jid)
                except Exception as exc:
                    job = _read_job(jobs_dir, jid)
                    if job is not None and job.get("status") not in TERMINAL:
                        started = job.get("started_epoch")
                        job.update(status="error", stage="exception", pid=None,
                                   ended_at=_utc_now(),
                                   error="%s: %s" % (type(exc).__name__, exc),
                                   wall_s=round(time.time() - float(started), 2) if started else None)
                        try:
                            _write_job(job)
                        except Exception:
                            pass
                    print(traceback.format_exc(), flush=True)
        finally:
            lock.release()
    finally:
        lock.close()
        try:
            print("[%s] worker exit pid=%d" % (_utc_now(), os.getpid()), flush=True)
        except Exception:
            pass
    return 0


def spawn_worker(jobs_dir: Any) -> bool:
    """Spawn the detached single background worker (it blocks on the lock until it may run)."""
    jobs_dir = Path(jobs_dir)
    jobs_dir.mkdir(parents=True, exist_ok=True)
    cmd = [sys.executable, str(Path(__file__).resolve()), "_worker", "--jobs-dir", str(jobs_dir)]
    try:
        if os.name == "nt":
            DETACHED_PROCESS = 0x00000008
            CREATE_NEW_PROCESS_GROUP = 0x00000200
            subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, close_fds=True,
                             creationflags=DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP)
        else:
            subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, close_fds=True, start_new_session=True)
        return True
    except OSError:
        return False


def wait_for_job(jobs_dir: Any, jid: str, timeout: Optional[float] = None) -> dict:
    """Event-driven wait.  Returns the job dict (terminal, or still non-terminal on timeout)."""
    jobs_dir = Path(jobs_dir)
    deadline = None if timeout is None else time.time() + float(timeout)
    attempts = 0
    while True:
        cur = _read_job(jobs_dir, jid)
        if cur is None:
            raise KeyError("unknown job_id '%s'" % jid)
        if cur.get("status") in TERMINAL:
            return cur
        rem = None if deadline is None else deadline - time.time()
        if rem is not None and rem <= 0:
            return cur
        lock = WorkerLock(jobs_dir)
        try:
            if lock.try_acquire():
                try:
                    recover_running_jobs(jobs_dir)
                    cur = _read_job(jobs_dir, jid)
                    if cur is None:
                        raise KeyError("unknown job_id '%s'" % jid)
                    if cur.get("status") in TERMINAL:
                        return cur
                    if timeout is None and cur.get("status") == "queued":
                        # nobody is working: run the queue in this process until the target ends
                        _run_queue_until(jobs_dir, jid)
                        if pick_next_queued(jobs_dir) is not None:
                            spawn_worker(jobs_dir)
                        cur = _read_job(jobs_dir, jid)
                        if cur is not None and cur.get("status") in TERMINAL:
                            return cur
                finally:
                    lock.release()
                # timeout mode (or target still queued): let the detached worker do it
                spawn_worker(jobs_dir)
                time.sleep(0.05)
                rem = None if deadline is None else max(0.0, deadline - time.time())
                got = lock.acquire(rem)
                if not got:
                    return _read_job(jobs_dir, jid) or cur
                try:
                    recover_running_jobs(jobs_dir)
                    cur = _read_job(jobs_dir, jid) or cur
                finally:
                    lock.release()
                attempts += 1
                if cur.get("status") in TERMINAL:
                    return cur
                if attempts >= 5:
                    return cur
                continue
            # a worker already owns the lock: block until it releases (or timeout)
            rem = None if deadline is None else max(0.0, deadline - time.time())
            if rem is not None and rem <= 0:
                return cur
            got = lock.acquire(rem)
            if not got:
                return _read_job(jobs_dir, jid) or cur
            try:
                recover_running_jobs(jobs_dir)
                cur = _read_job(jobs_dir, jid) or cur
            finally:
                lock.release()
            if cur.get("status") in TERMINAL:
                return cur
            attempts += 1
            if attempts >= 5:
                return cur
            continue
        finally:
            lock.close()


def cancel_job(jobs_dir: Any, jid: str, wait_s: float = 20.0) -> dict:
    jobs_dir = Path(jobs_dir)
    job = _read_job(jobs_dir, jid)
    if job is None:
        raise KeyError("unknown job_id '%s'" % jid)
    if job.get("status") in TERMINAL:
        return job
    jd = jobs_dir / jid
    cancel_path = jd / "cancel.request"
    try:
        cancel_path.write_text(_utc_now() + "\n", encoding="utf-8")
    except OSError:
        pass
    cur = _read_job(jobs_dir, jid) or job
    if cur.get("status") == "queued":
        cur.update(status="cancelled", stage="cancelled", ended_at=_utc_now(),
                   cancel_requested=True, error=None)
        _write_job(cur)
        if pick_next_queued(jobs_dir) is not None:
            # make sure remaining queued jobs are not stranded
            spawn_worker(jobs_dir)
        return cur
    cur["cancel_requested"] = True
    _write_job(cur)
    killed: set = set()
    end = time.time() + float(wait_s)
    while True:
        cur = _read_job(jobs_dir, jid) or cur
        if cur.get("status") in TERMINAL:
            return cur
        if cur.get("status") == "running":
            pid = cur.get("pid")
            if pid and int(pid) not in killed:
                killed.add(int(pid))
                _kill_process_tree(jobs_dir, jid, int(pid), bool(cur.get("wsl")))
        if time.time() >= end:
            return cur
        time.sleep(0.1)


# ---------------------------------------------------------------------------
# result parsers (never hardcode PASS)
# ---------------------------------------------------------------------------

TEST_RESULT_RE = re.compile(r"^TEST_RESULT\s+(?P<id>\S+)\s+(?P<status>PASS|FAIL|MISSING)\b(?P<rest>.*)$")
KV_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=([^\s]+)")
CHECK_RE = re.compile(r"\bCHECK\s+(\S+)\s+(PASS|FAIL)\b")
RESULT_RE = re.compile(r"^RESULT\s+\[(?P<group>[^\]]+)\]\s+(?P<case>\S+?):\s+(?P<status>PASS|FAIL)\b")
DISPLAY_SUMMARY_RE = re.compile(
    r"^(?P<mod>test_\S+)\s+tests=(?P<t>\d+)\s+failures=(?P<f>\d+)\s+sim_ns=(?P<sim>\d+)\s+rc=(?P<rc>\S+)")
SUITE_RESULT_RE = re.compile(
    r"^SUITE_RESULT\s+(?P<name>\S+)\s+(?P<status>PASS|FAIL)\s+testcases=(?P<n>\d+)\s+failed=(?P<failed>\S*)")
RTLCHECK_RE = re.compile(
    r"^RTLCHECK\s+(\S+):\s+(PASS|FAIL)\s+tests=(\d+)\s+failures=(\d+)\s+errors=(\d+)")
SELFTEST_RESULT_RE = re.compile(r"^(PASS|FAIL)\s+(\S+)\s+\((\d+(?:\.\d+)?)s\)\s*$")
SELFTEST_SUMMARY_RE = re.compile(
    r"^SELFTEST SUMMARY\s+pass=(\d+)\s+fail=(\d+)\s+total=(\d+)\s+wall_s=(\d+(?:\.\d+)?)")
SELFTEST_FINAL_RE = re.compile(r"^RESULT:\s+(PASS|FAIL)\s+exit=(\d+)")


def _parse_test_result_line(line: str) -> Optional[dict]:
    m = TEST_RESULT_RE.match(line.strip())
    if not m:
        return None
    kv = dict(KV_RE.findall(m.group("rest") or ""))
    return {
        "id": m.group("id"), "status": m.group("status"), "raw": line.strip(),
        "seed": _int_or_none(kv.get("seed")), "cycles": _int_or_none(kv.get("cycles")),
        "wall_s": _float_or_none(kv.get("wall_s")), "test": kv.get("test"),
        "reason": kv.get("reason"), "rc": _int_or_none(kv.get("rc")),
        "tests": _int_or_none(kv.get("tests")), "failures": _int_or_none(kv.get("failures")),
        "errors": _int_or_none(kv.get("errors")),
    }


def parse_p1_results_text(text: str, source: str = "") -> dict:
    """Parse lib/run_p1.py aggregate output (results_cocotb_p1.txt or the job log)."""
    tests: List[dict] = []
    summary: Optional[dict] = None
    gate_line: Optional[str] = None
    header: Dict[str, Any] = {}
    warnings: List[str] = []
    for raw in text.splitlines():
        s = raw.strip()
        if not s:
            continue
        if s.startswith("# summary:"):
            kv = dict(KV_RE.findall(s))
            summary = {k: _int_or_none(kv.get(k)) for k in ("total", "pass", "fail", "missing")}
            summary["seed"] = _int_or_none(kv.get("seed"))
            summary["timestamp_utc"] = kv.get("timestamp_utc")
        elif s.startswith("# gate_p1:"):
            gate_line = s.split(":", 1)[1].strip()
        elif s.startswith("# seed:"):
            header["seed"] = _int_or_none(s.split(":", 1)[1].strip().split()[0])
        elif s.startswith("# timestamp_utc:"):
            header["timestamp_utc"] = s.split(":", 1)[1].strip()
        else:
            tr = _parse_test_result_line(s)
            if tr is not None:
                tests.append({
                    "name": tr["id"], "id": tr["id"],
                    "status": {"PASS": "passed", "FAIL": "failed", "MISSING": "missing"}.get(
                        tr["status"], tr["status"].lower()),
                    "raw_status": tr["status"], "dir": tr.get("test"), "seed": tr.get("seed"),
                    "cycles": tr.get("cycles"), "wall_s": tr.get("wall_s"),
                    "reason": tr.get("reason"),
                })
    n_pass = sum(1 for t in tests if t["status"] == "passed")
    n_fail = sum(1 for t in tests if t["status"] == "failed")
    n_miss = sum(1 for t in tests if t["status"] == "missing")
    total = len(tests)
    expected_total = len(read_p1_tests()) or 9
    computed_gate = "PASS" if (total == expected_total and n_pass == expected_total
                               and n_fail == 0 and n_miss == 0) else "FAIL"
    if summary:
        for k, v in (("total", total), ("pass", n_pass), ("fail", n_fail), ("missing", n_miss)):
            if summary.get(k) is not None and summary[k] != v:
                warnings.append("summary line %s=%s disagrees with parsed TEST_RESULT lines (%s)"
                                % (k, summary.get(k), v))
    gate = computed_gate
    if gate_line is not None:
        if gate_line != computed_gate:
            warnings.append("# gate_p1: %s disagrees with parsed results (%s)"
                            % (gate_line, computed_gate))
        gate = "PASS" if (gate_line == "PASS" and computed_gate == "PASS") else "FAIL"
    else:
        warnings.append("no '# gate_p1:' line; gate derived from TEST_RESULT lines")
    return {"source": source, "tests": tests, "total": total, "pass": n_pass, "fail": n_fail,
            "missing": n_miss, "gate": gate, "gate_line": gate_line, "summary": summary,
            "header": header, "warnings": warnings}


def parse_cam_results_text(text: str, expected: Optional[List[str]] = None) -> dict:
    """Parse cam_tb/run_all.sh console output: sections `===== tb_x =====` + `TB_X_PASS`."""
    expected = list(expected or read_cam_tbs())
    warnings: List[str] = []
    sections: Dict[str, List[str]] = {}
    order: List[str] = []
    cur: Optional[str] = None
    for raw in text.splitlines():
        m = re.match(r"^=====\s+(tb_[A-Za-z0-9_]+)\s+=====\s*$", raw.strip())
        if m:
            cur = m.group(1)
            if cur not in sections:
                sections[cur] = []
                order.append(cur)
            continue
        if cur is not None:
            sections[cur].append(raw)
    tests: List[dict] = []
    for name in expected:
        if name not in sections:
            tests.append({"name": name, "status": "missing",
                          "detail": "section not found in output"})
            continue
        lines = sections[name]
        body = "\n".join(lines)
        marker = "TB_" + name[3:].upper() + "_PASS"
        pass_line = next((ln.strip() for ln in lines if marker in ln), None)
        fail_hit = re.search(r"\bTB_[A-Z0-9_]+_FAIL\b", body)
        if pass_line is not None and fail_hit is None and "$fatal" not in body:
            tests.append({"name": name, "status": "passed", "detail": pass_line[:200],
                          "marker": marker})
        else:
            if fail_hit is not None:
                why = "fail marker: " + fail_hit.group(0)
            elif "$fatal" in body:
                why = "$fatal in output"
            else:
                why = "no %s marker in section (compile error / early exit / FAIL)" % marker
            tests.append({"name": name, "status": "failed", "detail": why, "marker": marker})
    for extra in order:
        if extra not in expected:
            warnings.append("unexpected TB section in output: %s" % extra)
    n_pass = sum(1 for t in tests if t["status"] == "passed")
    n_fail = sum(1 for t in tests if t["status"] == "failed")
    n_miss = sum(1 for t in tests if t["status"] == "missing")
    total = len(expected)
    gate = "PASS" if (total > 0 and n_pass == total and n_fail == 0 and n_miss == 0) else "FAIL"
    if not sections:
        warnings.append("no '===== tb_... =====' sections found; TB PASS markers cannot be confirmed")
    return {"tests": tests, "total": total, "pass": n_pass, "fail": n_fail, "missing": n_miss,
            "gate": gate, "warnings": warnings}


def _xml_testcases(members: List[dict]) -> Tuple[List[dict], dict, List[str]]:
    tests: List[dict] = []
    counts = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0}
    warnings: List[str] = []
    for mem in members:
        try:
            root = ET.fromstring(mem["text"])
        except Exception as exc:  # noqa: BLE001
            warnings.append("cannot parse XML %s: %s" % (mem.get("name"), exc))
            continue
        for tc in root.iter("testcase"):
            status = "passed"
            msg = ""
            for tag, st in (("failure", "failed"), ("error", "error"), ("skipped", "skipped")):
                c = tc.find(tag)
                if c is not None:
                    status = st
                    msg = (c.get("message") or (c.text or "")).strip()[:300]
                    break
            entry = {
                "name": tc.get("name") or "?", "classname": tc.get("classname"),
                "status": status, "time_s": _float_or_none(tc.get("time")),
                "message": msg or None, "source": Path(str(mem.get("name", ""))).name,
            }
            tests.append(entry)
            counts["tests"] += 1
            if status == "failed":
                counts["failures"] += 1
            elif status == "error":
                counts["errors"] += 1
            elif status == "skipped":
                counts["skipped"] += 1
    return tests, counts, warnings


def _fresh_windows_xmls(dir_path: Any, started: Optional[float], pattern: str = "results*.xml") -> List[dict]:
    out: List[dict] = []
    if started is None:
        return out
    try:
        files = sorted(Path(dir_path).glob(pattern))
    except OSError:
        return out
    for f in files:
        try:
            st = f.stat()
        except OSError:
            continue
        if st.st_mtime >= float(started) - FRESH_TOL_S and f.is_file():
            out.append({"name": str(f), "path": str(f), "mtime": st.st_mtime,
                        "text": f.read_text(encoding="utf-8", errors="replace")})
    return out


def _wsl_fetch_xml(dir_filter: Optional[str] = None, timeout: float = 40.0) -> List[Tuple[str, float, str]]:
    """Fetch results*.xml from ~/sgm_sim/p1 (single dir or all) as [(name, mtime, text)].

    Returns [] on any failure (WSL missing, no files, ...).  Best effort only: the
    run.log summaries still provide structured fallback data."""
    if os.name != "nt":
        return []
    if dir_filter:
        script = ('cd "$HOME/sgm_sim/p1/%s" 2>/dev/null || exit 0; '
                  'find sim_build -maxdepth 6 -name "results*.xml" -print0 2>/dev/null | '
                  'tar --null -T - -cf - 2>/dev/null' % dir_filter)
    else:
        script = ('cd "$HOME/sgm_sim/p1" 2>/dev/null || exit 0; '
                  'find . -maxdepth 6 -path "*/sim_build*" -name "results*.xml" -print0 2>/dev/null | '
                  'tar --null -T - -cf - 2>/dev/null')
    try:
        cp = subprocess.run(["wsl.exe", "-d", "Ubuntu", "--", "bash", "-c", script],
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=timeout,
                            creationflags=0x08000000)
    except Exception:
        return []
    data = cp.stdout
    if not data:
        return []
    out: List[Tuple[str, float, str]] = []
    try:
        tf = tarfile.open(fileobj=io.BytesIO(data), mode="r:")
        for m in tf.getmembers():
            if not m.isfile() or not re.search(r"results[^/]*\.xml$", m.name):
                continue
            fh = tf.extractfile(m)
            if fh is None:
                continue
            out.append((m.name, float(m.mtime), fh.read().decode("utf-8", errors="replace")))
    except Exception:
        return []
    return out


def _wsl_fresh_xmls(dirname: str, started: Optional[float]) -> List[dict]:
    out: List[dict] = []
    if started is None:
        return out
    for name, mtime, text in _wsl_fetch_xml(dirname):
        if mtime >= float(started) - FRESH_TOL_S:
            out.append({"name": "wsl:" + name,
                        "path": "wsl:~/sgm_sim/p1/%s/%s" % (dirname, name),
                        "mtime": mtime, "text": text})
    return out


def _parse_cocotb_log(text: str) -> dict:
    """Extract TEST_RESULT / CHECK lines and per-test summary lines from a cocotb run.log."""
    info: Dict[str, Any] = {
        "test_result": None,
        "checks": {"pass": 0, "fail": 0, "failed": []},
        "log_tests": [], "log_tests_kind": None, "warnings": [],
    }
    result_entries: List[dict] = []
    summary_entries: List[dict] = []
    suite_entries: List[dict] = []
    lines = text.splitlines()
    for raw in lines:
        s = raw.strip()
        tr = _parse_test_result_line(s)
        if tr is not None:
            info["test_result"] = tr
            continue
        if "CHECK " in raw:
            for m in CHECK_RE.finditer(raw):
                if m.group(2) == "PASS":
                    info["checks"]["pass"] += 1
                else:
                    info["checks"]["fail"] += 1
                    if len(info["checks"]["failed"]) < 25:
                        info["checks"]["failed"].append(m.group(1))
        m = RESULT_RE.match(s)
        if m:
            result_entries.append({"name": m.group("case"), "suite": m.group("group"),
                                   "status": "passed" if m.group("status") == "PASS" else "failed"})
            continue
        m = DISPLAY_SUMMARY_RE.match(s)
        if m:
            t = int(m.group("t")); f = int(m.group("f"))
            summary_entries.append({
                "name": m.group("mod"),
                "status": "passed" if (t > 0 and f == 0 and m.group("rc") == "0") else "failed",
                "testcases": t, "failures": f, "sim_ns": int(m.group("sim")),
                "rc": _int_or_none(m.group("rc")),
            })
            continue
        m = SUITE_RESULT_RE.match(s)
        if m:
            suite_entries.append({
                "name": m.group("name"),
                "status": "passed" if m.group("status") == "PASS" else "failed",
                "testcases": int(m.group("n")), "failed": m.group("failed"),
            })
    if result_entries:
        info["log_tests_kind"] = "result"
        info["log_tests"] = result_entries
    elif summary_entries:
        info["log_tests_kind"] = "summary"
        info["log_tests"] = summary_entries
    elif suite_entries:
        info["log_tests_kind"] = "suite_result"
        info["log_tests"] = suite_entries
    return info


def compute_result(job: dict) -> dict:
    """Parse this job's artifacts into a structured result dict (PASS is derived, not assumed)."""
    kind = job.get("kind") or "unknown"
    suite = job.get("suite") or ""
    started = job.get("started_epoch")
    status = job.get("status")
    exit_code = job.get("exit_code")
    log_path = job.get("log_path") or ""
    warnings: List[str] = []
    result_paths: List[str] = []
    extra: Dict[str, Any] = {}

    def finish(tests, total, npass, nfail, nmiss, nerr, nskip, gate, passed):
        out = {
            "job_id": job.get("job_id"), "kind": kind, "suite": suite, "dir": job.get("dir"),
            "seed": job.get("seed"), "status": status, "exit_code": exit_code,
            "wall_s": job.get("wall_s"), "timed_out": status == "timeout",
            "tests": tests, "total": total, "pass": npass, "fail": nfail, "missing": nmiss,
            "errors": nerr, "skipped": nskip, "gate": gate, "passed": bool(passed),
            "log_path": log_path, "result_paths": result_paths, "warnings": warnings,
        }
        out.update(extra)
        return out

    # ---- cocotb P1 full suite -------------------------------------------------
    if kind == "cocotb" and suite == "p1":
        res_path = COCOTB_DIR / "results_cocotb_p1.txt"
        fresh = started is not None and _is_fresh(res_path, started)
        if started is None:
            warnings.append("job has not run yet (no start timestamp); no results parsed")
            return finish([], 0, 0, 0, 0, 0, 0, "UNKNOWN", False)
        if fresh:
            parsed = parse_p1_results_text(_read_text(res_path), source=str(res_path))
            result_paths.append(str(res_path))
            extra["source"] = "results_cocotb_p1.txt"
        else:
            parsed = parse_p1_results_text(_read_text(log_path), source=log_path)
            result_paths.append(log_path)
            extra["source"] = "run.log"
            warnings.append("results_cocotb_p1.txt missing or not updated by this job (stale); "
                            "parsed TEST_RESULT lines from run.log instead")
        tests = parsed["tests"]
        warnings.extend(parsed["warnings"])
        extra["summary"] = parsed.get("summary")
        total = parsed["total"]; npass = parsed["pass"]; nfail = parsed["fail"]; nmiss = parsed["missing"]
        dirs = [d for _, d in read_p1_tests()] or discover_p1_dirs()
        expected_total = len(dirs) or 9
        # results.xml (per-dir cocotb XMLs) aggregate, if fresh ones are present
        members: List[dict] = []
        for d in dirs:
            members.extend(_fresh_windows_xmls(COCOTB_DIR / d, started))
        for name, mtime, text in _wsl_fetch_xml(None):
            if mtime < float(started) - FRESH_TOL_S:
                continue
            parts = name.replace("\\", "/").split("/")
            if any(d in parts for d in dirs):
                members.append({"name": "wsl:" + name, "path": None, "mtime": mtime, "text": text})
        xtests, xc, xw = _xml_testcases(members)
        warnings.extend(xw)
        if members:
            extra["xml"] = {"files": len(members), "tests": xc["tests"], "failures": xc["failures"],
                            "errors": xc["errors"], "skipped": xc["skipped"],
                            "failed": [t["name"] for t in xtests if t["status"] != "passed"]}
            if xc["failures"] or xc["errors"] or xc["skipped"]:
                warnings.append("results.xml reports failures/errors/skipped: failures=%d errors=%d skipped=%d"
                                % (xc["failures"], xc["errors"], xc["skipped"]))
        gate = parsed["gate"]
        if gate == "PASS" and total != expected_total:
            gate = "FAIL"
            warnings.append("gate PASS but total=%d (expected %d)" % (total, expected_total))
        passed = bool(fresh and gate == "PASS" and exit_code == 0 and nfail == 0 and nmiss == 0
                      and total == expected_total)
        if gate == "PASS" and exit_code not in (0, None):
            warnings.append("parsed gate PASS but job exit_code=%r; passed=False" % (exit_code,))
        if gate == "PASS" and exit_code == 0 and not passed and fresh:
            warnings.append("gate PASS but counts mismatch (total=%d expected=%d fail=%d missing=%d); passed=False"
                            % (total, expected_total, nfail, nmiss))
        return finish(tests, total, npass, nfail, nmiss, xc["errors"], xc["skipped"], gate, passed)

    # ---- cocotb single dir (p1_* / p0_smoke) ---------------------------------
    if kind == "cocotb" and (suite == "p1_dir" or suite.startswith("p1_") or suite == "p0_smoke"):
        if suite == "p0_smoke":
            dirname = "p0_smoke"; wsl_name = None; dir_path = COCOTB_DIR / "p0_smoke"
        else:
            dirname = job.get("dir") or suite
            wsl_name = dirname if dirname.startswith("p1_") else None
            dir_path = COCOTB_DIR / dirname
            extra["dir"] = dirname
        linfo = _parse_cocotb_log(_read_text(log_path))
        # some runners (p1_display) redirect their verbose output to <dir>/run.log and only
        # print TEST_RESULT to stdout; read that fresh suite log too for CHECK lines / summary.
        suite_log = dir_path / "run.log"
        try:
            same_log = suite_log.exists() and Path(log_path).exists() and \
                os.path.normcase(str(suite_log.resolve())) == os.path.normcase(str(Path(log_path).resolve()))
        except OSError:
            same_log = False
        if started is not None and not same_log and _is_fresh(suite_log, started):
            sinfo = _parse_cocotb_log(_read_text(suite_log))
            if sinfo["checks"]["pass"] or sinfo["checks"]["fail"]:
                linfo["checks"] = sinfo["checks"]
            if linfo["test_result"] is None and sinfo["test_result"] is not None:
                linfo["test_result"] = sinfo["test_result"]
            if not linfo["log_tests"] and sinfo["log_tests"]:
                linfo["log_tests"] = sinfo["log_tests"]
                linfo["log_tests_kind"] = sinfo["log_tests_kind"]
            extra["suite_log"] = str(suite_log)
        extra["checks"] = linfo["checks"]
        extra["test_result"] = linfo["test_result"]
        members = []
        if started is not None:
            members.extend(_fresh_windows_xmls(dir_path, started))
            if wsl_name:
                members.extend(_wsl_fresh_xmls(wsl_name, started))
        xtests, xc, xw = _xml_testcases(members)
        warnings.extend(xw)
        tr = linfo["test_result"]
        tr_ok = tr is not None and tr["status"] == "PASS"
        if xtests:
            tests = xtests
            total = len(tests)
            npass = sum(1 for t in tests if t["status"] == "passed")
            nfail = sum(1 for t in tests if t["status"] == "failed")
            nerr = sum(1 for t in tests if t["status"] == "error")
            nskip = sum(1 for t in tests if t["status"] == "skipped")
            nmiss = 0
            structured = True
            src = "results_xml"
            for m in members:
                if m.get("path"):
                    result_paths.append(m["path"])
            if not result_paths:
                result_paths.append(log_path)
        elif linfo["log_tests"]:
            tests = linfo["log_tests"]
            total = npass = nfail = nerr = nskip = nmiss = 0
            for t in tests:
                w = int(t.get("testcases") or 1)
                total += w
                if t["status"] == "passed":
                    npass += w
                elif t["status"] == "failed":
                    nfail += w
                elif t["status"] == "error":
                    nerr += w
                elif t["status"] == "skipped":
                    nskip += w
            structured = True
            src = "run.log:" + str(linfo["log_tests_kind"])
            result_paths.append(log_path)
        else:
            structured = False
            src = "exit_code+lines"
            if tr is not None:
                tests = [{"name": tr.get("id"),
                          "status": {"PASS": "passed", "FAIL": "failed", "MISSING": "missing"}.get(
                              tr["status"], tr["status"].lower()),
                          "detail": "TEST_RESULT line only"}]
                total = 1
                npass = 1 if tr["status"] == "PASS" else 0
                nfail = 1 if tr["status"] == "FAIL" else 0
                nmiss = 0
            else:
                tests = []
                total = npass = nfail = nmiss = 0
            nerr = nskip = 0
            result_paths.append(log_path)
            if started is not None:
                warnings.append("no structured per-test results (results.xml or run.log summary) "
                                "found; fell back to exit code + TEST_RESULT line")
        extra["source"] = src
        checks_fail = linfo["checks"]["fail"]
        structured_ok = bool(structured and total > 0 and nfail == 0 and nerr == 0
                             and nskip == 0 and nmiss == 0)
        if not structured:
            structured_ok = bool(tr_ok and nfail == 0)
        if tr is None:
            warnings.append("no TEST_RESULT line found in run.log")
        elif not tr_ok and started is not None:
            warnings.append("TEST_RESULT line reports %s" % tr["status"])
        if checks_fail:
            warnings.append("%d CHECK ... FAIL line(s) in run.log: %s"
                            % (checks_fail, ", ".join(linfo["checks"]["failed"][:10])))
        gate = "PASS" if (structured_ok and tr_ok and checks_fail == 0 and nfail == 0
                          and nerr == 0 and nskip == 0) else "FAIL"
        if started is None:
            gate = "UNKNOWN"
            warnings.append("job has not run yet (no start timestamp)")
        passed = bool(started is not None and exit_code == 0 and gate == "PASS"
                      and structured_ok and tr_ok and checks_fail == 0)
        if started is not None and gate == "PASS" and exit_code != 0:
            warnings.append("parsed results look PASS but job exit_code=%r; passed=False" % (exit_code,))
        if started is not None and exit_code == 0 and gate != "PASS":
            warnings.append("job exit_code=0 but parsed results do not confirm PASS (gate=%s); passed=False" % gate)
        return finish(tests, total, npass, nfail, nmiss, nerr, nskip, gate, passed)

    # ---- rtlcheck --------------------------------------------------------------
    if kind == "cocotb" and suite == "rtlcheck":
        rdir = COCOTB_DIR / "lib" / "rtl_checks"
        text = _read_text(log_path)
        tr = None
        checks: List[dict] = []
        for raw in text.splitlines():
            s = raw.strip()
            t = _parse_test_result_line(s)
            if t is not None:
                tr = t
                continue
            m = RTLCHECK_RE.match(s)
            if m:
                checks.append({"name": m.group(1),
                               "status": "passed" if m.group(2) == "PASS" else "failed",
                               "testcases": int(m.group(3)), "failures": int(m.group(4)),
                               "errors": int(m.group(5))})
        extra["test_result"] = tr
        extra["checks"] = checks
        members = _fresh_windows_xmls(rdir, started) if started is not None else []
        xtests, xc, xw = _xml_testcases(members)
        warnings.extend(xw)
        if xtests:
            tests = xtests
            total = len(tests)
            npass = sum(1 for t in tests if t["status"] == "passed")
            nfail = sum(1 for t in tests if t["status"] == "failed")
            nerr = sum(1 for t in tests if t["status"] == "error")
            nskip = sum(1 for t in tests if t["status"] == "skipped")
            nmiss = 0
            structured = True
            src = "results_xml"
            result_paths.extend(m["path"] for m in members if m.get("path"))
        elif checks:
            tests = checks
            total = sum(c["testcases"] for c in checks)
            npass = sum(c["testcases"] for c in checks if c["status"] == "passed")
            nfail = sum(c["testcases"] for c in checks if c["status"] == "failed")
            nerr = nskip = nmiss = 0
            structured = True
            src = "run.log:RTLCHECK lines"
            result_paths.append(log_path)
        else:
            tests = []
            total = npass = nfail = nerr = nskip = nmiss = 0
            structured = False
            src = "exit_code+lines"
            result_paths.append(log_path)
            if started is not None:
                warnings.append("no structured rtlcheck results (results_*.xml / RTLCHECK lines) "
                                "found; fell back to exit code + TEST_RESULT line")
        extra["source"] = src
        tr_ok = tr is not None and tr["status"] == "PASS"
        structured_ok = bool(structured and total > 0 and nfail == 0 and nerr == 0
                             and nskip == 0 and nmiss == 0)
        if not structured:
            structured_ok = bool(tr_ok and nfail == 0)
        if tr is None:
            warnings.append("no TEST_RESULT line found in run.log")
        gate = "PASS" if (structured_ok and tr_ok) else "FAIL"
        if started is None:
            gate = "UNKNOWN"
            warnings.append("job has not run yet (no start timestamp)")
        passed = bool(started is not None and exit_code == 0 and gate == "PASS")
        if started is not None and gate == "PASS" and exit_code != 0:
            warnings.append("parsed results look PASS but job exit_code=%r; passed=False" % (exit_code,))
        if started is not None and exit_code == 0 and gate != "PASS":
            warnings.append("job exit_code=0 but parsed results do not confirm PASS (gate=%s); passed=False" % gate)
        return finish(tests, total, npass, nfail, nmiss, nerr, nskip, gate, passed)

    # ---- selftest ----------------------------------------------------------------
    if kind == "cocotb" and suite == "selftest":
        text = _read_text(log_path)
        tests: List[dict] = []
        summary = None
        final = None
        for raw in text.splitlines():
            s = raw.strip()
            m = SELFTEST_RESULT_RE.match(s)
            if m:
                tests.append({"name": m.group(2),
                              "status": "passed" if m.group(1) == "PASS" else "failed",
                              "time_s": float(m.group(3))})
                continue
            m = SELFTEST_SUMMARY_RE.match(s)
            if m:
                summary = {"pass": int(m.group(1)), "fail": int(m.group(2)),
                           "total": int(m.group(3)), "wall_s": float(m.group(4))}
                continue
            m = SELFTEST_FINAL_RE.match(s)
            if m:
                final = {"result": m.group(1), "exit": int(m.group(2))}
        extra["summary"] = summary
        extra["final"] = final
        extra["source"] = "run.log"
        result_paths.append(log_path)
        if summary is not None:
            total = summary["total"]; npass = summary["pass"]; nfail = summary["fail"]
        else:
            total = len(tests)
            npass = sum(1 for t in tests if t["status"] == "passed")
            nfail = sum(1 for t in tests if t["status"] == "failed")
            warnings.append("no SELFTEST SUMMARY line; derived counts from PASS/FAIL lines only")
        nerr = nskip = nmiss = 0
        structured = bool(summary is not None or tests)
        if not structured:
            warnings.append("no selftest PASS/FAIL lines found in run.log")
        final_ok = final is not None and final.get("result") == "PASS"
        if final is None:
            warnings.append("no 'RESULT: PASS|FAIL exit=N' line found")
        elif not final_ok:
            warnings.append("RESULT line reports FAIL")
        gate = "PASS" if (structured and total > 0 and nfail == 0 and npass == total and npass > 0
                          and (final is None or final_ok)) else "FAIL"
        if started is None:
            gate = "UNKNOWN"
            warnings.append("job has not run yet (no start timestamp)")
        passed = bool(started is not None and exit_code == 0 and final_ok and gate == "PASS")
        if started is not None and gate == "PASS" and exit_code != 0:
            warnings.append("parsed results look PASS but job exit_code=%r; passed=False" % (exit_code,))
        if started is not None and exit_code == 0 and gate != "PASS":
            warnings.append("job exit_code=0 but parsed results do not confirm PASS (gate=%s); passed=False" % gate)
        return finish(tests, total, npass, nfail, nmiss, nerr, nskip, gate, passed)

    # ---- cam_tb (iverilog) ----------------------------------------------------
    if kind == "iverilog" and suite == "cam_tb":
        expected = read_cam_tbs()
        pars = parse_cam_results_text(_read_text(log_path), expected=expected)
        warnings.extend(pars["warnings"])
        result_paths.append(log_path)
        extra["source"] = "run.log"
        total = pars["total"]; npass = pars["pass"]; nfail = pars["fail"]; nmiss = pars["missing"]
        gate = pars["gate"]
        if started is None:
            gate = "UNKNOWN"
            passed = False
            warnings.append("job has not run yet (no start timestamp)")
        else:
            passed = bool(gate == "PASS" and exit_code == 0)
            if gate == "PASS" and exit_code != 0:
                warnings.append("all TB PASS markers found but job exit_code=%r; passed=False" % (exit_code,))
            if exit_code == 0 and gate != "PASS":
                warnings.append("job exit_code=0 but TB PASS markers are incomplete/failed; passed=False")
            if nfail:
                warnings.append("%d TB(s) failed: %s" % (nfail, ", ".join(t["name"] for t in pars["tests"] if t["status"] == "failed")))
            if nmiss:
                warnings.append("%d TB(s) missing from output: %s" % (nmiss, ", ".join(t["name"] for t in pars["tests"] if t["status"] == "missing")))
        return finish(pars["tests"], total, npass, nfail, nmiss, 0, 0, gate, passed)

    # ---- unknown / synthetic --------------------------------------------------
    warnings.append("no result parser for kind=%r suite=%r; passed derived from job status only" % (kind, suite))
    gate = "PASS" if status == "passed" else "FAIL"
    return finish([], 0, 0, 0, 0, 0, 0, gate, status == "passed")


# ---------------------------------------------------------------------------
# run command plumbing
# ---------------------------------------------------------------------------

def build_run_spec(kind: str, suite: str, dir_arg: Optional[str], seed: Optional[int],
                   timeout_s: Optional[float]) -> dict:
    """Validate the request and map it to the existing runner invocation (no runner is modified)."""
    kind = (kind or "").strip().lower()
    suite = (suite or "").strip()
    if timeout_s is not None and float(timeout_s) <= 0:
        raise ValueError("--timeout-s must be > 0")
    if kind == "cocotb":
        pairs = read_p1_tests()
        known = {d: i for i, d in pairs}
        if seed is None:
            seed = DEFAULT_SEED
        seed = int(seed)
        if suite == "p1":
            if dir_arg:
                raise ValueError("--dir is only valid with --suite p1_dir or --suite p1_<dir>")
            t = DEFAULT_TIMEOUTS["p1"] if timeout_s is None else float(timeout_s)
            return {"kind": "cocotb", "suite": "p1", "dir": None, "seed": seed, "timeout_s": t,
                    "cwd_wsl": wsl_path(COCOTB_DIR), "run_cmd": "python3 lib/run_p1.py --seed %d" % seed,
                    "wsl": True}
        if suite == "p1_dir" or suite in known:
            if suite == "p1_dir":
                if not dir_arg:
                    raise ValueError("--suite p1_dir requires --dir DIR (e.g. --dir p1_display); "
                                     "known dirs: %s" % ", ".join(known))
                dirname = str(dir_arg).strip().strip("/\\")
            else:
                if dir_arg and str(dir_arg).strip() != suite:
                    raise ValueError("--suite %s already names a P1 dir; do not pass a different --dir" % suite)
                dirname = suite
            if dirname not in known:
                raise ValueError("unknown P1 dir %r; known: %s" % (dirname, ", ".join(known)))
            if not (COCOTB_DIR / dirname / "run.py").is_file():
                raise FileNotFoundError("%s/run.py not found under %s" % (dirname, COCOTB_DIR))
            t = DEFAULT_TIMEOUTS["p1_dir"] if timeout_s is None else float(timeout_s)
            return {"kind": "cocotb", "suite": "p1_dir", "dir": dirname, "seed": seed,
                    "timeout_s": t, "cwd_wsl": wsl_path(COCOTB_DIR),
                    "run_cmd": "python3 %s/run.py --seed %d" % (dirname, seed), "wsl": True}
        if suite == "p0_smoke":
            if dir_arg:
                raise ValueError("--dir is only valid with --suite p1_dir or --suite p1_<dir>")
            if not (COCOTB_DIR / "p0_smoke" / "run.py").is_file():
                raise FileNotFoundError("p0_smoke/run.py not found under %s" % COCOTB_DIR)
            t = DEFAULT_TIMEOUTS["p0_smoke"] if timeout_s is None else float(timeout_s)
            return {"kind": "cocotb", "suite": "p0_smoke", "dir": None, "seed": seed,
                    "timeout_s": t, "cwd_wsl": wsl_path(COCOTB_DIR),
                    "run_cmd": "python3 p0_smoke/run.py --seed %d" % seed, "wsl": True}
        if suite == "rtlcheck":
            if dir_arg:
                raise ValueError("--dir is only valid with --suite p1_dir or --suite p1_<dir>")
            if not (COCOTB_DIR / "lib" / "rtl_checks" / "run_rtl_check.py").is_file():
                raise FileNotFoundError("lib/rtl_checks/run_rtl_check.py not found under %s" % COCOTB_DIR)
            t = DEFAULT_TIMEOUTS["rtlcheck"] if timeout_s is None else float(timeout_s)
            return {"kind": "cocotb", "suite": "rtlcheck", "dir": None, "seed": seed,
                    "timeout_s": t, "cwd_wsl": wsl_path(COCOTB_DIR),
                    "run_cmd": "python3 lib/rtl_checks/run_rtl_check.py --seed %d" % seed,
                    "wsl": True}
        if suite == "selftest":
            if dir_arg:
                raise ValueError("--dir is only valid with --suite p1_dir or --suite p1_<dir>")
            if not (COCOTB_DIR / "lib" / "selftest.py").is_file():
                raise FileNotFoundError("lib/selftest.py not found under %s" % COCOTB_DIR)
            t = DEFAULT_TIMEOUTS["selftest"] if timeout_s is None else float(timeout_s)
            return {"kind": "cocotb", "suite": "selftest", "dir": None, "seed": None,
                    "timeout_s": t, "cwd_wsl": wsl_path(COCOTB_DIR),
                    "run_cmd": "python3 lib/selftest.py", "wsl": True}
        raise ValueError("unknown cocotb suite %r; known: p1, p1_dir, %s, p0_smoke, rtlcheck, selftest"
                         % (suite, ", ".join(sorted(known))))
    if kind == "iverilog":
        if suite == "cam_tb":
            if dir_arg:
                raise ValueError("--dir is only valid with --suite p1_dir or --suite p1_<dir>")
            if not (CAM_TB_DIR / "run_all.sh").is_file():
                raise FileNotFoundError("cam_tb/run_all.sh not found under %s" % CAM_TB_DIR)
            t = DEFAULT_TIMEOUTS["cam_tb"] if timeout_s is None else float(timeout_s)
            return {"kind": "iverilog", "suite": "cam_tb", "dir": None, "seed": None,
                    "timeout_s": t, "cwd_wsl": wsl_path(CAM_TB_DIR),
                    "run_cmd": "bash run_all.sh", "wsl": True}
        raise ValueError("unknown iverilog suite %r; known: cam_tb (single-TB selection is not supported)"
                         % suite)
    raise ValueError("--kind must be 'cocotb' or 'iverilog'")


def _wsl_job_scripts(jid: str, cwd_wsl: str, run_cmd: str) -> Tuple[str, str]:
    """Generated bash scripts (written into the job dir; NOT passed via `bash -c`).

    `$?` / `$p` inside a `bash -c` argument sent through wsl.exe from Windows get expanded
    before bash sees them (observed on this host), so the exit-code wrapper and the process-group
    kill live in script files.  job.sh records the process group in /tmp/regressctl_<jid>.pgid
    (the `cut` child inherits bash's pgid); kill.sh kills that group (TERM then KILL)."""
    job_sh = (
        "#!/bin/bash\n"
        "cd %s || exit 1\n"
        "cut -d' ' -f5 /proc/self/stat > /tmp/regressctl_%s.pgid\n"
        "%s\n"
        "rc=$?\n"
        "rm -f /tmp/regressctl_%s.pgid\n"
        "exit $rc\n" % (sh_quote(cwd_wsl), jid, run_cmd, jid))
    kill_sh = (
        "#!/bin/bash\n"
        "p=$(cat /tmp/regressctl_%s.pgid 2>/dev/null | tr -cd '0-9')\n"
        "if [ -n \"$p\" ]; then\n"
        "  kill -TERM -- -$p 2>/dev/null\n"
        "  sleep 1\n"
        "  kill -KILL -- -$p 2>/dev/null\n"
        "fi\n"
        "rm -f /tmp/regressctl_%s.pgid\n"
        "exit 0\n" % (jid, jid))
    return job_sh, kill_sh


def _wsl_job_command(script_wsl: str) -> List[str]:
    return ["wsl.exe", "-d", "Ubuntu", "--", "setsid", "-w", "bash", script_wsl]


def submit_run(jobs_dir: Any, kind: str, suite: str, dir_arg: Optional[str] = None,
               seed: Optional[int] = None, timeout_s: Optional[float] = None) -> dict:
    """Validate + persist a regression job (no worker spawned).  Used by CLI and tests."""
    spec = build_run_spec(kind, suite, dir_arg, seed, timeout_s)
    jid = new_job_id(jobs_dir)
    job_sh, kill_sh = _wsl_job_scripts(jid, spec["cwd_wsl"], spec["run_cmd"])
    script_wsl = wsl_path(Path(jobs_dir) / jid / "job.sh")
    command = _wsl_job_command(script_wsl)
    desc = "%s %s" % (spec["kind"], spec["suite"])
    if spec.get("dir"):
        desc += " " + str(spec["dir"])
    return submit_job(jobs_dir, kind=spec["kind"], suite=spec["suite"], command=command,
                      cwd=None, timeout_s=spec["timeout_s"], dir=spec["dir"], seed=spec["seed"],
                      wsl=True, description=desc, job_id=jid, script=job_sh,
                      kill_script=kill_sh)


# ---------------------------------------------------------------------------
# CLI output helpers
# ---------------------------------------------------------------------------

def _emit_json(obj: Any) -> None:
    print(json.dumps(obj, ensure_ascii=True, indent=2))


def print_snapshot(job: dict) -> None:
    job = _snapshot(job) if "terminal" not in job else job
    line = "%s  status=%s  stage=%s  kind=%s  suite=%s" % (
        job.get("job_id"), job.get("status"), job.get("stage"), job.get("kind"), job.get("suite"))
    if job.get("dir"):
        line += "  dir=%s" % job["dir"]
    if job.get("seed") is not None:
        line += "  seed=%s" % job["seed"]
    if job.get("exit_code") is not None:
        line += "  exit_code=%s" % job["exit_code"]
    if job.get("wall_s") is not None:
        line += "  wall_s=%s" % job["wall_s"]
    print(line)
    if job.get("error"):
        print("error: %s" % job["error"])
    if job.get("log_path"):
        print("log: %s" % job["log_path"])


def print_suites(data: dict) -> None:
    print("cocotb dir: %s" % data["cocotb_dir"])
    print("cam_tb dir: %s" % data["cam_tb_dir"])
    print("%-18s %-9s %-10s %s" % ("SUITE", "KIND", "TYPE", "DESCRIPTION"))
    for s in data["suites"]:
        print("%-18s %-9s %-10s %s" % (s["name"], s["kind"], s.get("type", ""), s.get("description", "")))
        if s["name"] == "p1":
            for t in s.get("tests", []):
                print("    %-6s -> %s" % (t.get("name"), t["dir"]))
        if s["name"] == "cam_tb":
            print("    " + ", ".join(t["name"] for t in s.get("tests", [])))


def print_result(r: dict) -> None:
    head = "job %s  kind=%s  suite=%s" % (r.get("job_id"), r.get("kind"), r.get("suite"))
    if r.get("dir"):
        head += "  dir=%s" % r["dir"]
    print(head)
    counts = "total=%s pass=%s fail=%s missing=%s" % (r.get("total"), r.get("pass"),
                                                      r.get("fail"), r.get("missing"))
    if r.get("errors"):
        counts += " errors=%s" % r["errors"]
    if r.get("skipped"):
        counts += " skipped=%s" % r["skipped"]
    print("status=%s  exit_code=%s  wall_s=%s  passed=%s  gate=%s  %s" % (
        r.get("status"), r.get("exit_code"), r.get("wall_s"), r.get("passed"), r.get("gate"), counts))
    tests = r.get("tests") or []
    if not tests:
        print("  (no tests parsed)")
    for t in tests:
        bits = []
        for k in ("dir", "suite", "classname", "testcases", "cycles", "wall_s", "time_s"):
            if t.get(k) is not None:
                bits.append("%s=%s" % (k, t[k]))
        if t.get("message"):
            bits.append("message=%s" % str(t["message"])[:140])
        if t.get("detail") and t.get("status") != "passed":
            bits.append("detail=%s" % str(t["detail"])[:140])
        print("  [%s] %s%s" % (t.get("status"), t.get("name"),
                               ("  " + " ".join(bits)) if bits else ""))
    tr = r.get("test_result")
    if tr:
        print("test_result: id=%s status=%s seed=%s cycles=%s wall_s=%s" % (
            tr.get("id"), tr.get("status"), tr.get("seed"), tr.get("cycles"), tr.get("wall_s")))
    if r.get("warnings"):
        print("warnings:")
        for w in r["warnings"]:
            print("  - %s" % w)
    print("log: %s" % (r.get("log_path") or ""))
    for p in r.get("result_paths") or []:
        print("result: %s" % p)


# ---------------------------------------------------------------------------
# argparse / main
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(
        prog="regressctl.py",
        description="Unified regression CLI for the SGM_4_PATH SoC unit simulations "
                    "(cocotb P1/p0/rtlcheck/selftest + iverilog cam_tb). Pure stdlib.")
    ap.add_argument("--jobs-dir", default=None,
                    help="job metadata/log root (default: hw/soc/build/regress_jobs or $REGRESSCTL_JOBS_DIR)")
    sub = ap.add_subparsers(dest="command", required=True, metavar="COMMAND")

    p = sub.add_parser("list-suites", help="discover available suites (cocotb p1 dirs, p0_smoke, rtlcheck, selftest, cam_tb)")
    p.add_argument("--json", action="store_true", help="machine-readable JSON")

    p = sub.add_parser("run", help="submit a regression job (default: return immediately, job runs in background)")
    p.add_argument("--kind", required=True, choices=["cocotb", "iverilog"])
    p.add_argument("--suite", required=True,
                   help="cocotb: p1 | p1_dir | p1_<dir> | p0_smoke | rtlcheck | selftest ; iverilog: cam_tb")
    p.add_argument("--dir", default=None, help="P1 dir for --suite p1_dir (e.g. p1_display)")
    p.add_argument("--seed", type=int, default=None, help="seed passed to the runner (cocotb default 20261222)")
    p.add_argument("--timeout-s", type=float, default=None, dest="timeout_s",
                   help="wall-clock limit for the job (defaults: p1 1800, p1_dir 600, cam_tb 600, others 300)")
    p.add_argument("--wait", action="store_true", help="block until the job is terminal and print the final snapshot")
    p.add_argument("--json", action="store_true", help="machine-readable JSON")

    p = sub.add_parser("status", help="non-blocking job snapshot")
    p.add_argument("job_id")
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("wait", help="event-driven wait for a job to reach a terminal state")
    p.add_argument("job_id")
    p.add_argument("--timeout-s", type=float, default=None, dest="timeout_s",
                   help="max seconds to wait (returns the current snapshot if still non-terminal)")
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("log", help="print the tail of the job's captured stdout/stderr (run.log)")
    p.add_argument("job_id")
    p.add_argument("--max-bytes", type=int, default=8192, dest="max_bytes")

    p = sub.add_parser("result", help="parse this job's artifacts/log into a structured result (never hard-coded PASS)")
    p.add_argument("job_id")
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("list-jobs", help="list recent jobs (newest first)")
    p.add_argument("--limit", type=int, default=20)
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("cancel", help="cancel a queued job, or terminate the process tree of a running job")
    p.add_argument("job_id")
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("parse-existing", help="parse an existing results file without running anything")
    p.add_argument("--kind", required=True, choices=["cocotb_p1", "cam_tb"])
    p.add_argument("--path", required=True)
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("_worker")
    p.add_argument("--jobs-dir", default=argparse.SUPPRESS)
    # hide the internal worker command from --help
    try:
        sub._choices_actions = [a for a in sub._choices_actions
                                if getattr(a, "dest", None) != "_worker"]
    except Exception:
        pass

    return ap


def _cmd_run(args: argparse.Namespace, jobs_dir: Path) -> int:
    job = submit_run(jobs_dir, args.kind, args.suite, args.dir, args.seed, args.timeout_s)
    jid = job["job_id"]
    spawn_worker(jobs_dir)
    if args.wait:
        job = wait_for_job(jobs_dir, jid, None)
    else:
        time.sleep(0.05)   # give the worker a chance to flip queued->running for nicer output
        job = _read_job(jobs_dir, jid) or job
    if args.json:
        _emit_json(_snapshot(job))
    else:
        print_snapshot(job)
    return 0


def _cmd_parse_existing(args: argparse.Namespace) -> int:
    path = Path(args.path).expanduser().resolve()
    if not path.is_file():
        raise FileNotFoundError("file not found: %s" % path)
    text = _read_text(path)
    if args.kind == "cocotb_p1":
        d = parse_p1_results_text(text, source=str(path))
        d["file"] = str(path)
        d["kind"] = "cocotb_p1"
        d["passed"] = d["gate"] == "PASS"
    else:
        d = parse_cam_results_text(text, expected=read_cam_tbs())
        d["file"] = str(path)
        d["kind"] = "cam_tb"
        d["passed"] = d["gate"] == "PASS"
    if args.json:
        _emit_json(d)
    else:
        print("%s  %s  gate=%s passed=%s total=%s pass=%s fail=%s missing=%s" % (
            d["kind"], d["file"], d["gate"], d["passed"], d["total"], d["pass"], d["fail"], d["missing"]))
        for t in d["tests"]:
            extra_bits = ""
            if t.get("dir"):
                extra_bits = "  dir=%s" % t["dir"]
            if t.get("detail") and t.get("status") != "passed":
                extra_bits += "  detail=%s" % t["detail"][:120]
            print("  [%s] %s%s" % (t["status"], t.get("name"), extra_bits))
        for w in d.get("warnings") or []:
            print("  warning: %s" % w)
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")  # type: ignore[attr-defined]
        except Exception:
            pass
    ap = build_parser()
    args = ap.parse_args(argv)
    jobs_dir = _resolve_jobs_dir(getattr(args, "jobs_dir", None))
    cmd = args.command
    if cmd == "_worker":
        return worker_main(jobs_dir)
    try:
        if cmd == "list-suites":
            data = discover_suites()
            if args.json:
                _emit_json(data)
            else:
                print_suites(data)
            return 0
        if cmd == "run":
            return _cmd_run(args, jobs_dir)
        if cmd == "status":
            maybe_recover_without_worker(jobs_dir)
            job = _read_job(jobs_dir, args.job_id)
            if job is None:
                raise KeyError("unknown job_id '%s'" % args.job_id)
            if args.json:
                _emit_json(_snapshot(job))
            else:
                print_snapshot(job)
            return 0
        if cmd == "wait":
            if _read_job(jobs_dir, args.job_id) is None:
                raise KeyError("unknown job_id '%s'" % args.job_id)
            job = wait_for_job(jobs_dir, args.job_id, args.timeout_s)
            if args.json:
                _emit_json(_snapshot(job))
            else:
                print_snapshot(job)
            return 0
        if cmd == "log":
            maybe_recover_without_worker(jobs_dir)
            job = _read_job(jobs_dir, args.job_id)
            if job is None:
                raise KeyError("unknown job_id '%s'" % args.job_id)
            text = _read_text(job.get("log_path"), max_bytes=max(1, int(args.max_bytes)))
            sys.stdout.write(text)
            if text and not text.endswith("\n"):
                sys.stdout.write("\n")
            return 0
        if cmd == "result":
            maybe_recover_without_worker(jobs_dir)
            job = _read_job(jobs_dir, args.job_id)
            if job is None:
                raise KeyError("unknown job_id '%s'" % args.job_id)
            res = compute_result(job)
            if args.json:
                _emit_json(res)
            else:
                print_result(res)
            return 0
        if cmd == "list-jobs":
            maybe_recover_without_worker(jobs_dir)
            limit = max(1, min(int(args.limit), 500))
            jobs = sorted(_list_jobs_raw(jobs_dir),
                          key=lambda j: (float(j.get("created_epoch") or 0.0), str(j.get("job_id") or "")),
                          reverse=True)[:limit]
            if args.json:
                _emit_json({"jobs_dir": str(jobs_dir), "jobs": [_snapshot(j) for j in jobs]})
            else:
                print("%-30s %-9s %-8s %-9s %-15s %-5s %-8s %s" % (
                    "JOB_ID", "STATUS", "KIND", "SUITE", "DIR", "EXIT", "WALL_S", "CREATED"))
                for j in jobs:
                    print("%-30s %-9s %-8s %-9s %-15s %-5s %-8s %s" % (
                        j.get("job_id"), j.get("status"), j.get("kind"), j.get("suite"),
                        j.get("dir") or "-", "-" if j.get("exit_code") is None else j.get("exit_code"),
                        "-" if j.get("wall_s") is None else j.get("wall_s"), j.get("created_at")))
            return 0
        if cmd == "cancel":
            maybe_recover_without_worker(jobs_dir)
            if _read_job(jobs_dir, args.job_id) is None:
                raise KeyError("unknown job_id '%s'" % args.job_id)
            job = cancel_job(jobs_dir, args.job_id)
            if args.json:
                _emit_json(_snapshot(job))
            else:
                print_snapshot(job)
            return 0
        if cmd == "parse-existing":
            return _cmd_parse_existing(args)
    except KeyError as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 2
    except (ValueError, FileNotFoundError) as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 2
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
