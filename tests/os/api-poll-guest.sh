#!/usr/bin/env bash
set -Eeuo pipefail
WINDOW_SEC=${API_POLL_WINDOW_SEC:-3600}
QUIET_SEC=${API_POLL_QUIET_SEC:-180}
stage=initialization
trap 'printf "API poll guest failed at %s (line %s, exit %s)\n" "$stage" "$LINENO" "$?" >&2' ERR
cd "${API_POLL_STACK_DIR:-/data/pithead}"
work=$(mktemp -d "$PWD/api-poll.XXXXXX")
chmod 755 "$work"
trap 'rm -rf "$work"' EXIT
image=$(docker inspect dashboard --format '{{.Config.Image}}')
[[ "$image" == */pithead-dashboard:* ]]
export PITHEAD_REGISTRY=${image%/pithead-dashboard:*} STACK_VERSION=${image##*:}
eval "$(docker inspect dashboard --format '{{range .Config.Env}}{{println .}}{{end}}' | sed -nE 's/^(PITHEAD_(VERSION|GIT_COMMIT|GIT_BRANCH|RELEASE))=([A-Za-z0-9._\/-]*)$/export \1=\3/p')"
running() { [ "$(docker inspect "$1" --format '{{.State.Running}}' 2>/dev/null || true)" = true ]; }
stayed_down() {
    local name
    for name in "$@"; do
        ! running "$name" || {
            printf 'api-poll: %s came back during its stopped window\n' "$name" >&2
            return 1
        }
    done
}
compose_dashboard() {
    docker compose -f docker-compose.yml "$@" up -d --no-deps --no-build --pull never dashboard </dev/null >/dev/null 2>"$work/compose.err" || {
        tail -c 600 "$work/compose.err" >&2
        return 1
    }
}
restore() {
    docker start docker-proxy docker-control >/dev/null 2>&1 || true
    compose_dashboard || true
    rm -rf "$work"
}
trap restore EXIT
api_lines() {
    journalctl -u podman.service --since "@$1" --until "@$2" -o cat --no-pager
}
count() {
    local lines
    lines=$(api_lines "$1" "$2") || return 1
    grep -cE "$3" <<<"$lines" || true
}
INSPECT='"GET [^" ]*/containers/[^/" ]+/json'
SWEEP='"GET [^" ]*/containers/tor/json.*aiohttp'
PING='"(GET|HEAD) [^" ]*/_ping'
STARTS='^Started .*Podman API'
healthy() { [ "$(docker inspect "$1" --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' 2>/dev/null || true)" = healthy ]; }
settle_healthy() {
    local tries name ready
    for ((tries = 0; tries < 60; tries++)); do
        ready=1
        for name in "$@"; do healthy "$name" || ready=0; done
        [ "$ready" = 0 ] || return 0
        sleep 10
    done
    return 1
}
ACCESS='"(GET|HEAD|POST|DELETE) [^"]*" [0-9]+ [0-9]+ "[^"]*" "[^"]*"'
clients() {
    local lines
    lines=$(api_lines "$1" "$2") || return 1
    grep -oE "$ACCESS" <<<"$lines" |
        sed -E 's/^"([A-Z]+) ([^ ?"]*)[^"]*" [0-9]+ [0-9]+ "[^"]*" "([^"]*)"$/\1 \2 client=\3/; s/[0-9a-f]{64}/ID/' |
        sort | uniq -c | sort -rn | sed -n "s/^/api-poll: $3 /; 1,30p"
}
run_mode() {
    local mode=$1 ttl=$2 seen
    sed "s/^HEALTH_CACHE_TTL_SEC = .*/HEALTH_CACHE_TTL_SEC = $ttl/" "$work/containers.orig" >"$work/containers-$mode.py"
    grep -qx "HEALTH_CACHE_TTL_SEC = $ttl" "$work/containers-$mode.py"
    cat >"$work/$mode.yml" <<YAML
services:
  dashboard:
    environment:
      - DASHBOARD_FAIL_CLOSED=true
    volumes:
      - $work/data_service.py:/app/mining_dashboard/service/data_service.py:ro
      - $work/containers-$mode.py:/app/mining_dashboard/collector/containers.py:ro
YAML
    chmod 644 "$work"/*.py "$work"/*.yml
    compose_dashboard -f "$work/$mode.yml"
    settle_healthy dashboard docker-proxy docker-control
    seen=$(docker exec dashboard python3 -c 'from mining_dashboard.collector.containers import HEALTH_CACHE_TTL_SEC as t; print(t)' </dev/null)
    [ "$seen" = "$ttl" ]
    sleep 120
}
measure() {
    local mode=$1 t0 t1 ping starts
    t0=$(date +%s)
    sleep "$WINDOW_SEC"
    t1=$(date +%s)
    inspect=$(count "$t0" "$t1" "$INSPECT")
    sweeps=$(count "$t0" "$t1" "$SWEEP")
    ping=$(count "$t0" "$t1" "$PING")
    starts=$(count "$t0" "$t1" "$STARTS")
    printf 'api-poll: %s window=%ss inspect=%s sweeps=%s ping=%s service_starts=%s\n' "$mode" "$((t1 - t0))" "$inspect" "$sweeps" "$ping" "$starts"
    [ "$sweeps" -gt 0 ] || {
        echo 'api-poll: no dashboard sweep in the journal while the dashboard ran; the reading is blind' >&2
        return 1
    }
    clients "$t0" "$t1" "$mode"
}
stage=stack-healthy
settle_healthy dashboard docker-proxy docker-control
stage=prepare
docker exec dashboard cat /app/mining_dashboard/collector/containers.py </dev/null >"$work/containers.orig"
docker exec dashboard cat /app/mining_dashboard/service/data_service.py </dev/null >"$work/data_service.orig"
sed -e '/^ *if self\.miner_released:$/{N;s/if self\.miner_released:\(\n *await self\._update_mining_guard(\)/if True:\1/;}' \
    -e '/^ *await self\._apply_worker_rejection(monero_down, tari_down)$/d' \
    "$work/data_service.orig" >"$work/data_service.py"
[ "$(grep -A1 '^ *if True:$' "$work/data_service.py" | grep -c '_update_mining_guard(')" = 1 ]
stage=window-before
run_mode before 0
measure before
before=$sweeps before_inspect=$inspect
stage=window-after
run_mode after "$(sed -n 's/^HEALTH_CACHE_TTL_SEC = //p' "$work/containers.orig")"
measure after
printf 'api-poll: inspect lines before=%s after=%s sweeps before=%s after=%s\n' "$before_inspect" "$inspect" "$before" "$sweeps"
[ "$((sweeps * 100))" -le "$((before * 80))" ] || {
    echo 'api-poll: the shared snapshot did not cut the sweeps by a fifth' >&2
    exit 1
}
stage=dashboard-stopped
docker stop dashboard >/dev/null
sleep 5
t2=$(date +%s)
sleep "$QUIET_SEC"
t3=$(date +%s)
stayed_down dashboard
quiet_inspect=$(count "$t2" "$t3" "$INSPECT")
quiet_ping=$(count "$t2" "$t3" "$PING")
printf 'api-poll: dashboard-stopped window=%ss inspect=%s ping=%s\n' "$((t3 - t2))" "$quiet_inspect" "$quiet_ping"
[ "$quiet_inspect" -eq 0 ] || {
    echo 'api-poll: inspect lines continued with the dashboard stopped' >&2
    exit 1
}
[ "$quiet_ping" -gt 0 ] || {
    echo 'api-poll: no _ping lines with the proxies running; the journal reading is blind' >&2
    exit 1
}
stage=proxies-stopped
docker stop docker-proxy docker-control >/dev/null
sleep 5
t4=$(date +%s)
sleep 120
t5=$(date +%s)
stayed_down dashboard docker-proxy docker-control
silent_ping=$(count "$t4" "$t5" "$PING")
silent_inspect=$(count "$t4" "$t5" "$INSPECT")
printf 'api-poll: proxies-stopped window=%ss inspect=%s ping=%s\n' "$((t5 - t4))" "$silent_inspect" "$silent_ping"
[ "$silent_ping" -eq 0 ] && [ "$silent_inspect" -eq 0 ] || {
    echo 'api-poll: engine API requests continued with the dashboard and both proxies stopped' >&2
    exit 1
}
stage=restore
docker start docker-proxy docker-control >/dev/null
compose_dashboard
settle_healthy dashboard docker-proxy docker-control
stage=dashboard-health
collector=$(
    docker exec -i dashboard python3 - <<'PY'
import asyncio

from mining_dashboard.collector.containers import MONITORED_CONTAINERS, get_container_health


async def main():
    states = await get_container_health()
    for name in MONITORED_CONTAINERS:
        print(name, states.get(name, {}).get("health") or "none")


asyncio.run(main())
PY
)
stage=podman-health
reported=0
while read -r name; do
    status=$(docker inspect "$name" --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}')
    [ -n "$status" ] || continue
    seen=$(awk -v n="$name" '$1 == n {print $2}' <<<"$collector")
    printf 'api-poll: %s podman=%s dashboard=%s\n' "$name" "$status" "${seen:-unmonitored}"
    [ -n "$seen" ] || continue
    [ "$seen" != none ]
    reported=$((reported + 1))
done < <(docker ps --format '{{.Names}}')
[ "$reported" -gt 0 ]
grep -q '^dashboard ' <<<"$collector"
rm -rf "$work"
trap - EXIT
echo 'api-poll: PASS'
