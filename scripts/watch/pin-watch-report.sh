#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PIN_WATCH="${PIN_WATCH:-$ROOT/scripts/watch/pin-watch.sh}"
RESOLVE_PINS="${RESOLVE_PINS:-$ROOT/scripts/release/resolve-pins.sh}"
STAMP='^_Last fully successful check:'

[ $# -eq 1 ] || {
    echo "usage: pin-watch-report.sh <report.md>" >&2
    exit 2
}
report="$1"
rc=0
bash "$PIN_WATCH" >"$report" || rc=1
if [ ! -s "$report" ]; then
    echo "The pin watcher produced no report at all — see the run log." >"$report"
    rc=1
fi
digests="$(mktemp)"
trap 'rm -f "$digests"' EXIT
RESOLVE_PINS_MISMATCH_OK=1 bash "$RESOLVE_PINS" >"$digests" 2>&1 || rc=1
if [ "$rc" != 0 ]; then
    grep -v "$STAMP" "$report" >"$report.tmp" || true
    mv "$report.tmp" "$report"
fi
{
    printf '\n## Third-party image digest pins\n\n```text\n'
    cat "$digests"
    printf '```\n'
} >>"$report"
exit "$rc"
