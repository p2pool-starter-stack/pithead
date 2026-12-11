# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# #1843: a rig install staged onto the ESP must already carry the control token the stick's
# wizard minted before the card (#1836) — that card is the only place the token is ever shown.
# A staged file with no well-formed token was never confirmed on one, so the landing leg in
# firstboot_wizard (lib/pithead/12-firstboot-wizard.sh) refuses it rather than landing it and
# minting a token nobody saw.

echo "== unit: a staged rig file with no token is refused, never landed and minted unseen (#1843) =="
mk_tmpdir RTLB
mk_tmpdir RTLESP
mkdir -p "$RTLB/rigforge"
export PITHEAD_PRESEED_DIR="$RTLESP" PITHEAD_RIGFORGE_DIR="$RTLB/rigforge"
printf '{"pool":"10.0.0.5:3333","worker":"shed-3"}' >"$RTLESP/pithead-rig.json"
out=$(PITHEAD_INSTALL_BIN=/nonexistent run_sourced "$RTLB" firstboot_wizard 2>&1) || true
assert_contains "the missing token is named" "$out" "unusable"
[ -f "$RTLB/rig.json" ] && bad "a tokenless staged file lands anyway" "landed" || ok "a tokenless staged file is never landed"
[ -f "$RTLB/machine-role" ] && bad "a tokenless staged file marks a role anyway" "marked" || ok "no role is marked"
[ -f "$RTLESP/pithead-rig.json" ] && bad "the refused file sits on the ESP" "still there" || ok "the refused file is scrubbed off the ESP (it may hold a stratum password)"
printf '{"pool":"10.0.0.5:3333","worker":"shed-3","access_token":"dcfda835679ae98638633f189d9e5979"}' >"$RTLESP/pithead-rig.json"
run_sourced "$RTLB" firstboot_wizard >/dev/null 2>&1
assert_eq "a well-formed token lands and rides through unminted" \
    "$(jq -r '.access_token' "$RTLB/rig.json")" "dcfda835679ae98638633f189d9e5979"
unset PITHEAD_PRESEED_DIR PITHEAD_RIGFORGE_DIR
rm -rf "$RTLB" "$RTLESP"
unset RTLB RTLESP out

echo "== unit: render_local_miner_config — the built-in miner's loopback API and dashboard endpoint (#4650) =="
mk_tmpdir LMA
mkdir -p "$LMA/rigforge" "$LMA/control/masked"
printf '{"local_miner":{"enabled":true}}' >"$LMA/config.json"
printf 'STRATUM_PORT=3333\n' >"$LMA/.env"
export PITHEAD_RIGFORGE_DIR="$LMA/rigforge"
LMA_MARKER="$LMA/no-marker"
lma_read() { cat "$1" 2>/dev/null || sudo cat "$1"; }
lma_render() { PITHEAD_APPLIANCE=1 PITHEAD_HUGEPAGES_MARKER="$LMA_MARKER" CONTROL_DIR="$LMA/control" run_sourced "$LMA" render_local_miner_config >/dev/null 2>&1; }
lma_render
assert_eq "the miner's API is enabled" "$(jq -r '.api' "$LMA/rigforge/config.json")" "enabled"
assert_eq "the miner's API port is explicit, so dashboard and miner cannot disagree" \
    "$(jq -r '.api_port' "$LMA/rigforge/config.json")" "8081"
assert_eq "the miner's API binds loopback only" "$(jq -r '.api_bind' "$LMA/rigforge/config.json")" "127.0.0.1"
LMA_TOK=$(jq -r '.ACCESS_TOKEN' "$LMA/rigforge/config.json")
if [[ "$LMA_TOK" =~ ^[0-9a-f]{32}$ ]]; then ok "the miner gets a 32-hex access token"; else bad "the miner gets a 32-hex access token" "$LMA_TOK"; fi
LMA_NAME=$(jq -r '.pools[0].user' "$LMA/rigforge/config.json")
assert_eq "the miner's worker name is this machine's short hostname" "$LMA_NAME" "$(hostname | cut -d. -f1 | tr -cd 'A-Za-z0-9_-')"
assert_eq "the dashboard endpoint is loopback on the rendered port under the miner's name" \
    "$(lma_read "$LMA/control/masked/local-miner.json" | jq -c '[.host, .port, .name]')" "[\"127.0.0.1\",8081,\"$LMA_NAME\"]"
LMA_READ=$(lma_read "$LMA/control/masked/local-miner.json" | jq -r '.read_token')
if [[ "$LMA_READ" =~ ^[0-9a-f]{64}$ ]]; then ok "the dashboard endpoint carries a derived read token"; else bad "the dashboard endpoint carries a derived read token" "$LMA_READ"; fi
assert_not_contains "the endpoint file never holds the control token" "$(lma_read "$LMA/control/masked/local-miner.json")" "$LMA_TOK"
assert_eq "the endpoint file is owner-only" "$(stat -c '%a' "$LMA/control/masked/local-miner.json")" "600"
lma_render
assert_eq "a re-render keeps the same access token" "$(jq -r '.ACCESS_TOKEN' "$LMA/rigforge/config.json")" "$LMA_TOK"
printf '{"local_miner":{"enabled":false}}' >"$LMA/config.json"
lma_render
if [ -f "$LMA/control/masked/local-miner.json" ]; then bad "disabled -> the dashboard endpoint is removed" "still there"; else ok "disabled -> the dashboard endpoint is removed"; fi
unset PITHEAD_RIGFORGE_DIR LMA_MARKER LMA_TOK LMA_NAME LMA_READ
unset -f lma_render lma_read
rm -rf "$LMA"
unset LMA
