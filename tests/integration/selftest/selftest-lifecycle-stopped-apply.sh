#!/usr/bin/env bash
set -euo pipefail
echo "== mining step over a stopped stack: render-only apply keeps it stopped =="
INTEGRATION_RUN_SUITE=1
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/lifecycle-stopped-apply.XXXXXX")
trap 'rm -rf "$work"' EXIT
(
    source "$ROOT/tests/integration/lib.sh"
    # shellcheck source=tests/integration/lib/run-lifecycle-miners.sh
    source "$ROOT/tests/integration/lib/run-lifecycle-miners.sh"
    LIFECYCLE_MINER_STATE="$work/state.json"
    census='["local"]' started=old
    rx() {
        [ ! -e "$work/unreadable" ] || return 255
        [ -e "$work/absent" ] || printf 'xmrig-proxy\n'
    }
    lifecycle_proxy_started() {
        [ ! -e "$work/absent" ] || return 1
        printf '%s' "$started"
    }
    lifecycle_worker_set() { printf '%s' "$census"; }
    lifecycle_miners_returned() { [ "$started" != old ]; }
    lifecycle_mining_diagnostics() { :; }
    sleep() { SECONDS=$((SECONDS + 601)); }
    remove_proxy() { touch "$work/absent"; }
    render_only() { :; }
    render_fails() { return 7; }
    lose_connection() { touch "$work/unreadable"; }
    start_proxy() {
        rm -f "$work/absent"
        started=new
    }
    restart_proxy() {
        rm -f "$work/absent"
        started=restarted
    }
    expect() { "$@" || printf '%s\n' "$*" >>"$work/unmet"; }
    stopped_is() { [ "$(jq -r .stopped "$LIFECYCLE_MINER_STATE")" = "$1" ]; }
    step() {
        local want=$1 rc=0
        shift
        lifecycle_mining_step "$@" || rc=$?
        [ "$rc" = "$want" ]
    }
    render_only_apply_then_up() {
        expect step 0 down remove_proxy
        expect stopped_is 1
        expect step 0 apply render_only
        expect stopped_is 1
        expect step 0 up start_proxy
        expect stopped_is 0
    }
    _run_lifecycle() {
        render_only_apply_then_up
        started=old
        expect step 0 down remove_proxy
        expect step 0 apply restart_proxy
        expect stopped_is 0
        started=old
        expect step 0 down remove_proxy
        expect step 7 apply render_fails
        expect stopped_is 1
        expect step 0 up start_proxy
        census='[]' started=old
        render_only_apply_then_up
        census='["local"]' started=old
        expect step 0 down remove_proxy
        expect step 1 apply lose_connection
    }
    run_lifecycle >"$work/row-output"
    if [ -s "$work/unmet" ]; then
        cat "$work/unmet"
        exit 1
    fi
    [ "$IT_PASS" = 3 ]
    [ "$IT_FAIL" = 1 ]
    grep -Fq 'apply proxy restarts' "$work/row-output"
    grep -Fq 'apply workers reconnect and accept post-restart shares (#3375)' "$work/row-output"
    grep -Fq 'up workers reconnect and accept post-restart shares (#3375)' "$work/row-output"
)
printf '%s\n' 'PASS: a render-only apply on a stopped stack stays silent and stopped with or without workers, a restarting apply is verified, a failing or unreadable apply keeps its own verdict'
