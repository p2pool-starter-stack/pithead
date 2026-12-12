#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/fault-fresh-slot-reset-leg.sh
source "$HERE/fault-fresh-slot-reset-leg.sh"
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
rauc_status() {
    printf 'Compatible:  pithead-appliance\nBooted from: rootfs.1 (B)\nActivated:   %s\n\n' "$3"
    printf 'x [rootfs.0] (/dev/disk/by-partlabel/system-a, ext4, inactive)\n\tbootname: A\n\tboot status: %s\n' "$2"
    printf 'o [rootfs.1] (/dev/disk/by-partlabel/system-b, ext4, booted)\n\tbootname: B\n\tboot status: %s\n' "$1"
}
rauc_booted() { rauc_status "$@" | sed "s/^Booted from: .*/Booted from: $4/"; }
committed=$(rauc_status good bad 'rootfs.1 (B)')
fresh_slot_reset_verdict v2 "$committed" >/dev/null || fail 'a committed booted slot was refused'
printf 'PASS: a committed booted slot after the reset passes\n'
fresh_slot_reset_verdict v1 "$(rauc_status good good 'rootfs.0 (A)')" >/dev/null || fail 'a fallback onto the committed slot was refused'
printf 'PASS: a fallback onto the committed slot passes\n'
out=$(fresh_slot_reset_verdict v2 "$(rauc_status bad good 'rootfs.0 (A)')") && fail 'a booted slot still reading bad passed'
case "$out" in *'does not read committed'*) ;; *) fail "the uncommitted refusal does not say so: $out" ;; esac
printf 'PASS: a booted slot still reading bad fails\n'
out=$(fresh_slot_reset_verdict v2 "$(rauc_status good bad 'none')") && fail 'an unresolved primary slot passed'
printf 'PASS: an unresolved Activated slot fails\n'
out=$(fresh_slot_reset_verdict '' "$committed") && fail 'a missing marker passed'
case "$out" in *'no bootable slot'*) ;; *) fail "the missing-marker refusal does not say so: $out" ;; esac
out=$(fresh_slot_reset_verdict v3fault "$committed") && fail 'a foreign marker passed'
printf 'PASS: a missing or foreign slot marker fails\n'
out=$(fresh_slot_reset_verdict v2 'Failed getting primary slot: No bootable slot found') && fail 'the no-bootable-slot warning passed'
printf 'PASS: the no-bootable-slot warning fails\n'
stay_before=$(rauc_booted bad good 'rootfs.1 (B)' 'rootfs.1 (B)')
stay_after=$(rauc_booted bad good 'rootfs.1 (B)' 'rootfs.1 (B)')
back_after=$(rauc_booted good good 'rootfs.0 (A)' 'rootfs.0 (A)')
[ "$(fresh_slot_reset_path "$stay_before" "$stay_after")" = stayed ] || fail 'the same booted slot was not read as stayed'
[ "$(fresh_slot_reset_path "$stay_before" "$back_after")" = fell-back ] || fail 'a different booted slot was not read as a fallback'
fresh_slot_reset_path "$stay_before" 'no slot lines here' >/dev/null && fail 'an unreadable booted slot gave a route'
printf 'PASS: stayed, fell back and unreadable booted slots are told apart\n'
fresh_slot_booted_good "$stay_before" && fail 'an uncommitted booted slot read committed before the reset'
printf 'PASS: an uncommitted booted slot does not read committed\n'
