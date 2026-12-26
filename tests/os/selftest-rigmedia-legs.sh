#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE/../.." || exit 1
# shellcheck source=tests/os/rigmedia-update-leg.sh
source "$HERE/rigmedia-update-leg.sh"
# shellcheck source=tests/os/rigmedia-refusal-leg.sh
source "$HERE/rigmedia-refusal-leg.sh"
# shellcheck source=tests/os/rigmedia-fallback-leg.sh
source "$HERE/rigmedia-fallback-leg.sh"
# shellcheck source=tests/os/rigmedia-revoke-leg.sh
source "$HERE/rigmedia-revoke-leg.sh"
# shellcheck source=tests/os/aged-version.sh
source "$HERE/aged-version.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"; [ -z "${SRV_PID:-}" ] || kill "$SRV_PID" 2>/dev/null' EXIT
HOST_SCRATCH="$scratch/host"
cases=0
failures=0
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    failures=$((failures + 1))
}

corrupt_file="$scratch/corrupt.bin"
head -c 10000 /dev/zero >"$corrupt_file"
_rigmedia_refusal_corrupt "$corrupt_file"
byte_at() { dd if="$corrupt_file" bs=1 skip="$1" count=1 2>/dev/null | od -An -tx1 | tr -d ' '; }
cases=$((cases + 1))
[ "$(wc -c <"$corrupt_file" | tr -d ' ')" = 10000 ] || fail "corrupt: the file size changed"
[ "$(byte_at 5000)" = ff ] && [ "$(byte_at 9700)" = ff ] || fail "corrupt: the middle or the signature tail was not clobbered"
[ "$(byte_at 100)" = 00 ] || fail "corrupt: the head was touched"
head -c 100 /dev/zero >"$scratch/tiny.bin" && cases=$((cases + 1))
! _rigmedia_refusal_corrupt "$scratch/tiny.bin" || fail "corrupt: a file too small to hold a signature was accepted"

ok() { printf 'ok: %s\n' "$*" >>"$scratch/rows"; }
bad() { printf 'bad: %s\n' "$*" >>"$scratch/rows"; }
info() { :; }
sleep() {
    [ "$(cat "$scratch/phase" 2>/dev/null)" = 1 ] && [ "${SCEN:-}" != never-back ] && printf '2' >"$scratch/phase"
    return 0
}
date() {
    local n
    n=$(($(cat "$scratch/clock" 2>/dev/null || echo 0) + 400))
    printf '%s' "$n" >"$scratch/clock"
    printf '%s' "$n"
}
it_skip_leg() { printf 'skip: %s | %s | %s\n' "$1" "$2" "$3" >>"$scratch/rows"; }
bundle_build_evidence() { printf '%s\n' "${1-}" >"$scratch/evidence-log"; }
_rigmedia_fail_cleanup() { printf '%s\n' "$1" >>"$scratch/fail-cleanup"; }
_rig_mining_up() { [ "$SCEN" != no-mining ]; }
_serve_update_dir() {
    [ "$SCEN" != serve-fails ] && [ -f "$1/releases-latest.json" ] || return 1
    (exec -a rigmedia-legs-selftest-server tail -f /dev/null) >/dev/null 2>&1 &
    SRV_PID=$!
    printf '%s' "$SRV_PID"
}
_rigmedia_refusal_bundle() {
    [ "$SCEN" != bundle-fails ] || return 1
    head -c 8192 /dev/zero >"$1"
}
_rigmedia_update_snapshot() {
    if [ "$SCEN" = identity-drift ] && [ -f "$scratch/installs" ]; then
        printf '{"role":"rig","rig_json":"aa","access_token":"zz","miner_token":"cc","rig_id":"x"}'
    else
        printf '{"role":"rig","rig_json":"aa","access_token":"bb","miner_token":"cc","rig_id":"x"}'
    fi
}
refusal_msg() {
    case "$1" in
    1) printf 'the downloaded file failed signature verification against this machine'"'"'s release keys' ;;
    2) printf "the bundle is built for 'pithead-other' but this machine is 'pithead-amd64'" ;;
    3 | 4) printf "Refusing a possible downgrade: bundle version '2.0.3', running 2.0.4. Only a clean X.Y.Z" ;;
    5) printf 'already on v2.0.4, nothing to update — the bundle was deleted.' ;;
    6) printf 'this rig already runs v2.0.4 — nothing to install.' ;;
    7) printf 'v2.0.5 is above --max-version v2.0.4 — nothing was installed.' ;;
    esac
}
refusal_ssh() {
    local cmd="$1" stdin n
    case "$cmd" in
    'cat /data/pithead/VERSION') printf '2.0.5\n' ;;
    'cat /etc/pithead-variant') printf 'debug\n' ;;
    "printf 'http://"*) printf '%s\n' "$cmd" >"$scratch/seam" ;;
    'rm -f /data/pithead/os-update-test-base')
        rm -f "$scratch/seam"
        printf 'seam-removed\n' >>"$scratch/restore"
        ;;
    "printf '%s\n' '2.0.5'"*) printf 'restored\n' >>"$scratch/restore" ;;
    'rm -f /data/pithead/rig-update.json') rm -f "$scratch/case-open" ;;
    'bash -s')
        stdin=$(cat)
        case "$stdin" in
        *rig_json*) : ;;
        *)
            n=$(cat "$scratch/installs" 2>/dev/null || echo 0)
            if [ -f "$scratch/case-open" ] && [ "$n" -ge 1 ]; then
                jq -nc --argjson n "$n" --arg r "$(refusal_msg "$n")" --arg scen "$SCEN" '
                    {slot: (if $scen == "slot-moves" and $n == 3 then "A" else "B" end),
                     boot: (if $scen == "rebooted" and $n == 2 then "b2" else "b1" end),
                     marker: "v2",
                     state: (if $scen == "state-pending" and $n == 5 then "pending" else "refused" end),
                     reason: (if $scen == "reason-wrong" and $n == 1 then "no reason" else $r end),
                     staged: (if $scen == "staged" and $n == 4 then 1 else 0 end)}'
            else
                printf '{"slot":"B","boot":"b1","marker":"v2","state":"","reason":"","staged":0}'
            fi
            ;;
        esac
        ;;
    *"rig-update install"*)
        n=$(cat "$scratch/installs" 2>/dev/null || echo 0)
        n=$((n + 1))
        printf '%s' "$n" >"$scratch/installs"
        : >"$scratch/case-open"
        if [ "$SCEN" = silent-console ] && [ "$n" -eq 6 ]; then :; else refusal_msg "$n"; fi
        printf '\n'
        ;;
    *)
        printf 'unexpected ssh: %s\n' "$cmd" >>"$scratch/unexpected"
        return 1
        ;;
    esac
}
fallback_ssh() {
    local cmd="$1" phase
    phase=$(cat "$scratch/phase" 2>/dev/null || echo 0)
    case "$cmd" in
    'cat /data/pithead/VERSION') printf '2.0.5\n' ;;
    "printf 'http://"*) printf '%s\n' "$cmd" >"$scratch/seam" ;;
    'rm -f /data/pithead/os-update-test-base')
        rm -f "$scratch/seam"
        printf 'seam-removed\n' >>"$scratch/restore"
        ;;
    'cat /proc/cmdline')
        case "$phase" in 1) printf 'quiet rauc.slot=B\n' ;; 2 | 3) printf 'quiet rauc.slot=%s\n' "$([ "$SCEN" = back-on-failed ] && echo B || echo A)" ;; *) printf 'quiet rauc.slot=A\n' ;; esac
        ;;
    'cat /etc/pithead-test-marker')
        case "$phase" in 1) printf 'vfail\n' ;; *) printf 'v2\n' ;; esac
        ;;
    "systemctl is-active --quiet xmrig") [ "$SCEN" = miner-active ] ;;
    *"rig-update install"*)
        printf 'rig-update: v2.0.6 is written to the spare slot\n'
        : >"$scratch/installs"
        ;;
    'grub-editenv /boot/efi/grub/grubenv list')
        [ "$SCEN" = failed-slot-not-bad ] && printf 'A_OK=1\nA_TRY=0\nB_OK=1\nB_TRY=0\n' || printf 'A_OK=1\nA_TRY=0\nB_OK=0\nB_TRY=0\n'
        ;;
    *"jq -r '.state"*"rig-update.json"*) [ "$SCEN" = never-rolled-back ] && printf 'pending' || printf 'rolled_back' ;;
    'bash -s')
        cat >/dev/null
        jq -nc --arg slot "$([ "$SCEN" = back-on-failed ] && echo B || echo A)" --arg scen "$SCEN" '
            {slot: $slot, marker: "v2",
             state: (if $scen == "updated-instead" then "updated" else "rolled_back" end),
             from: "2.0.5", to: "2.0.6", reason: "the miner never came up on the updated slot", staged: 0}'
        ;;
    *)
        printf 'unexpected ssh: %s\n' "$cmd" >>"$scratch/unexpected"
        return 1
        ;;
    esac
}
revoke_ssh() {
    local cmd="$1" phase
    phase=$(cat "$scratch/phase" 2>/dev/null || echo 0)
    case "$cmd" in
    *"cap-rc="*)
        [ "$SCEN" != probe-no-answer ] || return 255
        [ "$SCEN" = probe-unreadable ] && printf 'cap-rc=2' && return 0
        [ "$SCEN" = no-release-api ] && printf 'cap-rc=1' || printf 'cap-rc=0'
        ;;
    *"jq -r '.ACCESS_TOKEN"*)
        if [ "$phase" -ge 1 ] && [ "$SCEN" != not-rotated ]; then printf 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'; else printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; fi
        ;;
    *"-X POST"*"/release"*)
        printf '%s' "$([ "$SCEN" = release-refused ] && echo 403 || echo 202)"
        [ "$SCEN" = release-refused ] || printf '1' >"$scratch/phase"
        ;;
    *"Bearer aaaa"*":8081/"* | *"Bearer aaaa"*"8081/1/summary"*)
        if [ "$phase" -ge 1 ] && [ "$SCEN" != old-read-open ]; then printf '401'; else printf '200'; fi
        ;;
    *"Bearer bbbb"*"8081/1/summary"*) [ "$SCEN" = new-read-refused ] && printf '401' || printf '200' ;;
    *"Bearer aaaa"*"8082/status?change_id="*)
        if [ "$phase" -ge 2 ]; then
            [ "$SCEN" = old-control-open ] && printf '200' || printf '401'
        else printf '200'; fi
        ;;
    *"Bearer bbbb"*"8082/status?change_id="*) [ "$SCEN" = new-control-refused ] && printf '401' || printf '200' ;;
    *"rigforge.sh apply"*)
        [ "$SCEN" = repair-fails ] && return 1
        printf '2' >"$scratch/phase"
        ;;
    *)
        printf 'unexpected ssh: %s\n' "$cmd" >>"$scratch/unexpected"
        return 1
        ;;
    esac
}
_ssh() {
    case "$LEG" in
    refusal) refusal_ssh "$*" ;;
    fallback) fallback_ssh "$*" ;;
    revoke) revoke_ssh "$*" ;;
    esac
}
leg_boot_id() { printf 'boot-%s' "$(cat "$scratch/phase" 2>/dev/null || echo 0)"; }
leg_cmdline() { _ssh 'cat /proc/cmdline'; }
_wait_new_boot() {
    [ "$SCEN" != no-reboot ] || return 1
    printf '1' >"$scratch/phase"
}
_reboot_wait() {
    [ "$SCEN" != no-final-reboot ] || return 1
    printf '3' >"$scratch/phase"
}
_rigmedia_fallback_bundle() {
    [ "$SCEN" != build-fails ] || return 1
    printf 'bundle-bytes' >"$scratch/fallback.raucb"
    printf '%s' "$scratch/fallback.raucb"
}
_rigmedia_update_state() { _ssh "jq -r '.state' /data/pithead/rig-update.json"; }
_rigmedia_update_wait_committed() { [ "$SCEN" != never-committed ]; }

wait_back_case() {
    local label=$1 want=$2 rc=0
    CASE_BOOT=$3 CASE_CMDLINE=$4
    _boot_id() { printf '%s' "$CASE_BOOT"; }
    _rigmedia_update_cmdline() { printf '%s' "$CASE_CMDLINE"; }
    rm -f "$scratch/clock"
    _rigmedia_fallback_wait_back A 1000 failed-boot || rc=$?
    cases=$((cases + 1))
    [ "$rc" = "$want" ] || fail "wait_back $label: rc $rc, want $want"
}
while IFS='|' read -r label want boot cmdline; do
    wait_back_case "$label" "$want" "$boot" "$cmdline"
done <<'ROWS'
back-on-old-slot|0|new-boot|quiet rauc.slot=A
same-boot-old-slot|1|failed-boot|quiet rauc.slot=A
new-boot-failed-slot|1|new-boot|quiet rauc.slot=B
boot-unreadable|1||quiet rauc.slot=A
cmdline-without-slot|1|new-boot|quiet
ROWS

run_leg() {
    LEG=$1 SCEN=$2
    _boot_id() { leg_boot_id; }
    _rigmedia_update_cmdline() { leg_cmdline; }
    rm -rf "$scratch/clock" "$scratch/rows" "$scratch/fail-cleanup" "$scratch/restore" "$scratch/seam" "$scratch/unexpected" "$scratch/installs" "$scratch/phase" "$scratch/case-open" "$scratch/evidence-log"
    [ -z "${SRV_PID:-}" ] || kill "$SRV_PID" 2>/dev/null
    SRV_PID=""
    mkdir -p "$HOST_SCRATCH"
    case "$LEG" in
    refusal) rigmedia_refusal_leg "$scratch/target.img" >/dev/null 2>&1 ;;
    fallback) rigmedia_fallback_leg "$scratch/target.img" >/dev/null 2>&1 ;;
    revoke) rigmedia_revoke_leg >/dev/null 2>&1 ;;
    esac
    LEG_RC=$?
    cases=$((cases + 1))
}
rows() { cat "$scratch/rows" 2>/dev/null; }
want_row() {
    cases=$((cases + 1))
    grep -Eq -- "$2" <<<"$(rows)" || fail "$1: no row matching $2 in: $(rows | tr '\n' '|')"
}
want_no_row() {
    cases=$((cases + 1))
    grep -Eq -- "$2" <<<"$(rows)" && fail "$1: unexpected row matching $2"
    return 0
}
want_rc() {
    cases=$((cases + 1))
    [ "$LEG_RC" = "$2" ] || fail "$1: leg returned $LEG_RC, want $2"
}
want_clean() {
    cases=$((cases + 1))
    [ ! -e "$scratch/seam" ] || fail "$1: the seam file was left on the guest"
    if [ -n "${SRV_PID:-}" ] && kill -0 "$SRV_PID" 2>/dev/null; then
        kill "$SRV_PID" 2>/dev/null
        fail "$1: the release server was left running"
    fi
    [ ! -e "$scratch/unexpected" ] || fail "$1: unexpected guest commands: $(tr '\n' '|' <"$scratch/unexpected")"
}
want_cleanup_ran() {
    cases=$((cases + 1)) && [ -s "$scratch/fail-cleanup" ] || fail "$1: the rigmedia failure cleanup did not run"
}
want_aborted() {
    want_rc "$1" 1
    want_row "$1" "$2"
    want_cleanup_ran "$1"
    want_clean "$1"
}
want_no_cleanup() {
    cases=$((cases + 1)) && [ ! -s "$scratch/fail-cleanup" ] || fail "$1: the failure cleanup ran on a leg that did not abort"
}

run_leg refusal pass
want_rc pass 0
want_no_row pass '^bad:'
for name in badsig compatible older-bundle older-release equal-bundle equal-release ceiling; do
    want_row pass "^ok: refusal $name: refused"
done
want_row pass '^ok: after the refusals: role, rig.json'
want_clean pass
want_no_cleanup pass
cases=$((cases + 1))
[ "$(cat "$scratch/installs")" = 7 ] || fail "pass: expected seven install attempts, saw $(cat "$scratch/installs")"
cases=$((cases + 1))
grep -q 'restored' "$scratch/restore" || fail "pass: the running VERSION was not restored"

run_leg refusal slot-moves
want_row slot-moves '^bad: refusal older-bundle did not hold'
want_no_row slot-moves '^ok: refusal older-bundle: refused'
want_row slot-moves '^ok: refusal badsig: refused'

run_leg refusal no-mining
want_row no-mining '^bad: refusal badsig: the rig stopped mining'
want_row no-mining '^bad: refusal ceiling: the rig stopped mining'

run_leg fallback pass
want_rc pass 0
want_no_row pass '^bad:'
want_row pass '^ok: the stick rig booted the spare slot B'
want_row pass '^ok: the spare slot carries the miner-breaking payload'
want_row pass '^ok: the miner is not active on the new slot'
want_row pass '^ok: the bootloader returned the stick rig to slot A'
want_row pass '^ok: rolled_back records from 2.0.5 to 2.0.6'
want_row pass '^ok: the failed slot B is marked bad'
want_row pass '^ok: the next boot stays on slot A'
want_row pass '^ok: the rolled_back verdict survives the reboot'
want_clean pass
want_no_cleanup pass

run_leg fallback build-fails
want_aborted build-fails 'miner-breaking v2.0.6 bundle build failed'
cases=$((cases + 1)) && [ "$(cat "$scratch/evidence-log" 2>/dev/null)" = "$HOST_SCRATCH/rigmedia-fallback-build.log" ] || fail "build-fails: the masked evidence did not read this build's log"
while IFS='|' read -r leg scen want; do
    run_leg "$leg" "$scen"
    want_aborted "$scen" "$want"
done <<'ROWS'
refusal|bundle-fails|could not build the signed refusal bundles
refusal|serve-fails|never answered
fallback|no-final-reboot|never returned from the reboot after the fallback
fallback|no-reboot|never rebooted after rig-update wrote the spare slot
fallback|never-back|never came back on slot A
fallback|serve-fails|never answered
ROWS

run_leg revoke pass
want_rc pass 0
want_no_row pass '^bad:'
want_row pass '^ok: revoke: POST /release with the master token is accepted'
want_row pass '^ok: revoke: the old token gets 401 on the read route and on the control route'
want_row pass '^ok: revoke: the rig keeps mining'
want_no_row pass '^skip:'
want_no_cleanup pass
cases=$((cases + 1))
[ ! -e "$scratch/unexpected" ] || fail "revoke pass: unexpected guest commands: $(tr '\n' '|' <"$scratch/unexpected")"

run_leg revoke no-release-api
want_rc no-release-api 0
want_row no-release-api '^skip: stick rig revoke: POST /release .*\| missing$'
want_no_row no-release-api '^(ok|bad):'

run_leg revoke release-refused
want_row release-refused '^bad: revoke: POST /release was not accepted'
want_no_row release-refused '^ok: revoke: the old token gets 401'

while IFS='|' read -r leg scen want; do
    run_leg "$leg" "$scen"
    want_row "$scen" "$want"
done <<'ROWS'
refusal|rebooted|^bad: refusal compatible did not hold
refusal|state-pending|^bad: refusal equal-bundle did not hold
refusal|reason-wrong|^bad: refusal badsig did not hold
refusal|staged|^bad: refusal older-release did not hold
refusal|silent-console|^bad: refusal equal-release did not hold
refusal|identity-drift|^bad: after the refusals: the rig.s identity drifted
fallback|miner-active|^bad: the miner is active on the miner-breaking slot
fallback|updated-instead|^bad: the rolled_back verdict is not what the contract says
fallback|failed-slot-not-bad|^bad: the failed slot B is not marked bad
fallback|never-rolled-back|^bad: rig-update.json never settled as rolled_back
fallback|never-committed|^bad: slot A lost its commit
fallback|no-mining|^bad: the stick rig is not mining after the fallback
revoke|probe-unreadable|^bad: revoke: could not tell whether this RigForge has POST /release .*cap-rc=2
revoke|probe-no-answer|^bad: revoke: could not tell whether this RigForge has POST /release .*no answer
revoke|old-read-open|^bad: revoke: the release did not revoke the old token
revoke|old-control-open|^bad: revoke: the release did not revoke the old token
revoke|new-read-refused|^bad: revoke: the release did not revoke the old token
revoke|new-control-refused|^bad: revoke: the release did not revoke the old token
revoke|not-rotated|^bad: revoke: the release did not revoke the old token
revoke|repair-fails|^bad: revoke: re-pairing the control path
revoke|no-mining|^bad: revoke: the rig stopped mining after the release
ROWS

if [ "$failures" -ne 0 ]; then
    printf 'rigmedia refusal, fallback and revoke legs self-test: FAIL (%s of %s cases)\n' "$failures" "$cases" >&2
    exit 1
fi
printf 'rigmedia refusal, fallback and revoke legs self-test: PASS (%s cases)\n' "$cases"
