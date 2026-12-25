# shellcheck shell=bash
: "${STACK_SUITE:?source through tests/stack/run.sh}"
echo "== unit: network.subnet private ranges (#4930) =="
# A /24 outside the private ranges the dashboard can dial unproxied: setup and apply refuse
# it and name the accepted ranges, while a stored config read on a read-only path (boot
# render, upgrade) warns but still parses so an update does not fail.
seed_env
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"172.40.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
rc=$?
assert_rc "non-private network.subnet rejected by apply" "$rc" "1"
assert_contains "non-private subnet message names accepted ranges" "$out" "172.16.0.0/12"
out="$(run_sourced "$V" eval 'PITHEAD_DRY_RUN=1; parse_and_validate_config' 2>&1)"
assert_rc "stored non-private subnet still parses on a read-only path" "$?" "0"
assert_contains "stored non-private subnet warns" "$out" "outside the private ranges"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"100.64.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
out="$(run_sourced "$V" eval 'PITHEAD_DRY_RUN=1; parse_and_validate_config' 2>&1)"
assert_rc "CGNAT network.subnet parses" "$?" "0"
assert_eq "CGNAT subnet prefix resolves" "$(run_sourced "$V" eval 'PITHEAD_DRY_RUN=1; parse_and_validate_config >/dev/null 2>&1; printf "%s" "$NETWORK_PREFIX"')" "100.64.0"
