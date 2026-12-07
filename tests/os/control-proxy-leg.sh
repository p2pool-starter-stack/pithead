#!/usr/bin/env bash
set -euo pipefail

proxy=http://127.0.0.1:12376
fail() {
    echo "control proxy leg: $*" >&2
    exit 1
}
code() {
    curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"
}
state() {
    podman inspect -f '{{.State.Status}}' "$1"
}
wait_state() {
    local name=$1 want=$2 deadline=$((SECONDS + 60))
    while [ "$SECONDS" -lt "$deadline" ]; do
        [ "$(state "$name")" = "$want" ] && return 0
        sleep 1
    done
    return 1
}
restore() {
    local name
    for name in p2pool xmrig-proxy; do
        podman start "$name" >/dev/null 2>&1 || true
    done
}
trap restore EXIT

for denied in \
    "POST /containers/create" \
    "POST /containers/p2pool/exec" \
    "POST /containers/p2pool/kill" \
    "POST /containers/p2pool/update" \
    "DELETE /containers/p2pool"; do
    method=${denied%% *}
    path=${denied#* }
    got=$(code -X "$method" -H 'Content-Type: application/json' -d '{}' "$proxy$path") || got=000
    [ "$got" = 403 ] || fail "$denied returned $got, want 403"
done
[ "$(state p2pool)" = running ] || fail "p2pool was disturbed by a denied request"

for name in p2pool xmrig-proxy; do
    [ "$(state "$name")" = running ] || fail "$name is not running before the stop"
    got=$(code -X POST "$proxy/containers/$name/stop") || got=000
    case "$got" in 204) ;; *) fail "stop $name returned $got" ;; esac
    wait_state "$name" exited || fail "$name did not stop through the proxy"
    got=$(code -X POST "$proxy/containers/$name/start") || got=000
    case "$got" in 204 | 304) ;; *) fail "start $name returned $got" ;; esac
    wait_state "$name" running || fail "$name did not start through the proxy"
done

trap - EXIT
echo 'control proxy leg: PASS'
