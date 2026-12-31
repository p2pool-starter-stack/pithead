#!/usr/bin/env bash
#
# Self-test for the merge-mining submission leg (run-mergemine-submit.sh, #2586), driven against a
# stubbed `rx` — no bench, no docker. Pins: (1) the fixture's ROW lines become verdicts one for
# one, and output with no ROW line is a failure, never a silent pass; (2) a box without both
# wallets skips the phase in the "missing" class; (3) a capture that never arrives fails and the
# validator still runs; (4) the leg never drives the live stack (no compose, no pithead CLI, only
# itest-mm-* containers) and points P2Pool at the recording node, not the bench's Tari.
#
# Standalone (not sourced by selftest.sh), same reasoning as the other run-*.sh self-tests.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
export INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-mergemine-submit.sh
source "$HERE/../lib/run-mergemine-submit.sh"

OUT_DIR="$(mktemp -d)"
trap 'rm -rf "$OUT_DIR"' EXIT
RX_LOG="$OUT_DIR/rx.log"
TARGET="$OUT_DIR/target"
mkdir -p "$TARGET/build/p2pool"
PIN_HASH="$(printf 'feed%.0s' {1..16})"
printf 'FROM scratch\nARG P2POOL_VERSION=v0.1\nARG P2POOL_HASH=%s\n' "$PIN_HASH" >"$TARGET/build/p2pool/Dockerfile"
STUB_VALIDATE=""
rx() {
    printf '%s\n' "$1" >>"$RX_LOG"
    case "$1" in
    *build/p2pool/Dockerfile*) (cd "$TARGET" && bash -c "$1") ;;
    *"validate /work"*) printf '%s\n' "$STUB_VALIDATE" ;;
    *mktemp*) echo /tmp/itest-mm.test ;;
    *"grep -c"*) echo 0 ;;
    *) : ;;
    esac
}
sleep() { :; }

reset() {
    IT_PASS=0 IT_FAIL=0 IT_FAILED_NAMES=""
    IT_SKIPPED=0 IT_SKIPPED_PHASES=0 IT_SKIPPED_MISSING=0 IT_SKIPPED_NAMES=""
    : >"$RX_LOG"
}
T_PASS=0 T_FAIL=0
check() { if [ "$2" = "$3" ]; then T_PASS=$((T_PASS + 1)); else T_FAIL=$((T_FAIL + 1)) && echo "FAIL: $1 (got [$2], want [$3])"; fi; }

echo "== the throwaway P2Pool is the shipped pin =="
shipped="$(TARGET="$HERE/../../.." && _mm_p2pool_pin)"
check "build/p2pool/Dockerfile pins one version and one archive hash" "$([[ "$shipped" =~ ^v[0-9.]+\ [0-9a-f]{64}$ ]] && echo yes)" yes

mkdir -p "$OUT_DIR/swap/build/p2pool"
printf 'FROM scratch\nARG P2POOL_HASH=%s\nARG P2POOL_VERSION=v0.1\n' "$PIN_HASH" >"$OUT_DIR/swap/build/p2pool/Dockerfile"
check "the version comes first in any ARG order" "$(TARGET="$OUT_DIR/swap" && _mm_p2pool_pin)" "v0.1 $PIN_HASH"

echo "== ROW lines map one for one; INFO lines are not verdicts =="
reset
_mm_rows mergemine-submit $'INFO height=350000\nROW PASS 350000: accepted\nROW FAIL 350000: legacy ACCEPTED\nROW PASS 350001: rejected' >/dev/null 2>&1
p=$IT_PASS f=$IT_FAIL
check "two ROW PASS lines pass" "$p" 2
check "one ROW FAIL line fails" "$f" 1

echo "== no ROW line at all is a failure, never a silent pass =="
reset
_mm_rows mergemine-submit $'error: something\nINFO only' >/dev/null 2>&1
check "output without ROW lines fails once" "$IT_FAIL" 1

echo "== no Tari wallet in config.json: phase skipped as missing, nothing built =="
reset
BASELINE_CONFIG='{"monero":{"wallet_address":"4xyz"},"tari":{}}'
run_mergemine_submit >/dev/null 2>&1
check "missing wallet skips the phase" "$IT_SKIPPED_PHASES" 1
check "missing wallet is not a failure" "$IT_FAIL" 0
check "missing wallet builds nothing" "$(grep -c 'docker build' "$RX_LOG")" 0

echo "== an unusable pin: one failure, nothing built =="
BASELINE_CONFIG='{"monero":{"wallet_address":"4xyz"},"tari":{"wallet_address":"12abc"}}'
v="ARG P2POOL_VERSION=v0.1" h="ARG P2POOL_HASH=$PIN_HASH"
for pin in "$v" "$h" "$v\nARG P2POOL_HASH= " "$v\n${h%??}" "$v\n${h%?}g" "$v;x\n$h" "${v%.1}\n$h" "${v%1}.1\n$h" \
    "$v\n$h\n${h%?}e" "$v\n${v%1}2\n$h" "$v\n$h\n ENV P2POOL_HASH=$PIN_HASH"; do
    reset
    printf 'FROM scratch\n%b\n' "$pin" >"$TARGET/build/p2pool/Dockerfile"
    run_mergemine_submit >/dev/null 2>&1
    check "an unusable pin fails the phase once" "$IT_FAIL" 1
    check "an unusable pin builds nothing" "$(grep -c 'docker build' "$RX_LOG")" 0
done
printf 'FROM scratch\n# P2POOL_HASH is the archive\n%b\nRUN echo ${P2POOL_HASH}\n' "$v\n$h" >"$TARGET/build/p2pool/Dockerfile"

echo "== capture never arrives: fails, validator still runs, live stack untouched =="
reset
BASELINE_CONFIG='{"monero":{"wallet_address":"4xyz"},"tari":{"wallet_address":"12abc"}}'
MM_CAPTURE_TIMEOUT=0
STUB_VALIDATE=$'ROW PASS 349999: rejected\nROW PASS 350000: accepted'
run_mergemine_submit >"$OUT_DIR/run.log" 2>&1
check "P2Pool is built with the tested tree's own pin" "$(grep 'docker build -t itest-mm-p2pool' "$RX_LOG")" "docker build -t itest-mm-p2pool build/p2pool"
check "the log names the tested tree's version and hash" "$(grep -cE 'and P2Pool v0\.1$|archive sha256 '"$PIN_HASH"'\)' "$OUT_DIR/run.log")" 2
check "missing submissions fail once" "$IT_FAIL" 1
check "validator rows still counted" "$IT_PASS" 2
check "P2Pool dials the recording node" "$(grep -c -- '--merge-mine tari://127.0.0.1:48142' "$RX_LOG")" 1
check "no compose or pithead CLI call" "$(grep -cE 'docker compose|docker-compose|pithead ' "$RX_LOG")" 0
check "only itest-mm containers are named" "$(grep -oE -- '--name [a-z-]+' "$RX_LOG" | grep -vc 'itest-mm-')" 0
check "work dir and containers cleaned up" "$(grep -c 'docker rm -f itest-mm-p2pool itest-mm-tari' "$RX_LOG")" 2

echo "selftest-mergemine-submit: $T_PASS passed, $T_FAIL failed"
[ "$T_FAIL" -eq 0 ]
