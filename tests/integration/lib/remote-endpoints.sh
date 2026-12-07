# shellcheck shell=bash
# Remote-node endpoint validation, forwarding and public-output masking.

valid_remote_host() { [[ -n "$1" && ${#1} -le 253 && "$1" != *[!A-Za-z0-9._:-]* ]]; }
valid_tcp_port() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }

add_remote_node_arg() { # <flag> <value>; appends to e2e's endpoint arrays
    local flag="$1" value="$2"
    case "$flag" in
    --remote-monero-host | --remote-tari-host)
        valid_remote_host "$value" && [[ "$value" != *:* ]] || return 1
        REMOTE_NODE_HOSTS+=("$value")
        ;;
    --remote-monero-rpc-port | --remote-monero-zmq-port)
        valid_tcp_port "$value" || return 1
        ;;
    *) return 1 ;;
    esac
    REMOTE_NODE_ARGS+=("$flag" "$value")
}

redact_remote_output() {
    local line host
    while IFS= read -r line; do
        line="$(printf '%s\n' "$line" | redact)"
        for host in "${REMOTE_NODE_HOSTS[@]:-}"; do
            [ -z "$host" ] || line="${line//"$host"/<redacted-endpoint>}"
        done
        printf '%s\n' "$line"
    done
}

# Optional RPC login for an external node that requires authentication (remote mode only). Sets
# REMOTE_LOGIN_OVERRIDES, or SKIP_REASON and a failure when the pair cannot ride the override
# program, which splits on whitespace, does not escape and types all-digit values as numbers.
REMOTE_LOGIN_OVERRIDES=""
# shellcheck disable=SC2034  # output globals read by lib.sh's resolve_overrides
remote_login_overrides() {
    local half
    REMOTE_LOGIN_OVERRIDES=""
    [ -n "${IT_REMOTE_MONERO_USERNAME:-}${IT_REMOTE_MONERO_PASSWORD:-}" ] || return 0
    for half in "${IT_REMOTE_MONERO_USERNAME:-}" "${IT_REMOTE_MONERO_PASSWORD:-}"; do
        [[ -n "$half" && "$half" != *[[:space:]\"\\]* && "$half" == *[!0-9-]* ]] && continue
        SKIP_REASON="IT_REMOTE_MONERO_USERNAME and IT_REMOTE_MONERO_PASSWORD must both be set, not all digits, without whitespace, quotes or backslashes"
        return 1
    done
    REMOTE_LOGIN_OVERRIDES=" monero.node_username=$IT_REMOTE_MONERO_USERNAME monero.node_password=$IT_REMOTE_MONERO_PASSWORD"
}
