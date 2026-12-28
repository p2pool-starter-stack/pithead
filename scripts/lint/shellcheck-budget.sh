#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 2 ]; then
    printf 'usage: %s <budget-seconds> <file> [command ...]\n' "$0" >&2
    exit 2
fi
budget=$1
file=$2
shift 2
memory_mib=${SHELLCHECK_FILE_MEMORY_MIB:-3584}
if [[ ! "$budget" =~ ^[1-9][0-9]*$ ]]; then
    printf 'shellcheck-budget: budget must be a positive integer of seconds, got [%s]\n' "$budget" >&2
    exit 2
fi
if [[ ! "$memory_mib" =~ ^[1-9][0-9]*$ ]]; then
    printf 'shellcheck-budget: SHELLCHECK_FILE_MEMORY_MIB must be a positive integer of MiB, got [%s]\n' "$memory_mib" >&2
    exit 2
fi
if [ "$#" -eq 0 ]; then
    case "$file" in
    tests/os/run.sh) set -- shellcheck --severity=warning "$file" ;;
    *) set -- shellcheck -x --severity=warning "$file" ;;
    esac
fi
peak_mib() {
    local key value _
    while read -r key value _; do
        [ "$key" = VmHWM: ] || continue
        printf '%s\n' "$((value / 1024))"
        return
    done 2>/dev/null <"/proc/$child/status"
    printf '0\n'
}
"$@" &
child=$!
while kill -0 "$child" 2>/dev/null; do
    over=""
    [ "$SECONDS" -lt "$budget" ] || over="$budget second"
    if [ "$file" != pithead ] && [ "$(peak_mib)" -gt "$memory_mib" ]; then
        over="$memory_mib MiB"
    fi
    if [ -n "$over" ]; then
        kill "$child" 2>/dev/null || true
        waited=0
        while kill -0 "$child" 2>/dev/null && [ "$waited" -lt 300 ]; do
            sleep 0.1
            waited=$((waited + 1))
        done
        kill -9 "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
        printf 'lint-sh: %s held the pinned shellcheck past its %s budget; put "# shellcheck source=/dev/null" above source lines that follow another linted file\n' \
            "$file" "$over" >&2
        exit 1
    fi
    sleep 0.1
done
wait "$child"
