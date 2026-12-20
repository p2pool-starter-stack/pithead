#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/../../../lib/pithead"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "== chain-safe read lease: the LAN guard refuses before stopping a held node =="
lan_up() {
    local dir="$work/lan-$1-$2"
    mkdir -p "$dir"
    (
        cd "$dir" || exit 90
        # shellcheck source=lib/pithead/01-lifecycle.sh
        source "$LIB/01-lifecycle.sh"
        # shellcheck source=lib/pithead/02b-lan-guard.sh
        source "$LIB/02b-lan-guard.sh"
        # shellcheck source=lib/pithead/02b-lan-guard-units.sh
        source "$LIB/02b-lan-guard-units.sh"
        # shellcheck source=lib/pithead/02b1-lan-guard-compose.sh
        source "$LIB/02b1-lan-guard-compose.sh"
        # shellcheck disable=SC2034
        PITHEAD_KEEP_RUNNING='monerod tari tor' CI_CHAIN_SAFE_READ="$2" PITHEAD_PULL=never
        # shellcheck disable=SC2034
        LAN_GUARD_MARKER="$dir/$1/enforced" kind="$1"
        [ "$1" != marker ] || : >"$dir/$1"
        log() { :; }
        warn() { :; }
        container_is_running() { return 0; }
        container_engine() { echo docker; }
        is_source_checkout() { return 0; }
        remove_deactivated_profile_containers() { :; }
        lan_guard_check_now() { return 1; }
        env_get() { case "$1" in TARI_GRPC_BIND) echo 0.0.0.0 ;; *) echo 127.0.0.1 ;; esac }
        lan_guard_watched_ports() { echo 18142; }
        lan_guard_enforced() { return 0; }
        provision_lan_guard_boot_unit() { return 0; }
        iptables-restore() { :; }
        sudo() { case "$1" in iptables-restore) cat >/dev/null && [ "$kind" != rules ] ;; *) return 0 ;; esac }
        docker() {
            case "$*" in
            "compose config --services") printf '%s\n' tor tari monerod dashboard ;;
            "ps -q "*service=tari*) echo tari-cid ;;
            "ps "*) : ;;
            "stop "*) echo "$2" >>"$dir/stopped" ;;
            *) return 1 ;;
            esac
        }
        compose_up_checked -d --build >/dev/null 2>&1
        echo "rc=$? stopped=$(cat "$dir/stopped" 2>/dev/null)"
    )
}
assert_eq "a failed marker write refuses the upgrade without stopping held Tari" "$(lan_up marker 1)" "rc=1 stopped="
assert_eq "a failed firewall install refuses the upgrade without stopping held Tari" "$(lan_up rules 1)" "rc=1 stopped="
assert_eq "without the lease a failed marker write still stops the LAN-publishing node" "$(lan_up marker 0)" "rc=1 stopped=tari-cid"
assert_eq "without the lease a failed firewall install still stops the LAN-publishing node" "$(lan_up rules 0)" "rc=1 stopped=tari-cid"

echo "== chain-safe read lease: held services against the whole active stack =="
scope_of() {
    (
        # shellcheck source=lib/pithead/01-lifecycle.sh
        source "$LIB/01-lifecycle.sh"
        # shellcheck disable=SC2034
        PITHEAD_KEEP_RUNNING='monerod tari tor' CI_CHAIN_SAFE_READ="$1" ACTIVE="$2"
        shift 2
        log() { :; }
        warn() { :; }
        container_is_running() { return 0; }
        docker() {
            [ "$*" = "compose config --services" ] || return 1
            tr ' ' '\n' <<<"$ACTIVE"
        }
        KEEP_SCOPED_ARGS=()
        scope_keep_running "$@"
        echo "rc=$? ${KEEP_SCOPED_ARGS[*]}"
    )
}
stack='tor monerod tari dashboard xmrig-proxy'
assert_eq "a scoped dashboard retry passes while held monerod is active" \
    "$(scope_of 1 "$stack" -d --no-deps --force-recreate dashboard)" "rc=0 -d --no-deps --force-recreate --no-deps dashboard"
assert_eq "a scoped xmrig-proxy retry passes while held monerod is active" \
    "$(scope_of 1 "$stack" -d --no-deps --force-recreate xmrig-proxy)" "rc=0 -d --no-deps --force-recreate --no-deps xmrig-proxy"
assert_eq "a scoped retry refuses a held node that is inactive in the stack" \
    "$(scope_of 1 'tor tari dashboard' -d --no-deps --force-recreate dashboard)" "rc=1 "
assert_eq "a whole-stack up refuses a held node that is inactive in the stack" \
    "$(scope_of 1 'tor tari dashboard' -d)" "rc=1 "

echo "== chain-safe read lease: no rebuild of a held node's image =="
payout='tor monerod tari wallet-rpc dashboard'
assert_eq "the held upgrade brings payout wallet-rpc up without a build" \
    "$(scope_of 1 "$payout" -d --build)" "rc=0 -d --no-build --no-deps wallet-rpc dashboard"
assert_eq "without the lease the upgrade still builds" \
    "$(scope_of 0 "$payout" -d --build)" "rc=0 -d --build --no-deps wallet-rpc dashboard"

printf 'chain read CLI self-test: %s passed, %s failed\n' "$IT_PASS" "$IT_FAIL"
[ "$IT_FAIL" -eq 0 ]
