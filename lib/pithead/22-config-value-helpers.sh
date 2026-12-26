# True if $1 is a plausible hostname or IP literal — i.e. only the characters a host can contain
# (letters, digits, dot, hyphen, colon for IPv6). Used to validate dashboard.host before it's
# rendered into the Caddyfile site address: anything with whitespace, a newline, or Caddy-significant
# characters ({ } /) could break or inject into the generated Caddyfile. Length-capped at 253 (#558),
# mirroring the worker-host charset check elsewhere in this file (resolve_worker_target's host
# guard, validate_worker_endpoints) — the max length of a DNS name.
is_valid_host() {
    [[ "$1" =~ ^[A-Za-z0-9.:_-]{1,253}$ ]]
}

payout_host_off_tor() {
    local host="${1,,}"
    host="${host%.}"
    case "$host" in
    localhost | *.localhost | *.local | *.lan | *.internal | *.home.arpa | ::* | 0:* | fc*:* | fd*:* | fe[89ab]*:*) return 0 ;;
    esac
    if [[ "$host" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        local a=$((10#${BASH_REMATCH[1]})) b=$((10#${BASH_REMATCH[2]}))
        [ "$a" -eq 0 ] || [ "$a" -eq 10 ] || [ "$a" -eq 127 ] && return 0
        [ "$a" -eq 169 ] && [ "$b" -eq 254 ] && return 0
        [ "$a" -eq 172 ] && [ "$b" -ge 16 ] && [ "$b" -le 31 ] && return 0
        [ "$a" -eq 192 ] && [ "$b" -eq 168 ] && return 0
        [ "$a" -eq 100 ] && [ "$b" -ge 64 ] && [ "$b" -le 127 ] && return 0
        return 1
    fi
    case "$host" in *.* | *:*) return 1 ;; esac
    return 0
}

is_private_ip_literal() {
    python3 -I -c '
import ipaddress, sys
try:
    a = ipaddress.ip_address(sys.argv[1])
except ValueError:
    sys.exit(1)
a = getattr(a, "ipv4_mapped", None) or a
sys.exit(not (a.is_private or a in ipaddress.ip_network("100.64.0.0/10")))
' "$1"
}

monero_remote_host_refusal() {
    ! is_private_ip_literal "$1" || return 1
    printf '%s "%s" is not a private IP address (10.x, 172.16-31.x, 192.168.x or 100.64-127.x). Set the private IP address of the node.' "${2:-monero.remote.host}" "$1"
}

require_private_monero_host() {
    local refusal
    refusal=$(monero_remote_host_refusal "$2" "$1") || return 0
    [ "${PITHEAD_CONFIG_SET:-0}" != 1 ] || [ "${PITHEAD_CONFIG_RESTORED:-0}" = 1 ] || error "$refusal"
    warn "$refusal"
}

validate_monero_remote_host() {
    is_valid_host "$MONERO_REMOTE_HOST" || error "monero.remote.host must be a hostname or IP literal (letters, digits, and . : _ - only, ≤253 chars). Got \"$MONERO_REMOTE_HOST\"."
    require_private_monero_host monero.remote.host "$MONERO_REMOTE_HOST"
    if [ "$PAYOUT_CONFIRM_ENABLED" = true ] && [ "$(profile_name)" = privacy ] && payout_host_off_tor "$MONERO_REMOTE_HOST"; then
        error "monero.view_key is set but the Privacy profile scans payouts only through Tor, and Tor cannot reach monero.remote.host \"$MONERO_REMOTE_HOST\" (private or local address). Switch profile or unset monero.view_key."
    fi
}

require_hashable_password() {
    local bytes
    bytes=$(printf '%s' "$1" | wc -c | tr -d '[:space:]')
    [ "$bytes" -le 72 ] || error "dashboard.auth.password is $bytes bytes; the dashboard login hash accepts at most 72 bytes. Shorten it — a non-ASCII character costs two to four bytes."
}

is_valid_port() {
    [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$1" -le 65535 ]
}

# Best-effort detection of the host's IANA timezone (Linux + macOS), used as the dashboard
# default when dashboard.timezone is "auto"/unset. Falls back to Etc/UTC if it can't tell.
detect_host_timezone() {
    local tz="" link
    # 1) Explicit TZ in the environment wins.
    if [ -n "${TZ:-}" ]; then
        tz="$TZ"
    # 2) systemd hosts.
    elif command -v timedatectl >/dev/null 2>&1; then
        tz=$(timedatectl show -p Timezone --value 2>/dev/null || true)
    fi
    # 3) Debian/Ubuntu file.
    [ -z "$tz" ] && [ -r /etc/timezone ] && tz=$(cat /etc/timezone 2>/dev/null || true)
    # 4) /etc/localtime symlink (works on Linux + macOS): .../zoneinfo/<Area/City>.
    if [ -z "$tz" ] && [ -L /etc/localtime ]; then
        link=$(readlink /etc/localtime 2>/dev/null || true)
        tz=${link##*/zoneinfo/}
        [ "$tz" = "$link" ] && tz="" # prefix not found -> unusable
    fi
    # Sanity-check it looks like an IANA zone (Area/City, UTC, Etc/GMT+5, ...); else UTC.
    if [ -n "$tz" ] && [[ "$tz" =~ ^[A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)*$ ]]; then
        printf '%s' "$tz"
    else
        printf '%s' "Etc/UTC"
    fi
}
