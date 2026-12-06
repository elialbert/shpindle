#!/usr/bin/env bash
# Feature #130 WI-3 — sibling-safety contract of scripts/run-tests.sh's
# timeout path: on watchdog kill, SWBBuildService is pkill'd ONLY when no
# other live `xcodebuild` exists. The sibling CHECK is injected via
# RUN_TESTS_SIBLING_CMD (spawning real xcodebuild-named processes is
# unreliable here: freshly copied binaries wedge in uninterruptible-exit on
# SIGKILL); `pkill` is PATH-stubbed to LOG and swallow any SWBBuildService
# kill so this test can never murder the real build daemon (rule 52 Cause B).
#
# Run: bash scripts/__tests__/run-tests-watchdog.test.sh

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN="$HERE/../run-tests.sh"
fails=0
TMP="$(mktemp -d)" || { echo "FATAL: mktemp failed"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

ok()   { echo "ok   — $1"; }
fail() { echo "FAIL — $1"; fails=$((fails+1)); }

BIN="$TMP/bin"; mkdir -p "$BIN"
PKILL_LOG="$TMP/pkill.log"; : > "$PKILL_LOG"

# stub xcodebuild: ignores args, sleeps (the wedge). A script, not a binary
# copy — its comm is bash, but the sibling check is injected anyway.
cat > "$BIN/xcodebuild" <<'EOF'
#!/usr/bin/env bash
sleep 300
EOF
chmod +x "$BIN/xcodebuild"

# stub pkill: log every call; SWALLOW daemon kills; forward -P tree kills
cat > "$BIN/pkill" <<EOF
#!/usr/bin/env bash
echo "\$@" >> "$PKILL_LOG"
case "\$*" in *SWBBuildService*) exit 0 ;; esac
exec /usr/bin/pkill "\$@"
EOF
chmod +x "$BIN/pkill"

# injectable sibling checks
NONE="$TMP/none.sh";  printf '#!/usr/bin/env bash\nexit 1\n' > "$NONE";  chmod +x "$NONE"
SOME="$TMP/some.sh";  printf '#!/usr/bin/env bash\necho 99999991\n' > "$SOME"; chmod +x "$SOME"

run_wedged() { # $1=sibling-cmd
    env PATH="$BIN:$PATH" TEST_UDID="FAKE-UDID-0000" TIMEOUT_SECS=2 \
        RUN_TESTS_SIBLING_CMD="$1" bash "$RUN" vreaderTests/Fake 2>&1
}

echo "== run-tests.sh sibling-safe daemon kill =="

# 1. NO sibling: timeout path MUST clear the daemon (Cause B behavior kept)
OUT="$(run_wedged "$NONE")"; RC=$?
if [ "$RC" -eq 3 ] && grep -q "RUN-TESTS RESULT: TIMEOUT" <<<"$OUT"; then ok "wedge → TIMEOUT (exit 3)"; else fail "timeout path (rc=$RC): $(tail -2 <<<"$OUT")"; fi
if grep -q -- "-x SWBBuildService" "$PKILL_LOG"; then ok "no sibling → daemon cleared"; else fail "no-sibling: daemon NOT cleared: $(cat "$PKILL_LOG")"; fi

# 2. sibling reported: daemon must NOT be pkill'd + the decision is named
: > "$PKILL_LOG"
OUT="$(run_wedged "$SOME")"; RC=$?
if [ "$RC" -eq 3 ]; then ok "wedge with sibling → still TIMEOUT"; else fail "sibling timeout (rc=$RC)"; fi
if ! grep -q -- "-x SWBBuildService" "$PKILL_LOG"; then ok "sibling alive → daemon spared"; else fail "sibling: daemon killed anyway: $(cat "$PKILL_LOG")"; fi
if grep -qi "sibling" <<<"$OUT"; then ok "watchdog names the sibling decision"; else fail "no sibling note in output"; fi

# 3. non-timeout run: sibling cmd never consulted, no daemon kill, no sentinel left
: > "$PKILL_LOG"
cat > "$BIN/xcodebuild" <<'EOF'
#!/usr/bin/env bash
echo "TEST SUCCEEDED"
EOF
chmod +x "$BIN/xcodebuild"
OUT="$(env PATH="$BIN:$PATH" TEST_UDID="FAKE-UDID-0000" TIMEOUT_SECS=30 RUN_TESTS_SIBLING_CMD="$SOME" bash "$RUN" vreaderTests/Fake 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q "RUN-TESTS RESULT: SUCCEEDED" <<<"$OUT"; then ok "natural finish → SUCCEEDED"; else fail "natural finish (rc=$RC): $(tail -2 <<<"$OUT")"; fi
if [ ! -s "$PKILL_LOG" ]; then ok "natural finish → no pkill at all"; else fail "natural finish ran pkill: $(cat "$PKILL_LOG")"; fi

# 4. DEFAULT sibling command shape (Gate-4 Low): with RUN_TESTS_SIBLING_CMD
#    unset, the watchdog must invoke `pgrep -x xcodebuild` — proven via a
#    PATH-stubbed pgrep that logs its args (and reports no siblings).
PGREP_LOG="$TMP/pgrep.log"; : > "$PGREP_LOG"
cat > "$BIN/pgrep" <<EOF
#!/usr/bin/env bash
echo "\$@" >> "$PGREP_LOG"
case "\$*" in "-x xcodebuild") exit 1 ;; esac
exec /usr/bin/pgrep "\$@"
EOF
chmod +x "$BIN/pgrep"
cat > "$BIN/xcodebuild" <<'EOF'
#!/usr/bin/env bash
sleep 300
EOF
chmod +x "$BIN/xcodebuild"
: > "$PKILL_LOG"
OUT="$(env PATH="$BIN:$PATH" TEST_UDID="FAKE-UDID-0000" TIMEOUT_SECS=2 bash "$RUN" vreaderTests/Fake 2>&1)"; RC=$?
if grep -q -- "-x xcodebuild" "$PGREP_LOG"; then ok "default sibling check is 'pgrep -x xcodebuild'"; else fail "default shape: $(cat "$PGREP_LOG")"; fi
if [ "$RC" -eq 3 ] && grep -q -- "-x SWBBuildService" "$PKILL_LOG"; then ok "default path: no sibling → daemon cleared"; else fail "default path (rc=$RC): $(cat "$PKILL_LOG")"; fi
rm -f "$BIN/pgrep"

# stub xcrun: no booted sim, one shut-down iPhone 17 Pro; boot behaviour varies
FAKE="00000000-0000-0000-0000-000000000000"
stub_xcrun() { # $1=body of `simctl boot`
    cat > "$BIN/xcrun" <<EOF
#!/usr/bin/env bash
case "\$*" in
  "simctl list devices available") echo "    iPhone 17 Pro ($FAKE) (Shutdown)" ;;
  "simctl boot $FAKE") $1 ;;
esac
EOF
    chmod +x "$BIN/xcrun"
}
stub_xcodebuild() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$BIN/xcodebuild"; chmod +x "$BIN/xcodebuild"; }
run() { env PATH="$BIN:$PATH" TIMEOUT_SECS="${T:-30}" RUN_TESTS_SIBLING_CMD="$NONE" bash "$RUN" "$@" 2>&1; }

# 5. fallback boot: a failure or a hang is explicit, and xcodebuild never starts
XB_LOG="$TMP/xcodebuild.log"
stub_xcodebuild "echo \"\$1\" >> '$XB_LOG'"
unset TEST_UDID
: > "$XB_LOG"; stub_xcrun "exit 1"
OUT="$(run vreaderTests/Fake)"; RC=$?
if [ "$RC" -eq 2 ] && grep -q "RESULT: BOOT_FAILED" <<<"$OUT" && [ ! -s "$XB_LOG" ]; then ok "boot error → BOOT_FAILED"; else fail "boot error (rc=$RC): $OUT"; fi
stub_xcrun "sleep 300"
START=$SECONDS; OUT="$(BOOT_TIMEOUT_SECS=2 run vreaderTests/Fake)"; RC=$?
if [ "$RC" -eq 2 ] && [ ! -s "$XB_LOG" ] && [ $((SECONDS-START)) -lt 30 ]; then ok "hung boot → bounded BOOT_FAILED"; else fail "hung boot (rc=$RC, $((SECONDS-START))s): $OUT"; fi
stub_xcrun "exit 0"
START=$SECONDS; OUT="$(run vreaderTests/Fake)"; RC=$?
if [ "$RC" -eq 0 ] && [ $((SECONDS-START)) -lt 20 ]; then ok "good boot → runs, no lingering timers"; else fail "good boot (rc=$RC, $((SECONDS-START))s): $OUT"; fi
rm -f "$BIN/xcrun"
export TEST_UDID="FAKE-UDID-0000"

# 6. timeout in the SECOND phase: test-without-building and its grandchild die
CHILD="$TMP/child.pid"; rm -f "$CHILD"
stub_xcodebuild "[ \"\$1\" = build-for-testing ] && exit 0
bash -c 'sleep 300 & echo \$! > \"$CHILD\"; wait'"
OUT="$(T=3 run vreaderTests/Fake)"; RC=$?
if [ "$RC" -eq 3 ] && [ -s "$CHILD" ] && ! kill -0 "$(cat "$CHILD")" 2>/dev/null; then ok "second-phase timeout kills the whole group"; else fail "second phase (rc=$RC, child=$(cat "$CHILD" 2>/dev/null))"; fi

# 7. a success banner never overrides a nonzero exit; a signal exit is not TIMEOUT
stub_xcodebuild 'echo "** TEST EXECUTE SUCCEEDED **"; exit 65'
OUT="$(run vreaderTests/Fake)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q "RESULT: FAILED (exit 65)" <<<"$OUT"; then ok "nonzero exit beats success banner"; else fail "banner override (rc=$RC): $OUT"; fi
stub_xcodebuild 'exit 143'
OUT="$(run vreaderTests/Fake)"; RC=$?
if [ "$RC" -eq 1 ]; then ok "exit 143 without watchdog → FAILED"; else fail "143 (rc=$RC): $OUT"; fi

# 8. bad --only is a usage error
usage_case() {
    OUT="$(run "$@")"; RC=$?
    if [ "$RC" -eq 64 ] && grep -q "^usage:" <<<"$OUT"; then ok "'$*' → exit 64"; else fail "'$*' (rc=$RC): $OUT"; fi
}
usage_case --only
usage_case --only ""
usage_case --only --no-build
usage_case --only=
usage_case --only=--no-build

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$fails FAILURE(S)"; exit 1; fi
