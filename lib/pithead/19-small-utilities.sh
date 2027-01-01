# --- Small Utilities ---

# Render a value for Compose's dotenv parser. Keep ordinary values unquoted so routine renders do
# not churn; double-quote and escape only values whose bytes Compose would otherwise interpret.
dotenv_render_value() {
    local value="$1"
    case "$value" in
    *'$'* | *'"'* | *"'"* | *\\* | [[:space:]]* | *[[:space:]] | *[[:space:]]#* | \
        *$'\t'* | *$'\n'* | *$'\r'*)
        value=${value//\\/\\\\}
        value=${value//\"/\\\"}
        value=${value//\$/\$\$}
        value=${value//$'\n'/\\n}
        value=${value//$'\r'/\\r}
        value=${value//$'\t'/\\t}
        printf '"%s"' "$value"
        ;;
    *) printf '%s' "$value" ;;
    esac
}

# Decode the double-quoted subset emitted above. Unquoted values retain the historical raw read.
dotenv_decode_value() {
    local value="$1" out="" char
    if [[ "$value" == \"*\" ]]; then
        value=${value:1:${#value}-2}
        while [ -n "$value" ]; do
            char=${value:0:1}
            value=${value:1}
            if [ "$char" = "\\" ] && [ -n "$value" ]; then
                char=${value:0:1}
                value=${value:1}
                case "$char" in n) char=$'\n' ;; r) char=$'\r' ;; t) char=$'\t' ;; esac
            elif [ "$char" = '$' ] && [[ "$value" == '$'* ]]; then
                value=${value:1}
            fi
            out+="$char"
        done
        value="$out"
    fi
    case "${2:-}" in
    *_DIR)
        case "$value" in
        *$'\r'* | *$'\n'*) error "Directory values in .env must not contain CR or LF." ;;
        esac
        ;;
    esac
    printf '%s' "$value"
}

# Read a single KEY=value from an env file (value may contain '=').
# Tolerant of a missing key / missing file under `set -e` + `pipefail`.
env_get_file() {
    local file="$1" key="$2" line
    [ -f "$file" ] || return 0
    line=$(grep -E "^$key=" "$file" 2>/dev/null) || true
    line=${line%%$'\n'*}
    dotenv_decode_value "${line#*=}" "$key"
}

env_get() { env_get_file "$ENV_FILE" "$1"; }

compose_project_name() {
    local project="" assignment rc=0
    if [ "${COMPOSE_PROJECT_NAME+x}" = x ]; then
        project=$COMPOSE_PROJECT_NAME
    elif [ -e "${ENV_FILE:-.env}" ]; then
        assignment=$(grep -E '^[[:space:]]*(export[[:space:]]+)?COMPOSE_PROJECT_NAME([^a-zA-Z0-9_]|$)' "${ENV_FILE:-.env}") || rc=$?
        [ "$rc" -le 1 ] || return 1
        if [ -n "$assignment" ]; then
            if [[ "$assignment" != COMPOSE_PROJECT_NAME=* || "$assignment" == *$'\n'* ]]; then
                warn "Use one literal COMPOSE_PROJECT_NAME assignment in the environment file."
                return 1
            fi
            project=${assignment#COMPOSE_PROJECT_NAME=}
            case "$project" in \'*\' | \"*\") project=${project:1:${#project}-2} ;; esac
        fi
    fi
    project=${project:-pithead}
    if ! [[ "$project" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
        warn "COMPOSE_PROJECT_NAME must be a literal lowercase Compose project name."
        return 1
    fi
    printf '%s' "$project"
}

normalize_bool() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
    true | 1 | yes | on) printf 'true' ;;
    *) printf 'false' ;;
    esac
}

config_bool() {
    local fallback
    fallback=$(profile_default "${1#.}" "$2" "${3:-$CONFIG_FILE}") || return 1
    jq -r "if $1 == null then $fallback else $1 end" "${3:-$CONFIG_FILE}"
}

monero_prune_flag() {
    [ "$(config_bool '.monero.prune' true 2>/dev/null || echo true)" = "true" ] && echo 1 || echo 0
}

# p2pool outbound SOCKS flags (#165). p2pool's --onion-address only advertises an onion for INBOUND;
# without --socks5 it dials outbound sidechain peers over clearnet, exposing the home IP. Returns the
# Tor SOCKS flags by default; empty when the operator opts into clearnet (p2pool.clearnet=true) for
# max yield. --no-dns (#2496): the proxy type does not stop p2pool's clearnet seed-node DNS lookups
# (TXT + getaddrinfo for seeds-mini.p2pool.io), which leave via the host resolver past the FORWARD
# firewall; with it the peer list comes from the cache, the onion seeds and --addpeers. Safe for the
# node and Tari legs: with --socks5 set p2pool never resolves --host, and the entrypoint rewrites both
# to 127.0.0.1. Pure (args only: <clearnet-bool> <network-prefix>) so it unit-tests in isolation.
p2pool_outbound_flags() {
    [ "$(normalize_bool "${1:-}")" = "true" ] && return 0
    printf -- '--socks5 %s.25:9050 --socks5-proxy-type tor --no-dns' "${2:-172.28.0}"
}

# Keys whose value differs between two env files (added, removed, or changed), one per line.
env_changed_keys() {
    comm -3 <(sort "$1") <(sort "$2") 2>/dev/null |
        sed -E 's/^[[:space:]]+//; s/=.*$//' |
        sort -u
}

# Compute the stack version + build provenance and EXPORT them for docker-compose's dashboard
# build args (Issue #58), so the built image is self-describing. Exported rather than written into
# .env on purpose: the git commit is volatile, and persisting it into the config .env would make
# every `git pull` look like a config change (and churn `apply`). VERSION is the source of truth;
# branch + short commit identify a dev build, with `-dirty` for uncommitted tracked changes. docker
# compose reads these from the environment for `dashboard.build.args`; a bare `docker compose build`
# without pithead just gets the empty fallbacks (badge shows a generic dev marker). The release
# pipeline additionally sets PITHEAD_RELEASE=1 so the badge shows the clean vX.Y.Z.
export_build_provenance() {
    export PITHEAD_VERSION="" PITHEAD_GIT_COMMIT="" PITHEAD_GIT_BRANCH=""
    [ -f VERSION ] && PITHEAD_VERSION="$(tr -d ' \t\r\n' <VERSION 2>/dev/null || true)"
    case "${1:-}" in
    version | -V | --version | egress-status | lan-guard-check) ;;
    *) export_git_provenance ;;
    esac

    # Image coordinates for docker-compose's `image:` refs (#44). A source checkout (build/ present)
    # builds the first-party images locally and tags them `:dev`; a release install (no build/, just
    # the published bundle) pulls `:vX.Y.Z` from the registry. PITHEAD_REGISTRY honours an env override.
    export PITHEAD_REGISTRY STACK_VERSION
    PITHEAD_REGISTRY="${PITHEAD_REGISTRY:-ghcr.io/p2pool-starter-stack}"
    if is_source_checkout; then
        STACK_VERSION="dev"
    elif [ -n "$PITHEAD_VERSION" ]; then
        STACK_VERSION="v$PITHEAD_VERSION"
    else
        STACK_VERSION="dev"
    fi
}

export_git_provenance() {
    local commit=""
    export PITHEAD_GIT_COMMIT="" PITHEAD_GIT_BRANCH=""
    if git rev-parse --git-dir >/dev/null 2>&1; then
        commit="$(git rev-parse --short HEAD 2>/dev/null || true)"
        PITHEAD_GIT_BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
        if [ -n "$commit" ] && ! git diff --quiet HEAD 2>/dev/null; then
            commit="${commit}-dirty"
        fi
        PITHEAD_GIT_COMMIT="$commit"
    fi
}

export_host_fact_mounts() {
    local etc="${PITHEAD_HOST_ETC:-/etc}" file
    export PITHEAD_HOST_OS_RELEASE=/dev/null PITHEAD_HOST_LOCALTIME=/dev/null PITHEAD_HOST_LOCALE=/dev/null
    if [ -f "$etc/os-release" ]; then PITHEAD_HOST_OS_RELEASE="$etc/os-release"; fi
    if [ -f "$etc/localtime" ]; then PITHEAD_HOST_LOCALTIME="$etc/localtime"; fi
    for file in "$etc/default/locale" "$etc/locale.conf"; do
        if [ -f "$file" ]; then
            PITHEAD_HOST_LOCALE="$file"
            break
        fi
    done
}

is_deployed() {
    [ -f "$ENV_FILE" ] && grep -q "^DEPLOYMENT_COMPLETED=true" "$ENV_FILE"
}

require_env() {
    [ -f "$ENV_FILE" ] || error "No $ENV_FILE found. Run '$0 setup' first."
}

require_deployed() {
    is_deployed || error "The stack isn't fully set up yet. Run '$0 setup' first."
}

# True for a system, home, or bare mount root that must never become a recursive data-operation
# target. Kept separate so the dashboard's narrower destination allowlist uses the exact same floor.
_data_dir_is_broad_root() {
    local d="${1%/}" rest
    case "$d" in
    "" | / | // | /. | /root | /home | /etc | /usr | /var | /var/lib | /opt | /srv | /mnt | /media | /tmp | /bin | /sbin | /lib | /lib64 | /boot | /dev | /proc | /sys | /Users | /Applications | "${HOME:-/root}" | "/home/$REAL_USER" | "/Users/$REAL_USER")
        return 0
        ;;
    /home/*)
        rest="${d#/home/}"
        case "$rest" in */*) ;; *) return 0 ;; esac
        ;;
    /Users/*)
        rest="${d#/Users/}"
        case "$rest" in */*) ;; *) return 0 ;; esac
        ;;
    esac
    return 1
}

assert_safe_dir() {
    local d="$1"
    case "$d" in
    *$'\r'* | *$'\n'*) error "Data directories must not contain CR or LF." ;;
    esac
    if _data_dir_is_broad_root "$d"; then
        error "Refusing to use '$d' as a data directory — it's a system, home, or bare mount root. Choose a dedicated subfolder in $CONFIG_FILE (e.g. .../pithead-data)."
    fi
    # 2) Data dirs are stored as ABSOLUTE paths in .env; reject anything relative or containing a
    #    '..' traversal so a malformed config.json value can't resolve somewhere unexpected before
    #    a chown -R / rm -rf runs against it (#91).
    case "$d" in
    /*) ;;
    *) error "Refusing non-absolute data directory '$d' — set an absolute path in $CONFIG_FILE." ;;
    esac
    case "$d" in
    *..*) error "Refusing data directory '$d' — '..' path traversal is not allowed." ;;
    esac
    case "$d" in
    *//* | */./* | */.) error "Refusing data directory '$d' — empty and '.' path components are not allowed." ;;
    esac
    # 3) A ':' would split the compose bind-mount short syntax it renders into
    #    (`${MONERO_DATA_DIR}:/dest`) — e.g. a dir ending ':ro' forges a third MODE field, turning a
    #    read-write data mount read-only or breaking `compose up`. It's operator-set but, since #728,
    #    also dashboard-committable, so charset-guard it here. No legitimate data-dir path needs a colon.
    case "$d" in
    *:*) error "Refusing data directory '$d' — ':' is not allowed (it would corrupt the container's volume mount)." ;;
    esac
}

# The Darwin arm here is DEPRECATED and untested (#2041): macOS is no longer a test platform, so
# nothing exercises it. Left working rather than deleted; do not build on it.
safe_sed() {
    local pattern="$1"
    local file="$2"
    if [ "$OS_TYPE" == "Darwin" ]; then
        sed -i '' "$pattern" "$file"
    else
        sed -i "$pattern" "$file"
    fi
}

install_file() {
    local tmp mode="${3:-600}"
    tmp=$(mktemp "${2}.pithead.XXXXXXXXXX") || return 1
    if cp -- "$1" "$tmp" && chmod "$mode" "$tmp" && mv -f -- "$tmp" "$2"; then
        return 0
    fi
    rm -f -- "$tmp"
    return 1
}

sudo_install_file() {
    local tmp
    tmp=$(sudo mktemp "${2}.pithead.XXXXXXXXXX") || return 1
    if sudo cp -- "$1" "$tmp" && sudo chmod "$3" "$tmp" &&
        { [ -z "${4:-}" ] || sudo chown -- "$4" "$tmp"; } &&
        sudo mv -f -- "$tmp" "$2"; then
        return 0
    fi
    sudo rm -f -- "$tmp"
    return 1
}

# Like safe_sed, but with sudo — for editing root-owned system files such as /etc/default/grub.
# Same GNU/BSD in-place (-i) portability split as safe_sed.
# ponytail: kept as a separate twin of safe_sed on purpose. Collapsing the two onto a shared
# helper needs an unquoted `${1:+sudo}` (shellcheck disable) or an empty-array sudo toggle that's
# fragile under `set -u` on macOS bash 3.2 — more risk than the 5 trivial duplicated lines is worth.
sudo_sed() {
    if [ "$OS_TYPE" == "Darwin" ]; then
        sudo sed -i '' "$1" "$2"
    else
        sudo sed -i "$1" "$2"
    fi
}

# Resolve a config value, treating "auto"/empty (and the legacy DYNAMIC_* sentinels) as
# "use the stack default". $1 = configured value, $2 = default.
resolve_default() {
    case "$1" in
    "" | auto | DYNAMIC_DATA | DYNAMIC_HOST | DYNAMIC_ID) printf '%s' "$2" ;;
    *) printf '%s' "$1" ;;
    esac
}

# True if $1 is a syntactically valid dotted-quad IPv4 address (each octet 0-255). Used to
# validate user-supplied bind addresses before they reach docker-compose port mappings.
is_ipv4() {
    local o
    [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for o in "${BASH_REMATCH[@]:1}"; do
        [ "$o" -le 255 ] || return 1
    done
    return 0
}

container_bridge_addrs() {
    command -v ip >/dev/null 2>&1 || return 0
    ip -o addr show 2>/dev/null | awk '$2 ~ /^(podman[0-9]+|docker[0-9]+|veth[0-9a-f]*|cni-podman[0-9]+|cni[0-9]+)$/ || ($2 ~ /^br-[0-9a-f]+$/ && length($2) == 15) { split($4, a, "/"); print a[1] }'
}

is_public_ip() {
    local addr="$1" a b h
    case "$addr" in
    *:*) # IPv6 — public only within 2000::/3 (first hextet 0x2000-0x3fff).
        h="${addr%%:*}"
        case "$h" in "" | *[!0-9a-fA-F]*) return 1 ;; esac
        h=$((16#$h))
        [ "$h" -ge 8192 ] && [ "$h" -le 16383 ]
        ;;
    *.*) # IPv4 dotted-quad.
        is_ipv4 "$addr" || return 1
        IFS=. read -r a b _ _ <<<"$addr"
        case "$a" in
        0 | 10 | 127) return 1 ;;
        169) [ "$b" = 254 ] && return 1 ;;
        172) { [ "$b" -ge 16 ] && [ "$b" -le 31 ]; } && return 1 ;;
        192) [ "$b" = 168 ] && return 1 ;;
        100) { [ "$b" -ge 64 ] && [ "$b" -le 127 ]; } && return 1 ;;
        esac
        return 0
        ;;
    *) return 1 ;;
    esac
}

# Echo the host's globally-routable IP addresses, one per line (empty if none, or if `ip` is absent
# — it's Linux-only). Parses `ip -o addr show`; used by check_stratum_exposure (#113).
host_public_ips() {
    command -v ip >/dev/null 2>&1 || return 0
    local fam addr
    while read -r _ _ fam addr _; do
        case "$fam" in inet | inet6) ;; *) continue ;; esac
        addr="${addr%%/*}"
        if is_public_ip "$addr"; then printf '%s\n' "$addr"; fi
    done < <(ip -o addr show 2>/dev/null)
}
