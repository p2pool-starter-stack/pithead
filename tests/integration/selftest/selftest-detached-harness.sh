#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "== the borrow takes the rig's lock and the detached harness is owned =="
assert_contains "e2e locks the borrowed rig before it touches it" "$(cat "$HERE/../e2e.sh")" \
    'rig_lock_remote pithead "e2e.sh loaner-borrow" "" "$MINER_HOST"'
assert_contains "detached harness owns a process group that cleanup can drain" "$(cat "$HERE/../e2e.sh")" 'nohup setsid ./.e2e-run.sh'
assert_contains "launch waits for the durable owned process-group identity" "$(cat "$HERE/../e2e.sh")" 'until grep -Eq \"^running \$p [0-9]+\$\"'
assert_contains "restoration drains an unfinished detached harness first" "$(sed -n '/restore_all()/,/drain_harness_or_refuse/p' "$HERE/../e2e.sh")" 'drain_harness'

echo "== a lost launch acknowledgement cannot bypass the drain =="
(
    source "$HERE/../lib/detached-harness.sh"
    # shellcheck disable=SC2034 # consumed by harness_prepare through dynamic scope
    E2E_DIR="$WORK/fresh"
    on_bench() { bash -c "$1"; }
    harness_prepare run-1
    [ "$HARNESS_PENDING" = 1 ] && [ "$(cat "$HARNESS_STATE")" = intent ]
)
assert_rc "a fresh checkout records launch intent before the runner creates results" "$?" 0
(
    source "$HERE/../lib/detached-harness.sh"
    HARNESS_PENDING=1 HARNESS_STATE=/test/state
    on_bench() { printf 'intent\n'; }
    warn() { :; }
    sleep() { :; }
    drain_harness
) >/dev/null 2>&1
assert_rc "an unresolved durable launch intent refuses restoration" "$?" 1
(
    source "$HERE/../lib/detached-harness.sh"
    HARNESS_PENDING=1 HARNESS_STATE=/test/state HARNESS_PID=123
    on_bench() { case "$1" in cat\ *) printf 'running 4242 99\n' ;; *) printf '%s\n' "$1" >"$WORK/recovered" ;; esac }
    warn() { :; }
    drain_harness
    [ "$HARNESS_DONE" = 1 ]
) >/dev/null 2>&1
assert_rc "a partial numeric reply recovers the durable process-group identity" "$?" 0
assert_contains "the durable process group replaced the partial reply" "$(cat "$WORK/recovered")" "_ '4242'"
(
    source "$HERE/../lib/detached-harness.sh"
    # shellcheck disable=SC2034 # deliberate untrusted reply; drain must replace it
    HARNESS_PENDING=1 HARNESS_STATE=/test/state HARNESS_PID=partial
    on_bench() { case "$1" in cat\ *) printf 'running 4242 99\n' ;; *) printf '%s\n' "$1" >"$WORK/recovered-malformed" ;; esac }
    warn() { :; }
    drain_harness
) >/dev/null 2>&1
assert_rc "a malformed reply recovers the durable process-group identity" "$?" 0
assert_contains "the durable process group replaced the malformed reply" "$(cat "$WORK/recovered-malformed")" "_ '4242'"
assert_contains "drain proves absence inside one checked root shell" "$(cat "$HERE/../lib/detached-harness.sh")" 'sudo -n bash -c'
assert_contains "drain binds root signals to the recorded process start" "$(cat "$HERE/../lib/detached-harness.sh")" '/proc/\$p/stat'
if [ -r /proc/$$/stat ] && command -v setsid >/dev/null; then
    setsid bash -c 'sleep 30 &' &
    orphan_group=$!
    wait "$orphan_group"
    printf 'running %s 1\n' "$orphan_group" >"$WORK/orphan.state"
    (
        source "$HERE/../lib/detached-harness.sh"
        HARNESS_PENDING=1 HARNESS_STATE="$WORK/orphan.state"
        on_bench() { bash -c "$1"; }
        harness_finished
    ) >/dev/null 2>&1
    orphan_rc=$?
    kill -KILL -- "-$orphan_group" 2>/dev/null || true
    assert_rc "a surviving process group is not mistaken for a finished harness" "$orphan_rc" 1
fi
echo "selftest-detached-harness: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
