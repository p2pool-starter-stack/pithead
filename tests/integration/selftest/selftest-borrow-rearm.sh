#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"
source "$HERE/../lib/borrow-fixture.sh"
source "$HERE/../lib/borrow-rearm.sh"

echo "== RigForge writes re-arm the borrowed pool before worker-dependent phases (#1994) =="
MAIN_SRC="$(sed -n '/^main() {$/,/^}$/p' "$HERE/../run.sh")"
control_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'run_rigforge_control ||' | cut -d: -f1)"
rearm_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'wait_borrow_rearm' | cut -d: -f1)"
lifecycle_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'run_lifecycle' | cut -d: -f1)"
subnet_line="$(printf '%s\n' "$MAIN_SRC" | grep -n 'run_subnet_scenario' | tail -n1 | cut -d: -f1)"
assert_eq "verified pool re-arm is after RigForge control and before lifecycle/subnet" \
    "$([ "$control_line" -lt "$rearm_line" ] && [ "$rearm_line" -lt "$lifecycle_line" ] && [ "$rearm_line" -lt "$subnet_line" ] && echo yes)" "yes"

drive_rearm() { # <ack: 0|1> -> request-exists|failure-count
    (
        IT_FAIL=0
        ack_on_wait="$1"
        it_fail() { IT_FAIL=$((IT_FAIL + 1)); }
        it_pass() { :; }
        wait_for() {
            shift 3
            [ "$ack_on_wait" = 1 ] && [ "$1" = _borrow_rearm_ack_matches ] && printf '%s' "$IT_BORROW_REARM_EXPECTED" >"$IT_BORROW_REARM_ACK"
            "$@"
        }
        d="$(mktemp -d)"
        trap 'rm -rf "$d"' EXIT
        IT_BORROW_REARM_REQUEST="$d/request"
        IT_BORROW_REARM_ACK="$d/ack"
        IT_BORROW_REARM_TOKEN=run-123
        wait_borrow_rearm || true
        printf '%s|%s\n' "$(test -f "$IT_BORROW_REARM_REQUEST" && echo yes)" "$IT_FAIL"
    )
}
assert_eq "acknowledged re-arm writes its request and stays green" "$(drive_rearm 1)" "yes|0"
assert_eq "missing re-arm acknowledgement blocks later phases" "$(drive_rearm 0)" "yes|1"

drive_wrong_ack() {
    (
        IT_FAIL=0
        it_fail() { IT_FAIL=$((IT_FAIL + 1)); }
        it_pass() { :; }
        wait_for() {
            shift 3
            "$@"
        }
        d="$(mktemp -d)"
        trap 'rm -rf "$d"' EXIT
        IT_BORROW_REARM_REQUEST="$d/request" IT_BORROW_REARM_ACK="$d/ack" IT_BORROW_REARM_TOKEN=run-123
        printf 'stale-run rearm' >"$IT_BORROW_REARM_ACK"
        wait_borrow_rearm || true
        printf '%s\n' "$IT_FAIL"
    )
}
assert_eq "a stale or different run's acknowledgement is refused" "$(drive_wrong_ack)" "1"

assert_eq "a replay from the same action and run cannot acknowledge a later request" "$(
    d="$(mktemp -d)"
    trap 'rm -rf "$d"' EXIT
    export IT_BORROW_REARM_REQUEST="$d/request" IT_BORROW_REARM_ACK="$d/ack" IT_BORROW_REARM_TOKEN=run-123
    _BORROW_REARM_SEQUENCE=1
    it_fail() { :; }
    it_pass() { :; }
    wait_for() {
        shift 3
        printf 'run-123 rotate-stratum 1' >"$IT_BORROW_REARM_ACK"
        "$@"
    }
    wait_borrow_rearm rotate-stratum
    echo $?
)" 1
assert_eq "the controller cannot observe a partially published request" "$(
    d="$(mktemp -d)"
    trap 'rm -rf "$d"' EXIT
    export IT_BORROW_REARM_REQUEST="$d/request" IT_BORROW_REARM_ACK="$d/ack" IT_BORROW_REARM_TOKEN=run-123
    printf old-request >"$d/request"
    printf() {
        [ ! -e "$d/request" ] || touch "$d/race"
        command printf "$@"
    }
    it_fail() { :; }
    it_pass() { :; }
    wait_for() {
        shift 3
        command printf '%s' "$IT_BORROW_REARM_EXPECTED" >"$IT_BORROW_REARM_ACK"
        "$@"
    }
    wait_borrow_rearm rotate-stratum || exit 1
    [ ! -e "$d/race" ] && echo atomic
)" atomic

assert_eq "a credential-rotation request names its action without the secret" "$(
    d="$(mktemp -d)"
    trap 'rm -rf "$d"' EXIT
    export IT_BORROW_REARM_REQUEST="$d/request" IT_BORROW_REARM_ACK="$d/ack" IT_BORROW_REARM_TOKEN=run-123
    it_fail() { :; }
    it_pass() { :; }
    wait_for() {
        shift 3
        printf '%s' "$IT_BORROW_REARM_EXPECTED" >"$IT_BORROW_REARM_ACK"
        "$@"
    }
    wait_borrow_rearm rotate-stratum
    cat "$IT_BORROW_REARM_REQUEST"
)" "run-123 rotate-stratum 1"

HANDLER_SRC="$(sed -n '/^handle_borrow_rearm() {/,/^}$/p' "$HERE/../lib/borrow-fixture.sh")"
controller_rearm_line="$(printf '%s\n' "$HANDLER_SRC" | grep -n 'repoint_miner ||' | cut -d: -f1)"
controller_workers_line="$(printf '%s\n' "$HANDLER_SRC" | grep -n 'wait_workers "$WORKERS"' | head -n1 | cut -d: -f1)"
controller_ack_line="$(printf '%s\n' "$HANDLER_SRC" | grep -n "cat > '\$ack.tmp'" | tail -n1 | cut -d: -f1)"
assert_eq "controller reloads and observes the worker before acknowledging re-arm" \
    "$([ "$controller_rearm_line" -lt "$controller_workers_line" ] && [ "$controller_workers_line" -le "$controller_ack_line" ] && echo yes)" "yes"

rearm_attempts() { # <attempt that finds the worker, or 0 for never>
    local t
    t="$(mktemp -d)"
    (
        eval "$HANDLER_SRC"
        on_bench() { case "$1" in "cat '"*) printf 'run-9 rearm 1' ;; *) cat >"$t/ack" ;; esac }
        repoint_miner() { echo x >>"$t/repoints"; }
        wait_workers() { [ "$(wc -l <"$t/repoints")" -eq "$1" ]; }
        step() { :; }
        warn() { :; }
        export WORKERS="$1"
        handle_borrow_rearm "$t/req" "$t/ack" run-9 >/dev/null 2>&1
        echo "rc=$? repoints=$(wc -l <"$t/repoints" | tr -d ' ') ack=$(cat "$t/ack" 2>/dev/null || echo none)"
    )
    rm -rf "$t"
}
assert_eq "re-arm restarts the rig again when the first attempt finds no worker" \
    "$(rearm_attempts 2)" "rc=0 repoints=2 ack=run-9 rearm 1"
assert_eq "re-arm gives up without acknowledging after four attempts" \
    "$(rearm_attempts 0)" "rc=1 repoints=4 ack=none"

d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
printf '%s' '{"pools":[{"url":"original.example:3333","user":"wallet","pass":"rig"}]}' >"$d/config.json"
cp "$d/config.json" "$d/config.json.e2e-orig.anchor"
export BENCH_HOST=bench.example MINER_XMRIG_CONFIG="$d/config.json" MINER_E2E_BACKUP_DIR="$d/bk" CI_RIG_RECOVERY_HOLD=1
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
assert_eq "re-arm makes the test stack the rendered primary pool" \
    "$(jq -r '.pools[0].url' "$d/config.json")" "bench.example:3333"
assert_eq "re-arm tags its injected pool for abort-safe recovery" \
    "$(jq -r '.pools[0]["rig-id"]' "$d/config.json")" "pithead-e2e"
assert_eq "re-arm reloads xmrig" "$(test -f "$d/reloaded" && echo yes)" "yes"
assert_eq "re-arm does not mint or replace the original restore anchor" \
    "$(find "$d" -name '*.e2e-orig.*' | awk 'END {print NR}')" "1"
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
assert_eq "a failed xmrig reload refuses the re-arm" "$(
    repoint_miner >/dev/null 2>&1
    echo $?
)" "1"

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
    "$(printf '%s' "$POOLS" | borrowed_stratum_pools bench.example true "$FP" "$d/pw" | jq -c '[.pools[] | [.pass, .tls, .["tls-fingerprint"]]]')" \
    "[[\"tls-secret\",true,\"$FP\"],[\"fallback\",null,null],[\"failover\",null,null],[\"tls-secret\",true,\"$FP\"]]"
assert_eq "a plaintext stack clears any stale pin" \
    "$(printf '%s' '{"pools":[{"url":"bench.example:3333","tls":true,"tls-fingerprint":"old"}]}' | borrowed_stratum_pools bench.example false "" "$d/pw" | jq -c '.pools[0] | [.tls, .["tls-fingerprint"]]')" \
    '[false,null]'
assert_eq "a config with no exact bench endpoint is refused" "$(
    printf '%s' '{"pools":[{"url":"bench.example.evil:3333","pass":"keep"}]}' | borrowed_stratum_pools bench.example false "" "$d/pw" >/dev/null 2>&1 || echo refused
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

rotate_ack() { # <rotate rc> -> rc|ack|workers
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
CI_RIG_RECOVERY_HOLD=0
rotate_borrowed_stratum_password
assert_rc "credential writes require the runner's durable-hold capability" "$?" 1
assert_eq "refused write leaves the restored borrowed password unchanged" "$(jq -r '.pools[0].pass' "$d/config.json")" rig

assert_rc "rotation without a controller transport fails closed" "$(
    IT_BORROW_REARM_REQUEST=""
    it_fail() { :; }
    wait_borrow_rearm rotate-stratum
    echo $?
)" 1

MINT_SRC="$(sed -n '/^    on_miner "install -d -m 700/,/^    step "miner config backed up/p' "$HERE/../e2e.sh")"
assert_eq "the mint extraction opens and closes" \
    "$(printf '%s\n' "$MINT_SRC" | sed -n '1p;$p' | awk '{print $1}' | tr '\n' ' ')" "on_miner step "
RECOVERY_SRC="$(sed -n '/^    local leftover borrowed/,/^    esac$/p' "$HERE/../e2e.sh")"
assert_eq "the recovery-block extraction opens and closes" \
    "$(printf '%s\n' "$RECOVERY_SRC" | sed -n '1p;$p' | awk '{print $1}' | tr '\n' ' ')" "local esac "

s="$(mktemp -d)"
trap 'rm -rf "$d" "$s"' EXIT
mkdir -p "$s/data" "$s/worker/xmrig/build"
printf '%s' '{"pools":[{"url":"original.example:3333"}]}' >"$s/worker/xmrig/build/config.json"
MINT_OUT="$(
    exec </dev/null
    MINER_HOST=rig1 MINER_XMRIG_CONFIG="$s/worker/xmrig/build/config.json" MINER_E2E_BACKUP_DIR="$s/data/e2e-backups"
    on_miner() { eval "$1"; }
    step() { :; }
    die() {
        echo "DIE $*"
        exit 1
    }
    miner_reload() { return 0; }
    miner_service_active() { return 0; }
    wait_for() {
        shift 3
        "$@"
    }
    eval "mint() { $MINT_SRC
}"
    mint
    echo "outside=$(find "$s/worker" -name '*.e2e-orig.*' | awk 'END {print NR}')"
    echo "dir_mode=$(ls -ld "$MINER_E2E_BACKUP_DIR" | awk '{print $1}')"
    mv "$s/worker/xmrig" "$s/worker/xmrig-20261109-044418"
    mkdir -p "$s/worker/xmrig/build"
    printf 'rendered-anew' >"$MINER_XMRIG_CONFIG"
    if restore_miner_config "$MINER_CFG_BACKUP"; then echo restored=yes; else echo restored=no; fi
    echo "bytes=$(cat "$MINER_XMRIG_CONFIG")"
    echo "pruned=$(test -f "$MINER_CFG_BACKUP" && echo no || echo yes)"
    echo "archive=$(find "$s/worker" -name '*.e2e-orig.*' | awk 'END {print NR}')"
)"
assert_eq "the mint keeps the anchor outside the whole RigForge worker tree (#3955)" \
    "$(printf '%s\n' "$MINT_OUT" | sed -n 's/^outside=//p')" "0"
assert_eq "the backup dir lands mode 700" \
    "$(printf '%s\n' "$MINT_OUT" | sed -n 's/^dir_mode=//p')" "drwx------"
assert_eq "the anchor survives the staged rebuild that archives the build dir (#3955)" \
    "$(printf '%s\n' "$MINT_OUT" | sed -n 's/^restored=//p')" "yes"
assert_eq "  and the restore puts the original bytes back under MINER_XMRIG_CONFIG" \
    "$(printf '%s\n' "$MINT_OUT" | sed -n 's/^bytes=//p')" '{"pools":[{"url":"original.example:3333"}]}'
assert_eq "  and the verified restore prunes the anchor" \
    "$(printf '%s\n' "$MINT_OUT" | sed -n 's/^pruned=//p')" "yes"
assert_eq "  and nothing named .e2e-orig. rides into the archived tree" \
    "$(printf '%s\n' "$MINT_OUT" | sed -n 's/^archive=//p')" "0"

drive_leftovers() {
    local i old_day=2 new_day=1
    [ "${4:-}" = old ] && {
        old_day=1
        new_day=2
    }
    CFGDIR="$(mktemp -d "$s/cfg.XXXXXX")"
    mkdir -p "$CFGDIR/e2e-backups"
    printf '%s' "$1" >"$CFGDIR/config.json"
    for ((i = 1; i <= $2; i++)); do
        printf '{"pools":[{"url":"old%s.example:3333"}]}' "$i" >"$CFGDIR/config.json.e2e-orig.2026110$old_day-0000$i"
    done
    for ((i = 1; i <= $3; i++)); do
        printf '{"pools":[{"url":"new%s.example:3333"}]}' "$i" >"$CFGDIR/e2e-backups/config.json.e2e-orig.2026110$new_day-0000$i"
    done
    OUT="$(
        exec </dev/null
        # shellcheck disable=SC2034,SC2329
        MINER_HOST=rig1 BENCH_HOST=bench.example
        MINER_XMRIG_CONFIG="$CFGDIR/config.json" MINER_E2E_BACKUP_DIR="$CFGDIR/e2e-backups"
        on_miner() { eval "$1"; }
        warn() { echo "WARN $*"; }
        die() { echo "DIE $*" && exit 1; }
        eval "recovery() { $RECOVERY_SRC; }"
        recovery
    )"
}
BORROWED='{"pools":[{"url":"pithead.example:3333"},{"url":"bench.example:3333","rig-id":"pithead-e2e"}]}'
leftover_count() { find "$CFGDIR" -name '*.e2e-orig.*' | awk 'END {print NR}'; }

drive_leftovers "$BORROWED" 0 2
assert_eq "a leftover borrow is restored from the oldest backup in the new location" \
    "$(jq -r '.pools[0].url' "$CFGDIR/config.json")" "new1.example:3333"
assert_eq "  and both locations are cleared once the bytes are back" "$(leftover_count)" "0"

drive_leftovers "$BORROWED" 2 0
assert_eq "a leftover found only in the old adjacent location still recovers (#3955)" \
    "$(jq -r '.pools[0].url' "$CFGDIR/config.json")" "old1.example:3333"
assert_eq "  and its backup is cleared" "$(leftover_count)" "0"

drive_leftovers "$BORROWED" 1 1
assert_eq "with backups in both locations the older one is the original" \
    "$(jq -r '.pools[0].url' "$CFGDIR/config.json")" "new1.example:3333"
assert_eq "  and every backup in both locations is pruned" "$(leftover_count)" "0"

drive_leftovers "$BORROWED" 1 1 old
assert_eq "  and the same holds when the old location holds the older backup" \
    "$(jq -r '.pools[0].url' "$CFGDIR/config.json")" "old1.example:3333"
assert_eq "  with both locations cleared" "$(leftover_count)" "0"

drive_leftovers '{"pools":[{"url":"pithead.example:3333"}]}' 1 1
assert_eq "a rig that is not borrowed keeps its config bytes" \
    "$(cat "$CFGDIR/config.json")" '{"pools":[{"url":"pithead.example:3333"}]}'
assert_eq "  and its stale backups are cleared from BOTH locations so oldest keeps meaning" "$(leftover_count)" "0"

drive_leftovers 'not json at all' 0 1
assert_eq "an unreadable config leaves the new-location backup alone" "$(leftover_count)" "1"
assert_eq "  and the silence is not reported as clean" "$(printf '%s\n' "$OUT" | grep -c 'untouched')" "1"

drive_scenario_rotation() { # <rig> <skip-mining> <hold> <rotate-rc> <override>...
    (
        # shellcheck disable=SC2034
        INTEGRATION_RUN_SUITE=1
        source "$HERE/../lib/run-matrix.sh"
        # shellcheck disable=SC2034
        BASELINE_CONFIG='{}' RIG_NAME="$1" SKIP_MINING_ASSERTS="$2" IT_FAIL=0
        CI_RIG_RECOVERY_HOLD="$3" ROTATE_RC="$4"
        shift 4
        OUT_DIR="$(mktemp -d)"
        trap 'rm -rf "$OUT_DIR"' EXIT
        it_log() { :; }
        it_step() { :; }
        it_pass() { :; }
        it_fail() { echo "failure:$1"; }
        pithead() { :; }
        push_config() { echo push; }
        wait_status_ok() { :; }
        wait_monero_synced() { :; }
        wait_pool_ready() { :; }
        wait_hashes_flowing() { echo hashes; }
        wait_tari_synced() { :; }
        wait_miner_running() { echo miner-wait; }
        wait_borrow_rearm() {
            echo "rearm:$1"
            [ "$1" != rotate-stratum ] || return "$ROTATE_RC"
        }
        assert_scenario() { echo assert; }
        restore_firewall_after_clearnet() { :; }
        capture_artifacts() { :; }
        {
            for override in "$@"; do
                run_scenario sparse "$override"
                echo end
            done
            finish_scenario_stratum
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
assert_eq "no reserved rig means no rotation" \
    "$(drive_scenario_rotation '' 0 1 0 "$PW")" "push,miner-wait,hashes,assert,end"
assert_eq "a run without mining asserts never rotates" \
    "$(drive_scenario_rotation rig1 1 1 0 "$PW")" "push,assert,end"
assert_eq "a run without the recovery hold never rotates" \
    "$(drive_scenario_rotation rig1 0 0 0 "$PW")" "push,miner-wait,hashes,assert,end"
assert_eq "a scenario without a stratum password never rotates" \
    "$(drive_scenario_rotation rig1 0 1 0 p2pool.pool=main)" "push,miner-wait,hashes,assert,end"

MAIN_SCENARIOS="$(sed -n '/^main() {$/,/^}$/p' "$HERE/../run.sh")"
scenario_loop_line="$(printf '%s\n' "$MAIN_SCENARIOS" | grep -n 'done < <(scenario_matrix)' | cut -d: -f1)"
finish_line="$(printf '%s\n' "$MAIN_SCENARIOS" | grep -n '^    finish_scenario_stratum$' | cut -d: -f1)"
assert_eq "the scenario credential is settled after the scenarios and before RigForge control and lifecycle" \
    "$([ "$scenario_loop_line" -lt "$finish_line" ] && [ "$finish_line" -lt "$control_line" ] && [ "$finish_line" -lt "$lifecycle_line" ] && echo yes)" "yes"

echo "selftest-borrow-rearm: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
