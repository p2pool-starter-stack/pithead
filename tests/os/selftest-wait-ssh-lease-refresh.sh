#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
mkdir "$scratch/bin"
cat >"$scratch/bin/virsh" <<'STUB'
#!/bin/sh
[ "$1" = "domifaddr" ] || exit 1
n=$(cat "$LEASE_CALLS" 2>/dev/null || printf '0')
n=$((n + 1))
printf '%s' "$n" >"$LEASE_CALLS"
if [ "$n" -le 2 ]; then
    printf 'vnet0 mac ipv4 192.0.2.10/24\n'
else
    printf 'vnet0 mac ipv4 192.0.2.11/24\n'
fi
STUB
chmod +x "$scratch/bin/virsh"
for reader in _current_dhcp_ip _wait_dhcp_ip _wait_ssh; do
    sed -n -e "/^$reader() {.*}\$/{p;q;}" -e "/^$reader() {/,/^}/p" "$HERE/lib/core.sh"
done >"$scratch/readers.sh"
export VM=guest KEY=synthetic-key-path SSH_ERR="$scratch/ssh-err" LEASE_CALLS="$scratch/lease-calls" READERS="$scratch/readers.sh"
printf 'ssh: connect to host port 22: No route to host\n' >"$SSH_ERR"
out=$(PATH="$scratch/bin:$PATH" timeout 15 bash -c '
    set -uo pipefail
    source "$READERS"
    sleep() { :; }
    info() { printf "info: %s\n" "$*"; }
    _ssh() { [ "$ip" = "192.0.2.11" ]; }
    ip="192.0.2.10"
    _wait_ssh 10 && printf "ip=%s" "$ip"
') || fail 'a guest that moved to a new DHCP lease never became reachable'
[ "$out" = 'info: SSH probe: guest now holds DHCP lease 192.0.2.11 (was 192.0.2.10) — probing the new lease
ip=192.0.2.11' ] || fail "lease refresh did not adopt the new address: $out"
out=$(PATH="$scratch/bin:$PATH" timeout 15 bash -c '
    set -uo pipefail
    source "$READERS"
    sleep() { :; }
    info() { :; }
    _ssh() { return 255; }
    ip="192.0.2.10"
    if _wait_ssh 1; then printf "unexpected success"; exit 1; fi
    printf "ip=%s" "$ip"
') || fail 'an unreachable guest did not exhaust its deadline'
[ "$out" = 'ip=192.0.2.11' ] || fail "deadline run did not refresh to the live lease: $out"
printf 'PASS: _wait_ssh adopts a changed DHCP lease while probing and still exhausts an unreachable guest\n'
