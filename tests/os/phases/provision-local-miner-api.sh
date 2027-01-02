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
_LOCAL_MINER_ROW='
import asyncio, json
from aiohttp import ClientSession
from mining_dashboard.client.xmrig_client import XMRigWorkerClient
from mining_dashboard.client.xmrig_proxy_client import XMRigProxyClient
from mining_dashboard.config import config
from mining_dashboard.service.data_helpers import _merge_direct_stats, _normalize_proxy_workers
from mining_dashboard.service.worker_probe import WorkerProber


async def main():
    proxy = XMRigProxyClient(
        host=config.PROXY_HOST, port=config.PROXY_API_PORT, access_token=config.PROXY_AUTH_TOKEN
    )
    workers = _normalize_proxy_workers(await asyncio.to_thread(proxy.get_workers))
    out = {
        "expected": [e["name"] for e in config.current_worker_endpoints() if e.get("local_miner")],
        "proxy": [{"name": w["name"], "status": w["status"]} for w in workers],
        "row": None,
    }
    async with ClientSession() as session:
        results = await WorkerProber().probe(XMRigWorkerClient(session), workers)
    for w in _merge_direct_stats(workers, results, "3333"):
        if w.get("local_miner"):
            out["row"] = {
                "name": w["name"],
                "ip": w["ip"],
                "api_ok": w.get("api_ok"),
                "state": (w.get("mining") or {}).get("state"),
                "pool": (w.get("mining") or {}).get("pool"),
                "hashrate_10s": w.get("telemetry_h10"),
            }
    print(json.dumps(out))


asyncio.run(main())
'
_LOCAL_MINER_ROW_REMOTE='
set -u
exec 2>&1
py=$(mktemp)
envf=$(mktemp)
cleanup() {
    rm -f "$py" "$envf"
    podman unpause dashboard >/dev/null 2>&1
}
trap cleanup EXIT HUP TERM
echo "lm-stage payload"
printf %s "$LM_PAYLOAD" | base64 -d >"$py" || exit 1
chmod 644 "$py"
echo "lm-stage inspect"
img=$(podman inspect dashboard --format "{{.Image}}") || exit 1
podman inspect dashboard --format "{{range .Config.Env}}{{println .}}{{end}}" >"$envf" || exit 1
echo "lm-stage pause"
podman pause dashboard >/dev/null || exit 1
echo "lm-stage proxy"
podman start xmrig-proxy >/dev/null || exit 1
out=""
for _ in $(seq 1 "${LM_TRIES:-20}"); do
    echo "lm-stage probe"
    out=$(timeout 120 podman run --rm --network host --user 1000:1000 --env-file "$envf" \
        --volumes-from dashboard -v "$py":/probe.py:ro --entrypoint python3 "$img" /probe.py 2>&1 | tail -n 1)
    case "$out" in *\"api_ok\":\ null* | *\"api_ok\":\ false*) ;; *\"row\":\ \{*) break ;; esac
    sleep 6
done
echo "lm-ps $(podman ps -a --format "{{.Names}}:{{.Status}}" | tr "\n" " ")"
printf "%s\n" "$out"
'
# shellcheck disable=SC2154,SC2016
_phase_provision_local_miner_api() {
    local port summary probe bound others row rowlog payload
    port=$(_ssh "jq -r '.api_port' /data/rigforge/config.json 2>/dev/null")
    if [ "$port" = 8081 ]; then ok "the built-in miner's API port is explicit in its rendered config (#4650)"; else bad "the built-in miner's API port is not the rendered 8081"; fi
    summary=$(_ssh 'f=$(find /data -maxdepth 6 -path "*masked/local-miner.json" 2>/dev/null | head -1); tok=$(jq -r .read_token "$f") && for _ in $(seq 1 30); do curl -fsS -m 5 -H "Authorization: Bearer $tok" http://127.0.0.1:8081/1/summary && exit 0; sleep 4; done; exit 1' 2>/dev/null)
    if jq -e '.hashrate.total | type == "array"' <<<"$summary" >/dev/null 2>&1; then
        ok "the built-in miner answers /1/summary on loopback with the dashboard's read credential (#4650)"
    else
        bad "the built-in miner did not answer /1/summary on the rendered port with the rendered read credential"
    fi
    bound=$(_ssh "ss -H -ltn 'sport = :8081' | awk '{print \$4}' | sort -u | tr '\n' ' '" 2>/dev/null)
    others=$(tr ' ' '\n' <<<"$bound" | sed '/^$/d' | grep -v '^127\.0\.0\.1:8081$' || true)
    if [ -n "${bound// /}" ] && [ -z "$others" ]; then
        ok "the built-in miner's API listens on 127.0.0.1 only, as rendered (api_bind) (#4650)"
    else
        bad "the built-in miner's API is not bound to 127.0.0.1 only: ${bound:-no listener}"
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
    payload=$(printf '%s' "$_LOCAL_MINER_ROW" | base64 | tr -d '\n')
    rowlog=$(_ssh "LM_PAYLOAD='$payload' LM_TRIES='${LM_PROBE_TRIES:-20}' bash -s" <<<"$_LOCAL_MINER_ROW_REMOTE" 2>/dev/null)
    row=$(tail -n 1 <<<"$rowlog")
    _ssh 'podman unpause dashboard >/dev/null 2>&1; true' >/dev/null 2>&1
    if [ "$(jq -r '.row.name // empty | length > 0' <<<"$row" 2>/dev/null)" = true ]; then
        ok "the proxy's own Workers row for the built-in miner is matched to the coordinator's endpoint and tagged (#4650)"
    else
        bad "no proxy row matched the built-in miner's endpoint (expected $(jq -c '.expected' <<<"$row" 2>/dev/null), proxy rows $(jq -c '.proxy' <<<"$row" 2>/dev/null | cut -c1-200)): $(tail -c 700 <<<"$rowlog" | tr '\n' '|')"
    fi
    if [ "$(jq -r '.row.ip' <<<"$row" 2>/dev/null)" = "this machine" ]; then
        ok "the built-in miner's row shows 'this machine', not a container-network address (#4650)"
    else
        bad "the built-in miner's row shows an address other than this machine"
    fi
    if [ "$(jq -r '.row.api_ok' <<<"$row" 2>/dev/null)" = true ] &&
        jq -e '.row.state | IN("mining_here", "on_backup", "not_connected")' <<<"$row" >/dev/null 2>&1 &&
        [ "$(jq -r '.row.hashrate_10s != null' <<<"$row" 2>/dev/null)" = true ]; then
        ok "the built-in miner's row carries its own telemetry and a known mining location: $(jq -c '.row | {state, api_ok}' <<<"$row" 2>/dev/null) (#4650)"
    else
        bad "the built-in miner's row has no telemetry or a known mining location: $(jq -c '.row | {state, api_ok, hashrate_10s}' <<<"$row" 2>/dev/null)"
    fi
}
