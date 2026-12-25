#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() {
    echo "selftest-evidence-redact: $1" >&2
    exit 1
}

FAKE_M="4$(printf 'A%.0s' {1..94})"
FAKE_T="12$(printf 'B%.0s' {1..89})"
export FAKE_M FAKE_T

# shellcheck source=tests/os/rollback-verdict.sh
source "$HERE/rollback-verdict.sh"

(
    bad_verdict="{\"verdict\":{\"outcome\":\"rolled_back\",\"blocking\":[\"detail: $FAKE_M\"]}}"
    out=$(rollback_verdict_check "$bad_verdict" "container dashboard" 2>&1) || true
    case "$out" in *"$FAKE_M"*) exit 2 ;; esac
    case "$out" in *"$FAKE_T"*) exit 3 ;; esac
) || fail "rollback_verdict_check leaked a payout address (exit $?)"

(
    bad_flag="{\"to\":\"2.0.2\",\"blocking\":[\"doctor: $FAKE_M\", \"x: $FAKE_T\"]}"
    out=$(rollback_blocking_check "$bad_flag" . "missing needle" 2>&1) || true
    case "$out" in *"$FAKE_M"*) exit 4 ;; esac
    case "$out" in *"$FAKE_T"*) exit 5 ;; esac
) || fail "rollback_blocking_check leaked a payout address (exit $?)"

(
    _ssh() { printf 'addr=%s  peer=%s\n' "$FAKE_M" "$FAKE_T"; }
    dest=$(mktemp)
    trap 'rm -f "$dest"' EXIT
    rollback_evidence "$dest"
    grep -qF "$FAKE_M" "$dest" && exit 6
    grep -qF "$FAKE_T" "$dest" && exit 7
    grep -qF '[redacted-address]' "$dest" || exit 8
) || fail "rollback_evidence leaked payout addresses in evidence file (exit $?)"

OS_RUN_SUITE=1
# shellcheck source=tests/os/phases/update-dashboard.sh
source "$HERE/phases/update-dashboard.sh"

(
    leaky=$(printf 'rejected payout=%s peer=%s tail' "$FAKE_M" "$FAKE_T")
    got=$(_leg4_excerpt 200 "$leaky")
    [ -n "$got" ] || exit 9
    case "$got" in *"$FAKE_M"*) exit 10 ;; esac
    case "$got" in *"$FAKE_T"*) exit 11 ;; esac
    case "$got" in *'[redacted-address]'*) ;; *) exit 12 ;; esac
    case "$got" in *tail*) ;; *) exit 13 ;; esac
    short=$(_leg4_excerpt 120 "$got$got$got")
    [ "${#short}" -le 120 ] || exit 14
) || fail "leg 4 excerpt path leaked a payout address (exit $?)"

(
    _ssh() { printf 'guest payout=%s peer=%s\n' "$FAKE_M" "$FAKE_T"; }
    dest=$(mktemp)
    trap 'rm -f "$dest"' EXIT
    _leg4_install_capture "$dest"
    grep -qF "$FAKE_M" "$dest" && exit 15
    grep -qF "$FAKE_T" "$dest" && exit 16
    grep -qF '[redacted-address]' "$dest" || exit 17
) || fail "leg 4 install capture leaked payout addresses into the evidence file (exit $?)"

# shellcheck source=tests/os/lib/redact-addr.sh
source "$HERE/lib/redact-addr.sh"

(
    key=$(printf 'ab%.0s' {1..32})
    out=$(printf '%s\n' "view_key=$key" '"spend_key": "short-secret"' "SecretKey($key)" 'seed words: abandon ability' \
        "unnamed $key" "address $FAKE_T" 'peer 172.18.0.5' 'emoji 🐢🐇' 'wallet reopened' | os_redact_wallet_log) || exit 18
    for leak in "$key" "$FAKE_T" short-secret abandon 172.18.0.5 🐢; do
        case "$out" in *"$leak"*) exit 19 ;; esac
    done
    case "$out" in *'wallet reopened'*) ;; *) exit 20 ;; esac
) || fail "wallet log redaction leaked a key, address or identity (exit $?)"

echo 'selftest-evidence-redact: PASS'
