#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1 SCRIPT_DIR="$HERE"
source "$HERE/phases/reset-config.sh"
source "$HERE/phases/recovery.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
SERIAL="$scratch/serial"
: >"$SERIAL"

for marker in absent present; do
    for fault in none bundle release boot ssh provision health source fallback; do
        (
            old_commit=$(printf '%040d' 2)
            KEY="$scratch/key"
            : >"$KEY"
            RECOVERY_HEAD=$(printf '%040d' 1)
            bundle_build_evidence() { printf 'bundle build failed\n'; }
            _recovery_old_release() {
                [ "$1" = bundle ] && [ -d "$2" ] && [ "$fault" != release ] || return 1
                RECOVERY_OLD_IMAGE="$2/old.img"
                RECOVERY_OLD_COMMIT="$old_commit"
            }
            marker_file="$scratch/marker-$marker"
            [ "$marker" != present ] || printf previous >"$marker_file"
            ok() { :; }
            bad() { printf '%s\n' "$*"; }
            _vm_boot_disk() { [ "$fault" != boot ]; }
            _wait_ssh() { [ "$fault" != ssh ]; }
            _wizard_provision_capture() { [ "$fault" != provision ]; }
            _reset_slot_good_stack() { [ "$fault" != health ]; }
            provisioning_settled() { :; }
            _ssh() {
                case "$*" in
                *BUILD_COMMIT*)
                    if [ "$fault" = source ]; then printf '%s' "$RECOVERY_HEAD"; else printf '%s' "$old_commit"; fi
                    ;;
                *pithead-test-marker*)
                    local command="$*"
                    command="${command//\/etc\/pithead-test-marker/$marker_file}"
                    bash -c "$command"
                    ;;
                *os-update*) return 0 ;;
                *) return 127 ;;
                esac
            }
            _reboot_wait() { :; }
            _recovery_wait_slot() {
                if [ "$1" = A ]; then
                    [ "$3" = "$old_commit" ] || return 1
                    if [ "$marker" = absent ]; then [ -z "$2" ]; else [ "$2" = previous ]; fi
                else
                    [ "$2" = candidate ] && [ "$3" = "$RECOVERY_HEAD" ]
                fi
            }
            _build_bundle() { [ "$fault" != bundle ] && printf bundle; }
            _stage_bundle() { :; }
            _recovery_fallback_intact() { [ "$fault" != fallback ]; }
            if [ "$fault" = none ]; then
                _recovery_prepare
            else
                if output=$(_recovery_prepare); then
                    printf 'FAIL: fixture accepted %s\n' "$fault" >&2
                    exit 1
                fi
                case "$fault" in
                bundle) expected='bundle build' ;;
                release) expected='latest published release image could not be prepared' ;;
                boot) expected='previous-release boot' ;;
                ssh) expected='previous-release SSH' ;;
                provision) expected='previous-release provisioning' ;;
                health) expected='previous-release health' ;;
                source) expected='previous-release source identity' ;;
                fallback) expected='slot A no longer holds the previous release' ;;
                esac
                [[ "$fault" =~ ^(release|fallback)$ ]] || expected="$expected failed"
                [[ "$output" == *"$expected"* ]]
            fi
        )
    done
done

for fault in none probe-install reset shutdown-exit shutdown-warning receipt-missing diagnostics page sentinel-monero sentinel-tari old-container unreadable-census setup health dashboard reboot fallback identity; do
    (
        passes=0 failures=0 changed=no
        RECOVERY_HEAD=$(printf '%040d' 1)
        expected_identity=$(printf '%064d\n%064d' 1 2)
        ok() { passes=$((passes + 1)); }
        bad() { failures=$((failures + 1)); }
        sleep() { SECONDS=$((SECONDS + $1)); }
        _recovery_wait_slot() { :; }
        _recovery_identity() {
            if [ "$changed:$fault" = yes:identity ]; then printf '%064d\n%064d' 1 3; else printf '%s' "$expected_identity"; fi
        }
        _recovery_chain_sentinels() { printf '/data/monero\n/data/tari\n'; }
        _recovery_project_ids() {
            [ "$changed:$fault" != yes:unreadable-census ] || return 125
            if [ "$changed" = yes ] && [ "$fault" != old-container ]; then printf '%064d' 2; else printf '%064d' 1; fi
        }
        _reboot_wait() {
            [[ "$1" == *'PITHEAD_RESET_PROBE_RETRY=no bash .reset-config-probe.sh'* ]] || return 1
            [ "$fault" != reset ] || return 1
            changed=yes
        }
        _wait_setup_page() { [ "$fault" != page ]; }
        _ssh() {
            case "$1" in
            'cat > /data/pithead/.reset-config-probe.sh') [ "$fault" != probe-install ] ;;
            'cat /data/pithead/.reset-compose.result')
                [ "$fault" != receipt-missing ] || return 1
                if [ "$fault" = shutdown-exit ]; then printf 'compose_exit=1\nconfig_present=yes'; else printf 'compose_exit=0\nconfig_present=yes'; fi
                ;;
            *'cat .reset-compose.log .reset-config-output.log')
                [ "$fault" != diagnostics ] || return 1
                [ "$fault" != shutdown-warning ] || printf 'Stack shutdown failed'
                ;;
            *'/data/monero/.recovery-matrix-sentinel'*) [ "$fault" != sentinel-monero ] ;;
            *'/data/tari/.recovery-matrix-sentinel'*) [ "$fault" != sentinel-tari ] ;;
            *) return 127 ;;
            esac
        }
        _wizard_provision_capture() { [ "$fault" != setup ]; }
        _reset_slot_good_stack() { [ "$fault" != health ]; }
        _recovery_dashboard_ready() { [ "$fault" != dashboard ]; }
        _slot_invariant_reboot() { [ "$fault" != reboot ]; }
        _recovery_fallback_intact() { [ "$fault" != fallback ]; }
        if [ "$fault" = none ]; then
            _recovery_config_reset
            [ "$passes:$failures" = 12:0 ]
        elif _recovery_config_reset; then
            printf 'FAIL: config-reset -> wizard-setup accepted %s\n' "$fault" >&2
            exit 1
        fi
    )
done
printf 'focused recovery flows: PASS\n'
