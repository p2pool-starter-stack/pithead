# shellcheck shell=bash disable=SC2034,SC2154
: "${OS_RUN_SUITE:?source via the suite runner}"
readonly RECOVERY_PASS="recovery matrix fixture"

_recovery_fingerprint() {
    SSH_TIMEOUT=30 _ssh 'set -e; set -o pipefail; cd /data/pithead
jq -cS . config.json | sha256sum | cut -d" " -f1
values=$(grep -E "^(MONERO_WALLET_ADDRESS|MONERO_VIEW_KEY|TARI_WALLET_ADDRESS|TARI_WALLET_PASSWORD|TARI_VIEW_KEY|TARI_SPEND_PUBLIC_KEY|PROXY_AUTH_TOKEN|PROXY_STRATUM_PASSWORD|XMRIG_API_TOKEN|DASHBOARD_AUTH_USER|DASHBOARD_AUTH_HASH_B64|DASHBOARD_AUTH_PW_FP|MONERO_NODE_USERNAME|MONERO_NODE_PASSWORD|WALLET_RPC_USERNAME|WALLET_RPC_PASSWORD|[A-Z]+_ONION_ADDRESS|DASHBOARD_ONION_CLIENT_(PUBKEY|PRIVKEY))=" .env | sort)
printf "%s\n" "$values" | sha256sum | cut -d" " -f1'
}

_recovery_backup() {
    local remote
    _ssh "cd /data/pithead && PITHEAD_BACKUP_PASSPHRASE='$RECOVERY_PASS' ./pithead backup -y" &&
        remote=$(_ssh 'ls -t /data/pithead/backups/pithead-backup-*.tar.gz.enc | head -1') &&
        [[ "$remote" == /data/pithead/backups/pithead-backup-*.tar.gz.enc ]] &&
        timeout 300 scp -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q \
            "root@$ip:$remote" "$RECOVERY_ARCHIVE" &&
        RECOVERY_IDENTITY=$(_recovery_fingerprint) && recovery_identity_matches "$RECOVERY_IDENTITY" "$RECOVERY_IDENTITY"
}

_recovery_cli_restore() {
    _ssh 'mkdir -p /data/pithead/backups' &&
        timeout 300 scp -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q \
            "$RECOVERY_ARCHIVE" "root@$ip:/data/pithead/backups/recovery-matrix.tar.gz.enc" &&
        _ssh "cd /data/pithead && ./pithead down && PITHEAD_BACKUP_PASSPHRASE='$RECOVERY_PASS' ./pithead restore -y backups/recovery-matrix.tar.gz.enc && ./pithead up"
}

_recovery_cell() {
    local operation="$1" route="$2" label="$1 -> $2" dirs="" dir before="" identity="" mark=0 after jar="" token="" failed=0
    RECOVERY_STAGE="slot B and backup"
    _recovery_wait_slot B candidate "$RECOVERY_HEAD" && _recovery_backup || return 1
    RECOVERY_STAGE="$operation and return to setup"
    if [ "$operation" = set-up-again ]; then
        # The edit makes a restore that changes nothing fail the fingerprint.
        _ssh 'cd /data/pithead && jq ".dashboard.energy.cost_per_kwh = 0.12345" config.json >config.json.matrix && cat config.json.matrix >config.json && rm config.json.matrix' &&
            _setup_again_boot 300 && _setup_again_session || return 1
    else
        dirs=$(_recovery_chain_sentinels) && before=$(_recovery_project_ids) && [ -n "$before" ] &&
            identity=$(_recovery_identity) && mark=$(wc -c <"$SERIAL") || return 1
        _reboot_wait "cd /data/pithead && ./pithead $operation -y" 300 && _wait_setup_page 120 || {
            bad "$label: reset returns to the setup page"
            return 1
        }
        ok "$label: reset returns to the setup page"
        _recovery_post_op "$label" "$before" || failed=1
        if [ "$operation" = factory-reset ]; then
            while IFS= read -r dir; do
                [[ "$dir" =~ ^/data/[a-zA-Z0-9_./-]+$ ]] || return 1
                if _ssh "test ! -e '$dir/.recovery-matrix-sentinel'" </dev/null; then
                    ok "$label: chain sentinel erased ($dir)"
                else
                    bad "$label: chain sentinel erased ($dir)"
                    failed=1
                fi
            done <<<"$dirs"
        fi
        [ "$route" != wizard-restore ] || _recovery_firstboot_session "$mark" || return 1
    fi
    RECOVERY_STAGE="$route"
    case "$route" in
    wizard-setup) _wizard_provision_capture "$mark" ;;
    wizard-restore) _recovery_wizard_restore "$jar" ;;
    cli-restore) _recovery_cli_restore ;;
    esac || return 1
    RECOVERY_STAGE="health, identity and extra reboot"
    if _reset_slot_good_stack && _recovery_dashboard_ready; then
        ok "$label: healthy stack and dashboard own the web ports"
    else
        bad "$label: healthy stack and dashboard own the web ports"
        return 1
    fi
    if [ "$route" != wizard-setup ]; then
        if after=$(_recovery_fingerprint) && recovery_identity_matches "$RECOVERY_IDENTITY" "$after"; then
            ok "$label: restored configuration and secrets match the backup"
        else
            bad "$label: restored configuration and secrets match the backup"
            failed=1
        fi
    fi
    [ "$operation" != config-reset ] || _recovery_preserved "$dirs" "$identity" || failed=1
    [ -z "$before" ] || _recovery_post_op "$label after recovery" "$before" || failed=1
    _slot_invariant_reboot "$label" && _recovery_fallback_intact || return 1
    [ "$failed" -eq 0 ]
}

_recovery_cells() {
    local cell RECOVERY_STAGE=""
    it_skip_leg "config-reset -> Set up again" "resets erase saved settings; docs/appliance.md#set-up-again" by-design
    it_skip_leg "factory-reset -> Set up again" "resets erase saved settings; docs/appliance.md#set-up-again" by-design
    it_skip_leg "appliance -> DIY uninstall" "uninstall is the DIY removal path; docs/operations.md#what-uninstall-removes" by-design
    # shortcut: the first failed cell stops the matrix; continue once a fresh two-slot fixture can follow it.
    for cell in config-reset:wizard-restore config-reset:cli-restore set-up-again:wizard-restore \
        factory-reset:wizard-setup factory-reset:wizard-restore factory-reset:cli-restore; do
        _recovery_cell "${cell%:*}" "${cell#*:}" || {
            bad "${cell%:*} -> ${cell#*:}: recovery matrix cell failed at ${RECOVERY_STAGE:-unknown stage}"
            return 1
        }
    done
}

_recovery_matrix() {
    local RECOVERY_ARCHIVE RECOVERY_IDENTITY status=0
    mkdir -p "$HOST_SCRATCH" && RECOVERY_ARCHIVE=$(mktemp "$HOST_SCRATCH/recovery-matrix.XXXXXX") || return 1
    _recovery_cells || status=1
    rm -f "$RECOVERY_ARCHIVE"
    return "$status"
}
