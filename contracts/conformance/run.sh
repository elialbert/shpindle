#!/usr/bin/env bash
# Runs the Swift conformance suites against the golden vectors in contracts/vectors/.
#
#   contracts/conformance/run.sh          # run Swift conformance suites
#   contracts/conformance/run.sh swift    # same (explicit)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WHICH="${1:-swift}"

case "$WHICH" in
    swift) ;;
    *) echo "usage: contracts/conformance/run.sh [swift]" >&2; exit 2 ;;
esac

echo "== Swift conformance (IdentityConformanceTests + BackupConformanceTests) =="
if ( cd "$ROOT" && scripts/run-tests.sh --only vreaderTests/IdentityConformanceTests --only vreaderTests/BackupConformanceTests ); then
    echo "CONFORMANCE RESULT: PASS"
    exit 0
else
    echo "CONFORMANCE RESULT: FAIL"
    exit 1
fi
