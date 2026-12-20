#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
# shellcheck source=tests/os/lib/redact-addr.sh
source "$HERE/lib/redact-addr.sh"
definition=$(sed -n '/^_monerod_evidence() {$/,/^}$/p' "$HERE/phases/provision-power-cut.sh")
[ -n "$definition" ]
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
addr=$(printf '4%.0s' {1..94})
fixture_value=synthetic-pw-7f3a
_ssh() {
    printf '%s' "$1" >"$work/ask"
    printf 'wallet %s\nMONERO_NODE_PASSWORD=%s\nlog-tail-marker\n' "$addr" "$fixture_value"
}
run() {
    (
        eval "$1"
        _monerod_evidence
    )
}
good=$(run "$definition")
bad=$(run "${definition//| os_redact_addr/}")
case "$good" in *"$addr"* | *"$fixture_value"*) echo "unredacted monerod evidence" >&2 && exit 1 ;; esac
case "$good" in *'[redacted-address]'*'log-tail-marker'*) ;; *) echo "redacted evidence lost its tail" >&2 && exit 1 ;; esac
case "$bad" in *"$addr"*) ;; *) echo "fixture does not detect a missing filter" >&2 && exit 1 ;; esac
ask=$(cat "$work/ask")
for want in 'podman logs --tail 30 monerod' 'tail -n 60' '-- bitmonero.log (last 60 lines) --'; do
    case "$ask" in *"$want"*) ;; *) echo "evidence command lost: $want" >&2 && exit 1 ;; esac
done
case "$good" in *'/data/pithead'*) echo "evidence printed a data path" >&2 && exit 1 ;; esac
echo "selftest-monerod-evidence: PASS"
