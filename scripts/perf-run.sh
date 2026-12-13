#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

: "${TEST_UDID:?Set TEST_UDID to a dedicated, booted simulator}"
: "${PERF_RUNS:=5}"
: "${DERIVED_DATA:=.derived}"

mkdir -p "$DERIVED_DATA/perf"
out="$(mktemp -d "$(cd "$DERIVED_DATA/perf" && pwd)/run.XXXXXX")"
python3 scripts/perf-fixture.py "$out/large.epub"
printf 'Performance traces: %s\n' "$out"

# Resolve the reader PID in this device's service namespace. WebContent
# extensions are children of the same launchd_sim but need not be services
# visible in launchctl list (ExtensionKit on iOS 27).
watch_kill_requests() {
    local last='' request='' app_pid='' parent='' pid='' killed=''
    while true; do
        if [[ -f "$out/kill-request" ]]; then
            request="$(cat "$out/kill-request")"
            if [[ "$request" != "$last" ]]; then
                app_pid="$(xcrun simctl spawn "$TEST_UDID" launchctl list \
                    | awk '$1 ~ /^[0-9]+$/ && $3 ~ /^UIKitApplication:com\.elialbert\.shpindle\[/ {print $1; exit}')"
                if [[ -n "$app_pid" ]]; then
                    parent="$(ps -p "$app_pid" -o ppid= | xargs)"
                    if [[ -n "$parent" && "$(ps -p "$parent" -o comm=)" == *launchd_sim ]]; then
                        killed=''
                        while read -r pid; do
                            [[ "$pid" =~ ^[0-9]+$ ]] || continue
                            [[ "$(ps -p "$pid" -o ppid= | xargs)" == "$parent" ]] || continue
                            if kill -KILL "$pid"; then killed=1; fi
                        done < <(ps -axo pid=,ppid=,comm= | awk -v parent="$parent" \
                            '$2 == parent && $0 ~ /\/com\.apple\.WebKit\.WebContent$/ {print $1}')
                        if [[ -n "$killed" ]]; then
                            printf '%s' "$request" > "$out/kill-reply.tmp"
                            mv "$out/kill-reply.tmp" "$out/kill-reply"
                            last="$request"
                        fi
                    fi
                fi
            fi
        fi
        sleep 0.25
    done
}

watch_kill_requests &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true; wait "$watcher" 2>/dev/null || true' EXIT
targets=()
if [[ $# -eq 0 ]]; then
    targets+=(--only ShpindleUITests/ReadingPerformanceTests)
else
    for test in "$@"; do targets+=(--only "ShpindleUITests/ReadingPerformanceTests/$test"); done
fi
status=0
TEST_RUNNER_SHPINDLE_PERF_DIR="$out" TEST_RUNNER_SHPINDLE_PERF_RUNS="$PERF_RUNS" \
    TEST_RUNNER_SHPINDLE_NO_WEBVIEW_PREWARM="${SHPINDLE_NO_WEBVIEW_PREWARM:-}" \
    TEST_RUNNER_SHPINDLE_PERF_AB="${SHPINDLE_PERF_AB:-}" \
    TEST_RUNNER_SHPINDLE_PERF_FIXTURE_KIND="${PERF_FIXTURE:-small}" \
    DERIVED_DATA="$DERIVED_DATA" PARALLEL=0 TIMEOUT_SECS="${TIMEOUT_SECS:-1800}" \
    scripts/run-tests.sh "${targets[@]}" || status=$?
python3 scripts/perf-summary.py "$out" | tee "$out/summary.md"
exit "$status"
