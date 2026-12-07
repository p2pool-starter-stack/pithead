# shellcheck shell=bash

rig_egress_audit_leg() {
    local ea_tbl ea_log ea_wd0 ea_wd1 ea_again
    ea_tbl=$(_ssh "nft list table inet pithead_egress_audit 2>&1" 2>/dev/null | tr -d '\r') || ea_tbl=""
    ea_log=$(_ssh "journalctl -b --no-pager -o cat 2>/dev/null | grep -F 'host egress audit table'" 2>/dev/null | tr -d '\r' | sort -u | tr '\n' '|') || ea_log=""
    info "  rig egress audit journal: ${ea_log:0:300}"
    case "$ea_tbl" in
    *"hook output priority"*'comment "would_drop"'*) ok "the rig boot loaded the log-only host egress audit table (hooked output, would_drop counter)" ;;
    *) bad "no log-only host egress audit table on the rig: ${ea_tbl:0:160}" ;;
    esac
    printf '%s\n' "$ea_tbl" | grep -Eq '(^|[[:space:]])(accept|drop|reject)([[:space:]]|$)' &&
        bad "the rig's audit table carries a terminal verdict" ||
        ok "the rig's audit table drops and accepts nothing"
    case "$ea_log" in
    *"Log-only host egress audit table loaded (inet pithead_egress_audit)"* | *"Host egress audit table already loaded (inet pithead_egress_audit)"*) ok "the rig boot journal names the audit table load" ;;
    *) bad "the rig boot journal never names the audit table load" ;;
    esac
    ea_wd0=$(host_egress_audit_would_drop "$ea_tbl")
    ea_again=$(_ssh "cd /data/pithead && PITHEAD_ENGINE=podman timeout 900 ./pithead local-miner 2>&1" 2>/dev/null | tr -d '\r') || ea_again=""
    info "  second setup pass audit lines: $(printf '%s\n' "$ea_again" | grep -F 'gress audit table' | os_redact_addr | tr '\n' '|' | cut -c1-300)"
    case "$ea_again" in
    *"Host egress audit table already loaded (inet pithead_egress_audit)"*) ok "a second setup pass leaves the live audit table alone (already loaded, counters keep accumulating)" ;;
    *) bad "the second setup pass did not report the audit table already loaded" ;;
    esac
    ea_wd1=$(host_egress_audit_would_drop "$(_ssh "nft list table inet pithead_egress_audit 2>&1" 2>/dev/null | tr -d '\r')")
    case "$ea_wd0:$ea_wd1" in
    *[!0-9:]* | :* | *:) bad "would_drop unreadable across the second setup pass (${ea_wd0:-unreadable} -> ${ea_wd1:-unreadable})" ;;
    *) [ "$ea_wd1" -ge "$ea_wd0" ] && ok "the would_drop counter kept accumulating across the second setup pass ($ea_wd0 -> $ea_wd1)" || bad "the second setup pass reset the would_drop counter ($ea_wd0 -> $ea_wd1)" ;;
    esac
}
