# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
resolve_reserved_node_hosts() {
    local v addr ip4='^[0-9]{1,3}(\.[0-9]{1,3}){3}$'
    for v in PITHEAD_OS_MONERO_NODE_HOST PITHEAD_OS_TARI_NODE_HOST; do
        [ -n "${!v:-}" ] && ! [[ "${!v}" =~ $ip4 ]] || continue
        addr=$(getent ahostsv4 "${!v}" 2>/dev/null | awk 'NR == 1 { print $1 }')
        [[ "$addr" =~ $ip4 ]] || echo "refusing to run: $v does not resolve to an IPv4 address on this host, and the product accepts only a private IP literal" >&2
        [[ "$addr" =~ $ip4 ]] || exit 2
        export "$v=$addr"
    done
}
