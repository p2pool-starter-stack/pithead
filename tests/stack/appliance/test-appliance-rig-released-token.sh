# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Released-token adoption (#4854): RigForge's POST /release mints a new token to
# $RIGFORGE_CONTROL_STATE/released-token and clears the coordinator pin. The rig
# render must adopt it into rig.json before rendering config.json, or the next
# boot reinstates the revoked token. Sourced by tests/stack/run.sh.

echo "== unit: a released token is adopted into rig.json before the config render (#4854) =="
mk_tmpdir RRT
mkdir -p "$RRT/rigforge" "$RRT/state" "$RRT/bin"
cat >"$RRT/bin/getent" <<'STUB'
#!/bin/bash
[ "$2" = coordinator.lan ] && echo "192.168.7.20 STREAM" || exit 2
STUB
chmod +x "$RRT/bin/getent"
rrt_render() { PITHEAD_RIGFORGE_DIR="$RRT/rigforge" RIGFORGE_CONTROL_STATE="$RRT/state" PATH="$RRT/bin:$PATH" run_sourced "$RRT" render_rig_miner_config >/dev/null 2>&1; }
rrt_old=0123456789abcdef0123456789abcdef
rrt_new=aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899
printf '{"pool":"coordinator.lan:3333","worker":"shed-3","access_token":"%s"}' "$rrt_old" >"$RRT/rig.json"
rrt_render
assert_eq "no released-token: the stored token is kept" "$(jq -r '.access_token' "$RRT/rig.json")" "$rrt_old"
assert_eq "no released-token: control stays pinned to the pool host" "$(jq -r '.control + " " + .api_allow_from' "$RRT/rigforge/config.json")" "enabled 192.168.7.20"
printf '%s\n' "$rrt_new" >"$RRT/state/released-token"
rrt_render
assert_eq "a released token is adopted into rig.json" "$(jq -r '.access_token' "$RRT/rig.json")" "$rrt_new"
assert_eq "the rendered config carries the adopted token" "$(jq -r '.ACCESS_TOKEN' "$RRT/rigforge/config.json")" "$rrt_new"
assert_eq "adoption marks the rig released" "$(jq -r '.released' "$RRT/rig.json")" "true"
assert_eq "a released rig renders no control pin" "$(jq -r '[(has("control") | tostring), (has("api_allow_from") | tostring), .api] | join(" ")' "$RRT/rigforge/config.json")" "false false enabled"
assert_eq "rig.json stays owner-only after adoption" "$(stat -c '%a' "$RRT/rig.json")" "600"
assert_eq "adoption leaves no temp file beside rig.json" "$(find "$RRT" -maxdepth 1 -name '.rig.json*' | wc -l | tr -d ' ')" "0"
rrt_render
assert_eq "a second render keeps the adopted token" "$(jq -r '.access_token' "$RRT/rig.json")" "$rrt_new"
assert_eq "a second render keeps the adopted token in the config" "$(jq -r '.ACCESS_TOKEN' "$RRT/rigforge/config.json")" "$rrt_new"
assert_eq "rig_access_token keeps a 64-hex adopted token" "$(PITHEAD_RIGFORGE_DIR="$RRT/rigforge" RIGFORGE_CONTROL_STATE="$RRT/state" PATH="$RRT/bin:$PATH" run_sourced "$RRT" rig_access_token)" "$rrt_new"
printf '%s' "$rrt_new" >"$RRT/state/released-token"
jq 'del(.released)' "$RRT/rig.json" >"$RRT/rig2.json" && mv -f "$RRT/rig2.json" "$RRT/rig.json"
rrt_render
assert_eq "a released-token equal to the stored one is a no-op" "$(jq -r 'has("released") | tostring' "$RRT/rig.json")" "false"
assert_eq "a matching released-token keeps control pinned" "$(jq -r '.control + " " + .api_allow_from' "$RRT/rigforge/config.json")" "enabled 192.168.7.20"
printf 'not-a-token' >"$RRT/state/released-token"
rrt_render
assert_eq "a malformed released-token is ignored" "$(jq -r '.access_token' "$RRT/rig.json")" "$rrt_new"
assert_eq "a malformed released-token keeps control pinned" "$(jq -r '.control' "$RRT/rigforge/config.json")" "enabled"
rrt_32=ffffffffffffffffffffffffffffffff
printf '%s' "$rrt_32" >"$RRT/state/released-token"
rrt_render
assert_eq "a 32-hex released token is adopted too" "$(jq -r '.access_token' "$RRT/rig.json")" "$rrt_32"
rm -rf "$RRT"
unset RRT rrt_old rrt_new rrt_32
unset -f rrt_render
