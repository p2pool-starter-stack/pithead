#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE/../.." || exit 1
# shellcheck source=tests/os/rig-update-channel-check.sh
source "$HERE/rig-update-channel-check.sh"
CHANNEL_CHECK_ATTEMPTS=4
# shellcheck source=tests/os/rigmedia-update-leg.sh
source "$HERE/rigmedia-update-leg.sh"
# shellcheck source=tests/os/aged-version.sh
source "$HERE/aged-version.sh"
guest_version=$(tr -d ' \t\r\n' <VERSION)
guest_aged=$(aged_version "$guest_version")
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cases=0
failures=0
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    failures=$((failures + 1))
}
expect() {
    local label=$1 want=$2 rc=0
    shift 2
    "$@" || rc=$?
    cases=$((cases + 1))
    [ "$rc" = "$want" ] || fail "$label: rc $rc, want $want"
}

before='{"role":"rig","rig_json":"aa","access_token":"bb","miner_token":"cc","rig_id":"kvm-rigmedia-seed"}'
mutate() { jq -c "$1" <<<"$before"; }

expect identity-unchanged 0 rigmedia_update_identity_verdict "$before" "$before"
expect identity-role-drift 1 rigmedia_update_identity_verdict "$before" "$(mutate '.role = "coordinator"')"
expect identity-role-before-not-rig 1 rigmedia_update_identity_verdict "$(mutate '.role = ""')" "$(mutate '.role = ""')"
expect identity-rig-json-drift 1 rigmedia_update_identity_verdict "$before" "$(mutate '.rig_json = "zz"')"
expect identity-rig-json-absent 1 rigmedia_update_identity_verdict "$(mutate '.rig_json = ""')" "$(mutate '.rig_json = ""')"
expect identity-access-token-reminted 1 rigmedia_update_identity_verdict "$before" "$(mutate '.access_token = "new"')"
expect identity-access-token-absent 1 rigmedia_update_identity_verdict "$(mutate '.access_token = ""')" "$(mutate '.access_token = ""')"
expect identity-miner-token-reminted 1 rigmedia_update_identity_verdict "$before" "$(mutate '.miner_token = "new"')"
expect identity-miner-token-absent-after 1 rigmedia_update_identity_verdict "$before" "$(mutate 'del(.miner_token)')"
expect identity-after-empty 1 rigmedia_update_identity_verdict "$before" ""
expect identity-after-garbage 1 rigmedia_update_identity_verdict "$before" "not json"
expect identity-before-missing 1 rigmedia_update_identity_verdict "" "$before"
expect identity-ignores-rig-id 0 rigmedia_update_identity_verdict "$before" "$(mutate '.rig_id = ""')"

expect rig-id-kept 0 rigmedia_update_rig_id_verdict "$before" "$before"
expect rig-id-minted-when-absent 0 rigmedia_update_rig_id_verdict "$(mutate '.rig_id = ""')" "$before"
expect rig-id-minted-when-field-absent 0 rigmedia_update_rig_id_verdict "$(mutate 'del(.rig_id)')" "$before"
expect rig-id-lost 1 rigmedia_update_rig_id_verdict "$before" "$(mutate '.rig_id = ""')"
expect rig-id-deleted-after 1 rigmedia_update_rig_id_verdict "$before" "$(mutate 'del(.rig_id)')"
expect rig-id-drifted 1 rigmedia_update_rig_id_verdict "$before" "$(mutate '.rig_id = "other"')"
expect rig-id-still-absent 1 rigmedia_update_rig_id_verdict "$(mutate '.rig_id = ""')" "$(mutate '.rig_id = ""')"
expect rig-id-not-string-before 1 rigmedia_update_rig_id_verdict "$(mutate '.rig_id = 7')" "$before"
expect rig-id-not-string-after 1 rigmedia_update_rig_id_verdict "$before" "$(mutate '.rig_id = 7')"
expect rig-id-after-garbage 1 rigmedia_update_rig_id_verdict "$before" "{"

expect rig-id-absent 0 rigmedia_update_rig_id_absent "$(mutate '.rig_id = ""')"
expect rig-id-replaced-not-absent 1 rigmedia_update_rig_id_absent "$(mutate '.rig_id = "other"')"
expect rig-id-empty-snapshot-not-absent 1 rigmedia_update_rig_id_absent ""
expect rig-id-garbage-not-absent 1 rigmedia_update_rig_id_absent "{"

mkdir -p "$scratch/src-none" "$scratch/src-mint"
printf 'access_token\n' >"$scratch/src-none/14.sh"
printf 'rig_id\n' >"$scratch/src-none/27-defaults-and-config-validation.sh"
printf 'jq .rig_id rig.json\n' >"$scratch/src-mint/14.sh"
expect rig-id-not-yet 0 rigmedia_update_rig_id_not_yet "$scratch/src-none"
expect rig-id-required-once-minted 1 rigmedia_update_rig_id_not_yet "$scratch/src-mint"
expect rig-id-required-when-source-unreadable 1 rigmedia_update_rig_id_not_yet "$scratch/absent" 2>/dev/null

slot_a='BOOT_IMAGE=/vmlinuz root=/dev/x rauc.slot=A quiet'
slot_b='BOOT_IMAGE=/vmlinuz root=/dev/y rauc.slot=B quiet'
expect slot-flipped-a-to-b 0 rigmedia_update_slot_verdict "$slot_a" "$slot_b"
expect slot-flipped-b-to-a 0 rigmedia_update_slot_verdict "$slot_b" "$slot_a"
expect slot-unchanged 1 rigmedia_update_slot_verdict "$slot_a" "$slot_a"
expect slot-missing-before 1 rigmedia_update_slot_verdict "quiet" "$slot_b"
expect slot-missing-after 1 rigmedia_update_slot_verdict "$slot_a" ""
expect slot-unknown-letter 1 rigmedia_update_slot_verdict "rauc.slot=C" "$slot_b"
expect slot-substring-not-a-slot 1 rigmedia_update_slot_verdict "xrauc.slot=A" "$slot_b"

expect tor-idle 0 rigmedia_update_tor_idle $'pgrep-rc=1\r\n'
expect tor-running 1 rigmedia_update_tor_idle $'1234\npgrep-rc=0\n'
expect tor-unreadable 1 rigmedia_update_tor_idle ""
expect tor-pgrep-error 1 rigmedia_update_tor_idle "pgrep-rc=2"

grub_ok=$'A_OK=1\nA_TRY=0\nB_OK=1\nB_TRY=0\nORDER=B A'
expect committed 0 rigmedia_update_committed "$grub_ok" B
expect committed-other-slot 0 rigmedia_update_committed "$grub_ok" A
expect committed-still-trying 1 rigmedia_update_committed $'B_OK=0\nB_TRY=1' B
expect committed-ok-but-try 1 rigmedia_update_committed $'B_OK=1\nB_TRY=1' B
expect committed-try-zero-not-ok 1 rigmedia_update_committed $'B_OK=0\nB_TRY=0' B
expect committed-prefix-collision 1 rigmedia_update_committed $'XB_OK=1\nXB_TRY=0' B
expect committed-bad-slot 1 rigmedia_update_committed "$grub_ok" ""
expect committed-unreadable 1 rigmedia_update_committed "" B

ok() { printf 'ok: %s\n' "$*" >>"$scratch/rows"; }
bad() { printf 'bad: %s\n' "$*" >>"$scratch/rows"; }
info() { :; }
# shellcheck source=tests/integration/lib/skip-accounting.sh
source "$HERE/../integration/lib/skip-accounting.sh"
it_warn() { printf 'skip: %s\n' "$*" >>"$scratch/rows"; }
sleep() { :; }
bundle_build_evidence() { :; }
_rig_mining_up() { [ "$SCEN" != no-mining ]; }
_boot_id() { printf 'boot-%s' "$(cat "$scratch/boot" 2>/dev/null || echo 0)"; }
_wait_new_boot() { [ "$SCEN" != no-return ]; }
_reboot_wait() {
    [ "$SCEN" != no-second-boot ] || return 1
    [ "$SCEN" != second-boot-leaves-slot ] || printf 'A' >"$scratch/slot"
    [ "$SCEN" != second-boot-worker-garbled ] || printf '{' >"$scratch/guest.1/$worker_rel"
}
_build_bundle() {
    [ "$SCEN" != build-fails ] || return 1
    printf 'bundle-bytes' >"$scratch/bundle.raucb"
    printf '%s' "$scratch/bundle.raucb"
}
_serve_update_dir() {
    [ "$SCEN" != serve-fails ] || return 1
    sleep_pid_file="$scratch/server.pid"
    (exec -a rigmedia-selftest-server tail -f /dev/null) >/dev/null 2>&1 &
    printf '%s' "$!" | tee "$sleep_pid_file"
}
_rigmedia_fail_cleanup() { printf '%s\n' "$1" >>"$scratch/fail-cleanup"; }
slot_now() { cat "$scratch/slot"; }
tor_now() {
    local running=0
    case "$SCEN" in
    tor-running-before-check) [ -f "$scratch/checked" ] || running=1 ;;
    tor-running-after-check) [ -f "$scratch/checked" ] && [ "$(cat "$scratch/phase")" = 0 ] && running=1 ;;
    tor-running-after-update) [ "$(cat "$scratch/phase")" = 1 ] && [ ! -f "$scratch/fetched" ] && running=1 ;;
    tor-running-after-fetch) [ -f "$scratch/fetched" ] && running=1 ;;
    tor-unreadable)
        printf 'ssh-down'
        return 0
        ;;
    esac
    if [ "$running" = 1 ]; then printf '1\npgrep-rc=0'; else printf 'pgrep-rc=1'; fi
}
_ssh() {
    local cmd="$*"
    case "$cmd" in
    'cat /data/pithead/VERSION') [ "$SCEN" = version-unreadable ] || printf '%s\n' "$guest_version" ;;
    "printf 'http://"*) printf '%s\n' "$cmd" >"$scratch/seam" ;;
    "printf '%s\n' '$guest_aged'"*) printf '%s' "$guest_aged" >"$scratch/version" ;;
    "printf '%s\n' '$guest_version'"*)
        printf '%s' "$guest_version" >"$scratch/version"
        printf 'restored\n' >>"$scratch/restore"
        ;;
    'rm -f /data/pithead/os-update-test-base')
        rm -f "$scratch/seam"
        printf 'seam-removed\n' >>"$scratch/restore"
        ;;
    RIG_ID=*)
        [ "$SCEN" = seed-fails ] && return 1
        printf '%s\n' "$cmd" >"$scratch/seeded"
        ;;
    'bash -s') sed "s#\([=< ]\)/data/#\1$scratch/guest.$(cat "$scratch/phase")/#g" | bash -s ;;
    'cat /proc/cmdline') printf 'BOOT_IMAGE=/vmlinuz rauc.slot=%s quiet\n' "$(slot_now)" ;;
    'pgrep -x tor'*) tor_now ;;
    *"rig-update check"*"os-update-test-base"*) : ;;
    'rm -f /data/pithead/os-update-test-base &&'*"rig-update check"*)
        : >"$scratch/fetched"
        printf 'x\n' >>"$scratch/fetches"
        case "$SCEN" in
        fetch-fails) printf 'rig-update: the release channel could not be read\n' ;;
        fetch-refused-always) printf 'the update channel answered HTTP 403 — nothing was changed\n' ;;
        fetch-refused-once)
            if [ "$(wc -l <"$scratch/fetches")" -eq 1 ]; then
                printf 'the update channel answered HTTP 429 — nothing was changed\n'
            else
                printf 'rig-update: running v%s, release channel offers v%s (1 bytes)\n' "$guest_version" "$guest_version"
            fi
            ;;
        *) printf 'rig-update: running v%s, release channel offers v%s (1 bytes)\n' "$guest_version" "$guest_version" ;;
        esac
        ;;
    *"rig-update check"*)
        : >"$scratch/checked"
        printf 'rig-update: running v%s, release channel offers v%s (12 bytes) — nothing installed.\n' "$guest_aged" "$guest_version"
        ;;
    *"rig-update install"*)
        [ "$SCEN" = slot-unchanged ] || printf 'B' >"$scratch/slot"
        printf '1' >"$scratch/phase"
        ;;
    'cat /etc/pithead-test-marker') [ "$SCEN" = marker-old ] && printf 'v1\n' || printf 'v2\n' ;;
    *"rig-update.json"*) [ "$SCEN" = never-updated ] && printf 'pending' || printf 'updated' ;;
    'grub-editenv /boot/efi/grub/grubenv list') [ "$SCEN" = never-committed ] && printf 'B_OK=0\nB_TRY=1\n' || printf 'A_OK=1\nA_TRY=0\nB_OK=1\nB_TRY=0\n' ;;
    "ls /data/pithead/data/os-update/pithead-os-"*)
        [ "$SCEN" = ls-unreachable ] && return 255
        [ "$SCEN" = bundle-left ] && printf 'ls-rc=0' || printf 'ls-rc=2'
        ;;
    *)
        printf 'unexpected ssh: %s\n' "$cmd" >>"$scratch/unexpected"
        return 1
        ;;
    esac
}

worker_rel=rigforge/data/worker/xmrig/build/config.json
guest_seed() {
    local d=$1
    rm -rf "$d"
    mkdir -p "$d/pithead" "$d/${worker_rel%/*}"
    printf 'rig\n' >"$d/pithead/machine-role"
    printf '{"access_token":"bb"}\n' >"$d/pithead/rig.json"
    printf '{"ACCESS_TOKEN":"cc"}\n' >"$d/rigforge/config.json"
    printf '{"pools":[{"rig-id":"%s"}]}\n' "$RIGMEDIA_UPDATE_SEED_ID" >"$d/$worker_rel"
}
run_leg() {
    SCEN=$1
    rm -rf "$scratch/rows" "$scratch/fetched" "$scratch/fail-cleanup" "$scratch/restore" "$scratch/seam" "$scratch/checked" "$scratch/unexpected" "$scratch/server.pid" "$scratch/fetches"
    printf 'A' >"$scratch/slot"
    printf '0' >"$scratch/phase"
    IT_SKIPPED_BY_DESIGN=0 IT_SKIPPED_MISSING=0
    guest_seed "$scratch/guest.0"
    guest_seed "$scratch/guest.1"
    local after="$scratch/guest.1"
    case "$SCEN" in
    identity-drift) printf '{"ACCESS_TOKEN":"other"}\n' >"$after/rigforge/config.json" ;;
    rig-id-lost) printf '{"pools":[{}]}\n' >"$after/$worker_rel" ;;
    rig-id-replaced) printf '{"pools":[{"rig-id":"other"}]}\n' >"$after/$worker_rel" ;;
    worker-garbled) printf '{' >"$after/$worker_rel" ;;
    worker-empty) : >"$after/$worker_rel" ;;
    worker-no-pool) printf '{"pools":[]}\n' >"$after/$worker_rel" ;;
    worker-missing) rm "$after/$worker_rel" ;;
    esac
    rigmedia_update_leg "$scratch/target.img" >/dev/null 2>"$scratch/stderr"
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
want_clean() {
    cases=$((cases + 1))
    [ ! -e "$scratch/seam" ] || fail "$1: the seam file was left on the guest"
    [ "$(cat "$scratch/version" 2>/dev/null)" = "$guest_version" ] || fail "$1: the aged VERSION was not restored"
    if [ -f "$scratch/server.pid" ] && kill -0 "$(cat "$scratch/server.pid")" 2>/dev/null; then
        kill "$(cat "$scratch/server.pid")" 2>/dev/null
        fail "$1: the release server was left running"
    fi
    [ ! -e "$scratch/unexpected" ] || fail "$1: unexpected guest commands: $(tr '\n' '|' <"$scratch/unexpected")"
}

run_leg pass
[ "$LEG_RC" = 0 ] || fail "pass: leg returned $LEG_RC"
want_no_row pass '^bad:'
want_row pass '^ok: rig-update wrote the idle slot'
want_row pass '^ok: the stick rig self-committed slot B'
want_row pass '^ok: no Tor runs after the update'
want_row pass '^ok: after the update: role, rig.json'
want_row pass '^ok: second boot: the miner rig-id is kept'
want_row pass '^ok: Tor stopped after the fetch'
want_clean pass
[ ! -e "$scratch/fail-cleanup" ] || fail "pass: the failure cleanup ran on a green leg"

run_leg slot-unchanged
[ "$LEG_RC" = 1 ] || fail "slot-unchanged: leg returned $LEG_RC, want 1"
want_row slot-unchanged '^bad: the stick rig did not boot the other slot'
want_no_row slot-unchanged '^ok: the stick rig self-committed'
want_clean slot-unchanged
[ -s "$scratch/fail-cleanup" ] || fail "slot-unchanged: the rigmedia failure cleanup did not run"

run_leg version-unreadable
[ "$LEG_RC" = 1 ] || fail "version-unreadable: leg returned $LEG_RC, want 1"
want_row version-unreadable 'could not read the stick rig.s running VERSION'
[ -s "$scratch/fail-cleanup" ] || fail "version-unreadable: the rigmedia failure cleanup did not run"

run_leg tor-running-before-check
want_row tor-before '^bad: Tor was running before the check'

run_leg tor-unreadable
want_row tor-unreadable '^bad: Tor was running before the check'
want_row tor-unreadable '^bad: Tor was running after the update'

run_leg tor-running-after-update
want_row tor-after-update '^bad: Tor was running after the update'
want_no_row tor-after-update '^bad: Tor (kept running|was running after the check)'

run_leg tor-running-after-fetch
want_row tor-after-fetch '^bad: Tor kept running after the fetch'

run_leg fetch-fails
want_row fetch-fails '^bad: the Tor check did not report the channel'

run_leg fetch-refused-once
want_no_row fetch-refused-once '^bad:'
want_row fetch-refused-once '^ok: rig-update check on the stick reads the real release channel over Tor'
cases=$((cases + 1))
grep -q 'the channel refused 1 attempt(s) before answering' "$scratch/stderr" || fail "fetch-refused-once: the refusal count was not recorded"

run_leg fetch-refused-always
want_row fetch-refused-always '^bad: the external release channel refused all 4 Tor attempts'
want_no_row fetch-refused-always '^ok: rig-update check on the stick reads the real release channel'
cases=$((cases + 1))
[ "$(wc -l <"$scratch/fetches")" -eq 4 ] || fail "fetch-refused-always: the check did not stop at 4 attempts"

run_leg marker-old
want_row marker-old '^bad: expected marker v2 on the new slot'

run_leg second-boot-leaves-slot
want_row second-boot-leaves-slot '^bad: the second boot left slot B'

run_leg ls-unreachable
want_row ls-unreachable '^bad: a staged bundle survived'

run_leg tor-running-after-check
want_row tor-running '^bad: Tor was running after the check'

run_leg identity-drift
want_row identity-drift '^bad: after the update: the rig.s identity drifted'
want_row identity-drift '^ok: after the update: the miner rig-id is kept'

rigmedia_update_rig_id_not_yet() { return 0; }
run_leg rig-id-lost
want_row rig-id-lost '^skip: skipped leg after the update: the miner rig-id is kept: expected-not-yet until pithead#4014'
want_row rig-id-lost '^skip: skipped leg second boot: the miner rig-id is kept'
want_no_row rig-id-lost '^bad:'
want_row rig-id-lost '^ok: after the update: role, rig.json'
cases=$((cases + 1))
[ "$IT_SKIPPED_BY_DESIGN/$IT_SKIPPED_MISSING" = 2/0 ] || fail "rig-id-lost: by-design/missing skips $IT_SKIPPED_BY_DESIGN/$IT_SKIPPED_MISSING, want 2/0"

run_leg rig-id-replaced
want_row rig-id-replaced '^bad: after the update: the miner rig-id was lost, changed or unreadable'
want_row rig-id-replaced '^bad: second boot: the miner rig-id was lost, changed or unreadable'
want_no_row rig-id-replaced '^skip:'

for scen in worker-garbled worker-empty worker-no-pool worker-missing; do
    run_leg "$scen"
    for at in 'after the update' 'second boot'; do
        want_row "$scen" "^bad: $at: the rig.s identity drifted"
        want_row "$scen" "^bad: $at: the miner rig-id was lost, changed or unreadable"
    done
    want_no_row "$scen" '^skip:'
done

run_leg second-boot-worker-garbled
want_row second-boot-worker-garbled '^ok: after the update: the miner rig-id is kept'
want_row second-boot-worker-garbled '^bad: second boot: the miner rig-id was lost, changed or unreadable'
want_no_row second-boot-worker-garbled '^skip:'

rigmedia_update_rig_id_not_yet() { return 1; }
run_leg rig-id-lost
want_row rig-id-lost '^bad: after the update: the miner rig-id was lost, changed or unreadable'
want_row rig-id-lost '^bad: second boot: the miner rig-id was lost, changed or unreadable'
source "$HERE/rigmedia-update-verdict.sh"

run_leg no-mining
want_row no-mining '^bad: the stick rig stopped mining on the new slot'

run_leg never-updated
want_row never-updated '^bad: rig-update.json never settled as updated'

run_leg never-committed
want_row never-committed '^bad: the stick rig never self-committed slot B'

run_leg bundle-left
want_row bundle-left '^bad: a staged bundle survived'

run_leg no-return
[ "$LEG_RC" = 1 ] || fail "no-return: leg returned $LEG_RC, want 1"
want_row no-return '^bad: rigmedia update leg: the stick rig never returned'
want_clean no-return
[ "$(cat "$scratch/fail-cleanup" 2>/dev/null)" = "$scratch/target.img" ] || fail "no-return: the rigmedia failure cleanup did not run on the target disk"

run_leg no-second-boot
[ "$LEG_RC" = 1 ] || fail "no-second-boot: leg returned $LEG_RC, want 1"
want_row no-second-boot '^bad: rigmedia update leg: the stick rig never returned from the second boot'
want_clean no-second-boot

run_leg serve-fails
[ "$LEG_RC" = 1 ] || fail "serve-fails: leg returned $LEG_RC, want 1"
want_row serve-fails 'never answered'
want_clean serve-fails
[ -s "$scratch/fail-cleanup" ] || fail "serve-fails: the rigmedia failure cleanup did not run"

run_leg build-fails
[ "$LEG_RC" = 1 ] || fail "build-fails: leg returned $LEG_RC, want 1"
want_row build-fails 'bundle build failed'
[ -s "$scratch/fail-cleanup" ] || fail "build-fails: the rigmedia failure cleanup did not run"

run_leg seed-fails
[ "$LEG_RC" = 1 ] || fail "seed-fails: leg returned $LEG_RC, want 1"
want_row seed-fails 'could not seed a rig-id'
want_clean seed-fails

if [ "$failures" -ne 0 ]; then
    printf 'rigmedia update leg self-test: FAIL (%s of %s cases)\n' "$failures" "$cases" >&2
    exit 1
fi
printf 'rigmedia update leg self-test: PASS (%s cases)\n' "$cases"
