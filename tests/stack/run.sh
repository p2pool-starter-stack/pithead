#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_BLOCKS=7
# shellcheck source=tests/stack/lib.sh
source "$HERE/lib.sh"
# shellcheck source=tests/stack/lib/suite-blocks.sh
source "$HERE/lib/suite-blocks.sh"
if ! _audit=$(stack_blocks_audit "$HERE/run.sh" "$ROOT/.github/workflows/shell.yml"); then
    printf 'run.sh: the block layout is broken (#2631):\n%s\n' "$_audit" >&2
    exit 2
fi
_tally="${STACK_TALLY:-}"
unset STACK_TALLY
stack_verdict() {
    echo ""
    printf '%s: \033[1;32m%d passed\033[0m, ' "$1" "$PASS"
    if [ "$FAIL" -gt 0 ]; then
        printf '\033[1;31m%d failed\033[0m\n' "$FAIL"
        exit 1
    fi
    printf '0 failed\n'
    exit 0
}
if [ "$#" -eq 0 ]; then
    : >"$SANDBOX/block-tally"
    for _b in $(seq 1 "$STACK_BLOCKS"); do
        printf '\n=== block %s of %s ===\n' "$_b" "$STACK_BLOCKS"
        STACK_TALLY="$SANDBOX/block-tally" bash "$HERE/run.sh" "$_b"
    done
    if ! _counts=$(stack_blocks_sum "$SANDBOX/block-tally" "$STACK_BLOCKS"); then
        echo "run.sh: block tally producer failed" >&2
        exit 2
    fi
    if ! [[ "$_counts" =~ ^[0-9]+[[:blank:]][0-9]+$ ]]; then
        printf 'run.sh: invalid block tally counts: %s\n' "$_counts" >&2
        exit 2
    fi
    read -r PASS FAIL <<<"$_counts"
    stack_verdict "pithead tests"
fi
if [ "$#" -gt 1 ] || ! [[ "$1" =~ ^[1-9][0-9]*$ ]] || [ "${#1}" -gt "${#STACK_BLOCKS}" ] || [ "$1" -gt "$STACK_BLOCKS" ]; then
    echo "usage: tests/stack/run.sh [BLOCK], where BLOCK is 1..$STACK_BLOCKS" >&2
    exit 2
fi
STACK_BLOCK="$1"
in_block() { [ "$1" = "$STACK_BLOCK" ]; }
if in_block 1; then
    bash "$HERE/test_checklist.sh"
    assert_rc "manual checklist refusal contracts" "$?" 0
    bash "$HERE/test_control_audit_order.sh"
    assert_rc "control audit precedes result" "$?" "0"
    # shellcheck source=tests/stack/test-harness-tooling.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-harness-tooling.sh" && domain_ran test-harness-tooling.sh "$_d0" "$?" || domain_ran test-harness-tooling.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-suite-blocks.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-suite-blocks.sh" && domain_ran test-suite-blocks.sh "$_d0" "$?" || domain_ran test-suite-blocks.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor.sh" && domain_ran test-doctor.sh "$_d0" "$?" || domain_ran test-doctor.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor-disk.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor-disk.sh" && domain_ran test-doctor-disk.sh "$_d0" "$?" || domain_ran test-doctor-disk.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor-wallet.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor-wallet.sh" && domain_ran test-doctor-wallet.sh "$_d0" "$?" || domain_ran test-doctor-wallet.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor-onions.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor-onions.sh" && domain_ran test-doctor-onions.sh "$_d0" "$?" || domain_ran test-doctor-onions.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-upgrade.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-upgrade.sh" && domain_ran test-control-upgrade.sh "$_d0" "$?" || domain_ran test-control-upgrade.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-upgrade-health-gate.sh" && domain_ran test-control-upgrade-health-gate.sh "$_d0" "$?" || domain_ran test-control-upgrade-health-gate.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-upgrade-sync-hold.sh" && domain_ran test-control-upgrade-sync-hold.sh "$_d0" "$?" || domain_ran test-control-upgrade-sync-hold.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-upgrade-tari-restore.sh" && domain_ran test-control-upgrade-tari-restore.sh "$_d0" "$?" || domain_ran test-control-upgrade-tari-restore.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-upgrade-lock.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-upgrade-lock.sh" && domain_ran test-control-upgrade-lock.sh "$_d0" "$?" || domain_ran test-control-upgrade-lock.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-worker-upgrade-all.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-worker-upgrade-all.sh" && domain_ran test-control-worker-upgrade-all.sh "$_d0" "$?" || domain_ran test-control-worker-upgrade-all.sh "$_d0" "$?"
    # shellcheck source=tests/stack/release/test-release-verify.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-verify.sh" && domain_ran test-release-verify.sh "$_d0" "$?" || domain_ran test-release-verify.sh "$_d0" "$?"
    # shellcheck source=tests/stack/release/test-release-signing.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-signing.sh" && domain_ran test-release-signing.sh "$_d0" "$?" || domain_ran test-release-signing.sh "$_d0" "$?"
    # shellcheck source=tests/stack/dashboard/test-dashboard.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/dashboard/test-dashboard.sh" && domain_ran test-dashboard.sh "$_d0" "$?" || domain_ran test-dashboard.sh "$_d0" "$?"
    # shellcheck source=tests/stack/dashboard/test-dashboard-bridge-bind.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/dashboard/test-dashboard-bridge-bind.sh" && domain_ran test-dashboard-bridge-bind.sh "$_d0" "$?" || domain_ran test-dashboard-bridge-bind.sh "$_d0" "$?"
    # shellcheck source=tests/stack/dashboard/test-dashboard-exposure-live.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/dashboard/test-dashboard-exposure-live.sh" && domain_ran test-dashboard-exposure-live.sh "$_d0" "$?" || domain_ran test-dashboard-exposure-live.sh "$_d0" "$?"
    # shellcheck source=tests/stack/dashboard/test-dashboard-onion.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/dashboard/test-dashboard-onion.sh" && domain_ran test-dashboard-onion.sh "$_d0" "$?" || domain_ran test-dashboard-onion.sh "$_d0" "$?"
    # shellcheck source=tests/stack/dashboard/test-dashboard-login.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/dashboard/test-dashboard-login.sh" && domain_ran test-dashboard-login.sh "$_d0" "$?" || domain_ran test-dashboard-login.sh "$_d0" "$?"
    # shellcheck source=tests/stack/dashboard/test-sync-progress-hold.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/dashboard/test-sync-progress-hold.sh" && domain_ran test-sync-progress-hold.sh "$_d0" "$?" || domain_ran test-sync-progress-hold.sh "$_d0" "$?"
    # shellcheck source=tests/stack/dashboard/test-onion-apply-password.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/dashboard/test-onion-apply-password.sh" && domain_ran test-onion-apply-password.sh "$_d0" "$?" || domain_ran test-onion-apply-password.sh "$_d0" "$?"
    # Regression (#1330): test-dashboard-onion.sh passes alone; only a separate `bash`, not a subshell, proves it.
    # shellcheck disable=SC1090,SC2015  # STACK/HERE paths are dynamic by design
    bash -c '
        set -uo pipefail
        source "$1/lib.sh"
        source "$1/dashboard/test-dashboard-onion.sh" >/dev/null 2>&1
        [ "$FAIL" -eq 0 ] && [ "$PASS" -gt 0 ]
    ' _ "$HERE"
    assert_rc "test-dashboard-onion.sh does not depend on run.sh's source order (#1330)" "$?" "0"
fi
if in_block 2; then
    # shellcheck source=tests/stack/secrets/test-secrets.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/secrets/test-secrets.sh" && domain_ran test-secrets.sh "$_d0" "$?" || domain_ran test-secrets.sh "$_d0" "$?"
    # shellcheck source=tests/stack/secrets/test-apply-sidecar.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/secrets/test-apply-sidecar.sh" && domain_ran test-apply-sidecar.sh "$_d0" "$?" || domain_ran test-apply-sidecar.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-connection-announce.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-connection-announce.sh" && domain_ran test-connection-announce.sh "$_d0" "$?" || domain_ran test-connection-announce.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-status-vocabulary.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-status-vocabulary.sh" && domain_ran test-control-status-vocabulary.sh "$_d0" "$?" || domain_ran test-control-status-vocabulary.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-monero-tari.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-monero-tari.sh" && domain_ran test-monero-tari.sh "$_d0" "$?" || domain_ran test-monero-tari.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-sync-gate-rearm.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-sync-gate-rearm.sh" && domain_ran test-sync-gate-rearm.sh "$_d0" "$?" || domain_ran test-sync-gate-rearm.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-remote-monero-address.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-remote-monero-address.sh" && domain_ran test-remote-monero-address.sh "$_d0" "$?" || domain_ran test-remote-monero-address.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-monero-wallet-scan.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-monero-wallet-scan.sh" && domain_ran test-monero-wallet-scan.sh "$_d0" "$?" || domain_ran test-monero-wallet-scan.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-recovery-address-gates.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-recovery-address-gates.sh" && domain_ran test-recovery-address-gates.sh "$_d0" "$?" || domain_ran test-recovery-address-gates.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-p2pool-tari-off.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-p2pool-tari-off.sh" && domain_ran test-p2pool-tari-off.sh "$_d0" "$?" || domain_ran test-p2pool-tari-off.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tari-mode-off.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tari-mode-off.sh" && domain_ran test-tari-mode-off.sh "$_d0" "$?" || domain_ran test-tari-mode-off.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tari-lmdb.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tari-lmdb.sh" && domain_ran test-tari-lmdb.sh "$_d0" "$?" || domain_ran test-tari-lmdb.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tari-config-render.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tari-config-render.sh" && domain_ran test-tari-config-render.sh "$_d0" "$?" || domain_ran test-tari-config-render.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-payout-wallet-pairs.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-payout-wallet-pairs.sh" && domain_ran test-payout-wallet-pairs.sh "$_d0" "$?" || domain_ran test-payout-wallet-pairs.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-remote-payout.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-remote-payout.sh" && domain_ran test-remote-payout.sh "$_d0" "$?" || domain_ran test-remote-payout.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tari-wallet.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tari-wallet.sh" && domain_ran test-tari-wallet.sh "$_d0" "$?" || domain_ran test-tari-wallet.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-xmrig-proxy-entrypoint.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-xmrig-proxy-entrypoint.sh" && domain_ran test-xmrig-proxy-entrypoint.sh "$_d0" "$?" || domain_ran test-xmrig-proxy-entrypoint.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-monero-entrypoint.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-monero-entrypoint.sh" && domain_ran test-monero-entrypoint.sh "$_d0" "$?" || domain_ran test-monero-entrypoint.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tari-fork-rewind.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tari-fork-rewind.sh" && domain_ran test-tari-fork-rewind.sh "$_d0" "$?" || domain_ran test-tari-fork-rewind.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tor-network.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tor-network.sh" && domain_ran test-tor-network.sh "$_d0" "$?" || domain_ran test-tor-network.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tor-port-validation.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tor-port-validation.sh" && domain_ran test-tor-port-validation.sh "$_d0" "$?" || domain_ran test-tor-port-validation.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tari-chain.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tari-chain.sh" && domain_ran test-tari-chain.sh "$_d0" "$?" || domain_ran test-tari-chain.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-monero-chain.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-monero-chain.sh" && domain_ran test-monero-chain.sh "$_d0" "$?" || domain_ran test-monero-chain.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-clearnet-firewall.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-clearnet-firewall.sh" && domain_ran test-clearnet-firewall.sh "$_d0" "$?" || domain_ran test-clearnet-firewall.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-egress-map.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-egress-map.sh" && domain_ran test-egress-map.sh "$_d0" "$?" || domain_ran test-egress-map.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tor-egress-direction.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tor-egress-direction.sh" && domain_ran test-tor-egress-direction.sh "$_d0" "$?" || domain_ran test-tor-egress-direction.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tor-egress-boot.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tor-egress-boot.sh" && domain_ran test-tor-egress-boot.sh "$_d0" "$?" || domain_ran test-tor-egress-boot.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-tor-egress-check.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-tor-egress-check.sh" && domain_ran test-tor-egress-check.sh "$_d0" "$?" || domain_ran test-tor-egress-check.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-core.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-core.sh" && domain_ran test-control-core.sh "$_d0" "$?" || domain_ran test-control-core.sh "$_d0" "$?"
    # shellcheck source=tests/stack/secrets/test-secrets-masking.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/secrets/test-secrets-masking.sh" && domain_ran test-secrets-masking.sh "$_d0" "$?" || domain_ran test-secrets-masking.sh "$_d0" "$?"
    # shellcheck source=tests/stack/secrets/test-secrets-env-handoff.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/secrets/test-secrets-env-handoff.sh" && domain_ran test-secrets-env-handoff.sh "$_d0" "$?" || domain_ran test-secrets-env-handoff.sh "$_d0" "$?"
fi
if in_block 3; then
    # Approval gate (#33), add-only (#893), SSRF floor (#122, #2671); own sandbox (#1105 R13). POSITION-LOCKED: the next three read gate_try()/$UUID5.
    # shellcheck source=tests/stack/control/test-control-add-only-ssrf.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-add-only-ssrf.sh" && domain_ran test-control-add-only-ssrf.sh "$_d0" "$?" || domain_ran test-control-add-only-ssrf.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-perimeter-tier3.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-perimeter-tier3.sh" && domain_ran test-control-perimeter-tier3.sh "$_d0" "$?" || domain_ran test-control-perimeter-tier3.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-secret-and-dial-guards.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-secret-and-dial-guards.sh" && domain_ran test-control-secret-and-dial-guards.sh "$_d0" "$?" || domain_ran test-control-secret-and-dial-guards.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-ssrf-host-local.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-ssrf-host-local.sh" && domain_ran test-control-ssrf-host-local.sh "$_d0" "$?" || domain_ran test-control-ssrf-host-local.sh "$_d0" "$?"
fi
# Keep the approval/SSRF dependency group together; independent round trips get their own budget.
if in_block 4; then
    # shellcheck source=tests/stack/control/test-control-editable-allowlist.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-editable-allowlist.sh" && domain_ran test-control-editable-allowlist.sh "$_d0" "$?" || domain_ran test-control-editable-allowlist.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-worker-config.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-worker-config.sh" && domain_ran test-worker-config.sh "$_d0" "$?" || domain_ran test-worker-config.sh "$_d0" "$?"
    echo "== black-box: notification secrets masked in the prefill copy (#848) =="
    jq '.notifications = {
        webhooks: ["https://hooks.example/LEAK-hookA", "", "https://hooks.example/LEAK-hookB"],
        ntfy: {url: "https://ntfy.example/LEAK-ntfyurl", token: "LEAK-ntfytoken"}}' "$C/config.json" >"$C/config.json.tmp" && mv "$C/config.json.tmp" "$C/config.json"
    run_sourced "$C" render_masked_config "$C/data/control" >/dev/null 2>&1
    assert_eq "ntfy url masked to the sentinel" "$(jq -c '.notifications.ntfy.url' "$MASKED" 2>/dev/null)" '{"__secret__":true}'
    assert_eq "ntfy token masked to the sentinel" "$(jq -c '.notifications.ntfy.token' "$MASKED" 2>/dev/null)" '{"__secret__":true}'
    assert_eq "first webhook entry masked to the sentinel with its slot (#2373)" "$(jq -c '.notifications.webhooks[0]' "$MASKED" 2>/dev/null)" '{"__secret__":true,"slot":0}'
    assert_eq "third webhook entry masked to the sentinel with its slot (#2373)" "$(jq -c '.notifications.webhooks[2]' "$MASKED" 2>/dev/null)" '{"__secret__":true,"slot":2}'
    assert_eq "a blank webhook entry stays blank in the masked copy" "$(jq -r '.notifications.webhooks[1]' "$MASKED" 2>/dev/null)" ""
    case "$(cat "$MASKED")" in
    *LEAK-*) bad "masked copy holds no notification secret" "a notification secret leaked into $MASKED" ;;
    *) ok "masked copy holds no notification secret" ;;
    esac
    # shellcheck source=tests/stack/test-spool-audit.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-spool-audit.sh" && domain_ran test-spool-audit.sh "$_d0" "$?" || domain_ran test-spool-audit.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-rig-worker.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-rig-worker.sh" && domain_ran test-rig-worker.sh "$_d0" "$?" || domain_ran test-rig-worker.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-host-firewall.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-host-firewall.sh" && domain_ran test-host-firewall.sh "$_d0" "$?" || domain_ran test-host-firewall.sh "$_d0" "$?"
fi
if in_block 5; then
    # shellcheck source=tests/stack/test-confirm-approval.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-confirm-approval.sh" && domain_ran test-confirm-approval.sh "$_d0" "$?" || domain_ran test-confirm-approval.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-data-management.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-data-management.sh" && domain_ran test-data-management.sh "$_d0" "$?" || domain_ran test-data-management.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-deploy.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-deploy.sh" && domain_ran test-control-deploy.sh "$_d0" "$?" || domain_ran test-control-deploy.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-apply-retry.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-apply-retry.sh" && domain_ran test-apply-retry.sh "$_d0" "$?" || domain_ran test-apply-retry.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-dashboard-carry.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-dashboard-carry.sh" && domain_ran test-dashboard-carry.sh "$_d0" "$?" || domain_ran test-dashboard-carry.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-deploy-layout.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-deploy-layout.sh" && domain_ran test-control-deploy-layout.sh "$_d0" "$?" || domain_ran test-control-deploy-layout.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-lifecycle-verbs.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-lifecycle-verbs.sh" && domain_ran test-control-lifecycle-verbs.sh "$_d0" "$?" || domain_ran test-control-lifecycle-verbs.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-backup.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-backup.sh" && domain_ran test-control-backup.sh "$_d0" "$?" || domain_ran test-control-backup.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor-exposure.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor-exposure.sh" && domain_ran test-doctor-exposure.sh "$_d0" "$?" || domain_ran test-doctor-exposure.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-power-verbs.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-power-verbs.sh" && domain_ran test-control-power-verbs.sh "$_d0" "$?" || domain_ran test-control-power-verbs.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-diagnostics.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-diagnostics.sh" && domain_ran test-control-diagnostics.sh "$_d0" "$?" || domain_ran test-control-diagnostics.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-support-bundle.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-support-bundle.sh" && domain_ran test-control-support-bundle.sh "$_d0" "$?" || domain_ran test-control-support-bundle.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-support-bundle-diy.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-support-bundle-diy.sh" && domain_ran test-support-bundle-diy.sh "$_d0" "$?" || domain_ran test-support-bundle-diy.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-export-only.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-export-only.sh" && domain_ran test-control-export-only.sh "$_d0" "$?" || domain_ran test-control-export-only.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-support-bundle-snapshots.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-support-bundle-snapshots.sh" && domain_ran test-support-bundle-snapshots.sh "$_d0" "$?" || domain_ran test-support-bundle-snapshots.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-grub-hugepages.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-grub-hugepages.sh" && domain_ran test-grub-hugepages.sh "$_d0" "$?" || domain_ran test-grub-hugepages.sh "$_d0" "$?"
    bash "$HERE/test_setup_build_interrupt.sh"
    assert_rc "setup build interruption regression" "$?" 0
    # shellcheck source=tests/stack/test-wizard-setup.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-wizard-setup.sh" && domain_ran test-wizard-setup.sh "$_d0" "$?" || domain_ran test-wizard-setup.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-manual-qa-oracle.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-manual-qa-oracle.sh" && domain_ran test-manual-qa-oracle.sh "$_d0" "$?" || domain_ran test-manual-qa-oracle.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-wizard-tari.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-wizard-tari.sh" && domain_ran test-wizard-tari.sh "$_d0" "$?" || domain_ran test-wizard-tari.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-wizard-addresses.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-wizard-addresses.sh" && domain_ran test-wizard-addresses.sh "$_d0" "$?" || domain_ran test-wizard-addresses.sh "$_d0" "$?"
fi
if in_block 6; then
    # shellcheck source=tests/stack/control/test-control-provisioning.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-provisioning.sh" && domain_ran test-control-provisioning.sh "$_d0" "$?" || domain_ran test-control-provisioning.sh "$_d0" "$?"
    # shellcheck source=tests/stack/control/test-control-runner-drain.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/control/test-control-runner-drain.sh" && domain_ran test-control-runner-drain.sh "$_d0" "$?" || domain_ran test-control-runner-drain.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-identity.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-identity.sh" && domain_ran test-appliance-identity.sh "$_d0" "$?" || domain_ran test-appliance-identity.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-hostname.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-hostname.sh" && domain_ran test-appliance-hostname.sh "$_d0" "$?" || domain_ran test-appliance-hostname.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-defaults.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-defaults.sh" && domain_ran test-appliance-defaults.sh "$_d0" "$?" || domain_ran test-appliance-defaults.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-install.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-install.sh" && domain_ran test-appliance-install.sh "$_d0" "$?" || domain_ran test-appliance-install.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-headless-install.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-headless-install.sh" && domain_ran test-appliance-headless-install.sh "$_d0" "$?" || domain_ran test-appliance-headless-install.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-rig-miner.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-rig-miner.sh" && domain_ran test-appliance-rig-miner.sh "$_d0" "$?" || domain_ran test-appliance-rig-miner.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-rig-config-merge.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-rig-config-merge.sh" && domain_ran test-appliance-rig-config-merge.sh "$_d0" "$?" || domain_ran test-appliance-rig-config-merge.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-rig-token-landing.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-rig-token-landing.sh" && domain_ran test-appliance-rig-token-landing.sh "$_d0" "$?" || domain_ran test-appliance-rig-token-landing.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-wizard-spool.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-wizard-spool.sh" && domain_ran test-appliance-wizard-spool.sh "$_d0" "$?" || domain_ran test-appliance-wizard-spool.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-setup-again.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-setup-again.sh" && domain_ran test-appliance-setup-again.sh "$_d0" "$?" || domain_ran test-appliance-setup-again.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-image-store.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-image-store.sh" && domain_ran test-appliance-image-store.sh "$_d0" "$?" || domain_ran test-appliance-image-store.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-boot.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-boot.sh" && domain_ran test-appliance-boot.sh "$_d0" "$?" || domain_ran test-appliance-boot.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-baked-images.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-baked-images.sh" && domain_ran test-appliance-baked-images.sh "$_d0" "$?" || domain_ran test-appliance-baked-images.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-boot-remint.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-boot-remint.sh" && domain_ran test-appliance-boot-remint.sh "$_d0" "$?" || domain_ran test-appliance-boot-remint.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-address-watch.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-address-watch.sh" && domain_ran test-appliance-address-watch.sh "$_d0" "$?" || domain_ran test-appliance-address-watch.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-boot-stack-health.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-boot-stack-health.sh" && domain_ran test-appliance-boot-stack-health.sh "$_d0" "$?" || domain_ran test-appliance-boot-stack-health.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-cert-advisory.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-cert-advisory.sh" && domain_ran test-appliance-cert-advisory.sh "$_d0" "$?" || domain_ran test-appliance-cert-advisory.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-boot-network-advisory.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-boot-network-advisory.sh" && domain_ran test-appliance-boot-network-advisory.sh "$_d0" "$?" || domain_ran test-appliance-boot-network-advisory.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-boot-release.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-boot-release.sh" && domain_ran test-appliance-boot-release.sh "$_d0" "$?" || domain_ran test-appliance-boot-release.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-build-compose-source.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-build-compose-source.sh" && domain_ran test-appliance-build-compose-source.sh "$_d0" "$?" || domain_ran test-appliance-build-compose-source.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-os-update.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-os-update.sh" && domain_ran test-appliance-os-update.sh "$_d0" "$?" || domain_ran test-appliance-os-update.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-boot-labels.sh" && domain_ran test-appliance-boot-labels.sh "$_d0" "$?" || domain_ran test-appliance-boot-labels.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-os-update-verbs.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-os-update-verbs.sh" && domain_ran test-appliance-os-update-verbs.sh "$_d0" "$?" || domain_ran test-appliance-os-update-verbs.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-power-verbs.sh" && domain_ran test-appliance-power-verbs.sh "$_d0" "$?" || domain_ran test-appliance-power-verbs.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-data-floor.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-data-floor.sh" && domain_ran test-appliance-data-floor.sh "$_d0" "$?" || domain_ran test-appliance-data-floor.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-os-update-lock.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-os-update-lock.sh" && domain_ran test-appliance-os-update-lock.sh "$_d0" "$?" || domain_ran test-appliance-os-update-lock.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-os-update-reboot.sh" && domain_ran test-appliance-os-update-reboot.sh "$_d0" "$?" || domain_ran test-appliance-os-update-reboot.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-kernel-boot.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-kernel-boot.sh" && domain_ran test-appliance-kernel-boot.sh "$_d0" "$?" || domain_ran test-appliance-kernel-boot.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-serial-getty.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-serial-getty.sh" && domain_ran test-appliance-serial-getty.sh "$_d0" "$?" || domain_ran test-appliance-serial-getty.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-rootfs-apt.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-rootfs-apt.sh" && domain_ran test-appliance-rootfs-apt.sh "$_d0" "$?" || domain_ran test-appliance-rootfs-apt.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-reset.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-reset.sh" && domain_ran test-appliance-reset.sh "$_d0" "$?" || domain_ran test-appliance-reset.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-reset-slot.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-reset-slot.sh" && domain_ran test-appliance-reset-slot.sh "$_d0" "$?" || domain_ran test-appliance-reset-slot.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-overlay-heal.sh" && domain_ran test-appliance-overlay-heal.sh "$_d0" "$?" || domain_ran test-appliance-overlay-heal.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-stack-stop.sh" && domain_ran test-appliance-stack-stop.sh "$_d0" "$?" || domain_ran test-appliance-stack-stop.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-reset-slot-boot.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-reset-slot-boot.sh" && domain_ran test-appliance-reset-slot-boot.sh "$_d0" "$?" || domain_ran test-appliance-reset-slot-boot.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-reset-lock.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-reset-lock.sh" && domain_ran test-appliance-reset-lock.sh "$_d0" "$?" || domain_ran test-appliance-reset-lock.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-caddyfile-optional-env.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-caddyfile-optional-env.sh" && domain_ran test-appliance-caddyfile-optional-env.sh "$_d0" "$?" || domain_ran test-appliance-caddyfile-optional-env.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-rotate-secrets-lock.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-rotate-secrets-lock.sh" && domain_ran test-appliance-rotate-secrets-lock.sh "$_d0" "$?" || domain_ran test-appliance-rotate-secrets-lock.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-firstboot-install-lock.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-firstboot-install-lock.sh" && domain_ran test-appliance-firstboot-install-lock.sh "$_d0" "$?" || domain_ran test-appliance-firstboot-install-lock.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-readonly-verbs-lock.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-readonly-verbs-lock.sh" && domain_ran test-readonly-verbs-lock.sh "$_d0" "$?" || domain_ran test-readonly-verbs-lock.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-cli-verb-ledger-lock.sh" && domain_ran test-cli-verb-ledger-lock.sh "$_d0" "$?" || domain_ran test-cli-verb-ledger-lock.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-identity-boot.sh" && domain_ran test-appliance-identity-boot.sh "$_d0" "$?" || domain_ran test-appliance-identity-boot.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-boot-verdicts.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-boot-verdicts.sh" && domain_ran test-appliance-boot-verdicts.sh "$_d0" "$?" || domain_ran test-appliance-boot-verdicts.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-machine-id-journal.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-machine-id-journal.sh" && domain_ran test-appliance-machine-id-journal.sh "$_d0" "$?" || domain_ran test-appliance-machine-id-journal.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-media.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-media.sh" && domain_ran test-appliance-media.sh "$_d0" "$?" || domain_ran test-appliance-media.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-media-console.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-media-console.sh" && domain_ran test-appliance-media-console.sh "$_d0" "$?" || domain_ran test-appliance-media-console.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-rauc-loop-wait.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-rauc-loop-wait.sh" && domain_ran test-rauc-loop-wait.sh "$_d0" "$?" || domain_ran test-rauc-loop-wait.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-lifecycle.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-lifecycle.sh" && domain_ran test-lifecycle.sh "$_d0" "$?" || domain_ran test-lifecycle.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor-surface.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor-surface.sh" && domain_ran test-doctor-surface.sh "$_d0" "$?" || domain_ran test-doctor-surface.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor-memory.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor-memory.sh" && domain_ran test-doctor-memory.sh "$_d0" "$?" || domain_ran test-doctor-memory.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-lock-reinvoke-wiring.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-lock-reinvoke-wiring.sh" && domain_ran test-lock-reinvoke-wiring.sh "$_d0" "$?" || domain_ran test-lock-reinvoke-wiring.sh "$_d0" "$?"
fi
if in_block 7; then
    # shellcheck source=tests/stack/release/test-release.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release.sh" && domain_ran test-release.sh "$_d0" "$?" || domain_ran test-release.sh "$_d0" "$?"
    # shellcheck source=tests/stack/release/test-release-notes.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-notes.sh" && domain_ran test-release-notes.sh "$_d0" "$?" || domain_ran test-release-notes.sh "$_d0" "$?"
    # shellcheck source=tests/stack/release/test-release-toolchain.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-toolchain.sh" && domain_ran test-release-toolchain.sh "$_d0" "$?" || domain_ran test-release-toolchain.sh "$_d0" "$?"
    # shellcheck source=tests/stack/release/test-release-publish.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-publish.sh" && domain_ran test-release-publish.sh "$_d0" "$?" || domain_ran test-release-publish.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-registry.sh" && domain_ran test-release-registry.sh "$_d0" "$?" || domain_ran test-release-registry.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-rehearsal.sh" && domain_ran test-release-rehearsal.sh "$_d0" "$?" || domain_ran test-release-rehearsal.sh "$_d0" "$?"
    # shellcheck source=tests/stack/release/test-release-rootfs-publish.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/release/test-release-rootfs-publish.sh" && domain_ran test-release-rootfs-publish.sh "$_d0" "$?" || domain_ran test-release-rootfs-publish.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-unit-helpers.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-unit-helpers.sh" && domain_ran test-unit-helpers.sh "$_d0" "$?" || domain_ran test-unit-helpers.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-status-sync-hold.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-status-sync-hold.sh" && domain_ran test-status-sync-hold.sh "$_d0" "$?" || domain_ran test-status-sync-hold.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-cli.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-cli.sh" && domain_ran test-cli.sh "$_d0" "$?" || domain_ran test-cli.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-deps-python.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-deps-python.sh" && domain_ran test-deps-python.sh "$_d0" "$?" || domain_ran test-deps-python.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-config.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-config.sh" && domain_ran test-config.sh "$_d0" "$?" || domain_ran test-config.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-network-subnet.sh" && domain_ran test-network-subnet.sh "$_d0" "$?" || domain_ran test-network-subnet.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-config-document.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-config-document.sh" && domain_ran test-config-document.sh "$_d0" "$?" || domain_ran test-config-document.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-render-quadlet.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-render-quadlet.sh" && domain_ran test-render-quadlet.sh "$_d0" "$?" || domain_ran test-render-quadlet.sh "$_d0" "$?"
    # shellcheck source=tests/stack/doctor/test-doctor-appliance.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/doctor/test-doctor-appliance.sh" && domain_ran test-doctor-appliance.sh "$_d0" "$?" || domain_ran test-doctor-appliance.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-setup.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-setup.sh" && domain_ran test-appliance-setup.sh "$_d0" "$?" || domain_ran test-appliance-setup.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-restore.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-restore.sh" && domain_ran test-appliance-restore.sh "$_d0" "$?" || domain_ran test-appliance-restore.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-restore-legacy.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-restore-legacy.sh" && domain_ran test-appliance-restore-legacy.sh "$_d0" "$?" || domain_ran test-appliance-restore-legacy.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-restore-publish.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-restore-publish.sh" && domain_ran test-appliance-restore-publish.sh "$_d0" "$?" || domain_ran test-appliance-restore-publish.sh "$_d0" "$?"
    # shellcheck source=tests/stack/appliance/test-appliance-restore-reject.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-restore-reject.sh" && domain_ran test-appliance-restore-reject.sh "$_d0" "$?" || domain_ran test-appliance-restore-reject.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/appliance/test-appliance-restore-commit.sh" && domain_ran test-appliance-restore-commit.sh "$_d0" "$?" || domain_ran test-appliance-restore-commit.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-backup.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-backup.sh" && domain_ran test-backup.sh "$_d0" "$?" || domain_ran test-backup.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-backup-data-paths.sh" && domain_ran test-backup-data-paths.sh "$_d0" "$?" || domain_ran test-backup-data-paths.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-backup-recovery.sh" && domain_ran test-backup-recovery.sh "$_d0" "$?" || domain_ran test-backup-recovery.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-backup-stop-scope.sh" && domain_ran test-backup-stop-scope.sh "$_d0" "$?" || domain_ran test-backup-stop-scope.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-cli-restore-hardening.sh" && domain_ran test-cli-restore-hardening.sh "$_d0" "$?" || domain_ran test-cli-restore-hardening.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-cli-restore-sqlite.sh" && domain_ran test-cli-restore-sqlite.sh "$_d0" "$?" || domain_ran test-cli-restore-sqlite.sh "$_d0" "$?"
    _d0=$((PASS + FAIL)) && source "$HERE/test-restore-configless.sh" && domain_ran test-restore-configless.sh "$_d0" "$?" || domain_ran test-restore-configless.sh "$_d0" "$?"
    # shellcheck source=tests/stack/test-install-verify.sh disable=SC2015
    _d0=$((PASS + FAIL)) && source "$HERE/test-install-verify.sh" && domain_ran test-install-verify.sh "$_d0" "$?" || domain_ran test-install-verify.sh "$_d0" "$?"
fi
host_fence_final_check
[ -z "$_tally" ] || printf '%s %s %s\n' "$STACK_BLOCK" "$PASS" "$FAIL" >>"$_tally"
stack_verdict "pithead tests, block $STACK_BLOCK of $STACK_BLOCKS"
