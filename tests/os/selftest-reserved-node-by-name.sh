#!/usr/bin/env bash
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() {
    echo "selftest-reserved-node-by-name: FAIL: $*" >&2
    exit 1
}
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$2" in\nbench.example) echo "192.168.7.9 STREAM bench.example" ;;\nesac\n' >"$TMP/getent"
chmod +x "$TMP/getent"
resolve() (
    local a
    export PATH="$TMP:$PATH" OS_RUN_SUITE=1 PITHEAD_OS_PAYOUT_MONERO=m PITHEAD_OS_PAYOUT_TARI=t
    for a in "$@"; do export "${a%%=*}=${a#*=}"; done
    # shellcheck source=tests/os/lib/core.sh
    source "$HERE/lib/core.sh" || exit 99
    trap - EXIT
    have() { return 0; }
    "${CALL:-resolve_reserved_node_hosts}" || exit $?
    printf '%s %s' "${PITHEAD_OS_MONERO_NODE_HOST:-}" "${PITHEAD_OS_TARI_NODE_HOST:-}"
)
[ "$(resolve PITHEAD_OS_MONERO_NODE_HOST=10.0.0.5 PITHEAD_OS_TARI_NODE_HOST=)" = "10.0.0.5 " ] || fail "a literal changed"
[ "$(resolve PITHEAD_OS_MONERO_NODE_HOST=bench.example PITHEAD_OS_TARI_NODE_HOST=bench.example)" = "192.168.7.9 192.168.7.9" ] || fail "a name was not resolved to its IPv4 address"
out=$(resolve PITHEAD_OS_TARI_NODE_HOST=missing.example 2>&1)
rc=$?
[ "$rc" = 2 ] || fail "an unresolvable name was accepted (rc $rc)"
case "$out" in *"does not resolve to an IPv4 address"*) ;; *) fail "the refusal does not say why" ;; esac
out=$(CALL=require_host resolve PITHEAD_OS_TARI_NODE_HOST=missing.example 2>&1)
case "$out" in *"does not resolve to an IPv4 address"*) ;; *) fail "the host checks do not resolve the node names" ;; esac
[ -z "$(resolve 2>&1)" ] || [ "$(resolve)" = " " ] || fail "nothing set must stay unset"
echo "selftest-reserved-node-by-name: PASS"
