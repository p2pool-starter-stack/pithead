#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/healthgate-serial-verdict.sh
source "$HERE/healthgate-serial-verdict.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
line="${HEALTHGATE_SERIAL_PROGRESS}3 of ${HEALTHGATE_SERIAL_FALLBACK}"
printf 'boot noise before the gate boot\n%s\n' "$line" >"$scratch/before"
mark=$(wc -c <"$scratch/before")
start=$'GNU GRUB  version 2.12\n GNU GRUB  version 2.12\n\nWelcome to Debian GNU/Linux 13 (trixie)!\r'
two_boots() {
    cp "$scratch/before" "$scratch/$1"
    printf '%s\n%s\nkernel boot lines\n%s\n%s\nkernel boot lines\n%s\n' "$2" "$start" "$3" "$start" "$4" >>"$scratch/$1"
}
two_boots progress 'reboot: Restarting system' "$line" 'pithead login:'
two_boots half 'reboot: Restarting system' "${HEALTHGATE_SERIAL_PROGRESS}3 of about 16 minutes)." 'pithead login:'
two_boots fallback-only 'reboot: Restarting system' 'pithead login:' "$line"
two_boots old-boot-only "$line" 'pithead login:' 'pithead login:'
cp "$scratch/before" "$scratch/one-boot"
printf '%s\nkernel boot lines\n%s\n' "$start" "$line" >>"$scratch/one-boot"
healthgate_serial_progress_seen "$scratch/progress" "$mark" || fail 'a progress line after the mark was not seen'
printf 'PASS: progress line during the gate wait is seen\n'
refused() {
    local got=0
    healthgate_serial_progress_seen "$scratch/$2" "$mark" || got=$?
    [ "$got" = "$1" ] || fail "$3: returned $got, expected $1"
    printf 'PASS: %s\n' "$3"
}
refused 1 fallback-only 'a silent fault boot fails even when the fallback boot prints progress'
refused 1 old-boot-only 'progress printed before the fault boot started is ignored'
refused 1 half 'a progress line without the automatic-fallback sentence fails the check'
refused 2 one-boot 'a console without the fallback boot has no proven end, so it is not judged'
refused 2 before 'a console with no boot after the mark is not judged'
rc=0
healthgate_serial_progress_seen "$scratch/missing" 0 || rc=$?
[ "$rc" = 2 ] || fail 'an unreadable console log was not reported as unreadable'
rc=0
healthgate_serial_progress_seen "$scratch/progress" "" || rc=$?
[ "$rc" = 2 ] || fail 'a missing byte offset was not reported'
printf 'PASS: an unreadable log or missing offset is not a verdict\n'
two_boots long 'reboot: Restarting system' "$(for _ in $(seq 3000); do printf '%s\n' "$line"; done)" 'pithead login:'
[ "$(wc -c <"$scratch/long")" -gt 262144 ] || fail 'the long console is not larger than a pipe buffer'
rc=0
healthgate_serial_progress_seen "$scratch/long" "$mark" || rc=$?
[ "$rc" = 0 ] || fail "a progress suffix larger than a pipe buffer returned $rc"
printf 'PASS: a progress suffix larger than a pipe buffer is read to the end and seen\n'
