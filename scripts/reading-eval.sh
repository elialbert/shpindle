#!/bin/bash
# Task 0243: replay a reading-session export through the time-left candidates.
# Usage: scripts/reading-eval.sh [sessions.csv] [--grid]
# No file: the synthetic fixture in ReadingTimeReplay.swift. Eli's real export lives at
# .eval/reading-sessions.csv (git-excluded: never commit it or paste its rows).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${TMPDIR:-/tmp}/reading-eval-$$"
mkdir -p "$out"
xcrun swiftc -O -D READING_EVAL_SCRIPT -module-name ReadingEval -o "$out/reading-eval" \
    "$root/Shpindle/Services/ReadingSpeedEstimator.swift" \
    "$root/ShpindleTests/Services/ReadingTimeReplay.swift" \
    "$root/scripts/reading-eval/main.swift"
"$out/reading-eval" "$@"
find "$out" -mindepth 1 -maxdepth 1 -delete && rmdir "$out"
