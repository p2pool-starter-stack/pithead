#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
# shellcheck source=tests/os/lib/redact-addr.sh
source "$HERE/lib/redact-addr.sh"
definition=$(sed -n '/^_monerod_evidence() {$/,/^}$/p' "$HERE/phases/provision-power-cut.sh")
[ -n "$definition" ]
fail() {
    echo "selftest-monerod-evidence: $1" >&2
    exit 1
}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
addr=$(printf '4%.0s' {1..94})
fixture_value=synthetic-pw-7f3a
data_dir=/data/pithead/data/monero-fixture
export addr fixture_value data_dir
podman() {
    case "$1" in
    ps) echo 'monerod Exited (1) 2 seconds ago' ;;
    logs) printf 'wallet %s\nMONERO_NODE_PASSWORD=%s\ncontainer-tail-marker\n' "$addr" "$fixture_value" ;;
    inspect) echo "$data_dir" ;;
    esac
}
tail() {
    if [ "$TAIL_MODE" = readable ]; then
        echo bitmonero-tail-marker
    else
        printf "tail: cannot open '%s' for reading: No such file or directory\n" "${*: -1}" >&2
        return 1
    fi
}
export -f podman tail
_ssh() {
    printf '%s' "$1" >"$work/ask"
    bash -c "$1"
}
run() { (
    eval "$1"
    _monerod_evidence
); }
for mode in readable unreadable; do
    export TAIL_MODE=$mode
    good=$(run "$definition") || true
    case "$good" in *"$addr"* | *"$fixture_value"*) fail "$mode: unredacted monerod evidence" ;; esac
    case "$good" in *'[redacted-address]'*'container-tail-marker'*) ;; *) fail "$mode: the container log tail was lost" ;; esac
    case "$good" in *'-- bitmonero.log (last 60 lines) --'*) ;; *) fail "$mode: the bitmonero.log heading was lost" ;; esac
    case "$good" in *"$data_dir"* | *'/data/pithead'*) fail "$mode: the evidence printed a data path" ;; esac
    case "$(cat "$work/ask")" in *'podman logs --tail 30 monerod'*'tail -n 60'*) ;; *) fail "$mode: the evidence command lost a tail" ;; esac
done
TAIL_MODE=readable
case "$(run "$definition")" in *bitmonero-tail-marker*) ;; *) fail "the bitmonero.log tail was not printed" ;; esac
TAIL_MODE=unreadable
case "$(run "$definition")" in *'bitmonero.log: unreadable'*) ;; *) fail "an unreadable bitmonero.log was not reported" ;; esac
case "$(run "${definition//| os_redact_addr/}")" in *"$addr"*) ;; *) fail "the fixture does not detect a missing filter" ;; esac
echo "selftest-monerod-evidence: PASS"
