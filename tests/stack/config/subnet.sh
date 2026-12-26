# shellcheck shell=bash
: "${STACK_SUITE:?source through tests/stack/run.sh}"
echo "== unit: network.subnet private ranges (#4930) =="
seed_env
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"172.40.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
rc=$?
assert_rc "non-private network.subnet rejected by apply" "$rc" "1"
assert_contains "non-private subnet message names accepted ranges" "$out" "172.16.0.0/12"
out="$(run_sourced "$V" eval 'PITHEAD_DRY_RUN=1; parse_and_validate_config' 2>&1)"
assert_rc "stored non-private subnet still parses on a read-only path" "$?" "0"
assert_contains "stored non-private subnet warns" "$out" "outside the private ranges"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"100.64.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(run_sourced "$V" eval 'PITHEAD_DRY_RUN=1; parse_and_validate_config' 2>&1)"
assert_rc "CGNAT network.subnet parses" "$?" "0"
assert_eq "CGNAT subnet prefix resolves" "$(run_sourced "$V" eval 'PITHEAD_DRY_RUN=1; parse_and_validate_config >/dev/null 2>&1; printf "%s" "$NETWORK_PREFIX"')" "100.64.0"
for subnet_case in 10.0.0:0 10.255.255:0 172.15.0:1 172.16.0:0 172.31.255:0 172.32.0:1 \
    192.167.0:1 192.168.0:0 192.169.0:1 100.63.0:1 100.64.0:0 100.127.0:0 100.128.0:1 8.8.8:1; do
    jq --arg s "${subnet_case%:*}.0/24" '.network.subnet=$s' "$V/config.json" >"$V/config.tmp" && mv "$V/config.tmp" "$V/config.json"
    run_sourced "$V" eval 'PITHEAD_DRY_RUN=1; PITHEAD_CONFIG_SET=1; parse_and_validate_config' >/dev/null 2>&1
    assert_rc "network.subnet ${subnet_case%:*}.0/24 range edge" "$?" "${subnet_case#*:}"
done
jq '.network.subnet="172.40.0.0/24"' "$V/config.json" >"$V/config.tmp" && mv "$V/config.tmp" "$V/config.json"
out="$(run_sourced "$V" eval 'setup() { PITHEAD_DRY_RUN=1 PITHEAD_CONFIG_SET=1 parse_and_validate_config; }; record_machine_role() { :; }; control_consume_provisioning_marker() { :; }; firstboot_wizard --restore-pending' 2>&1)"
assert_rc "carried restore finishes setup with a non-private subnet" "$?" 0
assert_contains "carried restore setup warns" "$out" "outside the private ranges"
