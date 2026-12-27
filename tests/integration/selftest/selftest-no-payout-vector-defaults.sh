#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
SELF="$(basename "${BASH_SOURCE[0]}")"

vector='(\$\{?(VALID_PRIMARY|VALID_SUBADDR|VALID_INTEGRATED|VALID_TARI[A-Z_]*|PAYOUT_MONERO[0-9]*|PAYOUT_TARI[0-9]*|CFG_VECTOR_XMR)\b|\b4[0-9AB][0-9A-Za-z]{90,}|\b12[0-9A-Za-z]{80,})'
default_re='\$\{[A-Za-z_0-9]*(WALLET|PAYOUT)[A-Za-z_0-9]*:?[-=][^}]*'"$vector"
assign_re='(^|[^A-Za-z0-9_])(WALLET|PAYOUT_WALLET|DEFAULT_WALLET|HARNESS_WALLET|HARNESS_TARI|PAYOUT_MONERO|PAYOUT_TARI)=["'"'"']?'"$vector"
miner_re='xmrig|--wallet[ =]|--user[ =]|"login"|stratum\+|start_miner|run_miner'

scan() {
    local f hits bad=""
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        hits=$(grep -nE "$default_re" "$f" | sed "s|^|$f:default: |")
        hits+=$(grep -nE "$assign_re" "$f" | sed "s|^|$f:assign: |")
        hits+=$(grep -nE "$vector" "$f" | sed -E 's/ +#.*$//' | grep -iE "$miner_re" | grep -vE '^[0-9]+:\s*#' | sed "s|^|$f:miner: |")
        [ -z "$hits" ] || bad+="$hits"$'\n'
    done < <(grep -rlE '.' --include='*.sh' "$@" | grep -v "/$SELF\$")
    [ -z "$bad" ] || {
        printf '%s' "$bad" | cut -c1-160 >&2
        return 1
    }
}

if [ "$#" -gt 0 ]; then
    scan "$@"
    exit $?
fi

echo "== a checksum vector is never a payout default or a miner input =="
work=$(mktemp -d "${TMPDIR:-/tmp}/payout-vector.XXXXXX")
trap 'rm -rf "$work"' EXIT
for op in ':-' '-' ':=' '='; do
    printf ': "${POOL_WALLET%s$VALID_PRIMARY}"\n' "$op" >"$work/default.sh"
    scan "$work" 2>/dev/null && {
        echo "$SELF: a vector default with the $op operator was not caught" >&2
        exit 1
    }
done
rm -f "$work/default.sh"
printf '%s\n' 'WALLET="$VALID_PRIMARY"' >"$work/assign.sh"
scan "$work" 2>/dev/null && {
    echo "$SELF: a vector assigned to a payout wallet was not caught" >&2
    exit 1
}
rm -f "$work/assign.sh"
printf '%s\n' 'xmrig --wallet "$PAYOUT_MONERO1"' >"$work/miner.sh"
scan "$work" 2>/dev/null && {
    echo "$SELF: a vector passed to a miner was not caught" >&2
    exit 1
}
rm -f "$work/miner.sh"
printf '%s\n' 'assert_rejects "$VALID_PRIMARY"' >"$work/validation.sh"
scan "$work" || {
    echo "$SELF: a validation-only use was flagged" >&2
    exit 1
}

if ! scan "$ROOT/tests/stack" "$ROOT/tests/integration"; then
    echo "$SELF: a checksum vector acts as a payout default or reaches a miner" >&2
    exit 1
fi
echo "$SELF: PASS"
