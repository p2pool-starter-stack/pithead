# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"

_phase_provision_offline_serial() { tail -c +"$(($1 + 1))" "$SERIAL" 2>/dev/null; }

_phase_provision_offline_boot() {
    local mac before from waits=0 boots journal genv="" deadline names="" up=0
    info "offline boot leg — a start with no route to the registry recovers by itself (#5032)"
    mac=$(virsh domiflist "$VM" 2>/dev/null | awk 'NR > 2 && $5 { print $5; exit }')
    before=$(_boot_id) && [ -n "$mac" ] || {
        bad "offline boot: could not read the guest's boot id and interface"
        return 1
    }
    from=$(wc -c <"$SERIAL")
    virsh domif-setlink "$VM" "$mac" down >/dev/null 2>&1 && virsh reset "$VM" >/dev/null 2>&1 || {
        virsh domif-setlink "$VM" "$mac" up >/dev/null 2>&1
        bad "offline boot: could not take the guest's link down and reset it"
        return 1
    }
    deadline=$(($(date +%s) + 900))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        waits=$(_phase_provision_offline_serial "$from" | grep -ac 'pithead-boot: waiting for the network')
        [ "$waits" -ge 3 ] && break
        sleep 10
    done
    boots=$(_phase_provision_offline_serial "$from" | grep -ac 'Welcome to .*Debian')
    virsh domif-setlink "$VM" "$mac" up >/dev/null 2>&1 || {
        bad "offline boot: could not restore the guest's link"
        return 1
    }
    if [ "$waits" -ge 3 ]; then
        ok "offline boot: the console says it is waiting for the network, and keeps retrying ($waits tries)"
    else
        bad "offline boot: the console reported the network wait $waits time(s), want 3 or more"
    fi
    _wait_new_boot "$before" 300 && _wait_dhcp_ip 120 || {
        bad "offline boot: the guest never answered again after its link was restored"
        return 1
    }
    deadline=$(($(date +%s) + 1200))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        genv=$(_ssh "grub-editenv /boot/efi/grub/grubenv list" 2>/dev/null | tr '\n' ' ')
        _provision_reboot_gate_committed "$genv" && break
        sleep 10
    done
    names=$(_ssh "podman ps --format '{{.Names}}'" 2>/dev/null | tr '\n' ' ')
    case "$names" in *dashboard*caddy* | *caddy*dashboard*) up=1 ;; esac
    if _provision_reboot_gate_committed "$genv" && [ "$up" = 1 ]; then
        ok "offline boot: the stack came up and the slot committed by itself once the network returned"
    else
        bad "offline boot: the stack did not recover by itself — grubenv: ${genv:-unreadable}; running: ${names:-none}"
        return 1
    fi
    journal=$(_ssh "journalctl -b -u pithead-boot.service --no-pager -o cat") || journal=""
    case "$journal" in
    *"slot left uncommitted"* | *"rebooting now"* | *"NOT a bad slot"*)
        bad "offline boot: the network wait was counted as a failed start"
        ;;
    *"waiting for the network"*)
        ok "offline boot: the journal says it waited for the network, with no failed start counted"
        ;;
    *) bad "offline boot: the journal never said it was waiting for the network" ;;
    esac
    if [ "$boots" = 1 ] && _ssh "test ! -e /data/pithead/.boot-gate-failures"; then
        ok "offline boot: one boot, no restart, and the failure counter is untouched"
    else
        bad "offline boot: expected one boot and no failure counter (boots seen: $boots)"
    fi
}
