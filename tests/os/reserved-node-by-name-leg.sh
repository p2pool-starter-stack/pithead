# shellcheck shell=bash

provision_node_preflight_refuses_hostname() {
    local ip="$1" jar="$2" state cfg code raw body
    state=$(curl -fsSk -b "$jar" -m 5 "https://$ip/api/wizard-state" 2>/dev/null) || return 1
    cfg=$(printf '%s' "$state" | jq -c --arg m "$HARNESS_WALLET" --arg t "$HARNESS_TARI" '
        .config | .monero.wallet_address = $m | .tari.wallet_address = $t |
        .monero.mode = "remote" |
        .monero.remote = {host: "node.invalid", rpc_port: 18081, zmq_port: 18083} |
        .tari.mode = "remote" | .tari.remote = {host: "tari-node.invalid", grpc_port: 18142} |
        .p2pool.pool = "mini" | .local_miner.enabled = true') || return 1
    raw=$(curl -sSk -b "$jar" -m 30 --data-urlencode "config=$cfg" --data-urlencode "auth_mode=auto" "https://$ip/submit" -w '\n%{http_code}' 2>/dev/null)
    code=${raw##*$'\n'}
    body=${raw%$'\n'*}
    if [ "$code" != "400" ]; then
        bad "a hostname remote node was not refused by first-boot provisioning (HTTP ${code:-none}, expected 400 and no install)"
        return 1
    fi
    if printf '%s' "$body" | jq -e '
        [.node_probe.probes[]?] as $rows |
        ($rows | length) > 0 and
        all($rows[]; .ok == false and .reason == "hostname" and .resolved_host == "" and
            (.detail | contains("hostname no longer allowed, use an IP literal")))' >/dev/null; then
        ok "first-boot provisioning refuses a remote node given by name, with the migration message and no lookup (#4710)"
    else
        bad "a hostname remote node was refused, but not as hostname with the migration message ($(printf '%s' "$body" | jq -c '.node_probe.probes[]?' 2>/dev/null || printf 'unreadable body'))"
        return 1
    fi
}
