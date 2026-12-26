# shellcheck shell=bash disable=SC2034,SC2154
: "${OS_RUN_SUITE:?source via the suite runner}"

_recovery_fingerprint() {
    SSH_TIMEOUT=30 _ssh 'set -e; set -o pipefail; cd /data/pithead
jq -cS . config.json | sha256sum | cut -d" " -f1
values=$(grep -E "^(MONERO_WALLET_ADDRESS|MONERO_VIEW_KEY|TARI_WALLET_ADDRESS|TARI_WALLET_PASSWORD|TARI_VIEW_KEY|TARI_SPEND_PUBLIC_KEY|PROXY_AUTH_TOKEN|PROXY_STRATUM_PASSWORD|XMRIG_API_TOKEN|DASHBOARD_AUTH_USER|DASHBOARD_AUTH_HASH_B64|DASHBOARD_AUTH_PW_FP|MONERO_NODE_USERNAME|MONERO_NODE_PASSWORD|WALLET_RPC_USERNAME|WALLET_RPC_PASSWORD|[A-Z]+_ONION_ADDRESS|DASHBOARD_ONION_CLIENT_(PUBKEY|PRIVKEY))=" .env | sort)
test -n "$values"
printf "%s\n" "$values" | sha256sum | cut -d" " -f1'
}

_recovery_backup() {
    local remote
    _ssh 'cd /data/pithead && PITHEAD_BACKUP_PASSPHRASE="recovery matrix fixture" ./pithead backup -y' || return 1
    remote=$(_ssh 'ls -t /data/pithead/backups/pithead-backup-*.tar.gz.enc | head -1') || return 1
    [[ "$remote" == /data/pithead/backups/pithead-backup-*.tar.gz.enc ]] || return 1
    timeout 300 scp -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q \
        "root@$ip:$remote" "$RECOVERY_ARCHIVE" || return 1
    RECOVERY_IDENTITY=$(_recovery_fingerprint) && recovery_identity_matches "$RECOVERY_IDENTITY" "$RECOVERY_IDENTITY"
}

_recovery_reset_cell() {
    local operation="$1" route="$2" label="$1 -> $2" before mark dirs dir cmd expected failed=0 identity jar=""
    RECOVERY_STAGE="fixture and backup"
    _recovery_wait_slot B candidate "$RECOVERY_HEAD" && _recovery_backup || return 1
    dirs=$(_recovery_chain_sentinels) && before=$(_recovery_project_ids) && [ -n "$before" ] || return 1
    mark=$(wc -c <"$SERIAL") || return 1
    RECOVERY_STAGE="$operation and return to setup"
    _reboot_wait "cd /data/pithead && ./pithead $operation -y" 300 && _wait_setup_page 120 || {
        bad "$label: reset returns to the setup page"
        return 1
    }
    ok "$label: reset returns to the setup page"
    _recovery_post_op "$label" "$before" || failed=1
    while IFS= read -r dir; do
        [[ "$dir" =~ ^/data/[a-zA-Z0-9_./-]+$ ]] || return 1
        case "$dir" in */monero) expected=monero-recovery ;; */tari) expected=tari-recovery ;; *) return 1 ;; esac
        cmd="test \"\$(cat '$dir/.recovery-matrix-sentinel')\" = '$expected'"
        [ "$operation" != factory-reset ] || cmd="test ! -e '$dir/.recovery-matrix-sentinel'"
        if _ssh "$cmd" </dev/null; then
            ok "$label: chain sentinel $([ "$operation" = factory-reset ] && echo erased || echo preserved) ($dir)"
        else
            bad "$label: chain sentinel contract failed ($dir)"
            failed=1
        fi
    done <<<"$dirs"
    RECOVERY_STAGE="$route"
    case "$route" in
    wizard-setup) _wizard_provision_capture "$mark" || return 1 ;;
    wizard-restore) _recovery_firstboot_session "$mark" && _recovery_wizard_restore "$jar" || return 1 ;;
    cli-restore)
        _ssh 'mkdir -p /data/pithead/backups' &&
            timeout 300 scp -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q \
                "$RECOVERY_ARCHIVE" "root@$ip:/data/pithead/backups/recovery-matrix.tar.gz.enc" &&
            _ssh 'cd /data/pithead && ./pithead down && PITHEAD_BACKUP_PASSPHRASE="recovery matrix fixture" ./pithead restore -y backups/recovery-matrix.tar.gz.enc && ./pithead up' || return 1
        ;;
    esac
    RECOVERY_STAGE="health, identity and extra reboot"
    if _reset_slot_good_stack && _recovery_dashboard_ready; then
        ok "$label: healthy stack and dashboard own the web ports"
    else
        bad "$label: healthy stack and dashboard own the web ports"
        return 1
    fi
    if [ "$route" != wizard-setup ]; then
        identity=$(_recovery_fingerprint) || return 1
        if recovery_identity_matches "$RECOVERY_IDENTITY" "$identity"; then
            ok "$label: restored configuration and secret fingerprints match the backup"
        else
            bad "$label: restored configuration and secret fingerprints match the backup"
            return 1
        fi
    fi
    _recovery_post_op "$label after recovery" "$before" || failed=1
    _slot_invariant_reboot "$label" && _recovery_fallback_intact || return 1
    [ "$failed" -eq 0 ]
}

_recovery_saved_setup() {
    local route="$1" label="Set up again -> $1" token jar="" saved before after code cfg
    RECOVERY_STAGE="backup and set-up-again boot"
    _recovery_wait_slot B candidate "$RECOVERY_HEAD" && _recovery_backup || return 1
    before=$(_ssh 'sha256sum /data/pithead/config.json') || return 1
    _setup_again_boot 300 && _setup_again_session || return 1
    saved=$(_ssh "cat $SA_SPOOL/saved-role.json") || {
        rm -f "$jar"
        return 1
    }
    RECOVERY_STAGE="saved role"
    jq -e '.role == "pithead" or .role == "both"' <<<"$saved" >/dev/null || {
        rm -f "$jar"
        return 1
    }
    RECOVERY_STAGE="$route"
    case "$route" in
    keep)
        curl -fsSk --max-time 10 -b "$jar" -X POST "https://$ip/keep-role" >/dev/null || {
            rm -f "$jar"
            return 1
        }
        rm -f "$jar"
        ;;
    wizard-restore) _recovery_wizard_restore "$jar" || return 1 ;;
    wizard-setup)
        wizard_state_poll "$ip" "$jar" '.config // empty' || {
            rm -f "$jar"
            return 1
        }
        cfg=$(provision_browser_config "$WIZ_STATE" | jq -c '.dashboard.energy.cost_per_kwh = 0.12345') || {
            rm -f "$jar"
            return 1
        }
        code=$(curl -sSk --max-time 30 -b "$jar" --data-urlencode "config=$cfg" --data-urlencode auth_mode=auto \
            "https://$ip/submit" -o /dev/null -w '%{http_code}')
        [ "$code" = 200 ] || {
            rm -f "$jar"
            return 1
        }
        _recovery_handoff "$jar" || return 1
        ;;
    esac
    RECOVERY_STAGE="health, configuration and extra reboot"
    _reset_slot_good_stack && _recovery_dashboard_ready || return 1
    if [ "$route" = wizard-setup ]; then
        _ssh "jq -e '.dashboard.energy.cost_per_kwh == 0.12345' /data/pithead/config.json" >/dev/null || {
            bad "$label: submitted setting took effect"
            return 1
        }
        ok "$label: submitted setting took effect"
    fi
    if [ "$route" = wizard-restore ]; then
        after=$(_recovery_fingerprint) && recovery_identity_matches "$RECOVERY_IDENTITY" "$after" || {
            bad "$label: restored configuration and secret fingerprints match the backup"
            return 1
        }
        ok "$label: restored configuration and secret fingerprints match the backup"
    fi
    if [ "$route" = keep ]; then
        after=$(_ssh 'sha256sum /data/pithead/config.json') || return 1
        [ "$before" = "$after" ] || {
            bad "$label: saved configuration unchanged"
            return 1
        }
        ok "$label: saved configuration unchanged"
    fi
    _slot_invariant_reboot "$label" && _recovery_fallback_intact
}

_recovery_matrix() {
    local RECOVERY_ARCHIVE RECOVERY_IDENTITY operation route status=0
    RECOVERY_ARCHIVE=$(mktemp "${TMPDIR:-/tmp}/recovery-matrix.XXXXXX") || return 1
    _recovery_matrix_cells || status=1
    rm -f "$RECOVERY_ARCHIVE"
    return "$status"
}

_recovery_matrix_cell() {
    _recovery_reset_cell "$1" "$2" || {
        bad "$1 -> $2: recovery matrix cell failed (${RECOVERY_STAGE:-unknown stage})"
        return 1
    }
}

_recovery_matrix_cells() {
    local RECOVERY_STAGE=""
    for route in wizard-restore cli-restore; do
        _recovery_matrix_cell config-reset "$route" || return 1
    done
    it_skip_leg "config-reset -> Set up again" "resets erase saved settings; docs/appliance.md#set-up-again" by-design
    for route in keep wizard-setup wizard-restore; do
        _recovery_saved_setup "$route" || {
            bad "Set up again -> $route: saved-settings operation failed (${RECOVERY_STAGE:-unknown stage})"
            return 1
        }
    done
    for route in wizard-setup wizard-restore cli-restore; do
        _recovery_matrix_cell factory-reset "$route" || return 1
    done
    it_skip_leg "factory-reset -> Set up again" "resets erase saved settings; docs/appliance.md#set-up-again" by-design
    it_skip_leg "appliance -> DIY uninstall" "uninstall is the DIY removal path; docs/operations.md#what-uninstall-removes" by-design
}
