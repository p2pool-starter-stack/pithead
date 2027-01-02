#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE/../.." || exit 1
# shellcheck source=tests/os/rigmedia-revoke-leg.sh
source "$HERE/rigmedia-revoke-leg.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export RIG="$scratch/rig"
export TMPDIR="$scratch/tmp"
mkdir -p "$TMPDIR"
ip=10.0.0.9
cases=0
failures=0
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    failures=$((failures + 1))
}

mkdir -p "$scratch/bin"
cat >"$scratch/bin/ip" <<'EOS'
#!/usr/bin/env bash
case "$*" in
"-o addr show") printf '1: lo    inet 127.0.0.1/8 scope host lo\n' ;;
esac
EOS
cat >"$scratch/bin/curl" <<'EOS'
#!/usr/bin/env bash
out="" url="" auth="" method=GET
while [ $# -gt 0 ]; do
    case "$1" in
    -o) out="$2"; shift 2 ;;
    -X) method="$2"; shift 2 ;;
    -H) printf 'token-in-argv\n' >>"$RIG/argv"; auth="$2"; shift 2 ;;
    --config) auth=$(cat); shift 2 ;;
    -m | --data | --max-time | --max-filesize | --resolve | -w) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
    esac
done
[[ "$auth" =~ Bearer\ ([0-9a-f]+) ]] && tok="${BASH_REMATCH[1]}"
printf '%s %s\n' "$method" "$url" >>"$RIG/calls"
released=0
[ ! -e "$RIG/released" ] || released=1
code=200 body='{}'
case "$url" in
*:8081/1/summary)
    if [ "$released" = 1 ]; then
        if [[ "$tok" == a* ]]; then [ "$SCEN" = old-read-open ] || code=401
        else [ "$SCEN" != new-read-refused ] || code=401; fi
    fi ;;
*:8082/release)
    code=202 body='{"change_id":"0123456789abcdef"}'
    [ "$SCEN" != release-refused ] || code=403
    [ "$code" != 202 ] || touch "$RIG/released" ;;
*:8082/update/status | *:8082/status) code=404 ;;
*:8082/status\?change_id=0000000000000000)
    if [ "$released" = 1 ] && [ ! -e "$RIG/repaired" ]; then
        code=000
    elif [ "$released" = 1 ] && [[ "$tok" == a* ]]; then
        [ "$SCEN" = old-control-open ] || code=401
    elif [ "$released" = 1 ]; then
        [ "$SCEN" != new-control-refused ] || code=401
    fi ;;
*) code=000 ;;
esac
[ -z "$out" ] || printf '%s' "$body" >"$out"
printf '%s' "$code"
[ "$code" != 000 ] || exit 7
EOS
chmod +x "$scratch/bin/ip" "$scratch/bin/curl"
PATH="$scratch/bin:$PATH"

ok() { printf 'ok: %s\n' "$*" >>"$scratch/rows"; }
bad() { printf 'bad: %s\n' "$*" >>"$scratch/rows"; }
info() { :; }
sleep() { :; }
it_skip_leg() { printf 'skip: %s | %s | %s\n' "$1" "$2" "$3" >>"$scratch/rows"; }
_rig_mining_up() { [ "$SCEN" != no-mining ]; }
_rigmedia_revoke_netns_up() {
    [ "$SCEN" != no-netns ] || return 1
    REVOKE_COORD_IP=10.0.0.253
    printf 'up\n' >>"$scratch/netns"
}
_rigmedia_revoke_netns_down() { printf 'down\n' >>"$scratch/netns"; }
_rigmedia_revoke_at_coordinator() { "$@"; }
_ssh() {
    case "$*" in
    *"cap-rc="*)
        [ "$SCEN" != probe-no-answer ] || return 255
        [ "$SCEN" = probe-unreadable ] && printf 'cap-rc=2' && return 0
        [ "$SCEN" = no-release-api ] && printf 'cap-rc=1' || printf 'cap-rc=0'
        ;;
    *"jq -r '.ACCESS_TOKEN"*)
        if [ -e "$RIG/released" ] && [ "$SCEN" != not-rotated ]; then printf 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'; else printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; fi
        ;;
    *'.api_allow_from = "10.0.0.253"'*"rigforge.sh apply"*)
        [ ! -e "$RIG/released" ] && return 0
        [ "$SCEN" != repair-fails ] || return 1
        touch "$RIG/repaired"
        ;;
    *)
        printf 'unexpected ssh: %s\n' "$*" >>"$scratch/unexpected"
        return 1
        ;;
    esac
}

run_leg() {
    SCEN=$1
    export SCEN
    rm -rf "$RIG" "$scratch/rows" "$scratch/netns" "$scratch/unexpected"
    mkdir -p "$RIG"
    rigmedia_revoke_leg >/dev/null 2>&1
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

run_leg pass
want_no_row pass '^(bad|skip):'
want_row pass '^ok: revoke: Remove rig on the coordinator released the rig and forgot the record'
want_row pass '^ok: revoke: after Remove rig the old token gets 401 on the read route and on the control route'
want_row pass '^ok: revoke: the rig keeps mining after Remove rig'
cases=$((cases + 1))
grep -qx 'POST http://10.0.0.9:8082/release' "$RIG/calls" || fail "pass: the coordinator verb did not call the release endpoint"
cases=$((cases + 1))
[ "$(tr '\n' ' ' <"$scratch/netns")" = "up down " ] || fail "pass: the coordinator network was not removed"
cases=$((cases + 1))
[ -z "$(ls -A "$TMPDIR")" ] || fail "pass: the coordinator kept its private directory"
cases=$((cases + 1))
[ ! -e "$scratch/unexpected" ] || fail "pass: unexpected guest commands: $(tr '\n' '|' <"$scratch/unexpected")"

cases=$((cases + 1))
[ ! -e "$RIG/argv" ] || fail "pass: a rig token reached a process argument"

run_leg no-release-api
want_row no-release-api '^skip: stick rig revoke: after Remove rig .*\| missing$'
want_no_row no-release-api '^(ok|bad):'

while IFS='|' read -r scen want; do
    run_leg "$scen"
    want_row "$scen" "$want"
    want_no_row "$scen" '^ok: revoke: after Remove rig the old token gets 401'
done <<'ROWS'
release-refused|^bad: revoke: Remove rig on the coordinator did not release .*removed-not-revoked.*refused
old-read-open|^bad: revoke: Remove rig did not revoke the old token
old-control-open|^bad: revoke: Remove rig did not revoke the old token
new-read-refused|^bad: revoke: Remove rig did not revoke the old token
new-control-refused|^bad: revoke: Remove rig did not revoke the old token
not-rotated|^bad: revoke: Remove rig did not revoke the old token
repair-fails|^bad: revoke: re-pairing the control path
probe-unreadable|^bad: revoke: could not tell whether this RigForge has POST /release .*cap-rc=2
probe-no-answer|^bad: revoke: could not tell whether this RigForge has POST /release .*no answer
no-netns|^bad: revoke: could not put a coordinator
ROWS

run_leg no-mining
want_row no-mining '^bad: revoke: the rig stopped mining after Remove rig'

if [ "$failures" -ne 0 ]; then
    printf 'rigmedia revoke leg self-test: FAIL (%s of %s cases)\n' "$failures" "$cases" >&2
    exit 1
fi
printf 'rigmedia revoke leg self-test: PASS (%s cases)\n' "$cases"
