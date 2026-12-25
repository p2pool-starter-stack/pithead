# shellcheck shell=bash disable=SC2154
_fresh_slot_booted() {
    printf '%s' "$1" | jq -e ".boot_primary as \$p | (.booted | type == \"string\" and length > 0) and (.booted as \$b |
        [.slots[] | to_entries[] | select(.value.state == \"booted\" and .value.bootname == \$b)] |
        length == 1 and ($2))" >/dev/null 2>&1
}
fresh_slot_booted_bad() { _fresh_slot_booted "$1" '.[0].value.boot_status == "bad"'; }
fresh_slot_recovered() { _fresh_slot_booted "$1" '.[0].value.boot_status == "good" and .[0].key == $p'; }
fresh_slot_booted_name() {
    _fresh_slot_booted "$1" '.[0].key | test("^rootfs\\.[0-9]+$")' || return 1
    printf '%s' "$1" | jq -r '.booted as $b | [.slots[] | to_entries[] | select(.value.state == "booted" and .value.bootname == $b)][0].key'
}
fresh_slot_reset_route() {
    local before after
    before=$(fresh_slot_booted_name "$1") && after=$(fresh_slot_booted_name "$2") || return 1
    if [ "$before" = "$after" ]; then printf 'stayed'; else printf 'fell-back'; fi
}
fresh_slot_reset_guest() {
    local out rc=0
    out=$(timeout "${FRESH_SLOT_RESET_TIMEOUT:-60}" virsh reset "$1" 2>&1) || rc=$?
    case "$rc" in
    0) return 0 ;;
    124) printf 'virsh reset did not return within %ss' "${FRESH_SLOT_RESET_TIMEOUT:-60}" ;;
    *) printf 'virsh reset failed (exit %s): %s' "$rc" "$(printf '%s' "$out" | LC_ALL=C tr -c '[:print:]' ' ' | cut -c1-200)" ;;
    esac
    return 1
}
_fresh_slot_rauc_json() { SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _ssh 'rauc status --output-format=json' 2>/dev/null; }
update_fresh_slot_reset_leg() {
    local bundle="$1" before mark pre status="" route marker why deadline
    info "leg F — reset the guest inside the fresh slot's uncommitted window, then let pithead-boot recover it (#4352, #2352)"
    if [ "${LEG4_PITHEAD_BOOT_PROVED:-0}" != "1" ]; then
        it_skip_leg "reset inside the fresh slot's uncommitted window (#4352)" \
            "leg 4 did not reach a committed, provisioned guest on this run, so no pithead-boot can commit the recovered slot" missing
        return 1
    fi
    status=$(_fresh_slot_rauc_json) && fresh_slot_recovered "$status" || {
        bad "leg F: the guest leg 5 left does not boot a committed slot selected for the next boot, so an install would overwrite the only good slot: $(printf '%s' "${status:-unreadable}" | tr -s '\n' ' ' | cut -c1-400) (#4352)"
        return 1
    }
    _stage_bundle "$bundle" && _ssh "$(_install_cmd /data/update.bundle)" >/dev/null 2>&1 || {
        bad "leg F: the bundle could not be staged and installed into the spare slot (#4352)"
        return 1
    }
    _reboot_wait "$(_boot_spare_cmd)" 300 || {
        bad "leg F: the guest never returned on the freshly installed slot (#4352)"
        return 1
    }
    marker=$(_marker) || marker=""
    [ "$marker" = v2 ] || {
        bad "leg F: expected the v2 bundle in the fresh slot, got marker '${marker:-none}' (#4352)"
        return 1
    }
    before=$(_boot_id) && mark=$(fault_serial_mark "$SERIAL") || {
        bad "leg F: could not read the boot id or the console size before the reset (#4352)"
        return 1
    }
    pre=$(_fresh_slot_rauc_json) && fresh_slot_booted_bad "$pre" || {
        bad "leg F: rauc status did not read the booted fresh slot as bad, so a reset now is not inside the window: $(printf '%s' "${pre:-unreadable}" | tr -s '\n' ' ' | cut -c1-400) (#4352)"
        return 1
    }
    ok "leg F: the fresh slot $(fresh_slot_booted_name "$pre") booted v2 and reads bad before the reset (#4352)"
    why=$(fresh_slot_reset_guest "$VM") || {
        bad "leg F: $why, so no boot was judged (#4352)"
        return 1
    }
    _wait_dhcp_ip 60 || true
    if ! _wait_new_boot "$before" 300 || ! _wait_ssh 300; then
        if why=$(fault_boot_verdict "$SERIAL" "$mark"); then
            bad "leg F: $why — probe: $(_ssh_unreachable_reason "$ip") (not disqualifying) (#4352)"
        elif [ $? -eq 2 ]; then
            bad "leg F: $why (#4352)"
        else
            bad "leg F: BRICKED by a reset inside the fresh slot's window — $why (disqualifying) (#4352, #2352)"
        fi
        return 1
    fi
    route=""
    deadline=$((SECONDS + 120))
    while [ "$SECONDS" -lt "$deadline" ]; do
        status=$(_fresh_slot_rauc_json) && route=$(fresh_slot_reset_route "$pre" "$status") && break
        sleep 5
    done
    if [ "$route" != fell-back ]; then
        bad "leg F: the first complete rauc status after the reset does not name the previous slot as booted (route ${route:-unreadable}), so the reset itself did not fall back: $(printf '%s' "${status:-unreadable}" | tr -s '\n' ' ' | cut -c1-400) (#4352, #2352)"
        return 1
    fi
    ok "leg F: the first boot to answer after the reset is the previous slot $(fresh_slot_booted_name "$status") (#4352, #2352)"
    deadline=$((SECONDS + 1800))
    while [ "$SECONDS" -lt "$deadline" ]; do
        status=$(_fresh_slot_rauc_json) && fresh_slot_recovered "$status" && break
        sleep 15
    done
    if ! fresh_slot_recovered "$status"; then
        bad "leg F: within 30 minutes of the reset pithead-boot did not leave the booted slot good and selected for the next boot: $(printf '%s' "${status:-unreadable}" | tr -s '\n' ' ' | cut -c1-400) (#4352, #2352)"
        return 1
    fi
    route=$(fresh_slot_reset_route "$pre" "$status") || route=unknown
    marker=$(_marker) || marker=""
    if [ "$route" != fell-back ] || [ "$marker" != v2 ]; then
        bad "leg F: the committed slot is not the previous slot on v2 (route $route, marker '${marker:-none}') (#4352, #2352)"
        return 1
    fi
    ok "leg F: pithead-boot committed the previous slot ($marker) and selected it for the next boot, with no harness commit (#4352, #2352)"
    if _wedged_marker_served v2 300; then
        ok "leg F: the dashboard serves the recovered slot's marker to the dashboard login (#4352)"
    else
        bad "leg F: the dashboard did not serve the recovered slot's marker to the dashboard login within 5 minutes (#4352)"
        return 1
    fi
}
