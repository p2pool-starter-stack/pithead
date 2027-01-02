#!/usr/bin/env bash
# shellcheck disable=SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"

echo "== the borrow moves a root-run rig and the worker gate names it (#3972) =="
reload_rc() {
    (
        source "$HERE/../lib/borrow-fixture.sh"
        pid=100 restart_ok="$1" stopstart_ok="$2" moves="$3" user_ok="$4" blind="${5:-0}" probe="$(mktemp)"
        trap 'rm -f "$probe"' EXIT
        on_miner() { eval "$1"; }
        sleep() { :; }
        systemctl() {
            case "$*" in
            *"show -p MainPID"*)
                { [ "$blind" = 1 ] || { [ "$blind" = 2 ] && [ "$1" = --user ]; }; } && [ ! -s "$probe" ] && {
                    echo x >"$probe"
                    return 1
                }
                echo "$pid"
                ;;
            "--user restart xmrig")
                [ "$user_ok" != 0 ] && {
                    [ "$user_ok" = 1 ] && pid=300
                    true
                }
                ;;
            esac
        }
        sudo() {
            shift
            [ "$1" != -l ] || {
                [ "$3" != start ] || [ "$stopstart_ok" != 4 ]
                return
            }
            case "$2" in
            restart)
                [ "$restart_ok" != 0 ] && {
                    [ "$restart_ok" = 1 ] && pid=200
                    true
                }
                ;;
            stop) [ "$stopstart_ok" != 0 ] ;;
            start)
                [ "$stopstart_ok" != 4 ] || return 1
                [ "$stopstart_ok" = 3 ] && [ -z "${started_once:-}" ] && {
                    started_once=1
                    return 1
                }
                [ "$stopstart_ok" = 1 ] || [ "$stopstart_ok" = 3 ] && {
                    [ "$moves" = 1 ] && pid=200
                    [ "$moves" = 2 ] && pid=0
                    true
                }
                ;;
            esac
        }
        pkill() { return 0; }
        miner_reload
        echo $?
    )
}
assert_eq "stop then start reloads a root-run xmrig when restart is refused" "$(reload_rc 0 1 1 0 0)" 0
assert_eq "a start that leaves the same MainPID is not a reload" "$(reload_rc 0 1 0 0 0)" 1
assert_eq "a stop that succeeds with a failed start fails loudly" "$(reload_rc 0 2 1 1 0)" 1
assert_eq "one failed start after a stop is retried and reloads" "$(reload_rc 0 3 1 0)" 0
assert_eq "a user unit restart that moves its MainPID is a reload" "$(reload_rc 0 0 0 1 0)" 0
assert_eq "refused restart, refused stop and no user unit fail loudly" "$(reload_rc 0 0 0 0 0)" 1
assert_eq "a permitted restart that moves the MainPID is a reload" "$(reload_rc 1 0 0 0)" 0
assert_eq "a permitted restart that leaves the same MainPID is not a reload" "$(reload_rc 2 0 0 0)" 1
assert_eq "a start that leaves the unit without a MainPID is not a reload" "$(reload_rc 0 1 2 0)" 1
assert_eq "a user unit restart that leaves the same MainPID is not a reload" "$(reload_rc 0 0 0 2)" 1

assert_eq "an unreadable first MainPID is not a baseline a restart can move from" "$(reload_rc 2 0 0 0 1)" 1
assert_eq "an unreadable first user-unit MainPID is not a baseline a restart can move from" "$(reload_rc 0 0 0 1 2)" 1
assert_eq "a stop is not issued when the matching start is denied" "$(
    (
        source "$HERE/../lib/borrow-fixture.sh"
        pid=100 stopstart_ok=4
        on_miner() { eval "$1"; }
        sleep() { :; }
        systemctl() { case "$*" in *"show -p MainPID"*) echo "$pid" ;; esac }
        sudo() {
            shift
            [ "$1" != -l ] || {
                [ "$3" != start ]
                return
            }
            case "$2" in
            stop) pid=0 ;;
            start) return 1 ;;
            *) return 1 ;;
            esac
        }
        miner_reload
        echo "$?|$pid"
    )
)" "1|100"
assert_eq "a restore under a denied start fails with the backup kept and the miner still running" "$(
    (
        source "$HERE/../lib/borrow-fixture.sh"
        d="$(mktemp -d)"
        trap 'rm -f "$d"/*; rmdir "$d"' EXIT
        printf old >"$d/bak"
        printf new >"$d/cfg"
        MINER_XMRIG_CONFIG="$d/cfg"
        pid=100
        on_miner() { eval "$1"; }
        sleep() { :; }
        systemctl() { case "$*" in *"show -p MainPID"*) echo "$pid" ;; esac }
        sudo() {
            shift
            [ "$1" != -l ] || {
                [ "$3" != start ]
                return
            }
            case "$2" in
            stop) pid=0 ;;
            *) return 1 ;;
            esac
        }
        restore_miner_config "$d/bak"
        echo "$?|$pid|$(test -f "$d/bak" && echo kept)|$(cat "$d/cfg")"
    )
)" "1|100|kept|old"

worker_gate() {
    (
        source "$HERE/../lib/borrow-fixture.sh"
        rows="$1" gate_name="$2"
        ok() { :; }
        warn() { :; }
        FAKE_NOW=0
        sleep() { FAKE_NOW=$((FAKE_NOW + 2)); }
        date() { echo "$FAKE_NOW"; }
        polls="$(mktemp)"
        trap 'rm -f "$polls"' EXIT
        curl() {
            local n shares
            echo x >>"$polls"
            n="$(wc -l <"$polls" | tr -d ' ')"
            read -r -a shares <<<"${SHARES:-0}"
            [ "$n" -le "${#shares[@]}" ] || n="${#shares[@]}"
            printf '{"last_update":"%s","proxy_workers":1,"workers":%s}' "${SNAPSHOT:-$(wc -l <"$polls" | tr -d ' ')}" "${rows//@N@/${shares[n - 1]}}"
        }
        on_bench() {
            [ -z "$gate_name" ] || case "$1" in *"$gate_name"*) return 1 ;; esac
            eval "$1"
        }
        wait_workers 1 5 "$2" >/dev/null
        echo $?
    )
}
assert_eq "every re-arm attempt waits for the borrowed rig by name" "$(
    (
        source "$HERE/../lib/borrow-fixture.sh"
        seen="$(mktemp)"
        cfg="$(mktemp)"
        trap 'rm -f "$seen" "$cfg"' EXIT
        printf '%s' '{"pools":[{"url":"bench.example:3333","rig-id":"rig7"}]}' >"$cfg"
        BENCH_HOST=bench.example MINER_XMRIG_CONFIG="$cfg"
        on_bench() { if [ "$1" = "cat 'req'" ]; then echo "run-1 rearm 1"; else cat >/dev/null; fi; }
        on_miner() { eval "$1"; }
        miner_reload() { :; }
        step() { :; }
        warn() { :; }
        wait_workers() {
            echo "$3" >>"$seen"
            [ "$(wc -l <"$seen")" -ge 2 ]
        }
        WORKERS=1
        handle_borrow_rearm req ack run-1 >/dev/null
        sort -u "$seen" | tr '\n' ' '
        wc -l <"$seen" | tr -d ' '
    ) | tr '\n' ' '
)" "rig7 2 "
assert_eq "another online worker does not satisfy the named-rig gate" \
    "$(worker_gate '[{"name":"other","status":"online","mining":{"state":"mining_here"}}]' pithead-e2e)" 1
assert_eq "an offline worker of the borrowed name does not satisfy the gate" \
    "$(worker_gate '[{"name":"pithead-e2e","status":"offline","mining":{"state":"mining_here"}}]' pithead-e2e)" 1
assert_eq "the borrowed rig online with unknown mining state and no new share does not satisfy the gate" \
    "$(worker_gate '[{"name":"other","status":"online"},{"name":"pithead-e2e","status":"online","accepted":7}]' pithead-e2e)" 1
assert_eq "the borrowed rig online with unknown mining state and a new share satisfies the gate" \
    "$(SHARES="7 7 8" worker_gate '[{"name":"pithead-e2e","status":"online","accepted":@N@}]' pithead-e2e)" 0
assert_eq "a share counted before the first fresh snapshot is not progress after the restart" \
    "$(SHARES="7 9 9" worker_gate '[{"name":"pithead-e2e","status":"online","accepted":@N@}]' pithead-e2e)" 1
assert_eq "a share after the proxy's count restarted is progress" \
    "$(SHARES="7 9 0 1" worker_gate '[{"name":"pithead-e2e","status":"online","accepted":@N@}]' pithead-e2e)" 0
assert_eq "a mining-here verdict from the snapshot taken before the restart does not satisfy the gate" \
    "$(SNAPSHOT=stale worker_gate '[{"name":"pithead-e2e","status":"online","mining":{"state":"mining_here"}}]' pithead-e2e)" 1
assert_eq "a proxy worker count from the snapshot taken before the restart does not satisfy the gate" "$(SNAPSHOT=stale worker_gate '[]' '')" 1
assert_eq "the borrowed rig online but mining on its backup pool does not satisfy the gate" \
    "$(worker_gate '[{"name":"pithead-e2e","status":"online","mining":{"state":"on_backup"}}]' pithead-e2e)" 1
assert_eq "the borrowed rig online but not connected to this stack does not satisfy the gate" \
    "$(worker_gate '[{"name":"pithead-e2e","status":"online","mining":{"state":"not_connected"}}]' pithead-e2e)" 1
assert_eq "the borrowed rig online and mining here satisfies the gate" \
    "$(worker_gate '[{"name":"other","status":"online"},{"name":"pithead-e2e","status":"online","mining":{"state":"mining_here"}}]' pithead-e2e)" 0
assert_eq "without a name the gate counts proxy workers" "$(worker_gate '[]' '')" 0
repoint_existing() {
    source "$HERE/../lib/borrow-fixture.sh"
    d2="$(mktemp -d)"
    printf '%s' "$1" >"$d2/c.json"
    BENCH_HOST=bench.example MINER_XMRIG_CONFIG="$d2/c.json"
    on_miner() { eval "$1"; }
    step() { :; }
    warn() { :; }
    miner_reload() { :; }
    repoint_miner
    printf '%s|%s' "$(jq -r '.pools[0]["rig-id"]' "$d2/c.json")" "$MINER_WORKER_NAME"
    rm -rf "$d2"
}
assert_eq "the rig's own bench pool keeps its rig-id and the gate waits for that name" \
    "$(repoint_existing '{"pools":[{"url":"bench.example:3333","user":"w","rig-id":"rig7"}]}')" "rig7|rig7"
assert_eq "an untagged own bench pool stays untagged and the gate waits for its stratum user" \
    "$(repoint_existing '{"pools":[{"url":"bench.example:3333","user":"rig7"}]}')" "null|rig7"
assert_eq "an empty rig-id gates on the stratum user" \
    "$(repoint_existing '{"pools":[{"url":"bench.example:3333","user":"rig7","rig-id":""}]}')" "|rig7"
assert_eq "a bench pool with neither rig-id nor user falls back to the count" \
    "$(repoint_existing '{"pools":[{"url":"bench.example:3333"}]}')" "null|"
assert_eq "an inserted bench pool is tagged and the gate waits for pithead-e2e" \
    "$(repoint_existing '{"pools":[{"url":"own.example:3333","user":"w","rig-id":"rig7"}]}')" "pithead-e2e|pithead-e2e"
assert_eq "a rig-id the dashboard renders as unnamed gives the aggregate gate" \
    "$(repoint_existing '{"pools":[{"url":"bench.example:3333","user":"w","rig-id":"-"}]}')" "-|"
assert_eq "an unsafe rig-id is not used as the gate name" \
    "$(repoint_existing '{"pools":[{"url":"bench.example:3333","rig-id":"a'"'"'b"}]}')" "a'b|"

assert_eq "an identity lookup that fails does not fall back to the aggregate gate or acknowledge" "$(
    (
        source "$HERE/../lib/borrow-fixture.sh"
        d="$(mktemp -d)"
        trap 'rm -f "$d"/*; rmdir "$d"' EXIT
        printf '%s' '{"pools":[{"url":"bench.example:3333","rig-id":"rig7"}]}' >"$d/c.json"
        BENCH_HOST=bench.example MINER_XMRIG_CONFIG="$d/c.json" WORKERS=1
        on_bench() { if [ "$1" = "cat 'req'" ]; then echo "run-1 rearm 1"; else cat >"$d/ack"; fi; }
        on_miner() {
            case "$1" in *rig-id*'| first'*) return 255 ;; esac
            eval "$1"
        }
        miner_reload() { :; }
        wait_workers() { return 0; }
        step() { :; }
        warn() { :; }
        handle_borrow_rearm req ack run-1 >/dev/null
        echo "$?|$(test -e "$d/ack" && echo acked)"
    )
)" "1|"
borrow_timeout() {
    (
        eval "$(sed -n '/^borrow_miner() {$/,/^}$/p' "$HERE/../e2e.sh")"
        BORROW_MINER=1 MINER_HOST=rig BENCH_HOST=bench MINER_XMRIG_CONFIG=/x MINER_E2E_BACKUP_DIR=/y WORKERS=1 MINER_WORKER_NAME=rig7
        on_miner() { :; }
        log() { :; }
        step() { :; }
        warn() { :; }
        ok() { :; }
        die() {
            echo DIED
            exit 1
        }
        repoint_miner() { return 0; }
        wait_workers() {
            echo "$3"
            return "$GATE_RC"
        }
        borrow_miner
        echo CONTINUED
    )
}
assert_eq "a timeout waiting for the borrowed rig refuses the worker-dependent phases" "$(GATE_RC=1 borrow_timeout | tr '\n' ' ')" "rig7 DIED "
assert_eq "a borrowed rig that reaches the bench lets the phases continue" "$(GATE_RC=0 borrow_timeout | tr '\n' ' ')" "rig7 CONTINUED "

echo "selftest-borrow-reload: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
