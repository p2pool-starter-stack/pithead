#!/usr/bin/env bash
# The lifecycle's real prefix must sample every restart/image-fixture boundary in order.
set -euo pipefail
gated=
lifecycle_mining_step() {
    gated+="$1 "
    shift
    "$@"
}
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
# shellcheck source=tests/integration/lib/run-source-image.sh
source "$ROOT/tests/integration/lib/run-source-image.sh"
echo "== lifecycle sync-gate diagnostic boundary wiring =="
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
OUT_DIR=$fixture
IT_FAIL=0
wallet_proof_calls=0
recovery_proof_calls=0
recovery_proof_rc=0
# Execute the original lifecycle prefix through the real source-image runner; later pool/wallet
# legs do not concern these diagnostics and have their own complete lifecycle selftests.
eval "$(sed -n '/^_run_lifecycle() {/,/    local cur_pool fp_before/p' "$ROOT/tests/integration/lib/run-lifecycle.sh" | sed '$d;1s/^_run_lifecycle/run_lifecycle/')
}"
rx() {
    case "$1" in
    *lifecycle_gate_sample_target\ *)
        local stage=${1##* }
        stage=${stage//\'/}
        printf 'lifecycle-gate: %s marker=absent snapshot_release=true p2pool=running proxy=running\n' "$stage"
        ;;
    *'source ./pithead'*)
        printf '%s\n' 'source-image: live old image differs from built declaration' \
            'Recreating xmrig-proxy: its container still uses the previous image.' \
            'source-image: guarded recreate matches declared image and Compose owner' \
            'source-image: original image restored'
        ;;
    'docker compose config --images') echo fixture-minotari_node ;;
    'docker image inspect --format '*) echo fixture-image ;;
    *) return 0 ;;
    esac
}
quote_arg() { printf "'%s'" "$1"; }
env_on_box() { printf local_tari; }
has_compose_profile() { [ "$2" = local_tari ]; }
it_skip_leg() { :; }
redact() { cat; }
it_step() { :; }
it_log() { :; }
it_pass() { :; }
it_fail() { IT_FAIL=$((IT_FAIL + 1)); }
assert_rc() { [ "$2" = "$3" ] || it_fail; }
assert_eq() { [ "$2" = "$3" ] || it_fail; }
assert_contains() { [[ "$2" == *"$3"* ]] || it_fail; }
pithead() { :; }
wait_status_ok() { :; }
tor_recovery_healthy_probe() { :; }
prove_wallet_supersession() {
    [ "$(tail -n 1 "$fixture/lifecycle-gate.log" | awk '{print $2}')" = before-wizard-defaults ]
    wallet_proof_calls=$((wallet_proof_calls + 1))
}
prove_wallet_recovery() {
    # The caller runs this in a || list, which suspends errexit here, so failures are counted.
    [ "$wallet_proof_calls" = 1 ] || it_fail # after the supersession proof, before the first restart
    [ "$(tail -n 1 "$fixture/lifecycle-gate.log" | awk '{print $2}')" = before-wizard-defaults ] || it_fail
    recovery_proof_calls=$((recovery_proof_calls + 1))
    return "$recovery_proof_rc"
}
run_connection_announcements() { :; }
run_support_bundle() { :; }
run_cli_wizard_defaults() { :; }
run_restore_dashboard_probe() { :; }
run_tari_background_sync() { :; }
assert_mining_probe_ready() { [ "$1" = "source image fixture (bench-ci#1276)" ]; }
service_state() { echo 'running none'; }
svc_state_of() { printf '%s' "${1%% *}"; }
run_lifecycle
[ "$IT_FAIL" = 0 ]
[ -z "${IT_LC_STEP:-}" ]
[ "$wallet_proof_calls" = 1 ]
[ "$recovery_proof_calls" = 1 ]
[ "$(awk '{print $2}' "$fixture/lifecycle-gate.log")" = $'before-wizard-defaults\nbefore-restart\nafter-restart\nbefore-image-down\nafter-image-up\nbefore-source-image' ]
[ "$gated" = 'run_cli_wizard_defaults run_support_bundle run_source_image_reconcile run_restore_dashboard_probe run_tari_background_sync ' ]
echo 'selftest-lifecycle-gate-wiring: all six lifecycle/image boundaries passed'
echo 'selftest-lifecycle-gate-wiring: the wizard, support-bundle and image legs run inside the mining gate'
wallet_proof_calls=0
recovery_proof_calls=0
recovery_proof_rc=1
: >"$fixture/lifecycle-gate.log"
lifecycle_rc=0
run_lifecycle || lifecycle_rc=$?
[ "$lifecycle_rc" != 0 ]
[ "$IT_FAIL" = 0 ]
[ "$IT_LC_STEP" = prove_wallet_recovery ]
[ "$recovery_proof_calls" = 1 ]
[ "$(awk '{print $2}' "$fixture/lifecycle-gate.log")" = before-wizard-defaults ]
echo 'selftest-lifecycle-gate-wiring: a failed wallet recovery proof ends the phase before the first restart'
