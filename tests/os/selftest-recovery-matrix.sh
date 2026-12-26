#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1 SCRIPT_DIR="$HERE"
source "$HERE/phases/recovery.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
SERIAL="$scratch/serial"
: >"$SERIAL"

(
    fingerprint_dir="$scratch/fingerprint"
    mkdir -p "$fingerprint_dir"
    printf '{"a":1}' >"$fingerprint_dir/config.json"
    printf 'TARI_WALLET_PASSWORD=fixture-first\nPROXY_AUTH_TOKEN=fixture\n' >"$fingerprint_dir/.env"
    _ssh() {
        local target
        printf -v target 'cd %q' "$fingerprint_dir"
        bash -c "${1/cd \/data\/pithead/$target}"
    }
    original=$(_recovery_fingerprint)
    recovery_identity_matches "$original" "$original"
    printf '{"a":2}' >"$fingerprint_dir/config.json"
    if recovery_identity_matches "$original" "$(_recovery_fingerprint)"; then exit 1; fi
    printf '{"a":1}' >"$fingerprint_dir/config.json"
    printf 'TARI_WALLET_PASSWORD=fixture-changed\nPROXY_AUTH_TOKEN=fixture\n' >"$fingerprint_dir/.env"
    if recovery_identity_matches "$original" "$(_recovery_fingerprint)"; then exit 1; fi
)

for broken in none config-reset:cli-restore saved:keep factory-reset:wizard-setup; do
    (
        ran="" RECOVERY_HEAD=unused
        bad() { :; }
        it_skip_leg() { :; }
        _recovery_reset_cell() {
            ran="$ran $1:$2"
            [ "$1:$2" != "$broken" ]
        }
        _recovery_saved_setup() {
            ran="$ran saved:$1"
            [ "saved:$1" != "$broken" ]
        }
        status=0
        _recovery_matrix || status=1
        if [ "$broken" = none ]; then
            [ "$status" = 0 ]
            [ "$ran" = ' config-reset:wizard-restore config-reset:cli-restore saved:keep saved:wizard-setup saved:wizard-restore factory-reset:wizard-setup factory-reset:wizard-restore factory-reset:cli-restore' ]
        else
            [ "$status" = 1 ] && [ "${ran##* }" = "$broken" ]
        fi
    )
done

for operation in config-reset factory-reset; do
    for route in wizard-setup wizard-restore cli-restore; do
        for fault in none reset page sentinel-monero sentinel-tari old-container setup health reboot fallback identity; do
            (
                passes=0 failures=0 changed=no
                RECOVERY_HEAD=$(printf '%040d' 1)
                RECOVERY_ARCHIVE="$scratch/archive"
                KEY="$scratch/key" ip=guest.invalid
                ok() { passes=$((passes + 1)); }
                bad() { failures=$((failures + 1)); }
                sleep() { SECONDS=$((SECONDS + 5)); }
                _recovery_wait_slot() { :; }
                expected_identity=$(printf '%064d\n%064d' 1 2)
                RECOVERY_IDENTITY=$expected_identity
                _recovery_backup() { :; }
                _recovery_fingerprint() {
                    if [ "$fault" = identity ]; then printf '%064d\n%064d' 1 3; else printf '%s' "$expected_identity"; fi
                }
                _recovery_chain_sentinels() { printf '/data/monero\n/data/tari\n'; }
                _recovery_project_ids() {
                    if [ "$changed" = yes ] && [ "$fault" != old-container ]; then printf '%064d' 2; else printf '%064d' 1; fi
                }
                _reboot_wait() {
                    [ "$fault" != reset ] || return 1
                    changed=yes
                }
                _wait_setup_page() { [ "$fault" != page ]; }
                _ssh() {
                    case "$1" in
                    *'/data/monero/.recovery-matrix-sentinel'*) [ "$fault" != sentinel-monero ] ;;
                    *'/data/tari/.recovery-matrix-sentinel'*) [ "$fault" != sentinel-tari ] ;;
                    *' restore -y '*) [ "$fault" != setup ] ;;
                    *) return 0 ;;
                    esac
                }
                _wizard_provision_capture() { [ "$fault" != setup ]; }
                _recovery_firstboot_session() { jar="$scratch/jar"; }
                _recovery_wizard_restore() { [ "$1" = "$scratch/jar" ] && [ "$fault" != setup ]; }
                timeout() { :; }
                _reset_slot_good_stack() { [ "$fault" != health ]; }
                _recovery_dashboard_ready() { [ "$fault" != health ]; }
                _slot_invariant_reboot() { [ "$fault" != reboot ]; }
                _recovery_fallback_intact() { [ "$fault" != fallback ]; }
                if [ "$fault" = identity ] && [ "$route" = wizard-setup ]; then exit 0; fi
                if [ "$fault" = none ]; then
                    _recovery_reset_cell "$operation" "$route"
                    expected_passes=6
                    [ "$route" = wizard-setup ] || expected_passes=7
                    [ "$passes:$failures" = "$expected_passes:0" ]
                elif _recovery_reset_cell "$operation" "$route"; then
                    printf 'FAIL: %s -> %s accepted %s\n' "$operation" "$route" "$fault" >&2
                    exit 1
                fi
            )
        done
    done
done

for route in keep wizard-setup wizard-restore; do
    for fault in none saved boot submit health config identity reboot fallback ignored; do
        (
            [ "$fault" != ignored ] || [ "$route" = wizard-setup ] || exit 0
            [ "$fault:$route" != config:wizard-setup ] || exit 0
            [ "$fault:$route" != config:wizard-restore ] || exit 0
            [ "$fault:$route" != identity:keep ] || exit 0
            [ "$fault:$route" != identity:wizard-setup ] || exit 0
            RECOVERY_HEAD=$(printf '%040d' 1)
            expected_identity=$(printf '%064d\n%064d' 1 2)
            RECOVERY_IDENTITY=$expected_identity
            SA_SPOOL=/data/pithead/data/firstboot
            SA_SERIAL_OFFSET=0
            ip=guest.invalid submitted=no
            _recovery_wait_slot() { :; }
            _recovery_backup() { :; }
            _setup_again_boot() { [ "$fault" != boot ]; }
            _setup_again_session() { jar="$scratch/jar"; }
            _ssh() {
                case "$1" in
                *saved-role.json*)
                    if [ "$fault" = saved ]; then
                        printf '{"role":"rig"}'
                    elif [ "$route" = wizard-restore ]; then
                        printf '{"role":"both"}'
                    else printf '{"role":"pithead"}'; fi
                    ;;
                jq*) [ "$fault" != ignored ] ;;
                'sha256sum '*)
                    if [ "$submitted" = yes ] && [ "$fault" = config ]; then printf changed; else printf original; fi
                    ;;
                *) return 127 ;;
                esac
            }
            curl() {
                submitted=yes
                [ "$fault" != submit ] || return 1
                [[ "$*" != *'/submit '* ]] || printf 200
            }
            wizard_state_poll() { WIZ_STATE='{}'; }
            provision_browser_config() { printf '%s' "$1"; }
            provision_browser_submit() { if [ "$fault" != submit ]; then printf 200; else printf 400; fi; }
            _recovery_handoff() { [ "$fault" != submit ]; }
            _recovery_wizard_restore() { [ "$fault" != submit ]; }
            _recovery_fingerprint() {
                if [ "$fault" = identity ]; then printf '%064d\n%064d' 1 3; else printf '%s' "$expected_identity"; fi
            }
            _reset_slot_good_stack() { [ "$fault" != health ]; }
            _recovery_dashboard_ready() { [ "$fault" != health ]; }
            _slot_invariant_reboot() { [ "$fault" != reboot ]; }
            _recovery_fallback_intact() { [ "$fault" != fallback ]; }
            ok() { :; }
            bad() { :; }
            if [ "$fault" = none ]; then
                _recovery_saved_setup "$route"
            elif _recovery_saved_setup "$route"; then
                printf 'FAIL: Set up again -> %s accepted %s\n' "$route" "$fault" >&2
                exit 1
            fi
        )
    done
done

for fault in none no-token page auth cookie; do
    (
        source "$HERE/recovery-wizard.sh"
        ip=guest.invalid jar=""
        SERIAL="$scratch/firstboot-serial"
        printf 'pit-OLD000\n' >"$SERIAL"
        mark=$(wc -c <"$SERIAL")
        [ "$fault" = no-token ] || printf 'pit-NEW111\r\n' >>"$SERIAL"
        sleep() { :; }
        _wait_setup_page() { [ "$fault" != page ]; }
        curl() {
            [[ "$*" == *'token=pit-NEW111 '* ]] && [ "$fault" != auth ] || return 1
            local previous="" argument
            for argument in "$@"; do
                [ "$previous" != -c ] || [ "$fault" = cookie ] || printf wizard_session >"$argument"
                previous=$argument
            done
        }
        if [ "$fault" = none ]; then
            _recovery_firstboot_session "$mark" && grep -q wizard_session "$jar"
            rm -f "$jar"
        elif _recovery_firstboot_session "$mark"; then
            printf 'FAIL: first-boot session accepted %s\n' "$fault" >&2
            exit 1
        fi
    )
done

for fault in none missing-card bad-card ack; do
    (
        source "$HERE/recovery-wizard.sh"
        SECONDS=0 ip=guest.invalid
        sleep() { SECONDS=$((SECONDS + 5)); }
        _ssh() { :; }
        provisioning_settled() { :; }
        provisioning_setup_failed() { return 1; }
        curl() {
            case "$*" in
            *'/api/handoff'*)
                case "$fault" in
                missing-card) printf '{}' ;;
                bad-card) printf '{"password":true,"username":{}}' ;;
                *) printf '{"password":"fixture","username":"fixture"}' ;;
                esac
                ;;
            *'/handoff-ack'*) [ "$fault" != ack ] ;;
            *) return 127 ;;
            esac
        }
        if [ "$fault" = none ]; then
            _recovery_handoff "$scratch/jar"
        elif _recovery_handoff "$scratch/jar"; then
            printf 'FAIL: handoff accepted %s\n' "$fault" >&2
            exit 1
        fi
    )
done

for fault in none wizard caddy code body churn transport; do
    (
        source "$HERE/recovery-wizard.sh"
        SECONDS=0 ip=guest.invalid
        sleep() { SECONDS=$((SECONDS + 5)); }
        _ssh() {
            case "$1" in
            *'test '*caddy*) [ "$fault" != wizard ] && [ "$fault" != caddy ] ;;
            *'inspect caddy'*)
                if [ "$fault" = churn ]; then printf 'caddy %s start' "$SECONDS"; else printf 'caddy 0 start'; fi
                ;;
            *) return 127 ;;
            esac
        }
        curl() {
            [ "$fault" != transport ] || return 1
            if [ "$fault" = body ]; then
                printf 'Pithead setup\n401'
            elif [ "$fault" = code ]; then
                printf 'dashboard\n503'
            else printf 'dashboard\n401'; fi
        }
        if [ "$fault" = none ]; then
            _recovery_dashboard_ready
            [ "$SECONDS" -ge 60 ]
        elif _recovery_dashboard_ready; then
            printf 'FAIL: dashboard ownership accepted %s\n' "$fault" >&2
            exit 1
        fi
    )
done
echo 'recovery matrix: PASS (reset and saved-settings cells, matrix order, handoff, dashboard ownership)'
