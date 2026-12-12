#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STACK="$ROOT/pithead"
GO_BINARY="${PITHEAD_GO_BINARY:-$ROOT/go/bin/pithead}"
RENDER="$ROOT/tests/stack/fixtures/config-2.0.0/render.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pithead-env-parity.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
CHECKS=0
FAILURES=0

[ -x "$GO_BINARY" ] || {
    echo "env-render parity: no Go binary at $GO_BINARY; run make go-build first" >&2
    exit 1
}

fail() {
    FAILURES=$((FAILURES + 1))
    printf 'FAIL: %s\n' "$1" >&2
    [ -z "${2:-}" ] || printf '  %s\n' "$2" >&2
}

pass() {
    CHECKS=$((CHECKS + 1))
    printf '.'
}

shim() {
    local shim_path="$1"
    cat >"$shim_path" <<SHIM
#!/usr/bin/env bash
printf '%s\n' "\${PITHEAD_GO_HELPER:-none}" >>"$WORK/calls.log"
"$GO_BINARY" "\$@"
rc=\$?
printf '%s rc=%s\n' "\${PITHEAD_GO_HELPER:-none}" "\$rc" >>"$WORK/calls.log"
exit "\$rc"
SHIM
    chmod +x "$shim_path"
}

render() {
    local dir="$1" input="$2" platform="$3"
    shift 3
    rm -rf "$dir"
    mkdir -p "$dir"
    (cd "$dir" && env "$@" bash "$RENDER" "$STACK" "$input" "$platform" >render.log 2>&1)
}

EXTRA_ENV=()
GO_ENV=()
EXPECT=accept

compare() {
    local name="$1" input="$2" platform="$3"
    local dir="$WORK/run" bash_env="$WORK/bash.env" go_env="$WORK/go.env" mode
    if ! render "$dir" "$input" "$platform" PITHEAD_IMPL=bash "${EXTRA_ENV[@]}"; then
        fail "$name: the Bash reference render failed" "$(tail -3 "$dir/render.log")"
        return
    fi
    cp "$dir/.env" "$bash_env"
    : >"$WORK/calls.log"
    if ! render "$dir" "$input" "$platform" PITHEAD_IMPL=env-render PITHEAD_GO_BINARY="$WORK/shim" "${EXTRA_ENV[@]}" "${GO_ENV[@]}"; then
        fail "$name: the render with env-render selected failed" "$(tail -3 "$dir/render.log")"
        return
    fi
    cp "$dir/.env" "$go_env"
    mode=$(stat -c %a "$dir/.env")
    if ! cmp -s "$bash_env" "$go_env"; then
        fail "$name: .env bytes differ between Bash and env-render" "$(diff "$bash_env" "$go_env" | head -5)"
        return
    fi
    if [ "$mode" != 600 ]; then
        fail "$name: the selected render left mode $mode, not 600"
        return
    fi
    if [ "$EXPECT" = accept ]; then
        grep -qx 'config-env rc=0' "$WORK/calls.log" && grep -qx 'config-compose-project rc=0' "$WORK/calls.log" ||
            {
                fail "$name: the Go side was not reached and accepted (silent fallback)" "$(tr '\n' ' ' <"$WORK/calls.log")"
                return
            }
    elif grep -qx 'config-env rc=0' "$WORK/calls.log"; then
        fail "$name: the Go side rendered a case that must fall back"
        return
    fi
    pass
}

shim "$WORK/shim"

for input in "$ROOT"/dashboard/tests/fixtures/config-2.0.0/inputs/*.json; do
    name=$(basename "$input" .json)
    for platform in 0 1; do
        compare "$name-$platform" "$input" "$platform"
    done
done

REFERENCE="$ROOT/dashboard/tests/fixtures/config-2.0.0/inputs/shipped-reference.json"
# shellcheck source=tests/integration/fixtures/payout-pairs.sh
source "$ROOT/tests/integration/fixtures/payout-pairs.sh"

payout_config() {
    jq -n --arg profile "$1" --arg host "$2" --arg m "$PAYOUT_MONERO1" --arg t "$PAYOUT_TARI1" --arg key "$PAYOUT_VIEW1" \
        '{profile:$profile,
          monero:{mode:"remote",wallet_address:$m,node_username:"u",node_password:"p",view_key:$key,remote:{host:$host,rpc_port:28081}},
          tari:{wallet_address:$t,mode:"off"},p2pool:{pool:"main",stratum_password:"fixed-stratum-password"},workers:{api_token:"fixed-worker-token-0123456789abcdef"},dashboard:{secure:true,host:"box.lan"}}' >"$WORK/payout-$1.json"
    printf '%s' "$WORK/payout-$1.json"
}
for payout_profile in balance performance privacy; do
    payout_input=$(payout_config "$payout_profile" 8.8.8.8)
    compare "remote-payout-tail-$payout_profile" "$payout_input" 0
    grep -qx 'PAYOUT_NODE_REMOTE=true' "$WORK/go.env" || fail "remote-payout-tail-$payout_profile: the PAYOUT_NODE_REMOTE tail is missing"
    [ "$(tail -n 2 "$WORK/go.env" | head -n 1)" = PAYOUT_NODE_REMOTE=true ] || fail "remote-payout-tail-$payout_profile: the tail is not last"
done
grep -q '^PAYOUT_NODE_PROXY=.' "$WORK/go.env" || fail "the privacy payout proxy did not render"
compare "no-tail-without-remote-payout" "$REFERENCE" 0
grep -q '^PAYOUT_NODE' "$WORK/go.env" && fail "the PAYOUT_NODE tail rendered without a remote payout node"

patched_config() {
    jq --arg value "$1" '.tari.explorer_url = $value' "$REFERENCE" >"$WORK/patched.json"
    printf '%s' "$WORK/patched.json"
}
for secret in 'a b c' 'a "b" $c '"'"'d'"'"' \e #f' ' lead' 'trail ' 'x #y' 'x#y' '$$' '\\' "it's" 'a=b' 'caf'$'\303\251'; do
    compare "quoting-trigger-[$(printf %q "$secret")]" "$(patched_config "$secret")" 0
    grep -q '^TARI_EXPLORER_URL=' "$WORK/go.env" || fail "quoting-trigger-[$secret]: TARI_EXPLORER_URL is missing"
done

EXPECT=decline
compare "unicode-space-falls-back" "$(patched_config $'a\u00a0b')" 0
EXTRA_ENV=()
GO_ENV=(LC_ALL=C.ISO-8859-1)
compare "non-utf8-locale-falls-back" "$REFERENCE" 0
GO_ENV=()

fallback_shim() {
    printf '#!/usr/bin/env bash\n%s\n' "$1" >"$WORK/fallback-binary"
    chmod +x "$WORK/fallback-binary"
}
for body in 'exit 125' 'exit 1' 'cat >/dev/null; printf "A=1\\n"' 'cat >/dev/null; printf "A=1\\n."; exit 3' 'kill -9 $$'; do
    fallback_shim "$body"
    cat >"$WORK/shim" <<SHIM
#!/usr/bin/env bash
exec "$WORK/fallback-binary" "\$@"
SHIM
    compare "binary-says-[$body]" "$REFERENCE" 0
done
printf '#!/bin/sh\n' >"$WORK/shim"
chmod -x "$WORK/shim"
compare "not-executable-binary" "$REFERENCE" 0
rm -f "$WORK/shim"
compare "absent-binary" "$REFERENCE" 0
EXPECT=accept

compose_oracle() {
    local impl="$1"
    shift
    env "$@" ORACLE_IMPL="$impl" ORACLE_SCRATCH="$WORK" PITHEAD_GO_BINARY="$WORK/shim" LC_ALL=C bash "$ROOT/tests/go-parity/env_oracle.sh" compose | od -An -c
}

shim "$WORK/shim"
compose_case() {
    local name="$1" expect_reach="$2" bash_out go_out
    shift 2
    bash_out=$(compose_oracle bash "$@")
    : >"$WORK/calls.log"
    go_out=$(compose_oracle env-render "$@")
    if [ "$bash_out" != "$go_out" ]; then
        fail "compose project $name: Bash and env-render answers differ" "$(printf 'bash: %s\ngo: %s' "$bash_out" "$go_out")"
    elif [ "$expect_reach" = reach ] && ! grep -qx 'config-compose-project rc=0' "$WORK/calls.log"; then
        fail "compose project $name: the Go side did not answer (silent fallback)" "$(tr '\n' ' ' <"$WORK/calls.log")"
    elif [ "$expect_reach" = fallback ] && grep -qx 'config-compose-project rc=0' "$WORK/calls.log"; then
        fail "compose project $name: the Go side answered a case that must fall back"
    else
        pass
    fi
}
printf 'COMPOSE_PROJECT_NAME=lab-1\n' >"$WORK/lab.env"
printf 'COMPOSE_PROJECT_NAME=a\nCOMPOSE_PROJECT_NAME=b\n' >"$WORK/two.env"
printf 'COMPOSE_PROJECT_NAME=Bad\n' >"$WORK/bad.env"
printf 'COMPOSE_PROJECT_NAME=caf\303\251\n' >"$WORK/utf8.env"
compose_case missing reach
compose_case file reach ORACLE_FILE="$WORK/lab.env"
compose_case override reach ORACLE_OVERRIDE=other-1
compose_case two-assignments reach ORACLE_FILE="$WORK/two.env"
compose_case invalid-value reach ORACLE_FILE="$WORK/bad.env"
compose_case non-ascii-file fallback ORACLE_FILE="$WORK/utf8.env"

shim "$WORK/shim"
: >"$WORK/calls.log"
handoff_out=$(PITHEAD_IMPL=help,env-render PITHEAD_GO_BINARY="$WORK/shim" bash "$STACK" version 2>&1) && handoff_rc=0 || handoff_rc=$?
bash_out=$(PITHEAD_IMPL=bash bash "$STACK" version 2>&1) || true
if [ "$handoff_rc" = 0 ] && [ "$handoff_out" = "$bash_out" ] && grep -qx 'none rc=0' "$WORK/calls.log"; then
    pass
else
    fail "a verb the Go binary does not own is not handed back to Bash with the same output" "rc=$handoff_rc $(tr '\n' ' ' <"$WORK/calls.log")"
fi

printf '\n%s render comparisons passed, %s failed\n' "$CHECKS" "$FAILURES"
[ "$FAILURES" -eq 0 ] && [ "$CHECKS" -gt 0 ]
