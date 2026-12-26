#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCKERFILE="$HERE/../../os/rootfs/Dockerfile"

fail() {
    echo "selftest-uplink-network: $*" >&2
    exit 1
}

line="$(grep -F '/etc/systemd/network/10-wired.network' -B1 "$DOCKERFILE" | grep -F "RUN printf '" | head -1)"
[ -n "$line" ] || fail "no RUN printf writing 10-wired.network in $DOCKERFILE"
fmt="${line#*RUN printf \'}"
fmt="${fmt%%\'*}"
rendered="$(printf '%b' "$fmt")"

want() {
    grep -qxF "$1" <<<"$rendered" || fail "10-wired.network lacks '$1'"
}
refuse() {
    ! grep -qxF "$1" <<<"$rendered" || fail "10-wired.network still has '$1'"
}

want 'DHCP=ipv4'
want 'IPv6AcceptRA=no'
refuse 'DHCP=yes'
refuse 'DHCP=ipv6'
refuse 'IPv6AcceptRA=yes'
want 'Name=en*'
want 'Name=eth*'

echo "selftest-uplink-network OK"
