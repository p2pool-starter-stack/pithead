# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
_LOCAL_MINER_PROBE='
import asyncio, json
import aiohttp
from mining_dashboard.config import config
from mining_dashboard.client.xmrig_client import XMRigWorkerClient, _INTERNAL_NET

entries = [e for e in config.current_worker_endpoints() if e.get("local_miner")]


async def main():
    out = {"entry": bool(entries), "offered": False, "api_ok": False}
    if entries:
        gateway, name = str(_INTERNAL_NET[1]), entries[0]["name"]
        async with aiohttp.ClientSession() as session:
            client = XMRigWorkerClient(session)
            out["offered"] = client.is_local_miner(gateway, name)
            out["api_ok"] = bool((await client.get_stats(gateway, name)).get("api_ok"))
    print(json.dumps(out))


asyncio.run(main())
'
# shellcheck disable=SC2154,SC2016
_phase_provision_local_miner_api() {
    local port summary probe
    port=$(_ssh "jq -r '.api_port' /data/rigforge/config.json 2>/dev/null")
    if [ "$port" = 8081 ]; then ok "the built-in miner's API port is explicit in its rendered config (#4650)"; else bad "the built-in miner's API port is not the rendered 8081"; fi
    summary=$(_ssh 'f=$(find /data -maxdepth 6 -path "*masked/local-miner.json" 2>/dev/null | head -1); tok=$(jq -r .read_token "$f") && for _ in $(seq 1 30); do curl -fsS -m 5 -H "Authorization: Bearer $tok" http://127.0.0.1:8081/1/summary && exit 0; sleep 4; done; exit 1' 2>/dev/null)
    if jq -e '.hashrate.total | type == "array"' <<<"$summary" >/dev/null 2>&1; then
        ok "the built-in miner answers /1/summary on loopback with the dashboard's read credential (#4650)"
    else
        bad "the built-in miner did not answer /1/summary on the rendered port with the rendered read credential"
    fi
    probe=""
    for _ in $(seq "${LM_PROBE_TRIES:-20}" -1 1); do
        probe=$(_ssh 'podman exec -i dashboard python -' <<<"$_LOCAL_MINER_PROBE" 2>/dev/null)
        [ "$(jq -r '.api_ok' <<<"$probe" 2>/dev/null)" = true ] && break
        sleep "${LM_PROBE_PAUSE:-6}"
    done
    if [ "$(jq -r '.entry and .offered' <<<"$probe" 2>/dev/null)" = true ]; then
        ok "the dashboard container loads the built-in miner's endpoint and offers it for the proxy's bridge-gateway source (#4650)"
    else
        bad "the dashboard container does not offer the built-in miner's endpoint for the bridge-gateway source: ${probe:-no output}"
    fi
    if [ "$(jq -r '.api_ok' <<<"$probe" 2>/dev/null)" = true ]; then
        ok "the dashboard's own client reads the built-in miner's API over loopback with the rendered credential (#4650)"
    else
        bad "the dashboard's own client could not read the built-in miner's API: ${probe:-no output}"
    fi
}
