# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== unit: a degraded up (3) does not stop a chain; a failed up does (#5116) =="
CHD="$SANDBOX/chain-degraded"
mkdir -p "$CHD"
cat >"$CHD/fake-pithead" <<'EOF'
#!/usr/bin/env bash
echo "ran $1" >>"$CHAIN_LOG"
[ "$1" = up ] && [ -n "${CHAIN_UP_RC:-}" ] && exit "$CHAIN_UP_RC"
exit 0
EOF
chmod +x "$CHD/fake-pithead"
: >"$CHD/order.log"
(
    cd "$CHD" || exit
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    export CHAIN_LOG="$CHD/order.log" CHAIN_UP_RC=3
    PITHEAD_SELF="$CHD/fake-pithead" run_chain up status
) >/dev/null 2>&1
assert_rc "a degraded up (3) does not stop the chain, but the chain exits 3" "$?" "3"
assert_eq "steps after a degraded up still run" "$(tr '\n' ',' <"$CHD/order.log")" "ran up,ran status,"
: >"$CHD/order.log"
(
    cd "$CHD" || exit
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    export CHAIN_LOG="$CHD/order.log" CHAIN_UP_RC=42
    PITHEAD_SELF="$CHD/fake-pithead" run_chain up status
) >/dev/null 2>&1
assert_rc "a failed up (42) still stops the chain" "$?" "42"
assert_eq "steps after a failed up do not run" "$(tr '\n' ',' <"$CHD/order.log")" "ran up,"
