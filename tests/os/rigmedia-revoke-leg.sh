# shellcheck shell=bash
# shellcheck source=tests/os/rigmedia-refusal-verdict.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-refusal-verdict.sh"

REVOKE_SOURCE_ROOT="$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd)"
REVOKE_NETNS=pht-coord
REVOKE_NETNS_UP=""
REVOKE_DIR=""

_rigmedia_revoke_netns_down() {
    ip netns del "$REVOKE_NETNS" 2>/dev/null
    ip link del pht-co0 2>/dev/null
    REVOKE_NETNS_UP=""
}

_rigmedia_revoke_netns_up() {
    local cidr n
    _rigmedia_revoke_netns_down
    cidr=$(ip -4 -o addr show virbr0 2>/dev/null | awk '{print $4; exit}')
    [[ "$cidr" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.[0-9]+/24$ ]] || return 1
    REVOKE_COORD_IP=""
    for n in 253 252 251 250; do
        ping -c 1 -W 1 "${BASH_REMATCH[1]}.$n" >/dev/null 2>&1 || {
            REVOKE_COORD_IP="${BASH_REMATCH[1]}.$n"
            break
        }
    done
    [ -n "$REVOKE_COORD_IP" ] || return 1
    # shellcheck disable=SC2034
    REVOKE_NETNS_UP=1
    ip netns add "$REVOKE_NETNS" &&
        ip link add pht-co0 type veth peer name pht-co1 &&
        ip link set pht-co0 master virbr0 &&
        ip link set pht-co0 up &&
        ip link set pht-co1 netns "$REVOKE_NETNS" &&
        ip -n "$REVOKE_NETNS" addr add "$REVOKE_COORD_IP/24" dev pht-co1 &&
        ip -n "$REVOKE_NETNS" link set pht-co1 up &&
        ip -n "$REVOKE_NETNS" link set lo up
}

_rigmedia_revoke_at_coordinator() { ip netns exec "$REVOKE_NETNS" "$@"; }

_rigmedia_revoke_code() {
    local tok=$1 url=$2
    printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$tok" | jq -Rs .)" |
        _rigmedia_revoke_at_coordinator curl -s -m 8 -o /dev/null -w '%{http_code}' --config - "$url" 2>/dev/null | tr -d '\r\n'
}

_rigmedia_revoke_wait_code() {
    local want=$1 n=0 code=""
    shift
    while [ "$n" -lt 24 ]; do
        code=$(_rigmedia_revoke_code "$@")
        [[ "$code" =~ ^($want)$ ]] && break
        sleep 5
        n=$((n + 1))
    done
    printf '%s' "$code"
}

_rigmedia_revoke_pair() {
    _ssh "cd /data/rigforge && jq '.control = \"enabled\" | .api_allow_from = \"$REVOKE_COORD_IP\"' config.json >config.json.repair && cat config.json.repair >config.json && rm -f config.json.repair && RIGFORGE_APPLIANCE=1 ./rigforge.sh apply" >/dev/null 2>&1
}

_rigmedia_revoke_remove() {
    local tok=$1 dir="$REVOKE_DIR" id=aaaaaaaa-5125-4125-9125-aaaaaaaaaaaa
    mkdir -p "$dir/control/staged" "$dir/control/results" "$dir/control/audit" || return 1
    PITHEAD_BUILD_ARTIFACT="$dir/pithead" bash "$REVOKE_SOURCE_ROOT/scripts/build-pithead.sh" >"$dir/build.log" 2>&1 || return 1
    # shellcheck disable=SC2154
    (umask 077 && T="$tok" jq -n --arg h "$ip" \
        '{workers:{list:[{name:"kvm-rigmedia",host:$h,port:8081,control_port:8082,token:env.T}]}}' >"$dir/config.json") || return 1
    jq -n --arg i "$id" '{id:$i,action:"worker-remove",actor:"admin",worker:"kvm-rigmedia"}' >"$dir/request.json" || return 1
    # shellcheck disable=SC2016
    _rigmedia_revoke_at_coordinator env PITHEAD_CONFIG_FILE="$dir/config.json" CONTROL_WA_BUDGET=1 \
        bash -Eeuo pipefail -c 'cd "$1"; source ./pithead; control_process_request "$1/request.json" "$1/control"' _ "$dir" \
        >"$dir/run.log" 2>&1
    jq -c --slurpfile c "$dir/config.json" '{status, release, revoked, records: ($c[0].workers.list | length)}' \
        "$dir/control/results/$id.json" 2>/dev/null
}

_rigmedia_revoke_run() {
    local old=$1 new old_read old_control new_read new_control pre removed rotated=false verdict
    _rigmedia_revoke_pair || {
        bad "revoke: could not pin the rig's control path to the coordinator"
        return 0
    }
    pre=$(_rigmedia_revoke_wait_code 200 "$old" "http://$ip:8081/1/summary")
    [ "$pre" = "200" ] && ok "revoke: before Remove rig the coordinator reads the feed with the old token (200)" ||
        {
            bad "revoke: the coordinator does not read the feed before Remove rig ('${pre:-none}')"
            return 0
        }
    pre=$(_rigmedia_revoke_wait_code '200|404' "$old" "http://$ip:8082/status?change_id=0000000000000000")
    case "$pre" in 200 | 404) ok "revoke: before Remove rig the control port answers the old token ($pre)" ;; *)
        bad "revoke: the control port does not answer the old token before Remove rig ('${pre:-none}')"
        return 0
        ;;
    esac
    removed=$(_rigmedia_revoke_remove "$old")
    case "$removed" in
    '{"status":"removed","release":"released","revoked":true,"records":0}')
        ok "revoke: Remove rig on the coordinator released the rig and forgot the record"
        ;;
    *) bad "revoke: Remove rig on the coordinator did not release and forget the rig (${removed:-no result})" ;;
    esac
    old_read=$(_rigmedia_revoke_wait_code 401 "$old" "http://$ip:8081/1/summary")
    new=$(_ssh "jq -r '.ACCESS_TOKEN // \"\"' /data/rigforge/config.json" 2>/dev/null | tr -d '\r\n')
    [ -n "$new" ] && [ "$new" != "$old" ] && rotated=true
    new_read=$(_rigmedia_revoke_wait_code 200 "$new" "http://$ip:8081/1/summary")
    _rigmedia_revoke_pair ||
        bad "revoke: re-pairing the control path failed — the control route cannot be probed"
    old_control=$(_rigmedia_revoke_wait_code 401 "$old" "http://$ip:8082/status?change_id=0000000000000000")
    new_control=$(_rigmedia_revoke_code "$new" "http://$ip:8082/status?change_id=0000000000000000")
    verdict=$(jq -nc --arg r "$old_read" --arg c "$old_control" --arg n "$new_read" --arg nc "$new_control" --argjson t "$rotated" \
        --argjson m "${removed:-null}" '{old_read: $r, old_control: $c, new_read: $n, new_control: $nc, rotated: $t, remove: $m}')
    if rigmedia_revoke_verdict "$verdict"; then
        ok "revoke: after Remove rig the old token gets 401 on the read route and on the control route, the new token reads the feed and passes the control route's auth"
    else
        bad "revoke: Remove rig did not revoke the old token (old read ${old_read:-none}, old control ${old_control:-none}, new read ${new_read:-none}, new control ${new_control:-none}, rotated $rotated, remove ${removed:-none})"
    fi
    _rig_mining_up 12 && ok "revoke: the rig keeps mining after Remove rig" ||
        bad "revoke: the rig stopped mining after Remove rig"
}

rigmedia_revoke_leg() {
    local cap old
    info "rigmedia revoke leg — Remove rig on a coordinator: the old token is refused on the read and control routes, the rig keeps mining"
    cap=$(_ssh "grep -Fq '\"/release\"' /data/rigforge/util/control-server.py 2>/dev/null; echo cap-rc=\$?" 2>/dev/null | tr -d '\r\n')
    case "$cap" in
    cap-rc=0) ;;
    cap-rc=1)
        it_skip_leg "stick rig revoke: after Remove rig the old token is refused on the read and control routes (#5125)" \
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
    REVOKE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pithead-revoke.XXXXXX") || {
        bad "revoke: could not create the coordinator's private directory"
        return 0
    }
    if _rigmedia_revoke_netns_up; then
        _rigmedia_revoke_run "$old"
    else
        bad "revoke: could not put a coordinator on the guest's network"
    fi
    _rigmedia_revoke_netns_down
    rm -rf -- "$REVOKE_DIR"
    REVOKE_DIR=""
}
