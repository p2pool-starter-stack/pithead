#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "== os_redact_addr helper =="
# shellcheck source=tests/os/lib/redact-addr.sh
source "$HERE/lib/redact-addr.sh"

expect() {
    local label=$1 input=$2 want=$3 got
    got="$(printf '%s\n' "$input" | os_redact_addr)"
    if [ "$got" != "$want" ]; then
        printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "$label" "$want" "$got" >&2
        exit 1
    fi
    printf '  ok: %s\n' "$label"
}

key="$(printf 'a%.0s' $(seq 64))"
expect "a wallet view key assignment is masked whole" \
    "MINOTARI_WALLET_VIEW_PRIVATE_KEY=$key" \
    "MINOTARI_WALLET_VIEW_PRIVATE_KEY=[redacted]"

token="$(printf 'Z%.0s' $(seq 85))"
expect "an 85-character base58 token outside the Monero shape is masked" \
    "peer $token ok" \
    "peer [redacted-address] ok"

expect "an 84-character base58 token survives" \
    "peer ${token%?} ok" \
    "peer ${token%?} ok"

expect "a benign line survives unchanged" \
    "p2pool: height 3210987, stratum up" \
    "p2pool: height 3210987, stratum up"

echo "selftest-redact-addr: PASS"
