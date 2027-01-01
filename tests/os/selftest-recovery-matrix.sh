#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1 SCRIPT_DIR="$HERE"
source "$HERE/phases/recovery.sh"
echo "== destructive recovery matrix verdicts (#3404) =="
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
SERIAL="$scratch/serial" KEY="$scratch/key" ip=guest.invalid
: >"$SERIAL"

(
    printf '{"a":1}' >"$scratch/config.json"
    printf 'TARI_WALLET_PASSWORD=one\n' >"$scratch/.env"
    _ssh() { bash -c "${1/\/data\/pithead/$scratch}"; }
    original=$(_recovery_fingerprint)
    recovery_identity_matches "$original" "$(_recovery_fingerprint)"
    printf '{"a":2}' >"$scratch/config.json"
    if recovery_identity_matches "$original" "$(_recovery_fingerprint)"; then exit 1; fi
    printf '{"a":1}' >"$scratch/config.json"
    printf 'TARI_WALLET_PASSWORD=two\n' >"$scratch/.env"
    if recovery_identity_matches "$original" "$(_recovery_fingerprint)"; then exit 1; fi
)

cells=' config-reset:wizard-restore set-up-again:wizard-restore factory-reset:wizard-setup factory-reset:wizard-restore factory-reset:cli-restore'
for broken in none $cells; do
    (
        ran=""
        bad() { :; }
        _recovery_cell() {
            ran="$ran $1:$2"
            [ "$1:$2" != "$broken" ]
        }
        if _recovery_matrix; then
            [ "$broken:$ran" = "none:$cells" ]
        else
            [ "${ran##* }" = "$broken" ]
        fi
    )
done

for verdict in 0 1; do
    (
        ran=0
        bad() { :; }
        git() { :; }
        _recovery_prepare() { :; }
        _recovery_config_reset() { return "$verdict"; }
        _recovery_matrix() { ran=1; }
        phase_recovery || true
        [ "$ran" != "$verdict" ]
    )
done

for cell in $cells; do
    operation=${cell%:*} route=${cell#*:}
    for fault in none backup edit setup-again reset page census census-after erased session recover health restored preserved reboot fallback; do
        case "$operation:$fault" in
        set-up-again:reset | set-up-again:page | set-up-again:census* | set-up-again:erased | set-up-again:session | set-up-again:preserved) continue ;;
        config-reset:edit | factory-reset:edit | *reset:setup-again | config-reset:erased | factory-reset:preserved) continue ;;
        esac
        [ "$fault:$route" != session:wizard-setup ] && [ "$fault:$route" != session:cli-restore ] || continue
        [ "$fault:$route" != restored:wizard-setup ] || continue
        (
            failures=0 changed=no recovered=""
            RECOVERY_HEAD=head RECOVERY_IDENTITY=same RECOVERY_ARCHIVE="$scratch/archive"
            ok() { :; }
            bad() { failures=$((failures + 1)); }
            _recovery_wait_slot() { :; }
            _recovery_backup() { [ "$fault" != backup ]; }
            _recovery_chain_sentinels() { printf '/data/monero\n/data/tari\n'; }
            _recovery_project_ids() { printf '%064d' 1; }
            _recovery_identity() { printf identity; }
            _recovery_post_op() {
                case "$1" in
                *" after recovery") [ "$fault" != census-after ] ;;
                *) [ "$fault" != census ] ;;
                esac
            }
            printf '{"dashboard":{}}' >"$scratch/config.json"
            _ssh() {
                case "$1" in
                *cost_per_kwh*) [ "$fault" != edit ] && bash -c "${1/\/data\/pithead/$scratch}" ;;
                "test ! -e '/data/"*) [ "$fault" != erased ] ;;
                *) return 127 ;;
                esac
            }
            _setup_again_boot() { [ "$fault" != setup-again ]; }
            _setup_again_session() { jar=session; }
            _reboot_wait() { [ "$1" = "cd /data/pithead && ./pithead $operation -y" ] && [ "$fault" != reset ]; }
            _wait_setup_page() { [ "$fault" != page ]; }
            _recovery_firstboot_session() {
                [ "$fault" != session ] || return 1
                jar=session
            }
            _wizard_provision_capture() { recovered=wizard-setup && [ "$fault" != recover ]; }
            _recovery_wizard_restore() { [ "$1" = session ] && recovered=wizard-restore && [ "$fault" != recover ]; }
            _recovery_cli_restore() { recovered=cli-restore && [ "$fault" != recover ]; }
            _reset_slot_good_stack() { [ "$fault" != health ]; }
            _recovery_dashboard_ready() { :; }
            _recovery_fingerprint() { if [ "$fault" = restored ]; then printf changed; else printf same; fi; }
            recovery_identity_matches() { [ "$1" = "$2" ]; }
            _recovery_preserved() { [ "$fault" != preserved ]; }
            _slot_invariant_reboot() { [ "$fault" != reboot ]; }
            _recovery_fallback_intact() { [ "$fault" != fallback ]; }
            if _recovery_cell "$operation" "$route"; then
                [ "$fault:$failures:$recovered" = "none:0:$route" ] &&
                    [ "$operation" != set-up-again ] || grep -q 0.12345 "$scratch/config.json"
            elif [ "$fault" = none ]; then
                exit 1
            fi
        ) || {
            printf 'FAIL: %s -> %s, fault %s\n' "$operation" "$route" "$fault" >&2
            exit 1
        }
    done
done

for fault in none stale-token page auth cookie; do
    (
        printf 'pit-OLD000\n' >"$SERIAL"
        mark=$(wc -c <"$SERIAL")
        [ "$fault" = stale-token ] || printf 'pit-NEW111\r\n' >>"$SERIAL"
        sleep() { :; }
        _wait_setup_page() { [ "$fault" != page ]; }
        curl() {
            [[ "$*" == *'token=pit-NEW111 '* || $fault == stale-token ]] && [ "$fault" != auth ] || return 1
            [ "$fault" = cookie ] || printf wizard_session >"$3"
        }
        jar=""
        if _recovery_firstboot_session "$mark"; then [ "$fault" = none ]; else [ "$fault" != none ]; fi
        rm -f "$jar"
    )
done

for fault in none submit no-card ack; do
    (
        RECOVERY_ARCHIVE="$scratch/archive" SECONDS=0
        sleep() { SECONDS=$((SECONDS + $1)); }
        curl() {
            case "$*" in
            */submit-restore*) if [ "$fault" = submit ]; then printf 400; else printf 200; fi ;;
            */api/handoff*) if [ "$fault" = no-card ]; then printf '{}'; else printf '{"password":"x"}'; fi ;;
            */handoff-ack*) [ "$fault" != ack ] ;;
            *) return 127 ;;
            esac
        }
        if _recovery_wizard_restore "$scratch/jar"; then [ "$fault" = none ]; else [ "$fault" != none ]; fi
    )
done
echo "recovery matrix: PASS"
