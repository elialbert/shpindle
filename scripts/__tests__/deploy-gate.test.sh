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
stub
for v in " " "" "	 "; do
  GATE_PLANS="$v" RUN_TESTS="$T/run" "$ROOT/scripts/deploy-gate.sh" >/dev/null 2>&1; rc=$?
  check "blank GATE_PLANS ('$v') is an error, not a pass" "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" nonzero
done
check "...and runs nothing" "$(wc -c < "$T/calls" | tr -d ' ')" 0
# 0186: ReaderIntegration runs serial even when the caller exports PARALLEL=1 (render-then-deploy.sh does).
printf '#!/usr/bin/env bash\necho "$2=${PARALLEL:-unset}" >> "%s/par"\nexit 0\n' "$T" > "$T/run"; : > "$T/par"
chmod +x "$T/run"
PARALLEL=1 WORKERS=3 RUN_TESTS="$T/run" "$ROOT/scripts/deploy-gate.sh" >/dev/null 2>&1; rc=$?
check "PARALLEL stub run → exit 0" "$rc" 0
check "caller's PARALLEL=1 stays for ReaderRender, RI forced serial" "$(tr '\n' ',' < "$T/par")" "ReaderRender=1,ReaderIntegration=0,"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
