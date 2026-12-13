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
printf 'kernel boot lines\nWaiting for containers\n' >"$scratch/silent"
cp "$scratch/before" "$scratch/stale"
printf 'kernel boot lines\n%s\n' "$line" >>"$scratch/stale"
cp "$scratch/before" "$scratch/progress"
printf 'kernel boot lines\n%s\n' "$line" >>"$scratch/progress"
cp "$scratch/before" "$scratch/half"
printf '%s\n' "${HEALTHGATE_SERIAL_PROGRESS}3 of about 16 minutes)." >>"$scratch/half"
healthgate_serial_progress_seen "$scratch/progress" "$mark" || fail 'a progress line after the mark was not seen'
printf 'PASS: progress line during the gate wait is seen\n'
healthgate_serial_progress_seen "$scratch/before" "$mark" && fail 'a progress line from before the gate boot satisfied the check'
printf 'PASS: a progress line from before the gate boot is ignored\n'
healthgate_serial_progress_seen "$scratch/silent" 0 && fail 'a silent console satisfied the check'
printf 'PASS: a silent console fails the check\n'
healthgate_serial_progress_seen "$scratch/half" "$mark" && fail 'a line without the automatic-fallback sentence satisfied the check'
printf 'PASS: a progress line without the automatic-fallback sentence fails the check\n'
rc=0
healthgate_serial_progress_seen "$scratch/missing" 0 || rc=$?
[ "$rc" = 2 ] || fail 'an unreadable console log was not reported as unreadable'
rc=0
healthgate_serial_progress_seen "$scratch/progress" "" || rc=$?
[ "$rc" = 2 ] || fail 'a missing byte offset was not reported'
printf 'PASS: an unreadable log or missing offset is not a verdict\n'
cp "$scratch/before" "$scratch/long"
for _ in $(seq 3000); do printf '%s\n' "$line"; done >>"$scratch/long"
[ "$(wc -c <"$scratch/long")" -gt 262144 ] || fail 'the long console is not larger than a pipe buffer'
rc=0
healthgate_serial_progress_seen "$scratch/long" "$mark" || rc=$?
[ "$rc" = 0 ] || fail "a progress suffix larger than a pipe buffer returned $rc"
printf 'PASS: a progress suffix larger than a pipe buffer is read to the end and seen\n'
