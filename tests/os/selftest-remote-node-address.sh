#!/usr/bin/env bash
# Every leg that writes the reserved Monero node into a guest passes its address, never its name (#4924).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() {
    echo "FAIL: $*" >&2
    exit 1
}
export OS_RUN_SUITE=1
# shellcheck source=tests/os/lib/input-failure.sh
source "$HERE/lib/input-failure.sh"
# shellcheck source=tests/os/migration-recovery.sh
source "$HERE/migration-recovery.sh"
# shellcheck source=tests/os/phases/stack.sh
source "$HERE/phases/stack.sh"
# shellcheck source=tests/os/appliance-node-runtime-leg.sh
source "$HERE/appliance-node-runtime-leg.sh"

getent() {
    [ "$1" = ahostsv4 ] || return 2
    case "$2" in
    node.example) printf '192.0.2.7      STREAM node.example\n192.0.2.8      STREAM\n' ;;
    192.0.2.9) printf '192.0.2.9      STREAM 192.0.2.9\n' ;;
    *) return 2 ;;
    esac
}
[ "$(remote_node_v4 node.example)" = 192.0.2.7 ] || fail "a name does not become its first address"
[ "$(remote_node_v4 192.0.2.9)" = 192.0.2.9 ] || fail "an address does not stay itself"
! out=$(remote_node_v4 v6only.example) && [ -z "$out" ] || fail "a host without an IPv4 address was accepted"

export PITHEAD_OS_MONERO_RPC_PORT=18081 PITHEAD_OS_MONERO_ZMQ_PORT=18083
export PITHEAD_OS_TARI_NODE_HOST=tari.example PITHEAD_OS_TARI_GRPC_PORT=18142
info() { :; }
it_skip_phase() { :; }
bad() { printf 'bad: %s\n' "$*"; }
_build_image() { echo image; }
_provision_remote_node_coordinator() { printf 'provision %s tari %s\n' "$2" "$7"; }
_stack_container_restart_leg() { :; }
miner_backup_trial() { :; }
_stack_run_integration() { printf 'gate %s\n' "$*"; }
_stack_proxy_workers_leg() { :; }
out=$(PITHEAD_OS_MONERO_NODE_HOST=node.example phase_stack)
[ "$(grep -c -e '--remote-monero-host 192\.0\.2\.7 ' <<<"$out")" = 2 ] &&
    grep -qx 'provision 192.0.2.7 tari tari.example' <<<"$out" || fail "the stack phase passes: $out"
out=$(PITHEAD_OS_MONERO_NODE_HOST=v6only.example phase_stack) && fail "the stack phase ran without an address"
[[ "$out" == "bad: stack: "* && "$out" != *v6only* ]] || fail "the stack phase reports: $out"

approval_capture_restore_snapshot() { echo captured >&2; }
reserved_node_clearnet_fixture() { :; }
sensitive_live_config() { echo '{}'; }
dashboard_config_body() { printf '%s' "$1"; }
sensitive_preview() {
    printf '%s' "$1" | jq -r '.monero.remote.host, .tari.remote.host'
    return 1
}
out=$(PITHEAD_OS_MONERO_NODE_HOST=node.example migration_remote_recovery 2>/dev/null)
[ "$out" = $'192.0.2.7\ntari.example' ] || fail "the migration recovery proposes: $out"
out=$(PITHEAD_OS_MONERO_NODE_HOST=v6only.example migration_remote_recovery 2>&1)
[ -z "$out" ] || fail "the migration recovery started without an address: $out"

rig_leg="$(sed -n '/^    local rn_mh=/,/^    fi$/p' "$HERE/phases/rig.sh")"
rig_share_leg() { printf 'share %s tari %s\n' "$2" "$7"; }
it_skip_leg() { echo skipped; }
eval "run_rig_leg() { local img=image ip=192.0.2.1; $rig_leg; }"
out=$(PITHEAD_OS_MONERO_NODE_HOST=node.example run_rig_leg)
[ "$out" = 'share 192.0.2.7 tari tari.example' ] || fail "the rig share leg passes: $out"
out=$(PITHEAD_OS_MONERO_NODE_HOST=v6only.example run_rig_leg)
[[ "$out" == "bad: share leg: "* && "$out" != *v6only* ]] || fail "the rig share leg reports: $out"

echo "remote-node address self-test passed"
