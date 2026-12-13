# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
# shellcheck disable=SC2154,SC2016
_phase_provision_local_miner_api() {
    local port summary state row
    port=$(_ssh "jq -r '.api_port' /data/rigforge/config.json 2>/dev/null")
    if [ "$port" = 8081 ]; then ok "the built-in miner's API port is explicit in its rendered config (#4650)"; else bad "the built-in miner's API port is not the rendered 8081"; fi
    summary=$(_ssh 'f=$(find /data -maxdepth 6 -path "*masked/local-miner.json" 2>/dev/null | head -1); tok=$(jq -r .read_token "$f") && for _ in $(seq 1 30); do curl -fsS -m 5 -H "Authorization: Bearer $tok" http://127.0.0.1:8081/1/summary && exit 0; sleep 4; done; exit 1' 2>/dev/null)
    if jq -e '.hashrate.total | type == "array"' <<<"$summary" >/dev/null 2>&1; then
        ok "the built-in miner answers /1/summary on loopback with the dashboard's read credential (#4650)"
    else
        bad "the built-in miner did not answer /1/summary on the rendered port with the rendered read credential"
    fi
    row=""
    for _ in $(seq 1 30); do
        row=$(curl -sSk -u "$pv_user:$pv_pass" -m 5 "https://$ip/api/state" 2>/dev/null | jq -c '[.workers[]? | select(.local_miner == true)][0] // empty' 2>/dev/null)
        state=$(jq -r '.mining.state // empty' <<<"$row" 2>/dev/null)
        [ -n "$row" ] && [ "$(jq -r '.api_ok' <<<"$row")" = true ] && [ "$state" = mining_here ] && break
        sleep 6
    done
    if [ -n "$row" ] && [ "$(jq -r '.api_ok' <<<"$row")" = true ] && [ "$state" = mining_here ]; then
        ok "the Workers row for the built-in miner is marked, reads mining here, and carries its own telemetry (#4650)"
    else
        bad "the built-in miner's Workers row is missing, unmarked or has no telemetry: $(jq -c '{name, api_ok, mining, local_miner}' <<<"${row:-null}" 2>/dev/null | cut -c1-200)"
    fi
    if jq -e '.ip == "this machine"' <<<"$row" >/dev/null 2>&1; then ok "the built-in miner's row shows no container-network address (#4650)"; else bad "the built-in miner's row shows an address other than this machine"; fi
}
