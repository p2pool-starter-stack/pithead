# shellcheck shell=bash

RIG_EGRESS_AUDIT_LOAD_LINE='Log-only host egress audit table loaded \(inet pithead_egress_audit\)'
RIG_EGRESS_AUDIT_CONSOLE_SEEN=0

rig_egress_audit_unit_check() {
    local when="$1" ea_act ea_st ea_n
    ea_act=$(_ssh "systemctl is-active pithead-egress-audit" 2>/dev/null | tr -d '\r\n') || ea_act=""
    [ "$ea_act" = active ] && ok "the egress audit boot unit is active on the rig $when" ||
        bad "the egress audit boot unit is not active on the rig $when (is-active: ${ea_act:-unreadable})"
    ea_st=$(_ssh "systemctl show pithead-egress-audit -p ExecMainStatus --value" 2>/dev/null | tr -d '\r\n') || ea_st=""
    ea_n=$(grep -acE "$RIG_EGRESS_AUDIT_LOAD_LINE" "$SERIAL" 2>/dev/null) || ea_n=0
    info "  rig egress audit unit $when: ExecMainStatus=${ea_st:-unreadable}, console load lines ${RIG_EGRESS_AUDIT_CONSOLE_SEEN} -> ${ea_n}"
    if [ "$ea_st" = 0 ] && [ "$ea_n" -gt "$RIG_EGRESS_AUDIT_CONSOLE_SEEN" ]; then
        ok "the egress audit boot unit logged the table load $when"
    else
        bad "the egress audit boot unit never logged the table load $when"
    fi
    RIG_EGRESS_AUDIT_CONSOLE_SEEN=$ea_n
}

rig_egress_audit_handle() {
    _ssh "nft -a list table inet pithead_egress_audit 2>/dev/null | head -n 1" 2>/dev/null | tr -d '\r' | sed -n 's/.*# handle \([0-9][0-9]*\).*/\1/p'
}

rig_egress_audit_leg() {
    local ea_tbl ea_h0 ea_h1 ea_wd0 ea_wd1 ea_again ea_loader
    # The rig mines before its first setup pass ends, and that pass may still load the audit table.
    provisioning_settled 900 || {
        bad "the rig's first setup pass did not finish within 900 s, so no audit table reading would be stable ($(provisioning_state))"
        return
    }
    ea_tbl=$(_ssh "nft list table inet pithead_egress_audit 2>&1" 2>/dev/null | tr -d '\r') || ea_tbl=""
    case "$ea_tbl" in
    *"hook output priority"*'comment "would_drop"'*) ok "the rig boot loaded the log-only host egress audit table (hooked output, would_drop counter)" ;;
    *) bad "no log-only host egress audit table on the rig: ${ea_tbl:0:160}" ;;
    esac
    printf '%s\n' "$ea_tbl" | grep -Eq '(^|[[:space:]])(accept|drop|reject)([[:space:]]|$)' &&
        bad "the rig's audit table carries a terminal verdict" ||
        ok "the rig's audit table drops and accepts nothing"
    rig_egress_audit_unit_check "on its first boot"
    ea_loader=$(_ssh "if test -r /data/rigforge/util/host-egress-audit.sh; then echo present; else echo absent; fi" 2>/dev/null | tr -d '\r\n') || ea_loader=""
    case "$ea_loader" in
    present | absent) ;;
    *)
        bad "could not read whether the rig's RigForge tree carries its egress audit loader (${ea_loader:-unreadable})"
        return
        ;;
    esac
    ea_h0=$(rig_egress_audit_handle)
    ea_wd0=$(host_egress_audit_would_drop "$ea_tbl")
    ea_again=$(_ssh "cd /data/pithead && PITHEAD_ENGINE=podman timeout 900 ./pithead local-miner 2>&1" 2>/dev/null | tr -d '\r') || ea_again=""
    info "  second setup pass audit lines: $(printf '%s\n' "$ea_again" | grep -iF 'egress audit table' | os_redact_addr | tr '\n' '|' | cut -c1-300)"
    case "$ea_again" in
    *"The rig is mining: "*) ok "the second setup pass completed" ;;
    *)
        bad "the second setup pass did not complete, so it proves nothing about the audit table"
        return
        ;;
    esac
    case "$ea_loader:$ea_again" in
    present:*"Host egress audit table already loaded (inet pithead_egress_audit)"*) ok "a second setup pass leaves the live audit table alone (already loaded)" ;;
    present:*) bad "the second setup pass did not report the audit table already loaded" ;;
    *) info "  the baked RigForge tree has no egress audit loader (rigforge#910): its setup pass reports nothing about the table" ;;
    esac
    ea_h1=$(rig_egress_audit_handle)
    ea_wd1=$(host_egress_audit_would_drop "$(_ssh "nft list table inet pithead_egress_audit 2>&1" 2>/dev/null | tr -d '\r')")
    [ -n "$ea_h0" ] && [ "$ea_h0" = "$ea_h1" ] &&
        ok "the second setup pass kept the same audit table (handle $ea_h0), so its counters were not reset" ||
        bad "the second setup pass replaced the audit table (handle ${ea_h0:-unreadable} -> ${ea_h1:-unreadable})"
    case "$ea_wd0:$ea_wd1" in
    *[!0-9:]* | :* | *:) bad "would_drop unreadable across the second setup pass (${ea_wd0:-unreadable} -> ${ea_wd1:-unreadable})" ;;
    *) [ "$ea_wd1" -ge "$ea_wd0" ] && ok "would_drop did not go down across the second setup pass ($ea_wd0 -> $ea_wd1)" || bad "the second setup pass reset the would_drop counter ($ea_wd0 -> $ea_wd1)" ;;
    esac
}
