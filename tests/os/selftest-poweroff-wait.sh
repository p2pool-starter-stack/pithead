#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS_RUN_SUITE=1
SERIAL=$(mktemp)
# shellcheck source=tests/os/lib/core.sh
source "$HERE/lib/core.sh"
trap 'rm -f "$SERIAL" "$SERIAL.failed"' EXIT
VM=selftest-vm
(
    info() { :; }
    count=$(mktemp)
    sleep() { echo s >>"$count"; }
    _ssh() {
        echo "$SSH_TIMEOUT:$*" >"$count.ssh"
        return 255
    }
    virsh() {
        echo p >>"$count"
        [ "$(grep -c p "$count")" -ge 3 ] && echo "shut off" || echo running
    }
    _poweroff_wait 30 || exit 1
    [ "$(grep -c p "$count")" -eq 3 ] || exit 1
    [ "$(grep -c s "$count")" -eq 2 ] || exit 1
    [ "$(cat "$count.ssh")" = "30:systemctl poweroff" ] || exit 1
    : >"$count"
    virsh() { echo "shut off"; }
    _poweroff_wait 30 || exit 1
    [ ! -s "$count" ] || exit 1
    rm -f "$count" "$count.ssh"
    virsh() { echo running; }
    sleep() { command sleep 0.3; }
    start=$(date +%s)
    ! _poweroff_wait 1 || exit 1
    [ $(($(date +%s) - start)) -le 3 ] || exit 1
    virsh() { return 1; }
    ! _poweroff_wait 1 || exit 1
    _ssh() { command sleep 2; }
    start=$(date +%s)
    ! _poweroff_wait 1 || exit 1
    [ $(($(date +%s) - start)) -le 4 ] || exit 1
) || exit 1
echo "poweroff-wait: PASS"
