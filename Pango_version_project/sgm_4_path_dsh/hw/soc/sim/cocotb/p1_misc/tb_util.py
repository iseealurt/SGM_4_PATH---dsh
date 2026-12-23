"""Shared helpers for the P1-09 p1_misc cocotb tests.

Every verification point must emit exactly one line of the form
``CHECK <name> PASS`` or ``CHECK <name> FAIL``.  ``check()`` prints the line
and raises AssertionError on failure so that the cocotb testcase itself is
recorded as failed in results.xml.

``report_sim_ns()`` prints the elapsed simulator time in whole nanoseconds as
``SIM_NS <n>``; run.py sums those values for the ``cycles=<ns>`` field of the
TEST_RESULT line.
"""
from __future__ import annotations

import os

from cocotb.utils import get_sim_time

DEFAULT_SEED = 20261222


def get_seed() -> int:
    """Seed from the runner-provided environment (default 20261222)."""
    return int(os.environ.get("P1_SEED", str(DEFAULT_SEED)))


def check(name: str, cond: bool, detail: str = "") -> None:
    """Print ``CHECK <name> PASS/FAIL`` and fail the testcase on FAIL."""
    if cond:
        print(f"CHECK {name} PASS", flush=True)
    else:
        print(f"CHECK {name} FAIL", flush=True)
        if detail:
            print(f"  check-detail: {detail}", flush=True)
        raise AssertionError(f"CHECK {name} FAIL: {detail}")


def report_sim_ns() -> None:
    """Report elapsed simulated time in integer nanoseconds."""
    ps = int(round(get_sim_time(unit="ps")))
    print(f"SIM_NS {ps // 1000}", flush=True)
