#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK=$(mktemp -d)
trap 'rm -f "$WORK"/*; rmdir "$WORK"' EXIT
export SCRIPT_DIR="$HERE" SERIAL="$WORK/serial" VM=selftest DISK="$WORK/disk" SSH_ERR="$WORK/ssh-error"
export OS_RUN_SUITE=1 PASS=0 FAIL=0
source "$HERE/lib/core.sh" || exit $?
source "$HERE/phases/reset-stack-stop.sh" || exit $?
trap 'rm -f "$WORK"/*; rmdir "$WORK"' EXIT
fails=0

_ssh() {
    case "$1" in
    "bash -s") PITHEAD_PREV_JOURNAL="$FIX_JOURNAL" bash -s ;;
    *"grep -c 'pithead-overlay-heal: removed'"*) printf '%s\n' "$FIX_REMOVED" ;;
    *reset-down.log*) [ ! -f "$FIX_DOWN" ] || cat "$FIX_DOWN" ;;
    *) return 1 ;;
    esac
}

entry() {
    local args=() kv
    for kv in "$@"; do args+=(--arg "${kv%%=*}" "${kv#*=}"); done
    jq -cn "${args[@]}" '$ARGS.named'
}
{
    entry SYSLOG_IDENTIFIER=systemd-logind MESSAGE="System is rebooting."
    entry UNIT=pithead-stack-stop.service MESSAGE="Stopped Stop the Pithead stack."
} >"$WORK/good.json"
{
    entry SYSLOG_IDENTIFIER=systemd-logind MESSAGE="System is rebooting."
    entry UNIT=libpod-a.scope MESSAGE="Stopping libcrun container..."
    entry UNIT=pithead-stack-stop.service MESSAGE="Stopped Stop the Pithead stack."
} >"$WORK/bad.json"
{ entry UNIT=libpod-a.scope MESSAGE="Started libcrun container."; } >"$WORK/notail.json"
printf 'Stack shutdown failed — continuing with the config wipe.\n' >"$WORK/down-bad.log"
printf 'Stopping stack\n' >"$WORK/down-ok.log"

run_case() { # <label> <journal> <removed> <down> <want> <ok rows> <bad rows>
    local out okc badc
    local want=("$5")
    [ "$5" != - ] || want=()
    out=$(FIX_JOURNAL="$WORK/$2" FIX_REMOVED="$3" FIX_DOWN="$WORK/$4" _reset_stack_stop_audit "${want[@]}")
    okc=$(grep -c '✓' <<<"$out" || true)
    badc=$(grep -c '✗' <<<"$out" || true)
    if [ "$okc" != "$6" ] || [ "$badc" != "$7" ]; then
        printf 'FAIL %s: %s ok and %s bad rows, wanted %s and %s\n%s\n' "$1" "$okc" "$badc" "$6" "$7" "$out" >&2
        fails=$((fails + 1))
    fi
}

run_case "ordered stop, no removals, no down log" good.json 0 none.log 0 2 0
run_case "ordered stop, expected removal present" good.json 1 none.log 1 2 0
run_case "no expected count means no removals allowed" good.json 1 none.log - 1 1
run_case "ordered stop, removal missing" good.json 0 none.log 1 1 1
run_case "ordered stop, unexpected removal" good.json 2 none.log 0 1 1
run_case "unreadable removal count" good.json "" none.log 0 1 1
run_case "scope stopped before the stop unit" bad.json 0 none.log 0 1 1
run_case "journal without a shutdown tail" notail.json 0 none.log 0 1 1
run_case "clean down log" good.json 0 down-ok.log 0 3 0
run_case "failed down log" good.json 0 down-bad.log 0 2 1

if [ "$fails" -ne 0 ]; then
    printf 'reset-stack-stop self-test: %s failure(s)\n' "$fails" >&2
    exit 1
fi
printf 'reset-stack-stop self-test: PASS\n'
