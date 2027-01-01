#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE/.."
modules=(run-usage.sh run-cli.sh run-matrix.sh run-egress-claim.sh run-onion-targets.sh run-state.sh run-tari-wallet.sh run-lan-guard.sh run-scenario.sh run-source-image.sh run-wizard-defaults.sh run-wizard-eof.sh run-connection-announcements.sh run-reset-restore.sh run-pool-preview.sh run-support-bundle.sh run-lifecycle.sh run-reset-dashboard.sh run-rotate-secrets.sh run-monero-backups.sh run-fault-helpers.sh run-faults.sh run-pool-sync-fault.sh run-tor-probe-fault.sh run-pool-peer-loss.sh run-egress-status.sh run-webhook-validation.sh run-auth-probe.sh run-hardening.sh run-tari-off-preview.sh run-stack-actions.sh run-svc-restart.sh run-stratum-tls-repair.sh run-rotate-onion.sh run-safety.sh run-rigforge.sh run-rig-control.sh run-rig-reverse.sh run-alert-egress.sh run-mergemine-submit.sh run-tari-stranded.sh run-monero-stranded.sh run-mergemine-localnet.sh run-failover-view.sh)

echo "== run.sh modules load completely in their preserved order =="
expected_modules="$(printf 'lib/%s ' "${modules[@]}" | sed 's/ $//')"
actual_modules="$(sed -n 's|^source "$HERE/\(lib/run-[a-z-]*\.sh\)".*|\1|p' "$ROOT/run.sh" | tr '\n' ' ' | sed 's/ $//')"
[ "$actual_modules" = "$expected_modules" ] || {
    echo "integration module order mismatch: $actual_modules" >&2
    exit 1
}

expected_functions='usage parse_args print_list push_config env_on_box running_services _pred_mining_probe_running assert_mining_probe_ready service_state secret_fingerprint preflight record_manifest run_scenario reconcile_rig_stratum finish_scenario_stratum clearnet_flag_effective restore_firewall_after_clearnet assert_host_claims_spent_sync assert_onion_targets _onion_reachable_external dashboard_onion_runtime_matches assert_running_state assert_egress_dial_pair public_remotes_in_proc_tcp _pred_tari_payouts_found _pred_tari_node_synced _pred_tari_wallet_grpc _tari_payout_scan_note _pred_payout_wallet_ready _pred_monero_wallet_caught_up assert_payout_wallet_ready assert_tari_payout_scan _lan_probe _lan_flush_rules _lan_strip _lan_capture _lan_probe_open _lan_assert_open assert_lan_guard_live assert_lan_guard_timer_flush _lan_timer_pause _lan_exit_code assert_lan_guard_crash_restart assert_lan_guard_boot_restore assert_lan_guard_boot_failure assert_scenario assert_egress_posture assert_xvb_over_tor assert_metrics_via_caddy assert_doctor_ok assert_share_stats_live assert_telemetry_tables_present assert_current_state box_fstype box_avail_gb box_mode _pred_readiness_monero _pred_readiness_status status_verdict_lines assert_release_readiness lifecycle_gate_snippet retain_lifecycle_gate_samples lifecycle_gate_sample source_image_reconcile_snippet run_source_image_reconcile run_image_permissions wizard_restore_baseline run_cli_wizard_defaults cli_wizard_defaults_trial run_cli_wizard_eof connection_announcements_snippet run_connection_announcements run_restore_dashboard_probe run_reset_restore run_reset_restore_fixture reset_restore_wait_reboot reset_restore_shutdown_clean reset_restore_wait_empty run_p2pool_preview run_support_bundle _run_lifecycle kept_data_snapshot_snippet kept_chain_files_snippet run_uninstall_round_trip telemetry_rows_diff _pred_status_down _monerod_is _pred_monerod_missing _pred_monerod_unhealthy _pred_monerod_healthy _pred_proxy_stopped _pred_failover_armed _pred_p2pool_running _pred_tor_stopped _pred_tor_healthy _reset_dashboard_services_healthy run_reset_dashboard _rotate_proxy_live_args _rotate_monero_rpc_probe _rotate_proxy_token_accepted _rotate_stratum_auth _rotate_proxy_upstream_active _rotate_rig_accepted _rotate_proxy_accepted_after _rotate_p2pool_monero_live _rotate_new_baks _rotate_cleanup_baks _rotate_abort_restore run_rotate_secrets _backup_node_serving fault_monero_backups _rig_active_pool _pred_rig_pool_differs _pred_rig_pool_returned _rig_pool_leg _assert_dashboard_logged _pred_proxy_running _pred_guarded_services_healthy prove_readmit_after_recreate fault_node_down fault_unhealthy fault_missing fault_db_readonly fault_firewall_rollback _gf_flows _gf_down fault_firewall_grandfathered_flow fault_tor_down fault_clock_drift fault_disk_enospc _pred_p2pool_peers _pred_dnswatch_listening fault_p2pool_cold_cache_dns _restore_p2pool_peer_lists run_fault_injection run_fault_injection_maybe p2pool_sidechain_sync_snippet fault_p2pool_sidechain_sync tor_probe_ns_ipt _tor_probe_mining_sample _tor_probe_witness_latch _tor_probe_record_witness fault_tor_probe_egress _tor_probe_recovered tor_newnym_budget_reset fault_tor_newnym_exhausted _tor_newnym_exhausted_recovered tor_recovery_lock_snapshot_snippet tor_recovery_probe_now_s tor_recovery_healthy_probe tor_state_write_probe tor_diagnostics_live_probe p2pool_ns_ipt p2pool_peer_loss_rules p2pool_peer_loss_count p2pool_peer_total p2pool_started_at _pred_p2pool_peerless _pred_p2pool_restarted _pred_p2pool_has_peers _pred_p2pool_rejoin_logged fault_p2pool_peer_loss _await_egress_state fault_firewall_status_alert fault_firewall_boot_restore run_webhook_validation _env_token_cmd _set_env_token _empty_token_probe _spool_write _uuid4 _wait_control_status _control_unit_dir_on_box _control_service_exec_start _remove_control_units run_hardening run_auth_fail_closed tari_preview_diagnostic run_tari_off_preview _container_started_ns _monerod_started_after_tor _hardening_restart_tor_redial_rows _hardening_stack_action_rows _svc_restart_request run_svc_restart _tls_repair_fp _tls_repair_wait _tls_repair_started _tls_repair_pair run_stratum_tls_repair rotate_onion_data_dir rotate_onion_key_fingerprint rotate_onion_client_key_fingerprint rotate_onion_env_fingerprint rotate_onion_mining_fingerprint wait_onion_retired rotate_onion_restore run_rotate_onion validate_backup_only_args safety_backup safety_secret_drift_categories safety_restore_exact safety_rollback_if_failed safety_abort_restore arm_safety_abort_restore reset_dashboard_remove_blocker reset_dashboard_cleanup safety_cleanup restore_baseline restore_run_baseline summary run_rigforge_integration assert_subnet_live run_subnet_scenario _worker_apply _max_temp_round_trip _restore_rig_control_baseline run_rigforge_control _pred_rig_present run_rigforge_reverse _rig_control_apply _rig_control_await _pred_feed_maxt _rig_direct_summary _reverse_feed_failure_detail run_rigforge_rollback it_alert_refused _alert_egress_overlay _alert_egress_verdict run_alert_egress_smoke _mm_rows _mm_cleanup run_mergemine_submit tari_ns_ipt tari_strand_count tari_strand_drops tari_strand_remove_all tari_hook_start tari_hook_stop tari_restore_config tari_strand_abort tari_health_field _pred_tari_level _pred_tari_at_least_amber _pred_tari_zero_peers _pred_tari_alerted _pred_tari_recovery_alerted tari_started_at tari_strand_state run_tari_stranded monero_ns_ipt monero_strand_count monero_strand_remove_all monero_hook_start monero_hook_stop monero_restore_config monero_strand_abort monero_health_field _pred_monero_level _pred_monero_red_peerless monero_peer_counts monero_out_peers monero_tor_recovery_out monero_observation _pred_monero_zero_out _pred_monero_has_peers _pred_monerod_docker_health _pred_monero_alerted _pred_monero_recovery_alerted monero_peer_sample _pred_monero_has_peers_sampled monero_peer_wait_diagnostics _monero_http_code assert_monero_p2p_advertisement assert_monero_rpc_boundary _pred_monerod_restarted_since _pred_tor_circuit_line_live _pred_dashboard_reads_tor_circuit monero_started_at monero_strand_state run_monero_stranded _mml_fact _mml_target_row _mml_inspect _mml_ip _mml_cleanup run_mergemine_localnet _failover_row_field _failover_snapshot _pred_failover_row_state _pred_failover_row_pool _failover_aggregates_json _pred_failover_aggregates_here _pred_failover_alive_below _failover_banner _failover_moved_suffix _failover_banner_matches _pred_failover_banner_names_rigs _pred_failover_banner_absent _failover_pool_start _pred_failover_pool_listening _failover_pool_logins _failover_pool_stop _failover_pin_rig _pred_failover_row_polled _failover_view_restore _failover_row_diagnostics _failover_view_transition _failover_view_legs _failover_view_abort _failover_trap_arm _failover_trap_disarm run_failover_view'
actual_functions="$(for module in "${modules[@]}"; do sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)() {.*/\1/p' "$ROOT/lib/$module"; done | tr '\n' ' ' | sed 's/ $//')"
[ "$actual_functions" = "$expected_functions" ] || {
    echo "integration function order or completeness mismatch" >&2
    exit 1
}

if bash -c 'source "$1"' _ "$ROOT/lib/run-cli.sh" >/dev/null 2>&1; then
    echo "integration module accepted a direct source without its runner guard" >&2
    exit 1
fi

INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-usage.sh
source "$ROOT/lib/run-usage.sh" || exit $?
# shellcheck source=tests/integration/lib/run-cli.sh
source "$ROOT/lib/run-cli.sh" || exit $?
# shellcheck source=tests/integration/lib/run-matrix.sh
source "$ROOT/lib/run-matrix.sh" || exit $?
# shellcheck source=tests/integration/lib/run-egress-claim.sh
source "$ROOT/lib/run-egress-claim.sh" || exit $?
source "$ROOT/lib/run-onion-targets.sh" || exit $?
# shellcheck source=tests/integration/lib/run-state.sh
source "$ROOT/lib/run-state.sh" || exit $?
# shellcheck source=tests/integration/lib/run-tari-wallet.sh
source "$ROOT/lib/run-tari-wallet.sh" || exit $?
# shellcheck source=tests/integration/lib/run-lan-guard.sh
source "$ROOT/lib/run-lan-guard.sh" || exit $?
# shellcheck source=tests/integration/lib/run-scenario.sh
source "$ROOT/lib/run-scenario.sh" || exit $?
# shellcheck source=tests/integration/lib/run-source-image.sh
source "$ROOT/lib/run-source-image.sh" || exit $?
# shellcheck source=tests/integration/lib/run-wizard-defaults.sh
source "$ROOT/lib/run-wizard-defaults.sh" || exit $?
# shellcheck source=tests/integration/lib/run-wizard-eof.sh
source "$ROOT/lib/run-wizard-eof.sh" || exit $?
# shellcheck source=tests/integration/lib/run-connection-announcements.sh
source "$ROOT/lib/run-connection-announcements.sh" || exit $?
# shellcheck source=tests/integration/lib/run-reset-restore.sh
source "$ROOT/lib/run-reset-restore.sh" || exit $?
# shellcheck source=tests/integration/lib/run-pool-preview.sh
source "$ROOT/lib/run-pool-preview.sh" || exit $?
# shellcheck source=tests/integration/lib/run-support-bundle.sh
source "$ROOT/lib/run-support-bundle.sh" || exit $?
# shellcheck source=tests/integration/lib/run-lifecycle.sh
source "$ROOT/lib/run-lifecycle.sh" || exit $?
# shellcheck source=tests/integration/lib/run-reset-dashboard.sh
source "$ROOT/lib/run-reset-dashboard.sh" || exit $?
declare -F arm_uninstall_systemd_state verify_uninstall_systemd_state >/dev/null || exit 1
# shellcheck source=tests/integration/lib/run-rotate-secrets.sh
source "$ROOT/lib/run-rotate-secrets.sh" || exit $?
# shellcheck source=tests/integration/lib/run-monero-backups.sh
source "$ROOT/lib/run-monero-backups.sh" || exit $?
# shellcheck source=tests/integration/lib/run-fault-helpers.sh
source "$ROOT/lib/run-fault-helpers.sh" || exit $?
# shellcheck source=tests/integration/lib/run-faults.sh
source "$ROOT/lib/run-faults.sh" || exit $?
# shellcheck source=tests/integration/lib/run-pool-sync-fault.sh
source "$ROOT/lib/run-pool-sync-fault.sh" || exit $?
# shellcheck source=tests/integration/lib/run-tor-probe-fault.sh
source "$ROOT/lib/run-tor-probe-fault.sh" || exit $?
# shellcheck source=tests/integration/lib/run-pool-peer-loss.sh
source "$ROOT/lib/run-pool-peer-loss.sh" || exit $?
# shellcheck source=tests/integration/lib/run-egress-status.sh
source "$ROOT/lib/run-egress-status.sh" || exit $?
# shellcheck source=tests/integration/lib/run-webhook-validation.sh
source "$ROOT/lib/run-webhook-validation.sh" || exit $?
# shellcheck source=tests/integration/lib/run-auth-probe.sh
source "$ROOT/lib/run-auth-probe.sh" || exit $?
source "$ROOT/lib/hardening-onion-state.sh" || exit $?
# shellcheck source=tests/integration/lib/run-hardening.sh
source "$ROOT/lib/run-hardening.sh" || exit $?
source "$ROOT/lib/run-tari-off-preview.sh" || exit $?
# shellcheck source=tests/integration/lib/run-stack-actions.sh
source "$ROOT/lib/run-stack-actions.sh" || exit $?
source "$ROOT/lib/run-svc-restart.sh" || exit $?
source "$ROOT/lib/run-stratum-tls-repair.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rotate-onion.sh
source "$ROOT/lib/run-rotate-onion.sh" || exit $?
# shellcheck source=tests/integration/lib/run-safety.sh
source "$ROOT/lib/run-safety.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rigforge.sh
source "$ROOT/lib/run-rigforge.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rig-control.sh
source "$ROOT/lib/run-rig-control.sh" || exit $?
# shellcheck source=tests/integration/lib/run-rig-reverse.sh
source "$ROOT/lib/run-rig-reverse.sh" || exit $?
# shellcheck source=tests/integration/lib/run-alert-egress.sh
source "$ROOT/lib/run-alert-egress.sh" || exit $?
# shellcheck source=tests/integration/lib/run-mergemine-submit.sh
source "$ROOT/lib/run-mergemine-submit.sh" || exit $?
# shellcheck source=tests/integration/lib/run-tari-stranded.sh
source "$ROOT/lib/run-tari-stranded.sh" || exit $?
# shellcheck source=tests/integration/lib/run-monero-stranded.sh
source "$ROOT/lib/run-monero-stranded.sh" || exit $?
# shellcheck source=tests/integration/lib/run-mergemine-localnet.sh
source "$ROOT/lib/run-mergemine-localnet.sh" || exit $?
source "$ROOT/lib/run-failover-view.sh" || exit $?
for fn in $expected_functions hardening_onion_snapshot hardening_onion_restore hardening_onion_settle hardening_onion_assert_running assert_xvb_off_no_dwell_churn tari_enable_snapshot run_tari_background_sync lifecycle_pool_start lifecycle_pool_apply lifecycle_pool_flags_match run_lifecycle lifecycle_proxy_started lifecycle_proxy_workers lifecycle_worker_set lifecycle_miners_returned lifecycle_mining_load lifecycle_mining_save lifecycle_mining_step lifecycle_raw_pithead; do type "$fn" >/dev/null 2>&1 || exit 1; done

(
    BASELINE_CONFIG='{"monero":{"wallet_address":"fixture"},"tari":{"wallet_address":"fixture"}}'
    IT_PITHEAD="$ROOT/../../pithead"
    run_cli_wizard_eof() { return 0; }
    quote_arg() { printf '%q' "$1"; }
    rx() {
        local initialization="${1%%wizard_tari_disk_default*}"
        bash -c "$initialization"'test "$CONFIG_FILE" = "$PWD/.itest-wizard-defaults.json"' || return 2
        return 1
    }
    assert_rc() { [ "$2" = 1 ] || exit 1; }
    if run_cli_wizard_defaults; then exit 1; fi
) || {
    echo "wizard defaults harness could not initialize the generated CLI config override" >&2
    exit 1
}

# The Tor fault must enter the dashboard namespace; host OUTPUT misses same-bridge traffic.
namespace_cmd="$(
    rx() { printf '%s' "$1"; }
    tor_probe_ns_ipt '-I OUTPUT -d 192.0.2.1 -p tcp --dport 9050 -j DROP'
)"
[[ "$namespace_cmd" == *'nsenter -t "$p" -n iptables -I OUTPUT '* ]] || {
    echo "Tor probe fault did not enter the dashboard network namespace" >&2
    exit 1
}

# P2Pool's session counter can be zero while the proxy still accepts real rig shares.
(
    api_state() { printf '%s\n' '{"stratum":{"total_hashes":0},"proxy_summary":{"accepted":"1,201"},"proxy_workers":1}'; }
    jq_get() { printf '%s' "$1" | jq -r "($2)? | values"; }
    EXPECTED_WORKERS=1
    [ "$(_tor_probe_mining_sample)" = 1201 ] || exit 1
    EXPECTED_WORKERS=2
    if _tor_probe_mining_sample >/dev/null; then exit 1; fi
) || {
    echo "Tor probe fault ignored proxy share progress or worker count" >&2
    exit 1
}
declare -f fault_tor_probe_egress | grep -Fq 'wait_for 180 10 "proxy workers online for Tor fault" _tor_probe_mining_sample' || {
    echo "Tor probe fault startup did not use the proxy mining witness" >&2
    exit 1
}
fault_body=$(declare -f fault_tor_probe_egress)
[[ "$fault_body" == *'i + 1 - last_progress'* ]] && [[ "$fault_body" != *'break'* ]] || {
    echo "Tor probe fault must tolerate short share gaps and complete the full fault window" >&2
    exit 1
}

# shellcheck source=tests/integration/lib.sh
source "$ROOT/lib.sh"
for fn in rr_setup_page_ready rr_web_ports_owned_by_dashboard status_ok_without_churn status_churn_reset; do type "$fn" >/dev/null 2>&1 || exit 1; done
OUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/doctor-modules.XXXXXX")"
trap 'rm -rf "$OUT_DIR"' EXIT

cleanup_command=""
rx() { cleanup_command="$1"; }
quote_arg() { printf "'%s'" "$1"; }
RESET_DASHBOARD_DECOY_DASHBOARD="/tmp/reset-dashboard-decoy-a"
RESET_DASHBOARD_DECOY_P2POOL="/tmp/reset-dashboard-decoy-b"
reset_dashboard_cleanup
[[ "$cleanup_command" == *"rm -rf -- '/tmp/reset-dashboard-decoy-a' '/tmp/reset-dashboard-decoy-b'"* ]] || exit 1
[ -z "$RESET_DASHBOARD_DECOY_DASHBOARD" ] && [ -z "$RESET_DASHBOARD_DECOY_P2POOL" ] || exit 1

for invalid_dir in $'/data\nx' $'/data\rx' $'/data\n'; do
    (
        env_on_box() { printf '%s' "$invalid_dir"; }
        rx() { : >"$OUT_DIR/invalid-path-mutated"; }
        invalid_path_failures=0
        it_fail() { invalid_path_failures=$((invalid_path_failures + 1)); }
        run_reset_dashboard >/dev/null
        [ "$invalid_path_failures" = 1 ] && [ ! -e "$OUT_DIR/invalid-path-mutated" ]
    ) || {
        echo "line-break data directory reached remote setup" >&2
        exit 1
    }
done

(
    fixture_decoy="$OUT_DIR/partial-decoy"
    env_on_box() { printf '%s/live-%s' "$OUT_DIR" "$1"; }
    rx() {
        if [[ "$1" == *'mktemp -d'* ]]; then
            (
                mktemp() {
                    [ ! -d "$fixture_decoy" ] || return 1
                    mkdir "$fixture_decoy" && printf '%s' "$fixture_decoy"
                }
                eval "$1"
            )
        else
            printf image
        fi
    }
    it_fail() { :; }
    run_reset_dashboard >/dev/null
    [ ! -d "$fixture_decoy" ]
) || {
    echo "partial decoy creation left its first directory behind" >&2
    exit 1
}

(
    RESET_DASHBOARD_DECOY_DASHBOARD=/tmp/reset-dashboard-decoy-a
    RESET_DASHBOARD_DECOY_P2POOL=/tmp/reset-dashboard-decoy-b
    SAFETY_RESTORE_FAILED=0
    rx() { return 1; }
    push_config() { :; }
    it_fail() { :; }
    if reset_dashboard_cleanup; then exit 1; fi
    [ "$SAFETY_RESTORE_FAILED" = 0 ] &&
        [ -n "$RESET_DASHBOARD_DECOY_DASHBOARD" ] && [ -n "$RESET_DASHBOARD_DECOY_P2POOL" ]
) || {
    echo "failed decoy cleanup did not retain its recovery state" >&2
    exit 1
}

(
    RESET_DASHBOARD_DECOY_DASHBOARD=/tmp/reset-dashboard-decoy-a
    RESET_DASHBOARD_DECOY_P2POOL=/tmp/reset-dashboard-decoy-b
    BASELINE_CONFIG='{"baseline":true}'
    push_config() { printf 'push %s\n' "$1" >>"$OUT_DIR/reset-cleanup-order"; }
    rx() { printf 'rx\n' >>"$OUT_DIR/reset-cleanup-order"; }
    it_fail() { :; }
    reset_dashboard_cleanup
) >/dev/null 2>&1
[ "$(cat "$OUT_DIR/reset-cleanup-order" 2>/dev/null)" = "$(printf 'push {"baseline":true}\nrx')" ] || {
    echo "reset-dashboard cleanup did not restore the baseline config before removing its decoys" >&2
    exit 1
}

(
    RESET_DASHBOARD_DECOY_DASHBOARD=/tmp/reset-dashboard-decoy-a
    RESET_DASHBOARD_DECOY_P2POOL=/tmp/reset-dashboard-decoy-b
    SAFETY_RESTORE_FAILED=0 SAFETY_ARCHIVE=fixture
    _SAFETY_RESTORE_ARMED=1 _SAFETY_FOREIGN_TRAP=''
    rx() { return 1; }
    push_config() { :; }
    it_fail() { :; }
    safety_restore_exact() { : >"$OUT_DIR/reset-restore-attempted"; }
    reset_dashboard_cleanup || true
    safety_abort_restore
) >/dev/null 2>&1
[ -e "$OUT_DIR/reset-restore-attempted" ] || {
    echo "failed decoy cleanup suppressed the safety restore" >&2
    exit 1
}

(
    RESET_DASHBOARD_DECOY_DASHBOARD=/tmp/reset-dashboard-decoy-a
    RESET_DASHBOARD_DECOY_P2POOL=/tmp/reset-dashboard-decoy-b
    SAFETY_RESTORE_FAILED=0 SAFETY_ARCHIVE=fixture
    _SAFETY_RESTORE_ARMED=1 _SAFETY_FOREIGN_TRAP=''
    rx() { printf '%s\n' "$1" >>"$OUT_DIR/reset-abort-order"; }
    it_fail() { :; }
    safety_restore_exact() { printf 'restore\n' >>"$OUT_DIR/reset-abort-order"; }
    safety_abort_restore
) >/dev/null 2>&1
[ "$(sed -n '1p' "$OUT_DIR/reset-abort-order")" = 'ids=$(docker ps -aq --filter label=pithead.itest=reset-dashboard-blocker) && { [ -z "$ids" ] || docker rm -f $ids; }' ] &&
    [ "$(sed -n '2p' "$OUT_DIR/reset-abort-order")" = restore ] || {
    echo "interrupted reset did not remove its name blocker before the safety restore" >&2
    exit 1
}

reset_service_dashboard="running healthy"
reset_service_p2pool="running healthy"
service_state() {
    case "$1" in
    dashboard) printf '%s' "$reset_service_dashboard" ;;
    p2pool) printf '%s' "$reset_service_p2pool" ;;
    esac
}
_reset_dashboard_services_healthy || exit 1
reset_service_p2pool="running starting"
! _reset_dashboard_services_healthy || exit 1
reset_service_p2pool="running unhealthy"
! _reset_dashboard_services_healthy || exit 1

if (
    IT_MODE=local IT_SSH_DEST='' RIG_NAME='' RIGFORGE_BOOTSTRAP_VERSION=''
    FAULT_SSH=0 FAULT_SSH_DEST='' RUN_IMAGE_UPGRADE=0 RUN_RESET_DASHBOARD=0 RUN_ROTATE_SECRETS=0 RUN_XVB_ROUTING=0 SAFETY_BACKUP=0 BACKUP_ONLY=0 SKIP_MINING_ASSERTS=0
    validate_live_gate_args() { :; }
    it_err() { :; }
    parse_args --local --reset-dashboard
); then
    echo "reset-dashboard accepted without its abort rollback" >&2
    exit 1
elif [ "$?" -ne 2 ]; then
    echo "reset-dashboard missing-backup refusal returned the wrong status" >&2
    exit 1
fi
(
    IT_MODE=local IT_SSH_DEST='' RIG_NAME='' RIGFORGE_BOOTSTRAP_VERSION=''
    FAULT_SSH=0 FAULT_SSH_DEST='' RUN_IMAGE_UPGRADE=0 RUN_RESET_DASHBOARD=0 RUN_ROTATE_SECRETS=0 RUN_XVB_ROUTING=0 SAFETY_BACKUP=0 BACKUP_ONLY=0 SKIP_MINING_ASSERTS=0
    validate_live_gate_args() { :; }
    it_err() { :; }
    parse_args --local --reset-dashboard --safety-backup
    [ "$RUN_RESET_DASHBOARD" = 1 ] && [ "$SAFETY_BACKUP" = 1 ]
) || {
    echo "reset-dashboard with its abort rollback was rejected" >&2
    exit 1
}

pithead() {
    printf '%s\n' \
        'OK   Tor-only egress firewall is installed — clearnet dials are fail-closed' \
        'OK   workers can connect' \
        'OK   dashboard answers on 127.0.0.1:8000'
}
env_on_box() { [ "$1" = TOR_EGRESS_FIREWALL ] && echo true; }
HERE=$ROOT
IT_PITHEAD=./pithead
rx() {
    if [ "$1" = 'cat config.json' ]; then
        printf '%s\n' '{"monero":{"mode":"local"}}'
    else
        cat >/dev/null
        return "${TIP_PROBE_RC:-0}"
    fi
}
doctor_checks_failed=0
assert_rc() { [ "$2" = "$3" ] || doctor_checks_failed=$((doctor_checks_failed + 1)); }
assert_contains() { [[ "$2" == *"$3"* ]] || doctor_checks_failed=$((doctor_checks_failed + 1)); }
assert_doctor_ok
[ "$doctor_checks_failed" -eq 0 ] || exit 1
TIP_PROBE_RC=1
assert_doctor_ok >/dev/null
[ "$doctor_checks_failed" -eq 1 ] || exit 1
unset TIP_PROBE_RC

detail="$({
    source "$ROOT/lib.sh"
    env_on_box() { case "$1" in MONERO_CLEARNET_SYNC | TARI_CLEARNET_SYNC) echo false ;; NETWORK_PREFIX) echo 172.28.0 ;; esac }
    rx() { printf '%s\n' '  ✗ tari: 1 PERSISTENT PUBLIC connection(s) — CLEARNET LEAK:' '        198.51.100.42 (3/3 polls)' '[verify-egress] FAIL'; }
    it_fail() { printf '%s' "$2"; }
    it_pass() { :; }
    IT_MODE=local IT_REMOTE_DIR=. assert_egress_posture
})"
[[ "$detail" == *'198.51.100.42 (3/3 polls)'* ]] || {
    echo "leak detail discarded its address and poll count" >&2
    exit 1
}
env_box="$OUT_DIR/env-on-box"
mkdir -p "$env_box" && cp "$ROOT/../../pithead" "$env_box/pithead" || {
    echo "env_on_box fixture needs the generated pithead CLI (make pithead)" >&2
    exit 1
}
printf '%s\n' 'DASHBOARD_DATA_DIR="/srv/pithead data/dashboard"' >"$env_box/.env"
decoded="$(
    source "$ROOT/lib.sh"
    source "$ROOT/lib/run-matrix.sh"
    IT_MODE=local IT_REMOTE_DIR="$env_box" env_on_box DASHBOARD_DATA_DIR
)"
[ "$decoded" = "/srv/pithead data/dashboard" ] || {
    echo "env_on_box did not decode a quoted .env value the way the CLI does: [$decoded]" >&2
    exit 1
}
(
    fixture=$(mktemp -d)
    trap 'rm -rf "$fixture"' EXIT
    mkdir "$fixture/bin" "$fixture/candidates"
    printf '%s\n' '{"p2pool":{"clearnet":false}}' >"$fixture/config.json"
    cat >"$fixture/bin/sudo" <<'SH'
#!/usr/bin/env bash
if [ "$1" = --preserve-env=PITHEAD_CONFIG_FILE ]; then shift; else unset PITHEAD_CONFIG_FILE; fi
exec "$@"
SH
    cat >"$fixture/pithead" <<'SH'
#!/usr/bin/env bash
set -eu
[ "$*" = 'apply --dry-run --porcelain' ]
[ -n "$(find "$PITHEAD_CONFIG_FILE" -perm 600)" ]
jq -e '.p2pool.clearnet == true' "$PITHEAD_CONFIG_FILE" >/dev/null
printf '%s\n' 'P2Pool sidechain peers over CLEARNET' 'P2Pool peer routing changed'
SH
    chmod +x "$fixture/bin/sudo" "$fixture/pithead"
    rx() { (cd "$fixture" && PATH="$fixture/bin:$PATH" TMPDIR="$fixture/candidates" bash -c "$1"); }
    IT_FAIL=0
    it_pass() { :; }
    it_fail() { IT_FAIL=$((IT_FAIL + 1)); }
    assert_rc() { [ "$2" = "$3" ] || it_fail; }
    assert_contains() { [[ "$2" == *"$3"* ]] || it_fail; }
    for IT_PITHEAD in './pithead' 'sudo ./pithead'; do
        run_p2pool_preview || exit 1
        jq -e '.p2pool.clearnet == false' "$fixture/config.json" >/dev/null || exit 1
        [ -z "$(ls -A "$fixture/candidates")" ] || exit 1
    done
) || {
    echo "P2Pool preview did not isolate and clean its candidate for direct and sudo invocations" >&2
    exit 1
}
echo "selftest-run-modules: PASS"
