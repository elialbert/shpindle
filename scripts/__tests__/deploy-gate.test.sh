#!/usr/bin/env bash
# Task 0171 — deploy-gate.sh runs ReaderRender and ReaderIntegration, in order, and
# blocks (non-zero, later plans not run) when one fails.
# Run: bash scripts/__tests__/deploy-gate.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'find "$T" -mindepth 1 -maxdepth 1 -delete; rmdir "$T"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   — $1"; else echo "FAIL — $1: got '$2' want '$3'"; fails=$((fails+1)); fi; }
stub() { printf '#!/usr/bin/env bash\necho "$*" >> "%s/calls"\n[ "$2" = "${FAIL_PLAN:-}" ] && exit 1\nexit 0\n' "$T" > "$T/run"; chmod +x "$T/run"; : > "$T/calls"; }
stub
RUN_TESTS="$T/run" "$ROOT/scripts/deploy-gate.sh" >/dev/null 2>&1; rc=$?
check "all plans pass → exit 0" "$rc" 0
check "default plans, in order" "$(tr '\n' ',' < "$T/calls")" "--plan ReaderRender,--plan ReaderIntegration,"
stub
FAIL_PLAN=ReaderRender RUN_TESTS="$T/run" "$ROOT/scripts/deploy-gate.sh" >/dev/null 2>&1; rc=$?
check "ReaderRender failure blocks" "$rc" 1
check "...and stops there" "$(tr '\n' ',' < "$T/calls")" "--plan ReaderRender,"
stub
FAIL_PLAN=ReaderIntegration RUN_TESTS="$T/run" "$ROOT/scripts/deploy-gate.sh" >/dev/null 2>&1; rc=$?
check "ReaderIntegration failure blocks" "$rc" 1
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
