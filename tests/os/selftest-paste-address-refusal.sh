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
    *wizard-state*) printf '%s\n%s' "$refused" "$state_code" ;;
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
state_code=200 submit_code=200 handoff_reply='{"error":"not ready"}' handoff_code=404 config_exists=0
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
grep -q '(HTTP 200, stage=unknown, explanation=other)' "$scratch/out" || fail "the failure line was not the fixed fields: $(cat "$scratch/out")"
! grep -qE $'\x1b|FORGED' "$scratch/out" || fail "response text reached the log: $(cat "$scratch/out")"
printf 'PASS: an unrecognised stage and error print as fixed words\n'
diag_case() {
    [ "$(paste_refusal_diag "$2" "$3" 'SUBADDRESS')" = "$1" ] || fail "$4: $(paste_refusal_diag "$2" "$3" 'SUBADDRESS')"
    printf 'PASS: %s\n' "$4"
}
diag_case 'HTTP 200, stage=done, explanation=none' '{"stage":"done","error":""}' 200 'a provisioned wizard prints its done stage'
diag_case 'HTTP 200, stage=setup, explanation=expected' '{"stage":"setup","error":"a SUBADDRESS"}' 200 'an answer that was not kept is told apart from a missing explanation'
diag_case 'HTTP none, stage=unknown, explanation=unreadable' '<html>' 'password=x' 'an unreadable reply prints no response text'
secret=synthetic-pw-7f3a
refused=$(state setup "cannot reach http://operator:$secret@node.invalid:18081" "$sub")
flow_case 1 'a refusal whose error carries URL userinfo'
! grep -qE "$secret|operator|node.invalid" "$scratch/out" || fail "URL userinfo reached the log: $(cat "$scratch/out")"
refused=$good state_code=500
flow_case 1 'an explanation served with a server error'
grep -q 'HTTP 500' "$scratch/out" || fail "the status was not named: $(cat "$scratch/out")"
eval "$(sed -n '/^wizard_state_poll() {/,/^}/p' "$HERE/provision-browser-submit.sh")"
state_code=200
for refused in "{\"password\":\"$secret\"}" "$secret <html>"; do
    flow_case 1 'a wizard state with no config that carries a password'
    grep -q 'http=200 curl=0' "$scratch/out" || fail "the failed read was not named: $(cat "$scratch/out")"
    ! grep -qE "$secret|password" "$scratch/out" || fail "a response prefix reached the log: $(cat "$scratch/out")"
done
printf 'PASS: no failure line prints a credential from a response\n'
