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

OS_RUN_SUITE=1
# shellcheck source=tests/os/phases/update-wedged-tor-legs.sh
source "$HERE/phases/update-wedged-tor-legs.sh"
# shellcheck source=tests/os/phases/update-healthgate-leg.sh
source "$HERE/phases/update-healthgate-leg.sh"
# shellcheck source=tests/os/migration-same-version-fallback.sh
source "$HERE/migration-same-version-fallback.sh"
committed=$(rauc_json A good good rootfs.0)
falling=$(rauc_json A bad bad '')
restayed=$(rauc_json B good bad '')
SERIAL="$scratch/serial"
VM=guest
DASH_USER=u DASH_PASS=p ip=guest
LEG4_PITHEAD_BOOT_PROVED=1
FAIL=0
export HOST_SCRATCH="$scratch/host"
info() { :; }
ok() { printf 'ok %s\n' "$*" >>"$scratch/rows"; }
bad() {
    printf 'bad %s\n' "$*" >>"$scratch/rows"
    FAIL=$((FAIL + 1))
}
next_line() {
    local line
    line=$(head -n 1 "$1")
    [ "$(wc -l <"$1")" -le 1 ] || sed -i.bak 1d "$1"
    printf '%s' "$line"
}
_fresh_slot_rauc_json() { next_line "$scratch/status" | grep .; }
_marker() { next_line "$scratch/markers"; }
_stage_bundle() { cat "$1" >"$scratch/staged"; }
_ssh() { :; }
_install_cmd() { :; }
_boot_spare_cmd() { :; }
_reboot_wait() { :; }
_boot_id() { printf 'boot-1'; }
fault_serial_mark() { printf '0'; }
fresh_slot_reset_guest() { printf 'reset\n' >>"$scratch/resets"; }
_wait_dhcp_ip() { :; }
_wait_new_boot() { :; }
_wait_ssh() { :; }
sleep() { SECONDS=$((SECONDS + 600)); }
date() { printf '%s' "$SECONDS"; }
curl() {
    [ "$served" != down ] || return 7
    printf '%s' "$served"
}
run_leg() {
    printf '%s\n' "$1" >"$scratch/markers"
    served=$2
    shift 2
    printf '%s\n' "$@" >"$scratch/status"
    : >"$scratch/rows"
    : >"$scratch/resets"
    printf 'v2' >"$scratch/bundle"
    rc=0
    update_fresh_slot_reset_leg "$scratch/bundle" || rc=$?
}
red_with() {
    [ "$rc" = 1 ] && [ "$(grep -c '^bad ' "$scratch/rows")" = 1 ] && grep -F "$1" "$scratch/rows" | grep '^bad ' >/dev/null ||
        fail "$2: rc $rc, $(cat "$scratch/rows")"
}
run_leg v2 v2 "$committed" "$fresh" "$falling" "$fell_back"
[ "$rc" = 0 ] && ! grep '^bad ' "$scratch/rows" >/dev/null || fail "a clean fallback was refused: $(cat "$scratch/rows")"
run_leg v2 v2 "$committed" "$fresh" "$restayed" "$restayed" "$fell_back"
red_with 'does not name the previous slot as booted (route stayed)' 'a reset that booted the fresh slot again and fell back later passed'
run_leg v2 v2 "$committed" "$fresh" ''
red_with 'route unreadable' 'an unreadable status after the reset gave a route'
run_leg v3fault v2 "$committed" "$fresh" "$fell_back"
red_with "got marker 'v3fault'" 'the fault bundle stood in for v2'
[ ! -s "$scratch/resets" ] || fail 'the guest was reset with the wrong bundle in the fresh slot'
run_leg $'v2\n' down "$committed" "$fresh" "$fell_back"
red_with "marker 'none'" 'an unreadable marker after the reset passed'
run_leg v2 down "$committed" "$fresh" "$fell_back"
red_with 'did not serve the recovered slot' 'a dashboard that never answered passed'
printf 'PASS: the leg fails on a later fallback, the wrong bundle, an unreadable marker and a silent dashboard\n'
_update_healthgate_leg_body() { printf 'v3fault' >"$scratch/bundle"; }
phase_update_signing_legs() { :; }
phase_update_wedged_tor_legs() { :; }
rollback_evidence() { :; }
printf 'v2' >"$scratch/bundle"
printf '%s\n' "$committed" "$fresh" "$fell_back" >"$scratch/status"
printf 'v2\n' >"$scratch/markers"
served=v2 FAIL=0
phase_update_healthgate_leg "$scratch/bundle"
[ "$FAIL" = 0 ] && [ "$(cat "$scratch/staged")" = v2 ] || fail "leg F staged $(cat "$scratch/staged") after leg 5 rebuilt the bundle"
[ -z "$(ls -A "$HOST_SCRATCH")" ] || fail 'the kept bundle was left behind'
printf 'PASS: leg F installs the v2 bundle kept from before leg 5 rebuilt the file\n'
