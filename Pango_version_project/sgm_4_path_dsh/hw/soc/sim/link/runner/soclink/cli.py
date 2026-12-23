"""Human / CI CLI for SoC Link Bench: python -m soclink.cli run <scenario> [--wait-timeout S]."""
from __future__ import annotations

import argparse
import json
import sys

from . import scenario
from .jobs import JobManager


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="soclink")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("run")
    p.add_argument("scenario")
    p.add_argument("--timeout", type=float, default=None)
    p = sub.add_parser("list")
    p = sub.add_parser("result")
    p.add_argument("job_id")
    args = ap.parse_args(argv)
    mgr = JobManager()
    if args.cmd == "list":
        print(json.dumps([scenario.summary(d) for d in scenario.load_all()], ensure_ascii=False, indent=1))
        return 0
    if args.cmd == "result":
        job = mgr.get(args.job_id)
        if not job:
            print("unknown job", file=sys.stderr)
            return 2
        print(json.dumps(job.get("result") or {"status": job.get("status"), "stage": job.get("stage")}, ensure_ascii=False, indent=1))
        return 0
    scen = scenario.load(args.scenario)
    job = mgr.submit(scen)
    snap = mgr.wait(job["job_id"], args.timeout if args.timeout is not None else 3600)
    print(json.dumps(snap, ensure_ascii=False, indent=1))
    return 0 if snap.get("status") == "passed" else 1


if __name__ == "__main__":
    sys.exit(main())
