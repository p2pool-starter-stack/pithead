# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

subnet_config() {
    jq -n --arg w "$CFG_VECTOR_XMR" --arg t "$VALID_TARI" --arg s "$1" \
        '{monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p"},tari:{wallet_address:$t},
          p2pool:{pool:"main"},dashboard:{secure:true,host:"box.lan"},network:{subnet:$s}}'
}
subnet_seed() {
    seed_env
    [ -z "${2:-}" ] || printf 'NETWORK_SUBNET=%s\n' "$2" >>"$V/.env"
    subnet_config "$1" >"$V/config.json"
}
subnet_apply() { (cd "$V" && SANDBOX_EGRESS_SUBNET="$(jq -r .network.subnet config.json)" PATH="$V/bin:$PATH" ./pithead apply -y 2>&1); }
subnet_rendered() { run_sourced "$V" env_get_file "$V/.env" "$1"; }

echo "== black-box: apply accepts and renders private and CGNAT subnets (#4947) =="
for prefix in 10.0.0 10.255.255 172.16.0 172.31.0 192.168.0 100.64.0 100.127.0; do
    subnet_seed "$prefix.0/24"
    out="$(subnet_apply)"
    assert_rc "apply accepts $prefix" "$?" "0"
    assert_eq "rendered subnet: $prefix" "$(subnet_rendered NETWORK_SUBNET)" "$prefix.0/24"
    assert_eq "rendered prefix: $prefix" "$(subnet_rendered NETWORK_PREFIX)" "$prefix"
done

echo "== unit: network.subnet refusals (#4947) =="
for prefix in 172.32.0 172.15.0 172.40.0 100.63.0 100.128.0 192.167.0 192.169.0 11.0.0 8.8.8; do
    subnet_seed "$prefix.0/24"
    out="$(run_sourced "$V" validate_network_subnet 2>&1)"
    assert_rc "new non-dialable subnet refused: $prefix" "$?" "1"
    assert_contains "refusal names the accepted ranges: $prefix" "$out" "10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 or 100.64.0.0/10"
done
for padded in 10.0.008.0/24 10.0.010.0/24 010.0.0.0/24; do
    subnet_seed "$padded" "$padded"
    out="$(run_sourced "$V" validate_network_subnet 2>&1)"
    assert_rc "zero-padded subnet refused, recorded or not: $padded" "$?" "1"
    assert_contains "zero-padded refusal says why: $padded" "$out" "without leading zeros"
done

echo "== black-box: a deployed non-dialable subnet is kept, a new one is refused (#4947) =="
subnet_seed 172.40.0.0/24 172.40.0.0/24
out="$(subnet_apply)"
assert_rc "apply keeps the deployed subnet" "$?" "0"
assert_contains "kept subnet warns" "$out" "already uses it"
assert_contains "the warning gives the order to move it" "$out" "run './pithead down', set network.subnet"
assert_eq "kept subnet is rendered" "$(subnet_rendered NETWORK_SUBNET)" "172.40.0.0/24"
assert_eq "kept prefix is rendered" "$(subnet_rendered NETWORK_PREFIX)" "172.40.0"
run_sourced "$V" parse_and_validate_config >/dev/null 2>&1
assert_rc "upgrade and boot validation keep the deployed subnet" "$?" "0"

subnet_seed 172.40.0.0/24 10.1.1.0/24
out="$(run_sourced "$V" parse_and_validate_config 2>&1)"
assert_rc "upgrade and boot validation refuse an unapplied edit to a public subnet" "$?" "1"
out="$(cd "$V" && PATH="$V/bin:$PATH" ./pithead render 2>&1)"
assert_rc "render refuses the unapplied edit" "$?" "1"
assert_contains "render refusal names the ranges" "$out" "100.64.0.0/10"
assert_eq "render leaves .env on the deployed subnet" "$(subnet_rendered NETWORK_SUBNET)" "10.1.1.0/24"
out="$(subnet_apply)"
assert_rc "apply refuses the unapplied edit" "$?" "1"
assert_contains "the apply refusal gives the order to move a subnet" "$out" "run './pithead down'"

subnet_seed 172.40.0.0/24
jq '.dashboard.onion = {enabled: true}' "$V/config.json" >"$V/candidate" && mv "$V/candidate" "$V/config.json"
out="$(subnet_apply)"
assert_rc "apply with the onion on refuses the subnet" "$?" "1"
assert_contains "that refusal is the subnet one" "$out" "network.subnet must be in"
assert_eq "a refused apply writes no dashboard password" "$(jq -r '.dashboard.auth.password // ""' "$V/config.json")" ""

echo "== unit: setup does not let a new install carry a non-dialable subnet (#4947) =="
subnet_setup() {
    PATH="$V/bin:$PATH" run_sourced "$V" eval 'check_prerequisites() { :; }; preflight_resources() { exit 0; }; setup_confirmed' 2>&1
}
subnet_seed 172.40.0.0/24
rm -f "$V/.env"
out="$(subnet_setup)"
assert_rc "first setup with a local node is refused" "$?" "1"
assert_contains "first setup refusal names the ranges" "$out" "100.64.0.0/10"
printf 'MONERO_NODE_HOST=192.168.1.50\nNETWORK_SUBNET=172.28.0.0/24\n' >"$V/.env"
jq '.monero = {mode:"remote",wallet_address:.monero.wallet_address,remote:{host:"192.168.1.50"}}' "$V/config.json" >"$V/candidate" && mv "$V/candidate" "$V/config.json"
out="$(subnet_setup)"
assert_rc "a retried remote-node setup with a changed subnet is refused" "$?" "1"
assert_contains "that refusal is the subnet one" "$out" "network.subnet must be in"

echo "== black-box: a legacy backup restores on the CLI and setup-page paths (#4947) =="
SNR="$(cd "$SANDBOX" && pwd -P)/subnet-restore"
mkdir -p "$SNR/build/tari" "$SNR/data/tor" "$SNR/data/dashboard" "$SNR/stage"
cp "$STACK" "$SNR/pithead"
cp "$ROOT/build/tari/config.toml.template" "$SNR/build/tari/"
cp "$ROOT/VERSION" "$SNR/VERSION"
mkdir -p "$SNR/bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"$SNR/bin/docker"
printf '#!/usr/bin/env bash\n[ "$1" = chown ] && exit 0\nexec "$@"\n' >"$SNR/bin/sudo"
chmod +x "$SNR/bin/docker" "$SNR/bin/sudo"
snr_onion=$(printf 'a%.0s' {1..56}).onion
printf 'MONERO_ONION_ADDRESS=%s\nTARI_ONION_ADDRESS=%s\nP2POOL_ONION_ADDRESS=%s\nPROXY_AUTH_TOKEN=%s\nHOST_IP=box.lan\nDEPLOYMENT_COMPLETED=true\nCOMPOSE_PROFILES=local_node\nNETWORK_SUBNET=172.40.0.0/24\n' \
    "$snr_onion" "$snr_onion" "$snr_onion" "$(printf 'a%.0s' {1..24})" >"$SNR/.env"
subnet_config 172.40.0.0/24 >"$SNR/config.json"
: >"$SNR/Caddyfile"
: >"$SNR/data/tor/hs_ed25519_secret_key"
: >"$SNR/data/dashboard/dashboard.db"
(cd "$SNR" && PATH="$SNR/bin:$PATH" ./pithead backup -y --no-encrypt) >/dev/null 2>&1
assert_rc "the legacy install backs up" "$?" "0"
snr_archive="$(ls "$SNR"/backups/pithead-backup-*.tar.gz 2>/dev/null | head -1)"

rm -f "$SNR/.env" "$SNR/config.json"
out="$(cd "$SNR" && PATH="$SNR/bin:$PATH" ./pithead restore -y "$snr_archive" 2>&1)"
assert_rc "CLI restore of the legacy backup succeeds" "$?" "0"
assert_eq "CLI restore keeps the subnet" "$(run_sourced "$SNR" env_get_file "$SNR/.env" NETWORK_SUBNET)" "172.40.0.0/24"
assert_eq "CLI restore renders its prefix" "$(run_sourced "$SNR" env_get_file "$SNR/.env" NETWORK_PREFIX)" "172.40.0"

printf 'NETWORK_SUBNET=10.1.1.0/24\n' >"$SNR/.env"
rm -f "$SNR/config.json"
PITHEAD_RESTORE_STAGE_ROOT="$SNR/stage" PATH="$SNR/bin:$PATH" \
    run_sourced "$SNR" restore_apply "$snr_archive" "" "$SNR/err" "$SNR/candidate.json" >/dev/null 2>&1
assert_rc "USB-installer restore accepts the archive on a box recording another subnet" "$?" "0"
rm -f "$SNR/.env"
PITHEAD_CONFIG_FILE="$SNR/candidate.json" PITHEAD_CONFIG_SET=1 PITHEAD_CONFIG_RESTORED=1 PATH="$SNR/bin:$PATH" \
    run_sourced "$SNR" parse_and_validate_config >/dev/null 2>&1
assert_rc "the installer's candidate re-check accepts it" "$?" "0"
PITHEAD_CONFIG_FILE="$SNR/candidate.json" PITHEAD_CONFIG_SET=1 PATH="$SNR/bin:$PATH" \
    run_sourced "$SNR" parse_and_validate_config >/dev/null 2>&1
assert_rc "the same candidate without a restore is refused" "$?" "1"

PITHEAD_RESTORE_STAGE_ROOT="$SNR/stage" PATH="$SNR/bin:$PATH" \
    run_sourced "$SNR" restore_apply "$snr_archive" "" "$SNR/err" >/dev/null 2>&1
assert_rc "setup-page restore onto this machine succeeds" "$?" "0"
assert_eq "setup-page restore keeps the subnet" "$(run_sourced "$SNR" env_get_file "$SNR/.env" NETWORK_SUBNET)" "172.40.0.0/24"
out="$(PATH="$SNR/bin:$PATH" run_sourced "$SNR" eval 'check_prerequisites() { :; }; preflight_resources() { exit 0; }; setup_confirmed' 2>&1)"
assert_rc "provisioning after the setup-page restore accepts it" "$?" "0"
assert_contains "and warns that it was kept" "$out" "already uses it"
seed_env
