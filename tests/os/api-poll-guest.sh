#!/usr/bin/env bash
set -Eeuo pipefail
WINDOW_SEC=${API_POLL_WINDOW_SEC:-3600}
QUIET_SEC=${API_POLL_QUIET_SEC:-300}
stage=initialization
trap 'printf "API poll guest failed at %s (line %s, exit %s)\n" "$stage" "$LINENO" "$?" >&2' ERR
cd /data/pithead
ctl() {
    local verb=$1 name
    shift
    for name in "$@"; do
        if systemctl cat "$name.service" >/dev/null 2>&1; then
            systemctl "$verb" "$name.service"
        else
            docker "$verb" "$name" >/dev/null
        fi
    done
}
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
restore() { ctl start docker-proxy docker-control dashboard >/dev/null 2>&1 || true; }
trap restore EXIT
api_lines() {
    journalctl -u podman.service --since "@$1" --until "@$2" -o cat --no-pager 2>/dev/null || true
}
count() {
    local since=$1 until=$2 pattern=$3
    api_lines "$since" "$until" | grep -cE "$pattern" || true
}
INSPECT='"GET [^" ]*/containers/[^/" ]+/json'
PING='"(GET|HEAD) [^" ]*/_ping'
STARTS='^Started .*Podman API'
healthy() { [ "$(docker inspect "$1" --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' 2>/dev/null || true)" = healthy ]; }
wait_healthy() {
    local name
    for name in "$@"; do healthy "$name" || return 1; done
}
settle_healthy() {
    local tries
    for ((tries = 0; tries < 60; tries++)); do
        wait_healthy "$@" && return 0
        sleep 10
    done
    return 1
}
stage=stack-healthy
settle_healthy dashboard docker-proxy docker-control
sleep 60
stage=window
t0=$(date +%s)
sleep "$WINDOW_SEC"
t1=$(date +%s)
inspect=$(count "$t0" "$t1" "$INSPECT")
ping=$(count "$t0" "$t1" "$PING")
starts=$(count "$t0" "$t1" "$STARTS")
printf 'api-poll: window=%ss inspect=%s ping=%s service_starts=%s\n' "$((t1 - t0))" "$inspect" "$ping" "$starts"
api_lines "$t0" "$t1" | grep -oE "$INSPECT" | sed -E 's#.*/containers/([^/]+)/json#\1#' | sort | uniq -c | sed 's/^/api-poll: inspect-by-container /'
[ "$inspect" -gt 0 ] || {
    echo 'api-poll: no inspect lines while the dashboard ran; the journal reading is blind' >&2
    exit 1
}
stage=dashboard-stopped
ctl stop dashboard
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
stage=proxies-stopped
ctl stop docker-proxy docker-control
sleep 5
t4=$(date +%s)
sleep 120
t5=$(date +%s)
stayed_down dashboard docker-proxy docker-control
silent_ping=$(count "$t4" "$t5" "$PING")
silent_inspect=$(count "$t4" "$t5" "$INSPECT")
printf 'api-poll: proxies-stopped window=%ss inspect=%s ping=%s\n' "$((t5 - t4))" "$silent_inspect" "$silent_ping"
[ "$silent_inspect" -eq 0 ] || {
    echo 'api-poll: inspect lines continued with the dashboard and both proxies stopped' >&2
    exit 1
}
stage=restore
ctl start docker-proxy docker-control
ctl start dashboard
settle_healthy dashboard docker-proxy docker-control
stage=podman-health
reported=0
while read -r name; do
    has=$(docker inspect "$name" --format '{{if .Config.Healthcheck}}{{len .Config.Healthcheck.Test}}{{else}}0{{end}}' 2>/dev/null || echo 0)
    [ "$has" != 0 ] || continue
    status=$(docker inspect "$name" --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}')
    printf 'api-poll: podman inspect %s health=%s\n' "$name" "${status:-none}"
    [ -n "$status" ] || exit 1
    reported=$((reported + 1))
done < <(docker ps --format '{{.Names}}')
[ "$reported" -gt 0 ]
stage=dashboard-health
docker exec -i dashboard python3 - <<'PY'
import asyncio
import sys

from mining_dashboard.collector.containers import get_cached_container_health, get_container_health


async def main():
    fresh = await get_container_health()
    cached = await get_cached_container_health()
    names = sorted(name for name, entry in fresh.items() if entry.get("health"))
    print("api-poll: dashboard container health", " ".join(f"{n}={fresh[n]['health']}" for n in names))
    if not names or "dashboard" not in fresh or set(cached) != set(fresh):
        sys.exit(1)


asyncio.run(main())
PY
trap - EXIT
echo 'api-poll: PASS'
