# shellcheck shell=bash
: "${STACK_SUITE:?source this fragment through tests/stack/run.sh}"
echo "== unit: network.subnet private-range gate (#4947) =="
for bad in 172.40.0.0/24 8.8.8.0/24 172.32.0.0/24 100.63.0.0/24 192.169.0.0/24; do
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"'"$bad"'"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    rc=$?
    assert_rc "non-private network.subnet $bad rejected" "$rc" "1"
    assert_contains "non-private $bad names accepted ranges" "$out" "100.64.0.0/10"
    assert_contains "non-private $bad names 172.16.0.0/12" "$out" "172.16.0.0/12"
done
for good in 10.84.0.0/24 172.31.0.0/24 192.168.4.0/24 100.64.0.0/24 100.127.0.0/24; do
    seed_env
    printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"'"$good"'"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
    out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    assert_not_contains "private network.subnet $good is not refused" "$out" "must be in a private range"
done
seed_env
printf 'NETWORK_SUBNET=172.40.0.0/24\n' >>"$V/.env"
printf '{ "monero": {"mode":"local","wallet_address":"%s","node_username":"u","node_password":"p"}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"main"}, "network":{"subnet":"172.40.0.0/24"}, "dashboard":{"secure":true,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_not_contains "stored non-private subnet in .env is not refused" "$out" "must be in a private range"
assert_contains "grandfathered subnet warns" "$out" "already-deployed"
