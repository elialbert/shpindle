#!/usr/bin/env bash
# Purpose: Watchdog wrapper for `xcodebuild test` that PREVENTS the recurring
# ghost/hang failure mode (xcodebuild wedges at 0% CPU with zero output and
# lingers for hours).
#
# Guarantees:
#  - Pins the destination by UDID (TEST_UDID env, else first booted sim).
#  - HARD wall-clock timeout: a wedged run is killed (process tree) after
#    TIMEOUT_SECS (default 900s = 15min) instead of ghosting indefinitely.
#  - Waits on the EXACT pid (identity, not likeness). One job, one owner, one
#    completion channel. The watchdog is cancelled the instant the test
#    finishes first, so it never outlives this invocation.
#  - Emits one unambiguous final line: "RUN-TESTS RESULT: SUCCEEDED|FAILED|TIMEOUT|NO_BOOTED_SIM|BOOT_FAILED".
#    SUCCEEDED requires xcodebuild to exit 0 and no watchdog timeout.
#
# Usage:
#   scripts/run-tests.sh                              # unit tests (vreaderTests)
#   scripts/run-tests.sh --build-only                 # build app for iOS Simulator
#   scripts/run-tests.sh --plan Fast                  # run named test plan (Fast|All|Verification)
#   scripts/run-tests.sh --only vreaderTests/DocumentFingerprintTests [--only ...]
#   scripts/run-tests.sh vreaderTests/Foo             # positional == --only (back-compat)
#   scripts/run-tests.sh --no-build --only X          # rerun WITHOUT rebuilding
#   TIMEOUT_SECS=1200 scripts/run-tests.sh ...
#   BOOT_TIMEOUT_SECS=<n>                             # fallback sim boot (default 120)
#   TEST_UDID=<udid>  scripts/run-tests.sh ...        # pin a simulator
#   DERIVED_DATA=<dir>                                # default: ./.derived (gitignored)
#   PARALLEL=1|0                                      # override parallel XCTest workers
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
PROJECT="vreader.xcodeproj"
SCHEME="vreader"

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
  ONLY_ARGS=(-only-testing:vreaderTests)
fi

DERIVED_DATA="${DERIVED_DATA:-.derived}"
PAR=()
if [ -n "${PARALLEL:-}" ]; then
  if [ "$PARALLEL" = "1" ]; then
    PAR=(-parallel-testing-enabled YES)
  else
    PAR=(-parallel-testing-enabled NO)
  fi
elif [ -z "$PLAN_NAME" ]; then
  PAR=(-parallel-testing-enabled NO)
fi

# Background jobs are started under `set -m`, so each leads its own process
# group and `kill -- -PID` reaches everything it spawned, including a child
# forked a moment earlier. Own groups do not receive the terminal's Ctrl-C,
# so forward interrupts here.
pid=""
wd=""
kill_groups() {
  [ -n "$pid" ] && kill -9 -- -"$pid" 2>/dev/null
  [ -n "$wd" ] && kill -9 -- -"$wd" 2>/dev/null
}
trap 'kill_groups; exit 130' HUP INT TERM

DEST_ARG=""
UDID="${TEST_UDID:-}"
if [ "$BUILD_ONLY" -eq 1 ] && [ -z "$UDID" ]; then
  DEST_ARG="generic/platform=iOS Simulator"
else
  if [ -z "$UDID" ]; then
    UDID="$(xcrun simctl list devices booted 2>/dev/null | grep -Eo '[0-9A-Fa-f-]{36}' | head -1)"
  fi
  if [ -z "$UDID" ]; then
    # Reuse an existing (shut down) iPhone 17 Pro rather than creating/erasing one.
    UDID="$(xcrun simctl list devices available 2>/dev/null | grep 'iPhone 17 Pro (' | grep -Eo '[0-9A-Fa-f-]{36}' | head -1)"
    if [ -n "$UDID" ]; then
      # Bounded: this runs before the test watchdog exists.
      set -m
      xcrun simctl boot "$UDID" </dev/null &
      pid=$!
      ( sleep "${BOOT_TIMEOUT_SECS:-120}"; kill -9 -- -"$pid" ) >/dev/null 2>&1 &
      wd=$!
      set +m
      wait "$pid"
      boot_rc=$?
      booted_now=""
      if [ "$boot_rc" -ne 0 ]; then
        # A concurrent run may have booted it first; that is not a failure.
        # Bounded too (15 s): a hung simctl query must not hang the wrapper.
        q="$(mktemp -t run-tests-boot.XXXXXX)"
        xcrun simctl list devices booted >"$q" 2>/dev/null </dev/null &
        qp=$!
        ( sleep 15; kill -9 "$qp" ) >/dev/null 2>&1 &
        qw=$!
        wait "$qp" 2>/dev/null
        kill "$qw" 2>/dev/null
        wait "$qw" 2>/dev/null
        grep -q "$UDID" "$q" && booted_now=1
        rm -f "$q"
      fi
      kill_groups
      wait "$wd" 2>/dev/null
      pid=""
      wd=""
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

LOG="$(mktemp -t run-tests.XXXXXX)"
# The timeout sentinel must not outlive this run (Gate-4 Low: an abnormal
# wrapper exit after the watchdog created it would leak it; a leaked sentinel
# is harmless to LATER runs — the path is per-mktemp — but untidy).
trap 'rm -f "$LOG.timedout"' EXIT
echo "[run-tests] mode=$([ "$BUILD_ONLY" -eq 1 ] && echo build-only || echo test) plan=${PLAN_NAME:-none} targets=${ONLY_ARGS[*]:-(plan)} dest=$DEST_ARG timeout=${TIMEOUT_SECS}s log=$LOG"

COMMON=(-project "$PROJECT" -scheme "$SCHEME" -destination "$DEST_ARG" -derivedDataPath "$DERIVED_DATA")
RESULT_ARGS=()
[ -n "${RESULT_BUNDLE:-}" ] && RESULT_ARGS=(-resultBundlePath "$RESULT_BUNDLE")
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
# One backgrounded job (build then test) so the watchdog owns a single
# process group. The sentinel check stops a new phase starting after a timeout.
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
  xcodebuild test-without-building "${COMMON[@]}" ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"} ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} ${PAR[@]+"${PAR[@]}"} ${RESULT_ARGS[@]+"${RESULT_ARGS[@]}"}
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

echo "----- last log lines -----"
tail -12 "$LOG"
echo "--------------------------"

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
