#!/usr/bin/env bash
set -Eeuo pipefail
WINDOW_SEC=${API_POLL_WINDOW_SEC:-3600}
QUIET_SEC=${API_POLL_QUIET_SEC:-300}
stage=initialization
trap 'printf "API poll guest failed at %s (line %s, exit %s)\n" "$stage" "$LINENO" "$?" >&2' ERR
cd /data/pithead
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
restore() { docker start docker-proxy docker-control dashboard >/dev/null 2>&1 || true; }
trap restore EXIT
api_lines() {
    journalctl -u podman.service --since "@$1" --until "@$2" -o cat --no-pager
}
count() {
    local lines
    lines=$(api_lines "$1" "$2")
    grep -cE "$3" <<<"$lines" || true
}
INSPECT='"GET [^" ]*/containers/[^/" ]+/json'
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
[ "$inspect" -gt 0 ] || {
    echo 'api-poll: no inspect lines while the dashboard ran; the journal reading is blind' >&2
    exit 1
}
api_lines "$t0" "$t1" | grep -oE "$INSPECT" | sed -E 's#.*/containers/([^/]+)/json#\1#' | sort | uniq -c | sed 's/^/api-poll: inspect-by-container /'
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
docker start dashboard >/dev/null
settle_healthy dashboard docker-proxy docker-control
stage=dashboard-health
collector=$(
    docker exec -i dashboard python3 - <<'PY'
import asyncio

from mining_dashboard.collector.containers import get_container_health


async def main():
    for name, entry in sorted((await get_container_health()).items()):
        print(name, entry.get("health") or "none")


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
trap - EXIT
echo 'api-poll: PASS'
