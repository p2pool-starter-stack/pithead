# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== black-box: stack_upgrade keeps the new version only for states it did not cause (#5029) =="
upg_defer_case() {
    (
        cd "$SANDBOX" || exit
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        W="$SANDBOX/defer.$BASHPID"
        mkdir -p "$W"
        printf '%s' "${TOR_BEFORE:-done}" >"$W/tor"
        upg_stub_common
        tari_upgrade_space_precheck() { :; }
        provision_ssh_access() { :; }
        provision_console_login() { :; }
        provision_egress_check_units() { :; }
        provision_lan_guard_check_units() { :; }
        sleep() { :; }
        log() { echo "LOG: $*"; }
        update_current_symlink() { echo symlink; }
        restore_previous_stack() { echo restore; }
        provision_node_onions() {
            [ -z "${TOR_AFTER_ONIONS:-}" ] || printf '%s' "$TOR_AFTER_ONIONS" >"$W/tor"
        }
        migrate_compose_project() {
            [ -z "${TOR_AFTER_MIGRATE:-}" ] || printf '%s' "$TOR_AFTER_MIGRATE" >"$W/tor"
        }
        compose_up_checked() {
            echo "up $*"
            printf '%s' "${TOR_AFTER:-$(cat "$W/tor")}" >"$W/tor"
            [ "${COMPOSE_DEPENDS:-}" != 1 ] && return 0
            case " $* " in
            *" --no-deps "*)
                case " $* " in
                *" tor "*" monerod "* | *" monerod "*" wallet-rpc "*) ;;
                *" monerod "* | *" p2pool "* | *" wallet-rpc "*) return 0 ;;
                esac
                ;;
            esac
            # shellcheck disable=SC2034
            COMPOSE_UP_ERROR="dependency failed to start: container tor is unhealthy"
            return 1
        }
        curl() {
            case " $* " in
            *" --noproxy * "*)
                if [ -n "${STATE_FLAKY:-}" ] && [[ " ${FUNCNAME[*]} " == *" monero_not_ready "* ]] && [ ! -f "$W/state-once" ]; then
                    touch "$W/state-once"
                    return 1
                fi
                printf '{"miner_held":%s,"monero_ready":%s}' "${HELD:-false}" "${NODE_READY:-true}"
                ;;
            *) printf '{"miner_held":true,"monero_ready":false}' ;;
            esac
        }
        docker() {
            case "$1 $2" in
            "exec tor")
                case "$(cat "$W/tor")" in
                done) return 0 ;;
                stalled) echo "Tor health: bootstrap progress=95 tag=circuit_create." ;;
                *) echo "Tor health: control authentication failed." ;;
                esac
                return 1
                ;;
            "compose ps") echo "cid-$5" ;;
            "inspect --type") echo "cid-$6=0" ;;
            "compose restart") return 0 ;;
            "compose config") printf 'tor\nmonerod\np2pool\nwallet-rpc\n' ;;
            *)
                local svc="${4#cid-}" st=healthy rc=0 ec=0 oom=false
                case "$svc" in
                tor)
                    [ "$(cat "$W/tor")" = "done" ] || st=${TOR_STATE:-unhealthy}
                    rc=${TOR_RESTARTS:-0}
                    ;;
                p2pool)
                    st=${P2POOL_STATE:-healthy} ec=${P2POOL_EXIT:-0} oom=${P2POOL_OOM:-false}
                    ;;
                esac
                case "$st" in
                healthy | starting | unhealthy) echo "running $st 60 30 3 $rc $ec $oom" ;;
                *) echo "$st none 60 30 3 $rc $ec $oom" ;;
                esac
                ;;
            esac
        }
        # shellcheck disable=SC2034
        PITHEAD_UPGRADE_NOTICE_FILE="$W/notice"
        (stack_upgrade)
        echo "rc=$?"
        echo "notice=$(cat "$W/notice" 2>/dev/null)"
        rm -rf "$W"
    )
}
upg_outcome() {
    local out
    out=$(upg_defer_case)
    printf '%s,' "$(grep -xE 'symlink|restore' <<<"$out" | tr '\n' ' ' | sed 's/ $//')"
    grep -- '^up .*--no-deps' <<<"$out" | sed 's/.*--no-deps \(--build \)\{0,1\}//' | tr '\n' '|' | tr '\n' ' '
    printf ','
    case "$out" in
    *"notice=P2Pool waits"*) echo "p2pool-notice" ;;
    *"notice=Tor was"*) echo "tor-notice" ;;
    *) echo "no-notice" ;;
    esac
}

assert_eq "an unready Monero node keeps the new version and names P2Pool's wait (#5029)" \
    "$(P2POOL_STATE=unhealthy NODE_READY=false upg_outcome)" "symlink,,p2pool-notice"
assert_eq "a failed state read at the p2pool limit is retried and an unready node keeps the new version (#5029)" \
    "$(P2POOL_STATE=unhealthy NODE_READY=false STATE_FLAKY=1 upg_outcome)" "symlink,,p2pool-notice"
assert_eq "an unhealthy p2pool with a ready node goes back, even behind an HTTP proxy (#5029)" \
    "$(P2POOL_STATE=unhealthy NODE_READY=true upg_outcome)" "restore,,no-notice"
assert_eq "a restarting p2pool goes back although the node is not ready (#5029)" \
    "$(P2POOL_STATE=restarting NODE_READY=false upg_outcome)" "restore,,no-notice"
assert_eq "an exited p2pool goes back although the node is not ready (#5029)" \
    "$(P2POOL_STATE=exited NODE_READY=false upg_outcome)" "restore,,no-notice"
assert_eq "a p2pool the dashboard stopped while holding the miner passes (#5029)" \
    "$(P2POOL_STATE=exited P2POOL_EXIT=0 HELD=true upg_outcome)" "symlink,,no-notice"
assert_eq "a p2pool that crashed during a miner hold goes back (#5029)" \
    "$(P2POOL_STATE=exited P2POOL_EXIT=139 HELD=true upg_outcome)" "restore,,no-notice"
assert_eq "a p2pool the kernel OOM-killed during a miner hold goes back (#5029)" \
    "$(P2POOL_STATE=exited P2POOL_EXIT=137 P2POOL_OOM=true HELD=true upg_outcome)" "restore,,no-notice"
assert_eq "a Tor stalled before the upgrade starts its dependents without the wait and is kept (#5029)" \
    "$(TOR_BEFORE=stalled COMPOSE_DEPENDS=1 upg_outcome)" "symlink,monerod p2pool|wallet-rpc|,tor-notice"
assert_eq "a stalled Tor that recovers just after Compose gave up does not roll back (#5029)" \
    "$(TOR_BEFORE=stalled TOR_AFTER="done" COMPOSE_DEPENDS=1 upg_outcome)" "symlink,monerod p2pool|wallet-rpc|,no-notice"
assert_eq "a Tor healthy before the upgrade that blocks its dependents goes back (#5029)" \
    "$(TOR_AFTER=stalled COMPOSE_DEPENDS=1 upg_outcome)" "restore,,no-notice"
assert_eq "a Tor that is unhealthy without an authenticated bootstrap reply after the upgrade goes back (#5029)" \
    "$(TOR_BEFORE=stalled TOR_AFTER=auth upg_outcome)" "restore,,no-notice"
assert_eq "a Tor that was broken without an authenticated bootstrap reply before goes back (#5029)" \
    "$(TOR_BEFORE=auth TOR_AFTER=stalled upg_outcome)" "restore,,no-notice"
assert_eq "a restart-looping Tor sampled between crashes goes back (#5029)" \
    "$(TOR_BEFORE=stalled TOR_STATE=starting TOR_RESTARTS=3 upg_outcome)" "restore,,no-notice"
assert_eq "the Tor baseline is read before onion provisioning replaces the container (#5029)" \
    "$(TOR_AFTER_ONIONS=stalled upg_outcome)" "restore,,no-notice"
assert_eq "the Tor baseline is read before the Compose project migration removes the container (#5029)" \
    "$(TOR_BEFORE=stalled TOR_AFTER_MIGRATE=auth TOR_AFTER=stalled upg_outcome)" "symlink,,tor-notice"
upg_failed_gate_output() {
    TOR_BEFORE=stalled P2POOL_STATE=unhealthy upg_defer_case
}
assert_eq "a gate that fails never says it is keeping the new version (#5029)" \
    "$(upg_failed_gate_output | grep -c 'is kept')" "0"
