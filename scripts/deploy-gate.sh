#!/usr/bin/env bash
# Purpose: the test gate that must pass before a phone deploy (AGENTS.md, task 0171).
# Runs each gate plan through scripts/run-tests.sh, in order, and stops at the first
# failure with that plan's exit code. The factory's render-then-deploy.sh calls this
# instead of `scripts/run-tests.sh --plan ReaderRender`, so new gate plans need no
# factory change.
#
# Usage: scripts/deploy-gate.sh            # ReaderRender, then ReaderIntegration
#        GATE_PLANS="ReaderIntegration" scripts/deploy-gate.sh   # override (testing the gate)
# Env (TEST_UDID, DERIVED_DATA, TIMEOUT_SECS, ...) passes through to run-tests.sh.
# Each plan's own timeout is TIMEOUT_SECS (default 900); ReaderIntegration needs ~480 s.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN="${RUN_TESTS:-$HERE/run-tests.sh}"
PLANS="${GATE_PLANS:-ReaderRender ReaderIntegration}"
for plan in $PLANS; do
  echo "[deploy-gate] plan $plan"
  "$RUN" --plan "$plan"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "[deploy-gate] FAILED: plan $plan (exit $rc); do not deploy"
    exit "$rc"
  fi
done
echo "[deploy-gate] PASSED: $PLANS"
