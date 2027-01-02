#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
if ! docker info >/dev/null 2>&1; then
    echo "SKIP: no docker daemon"
    [ -z "${CI:-}" ]
    exit
fi
echo "== the socket proxies accept only what the shipped rules allow =="
CONFIG=$(docker compose -f "$ROOT/docker-compose.yml" config --no-interpolate --format json)
IMAGE=${SOCKET_PROXY_IMAGE:-$(jq -r '.services["docker-proxy"].image' <<<"$CONFIG")}
NAME="socket-proxy-rules-$$"
cleanup() {
    docker rm -f "$NAME-fake" "$NAME-docker-proxy" "$NAME-docker-control" >/dev/null 2>&1 || true
    docker volume rm "$NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# shellcheck disable=SC2016
docker run -d --name "$NAME-fake" --user 0 -v "$NAME:/fake" --entrypoint sh "$IMAGE" -c 'printf "%s\n" \
    defaults " mode http" " timeout connect 5s" " timeout client 5s" " timeout server 5s" \
    "frontend fake" " bind unix@/fake/docker.sock mode 666" " http-request return status 200" >/tmp/fake.cfg
    exec haproxy -db -f /tmp/fake.cfg' >/dev/null
for _ in {1..30}; do
    docker exec "$NAME-fake" test -S /fake/docker.sock 2>/dev/null && break
    sleep 1
done

start_proxy() {
    local args=() line
    while IFS= read -r line; do args+=("$line"); done < <(jq -r --arg s "$1" --arg v "$NAME" '.services[$s] |
        (.environment[]? | "-e", .),
        (if .read_only then "--read-only" else empty end),
        (.tmpfs[]? | "--tmpfs", .),
        (.cap_drop[]? | "--cap-drop", .),
        (.security_opt[]? | "--security-opt", .),
        "--memory", (.mem_limit | tostring),
        (.volumes[] | "--mount", if .target == "/var/run/docker.sock"
            then "type=volume,src=\($v),dst=\(.target),volume-subpath=docker.sock,readonly=\(.read_only // false)"
            else "type=bind,src=\(.source),dst=\(.target),readonly=\(.read_only // false)" end)' <<<"$CONFIG")
    local publish=127.0.0.1::2375
    [ -z "${PITHEAD_TEST_HOST:-}" ] || publish=2375
    docker run -d --name "$NAME-$1" -p "$publish" "${args[@]}" "$IMAGE" >/dev/null
}

status() {
    local how=(-X "$1")
    [ "$1" != HEAD ] || how=(--head)
    curl -s --path-as-is --max-time 5 -o /dev/null -w '%{http_code}' "${how[@]}" "$BASE$2" || true
}

fails=0 rows=0
check() {
    local got
    got=$(status "$2" "$3")
    rows=$((rows + 1))
    [ "$got" = "$1" ] && return 0
    echo "  ✗ $SERVICE: $2 $3 answered $got, expected $1"
    fails=$((fails + 1))
}

libpod=(/libpod/_ping /libpod/version /libpod/events /libpod/containers/json /libpod/containers/showmounted
    /libpod/containers/create /libpod/play/kube /v5.4.0/libpod/containers/p2pool/healthcheck)
for verb in healthcheck json exists start stop exec kill; do libpod+=("/libpod/containers/p2pool/$verb"); done

for SERVICE in docker-proxy docker-control; do
    start_proxy "$SERVICE"
    port=$(docker port "$NAME-$SERVICE" 2375/tcp | head -n 1)
    BASE="http://${PITHEAD_TEST_HOST:-127.0.0.1}:${port##*:}"
    for _ in {1..30}; do
        [ "$(status GET /_ping)" = 200 ] && break
        sleep 1
    done
    check 200 GET /_ping
    check 200 HEAD /_ping
    if [ "$SERVICE" = docker-proxy ]; then
        for name in monerod tor p2pool; do check 200 GET "/containers/$name/json"; done
        check 200 GET "/containers/p2pool/logs?stdout=1&stderr=1&tail=100&since=1"
        check 403 POST /containers/p2pool/start
        check 403 POST /containers/p2pool/stop
    else
        for name in p2pool xmrig-proxy tor monerod; do
            check 200 POST "/containers/$name/start"
            check 200 POST "/containers/$name/stop?t=10"
        done
        check 403 GET /containers/p2pool/json
        check 403 GET /containers/p2pool/logs
    fi
    for method in GET HEAD POST PUT DELETE; do
        for path in "${libpod[@]}" /images/json /images/create /volumes /volumes/create /secrets /secrets/create; do
            check 403 "$method" "$path"
        done
        case "$SERVICE $method" in "docker-proxy GET" | "docker-proxy HEAD") continue ;; esac
        for path in /containers/create /containers/p2pool/kill /containers/p2pool/exec /exec/abc/start; do
            check 403 "$method" "$path"
        done
    done
    log=$(docker logs "$NAME-$SERVICE" 2>&1)
    rows=$((rows + 1))
    case $log in
    *'missing timeouts'*)
        echo "  ✗ $SERVICE: HAProxy warns that a backend has no timeout"
        fails=$((fails + 1))
        ;;
    *'Loading success'*) ;;
    *)
        echo "  ✗ $SERVICE: the start-up log does not show HAProxy loading the rules"
        fails=$((fails + 1))
        ;;
    esac
done

if [ "$fails" -ne 0 ]; then
    echo "✗ socket proxy rules: $fails of $rows checks failed ($IMAGE)"
    exit 1
fi
echo "✓ socket proxy rules: $rows checks passed ($IMAGE)"
