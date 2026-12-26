# shellcheck shell=bash
: "${STACK_SUITE:?source this fragment through tests/stack/run.sh}"
echo "== unit: network.subnet private-range gate (#4947) =="
for bad in 172.40.0.0/24 8.8.8.0/24 172.32.0.0/24 100.63.0.0/24 192.169.0.0/24; do
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"'"$bad"'"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    rc=$?
    assert_rc "non-private network.subnet $bad rejected" "$rc" "1"
    assert_contains "non-private $bad names accepted ranges" "$out" "100.64.0.0/10"
    assert_contains "non-private $bad names 172.16.0.0/12" "$out" "172.16.0.0/12"
done
for good in 10.84.0.0/24 172.31.0.0/24 192.168.4.0/24 100.64.0.0/24 100.127.0.0/24; do
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"'"$good"'"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    assert_rc "private network.subnet $good accepted" "$?" "0"
    assert_not_contains "private network.subnet $good is not refused" "$out" "must be in a supported private range"
done
seed_env
printf 'NETWORK_SUBNET=172.40.0.0/24\n' >>"$V/.env"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"172.40.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_rc "apply with a stored non-private subnet succeeds" "$?" "0"
assert_not_contains "stored non-private subnet in .env is not refused" "$out" "must be in a supported private range"
assert_contains "grandfathered subnet warns" "$out" "already-deployed"

seed_env
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"010.0.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_rc "network.subnet with a leading-zero octet rejected" "$?" "1"

rm -f "$V/.env"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"8.8.8.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(PATH="$V/bin:$PATH" run_sourced "$V" eval 'check_prerequisites() { :; }; preflight_resources() { exit 0; }; setup_confirmed' 2>&1)"
assert_rc "first setup with a non-private subnet is refused" "$?" "1"
assert_contains "first setup refusal names the accepted ranges" "$out" "100.64.0.0/10"

seed_env
printf 'MONERO_NODE_HOST=192.168.1.50\nNETWORK_SUBNET=172.28.0.0/24\n' >"$V/.env"
printf '{ "monero": {"mode":"remote","wallet_address":"%s","remote":{"host":"192.168.1.50"}}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"172.40.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$V/config.json"
out="$(PATH="$V/bin:$PATH" run_sourced "$V" eval 'check_prerequisites() { :; }; preflight_resources() { exit 0; }; setup_confirmed' 2>&1)"
assert_rc "retried remote-node setup with a changed non-private subnet is refused" "$?" "1"

subnet_box="$(cd "$SANDBOX" && pwd -P)/subnet-restore"
subnet_src="$subnet_box/source"
mkdir -p "$subnet_src" "$subnet_box/target/bin" "$subnet_box/stage"
cp "$STACK" "$subnet_box/target/pithead"
cp "$V/bin/docker" "$V/bin/sudo" "$subnet_box/target/bin/"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"172.40.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$CFG_VECTOR_XMR" >"$subnet_src/config.json"
printf 'NETWORK_SUBNET=172.40.0.0/24\n' >"$subnet_src/.env"
: >"$subnet_src/Caddyfile"
tar -czf "$subnet_box/archive" -C / "${subnet_src#/}/config.json" "${subnet_src#/}/.env" "${subnet_src#/}/Caddyfile"
printf 'NETWORK_SUBNET=172.28.0.0/24\n' >"$subnet_box/target/.env"
PITHEAD_RESTORE_STAGE_ROOT="$subnet_box/stage" PATH="$subnet_box/target/bin:$PATH" \
    run_sourced "$subnet_box/target" restore_apply "$subnet_box/archive" "" "$subnet_box/err" "$subnet_box/restored.json" >/dev/null 2>&1
assert_rc "setup-page restore accepts an archive's deployed non-private subnet" "$?" "0"
rm -f "$subnet_box/target/.env"
PITHEAD_CONFIG_FILE="$subnet_box/restored.json" PITHEAD_CONFIG_SET=1 PITHEAD_CONFIG_RESTORED=1 PATH="$subnet_box/target/bin:$PATH" \
    run_sourced "$subnet_box/target" parse_and_validate_config >/dev/null 2>&1
assert_rc "installer re-validation accepts the restored candidate" "$?" "0"
PITHEAD_CONFIG_FILE="$subnet_box/restored.json" PITHEAD_CONFIG_SET=1 PATH="$subnet_box/target/bin:$PATH" \
    run_sourced "$subnet_box/target" parse_and_validate_config >/dev/null 2>&1
assert_rc "the same subnet outside a restore is refused" "$?" "1"
PATH="$V/bin:$PATH" run_sourced "$V" restore_canonicalize_derived "$subnet_src/config.json" "$subnet_src/.env" "$subnet_src/Caddyfile" >/dev/null 2>&1
assert_rc "CLI restore accepts an archive's deployed non-private subnet" "$?" "0"
assert_contains "restored .env keeps the deployed subnet" "$(cat "$subnet_src/.env")" "NETWORK_SUBNET=172.40.0.0/24"
seed_env
