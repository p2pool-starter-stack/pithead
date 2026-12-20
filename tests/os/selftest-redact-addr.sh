#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "== os_redact_addr helper =="
# shellcheck source=tests/os/lib/redact-addr.sh
source "$HERE/lib/redact-addr.sh"

key="$(printf 'a%.0s' $(seq 64))"
out="$(printf 'MINOTARI_WALLET_VIEW_PRIVATE_KEY=%s\n' "$key" | os_redact_addr)"
case "$out" in *"$key"*)
    printf 'view key survived\n' >&2
    exit 1
    ;;
esac
case "$out" in *'MINOTARI_WALLET_VIEW_PRIVATE_KEY=[redacted]'*) ;; *)
    printf 'view key not redacted: %s\n' "$out" >&2
    exit 1
    ;;
esac

addr="4$(printf 'A%.0s' $(seq 94))"
out="$(printf 'peer %s ok\n' "$addr" | os_redact_addr)"
case "$out" in *"$addr"*)
    printf '85+ base58 address survived\n' >&2
    exit 1
    ;;
esac
case "$out" in *'[redacted-address]'*) ;; *)
    printf 'address not redacted: %s\n' "$out" >&2
    exit 1
    ;;
esac

out="$(printf 'p2pool: height 3210987, stratum up\n' | os_redact_addr)"
case "$out" in 'p2pool: height 3210987, stratum up') ;; *)
    printf 'benign line changed: %s\n' "$out" >&2
    exit 1
    ;;
esac

printf 'selftest-redact-addr: PASS\n'
