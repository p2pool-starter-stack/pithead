#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUEST="$HERE/shutdown-order-guest.sh"
DIRT="$HERE/stack-dirt-guest.sh"
WORK=$(mktemp -d)
trap 'rm -f "$WORK"/*.json "$WORK"/*.out; rmdir "$WORK"' EXIT
fails=0

entry() { # <field=value>... -> one journal JSON line
    local args=() kv
    for kv in "$@"; do args+=(--arg "${kv%%=*}" "${kv#*=}"); done
    jq -cn "${args[@]}" '$ARGS.named'
}
logind() { entry SYSLOG_IDENTIFIER=systemd-logind MESSAGE="System is rebooting."; }
pid1() { entry SYSLOG_IDENTIFIER=systemd UNIT="$1" MESSAGE="$2"; }
restart() { entry SYSLOG_IDENTIFIER=podman PODMAN_EVENT=restart MESSAGE="2026-12-04 container restart abc (image=caddy, name=caddy)"; }

expect() { # <label> <want rc> <fixture> [want text]
    local rc=0 out
    out=$(PITHEAD_PREV_JOURNAL="$3" bash "$GUEST" 2>&1) || rc=$?
    if [ "$rc" != "$2" ]; then
        printf 'FAIL %s: rc %s, wanted %s (%s)\n' "$1" "$rc" "$2" "$out" >&2
        fails=$((fails + 1))
    elif [ -n "${4:-}" ] && ! grep -Fq -- "$4" <<<"$out"; then
        printf 'FAIL %s: output lacks [%s]: %s\n' "$1" "$4" "$out" >&2
        fails=$((fails + 1))
    fi
}

good="$WORK/good.json"
{
    pid1 libpod-aaa.scope "Started libcrun container."
    restart
    logind
    pid1 multi-user.target "Stopped target Multi-User System."
    pid1 pithead-stack-stop.service "Stopping Stop the Pithead stack in order..."
    pid1 libpod-aaa.scope "libpod-aaa.scope: Deactivated successfully."
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$good"
expect "ordered stop with an earlier boot-time restart" 0 "$good" "shutdown-order: ok"

late="$WORK/late-restart.json"
{
    logind
    pid1 libpod-aaa.scope "Stopping libcrun container..."
    restart
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$late"
expect "a restart after the shutdown began" 1 "$late" "restarted a container after the shutdown began"

restart_only="$WORK/restart-no-logind.json"
{
    pid1 multi-user.target "Stopped target Multi-User System."
    restart
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$restart_only"
expect "a restart after multi-user.target stopped" 1 "$restart_only" "restarted a container"

message_only="$WORK/restart-message.json"
{
    logind
    entry SYSLOG_IDENTIFIER=podman MESSAGE="2026-12-04 container restart abc (image=caddy, name=caddy)"
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$message_only"
expect "a restart seen only as message text" 1 "$message_only" "restarted a container"

field_only="$WORK/restart-field.json"
{
    logind
    entry SYSLOG_IDENTIFIER=podman PODMAN_EVENT=restart MESSAGE="restarted"
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$field_only"
expect "a restart seen only as the podman event field" 1 "$field_only" "restarted a container"

nounit="$WORK/no-stop-unit.json"
{
    logind
    pid1 libpod-aaa.scope "Stopping libcrun container..."
    pid1 libpod-aaa.scope "libpod-aaa.scope: Deactivated successfully."
} >"$nounit"
expect "no stack-stop unit stop in the shutdown" 1 "$nounit" "never stopped"

wrong="$WORK/scope-first.json"
{
    logind
    pid1 libpod-aaa.scope "Stopping libcrun container..."
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$wrong"
expect "a scope stop job before the stack-stop unit finished" 1 "$wrong" "before pithead-stack-stop.service finished"

conmon="$WORK/conmon-first.json"
{
    logind
    pid1 libpod-conmon-aaa.scope "Stopping libpod-conmon-aaa.scope..."
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$conmon"
expect "a conmon scope stop job before the stack-stop unit finished" 1 "$conmon" "before pithead-stack-stop.service finished"

after="$WORK/scope-after.json"
{
    logind
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
    pid1 libpod-aaa.scope "Stopping libcrun container..."
} >"$after"
expect "a scope stop job after the stack-stop unit finished" 0 "$after"

runtime="$WORK/runtime-scope-stop.json"
{
    pid1 libpod-aaa.scope "Started libcrun container."
    pid1 libpod-aaa.scope "Stopping libcrun container..."
    pid1 libpod-aaa.scope "libpod-aaa.scope: Deactivated successfully."
    logind
    pid1 pithead-stack-stop.service "Stopping Stop the Pithead stack in order..."
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
} >"$runtime"
expect "a scope stop job logged at runtime before the shutdown" 0 "$runtime" "shutdown-order: ok"

earlystop="$WORK/stop-before-shutdown-only.json"
{
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
    logind
    pid1 libpod-aaa.scope "Stopping libcrun container..."
} >"$earlystop"
expect "a stack-stop unit that stopped only before the shutdown began" 1 "$earlystop" "never stopped"

timeout_unit="$WORK/stop-timeout.json"
{
    logind
    pid1 pithead-stack-stop.service "pithead-stack-stop.service: Stopping timed out. Terminating."
    pid1 pithead-stack-stop.service "pithead-stack-stop.service: Failed with result 'timeout'."
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
    pid1 libpod-aaa.scope "Stopping libcrun container..."
} >"$timeout_unit"
expect "a stack-stop unit that timed out" 1 "$timeout_unit" "timed out"

exitfail="$WORK/stop-exit-code.json"
{
    logind
    pid1 pithead-stack-stop.service "pithead-stack-stop.service: Failed with result 'exit-code'."
    pid1 pithead-stack-stop.service "Stopped Stop the Pithead stack in order."
    pid1 libpod-aaa.scope "Stopping libcrun container..."
} >"$exitfail"
expect "a stack-stop unit whose ExecStop exited non-zero" 0 "$exitfail" "shutdown-order: ok"

notail="$WORK/no-tail.json"
{
    pid1 libpod-aaa.scope "Started libcrun container."
    restart
} >"$notail"
expect "a journal that lost its shutdown tail" 2 "$notail" "no shutdown start marker"

: >"$WORK/empty.json"
expect "an empty journal" 2 "$WORK/empty.json" "no journal entries"

printf 'not json\n' >"$WORK/garbage.json"
expect "an unparsable journal" 2 "$WORK/garbage.json" "could not be parsed"

rc=0
out=$(bash "$DIRT" nonsense 2>&1) || rc=$?
if [ "$rc" != 2 ]; then
    printf 'FAIL stack-dirt-guest accepted an unknown verb (rc %s)\n' "$rc" >&2
    fails=$((fails + 1))
fi

residue_root=$(mktemp -d)
mkdir -p "$residue_root/overlay/a/merged" "$residue_root/overlay/b/merged/srv"
rc=0
out=$(PITHEAD_OVERLAY_GRAPHROOT="$residue_root" bash "$DIRT" residue 2>&1) || rc=$?
if [ "$rc" != 1 ] || ! grep -Fq 'residue beneath unmounted' <<<"$out"; then
    printf 'FAIL residue check missed an empty directory beneath merged (rc %s): %s\n' "$rc" "$out" >&2
    fails=$((fails + 1))
fi
rmdir "$residue_root/overlay/b/merged/srv"
rc=0
out=$(PITHEAD_OVERLAY_GRAPHROOT="$residue_root" bash "$DIRT" residue 2>&1) || rc=$?
if [ "$rc" != 0 ]; then
    printf 'FAIL residue check failed a clean tree (rc %s): %s\n' "$rc" "$out" >&2
    fails=$((fails + 1))
fi
rmdir "$residue_root/overlay/a/merged" "$residue_root/overlay/b/merged" "$residue_root/overlay/a" "$residue_root/overlay/b" "$residue_root/overlay" "$residue_root"

if [ "$fails" -ne 0 ]; then
    printf 'stack-stop-order self-test: %s failure(s)\n' "$fails" >&2
    exit 1
fi
printf 'stack-stop-order self-test: PASS\n'
