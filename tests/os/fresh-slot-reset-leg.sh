# shellcheck shell=bash disable=SC2154
_fresh_slot_booted() {
    printf '%s' "$1" | jq -es "length == 1 and (.[0] | .boot_primary as \$p | (.booted | type == \"string\" and length > 0) and (.booted as \$b |
        [.slots[] | to_entries[] | select(.value.state == \"booted\" and .value.bootname == \$b)] |
        length == 1 and ($2)))" >/dev/null 2>&1
}
fresh_slot_booted_bad() { _fresh_slot_booted "$1" '.[0].value.boot_status == "bad"'; }
fresh_slot_recovered() { _fresh_slot_booted "$1" '.[0].value.boot_status == "good" and .[0].key == $p'; }
fresh_slot_booted_name() {
    _fresh_slot_booted "$1" '.[0].key | test("\\Arootfs\\.[0-9]+\\z")' || return 1
    printf '%s' "$1" | jq -r '.booted as $b | [.slots[] | to_entries[] | select(.value.state == "booted" and .value.bootname == $b)][0].key'
}
fresh_slot_reset_route() {
    local after
    after=$(fresh_slot_booted_name "$2") || return 1
    if [ "$after" = "$1" ]; then printf 'fell-back'; else printf 'stayed'; fi
}
fresh_slot_status_summary() {
    local name state=unrecognised next
    name=$(fresh_slot_booted_name "$1") || {
        printf 'status unreadable or malformed'
        return 0
    }
    if fresh_slot_booted_bad "$1"; then state=bad; elif _fresh_slot_booted "$1" '.[0].value.boot_status == "good"'; then state=good; fi
    next=$(printf '%s' "$1" | jq -r '.boot_primary | if . == null then "none" elif type == "string" and test("\\Arootfs\\.[0-9]+\\z") then . else "unrecognised" end' 2>/dev/null) || next=unrecognised
    printf 'booted %s reads %s, next boot %s' "$name" "$state" "$next"
}
fresh_slot_unreachable_category() {
    case "$1" in
    'guest VM is not running'*) printf 'vm-not-running' ;;
    'guest now holds a DIFFERENT DHCP lease'*) printf 'lease-changed' ;;
    'guest answers on the network but refuses'*) printf 'ssh-refused' ;;
    'guest sshd is UP and REJECTED'*) printf 'key-rejected' ;;
    *) printf 'no-answer' ;;
    esac
}
_fresh_slot_keep() { (umask 077 && printf '== %s\n%s\n' "$1" "$2" >>"$SERIAL.legF-private"); }
fresh_slot_reset_guest() {
    local out rc=0
    out=$(timeout "${FRESH_SLOT_RESET_TIMEOUT:-60}" virsh reset "$1" 2>&1) || rc=$?
    [ "$rc" != 0 ] || return 0
    _fresh_slot_keep "virsh reset exit $rc" "$out"
    case "$rc" in
    124) printf 'virsh reset did not return within %ss' "${FRESH_SLOT_RESET_TIMEOUT:-60}" ;;
    *) printf 'virsh reset failed (exit %s)' "$rc" ;;
    esac
    return 1
}
_fresh_slot_probe() {
    local out rc=0
    probe_boot="" probe_marker="" probe_status=""
    out=$(SSH_TIMEOUT="$1" _ssh 'cat /proc/sys/kernel/random/boot_id; echo "$(cat /etc/pithead-test-marker)"; rauc status --output-format=json' 2>/dev/null) || rc=$?
    {
        IFS= read -r probe_boot
        IFS= read -r probe_marker
        probe_status=$(cat)
    } <<<"$out" || true
    [[ $probe_boot =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || probe_boot=""
    [[ $probe_marker =~ ^v[0-9]+[a-z]*$ ]] || probe_marker=""
    [ "$rc" = 0 ] && [ -n "$probe_boot" ] && fresh_slot_booted_name "$probe_status" >/dev/null
}
_fresh_slot_left() {
    local left=$((deadline - SECONDS))
    [ "$left" -le "$1" ] || left=$1
    [ "$left" -ge 1 ] || left=1
    printf '%s' "$left"
}
_fresh_slot_observe() {
    local complete=0
    _fresh_slot_probe "$(_fresh_slot_left 20)" || complete=1
    [ -n "$probe_boot" ] && [ "$probe_boot" != "$before" ] || return 1
    [ -n "$boot" ] || boot=$probe_boot
    [ "$probe_boot" = "$boot" ] || return 2
    return "$complete"
}
_fresh_slot_unreached() {
    local why reason category rc=0
    why=$(fault_boot_verdict "$SERIAL" "$mark") || rc=$?
    reason=$(_ssh_unreachable_reason "$ip") || reason=""
    category=$(fresh_slot_unreachable_category "$reason")
    _fresh_slot_keep 'boot verdict' "$why"
    _fresh_slot_keep 'ssh probe' "$reason"
    case "$rc" in
    0) bad "leg F: the console shows a boot after the reset but no new boot answered SSH within 10 minutes (probe: $category, not disqualifying) (#4352)" ;;
    2) bad "leg F: no new boot answered SSH within 10 minutes of the reset, and the console has no proven boundary to judge the boot from (probe: $category) (#4352)" ;;
    *) bad "leg F: BRICKED by a reset inside the fresh slot's window — no GRUB, kernel or login on the console and no new boot on SSH within 10 minutes (probe: $category, disqualifying) (#4352, #2352)" ;;
    esac
}
update_fresh_slot_reset_leg() {
    local bundle="$1" origin before mark boot="" route="" why deadline connect rc=1 committed=0
    local probe_boot="" probe_marker="" probe_status=""
    info "leg F — reset the guest inside the fresh slot's uncommitted window, then let pithead-boot recover it (#4352, #2352)"
    if [ "${LEG4_PITHEAD_BOOT_PROVED:-0}" != "1" ]; then
        it_skip_leg "reset inside the fresh slot's uncommitted window (#4352)" \
            "leg 4 did not reach a committed, provisioned guest on this run, so no pithead-boot can commit the recovered slot" missing
        return 1
    fi
    rm -f "$SERIAL.legF-private"
    (umask 077 && : >"$SERIAL.legF-private")
    _fresh_slot_probe 20 && fresh_slot_recovered "$probe_status" && origin=$(fresh_slot_booted_name "$probe_status") || {
        _fresh_slot_keep 'rauc status before the install' "$probe_status"
        bad "leg F: the guest leg 5 left does not boot a committed slot selected for the next boot, so an install would overwrite the only good slot: $(fresh_slot_status_summary "$probe_status") (#4352)"
        return 1
    }
    STAGE_TIMEOUT=900 STAGE_ERR="$SERIAL.legF-private" _stage_bundle "$bundle" && SSH_TIMEOUT=900 _ssh "$(_install_cmd /data/update.bundle)" >/dev/null 2>&1 || {
        bad "leg F: the bundle could not be staged and installed into the spare slot (#4352)"
        return 1
    }
    SSH_TIMEOUT=60 _reboot_wait "$(_boot_spare_cmd)" 300 || {
        bad "leg F: the guest never returned on the freshly installed slot (#4352)"
        return 1
    }
    deadline=$((SECONDS + 60))
    until _fresh_slot_probe 20 || [ "$SECONDS" -ge "$deadline" ]; do sleep 5; done
    before=$probe_boot
    [ -n "$before" ] && mark=$(fault_serial_mark "$SERIAL") || {
        bad "leg F: could not read the boot id or the console size before the reset (#4352)"
        return 1
    }
    [ "$probe_marker" = v2 ] || {
        bad "leg F: expected the v2 bundle in the fresh slot, got marker '${probe_marker:-none or unrecognised}' (#4352)"
        return 1
    }
    fresh_slot_booted_bad "$probe_status" || {
        _fresh_slot_keep 'rauc status before the reset' "$probe_status"
        bad "leg F: rauc status did not read the booted fresh slot as bad, so a reset now is not inside the window: $(fresh_slot_status_summary "$probe_status") (#4352)"
        return 1
    }
    [ "$(fresh_slot_reset_route "$origin" "$probe_status")" = stayed ] || {
        bad "leg F: the reboot after the install came back on $origin, the slot the guest already ran, so the fresh slot never booted (#4352)"
        return 1
    }
    ok "leg F: the fresh slot $(fresh_slot_booted_name "$probe_status"), the spare of $origin, booted v2 and reads bad before the reset (#4352)"
    deadline=$((SECONDS + 1800))
    connect=$((SECONDS + 600))
    why=$(fresh_slot_reset_guest "$VM") || {
        bad "leg F: $why, so no boot was judged (#4352)"
        return 1
    }
    _wait_dhcp_ip 60 || true
    while [ "$SECONDS" -lt "$connect" ]; do
        rc=0
        _fresh_slot_observe || rc=$?
        [ "$rc" = 1 ] || break
        sleep 5
    done
    if [ -z "$boot" ]; then
        _fresh_slot_unreached
        return 1
    fi
    if [ "$rc" = 2 ]; then
        bad "leg F: the guest rebooted again before the slot of the first boot to answer was read, so the reset did not recover cleanly (#4352, #2352)"
        return 1
    fi
    [ "$rc" != 0 ] || route=$(fresh_slot_reset_route "$origin" "$probe_status") || route=""
    if [ "$route" != fell-back ]; then
        _fresh_slot_keep 'rauc status after the reset' "$probe_status"
        bad "leg F: the first boot to answer after the reset is not $origin, the slot committed before the install (route ${route:-unreadable}), so the reset itself did not fall back: $(fresh_slot_status_summary "$probe_status") (#4352, #2352)"
        return 1
    fi
    ok "leg F: the first boot to answer after the reset is $origin, the slot committed before the install (#4352, #2352)"
    while [ "$SECONDS" -lt "$deadline" ]; do
        rc=0
        _fresh_slot_observe || rc=$?
        [ "$rc" != 2 ] || break
        if [ "$rc" = 0 ] && fresh_slot_recovered "$probe_status" && [ "$SECONDS" -le "$deadline" ]; then
            committed=1
            break
        fi
        sleep 15
    done
    if [ "$rc" = 2 ]; then
        bad "leg F: the guest rebooted again before pithead-boot committed $origin, so the reset did not recover cleanly (#4352, #2352)"
        return 1
    fi
    if [ "$committed" != 1 ]; then
        _fresh_slot_keep 'rauc status at the recovery deadline' "$probe_status"
        bad "leg F: within 30 minutes of the reset pithead-boot did not leave the booted slot good and selected for the next boot: $(fresh_slot_status_summary "$probe_status") (#4352, #2352)"
        return 1
    fi
    route=$(fresh_slot_reset_route "$origin" "$probe_status") || route=unknown
    if [ "$route" != fell-back ] || [ "$probe_marker" != v2 ]; then
        bad "leg F: the committed slot is not $origin on v2 (route $route, marker '${probe_marker:-none or unrecognised}') (#4352, #2352)"
        return 1
    fi
    ok "leg F: pithead-boot committed $origin (v2) and selected it for the next boot within 30 minutes of the reset, with no harness commit (#4352, #2352)"
    if _wedged_marker_served v2 "$(_fresh_slot_left 300)"; then
        ok "leg F: the dashboard serves the recovered slot's marker to the dashboard login (#4352)"
    else
        bad "leg F: the dashboard did not serve the recovered slot's marker to the dashboard login within 5 minutes of the commit and 30 minutes of the reset (#4352)"
        return 1
    fi
}
