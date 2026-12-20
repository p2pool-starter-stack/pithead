#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1
SERIAL=$(mktemp)
# shellcheck source=tests/os/lib/core.sh
source "$HERE/lib/core.sh"
# shellcheck source=tests/integration/lib/skip-accounting.sh
source "$HERE/../integration/lib/skip-accounting.sh"
# shellcheck source=tests/os/rig-egress-audit-leg.sh
source "$HERE/rig-egress-audit-leg.sh"
TRACE=$(mktemp)
trap 'rm -f "$SERIAL" "$SERIAL.failed" "$TRACE"' EXIT
LINE='Log-only host egress audit table loaded (inet pithead_egress_audit) — outbound flows are counted and logged, none dropped.'
(
    info() { :; }
    ok() { printf 'ok %s\n' "$1" >>"$TRACE"; }
    bad() { printf 'bad %s\n' "$1" >>"$TRACE"; }
    _ssh() {
        case "$1" in
        *is-active*) printf 'active\n' ;;
        *ExecMainStatus*) printf '%s\n' "${EA_STATUS:-0}" ;;
        esac
    }
    : >"$TRACE"
    rig_egress_audit_unit_check "on its first boot"
    grep -q '^bad .*never logged the table load on its first boot' "$TRACE" || exit 1
    printf '[   12.3] %s\n' "$LINE" >>"$SERIAL"
    RIG_EGRESS_AUDIT_CONSOLE_SEEN=0
    : >"$TRACE"
    rig_egress_audit_unit_check "on its first boot"
    grep -q '^ok .*logged the table load on its first boot' "$TRACE" || exit 1
    : >"$TRACE"
    rig_egress_audit_unit_check "after the reboot"
    grep -q '^bad .*never logged the table load after the reboot' "$TRACE" || exit 1
    printf '[    9.1] %s\n' "$LINE" >>"$SERIAL"
    RIG_EGRESS_AUDIT_CONSOLE_SEEN=1
    EA_STATUS=1
    : >"$TRACE"
    rig_egress_audit_unit_check "after the reboot"
    grep -q '^bad .*never logged the table load after the reboot' "$TRACE" || exit 1
    EA_STATUS=0
    RIG_EGRESS_AUDIT_CONSOLE_SEEN=1
    : >"$TRACE"
    rig_egress_audit_unit_check "after the reboot"
    grep -q '^ok .*logged the table load after the reboot' "$TRACE" || exit 1
) || {
    cat "$TRACE"
    exit 1
}
(
    info() { :; }
    ok() { printf 'ok %s\n' "$1" >>"$TRACE"; }
    bad() { printf 'bad %s\n' "$1" >>"$TRACE"; }
    rig_egress_audit_unit_check() { :; }
    _ssh() {
        case "$1" in
        "nft list table"*) printf 'table inet pithead_egress_audit {\n chain output { type filter hook output priority 0; counter packets 3 bytes 9 comment "would_drop"\n }\n}\n' ;;
        *host-egress-audit.sh*) printf '%s\n' "$EA_LOADER" ;;
        *local-miner*) printf 'unexpected second pass\n' ;;
        esac
    }
    IT_SKIPPED_LEGS=0
    IT_SKIPPED_MISSING=0
    EA_LOADER=absent
    : >"$TRACE"
    rig_egress_audit_leg 2>/dev/null
    [ "$IT_SKIPPED_LEGS" = 1 ] || exit 1
    [ "$IT_SKIPPED_MISSING" = 1 ] || exit 1
    ! grep -q 'second setup pass' "$TRACE" || exit 1
    EA_LOADER=""
    : >"$TRACE"
    rig_egress_audit_leg 2>/dev/null
    [ "$IT_SKIPPED_LEGS" = 1 ] || exit 1
    grep -q "^bad could not read whether the rig's RigForge tree carries its egress audit loader" "$TRACE" || exit 1
    EA_LOADER=present
    : >"$TRACE"
    rig_egress_audit_leg 2>/dev/null
    [ "$IT_SKIPPED_LEGS" = 1 ] || exit 1
    grep -q '^bad the second setup pass did not report the audit table already loaded' "$TRACE" || exit 1
) || {
    cat "$TRACE"
    exit 1
}
echo "rig-egress-audit-leg: PASS"
