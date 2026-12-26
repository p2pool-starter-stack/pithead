#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/lib/pithead/14-local-miner.sh"
source "$ROOT/lib/pithead/14a-rig-miner.sh"
td=$(mktemp -d)
trap 'rm -rf "$td"' EXIT
fixture_token=0123456789abcdef0123456789abcdef
fixture_id=a1b2c3d4e5f60718293a4b5c6d7e8f90
HEX32='^[0-9a-f]{32}$'
fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}
warn() { :; }
log() { :; }
mkdir -p "$td/bin" "$td/rigforge"
cat >"$td/bin/getent" <<'STUB'
#!/bin/bash
[ "$2" = coordinator.lan ] && echo "192.168.7.20 STREAM" || exit 2
STUB
chmod +x "$td/bin/getent"
export PATH="$td/bin:$PATH"
export PITHEAD_RIGFORGE_DIR="$td/rigforge"
cfg=$td/rigforge/config.json
cd "$td" || exit 1
rig_render() { render_rig_miner_config || fail "render_rig_miner_config refused to render"; }

printf '{"pool":"coordinator.lan:3333","worker":"shed-3"}' >rig.json
rig_render
stated_id=$(jq -r '.rig_id' rig.json)
[[ "$stated_id" =~ $HEX32 ]] || fail "the first render did not mint a 32-hex rig id into rig.json: '$stated_id'"
[ "$(jq -r '.rig_id' "$cfg")" = "$stated_id" ] || fail "the rendered config does not carry the freshly minted rig id"
rig_render
[ "$(jq -r '.rig_id' rig.json)" = "$stated_id" ] || fail "the second render re-minted the rig id"
[ "$(jq -r '.rig_id' "$cfg")" = "$stated_id" ] || fail "the second render did not keep the rig id in the config"
shopt -s nullglob
temps=("$td"/.rig.json.*)
shopt -u nullglob
[ "${#temps[@]}" = 0 ] || fail "a mint left a temp file beside rig.json"
mode=$(python3 -c 'import os,sys; print(format(os.stat(sys.argv[1]).st_mode & 0o777, "o"))' rig.json)
[ "$mode" = 600 ] || fail "rig.json is mode $mode after a mint, not 600"

token_out=$(rig_access_token)
[[ "$token_out" =~ $HEX32 ]] || fail "rig_access_token did not print a 32-hex token: '$token_out'"
[ "$(jq -r '.access_token' rig.json)" = "$token_out" ] || fail "the printed token is not the stored one"
ensure_out=$(rig_ensure_id)
[ -z "$ensure_out" ] || fail "rig_ensure_id printed to stdout: '$ensure_out'"
[ "$(jq -r '.rig_id' rig.json)" = "$stated_id" ] || fail "rig_ensure_id re-minted a kept id"

printf '{"pool":"coordinator.lan:3333","worker":"shed-3","access_token":"%s"}' "$fixture_token" >rig.json
rig_render
[ "$(jq -r '.access_token' rig.json)" = "$fixture_token" ] || fail "a token-only rig.json lost its token"
[ "$(jq -r '.ACCESS_TOKEN' "$cfg")" = "$fixture_token" ] || fail "the rendered config lost the pre-set token"
gained_id=$(jq -r '.rig_id' rig.json)
[[ "$gained_id" =~ $HEX32 ]] || fail "a token-only rig.json gained no rig id: '$gained_id'"
[ "$(jq -r '.rig_id' "$cfg")" = "$gained_id" ] || fail "the gained rig id did not reach the rendered config"
rig_render
[ "$(jq -r '.rig_id' rig.json)" = "$gained_id" ] || fail "a later render re-minted the gained id"

printf '{"pool":"coordinator.lan:3333","worker":"shed-3","rig_id":"%s"}' "$fixture_id" >rig.json
rig_render
[ "$(jq -r '.rig_id' rig.json)" = "$fixture_id" ] || fail "a hand-set rig id was changed"
[ "$(jq -r '.rig_id' "$cfg")" = "$fixture_id" ] || fail "the hand-set rig id did not reach the rendered config"

printf '{"pool":"coordinator.lan:3333","worker":"shed-3","rig_id":"not-an-id"}' >rig.json
rig_render
reminted_id=$(jq -r '.rig_id' rig.json)
[[ "$reminted_id" =~ $HEX32 ]] || fail "a malformed rig id was served: '$reminted_id'"
[ "$(jq -r '.rig_id' "$cfg")" = "$reminted_id" ] || fail "the re-minted id did not reach the rendered config"
if [ "$(id -u)" != 0 ]; then
    mkdir ro
    printf '{"pool":"coordinator.lan:3333","worker":"shed-3","access_token":"%s"}' "$fixture_token" >ro/rig.json
    rm -f "$cfg"
    warned=$td/warned
    warn() { printf '%s\n' "$1" >>"$warned"; }
    chmod 500 ro
    rc=0
    (cd ro && render_rig_miner_config) 2>/dev/null || rc=$?
    chmod 700 ro
    [ "$rc" != 0 ] || fail "a rig.json that cannot take a rig id still rendered"
    grep -q 'identity id' "$warned" || fail "the rig id failure did not warn"
    [ ! -e "$cfg" ] || fail "a refused render still wrote the miner config"
    [ "$(jq 'has("rig_id")' ro/rig.json)" = false ] || fail "a refused mint wrote a rig id"
fi
printf 'rig-id: ok\n'
