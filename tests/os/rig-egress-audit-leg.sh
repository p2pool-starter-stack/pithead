# shellcheck shell=bash

rig_egress_audit_unit_check() {
    local when="$1" ea_act ea_log
    ea_act=$(_ssh "systemctl is-active pithead-egress-audit" 2>/dev/null | tr -d '\r\n') || ea_act=""
    [ "$ea_act" = active ] && ok "the egress audit boot unit is active on the rig $when" ||
        bad "the egress audit boot unit is not active on the rig $when (is-active: ${ea_act:-unreadable})"
    ea_log=$(_ssh "journalctl -b -t pithead-egress-audit + -u pithead-egress-audit --no-pager -o cat 2>/dev/null | grep -iF 'egress audit table'" 2>/dev/null | tr -d '\r' | sort -u | tr '\n' '|') || ea_log=""
    info "  rig egress audit unit journal $when: ${ea_log:0:300}"
    [ -n "$ea_log" ] || info "  rig egress audit unit diagnostics $when: $(_ssh "systemctl show pithead-egress-audit -p ExecMainStatus -p ExecMainStartTimestamp -p StandardOutput; journalctl -b -u pithead-egress-audit -t pithead-egress-audit --no-pager -o short-precise 2>&1 | tail -n 6; journalctl --disk-usage 2>&1; journalctl -b --no-pager -n 2 -o short-precise 2>&1" 2>/dev/null | os_redact_addr | tr '\n' '|' | cut -c1-900)"
    case "$ea_log" in
    *"Log-only host egress audit table loaded (inet pithead_egress_audit)"*) ok "the egress audit boot unit's journal names the table load $when" ;;
    *) bad "the egress audit boot unit's journal never names the table load $when" ;;
    esac
}

rig_egress_audit_handle() {
    _ssh "nft -a list table inet pithead_egress_audit 2>/dev/null | head -n 1" 2>/dev/null | tr -d '\r' | sed -n 's/.*# handle \([0-9][0-9]*\).*/\1/p'
}

rig_egress_audit_leg() {
    local ea_tbl ea_h0 ea_h1 ea_wd0 ea_wd1 ea_again
    ea_tbl=$(_ssh "nft list table inet pithead_egress_audit 2>&1" 2>/dev/null | tr -d '\r') || ea_tbl=""
    case "$ea_tbl" in
    *"hook output priority"*'comment "would_drop"'*) ok "the rig boot loaded the log-only host egress audit table (hooked output, would_drop counter)" ;;
    *) bad "no log-only host egress audit table on the rig: ${ea_tbl:0:160}" ;;
    esac
    printf '%s\n' "$ea_tbl" | grep -Eq '(^|[[:space:]])(accept|drop|reject)([[:space:]]|$)' &&
        bad "the rig's audit table carries a terminal verdict" ||
        ok "the rig's audit table drops and accepts nothing"
    rig_egress_audit_unit_check "on its first boot"
    ea_h0=$(rig_egress_audit_handle)
    ea_wd0=$(host_egress_audit_would_drop "$ea_tbl")
    ea_again=$(_ssh "cd /data/pithead && PITHEAD_ENGINE=podman timeout 900 ./pithead local-miner 2>&1" 2>/dev/null | tr -d '\r') || ea_again=""
    info "  second setup pass audit lines: $(printf '%s\n' "$ea_again" | grep -iF 'egress audit table' | os_redact_addr | tr '\n' '|' | cut -c1-300)"
    case "$ea_again" in
    *"Host egress audit table already loaded (inet pithead_egress_audit)"*) ok "a second setup pass leaves the live audit table alone (already loaded)" ;;
    *) bad "the second setup pass did not report the audit table already loaded" ;;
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
