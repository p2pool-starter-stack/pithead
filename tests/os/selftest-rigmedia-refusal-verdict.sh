#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE/../.." || exit 1
# shellcheck source=tests/os/rigmedia-refusal-verdict.sh
source "$HERE/rigmedia-refusal-verdict.sh"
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

want='failed signature verification'
before='{"slot":"B","boot":"b1","marker":"v2","state":"","reason":"","staged":0}'
after='{"slot":"B","boot":"b1","marker":"v2","state":"refused","reason":"the downloaded file failed signature verification against this machine'"'"'s release keys","staged":0,"out":"rig-update: the downloaded file failed signature verification"}'
mutate() { jq -c "$1" <<<"$after"; }

expect refusal-holds 0 rigmedia_refusal_verdict "$want" "$before" "$after"
expect refusal-state-pending 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.state = "pending"')"
expect refusal-state-missing 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.state = ""')"
expect refusal-state-updated 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.state = "updated"')"
expect refusal-reason-other 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.reason = "a different refusal"')"
expect refusal-reason-empty 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.reason = ""')"
expect refusal-console-silent 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.out = ""')"
expect refusal-console-other 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.out = "rig-update: something else"')"
expect refusal-slot-moved 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.slot = "A"')"
expect refusal-rebooted 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.boot = "b2"')"
expect refusal-marker-changed 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.marker = "v1"')"
expect refusal-bundle-staged 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate '.staged = 1')"
expect refusal-staged-unreadable 1 rigmedia_refusal_verdict "$want" "$before" "$(mutate 'del(.staged)')"
expect refusal-before-no-slot 1 rigmedia_refusal_verdict "$want" "$(jq -c '.slot = ""' <<<"$before")" "$after"
expect refusal-before-no-boot 1 rigmedia_refusal_verdict "$want" "$(jq -c '.boot = ""' <<<"$before")" "$(mutate '.boot = ""')"
expect refusal-before-no-marker 1 rigmedia_refusal_verdict "$want" "$(jq -c '.marker = ""' <<<"$before")" "$(mutate '.marker = ""')"
expect refusal-after-garbage 1 rigmedia_refusal_verdict "$want" "$before" "not json"
expect refusal-before-garbage 1 rigmedia_refusal_verdict "$want" "" "$after"
expect refusal-no-expectation 1 rigmedia_refusal_verdict "" "$before" "$after"

expect bump-patch 0 test "$(rigmedia_bump_version 2.0.5)" = 2.0.6
expect bump-carries-no-minor 0 test "$(rigmedia_bump_version 2.0.9)" = 2.0.10
expect bump-leading-zero 0 test "$(rigmedia_bump_version 2.0.09)" = 2.0.10
expect bump-prerelease 1 rigmedia_bump_version 2.0.5-prep
expect bump-empty 1 rigmedia_bump_version ""
expect bump-two-parts 1 rigmedia_bump_version 2.0

grub_bad=$'A_OK=1\nA_TRY=0\nB_OK=0\nB_TRY=0\nORDER=A B'
expect slot-bad 0 rigmedia_slot_bad "$grub_bad" B
expect slot-good-is-not-bad 1 rigmedia_slot_bad "$grub_bad" A
expect slot-still-trying 1 rigmedia_slot_bad $'B_OK=0\nB_TRY=2' B
expect slot-unknown 1 rigmedia_slot_bad "$grub_bad" C
expect slot-env-unreadable 1 rigmedia_slot_bad "" B
expect slot-prefix-collision 1 rigmedia_slot_bad $'XB_OK=0\nXB_TRY=0' B

fb='{"slot":"A","marker":"v2","state":"rolled_back","from":"2.0.5","to":"2.0.6","reason":"the miner never came up on the updated slot — the bootloader fell back","staged":0}'
fbm() { jq -c "$1" <<<"$fb"; }
expect fallback-holds 0 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$fb"
expect fallback-updated-instead 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.state = "updated"')"
expect fallback-still-pending 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.state = "pending"')"
expect fallback-refused-instead 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.state = "refused"')"
expect fallback-wrong-target 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.to = "2.0.7"')"
expect fallback-wrong-origin 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.from = "2.0.4"')"
expect fallback-no-reason 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.reason = ""')"
expect fallback-on-failed-slot 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.slot = "B"')"
expect fallback-new-marker 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.marker = "vfail"')"
expect fallback-staged 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "$(fbm '.staged = 2')"
expect fallback-from-equals-to 1 rigmedia_fallback_verdict A v2 2.0.6 2.0.6 "$(fbm '.from = "2.0.6"')"
expect fallback-no-slot 1 rigmedia_fallback_verdict "" v2 2.0.5 2.0.6 "$fb"
expect fallback-no-marker 1 rigmedia_fallback_verdict A "" 2.0.5 2.0.6 "$(fbm '.marker = ""')"
expect fallback-garbage 1 rigmedia_fallback_verdict A v2 2.0.5 2.0.6 "{"

rv='{"old_read":"401","old_control":"401","new_read":"200","new_control":"200","rotated":true,"remove":{"status":"removed","release":"released","revoked":true,"records":0}}'
rvm() { jq -c "$1" <<<"$rv"; }
expect revoke-holds 0 rigmedia_revoke_verdict "$rv"
expect revoke-old-read-open 1 rigmedia_revoke_verdict "$(rvm '.old_read = "200"')"
expect revoke-old-control-open 1 rigmedia_revoke_verdict "$(rvm '.old_control = "200"')"
expect revoke-old-control-closed 1 rigmedia_revoke_verdict "$(rvm '.old_control = "000"')"
expect revoke-old-read-forbidden 1 rigmedia_revoke_verdict "$(rvm '.old_read = "403"')"
expect revoke-new-token-refused 1 rigmedia_revoke_verdict "$(rvm '.new_read = "401"')"
expect revoke-new-control-404 0 rigmedia_revoke_verdict "$(rvm '.new_control = "404"')"
expect revoke-new-control-refused 1 rigmedia_revoke_verdict "$(rvm '.new_control = "401"')"
expect revoke-new-control-closed 1 rigmedia_revoke_verdict "$(rvm '.new_control = "000"')"
expect revoke-new-control-missing 1 rigmedia_revoke_verdict "$(rvm 'del(.new_control)')"
expect revoke-not-rotated 1 rigmedia_revoke_verdict "$(rvm '.rotated = false')"
expect revoke-not-removed 1 rigmedia_revoke_verdict "$(rvm 'del(.remove)')"
expect revoke-not-released 1 rigmedia_revoke_verdict "$(rvm '.remove = {status: "removed-not-revoked", release: "not-attempted", revoked: false, records: 0}')"
expect revoke-record-kept 1 rigmedia_revoke_verdict "$(rvm '.remove.records = 1')"
expect revoke-empty 1 rigmedia_revoke_verdict ""
expect revoke-garbage 1 rigmedia_revoke_verdict "x"

if [ "$failures" -ne 0 ]; then
    printf 'rigmedia refusal verdict self-test: FAIL (%s of %s cases)\n' "$failures" "$cases" >&2
    exit 1
fi
printf 'rigmedia refusal verdict self-test: PASS (%s cases)\n' "$cases"
