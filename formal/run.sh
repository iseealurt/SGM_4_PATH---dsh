#!/usr/bin/env bash
# =============================================================================
# run.sh - run the formal verification demo
#
#   sgm_addr_bounds  is expected to PASS (proves the address bounds)
#   sgm_legacy_addr  is expected to FAIL (finds the pre-fix overflow)
#
# Override the sby command with SBY="python3 ~/tools/sby/sbysrc/sby.py" if sby
# is installed as a script instead of on PATH.
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"

SBY="${SBY:-sby}"

echo "== sgm_addr_bounds (expect PASS) =="
$SBY -f sgm_addr_bounds.sby

echo
echo "== sgm_legacy_addr (expected FAIL: that is the demo) =="
if $SBY -f sgm_legacy_addr.sby; then
    echo "UNEXPECTED: the legacy job passed, the counterexample was not found" >&2
    exit 1
fi
echo "legacy job failed as expected - counterexample found"
