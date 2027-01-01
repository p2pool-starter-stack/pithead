#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1
SERIAL=$(mktemp)
# shellcheck source=tests/os/lib/core.sh
source "$HERE/lib/core.sh"
# shellcheck source=tests/os/host-egress-audit-boot-verdict.sh
source "$HERE/host-egress-audit-boot-verdict.sh"
# shellcheck source=tests/os/provisioning-settled.sh
source "$HERE/provisioning-settled.sh"
# shellcheck source=tests/os/rig-egress-audit-leg.sh
source "$HERE/rig-egress-audit-leg.sh"
TRACE=$(mktemp)
trap 'rm -f "$SERIAL" "$SERIAL.failed" "$TRACE" "$TRACE.pass" "$TRACE.polled" "$TRACE.first"' EXIT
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
        *pithead-firstboot.service*)
            if [ -e "$TRACE.polled" ]; then
                : >"$TRACE.first"
                printf 'inactive\ninactive\nyes\nno\n'
            else
                : >"$TRACE.polled"
                printf 'activating\ninactive\nyes\nno\n'
            fi
            ;;
        "nft -a list table"*)
            if [ -e "$TRACE.pass" ]; then h=$EA_HANDLE; elif [ -e "$TRACE.first" ]; then h=16; else h=15; fi
            printf 'table inet pithead_egress_audit { # handle %s\n' "$h"
            ;;
        "nft list table"*)
            if [ -e "$TRACE.pass" ] && [ "$EA_DROPS" = gone ]; then return 1; fi
            printf 'table inet pithead_egress_audit {\n chain output { type filter hook output priority 0; counter packets %s bytes 9 comment "would_drop"\n }\n}\n' "$(if [ -e "$TRACE.pass" ]; then echo "$EA_DROPS"; else echo 3; fi)"
            ;;
        *host-egress-audit.sh*) printf '%s\n' "$EA_LOADER" ;;
        *local-miner*)
            : >"$TRACE.pass"
            printf '%s\n' "$EA_PASS"
            ;;
        esac
    }
    PROVISIONING_POLL_S=0
    MINING='The rig is mining: rig -> pool.'
    LOADED='Host egress audit table already loaded (inet pithead_egress_audit) — unchanged.'
    run() {
        EA_LOADER=$1 EA_PASS=$2 EA_HANDLE=${3:-16} EA_DROPS=${4:-3}
        : >"$TRACE"
        rm -f "$TRACE.pass" "$TRACE.polled" "$TRACE.first"
        rig_egress_audit_leg
    }
    run absent "$MINING"
    grep -q '^ok the second setup pass kept the same audit table' "$TRACE" || exit 1
    ! grep -Eq '^bad |already loaded' "$TRACE" || exit 1
    run absent ""
    grep -q '^bad the second setup pass did not complete' "$TRACE" || exit 1
    ! grep -q '^ok .*second setup pass' "$TRACE" || exit 1
    run absent "$MINING" 17
    grep -q '^bad the second setup pass replaced the audit table' "$TRACE" || exit 1
    run absent "$MINING" 16 1
    grep -q '^bad the second setup pass reset the would_drop counter' "$TRACE" || exit 1
    run absent "$MINING" 16 gone
    grep -q '^bad would_drop unreadable' "$TRACE" || exit 1
    run "" "$MINING"
    grep -q "^bad could not read whether the rig's RigForge tree carries its egress audit loader" "$TRACE" || exit 1
    ! grep -q 'second setup pass' "$TRACE" || exit 1
    run present "$MINING"
    grep -q '^bad the second setup pass did not report the audit table already loaded' "$TRACE" || exit 1
    run present "$LOADED
$MINING"
    grep -q '^ok a second setup pass leaves the live audit table alone' "$TRACE" || exit 1
    ! grep -q '^bad ' "$TRACE" || exit 1
    provisioning_settled() { return 1; }
    run present "$LOADED
$MINING"
    grep -q "^bad the rig's first setup pass did not finish" "$TRACE" || exit 1
    ! grep -Eq '^ok |second setup pass (kept|replaced)' "$TRACE" || exit 1
) || {
    cat "$TRACE"
    exit 1
}
echo "rig-egress-audit-leg: PASS"
