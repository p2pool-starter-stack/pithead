# True if $1 is a plausible hostname or IP literal — i.e. only the characters a host can contain
# (letters, digits, dot, hyphen, colon for IPv6). Used to validate dashboard.host before it's
# rendered into the Caddyfile site address: anything with whitespace, a newline, or Caddy-significant
# characters ({ } /) could break or inject into the generated Caddyfile. Length-capped at 253 (#558),
# mirroring the worker-host charset check elsewhere in this file (resolve_worker_target's host
# guard, validate_worker_endpoints) — the max length of a DNS name.
is_valid_host() {
    [[ "$1" =~ ^[A-Za-z0-9.:_-]{1,253}$ ]]
}

ip_literal_class() {
    python3 -I -c '
import ipaddress, sys
v = sys.argv[1]
if not v or v != v.strip() or "%" in v or "/" in v:
    print("name")
    sys.exit(0)
try:
    a = ipaddress.ip_address(v)
except ValueError:
    print("name")
    sys.exit(0)
if a.version == 4 and str(a) != v:
    print("name")
    sys.exit(0)
if a.version == 6 and a.ipv4_mapped is not None:
    a = a.ipv4_mapped
nets = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "fc00::/7"]
print(("private " if any(a.version == ipaddress.ip_network(n).version and a in ipaddress.ip_network(n) for n in nets) else "other ") + str(a))
' "$1" 2>/dev/null || echo name
}

is_private_ip_literal() { [[ "$(ip_literal_class "$1")" == "private "* ]]; }

REMOTE_NODE_REFUSAL_TEXT="hostname no longer allowed, use an IP literal"
REMOTE_NODE_OTHER_TEXT="only a private IP literal is allowed, not a public or reserved address"

remote_node_refusal() {
    local why="is not a private IP address: $REMOTE_NODE_REFUSAL_TEXT" msg
    case "$(ip_literal_class "$2")" in
    "other "*) why="is not a private IP address: $REMOTE_NODE_OTHER_TEXT" ;;
    "private "*) why="is this machine or the stack's own network" ;;
    esac
    msg="$1.remote.host \"$2\" $why (10.x, 172.16-31.x, 192.168.x, 100.64-127.x or fc00::/7). Set the private IP address of the node."
    if [ "${PITHEAD_CONFIG_SET:-0}" = 1 ] && [ "${PITHEAD_CONFIG_RESTORED:-0}" != 1 ]; then error "$msg"; fi
    REMOTE_NODE_MIGRATION="${REMOTE_NODE_MIGRATION:+$REMOTE_NODE_MIGRATION,}$1"
    warn "$msg The node counts as down until then." || true
}

remote_node_hosts_fp() {
    jq -c '[.monero.remote.host, .tari.remote.host]' "$CONFIG_FILE" 2>/dev/null | sha256_hex
}

remote_node_hosts_restored() {
    [ -n "$(env_get REMOTE_NODE_MIGRATION)" ] && [ "$(env_get REMOTE_NODE_MIGRATION_FP)" = "$(remote_node_hosts_fp)" ]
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
