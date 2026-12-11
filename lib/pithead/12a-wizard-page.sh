wizard_start_page() {
    local engine="$1" image="$2" spool="$3" restore_spool="$4" card_mount="$5" installer="$6" token="$7" cert_fp="$8"
    local host_addresses
    "$engine" rm -f pithead-wizard >/dev/null 2>&1 || true
    wizard_clear_announcement || error "Could not clear the previous setup console announcement."
    host_addresses=$(wizard_host_addresses) || host_addresses=""
    "$engine" run -d --name pithead-wizard --entrypoint python3 \
        -p 80:8000 -p 443:8443 -e WIZARD_TOKEN="$token" \
        -e WIZARD_TLS_CERT="${cert_fp:+/wizard-spool/wizard.crt}" \
        -e WIZARD_TLS_KEY="${cert_fp:+/wizard-spool/wizard.key}" \
        -e WIZARD_HOST_ADDRESSES="$host_addresses" \
        -e WIZARD_MDNS_NAME="$(appliance_published_name)" \
        -e WIZARD_RESTORE=/wizard-restore \
        -e TMPDIR=/wizard-restore \
        -e WIZARD_HANDOFF="$card_mount" \
        -v "$spool":/wizard-spool -v "$restore_spool":/wizard-restore \
        "$image" -m mining_dashboard.wizard >/dev/null || {
        _console "" "Setup has STOPPED — this box is no longer preparing a page." \
            "The container engine could not start the setup page." \
            "Diagnose with: journalctl -u pithead-firstboot -b"
        error "Could not start the wizard container ($engine, $image). Pre-seed config.json or run '$0 firstboot-wizard --cli'."
    }
    [ "$installer" -eq 1 ] || reset_slot_restore_good "$engine" || warn "Could not restore the reset slot's good state; reboot may fall back."
    [ "$installer" -eq 1 ] || setup_again_commit_slot "$engine" || warn "Could not commit the set-up-again slot; reboot may fall back."
    wizard_announce_setup "$host_addresses" "$token" "$cert_fp" || error "Could not publish the setup console announcement."
}
