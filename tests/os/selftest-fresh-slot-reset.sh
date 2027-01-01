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
[ "$(fresh_slot_reset_route rootfs.0 "$fell_back")" = fell-back ] || fail 'a fallback was not read as one'
[ "$(fresh_slot_reset_route rootfs.0 "$(rauc_json B good good rootfs.1)")" = stayed ] || fail 'a stay was not read as one'
fresh_slot_reset_route rootfs.0 'not json' >/dev/null && fail 'an unreadable status gave a route'
printf 'PASS: stayed, fell back and unreadable booted slots are told apart\n'
[ "$(fresh_slot_status_summary "$fresh")" = 'booted rootfs.1 reads bad, next boot none' ] || fail "a summary was wrong: $(fresh_slot_status_summary "$fresh")"
for hostile in "$(rauc_json B good $'bad\r\033[31m' $'rootfs.1\nFORGED')" $'broken\rFORGED\033[31m' "$(rauc_json B good bad '')FORGED" \
    '{"booted":"A","slots":[{"FORGED":{"bootname":"A","state":"booted","boot_status":"good"}}]}'"$fell_back"; do
    summary=$(fresh_slot_status_summary "$hostile")
    ! LC_ALL=C grep -E $'FORGED|[^ -~]' <<<"$summary" || fail 'a summary carried raw status text'
done
printf 'PASS: a status is summarised in validated fields only\n'
SERIAL="$scratch/serial"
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
[ "$out" = 'virsh reset failed (exit 1)' ] || fail "a failed reset was not named, or printed raw output: $out"
grep -q 'domain not found' "$SERIAL.legF-private" || fail 'the raw virsh output was not kept'
[ "$(stat -c %a "$SERIAL.legF-private" 2>/dev/null || stat -f %Lp "$SERIAL.legF-private")" = 600 ] || fail 'the private file is readable by others'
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
# shellcheck source=tests/os/rollback-verdict.sh
source "$HERE/rollback-verdict.sh"
# shellcheck source=tests/os/fault-boot-verdict.sh
source "$HERE/fault-boot-verdict.sh"
# shellcheck source=tests/os/kvm-preflight.sh
source "$HERE/kvm-preflight.sh"
eval "$(sed -n '/^_ssh_unreachable_reason() {/,/^}/p' "$HERE/lib/core.sh")"
eval "$(sed -n '/^dashboard_curl() {/,/^}/p' "$HERE/provision-browser-submit.sh")"
committed=$(rauc_json A good good rootfs.0)
falling=$(rauc_json A bad bad '')
restayed=$(rauc_json B good bad '')
export KEY=synthetic-key-path
VM=guest SSH_ERR="$scratch/ssh-err"
DASH_USER=u DASH_PASS=synthetic-pw ip=192.0.2.10
LEG4_PITHEAD_BOOT_PROVED=1
FAIL=0
export HOST_SCRATCH="$scratch/host"
old=00000000-0000-4000-8000-000000000001
new=00000000-0000-4000-8000-000000000002
newer=00000000-0000-4000-8000-000000000003
info() { :; }
ok() { printf 'ok %s\n' "$*" >>"$scratch/rows"; }
bad() {
    printf 'bad %s\n' "$*" >>"$scratch/rows"
    FAIL=$((FAIL + 1))
}
at() { printf '%s|%s|%s' "$1" "$2" "$3"; }
next_line() {
    local line
    line=$(head -n 1 "$1")
    [ "$(wc -l <"$1")" -le 1 ] || sed -i.bak 1d "$1"
    printf '%s' "$line"
}
_ssh() {
    local line boot marker
    [ "${SSH_TIMEOUT:-5400}" -le 900 ] || printf 'read %s\n' "$1" >>"$scratch/unbounded"
    case "$1" in *boot_id*rauc*) ;; *) return 0 ;; esac
    if [ -n "$commit_after" ] && [ -s "$scratch/resets" ] && [ "$SECONDS" -ge "$(($(cat "$scratch/resets") + commit_after))" ]; then
        line=$(at "$new" v2 "$fell_back")
    else
        line=$(next_line "$scratch/reads")
    fi
    [ "$line" != down ] || return 255
    boot=${line%%|*} line=${line#*|}
    marker=${line%%|*} line=${line#*|}
    printf '%s\n%s\n%s\n' "$boot" "$marker" "$line"
    [ -n "$line" ]
}
_stage_bundle() {
    [ "${STAGE_TIMEOUT:-3600}" -le 900 ] || printf 'bundle copy\n' >>"$scratch/unbounded"
    cat "$1" >"$scratch/staged"
}
_install_cmd() { :; }
_boot_spare_cmd() { :; }
_reboot_wait() { :; }
fresh_slot_reset_guest() {
    printf '%s\n' "$SECONDS" >"$scratch/resets"
    printf '%s' "$console" >>"$SERIAL"
}
_wait_dhcp_ip() { SECONDS=$((SECONDS + dhcp_wait)); }
sleep() { SECONDS=$((SECONDS + ${1%.*} * 5)); }
date() { printf '%s' "$SECONDS"; }
curl() {
    printf '%s\n' "$*" >>"$scratch/argv"
    [ "$1" = --config ] && [ "$(cat "$2")" = "user = \"$DASH_USER:$DASH_PASS\"" ] || return 22
    [ "$served" != down ] && [ "$SECONDS" -ge "$(($(cat "$scratch/resets") + served_after))" ] || return 7
    printf '%s' "$served"
}
cat >"$scratch/bin/virsh" <<'STUB'
#!/bin/sh
case "$1" in
domstate) echo running ;;
domifaddr) echo "vnet0 mac ipv4 $LEASE/24" ;;
esac
STUB
PATH="$scratch/bin:$PATH"
served=v2 served_after=0 dhcp_wait=0 commit_after="" commit_answered="" console=''
eval "_read$(declare -f _fresh_slot_probe)"
_fresh_slot_probe() {
    local read_rc=0
    _read_fresh_slot_probe "$@" || read_rc=$?
    [ -z "$commit_answered" ] || [ "$probe_status" != "$fell_back" ] || SECONDS=$(($(cat "$scratch/resets") + commit_answered))
    return "$read_rc"
}
export LEASE=$ip
run_leg() {
    printf '%s\n' "$@" >"$scratch/reads"
    : >"$scratch/rows"
    : >"$scratch/resets"
    : >"$scratch/staged"
    : >"$scratch/argv"
    : >"$SERIAL"
    printf 'v2' >"$scratch/bundle"
    rc=0
    update_fresh_slot_reset_leg "$scratch/bundle" >"$scratch/printed" 2>&1 || rc=$?
}
red_with() {
    [ "$rc" = 1 ] && [ "$(grep -c '^bad ' "$scratch/rows")" = 1 ] && grep -F "$1" "$scratch/rows" | grep '^bad ' >/dev/null ||
        fail "$2: rc $rc, $(cat "$scratch/rows")"
    printf 'PASS: red when %s\n' "$2"
}
green() {
    [ "$rc" = 0 ] && ! grep '^bad ' "$scratch/rows" >/dev/null && [ "$(grep -c '^ok ' "$scratch/rows")" = 4 ] || fail "$1: rc $rc, $(cat "$scratch/rows")"
    printf 'PASS: green on %s\n' "$1"
}
start=$(at "$old" v2 "$committed")
window=$(at "$old" v2 "$fresh")
run_leg "$start" "$window" "$(at "$new" v2 "$falling")" "$(at "$new" v2 "$fell_back")"
green 'a clean fallback'
grep -q 'os-test-marker' "$scratch/argv" && ! grep -q synthetic-pw "$scratch/argv" || fail "the dashboard login reached curl's arguments: $(cat "$scratch/argv")"
printf 'PASS: the dashboard login stays out of the arguments of curl\n'
run_leg "$(at "$old" v2 "$(rauc_json B good good rootfs.1)")" "$(at "$old" v2 "$(rauc_json A bad good '')")" "$(at "$new" v2 "$(rauc_json B bad bad '')")" "$(at "$new" v2 "$(rauc_json B bad good rootfs.1)")"
green 'a clean fallback from slot A to slot B'
run_leg "$start" "$window" down "$window" "$(at "$new" '' '')" "$(at "$new" v2 "$fell_back")"
green 'a new boot that answers before rauc does, after a silent and an old-boot read'
run_leg "$start" "$(at "$old" v2 "$(rauc_json A bad good rootfs.1)")" "$(at "$new" v2 "$(rauc_json B bad good rootfs.1)")"
red_with 'came back on rootfs.0, the slot the guest already ran' 'the install reboots into the original slot and the reset lands on the other one'
[ ! -s "$scratch/resets" ] || fail 'the guest was reset without a fresh slot'
run_leg "$start" "$window" "$(at "$new" v2 "$restayed")" "$(at "$new" v2 "$fell_back")"
red_with 'the first boot to answer after the reset is not rootfs.0, the slot committed before the install (route stayed)' 'the reset boots the fresh slot again'
run_leg "$start" "$window" "$(at "$new" '' '')" "$(at "$newer" v2 "$fell_back")"
red_with 'rebooted again before the slot of the first boot to answer was read' 'the first boot to answer is gone before its slot is read'
run_leg "$start" "$window" "$(at "$new" v2 "$falling")" "$(at "$newer" v2 "$fell_back")"
red_with 'rebooted again before pithead-boot committed' 'the fallback boot reboots before it commits'
run_leg "$start" "$window" "$(at "$new" '' '')"
red_with 'route unreadable' 'the status after the reset stays unreadable'
run_leg "$start" "$window" "$(at "$new" v2 "$falling")"
red_with 'within 30 minutes of the reset pithead-boot did not leave' 'the fallback slot never commits'
dhcp_wait=60 commit_after=1700
run_leg "$start" "$window" down down down down "$(at "$new" v2 "$falling")"
green 'a commit 1700 seconds after the reset, behind a delayed reconnect'
commit_after=1810
run_leg "$start" "$window" down down down down "$(at "$new" v2 "$falling")"
red_with 'within 30 minutes of the reset pithead-boot did not leave' 'a delayed reconnect pushes the commit past 30 minutes from the reset'
commit_after=1700 served_after=1750
run_leg "$start" "$window" down down down down "$(at "$new" v2 "$falling")"
green 'a dashboard that first serves 1750 seconds after the reset'
served_after=1810
run_leg "$start" "$window" down down down down "$(at "$new" v2 "$falling")"
red_with 'within 5 minutes of the commit and 30 minutes of the reset' 'the commit lands inside 30 minutes of the reset and the dashboard answers only after them'
commit_after="" served_after=500
run_leg "$start" "$window" "$(at "$new" v2 "$fell_back")"
red_with 'within 5 minutes of the commit and 30 minutes of the reset' 'the dashboard answers more than 5 minutes after an early commit'
commit_after=1700 served_after=0 commit_answered=1801
run_leg "$start" "$window" down down down down "$(at "$new" v2 "$falling")"
red_with 'within 30 minutes of the reset pithead-boot did not leave' 'the read that shows the commit returns after 30 minutes'
dhcp_wait=0 commit_after="" commit_answered=""
run_leg "$(at "$old" v2 "$falling")" "$window" "$(at "$new" v2 "$fell_back")"
red_with 'does not boot a committed slot selected for the next boot' 'the current slot is not committed before the install'
[ ! -s "$scratch/staged" ] || fail 'a bundle was staged over the only good slot'
run_leg "$start" "$(at "$old" v2 "$(rauc_json B good good rootfs.1)")" "$(at "$new" v2 "$fell_back")"
red_with 'did not read the booted fresh slot as bad' 'the fresh slot has already committed'
[ ! -s "$scratch/resets" ] || fail 'the guest was reset outside the window'
run_leg "$start" "$(at "$old" v3fault "$fresh")" "$(at "$new" v2 "$fell_back")"
red_with "got marker 'v3fault'" 'the fault bundle stands in for v2'
[ ! -s "$scratch/resets" ] || fail 'the guest was reset with the wrong bundle in the fresh slot'
run_leg "$start" "$window" "$(at "$new" '' "$fell_back")"
red_with "marker 'none or unrecognised'" 'the marker after the reset is unreadable'
served=down
run_leg "$start" "$window" "$(at "$new" v2 "$fell_back")"
red_with 'did not serve the recovered slot' 'the dashboard never answers'
served=v2
no_raw() {
    ! LC_ALL=C grep -hE $'[\r\x1b]|FORGED|synthetic-key-path|192\\.0\\.2\\.' "$scratch/rows" "$scratch/printed" >&2 || fail "$1 reached the job output"
    grep -qE "$2" "$SERIAL.legF-private" || fail "$1 was not kept in the private file"
    printf 'PASS: %s stays in the private file\n' "$1"
}
run_leg "$(at "$old" v2 $'broken\rFORGED\033[31m')"
red_with 'status unreadable or malformed' 'the status before the install is malformed'
no_raw 'a malformed status' FORGED
run_leg "$start" "$window" "$(at "$new" $'v2\rFORGED' $'broken\rFORGED\033[31m')"
red_with 'route unreadable' 'the status after the reset is malformed'
no_raw 'a malformed status after the reset' FORGED
printf 'root@192.0.2.10: Permission denied (publickey)\n' >"$SSH_ERR"
console=$'GNU GRUB\nLinux version 6.12\033[31mFORGED\n'
run_leg "$start" "$window" down
red_with 'no new boot answered SSH within 10 minutes (probe: key-rejected, not disqualifying)' 'sshd rejects the key'
no_raw 'the test key path' synthetic-key-path
LEASE=192.0.2.77
run_leg "$start" "$window" down
red_with 'probe: lease-changed, not disqualifying' 'the lease changes'
no_raw 'a pair of leases' '192\.0\.2\.77, was probing 192\.0\.2\.10'
LEASE=$ip console=$'noise FORGED\n'
run_leg "$start" "$window" down
red_with 'BRICKED by a reset inside' 'nothing boots after the reset'
no_raw 'console text' FORGED
[ ! -e "$scratch/unbounded" ] || fail "leg F left a guest call at its default ceiling: $(cat "$scratch/unbounded")"
printf 'PASS: every guest call in leg F has its own bound\n'
console=''
_update_healthgate_leg_body() { printf 'v3fault' >"$scratch/bundle"; }
phase_update_signing_legs() { printf 'signing\n' >>"$scratch/later"; }
phase_update_wedged_tor_legs() { printf 'tor\n' >>"$scratch/later"; }
cd "$HERE/../.."
printf 'v2' >"$scratch/bundle"
printf '%s\n' "$start" "$window" "$(at "$new" v2 "$fell_back")" >"$scratch/reads"
FAIL=0
phase_update_healthgate_leg "$scratch/bundle"
[ "$FAIL" = 0 ] && [ "$(cat "$scratch/staged")" = v2 ] || fail "leg F staged $(cat "$scratch/staged") after leg 5 rebuilt the bundle"
[ -z "$(ls -A "$HOST_SCRATCH")" ] || fail 'the kept bundle was left behind'
printf 'PASS: leg F installs the v2 bundle kept from before leg 5 rebuilt the file\n'
(
    unset -f sleep
    _ssh() { timeout "${SSH_TIMEOUT:-5400}" tail -f /dev/null; }
    _update_healthgate_leg_body() { bad 'leg 5 stalled'; }
    update_fresh_slot_reset_leg() { bad 'leg F stalled'; }
    : >"$scratch/later"
    started=$SECONDS
    ROLLBACK_EVIDENCE_TIMEOUT=2 phase_update_healthgate_leg "$scratch/bundle" >/dev/null
    [ $((SECONDS - started)) -le 20 ] || fail "a stalled guest held failure collection for $((SECONDS - started))s"
    [ "$(tr '\n' ' ' <"$scratch/later")" = 'signing tor ' ] || fail 'a stalled guest kept the later update legs from running'
) || exit 1
printf 'PASS: failure collection on a stalled guest is bounded and the later legs still run\n'
preserve_migration_bundle() {
    printf 'copied\n' >>"$scratch/copies"
    return 1
}
rollback_evidence() { : >"$1"; }
it_skip_leg() { printf 'skip %s\n' "$1" >>"$scratch/rows"; }
: >"$scratch/copies"
: >"$scratch/rows"
LEG4_PITHEAD_BOOT_PROVED=0
phase_update_healthgate_leg "$scratch/bundle"
[ "$FAIL" = 0 ] && [ ! -s "$scratch/copies" ] && grep '^skip reset inside' "$scratch/rows" >/dev/null || fail "leg F without leg 4 was not a plain skip: $(cat "$scratch/rows")"
LEG4_PITHEAD_BOOT_PROVED=1
phase_update_healthgate_leg "$scratch/bundle"
[ "$FAIL" = 1 ] && grep 'could not be kept before leg 5' "$scratch/rows" >/dev/null || fail 'a failed bundle copy was not red'
printf 'PASS: leg F is skipped without a copy when leg 4 failed, and a failed copy is red when it did not\n'
