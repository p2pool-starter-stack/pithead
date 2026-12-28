# shellcheck shell=bash

WUA_NS=()
WUA_LINKS=()
WUA_FAKE_DIR=""
WUA_SAVED=""
WUA_NET_A=10.245.77
WUA_NET_B=10.245.78

wua_rig_get() {
    curl -fsS -m 5 "http://$1:8082$3" -H "Authorization: Bearer $2" 2>/dev/null
}

wua_wait_rig() {
    local end=$(($(date +%s) + 20))
    while [ "$(date +%s)" -lt "$end" ]; do
        wua_rig_get "$1" "$2" /status >/dev/null && return 0
        sleep 0.5
    done
    return 1
}

wua_rig_posts() {
    wua_rig_get "$1" "$2" /events | jq -c '{upgrades, posts: [.events[] | select(.method == "POST") | .code]}'
}

wua_rolled_in_order() {
    jq -en --argjson a "$1" --argjson b "$2" '
        ([$a.events[] | select(.path == "/status" and .status == "applied") | .t] | min) as $seen |
        ([$b.events[] | select(.method == "POST") | .t] | min) as $next |
        $seen != null and $next != null and $seen < $next' >/dev/null 2>&1
}

wua_drain() {
    local id="$1" label="$2" out="$3" rc=0
    mkdir -p "$C/data/control/staged"
    printf 'v9.9.9' >"$C/data/control/staged/.rigforge-latest-tag"
    rm -f "$C/data/control/staged/.worker-upgrade-all-stamp"
    (
        umask 077
        jq -n --arg id "$id" '{id: $id, action: "worker-upgrade-all", actor: "mini-stack",
            version: "v9.9.9", workers: ["fake-rig-a", "fake-rig-b"]}' >"$C/data/control/requests/$id.json"
    )
    run_pending >"$out" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ] && grep -q 'Processed [0-9]* control request' "$out" && [ -f "$C/data/control/results/$id.json" ] &&
        [ ! -e "$C/data/control/requests/$id.json" ] && ! compgen -G "$C/data/control/.claim.*" >/dev/null; then
        c_ok "the host runner drains the $label run to the end and leaves no claim"
        return 0
    fi
    c_bad "the host runner drains the $label run to the end and leaves no claim" \
        "exit $rc; runner said: $(tail -n 2 "$out" 2>/dev/null | tr '\n' ' ')"
    return 1
}

wua_phase_refusal() {
    local id ip_a ip_b rf n state
    ip_a=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' itest-fake-rig-a 2>/dev/null)
    ip_b=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' itest-fake-rig-b 2>/dev/null)
    if [ -n "$ip_a" ] && [ -n "$ip_b" ] && wua_wait_rig "$ip_a" itest-rig-token-a && wua_wait_rig "$ip_b" itest-rig-token-b; then
        c_ok "both fake rigs serve their control API on the mini-stack bridge"
    else
        c_bad "both fake rigs serve their control API on the mini-stack bridge" \
            "a=(${ip_a:-?}) b=(${ip_b:-?}) — no GET /status answered on :8082"
        return 1
    fi
    jq -n --arg ha "$ip_a" --arg hb "$ip_b" '{workers: {list: [
        {name: "fake-rig-a", host: $ha, control_port: 8082, token: "itest-rig-token-a"},
        {name: "fake-rig-b", host: $hb, control_port: 8082, token: "itest-rig-token-b"}]}}' >"$C/config.json"
    id=$(cat /proc/sys/kernel/random/uuid)
    wua_drain "$id" bridge-address "$SANDBOX/upgrade-all-refusal.log" || return 1
    rf="$C/data/control/results/$id.json"
    state="run=$(jq -r '.status' "$rf") a=$(wua_rig_posts "$ip_a" itest-rig-token-a) b=$(wua_rig_posts "$ip_b" itest-rig-token-b)"
    if [ "$state" = 'run=completed a={"upgrades":0,"posts":[]} b={"upgrades":0,"posts":[]}' ]; then
        c_ok "the bridge-address run settles as completed and neither rig received a POST"
    else
        c_bad "the bridge-address run settles as completed and neither rig received a POST" "$state"
    fi
    for n in fake-rig-a fake-rig-b; do
        log "refusal ($n): $(jq -c --arg n "$n" '.rigs[] | select(.name == $n) | .reason' "$rf")"
        if jq -e --arg n "$n" --arg why "resolves inside this host's own network" \
            '.rigs[] | select(.name == $n) | .status == "rejected" and (.reason | tostring | contains($why))' "$rf" >/dev/null; then
            c_ok "the host runner still refuses $n's bridge address on sight (#3834 floor)"
        else
            c_bad "the host runner still refuses $n's bridge address on sight (#3834 floor)" \
                "$(jq -c --arg n "$n" '.rigs[] | select(.name == $n)' "$rf")"
        fi
    done
    return 0
}

wua_addr_free() {
    local routes
    routes=$(ip -o -4 route show table all match "$1" 2>/dev/null) || return 1
    awk 'NF && $1 != "default" { covered = 1 } END { exit covered }' <<<"$routes"
}

wua_seam_down() {
    local name pids i
    local -a left=()
    for name in "${WUA_LINKS[@]}"; do
        sudo -n ip link del "$name" >/dev/null 2>&1
        ip link show dev "$name" >/dev/null 2>&1 && left+=("$name")
    done
    WUA_LINKS=("${left[@]}")
    left=()
    for name in "${WUA_NS[@]}"; do
        for i in 1 2 3 4 5 6 7; do
            pids=$(sudo -n ip netns pids "$name" 2>/dev/null)
            [ -n "$pids" ] || break
            [ "$i" -lt 7 ] || break
            xargs -r sudo -n kill <<<"$pids" >/dev/null 2>&1
            sleep 0.5
        done
        [ -n "$pids" ] || sudo -n ip netns del "$name" >/dev/null 2>&1
        [ -e "/run/netns/$name" ] && left+=("$name")
    done
    WUA_NS=("${left[@]}")
    [ "${#WUA_LINKS[@]}" -eq 0 ] && [ "${#WUA_NS[@]}" -eq 0 ]
}

wua_make_rig_ns() {
    local ns="$1" link="$2" peer="$3" net="$4"
    [ ! -e "/run/netns/$ns" ] || return 1
    ! ip link show dev "$link" >/dev/null 2>&1 || return 1
    WUA_NS+=("$ns")
    WUA_LINKS+=("$link")
    sudo -n ip netns add "$ns" &&
        sudo -n ip link add "$link" type veth peer name "$peer" &&
        sudo -n ip link set "$peer" netns "$ns" &&
        sudo -n ip addr add "$net.1" peer "$net.2/32" dev "$link" &&
        sudo -n ip link set "$link" up &&
        sudo -n ip netns exec "$ns" ip addr add "$net.2" peer "$net.1/32" dev "$peer" &&
        sudo -n ip netns exec "$ns" ip link set "$peer" up &&
        sudo -n ip netns exec "$ns" ip link set lo up
}

wua_unauthenticated_code() {
    curl -s -m 5 -o /dev/null -w '%{http_code}' -H "Content-Type: application/json" \
        -d '{"version":"v9.9.9"}' "http://$1:8082/upgrade"
}

wua_start_seam_rig() {
    {
        sudo -n ip netns exec "$1" setpriv --reuid 65534 --regid 65534 --clear-groups \
            python3 "$WUA_FAKE_DIR/fake_rig_control.py" --port 8082 --token "$2" --id "$3"
    } >"$4" 2>&1 &
}

wua_phase_rollout() {
    local id rf n tag code ev_a ev_b got
    if ! sudo -n true 2>/dev/null; then
        c_bad "the veth+netns seam can be built (needs passwordless sudo)" "sudo -n true failed"
        return 1
    fi
    for n in "$WUA_NET_A.1" "$WUA_NET_A.2" "$WUA_NET_B.1" "$WUA_NET_B.2"; do
        if ! wua_addr_free "$n"; then
            c_bad "the seam addresses are free on this host" \
                "a route other than the default one already covers $n; nothing on the host was changed"
            return 1
        fi
    done
    if ! WUA_FAKE_DIR=$(mktemp -d /tmp/pithead-wua.XXXXXX) || ! chmod 755 "$WUA_FAKE_DIR" ||
        ! install -m 644 "$ROOT_DIR/tests/integration/fakes/fake_rig_control.py" "$WUA_FAKE_DIR/"; then
        c_bad "the seam fake is staged where an unprivileged user can read it" "mktemp, chmod or install failed under /tmp"
        return 1
    fi
    tag=$(tr -dc 'a-f0-9' </proc/sys/kernel/random/uuid | head -c 6)
    if ! wua_make_rig_ns "pithead-wua-$tag-a" "phw${tag}a0" "phw${tag}a1" "$WUA_NET_A" ||
        ! wua_make_rig_ns "pithead-wua-$tag-b" "phw${tag}b0" "phw${tag}b1" "$WUA_NET_B"; then
        c_bad "the veth+netns seam comes up on the runner host" "a name was taken, or sudo ip refused the link or netns setup"
        return 1
    fi
    wua_start_seam_rig "pithead-wua-$tag-a" itest-rig-token-a fake-rig-a "$SANDBOX/upgrade-all-rig-a.log"
    wua_start_seam_rig "pithead-wua-$tag-b" itest-rig-token-b fake-rig-b "$SANDBOX/upgrade-all-rig-b.log"
    if ! wua_wait_rig "$WUA_NET_A.2" itest-rig-token-a || ! wua_wait_rig "$WUA_NET_B.2" itest-rig-token-b; then
        c_bad "the seam rigs answer over real sockets off their veths" \
            "no GET /status on either veth rig; last: [$(tail -n 2 "$SANDBOX/upgrade-all-rig-a.log" 2>/dev/null | tr '\n' ' ')] [$(tail -n 2 "$SANDBOX/upgrade-all-rig-b.log" 2>/dev/null | tr '\n' ' ')]"
        return 1
    fi
    c_ok "two netns fake rigs answer over their own veth links"
    jq -n --arg ha "$WUA_NET_A.2" --arg hb "$WUA_NET_B.2" '{workers: {list: [
        {name: "fake-rig-a", host: $ha, control_port: 8082, token: "itest-rig-token-a"},
        {name: "fake-rig-b", host: $hb, control_port: 8082, token: "itest-rig-token-b"}]}}' >"$C/config.json"
    id=$(cat /proc/sys/kernel/random/uuid)
    wua_drain "$id" seam "$SANDBOX/upgrade-all-rollout.log" || return 1
    rf="$C/data/control/results/$id.json"
    log "seam run: $(jq -c '{status, counts, rigs: [.rigs[] | {name, status, change_id, reason}]}' "$rf")"
    if jq -e '.status == "completed" and .counts.applied == 2' "$rf" >/dev/null; then
        c_ok "worker-upgrade-all rolls both fake rigs to v9.9.9 over real sockets (#3834)"
    else
        c_bad "worker-upgrade-all rolls both fake rigs to v9.9.9 over real sockets (#3834)" \
            "$(jq -c '{status, counts}' "$rf")"
    fi
    for n in fake-rig-a fake-rig-b; do
        if jq -e --arg n "$n" '.rigs[] | select(.name == $n) | .status == "applied" and
            .change_id == "0000000000000001" and .reason == "fake rig \($n) updated to v9.9.9"' "$rf" >/dev/null; then
            c_ok "the run records $n as applied with the outcome that rig's control API returned"
        else
            c_bad "the run records $n as applied with the outcome that rig's control API returned" \
                "$(jq -c --arg n "$n" '.rigs[] | select(.name == $n)' "$rf")"
        fi
    done
    code=$(wua_unauthenticated_code "$WUA_NET_A.2")
    if [ "$code" = "401" ]; then
        c_ok "the dialed control API refuses an upgrade without its bearer token"
    else
        c_bad "the dialed control API refuses an upgrade without its bearer token" "HTTP $code, expected 401"
    fi
    ev_a=$(wua_rig_get "$WUA_NET_A.2" itest-rig-token-a /events)
    ev_b=$(wua_rig_get "$WUA_NET_B.2" itest-rig-token-b /events)
    if wua_rolled_in_order "$ev_a" "$ev_b"; then
        c_ok "fake-rig-b is not asked to upgrade until fake-rig-a has reported applied"
    else
        c_bad "fake-rig-b is not asked to upgrade until fake-rig-a has reported applied" \
            "a=$(jq -c '[.events[] | [.t, .method, .path, .code, .status]]' <<<"$ev_a" 2>/dev/null) b=$(jq -c '[.events[] | [.t, .method, .path, .code, .status]]' <<<"$ev_b" 2>/dev/null)"
    fi
    got="a=$(wua_rig_posts "$WUA_NET_A.2" itest-rig-token-a) b=$(wua_rig_posts "$WUA_NET_B.2" itest-rig-token-b)"
    if [ "$got" = 'a={"upgrades":1,"posts":[202,401]} b={"upgrades":1,"posts":[202]}' ]; then
        c_ok "each rig's own record shows one accepted upgrade and no other"
    else
        c_bad "each rig's own record shows one accepted upgrade and no other" "$got"
    fi
}

wua_save_config() {
    cp -p "$C/config.json" "$C/config.json.wua-bak" || return 1
    cp -p "$C/data/control/masked/config.json" "$C/masked-config.json.wua-bak" || return 1
    WUA_SAVED=1
}

wua_restore_config() {
    [ -n "$WUA_SAVED" ] || return 0
    cp -p "$C/config.json.wua-bak" "$C/config.json" || return 1
    cp -p "$C/masked-config.json.wua-bak" "$C/data/control/masked/config.json" || return 1
    rm -f "$C/config.json.wua-bak" "$C/masked-config.json.wua-bak"
    WUA_SAVED=""
}

worker_upgrade_all_cleanup() {
    local remains=""
    wua_seam_down || remains="namespaces [${WUA_NS[*]}] links [${WUA_LINKS[*]}]"
    if [ -n "$WUA_FAKE_DIR" ]; then
        rm -f "$WUA_FAKE_DIR/fake_rig_control.py"
        if rmdir "$WUA_FAKE_DIR" 2>/dev/null; then WUA_FAKE_DIR=""; else remains="$remains staged fake $WUA_FAKE_DIR"; fi
    fi
    wua_restore_config || remains="$remains config backups (*.wua-bak in the control sandbox)"
    [ -n "$remains" ] || return 0
    log "scenario 0b cleanup left behind: $remains"
    return 1
}

assert_worker_upgrade_all() {
    local -x NO_PROXY='*' no_proxy='*'
    log "scenario 0b: update-all over two fake rigs — refused on the bridge, rolled on a seam (#3834)"
    if [ "$HOST_ADDR" != 127.0.0.1 ]; then
        log "SKIP scenario 0b: the Docker host is another machine, so this one owns neither the bridge nor the seam"
        return
    fi
    if ! wua_save_config; then
        c_bad "the update-all fixture can protect both configs" "a backup copy failed; neither config was changed"
        return
    fi
    wua_phase_refusal && wua_phase_rollout
    if worker_upgrade_all_cleanup; then
        c_ok "scenario 0b removes its namespaces, links and staged fake, and restores both configs"
    else
        c_bad "scenario 0b removes its namespaces, links and staged fake, and restores both configs" "see the line above"
    fi
}
