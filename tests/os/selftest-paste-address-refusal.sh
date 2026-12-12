#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/provision-browser-submit.sh
source "$HERE/provision-browser-submit.sh"
# shellcheck source=tests/os/paste-address-refusal-leg.sh
source "$HERE/paste-address-refusal-leg.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
ok() { printf '%s\n' "$*"; }
bad() { printf '%s\n' "$*"; }
sleep() { :; }
state() {
    jq -nc --arg stage "$1" --arg error "$2" --arg address "$3" '{stage:$stage,error:$error,config:{monero:{wallet_address:$address}}}'
}
verdict_case() {
    local rc=0
    paste_refusal_verdict "$3" "$4" "$5" || rc=$?
    [ "$rc" = "$1" ] || fail "$2: returned $rc, expected $1"
    printf 'PASS: %s\n' "$2"
}
sub='8BBBB'
good=$(state setup "monero.wallet_address is a SUBADDRESS (starts with 8). p2pool cannot pay subaddresses" "$sub")
verdict_case 0 'a refused subaddress with its explanation and retained answer' "$good" "$sub" 'SUBADDRESS (starts with 8)'
verdict_case 1 'a refusal on another stage' "$(state failed "SUBADDRESS (starts with 8)" "$sub")" "$sub" 'SUBADDRESS (starts with 8)'
verdict_case 1 'no explanation yet' "$(state setup "" "$sub")" "$sub" 'SUBADDRESS (starts with 8)'
verdict_case 1 'a different explanation' "$(state setup "node unreachable" "$sub")" "$sub" 'SUBADDRESS (starts with 8)'
verdict_case 1 'an answer that was not retained' "$(state setup "SUBADDRESS (starts with 8)" "4CCCC")" "$sub" 'SUBADDRESS (starts with 8)'
verdict_case 1 'a trimmed answer standing in for the pasted one' "$(state setup "96 chars" "4AAA")" "4AAA " '96 chars'
verdict_case 1 'a null error' '{"stage":"setup","error":null,"config":{"monero":{"wallet_address":"8BBBB"}}}' "$sub" 'SUBADDRESS'

HARNESS_WALLET=4AAAA
ip=192.0.2.1
refused=$good
wizard_state_poll() { WIZ_STATE='{"monero":{"wallet_address":"x"}}'; }
provision_browser_config() { printf '%s' "$1"; }
curl() {
    case "$*" in
    *submit*) printf '%s' "$submit_code" ;;
    *api/handoff*)
        [ "$handoff_reply" != unreadable ] || return 7
        printf '%s' "$handoff_reply"
        ;;
    *wizard-state*) printf '%s' "$refused" ;;
    *) fail "unexpected curl: $*" ;;
    esac
}
_ssh() { [ "$config_exists" = 0 ]; }
date() {
    local tick
    tick=$(cat "$scratch/tick")
    printf '%s\n' "$((tick + 10))" >"$scratch/tick"
    printf '%s\n' "$tick"
}
flow_case() {
    local rc=0
    printf '0\n' >"$scratch/tick"
    provision_paste_refusal "$ip" "$scratch/jar" 'a pasted subaddress' "$sub" 'SUBADDRESS (starts with 8)' >"$scratch/out" 2>&1 || rc=$?
    [ "$rc" = "$1" ] || fail "$2: returned $rc, expected $1: $(cat "$scratch/out")"
    printf 'PASS: %s\n' "$2"
}
submit_code=200 handoff_reply='{}' config_exists=0
flow_case 0 'a refused paste with nothing provisioned'
submit_code=500
flow_case 1 'a submit the wizard did not accept'
submit_code=200 refused=$(state setup "" "$sub")
flow_case 1 'a paste the host never refused'
refused=$good config_exists=1
flow_case 1 'a refusal that still installed a config'
config_exists=0 handoff_reply='{"password":"x"}'
flow_case 1 'a refusal that still published a handoff'
handoff_reply=unreadable
flow_case 1 'a handoff that could not be read'
handoff_reply='{}' submit_code=409
flow_case 1 'a submit that stays in conflict'
