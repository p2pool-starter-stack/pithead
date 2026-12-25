# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# network.subnet dialability: setup and apply refuse a subnet the dashboard cannot dial
# without a proxy, while a stored config outside the accepted ranges still renders on update.
# Sourced by tests/stack/run.sh immediately after test-config.sh, which builds the val sandbox.

echo "== unit: validate_network_subnet =="
for prefix in 10.0.0 172.16.0 172.28.0 172.31.0 192.168.0 100.64.0 100.127.0; do NETWORK_PREFIX="$prefix" run_sourced "$SANDBOX" validate_network_subnet >/dev/null 2>&1; assert_rc "dialable subnet accepted: $prefix" "$?" "0"; done
for prefix in 172.32.0 172.15.0 100.63.0 100.128.0 192.167.0 11.0.0 172.40.0; do
    NETWORK_PREFIX="$prefix" PITHEAD_CONFIG_SET=1 run_sourced "$SANDBOX" validate_network_subnet >/dev/null 2>&1; assert_rc "non-dialable subnet refused on set: $prefix" "$?" "1"
    out="$(NETWORK_PREFIX="$prefix" run_sourced "$SANDBOX" validate_network_subnet 2>&1)"; assert_rc "stored non-dialable subnet warns, does not fail: $prefix" "$?" "0"
    assert_contains "stored-subnet warning names the accepted ranges: $prefix" "$out" "100.64.0.0/10"
done
out="$(NETWORK_PREFIX=172.40.0 PITHEAD_CONFIG_SET=1 run_sourced "$SANDBOX" validate_network_subnet 2>&1)"; assert_contains "refusal names the accepted ranges" "$out" "172.16.0.0/12"

echo "== black-box: non-dialable network.subnet on apply =="
seed_env
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"%s"}, "p2pool":{"pool":"main"}, "dashboard":{"secure":true,"host":"box.lan"}, "network":{"subnet":"172.40.0.0/24"} }\n' "$WALLET" "$VALID_TARI" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
rc=$?
assert_rc "non-dialable network.subnet rejected on apply" "$rc" "1"
assert_contains "subnet refusal names the accepted ranges" "$out" "100.64.0.0/10"
