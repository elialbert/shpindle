#!/usr/bin/env bash
# Purpose: Watchdog wrapper for `xcodebuild test` that PREVENTS the recurring
# ghost/hang failure mode (xcodebuild wedges at 0% CPU with zero output and
# lingers for hours).
#
# Guarantees:
#  - Pins the destination by UDID (TEST_UDID env, else the single booted sim;
#    several booted sims without TEST_UDID is an error, not a guess).
#  - HARD wall-clock timeout: a wedged run is killed (process tree) after
#    TIMEOUT_SECS (default 900s = 15min) instead of ghosting indefinitely.
#  - Waits on the EXACT pid (identity, not likeness). One job, one owner, one
#    completion channel. The watchdog is cancelled the instant the test
#    finishes first, so it never outlives this invocation.
#  - Emits one unambiguous final line: "RUN-TESTS RESULT: SUCCEEDED|FAILED|TIMEOUT|NO_BOOTED_SIM|AMBIGUOUS_SIM|BOOT_FAILED".
#    SUCCEEDED requires xcodebuild to exit 0 and no watchdog timeout.
#
# Usage:
#   scripts/run-tests.sh                              # unit tests (ShpindleTests)
#   scripts/run-tests.sh --build-only                 # build app for iOS Simulator
#   scripts/run-tests.sh --plan Fast                  # run named test plan (Fast|CI|All|Verification|ReaderRender|ReaderIntegration)
#   scripts/run-tests.sh --only ShpindleTests/DocumentFingerprintTests [--only ...]
#   scripts/run-tests.sh ShpindleTests/Foo             # positional == --only (back-compat)
#   scripts/run-tests.sh --no-build --only X          # rerun WITHOUT rebuilding
#   TIMEOUT_SECS=1200 scripts/run-tests.sh ...
#   BOOT_TIMEOUT_SECS=<n>                             # fallback sim boot (default 120)
#   TEST_UDID=<udid>  scripts/run-tests.sh ...        # pin a simulator
#   DERIVED_DATA=<dir>                                # default: ./.derived (gitignored)
#   PARALLEL=1|0                                      # parallel XCTest workers; default 1 for
#                                                     # --plan Fast|ReaderRender, else 0 (0163)
#   WORKERS=<n>                                       # parallel workers (default 2; each runs
#                                                     # on its own simulator clone, made and
#                                                     # removed by xcodebuild for the run)
#   RETRY_TESTS=1                                     # retry a failing test once (xcodebuild
#                                                     # -retry-tests-on-failure -test-iterations 2;
#                                                     # two failures still fail; unset or 0 = no retry.
#                                                     # deploy-gate.sh does not set it; the caller does,
#                                                     # e.g. render-then-deploy.sh, 0186)
#
# Fast path (task 0019): `build-for-testing` into a FIXED derivedDataPath
# (incremental: ~no-op when nothing changed), then `test-without-building`.
# An already-booted simulator is reused (never erased); if none is booted the
# pinned/first available "iPhone 17 Pro" is booted, not created or erased.
#
# IMPORTANT: do NOT drive the SAME simulator (sim-tap / idb / simctl
# openurl eval / verification) while this is running. Sim contention is what
# wedges xcodebuild. Serialize, or point verification at a different UDID.
set -uo pipefail

TIMEOUT_SECS="${TIMEOUT_SECS:-900}"
PROJECT="Shpindle.xcodeproj"
SCHEME="Shpindle"

usage() {
  echo "$1"
  echo "usage: scripts/run-tests.sh [--build-only] [--no-build] [--plan <Name>] [--only <Target/Class>]... [<Target/Class>...]"
  exit 64
}

ONLY_ARGS=()
PLAN_ARGS=()
PLAN_NAME=""
DO_BUILD=1
BUILD_ONLY=0
add_only() {
  case "$1" in ""|-*) usage "--only needs a test identifier, got '$1'" ;; esac
  ONLY_ARGS+=(-only-testing:"$1")
}
set_plan() {
  case "$1" in ""|-*) usage "--plan needs a test plan name, got '$1'" ;; esac
  PLAN_NAME="$1"
  PLAN_ARGS=(-testPlan "$1")
}
while [ "$#" -gt 0 ]; do
  case "$1" in
    --only) shift; add_only "${1:-}" ;;
    --only=*) add_only "${1#--only=}" ;;
    --plan) shift; set_plan "${1:-}" ;;
    --plan=*) set_plan "${1#--plan=}" ;;
    --no-build) DO_BUILD=0 ;;
    --build-only) BUILD_ONLY=1 ;;
    -*) usage "unknown flag: $1" ;;
    *) ONLY_ARGS+=(-only-testing:"$1") ;;
  esac
  shift
done
if [ "$BUILD_ONLY" -eq 0 ] && [ "${#ONLY_ARGS[@]}" -eq 0 ] && [ "${#PLAN_ARGS[@]}" -eq 0 ]; then
  ONLY_ARGS=(-only-testing:ShpindleTests)
fi

DERIVED_DATA="${DERIVED_DATA:-.derived}"
# Parallel defaults (task 0163): the Fast and ReaderRender plans run on WORKERS
# simulator clones (default 2, measured on the shared mini: Fast 500 s -> ~310 s,
# ReaderRender 1000 s -> ~450 s). Other plans and --only runs stay serial: the
# UI plan gained little and clone setup costs more than a few classes take;
# ReaderIntegration (0171) measured ~430 s on 3 workers vs ~453 s serial
# (so --only stays serial even with --plan).
# PARALLEL=0|1 overrides either way.
if [ -z "${PARALLEL:-}" ]; then
  PARALLEL=0
  # A targeted run inside a plan (--plan Fast --only X) is still targeted.
  if [ "${#ONLY_ARGS[@]}" -eq 0 ]; then
    case "$PLAN_NAME" in
      Fast|ReaderRender) PARALLEL=1 ;;
    esac
  fi
fi
RETRY=()
[ "${RETRY_TESTS:-0}" = "1" ] && RETRY=(-retry-tests-on-failure -test-iterations 2)
PAR=()
if [ "$PARALLEL" = "1" ]; then
  case "${WORKERS:-2}" in
    [1-9]|[1-9][0-9]) PAR=(-parallel-testing-enabled YES -parallel-testing-worker-count "${WORKERS:-2}") ;;
    *) usage "WORKERS must be a number from 1 to 99, got '$WORKERS'" ;;
  esac
else
  PAR=(-parallel-testing-enabled NO)
fi

# Background jobs are started under `set -m`, so each leads its own process
# group and `kill -- -PID` reaches everything it spawned, including a child
# forked a moment earlier. Own groups do not receive the terminal's Ctrl-C,
# so forward interrupts here.
#
# EVERY background job (test run, its watchdog, the boot and the post-boot
# query and their watchdogs) must be registered in JOB_PGIDS and EVERY temp
# file in TMPFILES, so a signal at any point (mid-boot included) leaves no
# `sleep` child, simctl process or temp file behind (task 0112).
pid=""
wd=""
JOB_PGIDS=()
TMPFILES=()
KEEP_LOG=0
LOG=""
kill_groups() {
  local g
  [ -n "$pid" ] && kill -9 -- -"$pid" 2>/dev/null
  [ -n "$wd" ] && kill -9 -- -"$wd" 2>/dev/null
  for g in ${JOB_PGIDS[@]+"${JOB_PGIDS[@]}"}; do kill -9 -- -"$g" 2>/dev/null; done
  JOB_PGIDS=()
}
cleanup_files() {
  local f
  for f in ${TMPFILES[@]+"${TMPFILES[@]}"}; do rm -f "$f"; done
  TMPFILES=()
  if [ -n "$LOG" ]; then
    rm -f "$LOG.timedout"
    # The log is the evidence for a failed/timed-out run; a clean or
    # cancelled run leaves nothing behind.
    [ "$KEEP_LOG" -eq 1 ] || rm -f "$LOG"
  fi
}
on_signal() { kill_groups; cleanup_files; exit 130; }
# Spawn windows (job started, pgid not yet recorded) must not run on_signal
# with an empty registry: defer_signals records the signal, release_signals
# re-arms the trap and acts on a signal that arrived in the window.
SIG_PENDING=0
defer_signals() { SIG_PENDING=0; trap 'SIG_PENDING=1' HUP INT TERM; }
release_signals() { trap on_signal HUP INT TERM; [ "$SIG_PENDING" -eq 0 ] || on_signal; }
trap on_signal HUP INT TERM
# mk_tmp NAME [log]: create a temp file and record it for cleanup in one
# signal-deferred step, so no signal can land between creation and
# registration. Result in MKTMP_OUT. With `log` it becomes $LOG instead (kept
# on failure, see cleanup_files).
mk_tmp() {
  defer_signals
  MKTMP_OUT="$(mktemp "${TMPDIR:-/tmp}/run-tests$1.XXXXXX")"
  if [ "${2:-}" = log ]; then LOG="$MKTMP_OUT"; else TMPFILES+=("$MKTMP_OUT"); fi
  release_signals
}
trap 'kill_groups; cleanup_files' EXIT

# run_bounded SECS OUTFILE CMD... : run CMD in its own process group with a
# hard wall-clock limit. Both groups are registered before the first `wait`,
# so the signal trap can reach them. Returns CMD's exit code (137 if killed).
run_bounded() {
  local secs="$1" out="$2" bpid bwd rc
  shift 2
  defer_signals
  set -m
  "$@" </dev/null >"$out" 2>&1 &
  bpid=$!
  ( sleep "$secs"; kill -9 -- -"$bpid" ) >/dev/null 2>&1 &
  bwd=$!
  set +m
  JOB_PGIDS+=("$bpid" "$bwd")
  release_signals
  wait "$bpid" 2>/dev/null
  rc=$?
  kill -9 -- -"$bwd" 2>/dev/null   # the group, so its `sleep` goes too
  wait "$bwd" 2>/dev/null
  kill -9 -- -"$bpid" 2>/dev/null  # any straggler the command forked
  JOB_PGIDS=()
  return "$rc"
}

DEST_ARG=""
UDID="${TEST_UDID:-}"
if [ "$BUILD_ONLY" -eq 1 ] && [ -z "$UDID" ]; then
  DEST_ARG="generic/platform=iOS Simulator"
else
  if [ -z "$UDID" ]; then
    # Several sims are normally booted at once on the shared mini (one per
    # worker, plus CI's). Taking "the first" would run on someone else's
    # simulator, so more than one booted sim needs an explicit TEST_UDID.
    # Bounded and signal-safe: a plain $(...) would defer a trap until a hung
    # simctl returned.
    mk_tmp -sims; BOOTED_OUT="$MKTMP_OUT"
    run_bounded 15 "$BOOTED_OUT" xcrun simctl list devices booted
    BOOTED="$(grep -Eo '[0-9A-Fa-f]{8}-[0-9A-Fa-f-]{27}' "$BOOTED_OUT")"
    if [ "$(printf '%s' "$BOOTED" | grep -c .)" -gt 1 ]; then
      echo "RUN-TESTS RESULT: AMBIGUOUS_SIM ($(printf '%s' "$BOOTED" | grep -c .) booted simulators; set TEST_UDID to the one you created)"
      exit 2
    fi
    UDID="$(printf '%s' "$BOOTED" | head -1)"
  fi
  if [ -z "$UDID" ]; then
    # Reuse an existing (shut down) iPhone 17 Pro rather than creating/erasing one.
    mk_tmp -sims; AVAIL_OUT="$MKTMP_OUT"
    run_bounded 15 "$AVAIL_OUT" xcrun simctl list devices available
    UDID="$(grep 'iPhone 17 Pro (' "$AVAIL_OUT" | grep -Eo '[0-9A-Fa-f-]{36}' | head -1)"
    if [ -n "$UDID" ]; then
      # Bounded: this runs before the test watchdog exists.
      mk_tmp -boot; BOOT_OUT="$MKTMP_OUT"
      run_bounded "${BOOT_TIMEOUT_SECS:-120}" "$BOOT_OUT" xcrun simctl boot "$UDID"
      boot_rc=$?
      booted_now=""
      if [ "$boot_rc" -ne 0 ]; then
        # A concurrent run may have booted it first; that is not a failure.
        # Bounded too (15 s): a hung simctl query must not hang the wrapper.
        mk_tmp -boot; Q_OUT="$MKTMP_OUT"
        run_bounded 15 "$Q_OUT" xcrun simctl list devices booted
        grep -q "$UDID" "$Q_OUT" && booted_now=1
      fi
      if [ "$boot_rc" -ne 0 ] && [ -z "$booted_now" ]; then
        echo "RUN-TESTS RESULT: BOOT_FAILED (simctl boot $UDID exit $boot_rc)"
        exit 2
      fi
    fi
  fi
  if [ -z "$UDID" ]; then
    echo "RUN-TESTS RESULT: NO_BOOTED_SIM"
    exit 2
  fi
  DEST_ARG="platform=iOS Simulator,id=$UDID"
fi

mk_tmp "" log
# The EXIT trap (cleanup_files) removes the timeout sentinel and, unless the
# run failed or timed out, the log.
echo "[run-tests] mode=$([ "$BUILD_ONLY" -eq 1 ] && echo build-only || echo test) plan=${PLAN_NAME:-none} targets=${ONLY_ARGS[*]:-(plan)} dest=$DEST_ARG timeout=${TIMEOUT_SECS}s log=$LOG"

COMMON=(-project "$PROJECT" -scheme "$SCHEME" -destination "$DEST_ARG" -derivedDataPath "$DERIVED_DATA" -jobs "${BUILDQ_GRANTED_CORES:-4}")
RESULT_ARGS=()
[ -n "${RESULT_BUNDLE:-}" ] && RESULT_ARGS=(-resultBundlePath "$RESULT_BUNDLE")
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
# One backgrounded job (build then test) so the watchdog owns a single
# process group. The sentinel check stops a new phase starting after a timeout.
defer_signals
set -m
(
  if [ "$BUILD_ONLY" -eq 1 ]; then
    xcodebuild build "${COMMON[@]}" CODE_SIGNING_ALLOWED=NO
    exit $?
  fi
  if [ "$DO_BUILD" -eq 1 ]; then
    xcodebuild build-for-testing "${COMMON[@]}" ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"} ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} || exit $?
  fi
  [ -f "$LOG.timedout" ] && exit 124
  xcodebuild test-without-building "${COMMON[@]}" ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"} ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} ${PAR[@]+"${PAR[@]}"} ${RETRY[@]+"${RETRY[@]}"} ${RESULT_ARGS[@]+"${RESULT_ARGS[@]}"}
) </dev/null >"$LOG" 2>&1 &
pid=$!

# Watchdog: kill the exact test process group if it exceeds the deadline.
# Tied to THIS pid only — a future xcodebuild run cannot re-arm it (rule 49).
# CRITICAL: a bare `kill -9 xcodebuild` orphans Xcode's build daemon
# (SWBBuildService) in a wedged state, which then HANGS THE NEXT BUILD with the
# sim idle (observed 2026-05-31). So the watchdog also restarts the build
# daemon, leaving a clean environment for the next run.
(
  sleep "$TIMEOUT_SECS"
  if kill -0 "$pid" 2>/dev/null; then
    # Sentinel FIRST: the moment we kill $pid, main's `wait` wakes and must
    # know to let this cleanup finish instead of killing us mid-decision.
    : > "$LOG.timedout"
    echo "[run-tests][watchdog] exceeded ${TIMEOUT_SECS}s — killing process group $pid"
    # Feature #130 WI-3 (rule 55): SWBBuildService is a shared singleton — a
    # global kill would poison a CONCURRENT healthy lane's build. Decide on
    # siblings BEFORE killing our own group (excluding $pid + its group so
    # we don't count ourselves).
    # RUN_TESTS_SIBLING_CMD is injectable for the contract test — spawning
    # real xcodebuild-named processes is unreliable on this host (freshly
    # copied binaries wedge in uninterruptible-exit on SIGKILL).
    kids="$(pgrep -g "$pid" 2>/dev/null | tr '\n' ' ' || true)"
    siblings=""
    for x in $(${RUN_TESTS_SIBLING_CMD:-pgrep -x xcodebuild} 2>/dev/null || true); do
      [ "$x" = "$pid" ] && continue
      case " $kids " in *" $x "*) continue ;; esac
      siblings="$siblings $x"
    done
    kill -9 -- -"$pid" 2>/dev/null
    if [ -n "$siblings" ]; then
      echo "[run-tests][watchdog] sibling xcodebuild alive ($siblings) — NOT killing SWBBuildService (a genuinely wedged daemon then needs a manual pkill once the sibling finishes — rule 52 Cause B residual)"
    else
      pkill -9 -x SWBBuildService 2>/dev/null   # clear the wedged build daemon
    fi
  fi
) &
wd=$!
set +m
release_signals

wait "$pid"
rc=$?
timed_out=0
if [ -f "$LOG.timedout" ]; then
  timed_out=1
  # Timeout path: the watchdog is mid-cleanup — let it finish (ms), never
  # kill it between the group kill and the daemon decision.
  wait "$wd" 2>/dev/null
  rm -f "$LOG.timedout"
else
  # Test finished on its own — cancel the watchdog.
  kill -- -"$wd" 2>/dev/null   # the group, so its `sleep` goes too
  wait "$wd" 2>/dev/null
fi
# Both are reaped: the EXIT trap must not signal a recycled pid.
pid=""
wd=""

echo "----- last log lines -----"
tail -12 "$LOG"
echo "--------------------------"

if [ "$rc" -ne 0 ] || [ "$timed_out" -eq 1 ]; then KEEP_LOG=1; fi
if [ "$timed_out" -eq 1 ]; then
  echo "RUN-TESTS RESULT: TIMEOUT (killed after ${TIMEOUT_SECS}s — sim likely contended; do not drive the sim during tests)"
  exit 3
elif [ "$rc" -eq 0 ]; then
  echo "RUN-TESTS RESULT: SUCCEEDED"
  exit 0
else
  echo "RUN-TESTS RESULT: FAILED (exit $rc)"
  exit 1
fi
