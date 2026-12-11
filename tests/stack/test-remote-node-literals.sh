# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
: "${V:?}" "${WALLET:?}" "${VALID_TARI:?}" "${ROOT:?}"

echo "== private IP literals only for remote nodes (#4710) =="
for h in 10.0.0.1 10.255.255.255 172.16.0.1 172.31.255.255 192.168.1.20 100.64.0.1 100.127.255.255 fc00::1 fd12:3456::1 ::ffff:10.1.2.3 ::ffff:192.168.1.5; do
    run_sourced "$V" is_private_ip_literal "$h"
    assert_rc "private literal $h accepted" "$?" "0"
done
for h in 127.0.0.1 127.1 0.0.0.0 169.254.169.254 224.0.0.1 255.255.255.255 8.8.8.8 11.0.0.1 172.15.0.1 172.32.0.1 192.169.0.1 100.63.255.255 100.128.0.1 \
    ::1 :: fe80::1 fe80::1%eth0 fd00::1%eth0 ff02::1 2001:4860:4860::8888 fe00::1 fb00::1 ::ffff:8.8.8.8 ::ffff:127.0.0.1 ::ffff:169.254.1.1 ::ffff:0:10.0.0.1 \
    010.0.0.1 10.0.0.01 10.1 10.0.0 167772161 0x0a000001 012.0.0.1 10.0.0.1/8 " 10.0.0.1" "10.0.0.1 " 10.0.0.1.example.com 192.168.1.1.nip.io localhost node.invalid node.example "" 1e3.0.0.1; do
    run_sourced "$V" is_private_ip_literal "$h"
    assert_rc "non-private or non-literal '$h' refused" "$?" "1"
done
for node in monero tari; do
    for h in node.invalid 10.0.0.1.example.com 8.8.8.8 127.0.0.1 169.254.169.254 fe80::1 ::ffff:8.8.8.8 fd00::1%eth0 010.0.0.1; do
        seed_env
        if [ "$node" = monero ]; then
            printf '{ "monero": {"mode":"remote","wallet_address":"%s","remote":{"host":"%s"}}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false,"host":"box.lan"} }\n' "$WALLET" "$h" >"$V/config.json"
        else
            printf '{ "monero": {"mode":"local","wallet_address":"%s"}, "tari":{"wallet_address":"'"$VALID_TARI"'","mode":"remote","remote":{"host":"%s"}}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false,"host":"box.lan"} }\n' "$WALLET" "$h" >"$V/config.json"
        fi
        out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
        assert_rc "apply refuses $node.remote.host $h" "$?" "1"
        assert_contains "$node host $h: the refusal names the field" "$out" "$node.remote.host"
    done
done
seed_env
printf '{ "monero": {"mode":"remote","wallet_address":"%s","remote":{"host":"node.invalid"}}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_contains "a hostname is refused with the migration message" "$out" "hostname no longer allowed, use an IP literal"
getent_log="$V/getent.log"
printf '#!/bin/sh\necho "$@" >>"%s"\nexit 2\n' "$getent_log" >"$V/bin/getent"
chmod +x "$V/bin/getent"
: >"$getent_log"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_eq "a hostname config never reaches getent" "$(cat "$getent_log")" ""
printf '{ "monero": {"mode":"remote","wallet_address":"%s","remote":{"host":"192.168.1.50"}}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_rc "a private literal is applied" "$?" "0"
assert_eq "a private literal is rendered unchanged" "$(run_sourced "$V" env_get_file "$V/.env" MONERO_NODE_HOST)" "192.168.1.50"
assert_eq "a private literal sets no migration flag" "$(run_sourced "$V" env_get_file "$V/.env" REMOTE_NODE_MIGRATION)" ""
rm -f "$V/bin/getent"

echo "== boot migration keeps a refused remote node down without rolling back (#4710) =="
for h in node.invalid 8.8.8.8; do
    seed_env
    printf '{ "monero": {"mode":"remote","wallet_address":"%s","node_username":"nodeuser","node_password":"nodepass","remote":{"host":"%s"}}, "tari":{"wallet_address":"'"$VALID_TARI"'","mode":"remote","remote":{"host":"tari.invalid"}}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false,"host":"box.lan"} }\n' "$WALLET" "$h" >"$V/config.json"
    out="$(cd "$V" && PITHEAD_REMOTE_NODE_MIGRATION=1 PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
    assert_rc "boot tolerates $h" "$?" "0"
    assert_contains "boot names the migration text for $h" "$out" "hostname no longer allowed, use an IP literal"
    assert_eq "boot renders the monero placeholder, never $h" "$(run_sourced "$V" env_get_file "$V/.env" MONERO_NODE_HOST)" "127.0.0.1"
    assert_eq "boot renders no node login toward the placeholder" "$(run_sourced "$V" env_get_file "$V/.env" MONERO_NODE_USERNAME)$(run_sourced "$V" env_get_file "$V/.env" MONERO_NODE_PASSWORD)" ""
    assert_eq "boot renders the tari placeholder" "$(run_sourced "$V" env_get_file "$V/.env" TARI_GRPC_ADDRESS)" "127.0.0.1:18142"
    assert_eq "the explicit flag names both nodes" "$(run_sourced "$V" env_get_file "$V/.env" REMOTE_NODE_MIGRATION)" "monero,tari"
    assert_eq "config.json keeps the original monero host" "$(jq -r '.monero.remote.host' "$V/config.json")" "$h"
    assert_eq "config.json keeps the original tari host" "$(jq -r '.tari.remote.host' "$V/config.json")" "tari.invalid"
    assert_contains "the doctor and status text names the nodes and the migration text" "$(cd "$V" && bash -c '. ./pithead; remote_node_migration_text')" "remote node down (monero, tari): hostname no longer allowed, use an IP literal"
done
out="$(cd "$V" && bash -c '. "$1"; boot_remote_node_notice' _ "$ROOT/os/overlay/pithead-boot-stack-health" 2>&1)"
assert_contains "the boot notice names the down node and the migration text" "$out" "pithead-boot: remote node down (monero, tari): hostname no longer allowed, use an IP literal"
assert_contains "the boot notice says the slot is not rolled back for it" "$out" "the slot is not rolled back for this"
seed_env
rm -f "$V/.env"
out="$(cd "$V" && bash -c '. "$1"; boot_remote_node_notice' _ "$ROOT/os/overlay/pithead-boot-stack-health" 2>&1)"
assert_eq "no flag, no boot notice" "$out" ""
seed_env
printf '{ "monero": {"mode":"remote","wallet_address":"%s","remote":{"host":"node.invalid"}}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false,"host":"box.lan"} }\n' "$WALLET" >"$V/config.json"
out="$(cd "$V" && PITHEAD_REMOTE_NODE_MIGRATION=1 PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
seed_env
printf '{ "monero": {"mode":"remote","wallet_address":"%s","remote":{"host":"node.invalid"}}, "tari":{"wallet_address":"'"$VALID_TARI"'"}, "p2pool":{"pool":"mini"}, "dashboard":{"secure":false,"host":"box.lan"}, "remote_node_migration": true }\n' "$WALLET" >"$V/config.json"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_rc "no config key can switch the tolerance on" "$?" "1"
assert_contains "the key changes nothing: the migration message still comes back" "$out" "hostname no longer allowed, use an IP literal"
out="$(cd "$V" && PITHEAD_REMOTE_NODE_MIGRATION=0 PATH="$V/bin:$PATH" ./pithead apply -y 2>&1)"
assert_rc "only the value 1 switches the tolerance on" "$?" "1"
assert_contains "any other value still gets the migration message" "$out" "hostname no longer allowed, use an IP literal"
