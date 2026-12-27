#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
conf="$ROOT/os/rootfs/pithead-podman-events.conf"
fail() {
    echo "FAIL: $*" >&2
    exit 1
}
[ "$(awk '/^\[/{s=$0} /^[[:space:]]*events_logger[[:space:]]*=/{print s, $0}' "$conf" | tr -d ' ')" = '[engine]events_logger="file"' ] ||
    fail "events_logger is not set to file under [engine]"
grep -q '^events_logfile_max_size = 134217728$' "$conf" ||
    fail "events_logfile_max_size is not 128 MiB, so the 24h window in the docs can rotate away"
grep -q 'journald' "$conf" && fail "the shipped Podman config names journald"
grep -Eq '^COPY os/rootfs/pithead-podman-events\.conf /etc/containers/containers\.conf\.d/pithead-events\.conf$' "$ROOT/os/rootfs/Dockerfile" ||
    fail "the Dockerfile does not install the events config under containers.conf.d"
grep -q 'containers/containers.conf.d/pithead-events.conf' "$ROOT/tests/os/verify-image.sh" ||
    fail "verify-image.sh does not check the baked events config"
echo "PASS: Podman events go to a file, not journald"
