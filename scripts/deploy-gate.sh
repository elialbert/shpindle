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
PLANS="${GATE_PLANS-ReaderRender ReaderIntegration}"
# shellcheck disable=SC2086  # word-split on purpose: PLANS is a space-separated list
set -- $PLANS
if [ "$#" -eq 0 ]; then
  echo "[deploy-gate] FAILED: no plans to run (GATE_PLANS is empty); refusing to pass" >&2
  exit 2
fi
for plan in "$@"; do
  echo "[deploy-gate] plan $plan"
  # ReaderIntegration runs serially (AGENTS.md; 0186): a caller's PARALLEL=1 WORKERS=3
  # (render-then-deploy.sh sets it for ReaderRender) must not give it clones, the
  # real-WebKit timing tests flake under that load. Other gate plans keep the caller's env.
  case "$plan" in
    ReaderIntegration) PARALLEL=0 "$RUN" --plan "$plan" ;;
    *) "$RUN" --plan "$plan" ;;
  esac
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "[deploy-gate] FAILED: plan $plan (exit $rc); do not deploy"
    exit "$rc"
  fi
done
echo "[deploy-gate] PASSED: $PLANS"
