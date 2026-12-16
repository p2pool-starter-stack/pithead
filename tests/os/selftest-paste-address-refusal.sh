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
        printf '%s\n%s' "$handoff_reply" "$handoff_code"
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
submit_code=200 handoff_reply='{"error":"not ready"}' handoff_code=404 config_exists=0
flow_case 0 'a refused paste with nothing provisioned'
submit_code=500
flow_case 1 'a submit the wizard did not accept'
submit_code=200 refused=$(state setup "" "$sub")
flow_case 1 'a paste the host never refused'
refused=$good config_exists=1
flow_case 1 'a refusal that still installed a config'
config_exists=0 handoff_reply='{"password":"x"}' handoff_code=200
flow_case 1 'a refusal that still published a handoff'
handoff_reply='{"error":"unauthenticated"}' handoff_code=401
flow_case 1 'an unauthenticated handoff read'
handoff_reply='{"error":"internal"}' handoff_code=500
flow_case 1 'a handoff read that hit a server error'
handoff_reply='{"error":"not re' handoff_code=404
flow_case 1 'a malformed not-ready body'
handoff_reply='{"error":"not ready","password":"x"}' handoff_code=404
flow_case 1 'a not-ready body carrying credentials'
handoff_reply='' handoff_code=''
flow_case 1 'a handoff read with no status'
handoff_reply=unreadable
flow_case 1 'a handoff that could not be read'
handoff_reply='{"error":"not ready"}' handoff_code=404 submit_code=409
flow_case 1 'a submit that stays in conflict'
submit_code=200 refused=$(jq -nc --arg address "$sub" '{stage:"setup\nFORGED: injected",error:"line one\nFORGED: line two\r\u001b[31m",config:{monero:{wallet_address:$address}}}')
flow_case 1 'a refusal with a multiline stage and error'
[ "$(grep -c '' "$scratch/out")" = 1 ] || fail "a multiline stage or error produced more than one log line: $(cat "$scratch/out")"
grep -q 'stage=unknown error=line one FORGED: line two' "$scratch/out" || fail "the stage was not fixed or the error not flattened: $(cat "$scratch/out")"
! grep -q $'\x1b' "$scratch/out" || fail 'a terminal control reached the log'
printf 'PASS: an unrecognised stage prints as unknown and the error prints as one bounded line\n'
long=$(jq -nc --arg e "$(printf 'x%.0s' $(seq 400))" '{stage:"setup",error:$e}')
[ "$(paste_refusal_diag "$long" | wc -c)" -le 190 ] || fail 'a long error was not bounded'
printf 'PASS: a long error is bounded\n'
case "$(paste_refusal_diag '{"stage":"done","error":""}')" in 'stage=done error='*) ;; *) false ;; esac || fail 'a provisioned stage was hidden as unknown'
printf 'PASS: a provisioned wizard prints its done stage\n'
