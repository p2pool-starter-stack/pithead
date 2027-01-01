#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
# shellcheck source=tests/integration/lib/fault-rules.sh
source "$HERE/../lib/fault-rules.sh"
# shellcheck source=tests/integration/lib/run-tor-probe-fault.sh
source "$HERE/../lib/run-tor-probe-fault.sh"

OUT_DIR=$(mktemp -d "${TMPDIR:-${RUNNER_TEMP:-${TMP:-/tmp}}}/tor-state-writes.XXXXXX")
trap 'rm -rf "$OUT_DIR"' EXIT
FAIL=0
expect() {
    local name="$1" pass="$2" fail="$3" writes="$4"
    if [ "$IT_PASS" != "$pass" ] || [ "$IT_FAIL" != "$fail" ]; then
        printf 'FAIL: %s: pass=%s fail=%s, expected %s/%s\n' "$name" "$IT_PASS" "$IT_FAIL" "$pass" "$fail" >&2
        FAIL=$((FAIL + 1))
    fi
    if [ -n "$writes" ] && ! grep -qx "writes: $writes in 30s" "$OUT_DIR/tor-state-writes.log"; then
        printf 'FAIL: %s: log lacks writes: %s\n' "$name" "$writes" >&2
        FAIL=$((FAIL + 1))
    fi
}
samples() {
    local i
    for ((i = 0; i < 30; i++)); do
        printf '1234 2026-12-13 10:00:%02d.000000000 +0000\n' "$((i < $1 ? 0 : (i < $2 ? 1 : 2)))"
    done
}
run_case() {
    IT_PASS=0 IT_FAIL=0
    tor_state_write_probe >/dev/null 2>&1
}

echo "== Tor state-write probe passes a state file unchanged for 30 seconds =="
rx() { samples 30 30; }
run_case
expect unchanged 2 0 0

echo "== Tor state-write probe passes one write in 30 seconds =="
rx() { samples 10 30; }
run_case
expect one-write 2 0 1

echo "== Tor state-write probe fails two writes in 30 seconds =="
rx() { samples 10 20; }
run_case
expect two-writes 1 1 2

echo "== Tor state-write probe counts a rename with the same timestamp as a write =="
rx() {
    samples 30 30 | sed '16,$s/^1234 /5678 /'
}
run_case
expect rename 2 0 1

echo "== Tor state-write probe fails when the state file cannot be sampled =="
rx() { return 1; }
run_case
expect unreadable 0 1 ''

echo "== Tor state-write probe fails a short sample =="
rx() { samples 30 30 | head -n 20; }
run_case
expect short 0 1 ''

echo "== Tor state-write probe fails a missing state file =="
rx() { samples 30 30 | sed '5s/.*/missing/'; }
run_case
expect missing 0 1 ''

[ "$FAIL" -eq 0 ] || exit 1
echo "Tor state-write probe selftest passed"
