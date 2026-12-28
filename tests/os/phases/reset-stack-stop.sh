#!/usr/bin/env bash
: "${OS_RUN_SUITE:?source via the suite runner}"
_reset_stack_stop_audit() {
    local want=${1:-0} mode=${2:-} rc=0 out removed down checked
    out=$(_ssh 'bash -s' <"$SCRIPT_DIR/shutdown-order-guest.sh" 2>&1) || rc=$?
    case "$rc" in
    0) ok "the previous boot stopped the stack before systemd killed its container scopes" ;;
    2) bad "the previous boot's shutdown could not be judged: $out" ;;
    *) bad "the previous boot did not stop the stack in order: $out" ;;
    esac
    checked=$(_ssh "for _ in \$(seq 1 60); do journalctl -b -o cat --no-pager 2>/dev/null | grep -q 'pithead-overlay-heal: checked' && { echo checked; exit 0; }; sleep 2; done; exit 0" 2>/dev/null)
    removed=""
    [ "$checked" != checked ] || removed=$(_ssh "journalctl -b -o cat --no-pager 2>/dev/null | grep -c 'pithead-overlay-heal: removed'" | tr -cd '0-9')
    if [ "$checked" != checked ]; then
        bad "the boot heal never ran: no completion line in the boot journal"
    elif [ -z "$removed" ]; then
        bad "the boot journal could not be read for overlay heal removals"
    elif [ "$removed" = "$want" ]; then
        ok "the boot heal logged $removed removal(s), as expected"
    else
        bad "the boot heal logged $removed removal(s), expected $want"
    fi
    down=$(_ssh "f=/data/pithead/.reset-down.log; if [ -f \$f ]; then cat \$f; rm -f \$f; fi; true" 2>/dev/null)
    if [ -z "$down" ]; then
        [ "$mode" != config-reset ] || bad "the config-reset left no compose down receipt, so its stack shutdown cannot be judged"
    else
        if grep -Eq 'Stack shutdown failed|compose down failed|replacing mount point' <<<"$down"; then
            bad "the stack shutdown before the reboot failed: $(printf '%s' "$down" | tail -n 3 | tr '\n' ' ')"
        else
            ok "the stack shutdown before the reboot logged no failure"
        fi
    fi
    return 0
}

_reset_reboot_audited() {
    _reboot_wait "$1" "$2" || return 1
    _reset_stack_stop_audit "${3:-0}" "${4:-}"
}

_phase_reset_stack_stop() {
    local out
    info "leg 0b — an empty directory beneath a mounted overlay merged dir must be healed at the next boot"
    if out=$(_ssh 'bash -s plant' <"$SCRIPT_DIR/stack-dirt-guest.sh" 2>&1); then
        ok "$out"
    else
        bad "could not plant the overlay dirt: $out"
        return 1
    fi
    if _reset_reboot_audited reboot 300 1; then
        ok "guest returned after the reboot that must heal the planted dirt"
    else
        bad "guest never returned after the dirt reboot"
        return 1
    fi
    if provisioning_settled 900 && ! provisioning_setup_failed; then
        ok "provisioning finished after the dirt reboot ($(provisioning_state))"
    else
        bad "provisioning never finished after the dirt reboot ($(provisioning_state))"
        return 1
    fi
    if out=$(_ssh 'cd /data/pithead && PITHEAD_ENGINE=podman ./pithead down 2>&1') &&
        ! grep -Eq 'directory not empty|replacing mount point|Stack shutdown failed' <<<"$out"; then
        ok "pithead down succeeded on a machine that carried overlay dirt"
    else
        bad "pithead down failed on a machine that carried overlay dirt: $(printf '%s' "$out" | tail -n 5 | tr '\n' ' ')"
        return 1
    fi
    if out=$(_ssh 'bash -s residue' <"$SCRIPT_DIR/stack-dirt-guest.sh" 2>&1); then
        ok "$out"
    else
        bad "overlay dirt remains after the heal and the stop: $out"
    fi
    if _ssh 'cd /data/pithead && PITHEAD_ENGINE=podman ./pithead up 2>&1' >/dev/null && _reset_slot_good_stack; then
        ok "pithead up restored a healthy stack after the dirt heal"
    else
        bad "pithead up did not restore a healthy stack after the dirt heal"
        return 1
    fi
}
