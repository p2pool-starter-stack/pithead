#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
_th_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)
source "$_th_dir/lib/redact-addr.sh"
tor_health_evidence() {
    printf '     --- guest evidence (#2359) ---\n'
    _ssh "echo '-- tor container state --'; podman ps -a --filter name=tor --format '{{.Names}} {{.Status}}' 2>&1
          echo '-- tor healthcheck --'; podman inspect tor --format '{{json .State.Health}}' 2>&1
          echo '-- tor bootstrap and warnings --'; podman logs tor 2>&1 | grep -E 'Bootstrapped|\[warn\]|\[err\]' | tail -40
          echo '-- tor container log --'; podman logs --tail 100 tor 2>&1" |
        tr -d '\r' | os_redact_addr | sed 's/^/     | /'
    case "${PIPESTATUS[0]}" in 124 | 255)
        printf '     | (the guest did not answer: ssh was refused or timed out)\n'
        ;;
    esac
}

_th_rc=0
_th_case() {
    case "$(cat "$_th_ask" 2>/dev/null)" in
    *"$2"*) printf 'ok: %s\n' "$1" ;;
    *)
        printf 'FAIL: %s — the #2359 dump never asked for: %s\n' "$1" "$2"
        _th_rc=1
        ;;
    esac
}

_th_self_test() {
    local out
    _th_ask=$(mktemp)
    out=$(mktemp)
    _ssh() {
        printf '%s' "$*" >>"$_th_ask"
        printf -- '-- tor container state --'
    }
    printf '== unit: the #2359 dump asks for tor'"'"'s own evidence ==\n'
    tor_health_evidence >"$out"
    _th_case "it shows tor's container status" "podman ps -a --filter name=tor"
    _th_case "it reads tor's own healthcheck verdict" "podman inspect tor --format '{{json .State.Health}}'"
    _th_case "it captures tor's own container log, not just the orchestration journal" \
        "podman logs --tail 100 tor"
    _th_case "it reads tor's bootstrap progress from the whole log, not the tail" \
        "podman logs tor 2>&1 | grep -E 'Bootstrapped"
    if grep -q '^     | -- tor container state' "$out"; then
        printf 'ok: the dump is prefixed so it reads inside the battery output\n'
    else
        printf 'FAIL: the #2359 dump is not prefixed, got: %s\n' "$(cat "$out")"
        _th_rc=1
    fi
    _th_addr=$(printf '4%.0s' {1..94})
    _ssh() { printf -- '-- tor container state --\nwallet %s ok\n' "$_th_addr"; }
    tor_health_evidence >"$out"
    if grep -qF '[redacted-address]' "$out" && ! grep -qF "$_th_addr" "$out"; then
        printf 'ok: the dump is redacted before it reaches the evidence\n'
    else
        printf 'FAIL: the #2359 dump printed an address unredacted, got: %s\n' "$(cat "$out")"
        _th_rc=1
    fi
    _ssh() { return 255; }
    printf 'ssh: connect to host 192.0.2.77 port 22: Connection refused\n' >"$_th_ask"
    SSH_ERR="$_th_ask" tor_health_evidence >"$out"
    if grep -q '^     | (the guest did not answer: ssh was refused or timed out)' "$out" && ! grep -qF '192.0.2.77' "$out"; then
        printf 'ok: an unanswered dump says so without the endpoint\n'
    else
        printf 'FAIL: an unanswered #2359 dump did not say so, got: %s\n' "$(cat "$out")"
        _th_rc=1
    fi
    _ssh() { return 125; }
    SSH_ERR="$_th_ask" tor_health_evidence >"$out"
    if grep -q 'did not answer' "$out"; then
        printf 'FAIL: a remote podman failure was reported as an unanswered guest\n'
        _th_rc=1
    else
        printf 'ok: a remote command failure is not called an unanswered guest\n'
    fi
    if (
        cd "$_th_dir/.." &&
            TH_ADDR="$_th_addr" CDPATH=. bash -c '. os/tor-health-evidence.sh && _ssh() { printf "wallet %s\n" "$TH_ADDR"; } && tor_health_evidence' 2>&1 |
            grep -qF '[redacted-address]'
    ); then
        printf 'ok: a relative source under CDPATH keeps the redacted dump\n'
    else
        printf 'FAIL: a relative source under CDPATH lost the redacted dump\n'
        _th_rc=1
    fi
    rm -f "$_th_ask" "$out"
    if [ "$_th_rc" -ne 0 ]; then
        printf '#2359 tor-health evidence self-test FAILED\n'
        return 1
    fi
    printf '#2359 tor-health evidence self-test passed\n'
}

if [ "${BASH_SOURCE[0]}" = "${0}" ] && [ "${1:-}" = "--self-test" ]; then
    _th_self_test
    exit $?
fi
