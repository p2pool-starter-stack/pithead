#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/fresh-slot-reset-leg.sh
source "$HERE/fresh-slot-reset-leg.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
rauc_json() {
    jq -nc --arg booted "$1" --arg a "$2" --arg b "$3" --arg primary "$4" '{
        compatible: "pithead-appliance", booted: $booted,
        boot_primary: (if $primary == "" then null else $primary end),
        slots: [
            {"rootfs.0": {bootname: "A", state: (if $booted == "A" then "booted" else "inactive" end), boot_status: $a}},
            {"rootfs.1": {bootname: "B", state: (if $booted == "B" then "booted" else "inactive" end), boot_status: $b}}
        ]}'
}
fresh=$(rauc_json B good bad '')
fresh_slot_booted_bad "$fresh" || fail 'a booted fresh slot reading bad was not seen'
fresh_slot_booted_bad "$(rauc_json B good good rootfs.1)" && fail 'a committed fresh slot read bad'
fresh_slot_booted_bad "$(rauc_json B bad good rootfs.1)" && fail 'the other slot reading bad stood in for the booted one'
fresh_slot_booted_bad '{"booted":"B"}' && fail 'a status with no slots read bad'
fresh_slot_booted_bad "${fresh:0:60}" && fail 'a truncated status read bad'
fresh_slot_booted_bad '' && fail 'an empty status read bad'
fresh_slot_booted_bad 'Booted from: rootfs.1 (B)' && fail 'a text status with only the booted line read bad'
fresh_slot_booted_bad "$(rauc_json '' good bad '')" && fail 'a status naming no booted slot read bad'
printf 'PASS: only a complete status that names the booted fresh slot as bad opens the window\n'
fell_back=$(rauc_json A good bad rootfs.0)
fresh_slot_recovered "$fell_back" || fail 'a fallback slot committed and primary was refused'
fresh_slot_recovered "$(rauc_json B good good rootfs.1)" || fail 'a fresh slot committed and primary was refused'
fresh_slot_recovered "$(rauc_json A bad bad '')" && fail 'the both-bad no-primary state the harness used to repair passed'
fresh_slot_recovered "$(rauc_json A good bad rootfs.1)" && fail 'a good booted slot that is not selected for the next boot passed'
fresh_slot_recovered "$(rauc_json A bad good rootfs.1)" && fail 'a booted slot reading bad passed'
fresh_slot_recovered "${fell_back:0:80}" && fail 'a truncated status passed'
printf 'PASS: recovery needs the booted slot good and selected for the next boot\n'
[ "$(fresh_slot_reset_route "$fresh" "$fell_back")" = fell-back ] || fail 'a fallback was not read as one'
[ "$(fresh_slot_reset_route "$fresh" "$(rauc_json B good good rootfs.1)")" = stayed ] || fail 'a stay was not read as one'
fresh_slot_reset_route "$fresh" 'not json' >/dev/null && fail 'an unreadable status gave a route'
printf 'PASS: stayed, fell back and unreadable booted slots are told apart\n'
mkdir "$scratch/bin"
printf '#!/bin/sh\nexec sleep 5\n' >"$scratch/bin/virsh"
chmod +x "$scratch/bin/virsh"
rc=0
out=$(PATH="$scratch/bin:$PATH" FRESH_SLOT_RESET_TIMEOUT=1 fresh_slot_reset_guest guest) || rc=$?
[ "$rc" = 1 ] || fail "a stalled virsh reset returned $rc"
case "$out" in *'did not return within 1s'*) ;; *) fail "a stalled reset was not named: $out" ;; esac
printf 'PASS: a stalled virsh reset is bounded and reported\n'
printf '#!/bin/sh\necho "error: domain not found" >&2\nexit 1\n' >"$scratch/bin/virsh"
rc=0
out=$(PATH="$scratch/bin:$PATH" fresh_slot_reset_guest guest) || rc=$?
[ "$rc" = 1 ] || fail "a failed virsh reset returned $rc"
case "$out" in *'exit 1'*'domain not found'*) ;; *) fail "a failed reset was not named: $out" ;; esac
printf '#!/bin/sh\nexit 0\n' >"$scratch/bin/virsh"
PATH="$scratch/bin:$PATH" fresh_slot_reset_guest guest || fail 'a returning virsh reset was refused'
printf 'PASS: a failed reset is named and a returning one passes\n'
