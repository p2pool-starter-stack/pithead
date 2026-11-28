# shellcheck shell=bash

wua_wait_rig() {
    local end=$(($(date +%s) + 20))
    while [ "$(date +%s)" -lt "$end" ]; do
        curl -fsS -m 2 "http://$1:8082/status" -H "Authorization: Bearer $2" >/dev/null 2>&1 && return 0
        sleep 0.5
    done
    return 1
}

wua_rig_field() {
    jq -r --arg n "$2" --arg f "$3" '.rigs[] | select(.name == $n) | .[$f] // ""' "$1"
}

wua_seed_and_drain() {
    mkdir -p "$C/data/control/staged"
    printf 'v9.9.9' >"$C/data/control/staged/.rigforge-latest-tag"
    rm -f "$C/data/control/staged/.worker-upgrade-all-stamp"
    (
        umask 077
        jq -n --arg id "$1" '{id: $id, action: "worker-upgrade-all", actor: "mini-stack",
            version: "v9.9.9", workers: ["fake-rig-a", "fake-rig-b"]}' >"$C/data/control/requests/$1.json"
    )
    run_pending >"$2" 2>&1
}

wua_phase_refusal() {
    local id ip_a ip_b rf reason n
    id=$(cat /proc/sys/kernel/random/uuid)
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
    wua_seed_and_drain "$id" "$SANDBOX/upgrade-all-refusal.log"
    rf="$C/data/control/results/$id.json"
    if [ ! -f "$rf" ]; then
        c_bad "the bridge-address run reaches a settled result" \
            "no result file; runner said: $(tail -n 2 "$SANDBOX/upgrade-all-refusal.log" 2>/dev/null | tr '\n' ' ')"
        return 1
    fi
    if [ "$(jq -r '.status' "$rf")" = "completed" ]; then
        c_ok "the bridge-address run settles as completed without dialing either rig"
    else
        c_bad "the bridge-address run settles as completed without dialing either rig" \
            "status=$(jq -r '.status' "$rf")"
    fi
    for n in fake-rig-a fake-rig-b; do
        reason=$(wua_rig_field "$rf" "$n" reason)
        log "refusal ($n): $reason"
        if [ "$(wua_rig_field "$rf" "$n" status)" = "rejected" ] &&
            [[ "$reason" == *"resolves inside this host's own network"* ]]; then
            c_ok "the host runner still refuses $n's bridge address on sight (#3834 floor)"
        else
            c_bad "the host runner still refuses $n's bridge address on sight (#3834 floor)" \
                "status=$(wua_rig_field "$rf" "$n" status) reason=$reason"
        fi
    done
}

wua_make_rig_ns() {
    sudo -n ip netns add "$1" || return 1
    sudo -n ip link add "$2" type veth peer name "$3" || return 1
    sudo -n ip link set "$3" netns "$1" || return 1
    sudo -n ip addr add "$4.1/24" dev "$2" || return 1
    sudo -n ip link set "$2" up || return 1
    sudo -n ip netns exec "$1" ip link set "$3" name eth0 || return 1
    sudo -n ip netns exec "$1" ip addr add "$4.2/24" dev eth0 || return 1
    sudo -n ip netns exec "$1" ip link set eth0 up || return 1
    sudo -n ip netns exec "$1" ip link set lo up
}

wua_unauthenticated_code() {
    python3 - "$1" <<'PY'
import sys
import urllib.error
import urllib.request

try:
    urllib.request.urlopen(urllib.request.Request(
        "http://%s:8082/upgrade" % sys.argv[1],
        data=b'{"version":"v9.9.9"}', method="POST"), timeout=5)
    print("open")
except urllib.error.HTTPError as e:
    print(e.code)
except Exception:
    print("unreachable")
PY
}

wua_start_seam_rig() {
    local pre="setpriv --reuid 65534 --regid 65534 --clear-groups "
    [ "${5:-}" = "root" ] && pre=""
    sudo -n sh -c "ip netns exec \"\$1\" ${pre}python3 \"\$2\" --port 8082 --token \"\$3\" --id \"\$4\" >\"\$5\" 2>&1" \
        wua "$1" "$ROOT_DIR/tests/integration/fakes/fake_rig_control.py" "$2" "$3" \
        "$SANDBOX/upgrade-all-rig-$4.log" &
    echo $! >"$SANDBOX/upgrade-all-rig-$4.pid"
}

wua_phase_rollout() {
    local id rf n
    if ! sudo -n true 2>"$SANDBOX/upgrade-all-sudo.err"; then
        c_bad "the veth+netns seam can be built (needs passwordless sudo)" \
            "$(tail -n 1 "$SANDBOX/upgrade-all-sudo.err" 2>/dev/null)"
        return 1
    fi
    WUA_SEAM_UP=1
    sudo -n ip netns del pithead-rig-a >/dev/null 2>&1
    sudo -n ip netns del pithead-rig-b >/dev/null 2>&1
    sudo -n ip link del ph3834-va >/dev/null 2>&1
    sudo -n ip link del ph3834-vb >/dev/null 2>&1
    if ! wua_make_rig_ns pithead-rig-a ph3834-va ph3834-aa 10.245.77 ||
        ! wua_make_rig_ns pithead-rig-b ph3834-vb ph3834-ab 10.245.78; then
        c_bad "the veth+netns seam comes up on the runner host" "sudo ip refused the link or netns setup"
        return 1
    fi
    wua_start_seam_rig pithead-rig-a itest-rig-token-a fake-rig-a a
    wua_start_seam_rig pithead-rig-b itest-rig-token-b fake-rig-b b
    if ! wua_wait_rig 10.245.77.2 itest-rig-token-a || ! wua_wait_rig 10.245.78.2 itest-rig-token-b; then
        log "seam rig logs after the unprivileged start: a=[$(tail -n 2 "$SANDBOX/upgrade-all-rig-a.log" 2>/dev/null | tr '\n' ' ')] b=[$(tail -n 2 "$SANDBOX/upgrade-all-rig-b.log" 2>/dev/null | tr '\n' ' ')]"
        log "the unprivileged seam fakes did not answer; retrying the same fakes as root for evidence"
        wua_start_seam_rig pithead-rig-a itest-rig-token-a fake-rig-a a root
        wua_start_seam_rig pithead-rig-b itest-rig-token-b fake-rig-b b root
        if ! wua_wait_rig 10.245.77.2 itest-rig-token-a || ! wua_wait_rig 10.245.78.2 itest-rig-token-b; then
            c_bad "the seam rigs answer over real sockets off their veths" \
                "no GET /status on either veth rig; last: [$(tail -n 2 "$SANDBOX/upgrade-all-rig-a.log" 2>/dev/null | tr '\n' ' ')]"
            return 1
        fi
    fi
    c_ok "two netns fake rigs answer on addresses outside every bridge on the host"
    jq -n '{workers: {list: [
        {name: "fake-rig-a", host: "10.245.77.2", control_port: 8082, token: "itest-rig-token-a"},
        {name: "fake-rig-b", host: "10.245.78.2", control_port: 8082, token: "itest-rig-token-b"}]}}' >"$C/config.json"
    id=$(cat /proc/sys/kernel/random/uuid)
    wua_seed_and_drain "$id" "$SANDBOX/upgrade-all-rollout.log"
    rf="$C/data/control/results/$id.json"
    if [ ! -f "$rf" ]; then
        c_bad "the seam run reaches a settled result" \
            "no result file; runner said: $(tail -n 2 "$SANDBOX/upgrade-all-rollout.log" 2>/dev/null | tr '\n' ' ')"
        return 1
    fi
    log "seam run: $(jq -c '{status, counts, rigs: [.rigs[] | {name, status, change_id}]}' "$rf")"
    if [ "$(jq -r '.counts.applied' "$rf")" = "2" ] && [ "$(jq -r '.status' "$rf")" = "completed" ]; then
        c_ok "worker-upgrade-all rolls both fake rigs to v9.9.9 over real sockets (#3834)"
    else
        c_bad "worker-upgrade-all rolls both fake rigs to v9.9.9 over real sockets (#3834)" \
            "$(jq -c '{status, counts}' "$rf")"
    fi
    for n in fake-rig-a fake-rig-b; do
        if [ "$(wua_rig_field "$rf" "$n" status)" = "applied" ] && [ -n "$(wua_rig_field "$rf" "$n" change_id)" ]; then
            c_ok "$n settles applied with a change_id from its own control API"
        else
            c_bad "$n settles applied with a change_id from its own control API" \
                "status=$(wua_rig_field "$rf" "$n" status) change_id=$(wua_rig_field "$rf" "$n" change_id)"
        fi
    done
    if [ "$(wua_unauthenticated_code 10.245.77.2)" = "401" ]; then
        c_ok "the dialed control API is bearer-mandatory on the wire, not on faith"
    else
        c_bad "the dialed control API is bearer-mandatory on the wire, not on faith" \
            "unauthenticated POST /upgrade was not refused with 401"
    fi
}

wua_restore_config() {
    if [ -n "${C:-}" ] && [ -f "$C/config.json.wua-bak" ]; then
        cp -f "$C/config.json.wua-bak" "$C/config.json"
        rm -f "$C/config.json.wua-bak"
    fi
    if [ -n "${C:-}" ] && [ -f "$C/masked-config.json.wua-bak" ]; then
        cp -f "$C/masked-config.json.wua-bak" "$C/data/control/masked/config.json" 2>/dev/null
        rm -f "$C/masked-config.json.wua-bak"
    fi
    return 0
}

worker_upgrade_all_cleanup() {
    local ns pidf
    if [ -n "${WUA_SEAM_UP:-}" ]; then
        for pidf in "${SANDBOX:-nonexistent}"/upgrade-all-rig-*.pid; do
            [ -f "$pidf" ] && sudo -n kill "$(cat "$pidf")" >/dev/null 2>&1
        done
        for ns in pithead-rig-a pithead-rig-b; do
            sudo -n ip netns del "$ns" >/dev/null 2>&1
        done
        sudo -n ip link del ph3834-va >/dev/null 2>&1
        sudo -n ip link del ph3834-vb >/dev/null 2>&1
    fi
    wua_restore_config
}

assert_worker_upgrade_all() {
    log "scenario 0b: update-all over two fake rigs — refused on the bridge, rolled on a seam (#3834)"
    if ! cp "$C/config.json" "$C/config.json.wua-bak"; then
        c_bad "the update-all fixture can protect the sandbox config" "cp of $C/config.json failed"
        return
    fi
    cp "$C/data/control/masked/config.json" "$C/masked-config.json.wua-bak" 2>/dev/null
    wua_phase_refusal || true
    wua_phase_rollout || true
    wua_restore_config
}
