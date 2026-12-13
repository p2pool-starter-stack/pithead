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
    *"grep -q 'pithead-overlay-heal: checked'"*) printf '%s\n' "$FIX_CHECKED" ;;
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

run_case() {
    local out okc badc
    local want=("$5")
    [ "$5" != - ] || want=()
    out=$(FIX_JOURNAL="$WORK/$2" FIX_REMOVED="$3" FIX_DOWN="$WORK/$4" FIX_CHECKED="${9-checked}" _reset_stack_stop_audit "${want[@]-}" "${8:-}")
    okc=$(grep -c '✓' <<<"$out" || true)
    badc=$(grep -c '✗' <<<"$out" || true)
    if [ "$okc" != "$6" ] || [ "$badc" != "$7" ] || ! grep -q -- "${10:-}" <<<"$out"; then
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
run_case "config-reset with a clean receipt" good.json 0 down-ok.log 0 3 0 config-reset
run_case "config-reset with no receipt" good.json 0 none.log 0 2 1 config-reset
run_case "config-reset with a failed receipt" good.json 0 down-bad.log 0 2 1 config-reset
printf '' >"$WORK/down-empty.log"
run_case "config-reset with an empty receipt" good.json 0 down-empty.log 0 2 1 config-reset
run_case "a plain reboot with no receipt is not judged" good.json 0 none.log 0 2 0
run_case "the heal never ran" good.json 0 none.log 0 1 1 "" "" "boot heal never ran"
run_case "the heal never ran even though its count reads zero" good.json 1 none.log 1 1 1 "" "" "boot heal never ran"

wired_out=$(
    _reboot_wait() { return 0; }
    FIX_JOURNAL="$WORK/good.json" FIX_REMOVED=0 FIX_DOWN="$WORK/none.log" FIX_CHECKED=checked _reset_reboot_audited reboot 300 0 config-reset
)
if [ "$(grep -c '✓' <<<"$wired_out" || true)" != 2 ] || [ "$(grep -c '✗' <<<"$wired_out" || true)" != 1 ]; then
    printf 'FAIL _reset_reboot_audited must run the audit and pass the config-reset mode through\n%s\n' "$wired_out" >&2
    fails=$((fails + 1))
fi
if ! (
    _reboot_wait() { return 1; }
    _reset_reboot_audited reboot 300 0 >/dev/null
); then :; else
    printf 'FAIL _reset_reboot_audited must fail when the reboot wait fails\n' >&2
    fails=$((fails + 1))
fi
slot_calls=$(grep -cF "config-reset -y 2>&1 | tee .reset-down.log' 300 0 config-reset" "$HERE/phases/reset-slot.sh" || true)
if [ "$slot_calls" != 3 ]; then
    printf 'FAIL reset-slot.sh must audit each of the three config-reset reboots in config-reset mode, found %s\n' "$slot_calls" >&2
    fails=$((fails + 1))
fi
if ! grep -qF "_reset_reboot_audited reboot 300 1" "$HERE/phases/reset-stack-stop.sh"; then
    printf 'FAIL the forced-dirt reboot must audit with one expected removal\n' >&2
    fails=$((fails + 1))
fi

if ! grep -qF "_phase_reset_stack_stop || return" "$HERE/phases/reset.sh"; then
    printf 'FAIL phase_reset must run the forced-dirt leg\n' >&2
    fails=$((fails + 1))
fi
for f in reset-slot.sh reset-config.sh; do
    if grep -q "_reboot_wait " "$HERE/phases/$f"; then
        printf 'FAIL %s must reboot through _reset_reboot_audited, not a bare _reboot_wait\n' "$f" >&2
        fails=$((fails + 1))
    fi
done

if [ "$fails" -ne 0 ]; then
    printf 'reset-stack-stop self-test: %s failure(s)\n' "$fails" >&2
    exit 1
fi
printf 'reset-stack-stop self-test: PASS\n'
