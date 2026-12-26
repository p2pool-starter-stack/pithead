#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib.sh
# shellcheck disable=SC1091
source "$HERE/../lib.sh"
# shellcheck source=tests/integration/lib/run-state.sh
# shellcheck disable=SC1091
source "$HERE/../lib/run-state.sh"

echo "== a service log row counts the noise line and cannot pass on an unreadable log (#4159) =="

fixture="$(mktemp -d "${TMPDIR:-${RUNNER_TEMP:-/tmp}}/service-log-count.XXXXXX")" || exit 1
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin"
cat >"$fixture/bin/docker" <<'STUB'
#!/bin/sh
[ "$1" = logs ] || exit 2
case $2 in
noisy)
    echo "[NOTICE]   (1) : New worker (8) forked"
    echo "[WARNING]  (1) : config : missing timeouts for backend 'docker-events'." >&2
    echo "[WARNING]  (8) : config : missing timeouts for backend 'docker-events'." >&2
    ;;
quiet) echo "[NOTICE]   (1) : New worker (8) forked" ;;
*)
    echo "Error response from daemon: No such container: $2" >&2
    exit 1
    ;;
esac
STUB
chmod +x "$fixture/bin/docker"
PATH="$fixture/bin:$PATH"
export IT_MODE=local IT_REMOTE_DIR="$fixture"

assert_eq "every matching line on either stream is counted" "$(service_log_count noisy 'missing timeouts')" "2"
assert_eq "a log without the line counts zero" "$(service_log_count quiet 'missing timeouts')" "0"
assert_eq "a log that cannot be read is not a zero" "$(service_log_count gone 'missing timeouts')" "0
unreadable"

echo "selftest-service-log-count: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ]
