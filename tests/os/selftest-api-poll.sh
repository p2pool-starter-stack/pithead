#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/api-poll-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2034
OS_RUN_SUITE=1 SCRIPT_DIR="$ROOT/tests/os"
# shellcheck source=tests/os/phases/api-poll.sh
source "$ROOT/tests/os/phases/api-poll.sh"
ok() { printf '%s\n' "$*" >>"$work/pass"; }
bad() { printf '%s\n' "$*" >>"$work/fail"; }
_phase_provision_initial() { return "${provision_rc:-0}"; }
_ssh() {
    [ "$SSH_TIMEOUT" = 6600 ] && [ "$1" = 'timeout 6400 bash -s' ] || return 99
    cat >"$work/guest-script"
    return "${guest_rc:-0}"
}
phase_api_poll
[ ! -e "$work/fail" ]
cmp "$ROOT/tests/os/api-poll-guest.sh" "$work/guest-script"
grep -q '#4887' "$work/pass"
rm "$work/guest-script"
provision_rc=1
if phase_api_poll; then exit 1; fi
[ ! -e "$work/guest-script" ]
provision_rc=0 guest_rc=1
SSH_ERR="$work/ssh-err"
echo 'API poll guest failed at dashboard-stopped (line 1, exit 1)' >"$SSH_ERR"
phase_api_poll >"$work/phase-output"
grep -q 'Guest stderr: API poll guest failed at dashboard-stopped' "$work/phase-output"
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 2 ]
bash -n "$ROOT/tests/os/api-poll-guest.sh"
echo 'selftest-api-poll: PASS'
