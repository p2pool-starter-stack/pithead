#!/usr/bin/env bash
# shellcheck source=tests/os/hil/subcommands.sh
. "$(dirname "${BASH_SOURCE[0]}")/subcommands.sh"

hil_die() {
    printf 'hil: %s\n' "$*" >&2
    exit 2
}
hil_fail() {
    printf 'FAIL: %s\n' "$*" >&2
    HIL_FAILED=1
}
hil_pass() { printf 'PASS: %s\n' "$*"; }
HIL_FAILED=0
HIL_UPDATE_PID=""

hil_defaults() {
    HIL_POLL_SLEEP="${HIL_POLL_SLEEP:-2}"
    HIL_BOOT_TIMEOUT="${HIL_BOOT_TIMEOUT:-600}"
    HIL_PROBE_TIMEOUT="${HIL_PROBE_TIMEOUT:-60}"
    HIL_CUT_SECONDS="${HIL_CUT_SECONDS:-10}"
    HIL_WRITE_TIMEOUT="${HIL_WRITE_TIMEOUT:-1800}"
    HIL_CUT_PERCENTS="${HIL_CUT_PERCENTS-60 85 99}"
    HIL_CUT_SLACK="${HIL_CUT_SLACK:-5}"
    HIL_RESTORE_TRIES="${HIL_RESTORE_TRIES:-3}"
    HIL_OUTLET_TIMEOUT="${HIL_OUTLET_TIMEOUT:-30}"
    HIL_TOLERANCE_PCT="${HIL_TOLERANCE_PCT:-10}"
    HIL_SSH_OPTS="${HIL_SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=yes}"
}

hil_probe() {
    local deadline="$1" rem out rc=0
    shift
    rem=$((deadline - $(date +%s)))
    [ "$rem" -gt 0 ] || return 124
    # shellcheck disable=SC2086,SC2029
    out=$(timeout -k 2 "$rem" ssh $HIL_SSH_OPTS -- "$HIL_TARGET" "$@" 2>/dev/null) || rc=$?
    [ "$(date +%s)" -le "$deadline" ] || return 124
    printf '%s' "$out"
    return "$rc"
}

hil_probe_once() { hil_probe "$(($(date +%s) + HIL_PROBE_TIMEOUT))" "$@"; }

hil_is_number() { [[ "${1:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
hil_positive() { hil_is_number "${1:-}" && awk -v v="$1" 'BEGIN{exit !(v + 0 > 0)}'; }

hil_cmd_key() {
    printf '%d:%s%d:%s' "${#HIL_OUTLET_OFF_CMD}" "$HIL_OUTLET_OFF_CMD" "${#HIL_OUTLET_ON_CMD}" "$HIL_OUTLET_ON_CMD" | sha256sum | cut -c1-16
}

hil_outlet_key() {
    case "${HIL_OUTLET_BACKEND:-}" in
    shelly) [ -n "${HIL_OUTLET_HOST:-}" ] && printf '%s/%s\n' "$HIL_OUTLET_HOST" "${HIL_OUTLET_CHANNEL:-0}" ;;
    cmd) [ -n "${HIL_OUTLET_OFF_CMD:-}" ] && [ -n "${HIL_OUTLET_ON_CMD:-}" ] && printf 'cmd:%s\n' "$(hil_cmd_key)" ;;
    *) if declare -F "outlet_${HIL_OUTLET_BACKEND:-}_key" >/dev/null; then "outlet_${HIL_OUTLET_BACKEND}_key"; fi ;;
    esac
    return 0
}

hil_check_ssh_route() {
    local host resolved g
    case "$HIL_TARGET" in -* | '') hil_die "invalid HIL_TARGET" ;; esac
    case " $HIL_SSH_OPTS" in
    *[Pp]roxy* | *[Hh]ost[Nn]ame* | *' -J'*) hil_die "HIL_SSH_OPTS may not redirect the connection" ;;
    esac
    host=$(printf '%s' "${HIL_TARGET##*@}" | tr '[:upper:]' '[:lower:]')
    # shellcheck disable=SC2086
    g=$(ssh -G $HIL_SSH_OPTS -- "$HIL_TARGET" 2>/dev/null) || hil_die "ssh -G failed for the target"
    resolved=$(awk '$1 == "hostname" {print $2; exit}' <<<"$g")
    [ "$resolved" = "$host" ] || hil_die "ssh resolves the target to '${resolved:-nothing}', not '$host'; refusing"
    awk 'tolower($1) ~ /^proxy(jump|command)$/ && tolower($2) != "none" {f = 1} END {exit !f}' <<<"$g" &&
        hil_die "ssh config routes the target through a proxy; refusing"
    return 0
}

hil_check_private_file() {
    local f="$1" what="$2" uid mode dir
    uid=$(stat -c '%u' -- "$f") && mode=$(stat -c '%a' -- "$f") || hil_die "cannot stat the $what"
    [ "$uid" = "$(id -u)" ] || [ "$uid" = 0 ] || hil_die "the $what is owned by another user; refusing"
    [ $((8#$mode & 8#022)) = 0 ] || hil_die "the $what is writable by group or others; refusing"
    dir=$(dirname -- "$f")
    uid=$(stat -c '%u' -- "$dir") && mode=$(stat -c '%a' -- "$dir") || hil_die "cannot stat the $what directory"
    [ "$uid" = "$(id -u)" ] || [ "$uid" = 0 ] || hil_die "the $what directory is owned by another user; refusing"
    [ $((8#$mode & 8#022)) = 0 ] || hil_die "the $what directory is writable by group or others; refusing"
}

hil_check_target() {
    local key
    [ -n "${HIL_TARGET:-}" ] || hil_die "HIL_TARGET is not set"
    [ -n "${HIL_OUTLET_BACKEND:-}" ] || hil_die "HIL_OUTLET_BACKEND is not set"
    key=$(hil_outlet_key)
    [ -n "$key" ] || hil_die "outlet backend '$HIL_OUTLET_BACKEND' has an incomplete outlet configuration"
    local f
    for f in off on; do
        declare -F "outlet_${HIL_OUTLET_BACKEND}_$f" >/dev/null || hil_die "outlet backend '$HIL_OUTLET_BACKEND' defines no outlet_${HIL_OUTLET_BACKEND}_$f"
    done
    grep -v '^[[:space:]]*#' "$HIL_ALLOWLIST_PATH" | awk -v t="$HIL_TARGET" -v k="$key" '$1 == t && $2 == k {f = 1} END {exit !f}' ||
        hil_die "target and outlet '$key' are not an allowlist pair; refusing"
    case "$HIL_CUT_PERCENTS" in '' | *[!0-9\ ]*) hil_die "HIL_CUT_PERCENTS must be a list of integers from 1 to 99" ;; esac
    [ -n "${HIL_CUT_PERCENTS// /}" ] || hil_die "HIL_CUT_PERCENTS is empty"
    local c
    for c in $HIL_CUT_PERCENTS; do
        [[ "$c" =~ ^[1-9][0-9]?$ ]] || hil_die "HIL_CUT_PERCENTS must be a list of integers from 1 to 99"
    done
    hil_check_ssh_route
}

outlet_off() { "outlet_${HIL_OUTLET_BACKEND}_off"; }
outlet_on() { "outlet_${HIL_OUTLET_BACKEND}_on"; }

outlet_shelly_off() { curl -fsS --max-time 10 "http://${HIL_OUTLET_HOST}/relay/${HIL_OUTLET_CHANNEL:-0}?turn=off" >/dev/null; }
outlet_shelly_on() { curl -fsS --max-time 10 "http://${HIL_OUTLET_HOST}/relay/${HIL_OUTLET_CHANNEL:-0}?turn=on" >/dev/null; }

outlet_cmd_off() { timeout -k 2 "$HIL_OUTLET_TIMEOUT" bash -c "$HIL_OUTLET_OFF_CMD"; }
outlet_cmd_on() { timeout -k 2 "$HIL_OUTLET_TIMEOUT" bash -c "$HIL_OUTLET_ON_CMD"; }

hil_start_update() {
    # shellcheck disable=SC2086,SC2029
    (exec ssh $HIL_SSH_OPTS -tt -- "$HIL_TARGET" "$HIL_UPDATE_CMD") >/dev/null 2>&1 &
    HIL_UPDATE_PID=$!
    trap hil_stop_update EXIT
}

hil_stop_update() {
    if [ -n "$HIL_UPDATE_PID" ]; then
        kill "$HIL_UPDATE_PID" 2>/dev/null
        wait "$HIL_UPDATE_PID" 2>/dev/null
    fi
    HIL_UPDATE_PID=""
}

hil_restore_outlet() {
    local i
    HIL_SIGNAL_PENDING=""
    trap 'HIL_SIGNAL_PENDING=130' INT TERM
    trap - EXIT
    hil_stop_update
    for ((i = 1; i <= HIL_RESTORE_TRIES; i++)); do
        if outlet_on 2>/dev/null; then
            trap - INT TERM
            if [ -n "$HIL_SIGNAL_PENDING" ]; then
                printf 'hil: interrupted; the outlet is back on\n' >&2
                exit "$HIL_SIGNAL_PENDING"
            fi
            return 0
        fi
        sleep "$HIL_POLL_SLEEP"
    done
    printf 'hil: OUTLET STILL OFF after %s attempts: switch it on by hand before anything else\n' "$HIL_RESTORE_TRIES" >&2
    exit 2
}

hil_cut_and_restore() {
    local rc=0
    trap hil_restore_outlet EXIT
    trap 'hil_restore_outlet; exit 130' INT TERM
    outlet_off || rc=1
    sleep "$HIL_CUT_SECONDS"
    hil_restore_outlet
    return "$rc"
}

hil_boot_id() {
    local b
    b=$(hil_probe "$1" 'cat /proc/sys/kernel/random/boot_id') || return 1
    b=$(printf '%s' "$b" | tr -d '\r\n')
    [ -n "$b" ] || return 1
    printf '%s' "$b"
}

hil_wait_new_boot() {
    local before="$1" deadline=$(($(date +%s) + HIL_BOOT_TIMEOUT)) b
    HIL_OLD_BOOT_SEEN=0
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if b=$(hil_boot_id "$deadline"); then
            [ "$b" != "$before" ] && return 0
            HIL_OLD_BOOT_SEEN=1
        fi
        sleep "$HIL_POLL_SLEEP"
    done
    return 1
}

hil_no_new_boot() {
    if [ "$HIL_OLD_BOOT_SEEN" = 1 ]; then
        hil_fail "$1: the target answered with its old boot id: it never lost power"
    else
        hil_fail "$1: no new boot answered within ${HIL_BOOT_TIMEOUT}s (brick or no power-on-by-itself)"
    fi
}

hil_wait_back() {
    local deadline=$(($(date +%s) + HIL_BOOT_TIMEOUT)) code rem
    while :; do
        rem=$((deadline - $(date +%s)))
        [ "$rem" -gt 0 ] || return 1
        [ "$rem" -le 10 ] || rem=10
        code=$(curl -ksS -o /dev/null -w '%{http_code}' --max-time "$rem" "$HIL_DASHBOARD_URL" 2>/dev/null || true)
        [ "$(date +%s)" -le "$deadline" ] || return 1
        case "$code" in 2?? | 3?? | 401 | 403) return 0 ;; esac
        sleep "$HIL_POLL_SLEEP"
    done
}

hil_progress_raw() {
    local out written total
    out=$(hil_probe "$1" "$HIL_PROGRESS_CMD") || return 1
    read -r written total <<<"$out"
    [[ "$written" =~ ^[0-9]+$ && "$total" =~ ^[0-9]+$ ]] || return 1
    [ "$total" -gt 0 ] || return 1
    printf '%s %s' "$written" "$total"
}

hil_required_vars() {
    case "$1" in
    update-cuts) echo HIL_DASHBOARD_URL HIL_SLOT_CMD HIL_UPDATE_CMD HIL_PROGRESS_CMD HIL_WRITING_CMD ;;
    mining-cut)
        echo HIL_ROLE HIL_MINING_CMD
        [ "${HIL_ROLE:-}" != appliance ] || echo HIL_HEIGHT_CMD
        ;;
    rig-check) echo HIL_DOCTOR_CMD HIL_MSR_CMD HIL_HASHRATE_CMD HIL_BASELINE_FILE HIL_RIG_MODEL ;;
    esac
}

hil_main() {
    local cmd="${1:-}" conf="${2:-}" v
    case "$cmd" in update-cuts | mining-cut | rig-check) ;; *) hil_die "usage: power-loss.sh update-cuts|mining-cut|rig-check CONFIG" ;; esac
    [ "${HIL_ACK_TEST_HARDWARE:-}" = yes ] || hil_die "set HIL_ACK_TEST_HARDWARE=yes in the environment: this run cuts power"
    [ -n "${HIL_ALLOWLIST:-}" ] || hil_die "set HIL_ALLOWLIST in the environment to a readable allowlist file"
    HIL_ALLOWLIST_PATH=$(realpath -e -- "$HIL_ALLOWLIST" 2>/dev/null) && [ -f "$HIL_ALLOWLIST_PATH" ] && [ -r "$HIL_ALLOWLIST_PATH" ] ||
        hil_die "set HIL_ALLOWLIST in the environment to a readable allowlist file"
    readonly HIL_ALLOWLIST_PATH
    hil_check_private_file "$HIL_ALLOWLIST_PATH" "allowlist"
    [ -n "$conf" ] || hil_die "no config file given"
    conf=$(realpath -e -- "$conf" 2>/dev/null) && [ -f "$conf" ] && [ -r "$conf" ] || hil_die "config file not readable: ${2:-}"
    hil_check_private_file "$conf" "config file"
    # shellcheck disable=SC1090
    . "$conf"
    hil_defaults
    for v in HIL_CUT_SECONDS HIL_CUT_SLACK; do
        [[ "${!v}" =~ ^(0|[1-9][0-9]*)$ ]] || hil_die "$v must be a whole number"
    done
    for v in HIL_BOOT_TIMEOUT HIL_PROBE_TIMEOUT HIL_WRITE_TIMEOUT HIL_RESTORE_TRIES HIL_OUTLET_TIMEOUT; do
        [[ "${!v}" =~ ^[1-9][0-9]*$ ]] || hil_die "$v must be a whole number of at least 1"
    done
    for v in HIL_POLL_SLEEP HIL_TOLERANCE_PCT; do
        hil_is_number "${!v}" || hil_die "$v must be a number"
    done
    case "$cmd" in mining-cut)
        case "${HIL_ROLE:-}" in appliance | rig) ;; *) hil_die "HIL_ROLE must be appliance or rig" ;; esac
        ;;
    esac
    for v in $(hil_required_vars "$cmd"); do
        [ -n "${!v:-}" ] || hil_die "$v is not set in the config"
    done
    hil_check_target
    "hil_cmd_${cmd//-/_}"
    if [ "$HIL_FAILED" != 0 ]; then
        printf 'RESULT: FAIL (%s)\n' "$cmd"
        return 1
    fi
    printf 'RESULT: PASS (%s)\n' "$cmd"
}
