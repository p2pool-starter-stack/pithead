#!/usr/bin/env bash
#
# Pithead end-to-end integration test runner (issue #54).
#
# Drives a REAL, already-provisioned Pithead server through the config matrix and asserts the
# stack behaves — containers healthy, nodes synced, miners mining, the dashboard reading the
# right live state, status exit codes correct, and secrets preserved across re-applies.
#
# The box is assumed already deployed and synced with miners connected; the harness moves
# between scenarios with non-interactive `pithead apply -y` (recreates only changed
# containers, reuses the synced chain data dirs — never re-syncs, never re-provisions Tor).
# It saves the box's original config.json up front and restores it at the end.
#
#   ./run.sh --host user@1.2.3.4 [--dir ~/pithead] [options]
#   ./run.sh --local             [--dir /path/to/stack] [options]
#
# Read-only against the canonical chain data dirs; safe to run against the live box. See
# docs/dev/integration-testing.md for provisioning, the safety model, and CI/release wiring.
#
set -uo pipefail # NOT -e: we deliberately continue-on-error to collect the whole matrix.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/lib.sh" || exit $?
# shellcheck source=tests/integration/scenarios.sh
source "$HERE/scenarios.sh" || exit $?
source "$HERE/lib/rigforge-apply-settle.sh" || exit $?
source "$HERE/lib/backup-prune.sh" || exit $?
# shellcheck source=tests/integration/lib/rig-key-ledger.sh
source "$HERE/lib/rig-key-ledger.sh" || exit $? # must precede any module that marks a write (#1379)
# shellcheck source=tests/integration/lib/rigforge-writable-keys.sh
source "$HERE/lib/rigforge-writable-keys.sh" || exit $?
# shellcheck source=tests/integration/lib/rigforge-upgrade.sh
source "$HERE/lib/rigforge-upgrade.sh" || exit $?
# shellcheck source=tests/integration/lib/fault-rules.sh
source "$HERE/lib/fault-rules.sh" || exit $?
# shellcheck source=tests/integration/lib/borrow-rearm.sh
source "$HERE/lib/borrow-rearm.sh" || exit $?
# shellcheck source=tests/integration/lib/zmq-probe.sh
source "$HERE/lib/zmq-probe.sh" || exit $?
source "$HERE/lib/zmq-block.sh" || exit $?
# shellcheck source=tests/integration/lib/mergemine-probe.sh
source "$HERE/lib/mergemine-probe.sh" || exit $?
# shellcheck source=tests/integration/lib/post-op-invariants.sh
source "$HERE/lib/post-op-invariants.sh" || exit $?
# shellcheck source=tests/integration/lib/hugepage-probe.sh
source "$HERE/lib/hugepage-probe.sh" || exit $?

# --- Defaults / globals -----------------------------------------------------
IT_MODE="ssh"
IT_SSH_DEST=""
IT_SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
IT_REMOTE_DIR="pithead"
IT_PITHEAD="./pithead"
IT_CURRENT_SCENARIO=""
ONLY_SCENARIO=""
CHECK_ONLY=0
READINESS=0
RUN_LIFECYCLE=0
RUN_RESET_DASHBOARD=0
RUN_FAULTS=0
FAULT_SSH=0
FAULT_SSH_DEST=""
RUN_AUTH_FAIL_CLOSED=0
RUN_SVC_RESTART=0
RUN_HARDENING=0
RUN_ROTATE_ONION=0
RUN_RIGFORGE=0
RUN_RIGFORGE_CONTROL=0
RUN_FAILOVER_VIEW=0
RUN_SUBNET=0
RUN_ROTATE_SECRETS=0
RUN_IMAGE_UPGRADE=0
IMAGE_UPGRADE_FROM_SHA=""
IMAGE_UPGRADE_TO_SHA=""
RUN_XVB_ROUTING=0
RUN_ALERT_EGRESS=0
RUN_MERGEMINE_SUBMIT=0
RUN_TARI_STRANDED=0
RUN_MONERO_STRANDED=0
RUN_MERGEMINE_LOCALNET=0
RIG_HOST=""
RIG_NAME=""
RIGFORGE_BOOTSTRAP_VERSION=""
RIG_CONTROL_PORT="8082"
SAFETY_BACKUP=0
BACKUP_ONLY=0
SAFETY_ARCHIVE=""
RESET_DASHBOARD_DECOY_DASHBOARD=""
RESET_DASHBOARD_DECOY_P2POOL=""
SAFETY_RESTORE_FAILED=0
SAFETY_RESTORE_FAIL_REASON=""
_SAFETY_RESTORE_ARMED=0
_SAFETY_FOREIGN_TRAP=""
KEEP_STATE=0
EXPECTED_WORKERS=2
SKIP_MINING_ASSERTS=0
REMOTE_MONERO_HOST=""
REMOTE_MONERO_RPC_PORT=""
REMOTE_MONERO_ZMQ_PORT=""
REMOTE_TARI_HOST=""
PRUNED_DATA_DIR=""
FULL_DATA_DIR=""
OUT_DIR="$HERE/results"
BASELINE_CONFIG=""
BASELINE_PRUNE=""
BASELINE_SECRET_FP=""
BASELINE_EXACT_SECRET_FP=""

INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-usage.sh
source "$HERE/lib/run-usage.sh" || exit $?
# shellcheck source=tests/integration/lib/run-cli.sh
source "$HERE/lib/run-cli.sh" || exit $?
# shellcheck source=tests/integration/lib/run-matrix.sh
source "$HERE/lib/run-matrix.sh" || exit $?
# shellcheck source=tests/integration/lib/run-egress-claim.sh
source "$HERE/lib/run-egress-claim.sh" || exit $?
# shellcheck source=tests/integration/lib/run-onion-targets.sh
source "$HERE/lib/run-onion-targets.sh" || exit $?
# shellcheck source=tests/integration/lib/run-state.sh
source "$HERE/lib/run-state.sh" || exit $?
# shellcheck source=tests/integration/lib/run-tari-wallet.sh
source "$HERE/lib/run-tari-wallet.sh" || exit $?
# shellcheck source=tests/integration/lib/run-lan-guard.sh
source "$HERE/lib/run-lan-guard.sh" || exit $?
# shellcheck source=tests/integration/lib/run-scenario.sh
source "$HERE/lib/run-scenario.sh" || exit $?
# shellcheck source=tests/integration/lib/run-source-image.sh
source "$HERE/lib/run-source-image.sh" || exit $?
# shellcheck source=tests/integration/lib/run-wizard-defaults.sh
source "$HERE/lib/run-wizard-defaults.sh" || exit $?
# shellcheck source=tests/integration/lib/run-wizard-eof.sh
source "$HERE/lib/run-wizard-eof.sh" || exit $?
# shellcheck source=tests/integration/lib/run-connection-announcements.sh
source "$HERE/lib/run-connection-announcements.sh" || exit $?
# shellcheck source=tests/integration/lib/run-reset-restore.sh
source "$HERE/lib/run-reset-restore.sh" || exit $?
# shellcheck source=tests/integration/lib/run-pool-preview.sh
source "$HERE/lib/run-pool-preview.sh" || exit $?
# shellcheck source=tests/integration/lib/run-support-bundle.sh
source "$HERE/lib/run-support-bundle.sh" || exit $?
# shellcheck source=tests/integration/lib/run-lifecycle.sh
source "$HERE/lib/run-lifecycle.sh" || exit $?
# shellcheck source=tests/integration/lib/run-reset-dashboard.sh
source "$HERE/lib/run-reset-dashboard.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rotate-secrets.sh
source "$HERE/lib/run-rotate-secrets.sh" || exit $?
# shellcheck source=tests/integration/lib/run-monero-backups.sh
source "$HERE/lib/run-monero-backups.sh" || exit $?
# shellcheck source=tests/integration/lib/run-fault-helpers.sh
source "$HERE/lib/run-fault-helpers.sh" || exit $?
# shellcheck source=tests/integration/lib/run-faults.sh
source "$HERE/lib/run-faults.sh" || exit $?
# shellcheck source=tests/integration/lib/run-pool-sync-fault.sh
source "$HERE/lib/run-pool-sync-fault.sh" || exit $?
# shellcheck source=tests/integration/lib/run-tor-probe-fault.sh
source "$HERE/lib/run-tor-probe-fault.sh" || exit $?
# shellcheck source=tests/integration/lib/run-pool-peer-loss.sh
source "$HERE/lib/run-pool-peer-loss.sh" || exit $?
# shellcheck source=tests/integration/lib/run-egress-status.sh
source "$HERE/lib/run-egress-status.sh" || exit $?
# shellcheck source=tests/integration/lib/run-webhook-validation.sh
source "$HERE/lib/run-webhook-validation.sh" || exit $?
# shellcheck source=tests/integration/lib/run-auth-probe.sh
source "$HERE/lib/run-auth-probe.sh" || exit $?
# shellcheck source=tests/integration/lib/run-hardening.sh
source "$HERE/lib/run-hardening.sh" || exit $?
source "$HERE/lib/run-tari-off-preview.sh" || exit $?
# shellcheck source=tests/integration/lib/run-stack-actions.sh
source "$HERE/lib/run-stack-actions.sh" || exit $?
# shellcheck source=tests/integration/lib/run-svc-restart.sh
source "$HERE/lib/run-svc-restart.sh" || exit $?
# shellcheck source=tests/integration/lib/run-system-api.sh
source "$HERE/lib/run-system-api.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rotate-onion.sh
source "$HERE/lib/run-rotate-onion.sh" || exit $?
# shellcheck source=tests/integration/lib/tor-lifecycle-receipts.sh
source "$HERE/lib/tor-lifecycle-receipts.sh" || exit $?
# shellcheck source=tests/integration/lib/run-safety.sh
source "$HERE/lib/run-safety.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rigforge.sh
source "$HERE/lib/run-rigforge.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rig-control.sh
source "$HERE/lib/run-rig-control.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rig-reverse.sh
source "$HERE/lib/run-rig-reverse.sh" || exit $?
# shellcheck source=tests/integration/lib/live-gates.sh
source "$HERE/lib/live-gates.sh" || exit $?
# shellcheck source=tests/integration/lib/run-alert-egress.sh
source "$HERE/lib/run-alert-egress.sh" || exit $?
# shellcheck source=tests/integration/lib/run-mergemine-submit.sh
source "$HERE/lib/run-mergemine-submit.sh" || exit $?
# shellcheck source=tests/integration/lib/run-tari-stranded.sh
source "$HERE/lib/run-tari-stranded.sh" || exit $?
# shellcheck source=tests/integration/lib/run-monero-stranded.sh
source "$HERE/lib/run-monero-stranded.sh" || exit $?
# shellcheck source=tests/integration/lib/run-mergemine-localnet.sh
source "$HERE/lib/run-mergemine-localnet.sh" || exit $?
# shellcheck source=tests/integration/lib/run-failover-view.sh
source "$HERE/lib/run-failover-view.sh" || exit $?
# --- Main -------------------------------------------------------------------

main() {
    parse_args "$@"

    # Bench coordination (#430): take the shared-rig flock ON THE TARGET before the first
    # service/API-touching action (preflight already reads the box), and hold it for the whole
    # run — rigforge's gates and pithead runs on the same box refuse (exit 75, holder named)
    # instead of colliding. Read-only modes take a SHARED lock so concurrent readers coexist;
    # everything else mutates the stack, so it takes the EXCLUSIVE one. RIG_LOCK_WAIT=1 queues
    # instead of failing. In --host mode the lock is held on the remote via a long-lived ssh
    # that dies with this process (see lib.sh:rig_lock_remote).
    local lock_suite="run.sh matrix" lock_shared=""
    if [ "$READINESS" = "1" ]; then
        lock_suite="run.sh --readiness" lock_shared="shared"
    elif [ "$CHECK_ONLY" = "1" ]; then
        lock_suite="run.sh --check" lock_shared="shared"
    fi
    if [ -n "${RIG_LOCK_PARENT_ACTOR:-}" ] || [ -n "${RIG_LOCK_PARENT_NONCE:-}" ]; then
        rig_lock_parent_use || exit 1
    elif [ "$IT_MODE" = "local" ]; then
        rig_lock pithead "$lock_suite" "$lock_shared"
    else
        rig_lock_remote pithead "$lock_suite" "$lock_shared" "$IT_SSH_DEST" "${IT_SSH_OPTS[@]}"
    fi

    if [ -n "${IT_SCRATCH_DIR:-}" ]; then
        rx 'test "$TMPDIR" = "$IT_SCRATCH_DIR" && test -d "$TMPDIR" && test ! -L "$TMPDIR" &&
            f=$(mktemp "$TMPDIR/rx-scratch.XXXXXX") || exit 1
            scratch_device=$(stat -c %d "$f") && parent_device=$(stat -c %d "$TMPDIR/..") &&
                test -n "$scratch_device" && test "$scratch_device" = "$parent_device"
            rc=$?; rm -f "$f" || exit 1; exit "$rc"'
        assert_rc "runner scratch usable in target rx shell (bench-ci#965)" "$?" 0
        [ "$IT_FAIL" -eq 0 ] || return 1
    fi
    preflight

    # Non-destructive release-server fitness assessment.
    if [ "$READINESS" = "1" ]; then
        assert_release_readiness
        summary
        return
    fi

    # Non-destructive health check: assert the current live state and stop.
    if [ "$CHECK_ONLY" = "1" ]; then
        assert_current_state
        summary
        return
    fi

    # Optional rollback net for the destructive phases that follow.
    [ "$BACKUP_ONLY" != 1 ] || arm_safety_abort_restore
    if ! safety_backup; then
        summary
        return
    fi
    if [ "$BACKUP_ONLY" = 1 ]; then
        safety_cleanup || {
            summary
            return
        }
        SAFETY_ARCHIVE=""
        it_pass "backup-only selection completed; scenarios and lifecycle operations excluded"
        summary
        return
    fi
    [ -z "$SAFETY_ARCHIVE" ] || arm_safety_abort_restore
    # Sampled for the whole destructive run, restore included; gated before each summary (#2685).
    hugepages_begin

    # Upgrade first: old images are still running when the harness starts, and every later phase
    # then exercises the declared candidate image set. Do not mutate further after a failed
    # upgrade/provenance check; go straight through the existing rollback/restore path.
    if [ "$RUN_IMAGE_UPGRADE" = "1" ]; then
        local upgrade_fails_before="$IT_FAIL"
        run_image_upgrade
        if [ "$IT_FAIL" -gt "$upgrade_fails_before" ]; then
            if [ "$_UPGRADE_RESTORE_ARMED" = "1" ]; then
                restore_upgrade_baseline
            else
                safety_rollback_if_failed
                restore_baseline
            fi
            [ "$SAFETY_RESTORE_FAILED" = 0 ] && _SAFETY_RESTORE_ARMED=0
            safety_cleanup
            hugepages_finish
            summary
            return
        fi
    fi

    local name rest
    if [ -n "$ONLY_SCENARIO" ]; then
        rest="$(scenario_overrides "$ONLY_SCENARIO")" || {
            it_err "Unknown scenario: $ONLY_SCENARIO"
            exit 2
        }
        run_scenario "$ONLY_SCENARIO" "$rest"
    else
        while IFS=$'\t' read -r name rest; do
            [ -z "$name" ] && continue
            # </dev/null: never let a child (ssh inside run_scenario) drain the loop's stdin and
            # silently skip the remaining scenarios. rx already uses `ssh -n`; this is belt-and-suspenders.
            run_scenario "$name" "$rest" </dev/null
        done < <(scenario_matrix)
    fi

    local rig_control_ok=1
    if [ "$RUN_RIGFORGE_CONTROL" = "1" ]; then
        run_rigforge_control || rig_control_ok=0
        [ "$rig_control_ok" = 1 ] && wait_borrow_rearm || rig_control_ok=0
    elif [ "$RUN_RIGFORGE" = "1" ]; then
        run_rigforge_integration
    fi
    local lifecycle_ok=1 _gated
    LIFECYCLE_STACK_INTACT=0
    if [ "$rig_control_ok" != 1 ]; then
        for _gated in LIFECYCLE:lifecycle RESET_DASHBOARD:reset-dashboard ROTATE_SECRETS:rotate-secrets FAULTS:fault-injection AUTH_FAIL_CLOSED:auth-fail-closed SVC_RESTART:svc-restart HARDENING:hardening ROTATE_ONION:rotate-onion \
            XVB_ROUTING:xvb-routing ALERT_EGRESS:alert-egress MERGEMINE_SUBMIT:mergemine-submit TARI_STRANDED:tari-stranded MONERO_STRANDED:monero-stranded \
            MERGEMINE_LOCALNET:mergemine-localnet FAILOVER_VIEW:failover-view SUBNET:subnet; do
            local _flag="RUN_${_gated%%:*}"
            [ "${!_flag}" = 1 ] && it_skip_phase "${_gated#*:}" "the rigforge-control phase failed, so the rig is not back on its baseline"
        done
    fi
    [ "$rig_control_ok" = 1 ] && [ "$RUN_SUBNET" = "1" ] && run_subnet_scenario
    if [ "$rig_control_ok" = 1 ] && [ "$RUN_LIFECYCLE" = "1" ]; then
        local lifecycle_fails="$IT_FAIL"
        run_p2pool_preview || lifecycle_ok=0
        run_lifecycle || lifecycle_ok=0
        [ "$lifecycle_ok" = 1 ] || [ "$IT_FAIL" -gt "$lifecycle_fails" ] ||
            it_fail "lifecycle phase stopped${IT_LC_STEP:+ at $IT_LC_STEP} without recording a failure" "the rows above show how far it got"
        if [ "$lifecycle_ok" = 1 ] || [ "$LIFECYCLE_STACK_INTACT" = 1 ]; then
            run_system_api
        else
            it_skip_phase "system-api" "the lifecycle phase failed, so there is no healthy stack to switch (#3975)"
        fi
    fi
    if [ "$rig_control_ok" = 1 ] && [ "$RUN_FAULTS" = "1" ]; then
        if [ "$lifecycle_ok" = 1 ] || [ "$LIFECYCLE_STACK_INTACT" = 1 ]; then
            if ! run_fault_injection_maybe; then
                SAFETY_RESTORE_FAILED=1
                it_fail "fault phase storage verified before continuing" "ENOSPC cleanup unverified; retain the safety archive for operator recovery"
                hugepages_finish
                summary
                return 1
            fi
        else
            it_skip_phase "fault-injection" "the lifecycle phase failed, so there is no healthy stack to inject faults into (#2501)"
        fi
    fi # fault-injection gate
    [ "$rig_control_ok" = 1 ] && [ "$RUN_RESET_DASHBOARD" = "1" ] && run_reset_dashboard
    [ "$rig_control_ok" = 1 ] && [ "$RUN_ROTATE_SECRETS" = "1" ] && run_rotate_secrets
    [ "$rig_control_ok" = 1 ] && [ "$RUN_AUTH_FAIL_CLOSED" = "1" ] && run_auth_fail_closed
    [ "$rig_control_ok" = 1 ] && [ "$RUN_SVC_RESTART" = "1" ] && run_svc_restart
    [ "$rig_control_ok" = 1 ] && [ "$RUN_HARDENING" = "1" ] && run_hardening
    [ "$rig_control_ok" = 1 ] && [ "$RUN_ROTATE_ONION" = "1" ] && run_rotate_onion
    [ "$rig_control_ok" = 1 ] && [ "$RUN_XVB_ROUTING" = "1" ] && run_xvb_routing_smoke
    [ "$rig_control_ok" = 1 ] && [ "$RUN_ALERT_EGRESS" = "1" ] && run_alert_egress_smoke
    [ "$rig_control_ok" = 1 ] && [ "$RUN_MERGEMINE_SUBMIT" = "1" ] && run_mergemine_submit
    [ "$rig_control_ok" = 1 ] && [ "$RUN_TARI_STRANDED" = "1" ] && run_tari_stranded
    [ "$rig_control_ok" = 1 ] && [ "$RUN_MONERO_STRANDED" = "1" ] && run_monero_stranded
    [ "$rig_control_ok" = 1 ] && [ "$RUN_MERGEMINE_LOCALNET" = "1" ] && run_mergemine_localnet
    [ "$rig_control_ok" = 1 ] && [ "$RUN_FAILOVER_VIEW" = "1" ] && run_failover_view

    # An image gate always returns the exact old release and its quiesced writable state. Other runs
    # roll back only on failure, then put config.json back where it started. Drop the archive only
    # after verification.
    if [ "$_UPGRADE_RESTORE_ARMED" = "1" ]; then
        restore_upgrade_baseline
    else
        safety_rollback_if_failed
        restore_baseline
    fi
    [ "$SAFETY_RESTORE_FAILED" = 0 ] && _SAFETY_RESTORE_ARMED=0
    safety_cleanup
    hugepages_finish
    summary
}

main "$@"
