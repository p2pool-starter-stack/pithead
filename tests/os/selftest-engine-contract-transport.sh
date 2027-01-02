#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT_DIR="$ROOT/tests/os"
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
source "$SCRIPT_DIR/appliance-engine-contract-leg.sh"
work=$(mktemp -d "$TMPDIR/engine-transport.XXXXXX")
trap 'rm -rf "$work"' EXIT
SSH_ERR="$work/ssh.err"
ok() { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; }
git() {
    if [ "${3:-}/${4:-}" = 'rev-parse/723b1d7200543c09ac8ad1201b213a4625ba66ec^{commit}' ]; then
        command git -C "$2" rev-parse HEAD
    else
        command git "$@"
    fi
}
_ssh() (
    exec 2>"$SSH_ERR"
    if [ "$mode" = transport ]; then
        printf 'fixture SSH transport refusal\n' >&2
        exit 255
    fi
    bash() {
        if [ "$mode" = guest ]; then
            printf 'fixture guest contract refusal\n' >&2
            return 42
        fi
        [ -f "$1" ] || return 43
        printf 'appliance engine contract: PASS\n'
        [ "$mode" != false-pass ]
    }
    eval "$1"
)
for mode in guest transport false-pass; do
    rc=0
    appliance_engine_contract_leg >"$work/$mode.log" 2>&1 || rc=$?
    [ "$rc" -ne 0 ]
    grep -Fq 'FAIL: appliance engine contract failed' "$work/$mode.log"
done
grep -Fq 'fixture guest contract refusal' "$work/guest.log" || {
    echo 'FAIL: guest stderr was not reported' >&2
    exit 1
}
grep -Fq 'fixture SSH transport refusal' "$work/transport.log" || {
    echo 'FAIL: SSH transport stderr was not reported' >&2
    exit 1
}
mode=pass
appliance_engine_contract_leg >"$work/pass.log" 2>&1
grep -Fq 'PASS: CLI engine forms pass' "$work/pass.log"
# shellcheck disable=SC2329
guest() (
    cd() { :; }
    docker() {
        case "$*" in
        *'{{.Name}}'*) echo /fixture-probe ;;
        *) echo fixture-value ;;
        esac
    }
    python3() {
        [ "${5##*/}" != compose.json ] || [ "${3##*/}" != rc3.json ] || [ "$rc3" != refused ] || {
            echo "engine form refused: ['ps', '--filter', 'status=restarting']: exit 125"
            return 1
        }
    }
    export rc3
    export -f cd docker python3
    bash "$SCRIPT_DIR/engine-contract-guest.sh"
)
rc3=refused
guest >"$work/guest-refused.log" 2>&1
grep -Fq 'appliance engine contract: PASS' "$work/guest-refused.log"
rc3=accepted
if guest >"$work/guest-accepted.log" 2>&1; then
    echo 'FAIL: the guest passed although the RC3 forms were accepted' >&2
    exit 1
fi
grep -Fq 'negative control did not reproduce' "$work/guest-accepted.log"
printf 'engine contract transport selftest: PASS\n'
