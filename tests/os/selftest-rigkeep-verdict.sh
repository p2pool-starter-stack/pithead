#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export OS_RUN_SUITE=1
# shellcheck source=tests/os/phases/rigkeep.sh
source "$HERE/phases/rigkeep.sh"
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
cases=0
pass_case() {
    _rigkeep_verdict "$1" "$2" || fail "rejected a valid pair: $3"
    cases=$((cases + 1))
}
reject_case() {
    ! _rigkeep_verdict "$1" "$2" || fail "accepted an invalid pair: $3"
    cases=$((cases + 1))
}
before='{"role":"rig","worker":"kvm-rig-share","pool":"192.0.2.5:3333","access_token":"0123456789abcdef0123456789abcdef","miner_token":"0123456789abcdef0123456789abcdef","rig_id":"fixture-rig-01","rig_json_id":"fixture-rig-01","containers":"0"}'
after='{"role":"rig","worker":"kvm-rig-share","pool":"192.0.2.5:3333","access_token":"0123456789abcdef0123456789abcdef","miner_token":"0123456789abcdef0123456789abcdef","rig_id":"fixture-rig-01","rig_json_id":"fixture-rig-01","containers":"0"}'
pass_case "$before" "$after" kept-identity
pass_case "$(jq -c '.access_token = "" | .miner_token = ""' <<<"$before")" \
    "$after" token-minted-when-absent
for change in \
    '.access_token = "ffffffffffffffffffffffffffffffff"' \
    '.access_token = ""' \
    '.access_token = "0123"' \
    '.access_token |= ascii_upcase' \
    '.miner_token = "ffffffffffffffffffffffffffffffff"' \
    '.worker = "other"' \
    '.worker = null' \
    '.pool = "192.0.2.9:3333"' \
    '.pool = null' \
    '.role = "pithead"' \
    '.containers = "3"' \
    'del(.access_token)' \
    'del(.miner_token)' \
    'del(.worker)' \
    'del(.pool)'; do
    reject_case "$before" "$(jq -c "$change" <<<"$after")" "after: $change"
done
for change in \
    '.worker = "other"' \
    '.pool = "192.0.2.9:3333"' \
    '.role = "pithead"' \
    'del(.worker)'; do
    reject_case "$(jq -c "$change" <<<"$before")" "$after" "before: $change"
done
pass_case "$(jq -c '.access_token = "" | .miner_token = ""' <<<"$before")" "$before" token-kept-when-absent-before-equal
for invalid in '' 'null' '{}' 'not-json' '['; do
    reject_case "$invalid" "$after" "malformed before: $invalid"
    reject_case "$before" "$invalid" "malformed after: $invalid"
done
reject_case "$before" "$(jq -c '.miner_token = "0123456789abcdef0123456789abcdef0123456789" ' <<<"$after")" miner-token-diverges
reject_case "$(jq -c '.containers = "unreadable"' <<<"$before")" "$after" container-inventory-unreadable-before
reject_case "$before" "$(jq -c '.containers = "unreadable"' <<<"$after")" container-inventory-unreadable-after
pass_case "$(jq -c '.rig_id = "" | .rig_json_id = ""' <<<"$before")" "$after" rig-id-minted-when-absent
pass_case "$(jq -c 'del(.rig_id) | del(.rig_json_id)' <<<"$before")" "$after" rig-id-minted-when-field-absent
reject_case "$before" "$(jq -c '.rig_id = ""' <<<"$after")" rig-id-lost
reject_case "$before" "$(jq -c '.rig_id = "other-rig-02"' <<<"$after")" rig-id-drifted
reject_case "$before" "$(jq -c 'del(.rig_id)' <<<"$after")" rig-id-deleted-after
reject_case "$(jq -c '.rig_id = ""' <<<"$before")" "$(jq -c '.rig_id = ""' <<<"$after")" rig-id-still-absent
reject_case "$(jq -c '.rig_id = 7' <<<"$before")" "$after" rig-id-before-not-string
pass_case "$(jq -c 'del(.rig_json_id) | del(.rig_id)' <<<"$before")" "$after" rig-json-id-minted-when-absent
reject_case "$before" "$(jq -c '.rig_json_id = ""' <<<"$after")" rig-json-id-lost
reject_case "$before" "$(jq -c '.rig_json_id = "other-rig-02"' <<<"$after")" rig-json-id-drifted
reject_case "$before" "$(jq -c 'del(.rig_json_id)' <<<"$after")" rig-json-id-deleted-after
reject_case "$(jq -c '.rig_json_id = "other-rig-02"' <<<"$before")" "$after" rig-json-id-before-mismatch
reject_case "$(jq -c 'del(.rig_id) | del(.rig_json_id)' <<<"$before")" "$(jq -c '.rig_id = "rig-id-after-01" | .rig_json_id = "rig-id-after-02"' <<<"$after")" rig-id-reads-disagree-after
reject_case "$(jq -c '.rig_id = ""' <<<"$before")" "$after" rig-json-id-before-without-rig-id
reject_case "$(jq -c '.worker = ""' <<<"$before")" "$(jq -c '.worker = ""' <<<"$after")" worker-empty-both
reject_case "$(jq -c '.pool = ""' <<<"$before")" "$(jq -c '.pool = ""' <<<"$after")" pool-empty-both
reject_case "$(jq -c '.access_token = "0123"' <<<"$before")" "$after" token-malformed-before
reject_case "$(jq -c '.miner_token = "ffffffffffffffffffffffffffffffff"' <<<"$before")" "$after" miner-token-before-differs
stub_genv=""
stub_journal=1
_ssh() {
    case "$1" in
    *grub-editenv*) printf '%s\n' "$stub_genv" ;;
    "journalctl -b -u pithead-boot --no-pager | grep -q 'booted slot committed'") return "$stub_journal" ;;
    *) return 1 ;;
    esac
}
sleep() { :; }
commit_case() {
    stub_genv="$1"
    stub_journal="$2"
    if [ "$3" = pass ]; then
        _rigkeep_commit_wait 1 >/dev/null || fail "rejected a boot that committed: $4"
    else
        ! _rigkeep_commit_wait 1 >/dev/null || fail "accepted a boot that did not commit: $4"
    fi
    cases=$((cases + 1))
}
commit_case "rauc_slot=A A_OK=1 A_TRY=0" 0 pass committed-this-boot
commit_case "rauc_slot=A A_OK=1 A_TRY=0" 1 reject committed-state-survived-the-preceding-boot
commit_case "rauc_slot=A A_OK=1 A_TRY=1" 0 reject still-trying
commit_case "rauc_slot=A A_OK=0 A_TRY=0" 0 reject not-good
[ "$cases" -ge 30 ] || fail "expected at least 30 cases, ran $cases"
printf 'rigkeep identity verdict self-test: PASS (%d cases)\n' "$cases"
