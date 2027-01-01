#!/usr/bin/env bash
# A failed backup restore must stop later faults before they touch an unhealthy stack (#2501).
set -uo pipefail
lifecycle_mining_step() {
    shift
    "$@"
}

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"

echo "== lifecycle restore health gates fault injection (#2501) =="

LIFECYCLE_SRC="$(sed -n '/^_run_lifecycle() {$/,/^}$/p' "$HERE/../lib/run-lifecycle.sh" | sed '1s/^_run_lifecycle/run_lifecycle/')"
assert_eq "the extraction is the whole lifecycle function" \
    "$(printf '%s\n' "$LIFECYCLE_SRC" | sed -n '1p;$p' | tr '\n' ' ')" "run_lifecycle() { } "

drive_restore() { # <healthy: yes|no> [*-fails|archive-missing|verify-fails] -> function-rc|failure-count
    (
        # shellcheck disable=SC2034 # read by the extracted lifecycle function via eval
        IT_FAIL=0 BASELINE_CONFIG='{}' RESTORE_HEALTHY="$1" RESTORE_CASE="${2:-}" PUSH_COUNT=0 RESTORED=no
        OUT_DIR="$(mktemp -d)"
        trap 'rm -rf "$OUT_DIR"' EXIT
        mkdir -p "$OUT_DIR/backups/.pithead-e2e-safety"
        touch "$OUT_DIR/backups/pithead-backup-test.tar.gz" "$OUT_DIR/backups/.pithead-e2e-safety/pithead-backup-test.tar.gz"
        # A file carries failures out of command substitutions and redirected/conditional calls.
        command_not_found_handle() {
            printf 'restore fixture: command not found: %s\n' "$1" >>"$OUT_DIR/missing-command"
            printf 'restore fixture: command not found: %s\n' "$1" >&2
            return 127
        }
        it_log() { :; }
        it_step() { :; }
        backup_prune() { :; }
        it_pass() {
            case "${1:-}" in
            "injected step failure retained its step, rc and sanitized output (#3641)") touch "$OUT_DIR/injected-diag-pass" ;;
            esac
        }
        it_skip_leg() { :; }
        it_fail() {
            IT_FAIL=$((IT_FAIL + 1))
            printf '%s\n' "${2:-}" >>"$OUT_DIR/failure-reasons"
        }
        trace_lifecycle() { [ -z "${LIFECYCLE_TRACE_OUT:-}" ] || printf '%s\n' "$1" >>"$LIFECYCLE_TRACE_OUT"; }
        trace_restore_order() { [ -z "${RESTORE_ORDER_TRACE_OUT:-}" ] || printf '%s\n' "$1" >>"$RESTORE_ORDER_TRACE_OUT"; }
        capture_artifacts() {
            printf 'CAPTURE:%s\n' "$1"
            trace_lifecycle "capture:$1"
        }
        pithead() {
            [ "$RESTORE_CASE:$1:$PUSH_COUNT" != carry-apply-fails:down:3 ] || trace_lifecycle carry-cleanup-down
            [ "$RESTORE_CASE:$1" = archive-missing:backup ] || [ "$1" != backup ] || printf '[pithead] Backup written to: backups/pithead-backup-test.tar.gz\n'
            case "$RESTORE_CASE:$1" in
            carry-apply-fails:apply) [ "$PUSH_COUNT" -ne 3 ] || {
                echo 'carry apply failed before health wait'
                return 1
            } ;;
            backup-fails:backup | down-fails:down | restore-fails:restore) return 1 ;;
            apply-fails:apply)
                if [ "${RAWCHECK:-no}" = yes ]; then
                    find "$OUT_DIR" -name '*.raw' 2>/dev/null | wc -l | tr -d ' ' >"$OUT_DIR/raw-at-apply"
                fi
                printf 'apply-boom PASSWORD=fixture-secret\n'
                return 1
                ;;
            up-fails:up) echo "Error response from daemon: pull access denied" && return 1 ;;
            up-long-fails:up)
                echo 'Stratum password: fixture-secret'
                echo 'Stratum authentication is ON: every rig must connect with pass "fixture-secret" (set it as the xmrig/RigForge stratum password).'
                echo 'No such image: tecnativa/docker-socket-proxy:v0.5.0@sha256:x' >&2
                printf 'compose output %s\n' {1..30}
                echo 'PROXY_AUTH_TOKEN=fixture-secret' >&2
                echo 'final up diagnostic'
                return 1
                ;;
            esac
            [ "$1" != restore ] || RESTORED=yes
        }
        wait_status_ok() { [ "$RESTORE_HEALTHY" = yes ] && [ "$RESTORE_CASE:$PUSH_COUNT" != carry-health-fails:3 ]; }
        # carry-* cases also run the local-node legs, including the #2360 dashboard carry.
        env_on_box() { case "$RESTORE_CASE" in carry-*) printf /data/dashboard ;; esac }
        has_compose_profile() { case "$RESTORE_CASE" in carry-*) return 0 ;; *) return 1 ;; esac }
        wait_for() { :; }
        assert_rc() { :; }
        dashboard_durable_rows() { [ "$RESTORE_CASE" = carry-rows-unreadable ] || printf 'blocks -'; }
        telemetry_rows_continue() { [ "$RESTORE_CASE" != carry-rows-diverge ]; }
        telemetry_rows_diff() { :; }
        run_cli_wizard_defaults() { [ "$RESTORE_CASE" != wizard-defaults-fails ] || {
            it_fail
            return 1
        }; }
        post_op_begin() { [ -z "${POST_OP_TRACE_OUT:-}" ] || echo post-op-begin >>"$POST_OP_TRACE_OUT"; }
        post_op_invariants() { [ -z "${POST_OP_TRACE_OUT:-}" ] || echo "post-op:$1" >>"$POST_OP_TRACE_OUT"; }
        lifecycle_gate_sample() { :; }
        run_support_bundle() { :; }
        run_source_image_reconcile() { :; }
        lifecycle_pool_start() { printf main; }
        lifecycle_pool_config() { [ "$RESTORE_CASE" != pool-state-fails ] && printf mini; }
        lifecycle_pool_apply() {
            push_config "$(render_scenario_config "$BASELINE_CONFIG" "p2pool.pool=$1")"
            pithead apply -y >/dev/null 2>&1
            wait_status_ok 180 || true
        }
        run_image_permissions() { :; }
        run_restore_dashboard_probe() {
            trace_restore_order dashboard-probe
            [ "$RESTORE_CASE" != dashboard-probe-fails ] || {
                it_fail
                return 1
            }
        }
        run_tari_background_sync() {
            trace_restore_order tari
            [ "$RESTORE_CASE" != tari-fails ] || {
                it_fail
                return 1
            }
        }
        dashboard_tls_identity() { printf identity; }
        assert_dashboard_tls_continuity() { [ "$RESTORE_CASE" != tls-changed ] || {
            it_fail
            return 1
        }; }
        run_password_tls_continuity() { :; }
        prove_readmit_after_recreate() { :; }
        sync_gate_marker_state() {
            case "$RESTORE_CASE:$RESTORED" in
            marker-before-fails:* | marker-after-fails:yes) return 1 ;;
            marker-preserved:* | marker-changed:no | marker-introduced:yes) printf tari-only ;;
            *) printf absent ;;
            esac
        }
        prove_wallet_supersession() { :; }
        prove_wallet_recovery() { :; }
        tor_recovery_healthy_probe() { :; }
        tor_diagnostics_live_probe() { :; }
        run_connection_announcements() { :; }
        # shellcheck disable=SC2034 # RESET_RESTORE_STACK_INTACT is read by the extracted lifecycle function
        run_reset_restore() {
            trace_restore_order reset-restore
            case "$RESTORE_CASE" in
            reset-refused-intact)
                RESET_RESTORE_STACK_INTACT=1
                return 1
                ;;
            reset-failed-late) return 1 ;;
            esac
        }
        run_uninstall_round_trip() { touch "$OUT_DIR/uninstall"; } # own selftest: selftest-uninstall-round-trip.sh
        jq_get() { [ -n "$1" ] && printf main; }
        api_state() { [ "$RESTORE_CASE" != pool-state-fails ] && printf '{}'; }
        secret_fingerprint() { printf fingerprint; }
        # The round-trip compares every secret category (#2579), not the coarse fingerprint.
        upgrade_secret_fingerprints() {
            case "$RESTORE_CASE:$RESTORED" in
            secret-before-fails:* | secret-after-fails:yes) return 1 ;;
            esac
            printf 'dashboard=fingerprint'
        }
        render_scenario_config() { printf '{}'; }
        push_config() {
            PUSH_COUNT=$((PUSH_COUNT + 1))
            [ "$RESTORE_CASE" != push-config-fails ] || [ "$PUSH_COUNT" -ne 2 ]
        }
        assert_pool_switched() {
            [ "$RESTORE_CASE:$1" != "verify-fails:restore reverts the pool to the backed-up value" ] || it_fail
        }
        assert_eq() {
            [ "$RESTORE_CASE:$1" != "secret-fails:restore preserves secrets" ] || it_fail
        }
        quote_arg() { printf '%s' "$1"; }
        service_state() { printf 'running healthy'; }
        rx() {
            case "$1" in
            "test -f dashboard/Dockerfile") [ "${SRC_CHECKOUT:-no}" = yes ] ;;
            *"config --images") [ "$RESTORE_CASE" != no-proxy-image ] && printf 'tecnativa/docker-socket-proxy@sha256:x\n' ;;
            *"image inspect --format"*) printf 'sha256:id' ;;
            "docker image inspect "*) [ "$RESTORE_CASE" != up-fails ] || trace_lifecycle post-up-image-inspect ;;
            ls*) [ "$RESTORE_CASE" != archive-missing ] && printf 'backups/pithead-backup-test.tar.gz' ;;
            "rm -f backups/pithead-backup-test.tar.gz"*) (cd "$OUT_DIR" && bash -c "$1") ;;
            "rm -rf -- "*) [ "$RESTORE_CASE" != carry-cleanup-fails ] ;;
            esac
        }
        eval "$LIFECYCLE_SRC"
        run_lifecycle >"${LIFECYCLE_OUT:-/dev/null}"
        local lifecycle_rc=$?
        [ -z "${LIFECYCLE_ARTIFACT_OUT:-}" ] || cp "$OUT_DIR/lifecycle-up/up.log" "$LIFECYCLE_ARTIFACT_OUT"
        if [ -s "$OUT_DIR/missing-command" ]; then
            printf '127|%s' "$((IT_FAIL + 1))"
            exit 127
        fi
        printf '%s|%s' "$lifecycle_rc" "$IT_FAIL"
        if [ "${STEP_REASONS:-no}" = yes ]; then
            printf '|%s' "$(sed "s|$OUT_DIR/||g" "$OUT_DIR/failure-reasons" 2>/dev/null | tr '\n' '~')"
            [ -e "$OUT_DIR/injected-diag-pass" ] && printf '|injected-diag-pass'
        fi
        if [ "${STEP_LOGS:-no}" = yes ] && [ -s "$OUT_DIR/lifecycle-restore/apply.log" ]; then
            printf '|log=%s' "$(tr '\n' '~' <"$OUT_DIR/lifecycle-restore/apply.log")"
        fi
        if [ "${RAWCHECK:-no}" = yes ]; then
            printf '|raw=%s' "$(cat "$OUT_DIR/raw-at-apply" 2>/dev/null)"
        fi
        [ "$RESTORE_CASE" != carry-apply-fails ] || printf '|%s' "$(cat "$OUT_DIR/dashboard-carry.apply.log")"
        if [ "$RESTORE_CASE" = cleanup-record ]; then
            printf '|archive=%s|marker=%s' "$([ -e "$OUT_DIR/backups/pithead-backup-test.tar.gz" ] && echo yes || echo no)" "$([ -e "$OUT_DIR/backups/.pithead-e2e-safety/pithead-backup-test.tar.gz" ] && echo yes || echo no)"
        fi
        [ "$RESTORE_CASE" != carry-rows-unreadable ] || printf '|applied=%s' "$([ -e "$OUT_DIR/dashboard-carry.apply.log" ] && echo yes || echo no)"
        case "$RESTORE_CASE" in reset-*) printf '|intact=%s|uninstall=%s' "${LIFECYCLE_STACK_INTACT:-0}" "$([ -e "$OUT_DIR/uninstall" ] && echo yes || echo no)" ;; esac
    )
}

ORDER_TRACE=$(mktemp) || exit 1
assert_eq "the dashboard probe runs before a failing Tari trial" \
    "$(RESTORE_ORDER_TRACE_OUT="$ORDER_TRACE" drive_restore yes tari-fails)" "1|1"
assert_eq "Tari failure stops the later reset recovery" "$(cat "$ORDER_TRACE")" $'dashboard-probe\ntari'
: >"$ORDER_TRACE"
assert_eq "a dashboard probe failure prevents the Tari trial" \
    "$(RESTORE_ORDER_TRACE_OUT="$ORDER_TRACE" drive_restore yes dashboard-probe-fails)" "1|1"
assert_eq "a failed dashboard probe stops before Tari and reset" "$(cat "$ORDER_TRACE")" dashboard-probe
: >"$ORDER_TRACE"
assert_eq "healthy dashboard and Tari probes still reach reset recovery" \
    "$(RESTORE_ORDER_TRACE_OUT="$ORDER_TRACE" drive_restore yes)" "0|0"
assert_eq "healthy probes keep the full recovery order" "$(cat "$ORDER_TRACE")" $'dashboard-probe\ntari\nreset-restore'
rm -f "$ORDER_TRACE"

assert_eq "lifecycle removes the archive and its provenance record" "$(drive_restore yes cleanup-record)" "0|0|archive=no|marker=no"
assert_eq "restore TLS divergence fails lifecycle" "$(drive_restore yes tls-changed)" "1|1"
assert_eq "restore preserves an existing Tari background policy" "$(drive_restore yes marker-preserved)" "0|0"
assert_eq "restore rejects a newly introduced marker" "$(drive_restore yes marker-introduced)" "1|1"
assert_eq "restore rejects a changed marker" "$(drive_restore yes marker-changed)" "1|1"
assert_eq "an unreadable pre-restore marker fails closed" "$(drive_restore yes marker-before-fails)" "1|1"
assert_eq "an unreadable restored marker fails closed" "$(drive_restore yes marker-after-fails)" "1|1"
# A refusal row that fails before anything destructive keeps the phases after lifecycle runnable (#3342).
assert_eq "a reset-restore refusal that left the stack intact fails lifecycle but flags the stack healthy" \
    "$(drive_restore yes reset-refused-intact)" "1|0|intact=1|uninstall=yes"
assert_eq "a reset-restore failure after a destructive step stops lifecycle and does not flag the stack" \
    "$(drive_restore yes reset-failed-late)" "1|0|intact=0|uninstall=no"
# A missing helper must survive shell contexts that can mask its status or stderr.
for missing_call in \
    'pithead_restore_fixture_missing' \
    'local result="$(pithead_restore_fixture_missing 2>/dev/null)"' \
    'if pithead_restore_fixture_missing >/dev/null 2>&1; then :; fi'; do
    missing_result="$(LIFECYCLE_SRC="run_lifecycle() { $missing_call; :; }" drive_restore yes 2>/dev/null)"
    missing_rc=$?
    assert_eq "the restore fixture rejects a missing command: $missing_call" \
        "$missing_rc|$missing_result" "127|127|1"
done

assert_eq "a failed wizard defaults proof stops lifecycle" "$(drive_restore yes wizard-defaults-fails)" "1|1"
assert_eq "a healthy restore succeeds" "$(drive_restore yes)" "0|0"
assert_eq "an unhealthy restore fails lifecycle" "$(drive_restore no)" "1|1"
assert_eq "a failed backup fails lifecycle" "$(drive_restore yes backup-fails)" "1|1"
assert_eq "a missing backup archive fails lifecycle" "$(drive_restore yes archive-missing)" "1|1"
assert_eq "a failed config push fails lifecycle" "$(drive_restore yes push-config-fails)" "1|1"
assert_eq "a failed apply fails lifecycle" "$(drive_restore yes apply-fails)" "1|1"
assert_eq "a failed down fails lifecycle" "$(drive_restore yes down-fails)" "1|1"
assert_eq "a failed restore fails lifecycle" "$(drive_restore yes restore-fails)" "1|1"
assert_eq "a failed up fails lifecycle" "$(drive_restore yes up-fails)" "1|1"
assert_eq "a failed restore verification fails lifecycle" "$(drive_restore yes verify-fails)" "1|1"
assert_eq "a failed restored-secret assertion fails lifecycle" "$(drive_restore yes secret-fails)" "1|1"
assert_eq "an unreadable backup secret fingerprint fails lifecycle" "$(drive_restore yes secret-before-fails)" "1|1"
assert_eq "an unreadable restored secret fingerprint fails lifecycle" "$(drive_restore yes secret-after-fails)" "1|1"
assert_eq "an unreadable backed-up pool state fails lifecycle" "$(drive_restore yes pool-state-fails)" "1|1"
assert_eq "a healthy dashboard carry keeps lifecycle passing (#2360)" "$(drive_restore yes carry-ok)" "0|0"
assert_eq "a failed dashboard carry apply fails lifecycle and retains its diagnostic (#2785)" "$(drive_restore yes carry-apply-fails)" "1|1|carry apply failed before health wait"
assert_eq "a healthy apply whose carry never becomes healthy fails lifecycle (#2785)" "$(drive_restore yes carry-health-fails)" "1|1"
assert_eq "lost durable rows across the carry fail lifecycle (#2360)" "$(drive_restore yes carry-rows-diverge)" "1|1"
assert_eq "an unreadable pre-move dashboard probe fails lifecycle and skips the carry apply (#3664)" "$(drive_restore yes carry-rows-unreadable)" "1|1|applied=no"
assert_eq "a failed dashboard carry cleanup fails lifecycle (#2360)" "$(drive_restore yes carry-cleanup-fails)" "1|1"
assert_eq "a source checkout's missing-image leg keeps lifecycle passing (#2654)" "$(SRC_CHECKOUT=yes drive_restore yes)" "0|0"
assert_eq "an unarmed missing-image fixture fails lifecycle (#2654)" "$(SRC_CHECKOUT=yes drive_restore yes no-proxy-image)" "1|1"
assert_eq "an unhealthy stack after the missing-image up fails lifecycle (#2654)" "$(SRC_CHECKOUT=yes drive_restore no)" "1|2"
LIFECYCLE_OUT="$(mktemp)"
LIFECYCLE_TRACE_OUT="$(mktemp)"
LIFECYCLE_UP_LOG="$(mktemp)"
POST_OP_TRACE_OUT="$(mktemp)"
POST_OP_TRACE_OUT="$POST_OP_TRACE_OUT" drive_restore yes >/dev/null
assert_eq "lifecycle baselines before each step and checks user-visible health after it (#3402)" "$(cat "$POST_OP_TRACE_OUT")" $'post-op-begin\npost-op:after restart\npost-op-begin\npost-op:after restore'
rm -f "$POST_OP_TRACE_OUT"
unset POST_OP_TRACE_OUT
SRC_CHECKOUT=yes LIFECYCLE_OUT="$LIFECYCLE_OUT" drive_restore yes up-fails >/dev/null || it_fail "missing-image diagnostic fixture executes"
assert_contains "a failed missing-image up prints why (#2755)" "$(cat "$LIFECYCLE_OUT")" "pull access denied"
assert_contains "a failed missing-image up captures Tor's first unhealthy state (#2785)" "$(cat "$LIFECYCLE_OUT")" "CAPTURE:lifecycle-up"
assert_eq "missing-image up captures Tor before the next image operation (#2785)" "$(cat "$LIFECYCLE_TRACE_OUT")" $'capture:lifecycle-up\npost-up-image-inspect'
assert_eq "a long failed missing-image up fails lifecycle (#3345)" "$(SRC_CHECKOUT=yes LIFECYCLE_OUT="$LIFECYCLE_OUT" LIFECYCLE_ARTIFACT_OUT="$LIFECYCLE_UP_LOG" drive_restore yes up-long-fails)" "1|1"
assert_contains "a long failed missing-image up keeps its early cause (#3345)" "$(cat "$LIFECYCLE_OUT")" "No such image"
assert_contains "a long failed missing-image up keeps its final line (#3345)" "$(cat "$LIFECYCLE_OUT")" "final up diagnostic"
assert_contains "a long failed missing-image up redacts credentials (#3345)" "$(cat "$LIFECYCLE_OUT")" "PROXY_AUTH_TOKEN=<redacted>"
assert_contains "a long failed missing-image up redacts the password announcement (#3345)" "$(cat "$LIFECYCLE_OUT")" "Stratum password: <redacted>"
assert_contains "a long failed missing-image up redacts the rig instructions (#3345)" "$(cat "$LIFECYCLE_OUT")" "connect with pass <redacted>"
assert_eq "a long failed missing-image up never prints credentials (#3345)" "$(grep -c fixture-secret "$LIFECYCLE_OUT" || true)" "0"
for expected in "No such image" "final up diagnostic" "PROXY_AUTH_TOKEN=<redacted>" "Stratum password: <redacted>" "connect with pass <redacted>"; do
    assert_contains "missing-image artifact retains $expected (#3345)" "$(cat "$LIFECYCLE_UP_LOG")" "$expected"
done
assert_eq "missing-image artifact never saves credentials (#3345)" "$(grep -c fixture-secret "$LIFECYCLE_UP_LOG" || true)" "0"
: >"$LIFECYCLE_TRACE_OUT"
LIFECYCLE_OUT="$LIFECYCLE_OUT" drive_restore yes carry-apply-fails >/dev/null || it_fail "carry apply diagnostic fixture executes"
assert_contains "a failed carry captures Tor before cleanup (#2785)" "$(cat "$LIFECYCLE_OUT")" "CAPTURE:lifecycle-carry"
assert_eq "carry captures Tor before cleanup stops it (#2785)" "$(cat "$LIFECYCLE_TRACE_OUT")" $'capture:lifecycle-carry\ncarry-cleanup-down'
: >"$LIFECYCLE_TRACE_OUT"
LIFECYCLE_OUT="$LIFECYCLE_OUT" drive_restore yes carry-health-fails >/dev/null || it_fail "carry health diagnostic fixture executes"
assert_contains "a carry health timeout captures Tor (#2785)" "$(cat "$LIFECYCLE_OUT")" "CAPTURE:lifecycle-carry"
SRC_CHECKOUT=yes LIFECYCLE_OUT="$LIFECYCLE_OUT" drive_restore no >/dev/null || it_fail "missing-image health diagnostic fixture executes"
assert_contains "a later missing-image health failure captures Tor (#2785)" "$(cat "$LIFECYCLE_OUT")" "CAPTURE:lifecycle-up"
rm -f "$LIFECYCLE_OUT" "$LIFECYCLE_TRACE_OUT" "$LIFECYCLE_UP_LOG"

eval "$(grep '^carried_rows()' "$HERE/../lib/live-state-support.sh")"
eval "$(sed -n '/^telemetry_rows_diff() {/,/^}$/p' "$HERE/../lib/run-lifecycle.sh")"
assert_eq "telemetry diff names the tables that lost rows" "$(telemetry_rows_diff $'blocks -\nblocks aaa\nkv_store-stable ccc\nkv_store-stable ddd' $'blocks -\nblocks aaa')" "before=4 after=2 missing: kv_store-stable x2"
assert_eq "telemetry diff reports an empty probe" "$(telemetry_rows_diff "" "")" "before=0 after=0 missing: none"
assert_eq "telemetry diff never blames a volatile kv_store shape the recreated dashboard rewrote (#2421)" \
    "$(telemetry_rows_diff $'blocks -\nkv_store-volatile-shape:xvb_day aaa' $'blocks -\nkv_store-volatile-shape:xvb_day bbb')" "before=2 after=2 missing: none"

# The real fingerprint must fail closed: an unreadable or secret-less .env is not a fingerprint.
FP_SRC="$(sed -n '/^secret_fingerprint() {$/,/^}$/p' "$HERE/../lib/run-matrix.sh")"
assert_contains "the extraction is the real secret_fingerprint" "$FP_SRC" "sha256sum"
drive_fingerprint() { # <.env contents|-> -> zero|nonzero|output ("-" = no .env)
    (
        cd "$(mktemp -d)" || exit 1
        [ "$1" = - ] || printf '%s\n' "$1" >.env
        rx() { bash -c "$1"; }
        eval "$FP_SRC"
        rc=zero
        out="$(secret_fingerprint)" || rc=nonzero
        printf '%s|%s' "$rc" "$out"
    )
}
assert_eq "a missing .env gives no fingerprint" "$(drive_fingerprint -)" "nonzero|"
assert_eq "an .env without secrets gives no fingerprint" "$(drive_fingerprint 'P2POOL_FLAGS=--mini')" "nonzero|"
FP_OK="$(drive_fingerprint "$(printf 'PROXY_AUTH_TOKEN=t\nTOR_ONION_ADDRESS=x.onion')")"
if [[ "$FP_OK" =~ ^zero\|[0-9a-f]{64}$ ]]; then
    it_pass "an .env with secrets gives a 64-hex fingerprint"
else
    it_fail "an .env with secrets gives a 64-hex fingerprint" "got '$FP_OK'"
fi

MAIN_SRC="$(sed -n '/^    local lifecycle_ok=1 _gated$/,/^    fi # fault-injection gate$/p' "$HERE/../run.sh")"
assert_contains "the extracted gate includes lifecycle and fault injection" "$MAIN_SRC" "run_fault_injection"

drive_gate() {
    (
        # shellcheck disable=SC2034
        RUN_LIFECYCLE=1 RUN_RESET_DASHBOARD=0 RUN_ROTATE_SECRETS=1 RUN_FAULTS=1 RUN_AUTH_FAIL_CLOSED=0 RUN_SVC_RESTART=0 RUN_HARDENING=0 RUN_XVB_ROUTING=0 RUN_ALERT_EGRESS=0 \
            RUN_MERGEMINE_SUBMIT=0 RUN_MERGEMINE_LOCALNET=0 RUN_FAILOVER_VIEW=0 RUN_SUBNET=0 \
            RUN_ROTATE_ONION="${4:-0}" RUN_TARI_STRANDED="${4:-0}" RUN_MONERO_STRANDED="${4:-0}" \
            rig_control_ok="${2:-1}" fault_ran=no lifecycle_rc="$1" preview_rc="${3:-0}"
        run_p2pool_preview() { return "$preview_rc"; }
        run_lifecycle() {
            LIFECYCLE_STACK_INTACT="${intact:-0}"
            return "$lifecycle_rc"
        }
        run_system_api() { fault_ran="system-api+$fault_ran"; }
        run_fault_injection() { fault_ran="${fault_ran%no}yes"; }
        run_fault_injection_maybe() { run_fault_injection; }
        if [ "${5:-}" != summary ]; then
            it_skip_phase() { fault_ran="${fault_ran#no}skipped:$1 "; }
        fi
        gate() { eval "$MAIN_SRC"; }
        gate >/dev/null 2>&1 || true
        if [ "${5:-}" = summary ]; then
            printf '%s|%b' "$IT_SKIPPED_PHASES" "$IT_SKIPPED_NAMES"
        else
            printf '%s' "$fault_ran"
        fi
    )
}

assert_eq "the system API phase and fault injection run after a healthy lifecycle" "$(drive_gate 0)" "system-api+yes"
assert_eq "fault injection is reported skipped after a failed P2Pool preview (#3382)" "$(drive_gate 0 1 1)" "skipped:system-api skipped:fault-injection "
assert_eq "fault injection is reported skipped after a failed lifecycle (#2755)" "$(drive_gate 1)" "skipped:system-api skipped:fault-injection "
assert_eq "fault injection runs after a lifecycle row failed with the stack intact (#3342)" "$(intact=1 drive_gate 1)" "system-api+yes"
assert_eq "a failed rigforge-control names the requested phases it gates off (#2755)" "$(drive_gate 0 0)" "skipped:lifecycle skipped:rotate-secrets skipped:fault-injection "
assert_eq "a failed rigforge-control names onion rotation and stranded-node phases (#2771)" "$(drive_gate 0 0 0 1)" \
    "skipped:lifecycle skipped:rotate-secrets skipped:fault-injection skipped:rotate-onion skipped:tari-stranded skipped:monero-stranded "
GATED_SUMMARY="$(drive_gate 0 0 0 1 summary)"
assert_eq "all six requested phases are counted after rigforge-control failure" "${GATED_SUMMARY%%|*}" "6"
for phase in rotate-onion tari-stranded monero-stranded; do
    assert_contains "$phase has a named missing-phase record and reason" "$GATED_SUMMARY" \
        "[missing] PHASE    $phase — the rigforge-control phase failed, so the rig is not back on its baseline"
done
GATED_SUMMARY="$(drive_gate 0 0 0 0 summary)"
assert_eq "unrequested phases do not inflate the skip count" "${GATED_SUMMARY%%|*}" "3"
GATED_SUMMARY="$(drive_gate 0 1 0 1 summary)"
assert_eq "successful rigforge-control does not report phases skipped" "${GATED_SUMMARY%%|*}" "0"

drive_abort() {
    (
        # shellcheck disable=SC2034
        RUN_LIFECYCLE=1 RUN_RESET_DASHBOARD=0 RUN_ROTATE_SECRETS=0 RUN_FAULTS=0 RUN_AUTH_FAIL_CLOSED=0 RUN_SVC_RESTART=0 RUN_HARDENING=0 RUN_XVB_ROUTING=0 RUN_ALERT_EGRESS=0 \
            RUN_MERGEMINE_SUBMIT=0 RUN_MERGEMINE_LOCALNET=0 RUN_FAILOVER_VIEW=0 RUN_SUBNET=0 RUN_ROTATE_ONION=0 RUN_TARI_STRANDED=0 RUN_MONERO_STRANDED=0 rig_control_ok=1 IT_FAIL=0 rows="" lc_rc="$1" lc_step="$2" lc_own="$3"
        # shellcheck disable=SC2034
        run_lifecycle() {
            [ -z "$lc_step" ] || IT_LC_STEP="$lc_step"
            [ "$lc_own" = 0 ] || it_fail "own row"
            return "$lc_rc"
        }
        run_p2pool_preview() { return 0; }
        run_system_api() { :; }
        it_fail() {
            IT_FAIL=$((IT_FAIL + 1))
            rows="$rows$1|"
        }
        it_skip_phase() { :; }
        gate() { eval "$MAIN_SRC"; }
        gate >/dev/null 2>&1 || true
        printf '%s' "$rows"
    )
}

assert_eq "a lifecycle that stops silently gets a failure row naming the step (#3986)" "$(drive_abort 1 run_support_bundle 0)" "lifecycle phase stopped at run_support_bundle without recording a failure|"
assert_eq "a lifecycle that fails its verdict silently still gets a failure row (#3986)" "$(drive_abort 1 '' 0)" "lifecycle phase stopped without recording a failure|"
assert_eq "a lifecycle that recorded its own failure gets no second row (#3986)" "$(drive_abort 1 run_support_bundle 1)" "own row|"
assert_eq "a passing lifecycle adds no failure row (#3986)" "$(drive_abort 0 '' 0)" ""

assert_eq "a failed backup names the backup step and its log (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes backup-fails)" \
    "1|1|backup returned non-zero (rc 1); see lifecycle-restore/backup.log~|injected-diag-pass"
assert_eq "a failed config push names the config-write step and its log (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes push-config-fails)" \
    "1|1|config-write returned non-zero (rc 1); see lifecycle-restore/config-write.log~|injected-diag-pass"
assert_eq "a failed round-trip apply names the apply step and its log (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes apply-fails)" \
    "1|1|apply returned non-zero (rc 1); see lifecycle-restore/apply.log~|injected-diag-pass"
assert_eq "the failed round-trip apply retains its redacted output (#3641)" \
    "$(STEP_LOGS=yes drive_restore yes apply-fails)" \
    "1|1|log=apply-boom PASSWORD=<redacted>~"
assert_eq "a failed round-trip down names the down step and its log (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes down-fails)" \
    "1|1|down returned non-zero (rc 1); see lifecycle-restore/down.log~|injected-diag-pass"
assert_eq "a failed round-trip restore names the restore step and its log (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes restore-fails)" \
    "1|1|restore returned non-zero (rc 1); see lifecycle-restore/restore.log~|injected-diag-pass"
assert_eq "a failed round-trip up names the up step and its log (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes up-fails)" \
    "1|1|up returned non-zero (rc 1); see lifecycle-restore/up.log~|injected-diag-pass"
assert_eq "a failed carry cleanup names the cleanup step that failed (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes carry-cleanup-fails)" \
    "1|1|cleanup-remove returned non-zero (rc 1); see lifecycle-restore/cleanup-remove.log~|injected-diag-pass"
assert_contains "the injected step-failure self-check passes in a healthy run (#3641)" \
    "$(STEP_REASONS=yes drive_restore yes)" "injected-diag-pass"
assert_contains "the injected step failure keeps its sanitized fixture out of the log (#3641)" \
    "$(STEP_LOGS=yes drive_restore yes apply-fails)" "<redacted>"
case "$(STEP_LOGS=yes drive_restore yes apply-fails)" in
*fixture-secret*) it_fail "the retained step log drops the planted secret value (#3641)" ;;
*) it_pass "the retained step log drops the planted secret value (#3641)" ;;
esac
assert_eq "no raw capture survives under the results tree (#3641)" \
    "$(RAWCHECK=yes drive_restore yes apply-fails)" "1|1|raw=0"

echo "selftest-lifecycle-restore-health: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
