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
RUN="${RUN_TESTS_UNDER_TEST:-$HERE/../run-tests.sh}"
fails=0
TMP="$(mktemp -d)" || { echo "FATAL: mktemp failed"; exit 1; }
# Only the suite's own shell may delete $TMP: a `&` subshell killed in its
# fork window (the early-cancel sweep) inherits this trap and would otherwise
# wipe the stubs out from under the rest of the suite.
cleanup_tmp() { [ "$(sh -c 'echo $PPID')" = "$$" ] && rm -rf "$TMP"; }
trap cleanup_tmp EXIT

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
        RUN_TESTS_SIBLING_CMD="$1" bash "$RUN" ShpindleTests/Fake 2>&1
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
OUT="$(env PATH="$BIN:$PATH" TEST_UDID="FAKE-UDID-0000" TIMEOUT_SECS=30 RUN_TESTS_SIBLING_CMD="$SOME" bash "$RUN" ShpindleTests/Fake 2>&1)"; RC=$?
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
OUT="$(env PATH="$BIN:$PATH" TEST_UDID="FAKE-UDID-0000" TIMEOUT_SECS=2 bash "$RUN" ShpindleTests/Fake 2>&1)"; RC=$?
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
OUT="$(run ShpindleTests/Fake)"; RC=$?
if [ "$RC" -eq 2 ] && grep -q "RESULT: BOOT_FAILED" <<<"$OUT" && [ ! -s "$XB_LOG" ]; then ok "boot error → BOOT_FAILED"; else fail "boot error (rc=$RC): $OUT"; fi
stub_xcrun "sleep 300"
START=$SECONDS; OUT="$(BOOT_TIMEOUT_SECS=2 run ShpindleTests/Fake)"; RC=$?
if [ "$RC" -eq 2 ] && [ ! -s "$XB_LOG" ] && [ $((SECONDS-START)) -lt 30 ]; then ok "hung boot → bounded BOOT_FAILED"; else fail "hung boot (rc=$RC, $((SECONDS-START))s): $OUT"; fi
stub_xcrun "exit 0"
START=$SECONDS; OUT="$(run ShpindleTests/Fake)"; RC=$?
if [ "$RC" -eq 0 ] && [ $((SECONDS-START)) -lt 20 ]; then ok "good boot → runs, no lingering timers"; else fail "good boot (rc=$RC, $((SECONDS-START))s): $OUT"; fi
rm -f "$BIN/xcrun"
export TEST_UDID="FAKE-UDID-0000"

# 6. timeout in the SECOND phase: test-without-building and its grandchild die
CHILD="$TMP/child.pid"; rm -f "$CHILD"
stub_xcodebuild "[ \"\$1\" = build-for-testing ] && exit 0
bash -c 'sleep 300 & echo \$! > \"$CHILD\"; wait'"
OUT="$(T=3 run ShpindleTests/Fake)"; RC=$?
if [ "$RC" -eq 3 ] && [ -s "$CHILD" ] && ! kill -0 "$(cat "$CHILD")" 2>/dev/null; then ok "second-phase timeout kills the whole group"; else fail "second phase (rc=$RC, child=$(cat "$CHILD" 2>/dev/null))"; fi

# 7. a success banner never overrides a nonzero exit; a signal exit is not TIMEOUT
stub_xcodebuild 'echo "** TEST EXECUTE SUCCEEDED **"; exit 65'
OUT="$(run ShpindleTests/Fake)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q "RESULT: FAILED (exit 65)" <<<"$OUT"; then ok "nonzero exit beats success banner"; else fail "banner override (rc=$RC): $OUT"; fi
stub_xcodebuild 'exit 143'
OUT="$(run ShpindleTests/Fake)"; RC=$?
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

# 9. cancelling mid-boot / mid-query / mid-run leaves no `sleep` child and no
#    temp file (task 0112). Each stub hangs via `hang TAG`, which records its
#    pid so a leaked child is identified by exact pid; TMPDIR is private so a leaked file is too.
stub_xcrun2() { # $1=boot body, $2=body of the Nth+1 `list booted` call (the 1st prints nothing)
    cat > "$BIN/xcrun" <<STUB
#!/usr/bin/env bash
case "\$*" in
  "simctl list devices booted")
    n=\$(cat "$TMP/booted.n" 2>/dev/null || echo 0); echo \$((n+1)) > "$TMP/booted.n"
    [ "\$n" -ge 1 ] && { $2 ; } ;;
  "simctl list devices available") echo "    iPhone 17 Pro ($FAKE) (Shutdown)" ;;
  "simctl boot $FAKE") $1 ;;
esac
STUB
    chmod +x "$BIN/xcrun"; rm -f "$TMP/booted.n"
}
# Stubs hang via `hang TAG`: it records its own pid (exec keeps it, so it IS
# the sleeping process) in $PIDD/TAG. Tests sync on that file and later check /
# kill exactly those pids: no pattern matching over the process table, so other
# suites and workers cannot collide.
PIDD="$TMP/pids"; mkdir -p "$PIDD"
cat > "$BIN/hang" <<EOF
#!/usr/bin/env bash
echo \$\$ >> "$PIDD/\$1"
exec sleep 300
EOF
chmod +x "$BIN/hang"
alive_pids() { # $1=tag -> live pids recorded for it
    local p out=""
    for p in $(cat "$PIDD/$1" 2>/dev/null); do kill -0 "$p" 2>/dev/null && out="$out $p"; done
    printf '%s' "$out"
}
reap_tag() { local p; for p in $(cat "$PIDD/$1" 2>/dev/null); do kill -9 "$p" 2>/dev/null; done; rm -f "$PIDD/$1"; }
wait_tag() { local i=0; until [ -s "$PIDD/$1" ] || [ $i -ge "${WAIT_TAG_MAX:-100}" ]; do sleep 0.05; i=$((i+1)); done; }
cancel_case() { # $1=label $2=hang tag; stubs already set
    local label="$1" tag="$2" priv="$TMP/priv-$2"
    mkdir -p "$priv"; rm -f "$PIDD/$tag"
    unset TEST_UDID
    env PATH="$BIN:$PATH" TMPDIR="$priv" TIMEOUT_SECS=60 BOOT_TIMEOUT_SECS=100 \
        RUN_TESTS_SIBLING_CMD="$NONE" bash "$RUN" ShpindleTests/Fake >/dev/null 2>&1 &
    local rp=$!
    wait_tag "$tag"
    if [ ! -s "$PIDD/$tag" ]; then kill -TERM "$rp" 2>/dev/null; wait "$rp" 2>/dev/null; fail "cancel $label: stub never ran (nothing to cancel)"; return; fi
    kill -TERM "$rp" 2>/dev/null
    wait "$rp" 2>/dev/null
    sleep 0.5
    local left_sleep left_files
    left_sleep="$(alive_pids "$tag")"
    left_files="$(find "$priv" -mindepth 1 -maxdepth 1 | tr '\n' ' ')"
    reap_tag "$tag"
    if [ -z "$left_sleep" ] && [ -z "$left_files" ]; then ok "cancel $label → no sleep child, no temp file"; else fail "cancel $label left sleep=[$left_sleep] files=[$left_files]"; fi
    export TEST_UDID="FAKE-UDID-0000"
}
stub_xcodebuild "echo ran"
cat > "$BIN/xcrun" <<STUB
#!/usr/bin/env bash
case "\$*" in "simctl list devices booted") exec "$BIN/hang" q1 ;; esac
STUB
chmod +x "$BIN/xcrun"
cancel_case "during the first booted-sims query" q1
stub_xcrun2 "exec $BIN/hang boot" "true"
cancel_case "mid-boot" boot
stub_xcrun2 "exit 1" "exec $BIN/hang pq"
cancel_case "mid post-boot query" pq
stub_xcrun2 "exit 0" "true"
stub_xcodebuild "exec $BIN/hang run"
cancel_case "mid-run" run
rm -f "$BIN/xcrun"

# 9b. signal at the spawn boundary (job started, pgid maybe not yet registered).
# Two ways, both against exact pids: (a) synced - TERM the instant the stub
# records its pid, i.e. right after the spawn; (b) a sweep of tiny delays from
# launch. $3=pin: keep TEST_UDID set so the case reaches the run spawn directly
# instead of passing through simulator setup first.
early_case() { # $1=label $2=hang tag $3=pin|nopin
    local label="$1" tag="$2" priv="$TMP/early-$2" d n bad="" rp
    for d in sync sync sync sync sync 0 0.01 0.02 0.03 0.05 0.08 0.12 0.2 0.3 0.5; do
        rm -rf "$priv"; mkdir -p "$priv"; rm -f "$PIDD/$tag"
        if [ "$3" = pin ]; then export TEST_UDID="FAKE-UDID-0000"; else unset TEST_UDID; fi
        env PATH="$BIN:$PATH" TMPDIR="$priv" TIMEOUT_SECS=60 BOOT_TIMEOUT_SECS=100 \
            RUN_TESTS_SIBLING_CMD="$NONE" bash "${EARLY_RUN:-$RUN}" ShpindleTests/Fake >/dev/null 2>&1 &
        rp=$!
        if [ "$d" = sync ]; then
            wait_tag "$tag"
            # Synced iterations cancel right after the spawn: if the runner never
            # spawned there is nothing to cancel, and "no debris" would pass vacuously.
            if [ ! -s "$PIDD/$tag" ]; then bad="$bad sync(never-spawned)"; fi
        elif [ "$d" != 0 ]; then sleep "$d"; fi
        kill -TERM "$rp" 2>/dev/null
        wait "$rp" 2>/dev/null
        sleep 0.3
        n="$(alive_pids "$tag")"
        if [ -n "$n" ] || [ -n "$(find "$priv" -mindepth 1 -maxdepth 1 2>/dev/null)" ]; then bad="$bad $d"; fi
        reap_tag "$tag"
    done
    if [ -z "$bad" ]; then ok "early cancel $label → nothing left (synced + sweep)"; else fail "early cancel $label left debris at:$bad"; fi
    export TEST_UDID="FAKE-UDID-0000"
}
stub_xcodebuild "echo ran"
cat > "$BIN/xcrun" <<STUB
#!/usr/bin/env bash
case "\$*" in "simctl list devices booted") exec "$BIN/hang" e1 ;; esac
STUB
chmod +x "$BIN/xcrun"
early_case "first query" e1 nopin
rm -f "$BIN/xcrun"
stub_xcodebuild "exec $BIN/hang e2"
early_case "main run spawn" e2 pin

# 9c. negative check: a runner that never spawns must make early_case FAIL
#     (the synced iterations used to pass vacuously when wait_tag timed out).
NOSPAWN="$TMP/nospawn.sh"; printf '#!/usr/bin/env bash\nexit 0\n' > "$NOSPAWN"; chmod +x "$NOSPAWN"
real_fails=$fails
EARLY_RUN="$NOSPAWN" WAIT_TAG_MAX=5 early_case "never-spawning runner (negative)" e2 pin > "$TMP/neg.out" 2>&1
if [ "$fails" -gt "$real_fails" ] && grep -q "never-spawned" "$TMP/neg.out"; then
    fails=$real_fails; ok "early_case fails when the runner never spawns"
else
    fail "early_case passed although the runner never spawned: $(cat "$TMP/neg.out")"
fi

# 10. several booted sims and no TEST_UDID: refuse rather than guess
cat > "$BIN/xcrun" <<STUB
#!/usr/bin/env bash
case "\$*" in
  "simctl list devices booted")
    echo "    a (11111111-1111-1111-1111-111111111111) (Booted)"
    echo "    b (22222222-2222-2222-2222-222222222222) (Booted)" ;;
esac
STUB
chmod +x "$BIN/xcrun"
stub_xcodebuild "echo \"\$1\" >> '$XB_LOG'"
: > "$XB_LOG"; unset TEST_UDID
OUT="$(run ShpindleTests/Fake)"; RC=$?
if [ "$RC" -eq 2 ] && grep -q "RESULT: AMBIGUOUS_SIM" <<<"$OUT" && [ ! -s "$XB_LOG" ]; then ok "two booted sims, no TEST_UDID → AMBIGUOUS_SIM"; else fail "ambiguous (rc=$RC): $OUT"; fi
rm -f "$BIN/xcrun"; export TEST_UDID="FAKE-UDID-0000"

# 11. log file: removed after a clean run, kept after a failed one
priv="$TMP/priv-log"; mkdir -p "$priv"
stub_xcodebuild "exit 0"
env PATH="$BIN:$PATH" TMPDIR="$priv" RUN_TESTS_SIBLING_CMD="$NONE" bash "$RUN" ShpindleTests/Fake >/dev/null 2>&1
if [ -z "$(find "$priv" -mindepth 1 -maxdepth 1)" ]; then ok "clean run leaves no temp file"; else fail "clean run left: $(ls "$priv")"; fi
stub_xcodebuild "exit 65"
env PATH="$BIN:$PATH" TMPDIR="$priv" RUN_TESTS_SIBLING_CMD="$NONE" bash "$RUN" ShpindleTests/Fake >/dev/null 2>&1
if [ "$(find "$priv" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" -eq 1 ]; then ok "failed run keeps its log"; else fail "failed run files: $(ls "$priv")"; fi

# 12. parallel defaults (task 0163): the Fast and ReaderRender plans spread over
#     3 simulator clones; other plans and --only runs stay serial;
#     PARALLEL/WORKERS override.
stub_xcodebuild "[ \"\$1\" = test-without-building ] && echo \"\$*\" >> '$XB_LOG'; exit 0"
par_args() { # prints the parallel flags test-without-building got
    : > "$XB_LOG"
    env -u PARALLEL -u WORKERS "$@" PATH="$BIN:$PATH" RUN_TESTS_SIBLING_CMD="$NONE" bash "$RUN" \
        ${ARGS[@]+"${ARGS[@]}"} >/dev/null 2>&1
    grep -Eo -- '-parallel-testing-[a-z-]+ [A-Za-z0-9]+' "$XB_LOG" | tr '\n' ' ' | sed 's/ $//'
}
expect_par() { # $1=label $2=expected flags, rest=env assignments
    local label="$1" want="$2" got; shift 2
    got="$(par_args "$@")"
    if [ "$got" = "$want" ]; then ok "$label → '$want'"; else fail "$label: got '$got', want '$want'"; fi
}
ARGS=(--plan Fast)
expect_par "--plan Fast, defaults" "-parallel-testing-enabled YES -parallel-testing-worker-count 3"
expect_par "--plan Fast, WORKERS=2" "-parallel-testing-enabled YES -parallel-testing-worker-count 2" WORKERS=2
expect_par "--plan Fast, PARALLEL=0" "-parallel-testing-enabled NO" PARALLEL=0
expect_par "--plan Fast, PARALLEL=1 WORKERS=4" "-parallel-testing-enabled YES -parallel-testing-worker-count 4" PARALLEL=1 WORKERS=4
ARGS=(--plan ReaderRender)
expect_par "--plan ReaderRender, defaults" "-parallel-testing-enabled YES -parallel-testing-worker-count 3"
ARGS=(--plan ReaderIntegration)
expect_par "--plan ReaderIntegration, defaults (serial: 3 workers saved ~5%, 0171)" "-parallel-testing-enabled NO"
ARGS=(--plan Verification)
expect_par "--plan Verification, defaults" "-parallel-testing-enabled NO"
expect_par "--plan Verification, PARALLEL=1" "-parallel-testing-enabled YES -parallel-testing-worker-count 3" PARALLEL=1
ARGS=(--plan All)
expect_par "--plan All, defaults" "-parallel-testing-enabled NO"
ARGS=(--plan Fast --only ShpindleTests/Fake)
expect_par "--plan Fast --only, defaults" "-parallel-testing-enabled NO"
expect_par "--plan Fast --only, PARALLEL=1" "-parallel-testing-enabled YES -parallel-testing-worker-count 3" PARALLEL=1
ARGS=(--only ShpindleTests/Fake)
expect_par "--only, defaults" "-parallel-testing-enabled NO"
expect_par "--only, PARALLEL=1 WORKERS=2" "-parallel-testing-enabled YES -parallel-testing-worker-count 2" PARALLEL=1 WORKERS=2
ARGS=(--plan Fast)
OUT="$(env -u PARALLEL WORKERS=x PATH="$BIN:$PATH" RUN_TESTS_SIBLING_CMD="$NONE" bash "$RUN" --plan Fast 2>&1)"; RC=$?
if [ "$RC" -eq 64 ] && grep -q "WORKERS must be" <<<"$OUT"; then ok "bad WORKERS is a usage error"; else fail "bad WORKERS (rc=$RC): $OUT"; fi
unset ARGS

# 13. RETRY_TESTS (0186): only "1" adds the retry flags; unset and 0 add none.
stub_xcodebuild "[ \"\$1\" = test-without-building ] && echo \"\$*\" >> '$XB_LOG'; exit 0"
retry_args() { # prints the retry flags test-without-building got; fails if the runner failed or never ran it
    : > "$XB_LOG"
    env -u RETRY_TESTS "$@" PATH="$BIN:$PATH" RUN_TESTS_SIBLING_CMD="$NONE" bash "$RUN" ShpindleTests/Fake >/dev/null 2>&1 || return 1
    grep -q -- 'test-without-building' "$XB_LOG" || return 1
    { grep -Eo -- '-(retry-tests-on-failure|test-iterations [0-9]+)' "$XB_LOG" || true; } | tr '\n' ' ' | sed 's/ $//'
}
expect_retry() { # $1=label $2=expected flags, rest=env assignments
    local label="$1" want="$2" got; shift 2
    if got="$(retry_args "$@")"; then
        if [ "$got" = "$want" ]; then ok "$label → '$want'"; else fail "$label: got '$got', want '$want'"; fi
    else
        fail "$label: runner exited non-zero or never ran test-without-building (log: $(cat "$XB_LOG"))"
    fi
}
expect_retry "RETRY_TESTS unset" ""
expect_retry "RETRY_TESTS=0" "" RETRY_TESTS=0
expect_retry "RETRY_TESTS=1" "-retry-tests-on-failure -test-iterations 2" RETRY_TESTS=1

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$fails FAILURE(S)"; exit 1; fi
