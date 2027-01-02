#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
FAIL=0 VM=guest DISK="$scratch/guest.img" SERIAL="$scratch/serial.log" ip=""
# shellcheck source=tests/os/rig-small-guest-leg.sh
source "$HERE/rig-small-guest-leg.sh"
ok() { rows="ok: $1"; }
bad() {
    FAIL=$((FAIL + 1))
    rows="bad: $1"
}
info() { :; }

unit='rig role: the baked hugepage reservation is released — RigForge sizes the pool'
printf '[pithead] rig role accepted: hugepage pool released to RigForge.\n%s\n' "$unit" >"$SERIAL"
since=$(stat -c %s "$SERIAL")
_ssh() { return 1; }
[ -z "$(_rig_small_guest_unit_line "$since" || true)" ] || fail 'a console line from before the reboot passed as the unit line'
printf '[pithead] rig role accepted: hugepage pool released to RigForge.\r\n' >>"$SERIAL"
[ -z "$(_rig_small_guest_unit_line "$since" || true)" ] || fail 'the wizard line passed as the unit line'
printf '%s\r\n' "$unit" >>"$SERIAL"
[ "$(_rig_small_guest_unit_line "$since")" = "$unit" ] || fail 'the unit line printed after the reboot was not found'

for case in 139:ok 1:ok 890:bad 140:bad 0:bad :bad; do
    _ssh() { printf '%s\r\n' "${case%:*}"; }
    _rig_small_guest_pool_row
    [ "${rows%%:*}" = "${case#*:}" ] || fail "a pool of '${case%:*}' pages read as: $rows"
done
FAIL=0
_wait_ssh() { :; }
_boot_id() { [ -n "$guest_boot" ] && printf "%s" "$guest_boot"; }
guest_boot="boot-a"
_rig_small_guest_same_boot boot-a || fail 'an unchanged boot id was refused'
[ "$FAIL" -eq 0 ] || fail 'an unchanged boot id was counted as a failure'
guest_boot="boot-b"
! _rig_small_guest_same_boot boot-a || fail 'a guest that rebooted during the measurement passed'
guest_boot=""
! _rig_small_guest_same_boot boot-a || fail 'a guest that no longer answers passed'
! _rig_small_guest_same_boot "" || fail 'an unread first boot id passed'
[ "$FAIL" -eq 3 ] || fail "expected 3 failed rows, got $FAIL"

FAIL=0
printf 'main guest console\n' >"$SERIAL"
vm_destroy_or_refuse() { printf '%s\n' "$VM" >>"$scratch/destroyed"; }
cleanup() { rm -rf "$scratch"; }
_rig_small_guest_run() {
    printf 'small guest console\n' >"$SERIAL"
    bad 'a failed row'
}
rig_small_guest_leg image
grep -q 'small guest console' "$SERIAL" || fail 'the small guest console was lost with a failed row'
[ "$SERIAL" = "$scratch/serial.log" ] && [ ! -e "$scratch/serial-small.log" ] || fail 'the main guest state was not restored'
[ "$VM" = guest ] && [ "$DISK" = "$scratch/guest.img" ] || fail 'the main guest was not restored'

: >"$scratch/destroyed"
(
    cleanup() { vm_destroy_or_refuse; }
    _rig_small_guest_run() { exit 143; }
    rig_small_guest_leg image
) || true
[ "$(tr '\n' ' ' <"$scratch/destroyed")" = "guest-small guest " ] ||
    fail "an aborted leg did not remove both guests: $(tr '\n' ' ' <"$scratch/destroyed")"

: >"$scratch/destroyed"
(
    virt-install() { printf 'install\n' >>"$scratch/destroyed"; }
    qemu-img() { :; }
    kvm_preflight() { :; }
    _wait_dhcp_ip() { :; }
    cp() { printf 'copy\n' >>"$scratch/destroyed"; }
    DISK="$scratch/new.img" SERIAL="$scratch/new.log"
    _rig_small_guest_boot image
)
[ "$(tr '\n' ' ' <"$scratch/destroyed")" = "guest copy install " ] ||
    fail "a leftover guest was not removed before its disk was replaced: $(tr '\n' ' ' <"$scratch/destroyed")"
printf 'PASS: the 2 GiB rig leg accepts only the unit line from after the reboot, bounds the pool, fails a changed boot id, keeps the failed console and leaves no guest behind\n'
