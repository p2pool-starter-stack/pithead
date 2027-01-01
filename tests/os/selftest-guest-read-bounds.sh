#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
real_timeout=$(command -v timeout) || fail 'timeout is required'
mkdir "$scratch/bin"
cat >"$scratch/bin/timeout" <<'STUB'
#!/bin/sh
printf '%s\n' "$1" >>"$BOUNDS"
shift
exec "$REAL_TIMEOUT" 1 "$@"
STUB
cat >"$scratch/bin/virsh" <<'STUB'
#!/bin/sh
[ "$1" != "$HANG" ] || exec tail -f /dev/null
case "$1" in
domstate) echo running ;;
domifaddr) echo "vnet0 mac ipv4 192.0.2.10/24" ;;
esac
STUB
chmod +x "$scratch/bin/timeout" "$scratch/bin/virsh"
printf 'ssh: connect to host port 22: Connection refused\n' >"$scratch/ssh-err"
for reader in _boot_id _ssh_unreachable_reason _wait_dhcp_ip; do
    sed -n -e "/^$reader() {.*}\$/{p;q;}" -e "/^$reader() {/,/^}/p" "$HERE/lib/core.sh"
done >"$scratch/readers.sh"
grep -E '^vm_(state|lease_ip)\(\)' "$HERE/kvm-preflight.sh" >>"$scratch/readers.sh"
export REAL_TIMEOUT="$real_timeout" BOUNDS="$scratch/bounds" READERS="$scratch/readers.sh"
export VM=guest KEY=synthetic-key-path SSH_ERR="$scratch/ssh-err" ANSWER=''
guest_read() {
    : >"$BOUNDS"
    rc=0
    out=$(HANG="$1" PATH="$scratch/bin:$PATH" "$real_timeout" 15 bash -c '
        set -uo pipefail
        source "$READERS"
        sleep() { :; }
        _ssh() { printf "%s" "$ANSWER"; }
        eval "$1"' _ "$2") || rc=$?
    [ "$rc" != 124 ] || fail "$2 never returned while virsh $1 hung"
}
bounded() {
    [ -s "$BOUNDS" ] && ! awk '$1 !~ /^[0-9]+$/ || $1 > 10' "$BOUNDS" | grep . >/dev/null ||
        fail "$1 was not bounded to 10 seconds: $(tr '\n' ' ' <"$BOUNDS")"
    printf 'PASS: %s is bounded to 10 seconds\n' "$1"
}
guest_read none '_wait_dhcp_ip 60 && printf "%s" "$ip"'
[ "$rc" = 0 ] && [ "$out" = 192.0.2.10 ] || fail "a published lease was not read: rc $rc, '$out'"
guest_read domifaddr '_wait_dhcp_ip 3'
[ "$rc" = 1 ] || fail "a hung lease read returned $rc"
bounded 'a hung lease read while waiting for an address'
guest_read domstate '_ssh_unreachable_reason 192.0.2.10'
[[ $out == 'guest VM is not running (libvirt state: unknown)'* ]] || fail "a hung domain state gave: $out"
bounded 'a hung domain state read'
guest_read domifaddr '_ssh_unreachable_reason 192.0.2.10'
[[ $out == 'guest answers on the network but refuses port 22'* ]] || fail "a hung lease read hid the SSH answer: $out"
bounded 'a hung lease read while naming an unreachable guest'

uuid=00000000-0000-4000-8000-000000000001
ANSWER=$uuid$'\r\n'
guest_read none _boot_id
[ "$rc" = 0 ] && [ "$out" = "$uuid" ] || fail "a boot id was refused: rc $rc, '$out'"
printf 'PASS: a UUID is a boot id\n'
for ANSWER in 'Last login: banner text' '' "Last login: banner text"$'\n'"$uuid" "${uuid%?}"; do
    guest_read none _boot_id
    [ "$rc" != 0 ] && [ -z "$out" ] || fail "'$ANSWER' was taken as a boot id"
done
printf 'PASS: a banner, an empty answer, a banner before the UUID and a cut UUID are not boot ids\n'
