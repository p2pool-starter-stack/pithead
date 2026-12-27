#!/usr/bin/env bash
set -euo pipefail
trap '' PIPE
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/restore-live-state-verdict.sh
source "$HERE/restore-live-state-verdict.sh"
# shellcheck source=tests/integration/lib/mergemine-probe.sh
source "$HERE/../integration/lib/mergemine-probe.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
sleep() {
    printf '%s\n' "$1" >>"$scratch/sleeps"
    [ "$mode" != sleep-fails ]
}
_ssh() {
    printf '%s\n' "$1" >>"$scratch/commands"
    case "$1" in
    "podman stop dashboard"*) [ "$mode" != stop-fails ] ;;
    "podman start p2pool"*) [ "$mode" != start-fails ] ;;
    "podman stop p2pool"*) [ "$mode" != cleanup-fails ] ;;
    *".State.StartedAt"*)
        [ "$mode" != bad-stop-time ] || {
            echo 'unsafe;command'
            return
        }
        echo '2026-10-05 07:00:00.000000000 +0000 UTC'
        ;;
    "podman logs --since '2026-10-05T07:00:00.000000000+00:00' --tail 30 p2pool"*)
        [ "$mode" != missing-stop-log ] || return 1
        if [ "$mode" = long-stop-log ]; then
            local i
            for i in {1..40}; do printf '\033[31mlong-stop-evidence %0300d\n' "$i"; done
            return 0
        fi
        if [ "$mode" = huge-stop-log ]; then
            local i
            for i in {1..60}; do printf '\033[31mhuge-stop-evidence %04000d\n' "$i"; done
            return 0
        fi
        [ "$mode" != unproved-kill ] || return 0
        printf '\033[0;90mP2Pool \033[0mcaught SIGTERM\033[0m\n'
        [ "$mode" != partial-stop-log ] || return 0
        printf '\033[0;90mP2Pool \033[0mstopping\033[0m\n'
        ;;
    "podman inspect"*)
        local sample
        sample=$(cat "$scratch/sample")
        printf '%s\n' "$((sample + 1))" >"$scratch/sample"
        case "$mode:$sample" in
        unreadable:*) return 1 ;;
        crash-before:0) echo 'container false 139 0 false' ;;
        gate-kill:0 | unproved-kill:0 | missing-stop-log:0 | partial-stop-log:0 | bad-stop-time:0 | long-stop-log:0 | huge-stop-log:0) echo 'container false 137 0 false' ;;
        oom-before:0) echo 'container false 137 0 true' ;;
        killed-during:3) echo 'container false 137 0 false' ;;
        oom-during:3) echo 'container true 0 0 true' ;;
        restarted-before:0) echo 'container true 0 130 false' ;;
        crash-during:3) echo 'container false 139 1 false' ;;
        restarted-during:3) echo 'container true 0 1 false' ;;
        replaced:3) echo 'replacement true 0 0 false' ;;
        stopped:3) echo 'container false 0 0 false' ;;
        malformed:*) echo 'container true 0 0 false unexpected' ;;
        *:0) echo 'container false 0 0 false' ;;
        *) echo 'container true 0 0 false' ;;
        esac
        ;;
    "podman logs"*)
        local i
        for i in {1..50}; do printf '\033[31mbounded failure diagnostics %0300d\n' "$i"; done
        ;;
    *) return 1 ;;
    esac
}
check() {
    [ "$2" = "$3" ] && return 0
    printf 'mode %s: %s\n  expected: %s\n  observed: %s\n' "$mode" "$1" "$2" "$3" >&2
    exit 1
}
check_in() {
    local what="$1" observed="$2" a
    shift 2
    for a in "$@"; do
        [ "$observed" = "$a" ] && return 0
    done
    printf 'mode %s: %s\n  expected one of: %s\n  observed: %s\n' "$mode" "$what" "$*" "$observed" >&2
    exit 1
}
check_not_in() {
    local what="$1" observed="$2" a
    shift 2
    for a in "$@"; do
        [ "$observed" = "$a" ] || continue
        printf 'mode %s: %s\n  must not be: %s\n  observed: %s\n' "$mode" "$what" "$a" "$observed" >&2
        exit 1
    done
}
check_has() {
    grep -Fq -- "$3" "$2" && return 0
    printf 'mode %s: %s\n  expected in %s: %s\n  observed: absent\n' "$mode" "$1" "$2" "$3" >&2
    exit 1
}
check_absent() {
    local rc=0
    grep -Fq -- "$3" "$2" || rc=$?
    [ "$rc" -eq 1 ] && return 0
    if [ "$rc" -eq 0 ]; then
        printf 'mode %s: %s\n  must not appear in %s: %s\n  observed: present\n' "$mode" "$1" "$2" "$3" >&2
    else
        printf 'mode %s: %s\n  could not read %s: grep exited with status %s\n' "$mode" "$1" "$2" "$rc" >&2
    fi
    exit 1
}
check_count() {
    local observed
    observed=$(grep -Fc -- "$4" "$2" || true)
    [ "$observed" = "$3" ] && return 0
    printf 'mode %s: %s\n  expected %s lines in %s matching: %s\n  observed: %s\n' "$mode" "$1" "$3" "$2" "$4" "$observed" >&2
    exit 1
}
check_at_most() {
    local observed
    observed=$(grep -c -- "$4" "$2" || true)
    [ "$observed" -le "$3" ] && return 0
    printf 'mode %s: %s\n  expected at most %s lines in %s matching: %s\n  observed: %s\n' "$mode" "$1" "$3" "$2" "$4" "$observed" >&2
    exit 1
}
check_maxlen() {
    local rc=0 observed
    awk -v n="$3" 'length($0)>n {exit 1}' "$2" || rc=$?
    [ "$rc" -eq 0 ] && return 0
    if [ "$rc" -eq 1 ]; then
        observed='at least one line exceeds the bound'
    else
        observed="awk exited with status $rc before judging the bound"
    fi
    printf 'mode %s: %s\n  expected every line in %s to be at most %s characters\n  observed: %s\n' "$mode" "$1" "$2" "$3" "$observed" >&2
    exit 1
}
mode=unreadable-input
probe_rc=0
probe_out=$(check_absent "an unreadable file is not proof of absence" "$scratch/no-such-file" x 2>&1) || probe_rc=$?
check "check_absent refuses an unreadable input" 1 "$probe_rc"
check_has "check_absent reports the read error" <(printf '%s\n' "$probe_out") "could not read"
for mode in long-stop-log huge-stop-log clean gate-kill unproved-kill missing-stop-log partial-stop-log bad-stop-time oom-before killed-during oom-during sleep-fails stop-fails start-fails cleanup-fails unreadable crash-before restarted-before crash-during restarted-during replaced stopped malformed; do
    printf '0\n' >"$scratch/sample"
    : >"$scratch/commands"
    : >"$scratch/sleeps"
    if restore_p2pool_startup >"$scratch/out" 2>"$scratch/err"; then
        check_in "a passing verdict must be a success mode" "$mode" clean gate-kill
        check "the observe loop sampled the container five times" 5 "$(cat "$scratch/sample")"
        check "the observe loop slept three times" 3 "$(wc -l <"$scratch/sleeps" | tr -d ' ')"
    else
        if [ "$mode" = clean ] || [ "$mode" = gate-kill ]; then
            cat "$scratch/err"
        fi
        check_not_in "a failing verdict must not be a success mode" "$mode" clean gate-kill
        check_has "the failure names the failed checkpoint" "$scratch/err" "failed at "
        case "$mode" in
        unreadable) check_has "the failure names the inspect checkpoint" "$scratch/err" "at inspect prior state" ;;
        crash-before | restarted-before | oom-before) check_has "the failure names the state-validation checkpoint" "$scratch/err" "at validate prior state" ;;
        bad-stop-time) check_has "the failure names the start-time checkpoint" "$scratch/err" "at validate prior start time" ;;
        missing-stop-log) check_has "the failure names the stop-log read checkpoint" "$scratch/err" "at read prior stop logs" ;;
        unproved-kill | partial-stop-log) check_has "the failure names the stop-log validation checkpoint" "$scratch/err" "at validate prior stop logs" ;;
        esac
        check_has "the failure emits bounded diagnostics" "$scratch/err" "bounded failure diagnostics"
        check_count "the diagnostics are capped at the head bound" "$scratch/err" 40 "bounded failure diagnostics"
        check_absent "a filter stage reported a broken pipe on stderr" "$scratch/err" "Broken pipe"
        check_absent "a filter stage reported a write error on stderr" "$scratch/err" "write error"
        check_absent "the evidence carries no raw escape sequence" "$scratch/err" $'\033'
        check_maxlen "the evidence lines stay within the 240-character bound" "$scratch/err" 240
        check_has "the failure collects kernel journal evidence" "$scratch/commands" "journalctl -k -b -n 200 --no-pager"
        case "$mode" in
        long-stop-log) check_count "the stop-log evidence is capped at the head bound" "$scratch/err" 30 "long-stop-evidence" ;;
        huge-stop-log) check_count "the stop-log evidence is capped at the head bound" "$scratch/err" 30 "huge-stop-evidence" ;;
        esac
    fi
    check_has "the controller restoration command ran" "$scratch/commands" 'podman stop p2pool >/dev/null; stopped=$?; podman start dashboard >/dev/null && test "$stopped" -eq 0'
    check_at_most "p2pool is started at most once" "$scratch/commands" 1 "^podman start p2pool"
done
# shellcheck disable=SC2034
OS_RUN_SUITE=1
# shellcheck source=tests/os/restore-fixture-fingerprints.sh
source "$HERE/restore-fixture-fingerprints.sh"
ok() { :; }
bad() { printf '%s\n' "$1" >>"$scratch/gate-failures"; }
_ssh() {
    case "$1" in
    *".Mounts"*) echo /data/dashboard ;;
    *"test -f"*) [ "$mode" != missing-marker ] ;;
    *".State.StartedAt"*)
        [ "$mode" != unreadable-start ] || return 1
        [ "$mode" != unsafe-start ] || {
            echo "2026-10-05T07:00:00Z'; touch injected"
            return
        }
        if [ "$mode" = offset-hold ]; then
            echo '2026-10-05 07:00:00.000000000 +0000 UTC'
        else
            echo '2026-10-05T07:00:00.000000000Z'
        fi
        ;;
    "podman logs --since '2026-10-05T07:00:00.000000000Z' dashboard"*) [ "$mode" = fresh-hold ] || [ "$mode" = missing-marker ] ;;
    "podman logs --since '2026-10-05T07:00:00.000000000+00:00' dashboard"*) [ "$mode" = offset-hold ] ;;
    "podman logs dashboard"*) return 0 ;; # a retained pre-restart hold is present
    *) return 1 ;;
    esac
}
for mode in fresh-hold offset-hold old-hold unreadable-start unsafe-start missing-marker; do
    : >"$scratch/gate-failures"
    if restore_sync_gate_verdict fixture; then
        check_in "a passing gate verdict must be a fresh or offset hold" "$mode" fresh-hold offset-hold
        check "the passing gate verdict recorded no failure" 0 "$(wc -c <"$scratch/gate-failures" | tr -d ' ')"
    else
        check_not_in "a failing gate verdict must not be a fresh or offset hold" "$mode" fresh-hold offset-hold
        check "the failing gate verdict recorded a failure" "yes" "$([ -s "$scratch/gate-failures" ] && echo yes || echo no)"
    fi
done
echo 'restore P2Pool startup window, crash detection and controller restoration: PASS'
