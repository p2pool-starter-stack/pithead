# shellcheck shell=bash

HOST_FENCED_TOOLS="iptables iptables-save iptables-restore ip6tables ip6tables-save ip6tables-restore nft systemctl"
HOST_FENCE_DRAIN='"iptables-restore "* | "ip6tables-restore "* | "nft -f "*'

make_host_sudo_fence() {
    mkdir -p "$1"
    cat >"$1/sudo" <<EOF
#!/usr/bin/env bash
real=$(printf %q "$2")
args=("\$@")
[ "\${1:-}" != -n ] || shift
case "\$*" in $HOST_FENCE_DRAIN) cat >/dev/null ;; esac
case "\${1:-}" in ${HOST_FENCED_TOOLS// / | }) exit 0 ;; esac
exec "\$real" "\${args[@]}"
EOF
    chmod +x "$1/sudo"
}

make_host_tool_stubs() {
    local dir="$1" log="$2" tool
    shift 2
    mkdir -p "$dir"
    : >"$log"
    for tool in "$@"; do
        cat >"$dir/$tool" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "\${0##*/}" "\$*" >>$(printf %q "$log")
case "\${0##*/} \$*" in $HOST_FENCE_DRAIN) cat >/dev/null ;; esac
exit 0
EOF
        chmod +x "$dir/$tool"
    done
}

host_fence_leaks() {
    local t
    hash -r
    for t in $HOST_FENCED_TOOLS; do
        [ ! -e "$HOST_FENCE_DIR/$t" ] || [ "$(command -v "$t")" = "$HOST_FENCE_DIR/$t" ] || printf '%s\n' "$t"
    done
}

install_host_fence() {
    local real t tools=""
    HOST_FENCE_DIR="$SANDBOX/.run/hostbin"
    for t in $HOST_FENCED_TOOLS; do
        ! command -v "$t" >/dev/null 2>&1 || tools="$tools $t"
    done
    # shellcheck disable=SC2086
    make_host_tool_stubs "$HOST_FENCE_DIR" "$HOST_FENCE_DIR/calls.log" $tools
    real="$(command -v sudo)" && make_host_sudo_fence "$HOST_FENCE_DIR" "$real"
    export PATH="$HOST_FENCE_DIR:$PATH"
    host_fence_snapshot_units
}

host_fence_unit_hash() {
    local f dir="${HOST_FENCE_UNIT_DIR:-/etc/systemd/system}"
    [ -d "$dir" ] || return 0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "$f" 2>/dev/null || true
        else
            shasum -a 256 "$f" 2>/dev/null || true
        fi
    done < <(find "$dir" -maxdepth 1 -type f -name 'pithead*' 2>/dev/null | LC_ALL=C sort)
}

host_fence_snapshot_units() {
    HOST_FENCE_UNIT_SUMS="$(host_fence_unit_hash)"
}

host_fence_changed_units() {
    comm -3 <(printf '%s\n' "$1" | LC_ALL=C sort) <(printf '%s\n' "$2" | LC_ALL=C sort) |
        awk 'NF {print $NF}' | LC_ALL=C sort -u | tr '\n' ' '
}

host_fence_final_check() {
    local leaks now
    leaks="$(host_fence_leaks | tr '\n' ' ')"
    if [ -z "$leaks" ]; then ok "the host firewall and systemctl stubs still lead PATH"; else bad "the host firewall and systemctl stubs still lead PATH" "resolved past the fence: $leaks"; fi
    now="$(host_fence_unit_hash)"
    if [ "${HOST_FENCE_UNIT_SUMS+x}" = x ] && [ "$HOST_FENCE_UNIT_SUMS" = "$now" ]; then
        ok "the live /etc/systemd/system/pithead* units are unchanged by the suite"
    else
        bad "the live /etc/systemd/system/pithead* units are unchanged by the suite" "changed, added or removed since the start of the run: $(host_fence_changed_units "${HOST_FENCE_UNIT_SUMS:-}" "$now")"
    fi
}
