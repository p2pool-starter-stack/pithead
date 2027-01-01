#!/usr/bin/env bash
# shellcheck disable=SC2034
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"
export INTEGRATION_RUN_SUITE=1
source "$HERE/../lib/run-state.sh"

echo "== each timed-out readiness wait captures the diagnostics =="

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
IT_MODE=local

fresh() {
    OUT_DIR="$WORK/out-$1"
    unset SYNC_TIMEOUT_DIAG_DONE
}

OUT_FILE() { echo "$OUT_DIR/sync-timeout-diagnostics-${1:-subnet}.txt"; }

state_case() (
    FAIL_WAIT="$1"
    jq_get() { case "$2" in .monero.mode | .tari.mode) echo local ;; *) echo false ;; esac }
    clearnet_flag_effective() { echo true; }
    env_on_box() { echo /nonexistent; }
    wait_for() { case "$3" in *"$FAIL_WAIT"*) return 1 ;; esac }
    it_pass() { case "$1" in *auto-transitioned*) echo "pass ${1%% *}" >>"$WORK/verdicts" ;; esac }
    it_fail() { case "$1" in *auto-transitioned*) echo "fail ${1%% *}" >>"$WORK/verdicts" ;; esac }
    assert_host_claims_spent_sync() { :; }
    pithead() { :; }
    assert_contains() { :; }
    assert_eq() { :; }
    assert_num_ge() { :; }
    assert_onion_targets() { :; }
    assert_rc() { :; }
    assert_miner_connection_live() { :; }
    running_services() { :; }
    expected_services() { :; }
    service_present() { return 1; }
    rx() { :; }
    api_state() { echo '{}'; }
    monero_caught_up() { exit 0; }
    capture_sync_timeout_diagnostics() { echo "$2" >>"$WORK/state"; }
    : >"$WORK/state"
    : >"$WORK/verdicts"
    exec 3>&1
    trap 'cat "$WORK/state" >&3' EXIT
    assert_running_state subnet '{}' >/dev/null 2>&1
)

for pair in "Monero clearnet→Tor transition|Monero clearnet-to-Tor transition" \
    "monerod restarted back on Tor|monerod restarted back on Tor" \
    "Tari clearnet→Tor transition|Tari clearnet-to-Tor transition" \
    "stack healthy after clearnet|stack healthy after clearnet-to-Tor transition" \
    "monero sync panel|monero sync panel settled" \
    "monerod caught up|monerod caught up (RPC)"; do
    assert_eq "a timed-out running-state wait captures: ${pair#*|}" "$(state_case "${pair%%|*}")" "${pair#*|}"
done

verdicts() {
    state_case "$1" >/dev/null
    tr '\n' ';' <"$WORK/verdicts"
}
assert_eq "a met transition wait passes its row" "$(verdicts none)" "pass monero;pass tari;"
assert_eq "a timed-out Monero transition wait fails its row" "$(verdicts "Monero clearnet→Tor transition")" "fail monero;pass tari;"
assert_eq "a timed-out Tari transition wait fails its row" "$(verdicts "Tari clearnet→Tor transition")" "pass monero;fail tari;"

early_return_case() (
    jq_get() { echo false; }
    clearnet_flag_effective() { echo false; }
    wait_for() { return 1; }
    it_pass() { :; }
    it_fail() { :; }
    assert_eq() { :; }
    assert_num_ge() { :; }
    assert_onion_targets() { :; }
    assert_rc() { :; }
    running_services() { :; }
    expected_services() { :; }
    service_present() { return 1; }
    pithead() { :; }
    rx() { :; }
    api_state() { :; }
    sync_diag_collect() {
        sleep 1
        echo late-record
    }
    assert_running_state subnet '{}' >/dev/null 2>&1
    cat "$(OUT_FILE)" 2>/dev/null
)
fresh early-return
assert_eq "the battery does not return while its capture is still running" "$(early_return_case)" "late-record"
assert_eq "the battery's normal end waits for its capture too" "$(declare -f assert_running_state | tail -n 2 | tr -d ' ;\n')" "sync_diag_wait}"

subnet_case() (
    SUBNET_TIMEOUTS="$1"
    BASELINE_CONFIG='{}'
    SKIP_MINING_ASSERTS=0
    : >"$WORK/order"
    source "$HERE/../lib/run-rigforge.sh"
    has_compose_profile() { return 0; }
    env_on_box() { echo local_node; }
    scenario_overrides() { echo "network.subnet=10.84.0.0/24"; }
    render_scenario_config() { echo '{}'; }
    push_config() { :; }
    pithead() { :; }
    it_log() { :; }
    it_step() { :; }
    jq_get() { echo true; }
    subnet_wait() {
        echo "$1" >>"$WORK/order"
        case " $SUBNET_TIMEOUTS " in *" $1 "*) return 1 ;; esac
    }
    wait_status_ok() { subnet_wait status; }
    wait_monero_synced() { subnet_wait monero; }
    wait_miner_running() { subnet_wait miner; }
    wait_hashes_flowing() { subnet_wait hashes; }
    wait_tari_synced() { subnet_wait tari; }
    assert_subnet_live() { :; }
    assert_running_state() {
        echo running-state >>"$WORK/order"
        case " $SUBNET_TIMEOUTS " in *" release "*) capture_sync_timeout_diagnostics "$1" "p2pool and xmrig-proxy after sync gate" ;; esac
    }
    capture_artifacts() { :; }
    sync_diag_collect() { echo "capture $1 ($2)"; }
    run_subnet_scenario >/dev/null 2>&1
    sync_diag_wait
    cat "$OUT_DIR"/sync-timeout-diagnostics-*.txt 2>/dev/null
    tr '\n' ';' <"$WORK/order"
)

waits="status;monero;miner;hashes;tari;running-state;status;"
for pair in "status|status ok" "monero|monero synced" "miner|miner running" "hashes|hashes flowing" "tari|tari synced" \
    "release|p2pool and xmrig-proxy after sync gate"; do
    fresh "subnet-${pair%%|*}"
    assert_eq "the subnet phase captures when ${pair%%|*} is the first timed-out wait" \
        "$(subnet_case "${pair%%|*} release")" "capture subnet (${pair#*|})
$waits"
done
fresh subnet-two
assert_eq "the subnet phase captures once, at its first timed-out wait" "$(subnet_case "monero miner release")" "capture subnet (monero synced)
$waits"
fresh subnet-clean
assert_eq "a subnet phase without a timeout captures nothing" "$(subnet_case "")" "$waits"

echo "selftest-sync-timeout-triggers: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ]
