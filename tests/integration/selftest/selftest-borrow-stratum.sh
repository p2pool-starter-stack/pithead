#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"
source "$HERE/../lib/borrow-fixture.sh"
source "$HERE/../lib/borrow-rearm.sh"

echo "== The borrowed rig's stratum credential follows the live stack (#4371) =="
HANDLER_SRC="$(sed -n '/^handle_borrow_rearm() {/,/^}$/p' "$HERE/../lib/borrow-fixture.sh")"
MAIN_SRC="$(sed -n '/^main() {$/,/^}$/p' "$HERE/../run.sh")"
control_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'run_rigforge_control ||' | cut -d: -f1)"
lifecycle_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'run_lifecycle' | cut -d: -f1)"

d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
printf '%s' '{"pools":[{"url":"original.example:3333","user":"wallet","pass":"rig"}]}' >"$d/config.json"
export BENCH_HOST=bench.example MINER_XMRIG_CONFIG="$d/config.json" CI_RIG_RECOVERY_HOLD=1
on_miner() { eval "$1"; }
miner_reload() { : >"$d/reloaded"; }
miner_service_active() { return 0; }
wait_for() {
    shift 3
    "$@"
}
step() { :; }
warn() { :; }
repoint_miner
mkdir "$d/bench"
export E2E_DIR="$d/bench"
on_bench() { eval "$1"; }
printf '%s\n' PROXY_STRATUM_PASSWORD=new-secret PROXY_STRATUM_TLS=false >"$E2E_DIR/.env"
MINER_ROTATE_CFG_BACKUP="$d/config.json.e2e-rotate"
rm -f "$d/reloaded"
rotate_borrowed_stratum_password
assert_rc "credential rotation succeeds against the bench pool" "$?" 0
assert_eq "credential rotation changes only the borrowed test pool password" \
    "$(jq -c '[.pools[] | [.url, .pass]]' "$d/config.json")" '[["bench.example:3333","new-secret"],["original.example:3333","rig"]]'
assert_eq "credential rotation reloads xmrig" "$(test -f "$d/reloaded" && echo yes)" yes
rm -f "$d/reloaded"
rotate_borrowed_stratum_password
assert_rc "an unchanged credential is accepted" "$?" 0
assert_eq "an unchanged credential neither rewrites nor restarts xmrig" "$(test -f "$d/reloaded" && echo restarted || echo untouched)" untouched
mkdir "$d/inherited"
printf '%s' '{"pools":[{"url":"bench.example:3333","tls":false,"pass":"new-secret"},{"url":"original.example:3333","pass":"rig"}]}' >"$d/inherited/config.json"
cp "$d/inherited/config.json" "$d/inherited/before"
assert_eq "an inherited matching credential is neither rewritten, backed up nor restarted" "$(
    MINER_XMRIG_CONFIG="$d/inherited/config.json" MINER_ROTATE_CFG_BACKUP="$d/inherited/config.json.e2e-rotate"
    miner_reload() { : >"$d/inherited/reloaded"; }
    rotate_borrowed_stratum_password &&
        cmp -s "$d/inherited/config.json" "$d/inherited/before" &&
        test ! -e "$d/inherited/config.json.e2e-rotate" && test ! -e "$d/inherited/reloaded" && echo untouched
)" untouched
restore_borrowed_stratum_password
assert_eq "verified config and service restoration clears the phase anchor" "$MINER_ROTATE_CFG_BACKUP" ""
assert_eq "credential rotation restores the exact borrowed config" \
    "$(jq -r '.pools[0].pass' "$d/config.json")" "rig"
cp "$d/config.json" "$d/before-noop-restore"
MINER_ROTATE_CFG_BACKUP="$d/config.json.e2e-rotate"
restore_borrowed_stratum_password
assert_rc "a restore after a rotation that never wrote is a verified no-op" "$?" 0
assert_eq "  and it leaves the borrowed config alone" "$(cmp -s "$d/config.json" "$d/before-noop-restore" && echo same)" same
assert_eq "  and it clears the anchor name" "$MINER_ROTATE_CFG_BACKUP" ""

miner_reload() { return 1; }
printf '%s\n' PROXY_STRATUM_PASSWORD=second-secret >"$E2E_DIR/.env"
MINER_ROTATE_CFG_BACKUP="$d/config.json.e2e-rotate"
rotate_borrowed_stratum_password || true
restore_borrowed_stratum_password >/dev/null 2>&1
assert_rc "failed service restoration refuses acknowledgement" "$?" 1
assert_eq "failed service restoration retains the exact restore anchor" "$(test -f "$MINER_ROTATE_CFG_BACKUP" && echo yes)" yes
miner_reload() { return 0; }
miner_service_active() { return 1; }
restore_borrowed_stratum_password >/dev/null 2>&1
assert_rc "a restart exit zero without active service is not restoration" "$?" 1
assert_eq "inactive service still retains its recovery anchor" "$(test -f "$MINER_ROTATE_CFG_BACKUP" && echo yes)" yes
miner_service_active() { return 0; }
restore_borrowed_stratum_password >/dev/null 2>&1
miner_service_active() { return 0; }

POOLS='{"pools":[{"url":"bench.example:3333","tls":false,"pass":"x"},{"url":"stratum+tcp://bench.example.evil:3333","pass":"fallback"},{"url":"bench.example:3399","rig-id":"pithead-e2e-failover","pass":"failover"},{"url":"stratum+ssl://Bench.Example:3333","pass":"y"}]}'
FP="$(printf 'a%.0s' $(seq 64))"
printf 'tls-secret' >"$d/pw"
assert_eq "a TLS stack pins its fingerprint on every exact bench endpoint and nowhere else" \
    "$(printf '%s' "$POOLS" | borrowed_stratum_pools bench.example true "$FP" "$d/pw" 3333 | jq -c '[.pools[] | [.pass, .tls, .["tls-fingerprint"]]]')" \
    "[[\"tls-secret\",true,\"$FP\"],[\"fallback\",null,null],[\"failover\",null,null],[\"tls-secret\",true,\"$FP\"]]"
assert_eq "a plaintext stack clears any stale pin" \
    "$(printf '%s' '{"pools":[{"url":"bench.example:3333","tls":true,"tls-fingerprint":"old"}]}' | borrowed_stratum_pools bench.example false "" "$d/pw" 3333 | jq -c '.pools[0] | [.tls, .["tls-fingerprint"]]')" \
    '[false,null]'
assert_eq "a config with no exact bench endpoint is refused" "$(
    printf '%s' '{"pools":[{"url":"bench.example.evil:3333","pass":"keep"}]}' | borrowed_stratum_pools bench.example false "" "$d/pw" 3333 >/dev/null 2>&1 || echo refused
)" refused

printf '%s\n' PROXY_STRATUM_PASSWORD=tls-secret PROXY_STRATUM_TLS=true STRATUM_TLS_FINGERPRINT=not-a-fingerprint >"$E2E_DIR/.env"
MINER_ROTATE_CFG_BACKUP="$d/config.json.e2e-rotate"
cp "$d/config.json" "$d/before-bad-pin"
rotate_borrowed_stratum_password
assert_rc "a TLS stack without a valid fingerprint is never sent the credential" "$?" 1
assert_eq "  and the borrowed config is untouched" "$(cmp -s "$d/config.json" "$d/before-bad-pin" && echo same)" same
printf '%s\n' PROXY_STRATUM_PASSWORD=tls-secret PROXY_STRATUM_TLS=true "STRATUM_TLS_FINGERPRINT=$FP" >"$E2E_DIR/.env"
rotate_borrowed_stratum_password
assert_eq "a TLS stack's rotation switches the bench pool to the pinned TLS endpoint" \
    "$(jq -c '.pools[0] | [.pass, .tls, .["tls-fingerprint"] == $fp]' --arg fp "$FP" "$d/config.json")" '["tls-secret",true,true]'
restore_borrowed_stratum_password

printf '%s\n' PROXY_STRATUM_PASSWORD=held-secret PROXY_STRATUM_TLS=false >"$E2E_DIR/.env"
MINER_ROTATE_CFG_BACKUP="$d/config.json.e2e-rotate"
cp "$d/config.json" "$d/before-no-hold"
rm -f "$d/reloaded"
miner_reload() { : >"$d/reloaded"; }
CI_RIG_RECOVERY_HOLD=0
rotate_borrowed_stratum_password
assert_rc "credential writes require the runner's durable-hold capability" "$?" 1
assert_eq "refused write leaves the borrowed config, its anchor and the miner untouched" \
    "$(cmp -s "$d/config.json" "$d/before-no-hold" && test ! -e "$MINER_ROTATE_CFG_BACKUP" && test ! -e "$d/reloaded" && echo untouched)" untouched
CI_RIG_RECOVERY_HOLD=1
rotate_borrowed_stratum_password
assert_rc "the same fixture accepts the write once the runner holds the rig" "$?" 0
assert_eq "  and the credential reaches the bench pool" "$(jq -r '.pools[0].pass' "$d/config.json")" held-secret
restore_borrowed_stratum_password

TWO_PORTS='{"pools":[{"url":"bench.example:4444","tls":false,"pass":"primary"},{"url":"bench.example:3333","tls":false,"pass":"other"}]}'
drive_port() {
    local t
    t="$(mktemp -d)"
    (
        printf '%s\n' "STRATUM_PORT=$1" PROXY_STRATUM_PASSWORD=port-secret PROXY_STRATUM_TLS=false >"$t/.env"
        printf '%s' "$TWO_PORTS" >"$t/config.json"
        E2E_DIR="$t" MINER_XMRIG_CONFIG="$t/config.json" MINER_ROTATE_CFG_BACKUP="$t/anchor"
        miner_reload() { : >"$t/reloaded"; }
        rotate_borrowed_stratum_password
        echo "rc=$? $(jq -c '[.pools[].pass]' "$t/config.json") $(test -e "$t/reloaded" && echo reloaded || echo untouched)"
    )
    rm -rf "$t"
}
assert_eq "a stack on port 4444 sends the credential to that port only" "$(drive_port 4444)" 'rc=0 ["port-secret","other"] reloaded'
assert_eq "a stack on port 3333 sends the credential to that port only" "$(drive_port 3333)" 'rc=0 ["primary","port-secret"] reloaded'
assert_eq "a stack on a port no pool uses sends the credential nowhere" "$(drive_port 5555)" 'rc=1 ["primary","other"] untouched'
assert_eq "an unreadable stack port sends the credential nowhere" "$(drive_port 33x)" 'rc=1 ["primary","other"] untouched'

drive_interrupted_write() {
    local t
    t="$(mktemp -d)"
    (
        mkdir "$t/bin"
        printf '#!/bin/sh\n%s\n' "$2" >"$t/bin/$1"
        chmod 700 "$t/bin/$1"
        printf '%s\n' PROXY_STRATUM_PASSWORD=staged-secret PROXY_STRATUM_TLS=false >"$t/.env"
        printf '%s' '{"pools":[{"url":"bench.example:3333","tls":false,"pass":"rig"}]}' >"$t/config.json"
        touch "$t/config.json.e2e.tmp"
        chmod 644 "$t/config.json.e2e.tmp"
        E2E_DIR="$t" MINER_XMRIG_CONFIG="$t/config.json" MINER_ROTATE_CFG_BACKUP="$t/anchor"
        on_miner() { case "$1" in *e2e-stage*) PATH="$t/bin:$PATH" sh -c "$1" ;; *) eval "$1" ;; esac }
        miner_reload() { : >"$t/reloaded"; }
        rotate_borrowed_stratum_password 2>/dev/null
        echo "rc=$? pass=$(jq -r '.pools[0].pass' "$t/config.json") exposed=$(grep -rl staged-secret "$t" --exclude=.env | wc -l | tr -d ' ') staged=$(find "$t" -name '*e2e-stage*' | wc -l | tr -d ' ') $(test -e "$t/reloaded" && echo reloaded || echo untouched) mode=$(cat "$t/mode" 2>/dev/null)"
    )
    rm -rf "$t"
}
STAGED_MODE='for f in "${0%/bin/*}"/config.json.e2e-stage.*; do ls -l "$f" | cut -c1-10 >"${0%/bin/*}/mode"; done'
assert_eq "a failed rename leaves no copy of the credential, even beside a stale readable file" \
    "$(drive_interrupted_write mv "$STAGED_MODE; exit 1")" "rc=1 pass=rig exposed=0 staged=0 untouched mode=-rw-------"
assert_eq "a write cut short is discarded instead of installed" \
    "$(drive_interrupted_write cat 'head -c 60')" "rc=1 pass=rig exposed=0 staged=0 untouched mode="
assert_eq "a terminated write leaves no copy of the credential" \
    "$(drive_interrupted_write mv "$STAGED_MODE; kill -TERM \$PPID; sleep 0.2; exit 1")" "rc=1 pass=rig exposed=0 staged=0 untouched mode=-rw-------"

drive_pool_rewrite() {
    local t
    t="$(mktemp -d)"
    (
        mkdir "$t/bin"
        printf '#!/bin/sh\n%s\n' "$2" >"$t/bin/mv"
        chmod 700 "$t/bin/mv"
        printf '%s' '{"pools":[{"url":"bench.example:3333","pass":"staged-secret"}]}' >"$t/config.json"
        chmod 600 "$t/config.json"
        MINER_XMRIG_CONFIG="$t/config.json"
        on_miner() { PATH="$t/bin:$PATH" sh -c "$1"; }
        miner_reload() { : >"$t/reloaded"; }
        "$1" 3399 2>/dev/null
        echo "rc=$? $(jq -c '[.pools[] | [.url, .pass]]' "$t/config.json") files=$(grep -rl staged-secret "$t" | wc -l | tr -d ' ') $(test -e "$t/reloaded" && echo reloaded || echo untouched) mode=$(cat "$t/mode" 2>/dev/null)"
    )
    rm -rf "$t"
}
for rewrite in repoint_miner failover_miner_pool; do
    assert_eq "$rewrite leaves no copy of the credential after a failed rename" "$(drive_pool_rewrite "$rewrite" "$STAGED_MODE; exit 1")" \
        'rc=1 [["bench.example:3333","staged-secret"]] files=1 untouched mode=-rw-------'
done
assert_eq "the failover pool is added without the stack's credential" "$(drive_pool_rewrite failover_miner_pool 'exec /bin/mv "$@"')" \
    'rc=0 [["bench.example:3399",null],["bench.example:3333","staged-secret"]] files=1 reloaded mode='
assert_eq "every rewrite of the borrowed miner's config is staged" "$(grep -c 'e2e\.tmp' "$HERE/../e2e.sh" "$HERE/../lib/borrow-fixture.sh" | cut -d: -f2 | tr '\n' ' ')" "0 0 "

rotate_ack() {
    local t
    t="$(mktemp -d)"
    (
        eval "$HANDLER_SRC"
        on_bench() { case "$1" in "cat '"*) printf 'run-9 rotate-stratum 1' ;; *) cat >"$t/ack" ;; esac }
        rotate_borrowed_stratum_password() { return "$ROTATE_RESULT"; }
        wait_workers() { : >"$t/workers"; }
        ROTATE_RESULT="$1"
        handle_borrow_rearm "$t/req" "$t/ack" run-9 >/dev/null 2>&1
        echo "$?|$(cat "$t/ack" 2>/dev/null || echo none)|$(test -e "$t/workers" && echo waited || echo none)"
    )
    rm -rf "$t"
}
assert_eq "the controller acknowledges a verified credential change without waiting for workers" \
    "$(rotate_ack 0)" "0|run-9 rotate-stratum 1|none"
assert_eq "a failed credential change is never acknowledged" "$(rotate_ack 1)" "1|none|none"

drive_scenario_rotation() {
    (
        # shellcheck disable=SC2034
        INTEGRATION_RUN_SUITE=1
        source "$HERE/../lib/run-matrix.sh"
        # shellcheck disable=SC2034
        BASELINE_CONFIG="${BASELINE:-{\}}" RIG_NAME="$1" SKIP_MINING_ASSERTS="$2" IT_FAIL=0
        CI_RIG_RECOVERY_HOLD="$3" ROTATE_RC="$4"
        # shellcheck disable=SC2034
        IT_BORROW_REARM_REQUEST=request IT_BORROW_REARM_ACK=ack IT_BORROW_REARM_TOKEN=run-9
        shift 4
        OUT_DIR="$(mktemp -d)"
        trap 'rm -rf "$OUT_DIR"' EXIT
        it_log() { :; }
        it_step() { :; }
        it_pass() { :; }
        it_fail() { echo "failure:$1"; }
        pithead() { [ "${FINISHING:-0}" = 0 ] || return "${BASELINE_RC:-0}"; }
        push_config() {
            echo push
            [ "${FINISHING:-0}" = 0 ] || return "${PUSH_RC:-0}"
        }
        wait_status_ok() { [ "${FINISHING:-0}" = 0 ] || return "${STATUS_RC:-0}"; }
        wait_monero_synced() { :; }
        wait_pool_ready() { :; }
        wait_hashes_flowing() { echo hashes; }
        wait_tari_synced() { :; }
        wait_miner_running() { echo miner-wait; }
        wait_borrow_rearm() {
            echo "rearm:$1"
            [ "$1" != rotate-stratum ] || return "$ROTATE_RC"
            return "${RESTORE_RC:-0}"
        }
        assert_scenario() { echo assert; }
        restore_firewall_after_clearnet() { :; }
        capture_artifacts() { :; }
        {
            for override in "$@"; do
                run_scenario sparse "$override"
                echo end
            done
            FINISHING=1
            finish_scenario_stratum || echo gated
        } | sed "/^$/d" | paste -sd, -
    )
}
PW=p2pool.stratum_password=auto
assert_eq "a stratum-password scenario rotates the rig before the miner wait and keeps it until the stack drops the password" \
    "$(drive_scenario_rotation rig1 0 1 0 "$PW" p2pool.pool=main)" \
    "push,rearm:rotate-stratum,miner-wait,hashes,assert,end,push,rearm:restore-stratum,miner-wait,hashes,assert,end"
assert_eq "a password scenario last re-applies the baseline and restores the rig before later phases" \
    "$(drive_scenario_rotation rig1 0 1 0 p2pool.pool=main "$PW")" \
    "push,miner-wait,hashes,assert,end,push,rearm:rotate-stratum,miner-wait,hashes,assert,end,push,rearm:restore-stratum"
assert_eq "consecutive password scenarios ask for the credential again and restore once" \
    "$(drive_scenario_rotation rig1 0 1 0 "$PW" "$PW")" \
    "push,rearm:rotate-stratum,miner-wait,hashes,assert,end,push,rearm:rotate-stratum,miner-wait,hashes,assert,end,push,rearm:restore-stratum"
assert_eq "an unacknowledged rotation is still followed by a restore request" \
    "$(drive_scenario_rotation rig1 0 1 1 "$PW")" \
    "push,rearm:rotate-stratum,miner-wait,hashes,assert,end,push,rearm:restore-stratum"
ROTATED="push,rearm:rotate-stratum,miner-wait,hashes,assert,end,push"
BASE_FAIL="failure:baseline re-applied after the scenarios"
AUTH_BASELINE='{"p2pool":{"stratum_password":"auto","stratum_tls":false}}'
assert_eq "a failed baseline write is recorded, the rig restored and later phases gated" \
    "$(PUSH_RC=1 && drive_scenario_rotation rig1 0 1 0 "$PW")" "$ROTATED,$BASE_FAIL,rearm:restore-stratum,gated"
assert_eq "a failed baseline apply is recorded, the rig restored and later phases gated" \
    "$(BASELINE_RC=1 && drive_scenario_rotation rig1 0 1 0 "$PW")" "$ROTATED,$BASE_FAIL,rearm:restore-stratum,gated"
assert_eq "a baseline that never reports OK is recorded, the rig restored and later phases gated" \
    "$(STATUS_RC=1 && drive_scenario_rotation rig1 0 1 0 "$PW")" "$ROTATED,$BASE_FAIL,rearm:restore-stratum,gated"
assert_eq "an unverified rig restore gates later phases" \
    "$(RESTORE_RC=1 && drive_scenario_rotation rig1 0 1 0 "$PW")" "$ROTATED,rearm:restore-stratum,gated"
assert_eq "an authenticated baseline that fails to apply restores the rig instead of rotating it again" \
    "$(BASELINE="$AUTH_BASELINE" BASELINE_RC=1 && drive_scenario_rotation rig1 0 1 0 "$PW")" "$ROTATED,$BASE_FAIL,rearm:restore-stratum,gated"
assert_eq "an authenticated baseline that applies restores the rig, then checks its credential" \
    "$(BASELINE="$AUTH_BASELINE" && drive_scenario_rotation rig1 0 1 0 "$PW")" "$ROTATED,rearm:restore-stratum,rearm:rotate-stratum"
assert_eq "no reserved rig means no rotation" \
    "$(drive_scenario_rotation '' 0 1 0 "$PW")" "push,miner-wait,hashes,assert,end"
assert_eq "a run without mining asserts never rotates" \
    "$(drive_scenario_rotation rig1 1 1 0 "$PW")" "push,assert,end"
assert_eq "a run without the recovery hold refuses the password scenario before any change" \
    "$(drive_scenario_rotation rig1 0 0 0 "$PW")" "failure:authenticated scenario has a reserved miner credential transport,end"
assert_eq "a scenario without a stratum password never rotates" \
    "$(drive_scenario_rotation rig1 0 1 0 p2pool.pool=main)" "push,miner-wait,hashes,assert,end"

scenario_loop_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'done < <(scenario_matrix)' | cut -d: -f1)"
finish_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'if ! finish_scenario_stratum; then' | cut -d: -f1)"
assert_eq "the scenario credential is settled after the scenarios and before RigForge control and lifecycle" \
    "$([ "$scenario_loop_line" -lt "$finish_line" ] && [ "$finish_line" -lt "$control_line" ] && [ "$finish_line" -lt "$lifecycle_line" ] && echo yes)" "yes"

GATE_SRC="$(printf '%s\n' "$MAIN_SRC" | sed -n '/^    local rig_control_ok=1/,/run_failover_view$/p')"
drive_gate() {
    (
        for flag in $(printf '%s\n' "$GATE_SRC" | grep -o 'RUN_[A-Z_]*[A-Z]' | sort -u); do printf -v "$flag" 1; done
        eval "finish_scenario_stratum() { return $1; }"
        it_skip_phase() { echo "skip:$1"; }
        it_fail() { echo "failure:$1"; }
        wait_borrow_rearm() { :; }
        for fn in $(printf '%s\n' "$GATE_SRC" | grep -oE '\brun_[a-z0-9_]+' | sort -u); do eval "$fn() { echo ran; }"; done
        eval "gate() { $GATE_SRC
        }"
        gate
    )
}
assert_eq "the gate harness sees every later phase run on a verified baseline" \
    "$(drive_gate 0 | sort | uniq -c | awk '{print $2, ($1 > 14 ? "all" : $1)}')" "ran all"
assert_eq "an unverified baseline runs no later phase and reports each one as skipped" \
    "$(drive_gate 1 | sort | tr '\n' ' ')" \
    "skip:alert-egress skip:auth-fail-closed skip:failover-view skip:fault-injection skip:hardening skip:lifecycle skip:mergemine-localnet skip:mergemine-submit skip:monero-stranded skip:reset-dashboard skip:rigforge skip:rigforge-control skip:rotate-onion skip:rotate-secrets skip:stratum-tls-repair skip:subnet skip:svc-restart skip:tari-stranded skip:xvb-routing "

echo "selftest-borrow-stratum: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
