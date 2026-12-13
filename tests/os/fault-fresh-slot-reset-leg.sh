# shellcheck shell=bash disable=SC2154
fresh_slot_booted_good() {
    printf '%s' "$1" | grep -q '^Activated: *rootfs\.' &&
        printf '%s' "$1" | grep -A2 -F ', booted)' | grep -q 'boot status: good'
}
fresh_slot_booted_from() {
    printf '%s' "$1" | sed -n 's/^Booted from: *\(rootfs\.[0-9]*\).*/\1/p' | head -1
}
fresh_slot_reset_path() {
    local before after
    before=$(fresh_slot_booted_from "$1")
    after=$(fresh_slot_booted_from "$2")
    [ -n "$before" ] && [ -n "$after" ] || return 1
    if [ "$before" = "$after" ]; then printf 'stayed'; else printf 'fell-back'; fi
}
fresh_slot_reset_verdict() {
    case "$1" in
    v1 | v2) ;;
    *)
        printf 'no bootable slot after the reset, marker %s' "'${1:-none}'"
        return 1
        ;;
    esac
    fresh_slot_booted_good "$2" || {
        printf 'the booted slot (%s) does not read committed after the reset: %s' "$1" "$(printf '%s' "$2" | tr '\n' ' ' | cut -c1-400)"
        return 1
    }
}
_fresh_slot_rauc_status() { _ssh "rauc status 2>&1" 2>/dev/null | sed -E 's/\x1b\[[0-9;]*[a-zA-Z]//g'; }
phase_fault_fresh_slot_reset() {
    local before marker status pre mark verdict reset_out path="" route
    info "fault F — reset the guest inside the fresh slot's bad window (#4352, #2352)"
    _reboot_wait "$(_boot_spare_cmd)" 300 || {
        bad "F: the guest never returned on the freshly installed slot (#4352)"
        return 1
    }
    marker=$(_marker)
    [ "$marker" = v2 ] || {
        bad "F: expected the fresh slot to boot v2 before the reset, got '${marker:-none}' (#4352)"
        return 1
    }
    pre=$(_fresh_slot_rauc_status)
    if fresh_slot_booted_good "$pre"; then
        bad "F: the fresh slot already reads committed, so a reset now is outside the window: $(printf '%s' "$pre" | tr '\n' ' ' | cut -c1-400) (#4352)"
        return 1
    fi
    ok "F: the fresh slot booted v2 and does not read committed yet (#4352)"
    before=$(_boot_id) || {
        bad "F: could not read the boot id before the reset (#4352)"
        return 1
    }
    mark=$(fault_serial_mark "$SERIAL") || {
        bad "F: could not read the console size before the reset, so its boot could not be judged (#4352)"
        return 1
    }
    reset_out=$(virsh reset "$VM" 2>&1) || {
        bad "F: virsh reset failed, so no boot was judged: $(tr -s '\n' ' ' <<<"$reset_out" | cut -c1-200) (#4352)"
        return 1
    }
    _wait_dhcp_ip 60 || true
    if ! _wait_new_boot "$before" 300 || ! _wait_ssh 300; then
        if verdict=$(fault_boot_verdict "$SERIAL" "$mark"); then
            bad "F: $verdict — probe: $(_ssh_unreachable_reason "$ip") (not disqualifying) (#4352)"
        elif [ $? -eq 2 ]; then
            bad "F: $verdict (#4352)"
        else
            bad "F: BRICKED by a reset inside the fresh slot's bad window — $verdict (disqualifying) (#4352, #2352)"
        fi
        return 1
    fi
    marker=$(_marker)
    status=$(_fresh_slot_rauc_status)
    route=$(fresh_slot_reset_path "$pre" "$status") || {
        bad "F: could not tell which slot booted before and after the reset (#4352)"
        return 1
    }
    info "F: rauc status right after the reset, before any commit: $(printf '%s' "$status" | tr '\n' ' ' | cut -c1-500)"
    _ssh "$(_commit_cmd)" >/dev/null 2>&1 || {
        bad "F: the slot that booted after the reset ($marker) could not be committed (#4352, #2352)"
        return 1
    }
    if [ "$route" = stayed ]; then
        path="stayed on the fresh slot ($marker) and committed"
    else
        path="fell back to the previous slot ($marker) and committed"
    fi
    status=$(_fresh_slot_rauc_status)
    if verdict=$(fresh_slot_reset_verdict "$marker" "$status"); then
        ok "F: a reset inside the fresh slot's bad window recovered cleanly — $path (#4352, #2352)"
    else
        bad "F: $verdict (#4352, #2352)"
        return 1
    fi
    if _wait_setup_page 180; then
        ok "F: the wizard serves after the reset recovery (#4352)"
    else
        bad "F: the wizard never served after the reset recovery (#4352)"
        return 1
    fi
}
