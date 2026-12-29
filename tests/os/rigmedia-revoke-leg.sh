# shellcheck shell=bash
# shellcheck source=tests/os/rigmedia-refusal-verdict.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-refusal-verdict.sh"

_rigmedia_revoke_code() {
    local tok=$1 url=$2 method=${3:-GET}
    _ssh "curl -s -m 8 -o /dev/null -w '%{http_code}' -X $method -H 'Authorization: Bearer $tok' '$url'" 2>/dev/null | tr -d '\r\n'
}

_rigmedia_revoke_wait_code() {
    local want=$1 n=0 code=""
    shift
    while [ "$n" -lt 24 ]; do
        code=$(_rigmedia_revoke_code "$@")
        [ "$code" = "$want" ] && break
        sleep 5
        n=$((n + 1))
    done
    printf '%s' "$code"
}

rigmedia_revoke_leg() {
    local cap old new old_read old_control new_read new_control pre rotated=false verdict
    info "rigmedia revoke leg — POST /release on the stick rig: the old token is refused on the read and control routes, the rig keeps mining"
    cap=$(_ssh "grep -Fq '\"/release\"' /data/rigforge/util/control-server.py 2>/dev/null; echo cap-rc=\$?" 2>/dev/null | tr -d '\r\n')
    case "$cap" in
    cap-rc=0) ;;
    cap-rc=1)
        it_skip_leg "stick rig revoke: POST /release refuses the old token on the read and control routes (#4544)" \
            "the RigForge baked into this image has no POST /release (rigforge#681 ships in a RigForge release newer than the image pin); the leg runs once the pin carries it" missing
        return 0
        ;;
    *)
        bad "revoke: could not tell whether this RigForge has POST /release (probe: '${cap:-no answer}')"
        return 0
        ;;
    esac
    old=$(_ssh "jq -r '.ACCESS_TOKEN // \"\"' /data/rigforge/config.json" 2>/dev/null | tr -d '\r\n')
    [[ "$old" =~ ^[0-9a-f]{32}$ ]] || {
        bad "revoke: the stick rig holds no 32-hex ACCESS_TOKEN to revoke"
        return 0
    }
    pre=$(_rigmedia_revoke_code "$old" http://127.0.0.1:8081/1/summary)
    [ "$pre" = "200" ] && ok "revoke: before the release the old token reads the feed (200)" ||
        {
            bad "revoke: the old token does not read the feed before the release ('${pre:-none}')"
            return 0
        }
    pre=$(_rigmedia_revoke_code "$old" 'http://127.0.0.1:8082/status?change_id=0000000000000000')
    case "$pre" in 200 | 404) ok "revoke: before the release the control port answers the old token ($pre)" ;; *)
        bad "revoke: the control port does not answer the old token before the release ('${pre:-none}')"
        return 0
        ;;
    esac
    pre=$(_rigmedia_revoke_code "$old" http://127.0.0.1:8082/release POST)
    [ "$pre" = "202" ] && ok "revoke: POST /release with the master token is accepted (202)" ||
        {
            bad "revoke: POST /release was not accepted ('${pre:-none}')"
            return 0
        }
    old_read=$(_rigmedia_revoke_wait_code 401 "$old" http://127.0.0.1:8081/1/summary)
    new=$(_ssh "jq -r '.ACCESS_TOKEN // \"\"' /data/rigforge/config.json" 2>/dev/null | tr -d '\r\n')
    [ -n "$new" ] && [ "$new" != "$old" ] && rotated=true
    new_read=$(_rigmedia_revoke_wait_code 200 "$new" http://127.0.0.1:8081/1/summary)
    _ssh "cd /data/rigforge && jq '.control = \"enabled\" | .api_allow_from = \"127.0.0.1\"' config.json >config.json.repair && cat config.json.repair >config.json && rm -f config.json.repair && RIGFORGE_APPLIANCE=1 ./rigforge.sh apply" >/dev/null 2>&1 ||
        bad "revoke: re-pairing the control path (control enabled, pinned to the pool host) failed — the control route cannot be probed"
    old_control=$(_rigmedia_revoke_wait_code 401 "$old" 'http://127.0.0.1:8082/status?change_id=0000000000000000')
    new_control=$(_rigmedia_revoke_code "$new" 'http://127.0.0.1:8082/status?change_id=0000000000000000')
    verdict=$(jq -nc --arg r "$old_read" --arg c "$old_control" --arg n "$new_read" --arg nc "$new_control" --argjson t "$rotated" \
        '{old_read: $r, old_control: $c, new_read: $n, new_control: $nc, rotated: $t}')
    if rigmedia_revoke_verdict "$verdict"; then
        ok "revoke: the old token gets 401 on the read route and on the control route, the new token reads the feed and passes the control route's auth"
    else
        bad "revoke: the release did not revoke the old token (old read ${old_read:-none}, old control ${old_control:-none}, new read ${new_read:-none}, new control ${new_control:-none}, rotated $rotated)"
    fi
    _rig_mining_up 12 && ok "revoke: the rig keeps mining after the release" ||
        bad "revoke: the rig stopped mining after the release"
}
