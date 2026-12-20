# shellcheck shell=bash
PROXY_WORKERS_FLEET_MIN=1000
PROXY_WORKERS_FLEET_MAX_BYTES=262144

proxy_workers_parse() {
    PW_BYTES="" PW_WORKERS="" PW_CAP=""
    [[ "$1" =~ ^([0-9]+)\ ([0-9]+)\ ([0-9]+)$ ]] || return 1
    PW_BYTES="${BASH_REMATCH[1]}" PW_WORKERS="${BASH_REMATCH[2]}" PW_CAP="${BASH_REMATCH[3]}"
}

proxy_workers_verdict() {
    local load="$1" rc="$2" out="$3" min="${4:-$PROXY_WORKERS_FLEET_MIN}"
    case "$load" in
    over)
        [ "$rc" -eq 3 ] && [[ "$out" =~ ^over-cap\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" -gt 0 ]
        return
        ;;
    esac
    [ "$rc" -eq 0 ] || return 1
    proxy_workers_parse "$out" || return 1
    [ "$PW_CAP" -gt 0 ] && [ "$PW_BYTES" -le "$PW_CAP" ] || return 1
    case "$load" in
    real) [ "$PW_WORKERS" -ge 1 ] ;;
    fleet) [ "$PW_WORKERS" -ge "$min" ] && [ "$PW_BYTES" -le "$PROXY_WORKERS_FLEET_MAX_BYTES" ] ;;
    *) return 1 ;;
    esac
}

proxy_workers_row() {
    if [ "$1" = over ]; then
        printf 'proxy workers row: load=over-cap probe_rc=%s result=%s logins=%s rig_id_length=%s' "$2" "${3:-none}" "${4:-unknown}" "${5:-unknown}"
    elif proxy_workers_parse "$3" && [ "$PW_WORKERS" -gt 0 ]; then
        printf 'proxy workers row: load=%s body_bytes=%s workers=%s bytes_per_worker=%s cap=%s' \
            "$1" "$PW_BYTES" "$PW_WORKERS" "$((PW_BYTES / PW_WORKERS))" "$PW_CAP"
    else
        printf 'proxy workers row: load=%s probe_rc=%s unreadable' "$1" "$2"
    fi
}
