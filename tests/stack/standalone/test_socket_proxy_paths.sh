#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
IMAGE="${1:-}"
if [ -z "$IMAGE" ]; then
    IMAGE=pithead-socket-proxy:paths-test
    docker build -q -t "$IMAGE" "$ROOT/build/socket-proxy" >/dev/null
fi
BASE="$(awk '/^FROM /{print $2; exit}' "$ROOT/build/socket-proxy/Dockerfile")"
NAME="pithead-socket-proxy-paths-$$"
trap 'docker rm -f "$NAME" >/dev/null 2>&1 || true' EXIT
fails=0
url=""

check() {
    if [ "$2" = "$3" ]; then echo "  ✓ $1"; else
        echo "  ✗ $1 (got $2, want $3)"
        fails=$((fails + 1))
    fi
}

status() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X "$1" "$url$2" || true; }

verdict() {
    local code
    code="$(status "$1" "$2")"
    case "$code" in 403) echo denied ;; 503) echo allowed ;; *) echo "http-$code" ;; esac
}

start_proxy() {
    local image="$1" service="$2" setting env_args=()
    for setting in $(sed -n 's/^Environment=//p' "$ROOT/os/quadlet/$service.container"); do
        env_args+=(-e "$setting")
    done
    [ "${#env_args[@]}" -gt 0 ] || { echo "no settings found for $service" >&2 && exit 1; }
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    docker run -d --name "$NAME" "${env_args[@]}" -p 127.0.0.1::2375 "$image" >/dev/null
    url="http://$(docker port "$NAME" 2375/tcp | head -n1)"
    for _ in $(seq 1 60); do
        [ "$(status GET /_probe)" = 000 ] || return 0
        sleep 0.5
    done
    docker logs "$NAME" >&2
    echo "$service from $image never answered" >&2
    exit 1
}

probe() {
    local image="$1" libpod="$2" label="$3" path

    start_proxy "$image" docker-proxy
    check "$label read proxy still allows the Docker container list" "$(verdict GET /v1.45/containers/json)" allowed
    for path in /libpod/containers/json /v5.0.0/libpod/containers/json /v5.0.0/libpod/containers/x/logs; do
        check "$label read proxy: GET $path is $libpod" "$(verdict GET "$path")" "$libpod"
    done

    start_proxy "$image" docker-control
    check "$label control proxy still allows a Docker container start" "$(verdict POST /v1.45/containers/x/start)" allowed
    for path in /libpod/containers/x/start /v5.0.0/libpod/containers/x/start /v5.0.0/libpod/containers/x/stop; do
        check "$label control proxy: POST $path is $libpod" "$(verdict POST "$path")" "$libpod"
    done
}

echo "== socket proxy: the built image refuses Podman's own API =="
probe "$IMAGE" denied built
echo "== control: the unrestricted upstream base accepts those paths =="
probe "$BASE" allowed upstream

[ "$fails" -eq 0 ] || exit 1
