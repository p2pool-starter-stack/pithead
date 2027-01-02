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

REMOTE_LOGIN_OVERRIDES=""
REMOTE_LOGIN_SCENARIO=""
# shellcheck disable=SC2034
remote_login_overrides() {
    local half
    REMOTE_LOGIN_OVERRIDES=""
    REMOTE_LOGIN_SCENARIO="${IT_CURRENT_SCENARIO:-}"
    [ -n "${IT_REMOTE_MONERO_USERNAME:-}${IT_REMOTE_MONERO_PASSWORD:-}" ] || return 0
    for half in "${IT_REMOTE_MONERO_USERNAME:-}" "${IT_REMOTE_MONERO_PASSWORD:-}"; do
        [[ -n "$half" && "$half" != *[[:space:][:cntrl:]\"\\*?[]* && "$half" == *[!0-9-]* && ! "$half" =~ ^(true|false|null)$ ]] && continue
        SKIP_REASON="IT_REMOTE_MONERO_USERNAME and IT_REMOTE_MONERO_PASSWORD must both be set, not all digits, true, false or null, without whitespace, control characters, quotes, backslashes or glob characters (* ? [)"
        return 1
    done
    [[ "$IT_REMOTE_MONERO_USERNAME" != -* && "$IT_REMOTE_MONERO_USERNAME" != *:* ]] || {
        SKIP_REASON="IT_REMOTE_MONERO_USERNAME must not start with a dash or contain a colon"
        return 1
    }
    REMOTE_LOGIN_OVERRIDES=" monero.node_username=$IT_REMOTE_MONERO_USERNAME monero.node_password=$IT_REMOTE_MONERO_PASSWORD"
}

assert_remote_login_rendered() {
    [ -n "$REMOTE_LOGIN_OVERRIDES" ] && [ "${1:-}" = "$REMOTE_LOGIN_SCENARIO" ] || return 0
    local verdict
    verdict="$(printf '%s\n%s\n' "$IT_REMOTE_MONERO_USERNAME" "$IT_REMOTE_MONERO_PASSWORD" | rx "$(monero_login_sh)"'
        IFS= read -r want_u; IFS= read -r want_p;
        if [ "$u" = "$want_u" ]; then printf "username=matches"; else printf "username=differs"; fi;
        if [ "$p" = "$want_p" ]; then printf " password=matches"; else printf " password=differs"; fi' --stdin 2>/dev/null)"
    if [ "$verdict" = "username=matches password=matches" ]; then
        it_pass "the rendered node login equals the supplied pair"
    else
        it_fail "the rendered node login equals the supplied pair" "${verdict:-the rendered login could not be read}"
    fi
}
