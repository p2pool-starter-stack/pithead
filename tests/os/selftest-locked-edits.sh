#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_DIR="$HERE"
work=$(mktemp -d "${TMPDIR:-/tmp}/locked-edits.XXXXXX")
trap 'rm -rf "$work"' EXIT
for file in lib/lock-holder-fixture.sh appliance-config-approval-leg.sh appliance-dashboard-exposure-leg.sh \
    appliance-lan-guard-leg.sh appliance-support-bundle-proof-leg.sh appliance-tari-wallet-leg.sh \
    appliance-xvb-short-leg.sh rig-adopt-leg.sh; do
    # shellcheck source=/dev/null
    source "$HERE/$file"
done
fail() {
    echo "selftest-locked-edits: FAIL $*" >&2
    sed 's/^/  | /' "$guest/out" >&2 2>/dev/null || true
    exit 1
}
guest="" SSH_ERR=""
cat >"$work/pithead" <<'STUB'
#!/usr/bin/env bash
state=locked
[ "$*" = 'apply -y' ] || state="called with $*"
[ -n "${PITHEAD_LOCK_HELD:-}" ] || state=unlocked
if flock -n .pithead.lock true; then state=unlocked; fi
echo "$state" >>seen
cat config.json >applied
stat -c %a config.json >mode
exit 7
STUB
chmod +x "$work/pithead"
ok() { :; }
bad() { :; }
info() { :; }
_ssh() {
    case "$1" in
    *'./pithead apply'*) bash -c "${1//\/data\/pithead/$guest}" 2>"$SSH_ERR" ;;
    *) return 0 ;;
    esac
}
_control_requests_drained() { return 0; }
approval_capture_restore_snapshot() { return 0; }
approval_restore_pending() { return 0; }
tor_health_evidence() { :; }
provisioning_settled() { return 0; }
provisioning_setup_failed() { return 1; }
_rig_adopt_state() { return 0; }
_rig_adopt_snapshot() { echo '5 pools'; }

cases=()
run_case() {
    local label=$1 change=$2 want=$3
    shift 3
    guest="$work/guest.$BASHPID" SSH_ERR="$work/ssh.$BASHPID"
    mkdir "$guest"
    cp "$work/pithead" "$guest/pithead"
    : >"$guest/out"
    echo '{"unrelated":"first"}' >"$guest/config.json"
    chmod 600 "$guest/config.json"
    hold_lock "$guest" 2 "$change" || fail "$label: the lock holder never got the lock"
    ("$@") >"$guest/out" 2>&1 || true
    wait "$LOCK_HOLDER" || fail "$label: the lock holder failed"
    [ "$(cat "$guest/released")" = '{"unrelated":"first"}' ] || fail "$label: config.json changed while another process held the lock"
    [ "$(cat "$guest/seen" 2>/dev/null)" = locked ] || fail "$label: apply did not run exactly once with the lock held"
    jq -e "$want" "$guest/applied" >/dev/null || fail "$label: apply did not see the expected configuration"
    [ "$(cat "$guest/mode")" = 600 ] || fail "$label: config.json is readable by others"
}
edit() {
    run_case "$1" '.unrelated = "second"' "(.unrelated == \"second\") and ($2)" "${@:3}" &
    cases+=("$!")
}
restore() {
    run_case "$1" '' '.snapshot == true' "${@:2}" &
    cases+=("$!")
}

coord_ip=192.0.2.2 coord_user=fixture coord_pass=fixture ip=192.0.2.1 rig_card='{}'
edit 'dashboard onion' '.dashboard.onion.enabled' phase_provision_dashboard_onion_exposure
edit 'LAN guard' '.monero.rpc_lan_access and .monero.zmq_lan_access and .tari.grpc_lan_access' phase_provision_lan_guard 0
edit 'Tari wallet' '.tari.view_key != null' phase_provision_tari_wallet 0
edit 'short XvB' '.xvb.enabled' _xvb_short_set_on
edit 'support bundle' '.dashboard.control.enabled == false' _sb_control_off
edit 'rig adoption' '.dashboard.control.enabled' rig_adopt_leg
edit 'reserved-node clearnet' '.p2pool.clearnet' reserved_node_clearnet_fixture

in_guest() {
    local script=$1 part=$2 call=$3
    work="$guest/work" fixture="$guest/work" control="$guest/work" data="$guest/work/data"
    gateway=127.0.0.1 sink_started=0 table=fixture
    mkdir -p "$data"
    echo '{"snapshot":true}' >"$work/config.json"
    echo state >"$work/original-state"
    docker() { :; }
    systemctl() { :; }
    drop_rules() { :; }
    scrub() { cat; }
    restored_miner_matches() { :; }
    cd "$guest"
    # shellcheck source=/dev/null
    source "$HERE/lib/locked-apply.sh"
    eval "$(sed -n "$part" "$HERE/$script")$call"
}
edit 'built-in miner toggle' '.local_miner.enabled == false' \
    in_guest appliance-local-miner-leg.sh '/^for enabled in/,/apply\.log/p' $'\nbreak\ndone'
edit 'Tor heal toggle' '.tor.auto_heal and (.notifications.webhooks | length == 1)' \
    in_guest tor-heal-guest.sh '/^configure() {/,/^}/p' $'\nconfigure true'
restore 'built-in miner restore' in_guest appliance-local-miner-leg.sh '/^cleanup() {/,/^}/p' $'\ncleanup'
restore 'Tor heal restore' in_guest tor-heal-guest.sh '/^restore() {/,/^}/p' $'\nrestore'
for name in dropcells exhausted; do
    edit "Tor heal $name toggle" '.tor.auto_heal' \
        in_guest "tor-heal-$name-guest.sh" '/^stage=configure-enabled$/,/apply\.log/p' ''
    restore "Tor heal $name restore" in_guest "tor-heal-$name-guest.sh" '/^restore() {/,/^}/p' $'\nrestore'
done
[ "${#cases[@]}" -eq 15 ] || fail 'not every edit was tested'
failed=0
for pid in "${cases[@]}"; do wait "$pid" || failed=1; done
[ "$failed" -eq 0 ] || exit 1
echo 'selftest-locked-edits: PASS'
