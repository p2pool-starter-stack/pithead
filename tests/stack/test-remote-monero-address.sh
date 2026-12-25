# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
WALLET="${WALLET:-$VALID_PRIMARY}"
echo "== black-box: a remote Monero node needs a private IP address (#4924) =="
RMA="$SANDBOX/remote-monero-address"
mkdir -p "$RMA/bin"
cp "$STACK" "$RMA/pithead" && chmod +x "$RMA/pithead"
cp -R "$(dirname "$STACK")/build" "$RMA/build"
make_stubs "$RMA/bin"
rma_config() {
    jq -n --arg w "$WALLET" --arg t "$VALID_TARI" --arg h "$1" --arg th "${2:-}" '{
        monero:{mode:"remote",wallet_address:$w,remote:{host:$h}},
        tari:({wallet_address:$t} + if $th == "" then {} else {mode:"remote",remote:{host:$th}} end),
        p2pool:{pool:"mini"},dashboard:{secure:false,host:"box.lan"}}' >"$RMA/config.json"
}
rma_run() {
    (cd "$RMA" && printf '\nn\n' | DOCKER_LOG=/dev/null PATH="$RMA/bin:$PATH" ./pithead "$@" 2>&1)
}
rma_class() { if run_sourced "$SANDBOX" is_private_ip_literal "$1" >/dev/null 2>&1; then echo private; else echo refused; fi; }
rma_got=""
for rma_host in 10.0.0.5 172.16.0.5 172.31.255.254 192.168.50.10 100.64.0.1 100.127.255.254 fd00::10 ::ffff:10.1.2.3 ::ffff:100.64.0.1; do
    rma_got+="$rma_host $(rma_class "$rma_host")"$'\n'
done
assert_not_contains "every private range the dashboard reads is accepted" "$rma_got" "refused"
rma_got=""
for rma_host in node.example 10.0.0.5.example.com 9.9.9.9 172.32.0.1 100.128.0.1 2606:4700:4700::1111 ::ffff:9.9.9.9 010.0.0.5 10.1 ""; do
    rma_got+="$rma_host $(rma_class "$rma_host")"$'\n'
done
assert_not_contains "a name, a public address and a short form are refused" "$rma_got" "private"

RMA_TEXT="is not a private IP address"
rma_config node.example
rma_out=$(rma_run setup --skip-deps --skip-optimize)
assert_rc "setup refuses a remote Monero node given by name" "$?" "1"
assert_contains "setup names the field and the value" "$rma_out" "[ERROR] monero.remote.host \"node.example\" $RMA_TEXT"
rma_config 192.168.50.10 tari.example
rma_out=$(rma_run setup --skip-deps --skip-optimize)
assert_rc "setup accepts a private address, and a Tari node by name" "$?" "0"
assert_not_contains "an accepted node prints no address message" "$rma_out" "$RMA_TEXT"
assert_not_contains "doctor stays quiet on an accepted node" "$(rma_run doctor)" "$RMA_TEXT"

rma_config 9.9.9.9
cp "$RMA/.env" "$RMA/env.before"
rma_out=$(rma_run apply -y)
assert_rc "apply refuses a public address" "$?" "1"
assert_contains "apply names the field and the value" "$rma_out" "[ERROR] monero.remote.host \"9.9.9.9\" $RMA_TEXT"
assert_eq "a refused apply leaves .env alone" "$(cmp -s "$RMA/.env" "$RMA/env.before" && echo same)" "same"
assert_eq "the refusal survives the restore page's 240-character cut" \
    "$(tail -c 240 <<<"$rma_out" | grep -c 'monero.remote.host "9.9.9.9"')" "1"

rma_config node.example
rma_out=$(rma_run render)
assert_rc "the boot render keeps a machine that already names its node by host name" "$?" "0"
assert_contains "the boot render says what to change" "$rma_out" "[WARNING] monero.remote.host \"node.example\" $RMA_TEXT"
assert_eq "the boot render keeps the configured node" "$(run_sourced "$RMA" env_get_file "$RMA/.env" MONERO_NODE_HOST)" "node.example"
assert_contains "doctor warns about the stored name" "$(rma_run doctor)" "monero.remote.host \"node.example\" $RMA_TEXT"
jq '.monero.mode = "local"' "$RMA/config.json" >"$RMA/c.tmp" && mv "$RMA/c.tmp" "$RMA/config.json"
assert_not_contains "doctor ignores the stored name on a local node" "$(rma_run doctor)" "$RMA_TEXT"
unset RMA RMA_TEXT rma_out rma_got rma_host
unset -f rma_config rma_run rma_class
