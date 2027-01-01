# shellcheck shell=bash
: "${C:?}" "${REQS:?}" "${RESULTS:?}" "${UUID5:?}"

echo "== black-box: a recorded rig_id moves only by a single-entry stick replacement (#5043) =="
cp "$C/config.json" "$C/swap-keep.json"
OLD_ID="$(printf 'a%.0s' {1..32})"
NEW_ID="$(printf 'b%.0s' {1..32})"
jq --arg id "$OLD_ID" '.workers.list=[
    {name:"rig1",host:"10.0.0.9",control_port:8082,token:"tok_old",api_token:"read_old",rig_id:$id},
    {name:"rig2",host:"10.0.0.8",control_port:8082,token:"tok_rig2",rig_id:("c"*32)}]' \
    "$C/config.json" >"$C/swap-base.json"
cp "$C/swap-base.json" "$C/config.json"

swap_try() { # <jq-filter applied to the baseline>
    jq --arg new "$NEW_ID" ".workers.list[0] |= (del(.api_token) | .host=\"10.0.0.10\" | .token=\"tok_new\" | .rig_id=\$new) | $1" \
        "$C/swap-base.json" >"$C/cand.json"
    jq --arg id "$UUID5" '{id:$id,action:"preview",actor:"admin",config:.}' "$C/cand.json" >"$REQS/$UUID5.json"
    run_pending >/dev/null
    PREVIEW=$(jq -r '"\(.status): \(.error)"' "$RESULTS/$UUID5.json" 2>/dev/null)
    gate_try "$C/cand.json" APPLY
}
assert_swap_refused() { # <label> <reason> <jq-filter>
    swap_try "$3"
    assert_contains "$1 is refused" "$PREVIEW" "$2"
    assert_eq "$1 does not commit" "$(jq -r '.status' "$RESULTS/$UUID5.json" 2>/dev/null)" "rejected"
    assert_eq "$1 leaves the rigs unchanged" "$(jq -S .workers "$C/config.json")" "$(jq -S .workers "$C/swap-base.json")"
}
assert_swap_refused "a malformed rig_id" "rig_id" '.workers.list[0].rig_id="nope"'
assert_swap_refused "a dropped rig_id" "rig_id" 'del(.workers.list[0].rig_id)'
assert_swap_refused "another rig's rig_id" "another entry already has that rig_id" '.workers.list[0].rig_id=("c"*32)'
assert_swap_refused "a replacement plus an added rig" "changes length" '.workers.list += [{name:"rig3",host:"10.0.0.7",token:"t3"}]'
assert_swap_refused "a replacement plus a removed rig" "changes length" '.workers.list |= .[0:1]'
assert_swap_refused "a second changed entry" "more than one entry" '.workers.list[1].host="10.0.0.12"'
assert_swap_refused "two rig_ids moved at once" "more than one entry" '.workers.list[1].rig_id=("d"*32)'
assert_swap_refused "a replacement with a non-endpoint change" "other settings change too: watts" '.workers.list[0].watts=91'
assert_swap_refused "the old token sent back masked" "not the new stick's own" '.workers.list[0] |= (.host="10.0.0.9" | .token={__secret__:true})'
assert_swap_refused "the old api_token sent back masked" "old stick's credential" '.workers.list[0] |= (.host="10.0.0.9" | .api_token={__secret__:true})'
assert_swap_refused "a replacement pointed at this host" "resolves inside this host" '.workers.list[0].host="127.0.0.1"'

jq --arg id "$NEW_ID" '.workers.list += [.workers.list[0] | .rig_id=$id]' "$C/swap-base.json" >"$C/config.json"
cp "$C/config.json" "$C/swap-dup.json"
jq '.workers.list[0].name="rig9"' "$C/swap-dup.json" >"$C/cand.json"
gate_try "$C/cand.json" APPLY
assert_contains "a rename that moves a recorded rig_id is refused" "$(jq -r '.error' "$RESULTS/$UUID5.json" 2>/dev/null)" "the name changes"
cp "$C/swap-base.json" "$C/config.json"

swap_try .
assert_eq "a single-entry replacement is applied" "$(jq -r '.status' "$RESULTS/$UUID5.json" 2>/dev/null)" "applied"
assert_eq "the replaced entry carries only the new stick's credential" \
    "$(jq -c '.workers.list[0] | [.host, .token, .api_token, .rig_id]' "$C/config.json")" "[\"10.0.0.10\",\"tok_new\",null,\"$NEW_ID\"]"
assert_eq "the other rig is untouched" "$(jq -S '.workers.list[1]' "$C/config.json")" "$(jq -S '.workers.list[1]' "$C/swap-base.json")"
cp "$C/swap-base.json" "$C/config.json"
jq --arg id "$UUID5" '{id:$id,action:"preview",actor:"admin",config:.}' "$C/cand.json" >"$REQS/$UUID5.json"
run_pending >/dev/null
assert_contains "the preview names the replaced rig" \
    "$(jq -r '.changes[] | select(.key=="workers.list") | .msg' "$RESULTS/$UUID5.json" 2>/dev/null)" \
    "Changing rigs: replace rig rig1 at 10.0.0.10"

cp "$C/swap-keep.json" "$C/config.json"
(cd "$C" && DOCKER_LOG="$CTRL_LOG" PATH="$C/bin:$PATH" ./pithead apply -y >/dev/null 2>&1)
rm -f "$C/swap-keep.json" "$C/swap-base.json" "$C/swap-dup.json"
unset -f swap_try assert_swap_refused
unset OLD_ID NEW_ID PREVIEW
