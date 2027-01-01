# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
CFG_VECTOR_XMR="$VALID_PRIMARY"
echo "== black-box: a remote Monero node needs a private IP address (#4924) =="
RMA="$SANDBOX/remote-monero-address"
mkdir -p "$RMA/bin" "$RMA/units"
cp "$STACK" "$RMA/pithead" && chmod +x "$RMA/pithead"
cp -R "$(dirname "$STACK")/build" "$RMA/build"
make_stubs "$RMA/bin"
rma_onion=$(printf 'a%.0s' {1..56})
sed -i -E "s/\"(mona|taria|p2pa)\.onion\"/\"$rma_onion.onion\"/" "$RMA/bin/docker"
rma_config() {
    jq -n --arg w "$CFG_VECTOR_XMR" --arg t "$VALID_TARI" --arg h "$1" --arg th "${2:-}" '{
        monero:{mode:"remote",wallet_address:$w,remote:{host:$h}},
        tari:({wallet_address:$t} + if $th == "" then {} else {mode:"remote",remote:{host:$th}} end),
        p2pool:{pool:"mini"},network:{tor_egress_firewall:false},dashboard:{secure:false,host:"box.lan"}}' >"$RMA/config.json"
}
rma_run() {
    (cd "$RMA" && printf '\nn\n' | DOCKER_LOG=/dev/null PITHEAD_UNIT_DIR="$RMA/units" PATH="$RMA/bin:$PATH" ./pithead "$@" 2>&1)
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

rma_spool="$RMA/data/firstboot"
mkdir -p "$RMA/stick" "$rma_spool"
for rma_host in node.example "$(printf 'n%.0s' {1..245}).example"; do
    rma_config "$rma_host"
    cp "$RMA/config.json" "$RMA/stick/pithead-config.json"
    rma_out=$(PITHEAD_PRESEED_DIR="$RMA/stick" run_sourced "$RMA" consume_preseed_config "$RMA/preseeded.json" 2>&1)
    assert_rc "a pre-seeded config with a ${#rma_host}-character name is rejected" "$?" "1"
    assert_contains "its console line names the field and all ${#rma_host} characters" "$rma_out" "monero.remote.host \"$rma_host\" $RMA_TEXT"
    cp "$RMA/config.json" "$rma_spool/config.json"
    rma_out=$(PATH="$RMA/bin:$PATH" run_sourced "$RMA" firstboot_consume_spool "$rma_spool" 2>&1)
    assert_rc "the setup page rejects a ${#rma_host}-character name" "$?" "1"
    assert_contains "its error names the field and all ${#rma_host} characters" "$(cat "$rma_spool/error.txt")" "monero.remote.host \"$rma_host\" $RMA_TEXT"
    rma_out=$(
        export PITHEAD_MEDIA_BIN="$RMA/pithead"
        source "$ROOT/os/overlay/pithead-media-config"
        media_validate_config "$RMA/config.json" 2>&1
    )
    assert_contains "the configuration stick's error names the field and all ${#rma_host} characters" "$rma_out" "monero.remote.host \"$rma_host\" $RMA_TEXT"
done
rm -rf "$rma_spool"

rma_config node.example
rma_out=$(rma_run render)
assert_rc "the boot render keeps a machine that already names its node by host name" "$?" "0"
assert_contains "the boot render says what to change" "$rma_out" "[WARNING] monero.remote.host \"node.example\" $RMA_TEXT"
assert_eq "the boot render keeps the configured node" "$(run_sourced "$RMA" env_get_file "$RMA/.env" MONERO_NODE_HOST)" "node.example"
assert_contains "doctor warns about the stored name" "$(rma_run doctor)" "monero.remote.host \"node.example\" $RMA_TEXT"
rma_out=$(jq -n '{monero:{mode:"remote",remote:{host:"node.example\nfail\tinjected row"}}}' >"$RMA/injected.json" && PITHEAD_CONFIG_FILE="$RMA/injected.json" run_sourced "$RMA" eval 'dr_warn() { echo "$2"; }; check_monero_remote_host' 2>&1)
assert_eq "doctor prints nothing of a stored host that is not host-shaped" "$rma_out" ""
rma_out=$(run_sourced "$RMA" eval 'check_prerequisites() { :; }; preflight_resources() { exit 0; }; setup_confirmed' 2>&1)
assert_rc "setup on a provisioned machine still refuses the stored name" "$?" "1"
assert_contains "that refusal names the field and the value" "$rma_out" "[ERROR] monero.remote.host \"node.example\" $RMA_TEXT"
jq '.monero.mode = "local"' "$RMA/config.json" >"$RMA/c.tmp" && mv "$RMA/c.tmp" "$RMA/config.json"
assert_not_contains "doctor ignores the stored name on a local node" "$(rma_run doctor)" "$RMA_TEXT"

cat >"$RMA/bin/sudo" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "chown" ] && exit 0
exec "$@"
EOF
mkdir -p "$RMA/data/tor" "$RMA/data/dashboard" "$RMA/esp"
printf 'KEY\n' >"$RMA/data/tor/hs_ed25519_secret_key"
rma_stored() { run_sourced "$RMA" env_get_file "$RMA/.env" "$1"; }
rma_backup() {
    rma_config "$1"
    rma_run render >/dev/null
    rm -rf "$RMA/backups"
    PITHEAD_BACKUP_PASSPHRASE=hunter2 rma_run backup -y >/dev/null
    rma_config 192.168.50.10
    rma_run render >/dev/null
}
rma_restore() { PITHEAD_BACKUP_PASSPHRASE=hunter2 rma_run restore -y "$RMA"/backups/pithead-backup-*.tar.gz.enc; }
rma_backup 9.9.9.9
rma_out=$(rma_restore)
assert_rc "a command-line restore accepts a stored public address" "$?" "0"
assert_contains "the command-line restore says what to change" "$rma_out" "[WARNING] monero.remote.host \"9.9.9.9\" $RMA_TEXT"
assert_eq "the command-line restore keeps the stored address" "$(rma_stored MONERO_NODE_HOST)" "9.9.9.9"

rma_config "$rma_host"
jq '.p2pool.pool = "huge"' "$RMA/config.json" >"$RMA/c.tmp" && mv "$RMA/c.tmp" "$RMA/config.json"
tar -czf "$RMA/invalid.tar.gz" -C / "${RMA#/}/config.json" "${RMA#/}/.env" "${RMA#/}/Caddyfile"
rma_out=$(rma_run restore -y "$RMA/invalid.tar.gz")
assert_rc "a restore still refuses an invalid value beside a stored ${#rma_host}-character name" "$?" "1"
assert_contains "the address warning does not displace the reason" "$rma_out" '(got "huge").'

rma_backup node.example
cp "$RMA"/backups/pithead-backup-*.tar.gz.enc "$RMA/esp/pithead-restore.enc"
printf 'hunter2' >"$RMA/esp/pithead-restore-pass"
rm -f "$RMA/config.json" "$RMA/.env"
rma_out=$(PATH="$RMA/bin:$PATH" PITHEAD_PRESEED_DIR="$RMA/esp" run_sourced "$RMA" consume_preseed_restore 2>&1)
assert_rc "a restore at setup accepts a stored name" "$?" "0"
assert_eq "the restored machine is not provisioned yet" "$(rma_stored DEPLOYMENT_COMPLETED)" "false"
cp "$RMA/config.json" "$RMA/restored.json"
rma_config other.example
rma_out=$(rma_run setup --skip-deps --skip-optimize)
assert_rc "setup after a restore still refuses a different name" "$?" "1"
cp "$RMA/restored.json" "$RMA/config.json"
rma_out=$(rma_run setup --skip-deps --skip-optimize)
assert_rc "setup after a restore keeps the restored name" "$?" "0"
assert_contains "setup after a restore says what to change" "$rma_out" "[WARNING] monero.remote.host \"node.example\" $RMA_TEXT"
assert_eq "the restored machine keeps its node" "$(rma_stored MONERO_NODE_HOST)" "node.example"

RMA_BACKUP_TEXT='[WARNING] monero.backup_nodes[0].host "9.9.9.9" is not a private IP address'
rma_backup_node() {
    jq -n --arg w "$CFG_VECTOR_XMR" --arg t "$VALID_TARI" --arg h "$1" '{profile:"performance",
        monero:{mode:"local",wallet_address:$w,node_username:"u",node_password:"p",
            backup_nodes:[{host:$h,rpc_port:18081,zmq_port:18083}]},
        tari:{wallet_address:$t},p2pool:{pool:"mini"},dashboard:{secure:false,host:"box.lan"}}' >"$RMA/config.json"
}
rma_backup_node 192.168.50.20
rma_run render >/dev/null
rma_backup_node 9.9.9.9
rma_out=$(rma_run apply -y)
assert_rc "apply accepts a public backup node" "$?" "0"
assert_contains "apply warns about the public backup node" "$rma_out" "$RMA_BACKUP_TEXT"
rm -rf "$RMA/backups"
PITHEAD_BACKUP_PASSPHRASE=hunter2 rma_run backup -y >/dev/null
cp "$RMA"/backups/pithead-backup-*.tar.gz.enc "$RMA/esp/pithead-restore.enc"
printf 'hunter2' >"$RMA/esp/pithead-restore-pass"
rm -f "$RMA/config.json" "$RMA/.env"
rma_out=$(PATH="$RMA/bin:$PATH" PITHEAD_PRESEED_DIR="$RMA/esp" run_sourced "$RMA" consume_preseed_restore 2>&1)
assert_rc "a restore at setup accepts a public backup node" "$?" "0"
assert_eq "the machine restored with a public backup node is not provisioned yet" "$(rma_stored DEPLOYMENT_COMPLETED)" "false"
rma_out=$(rma_run setup --skip-deps --skip-optimize)
assert_rc "setup after that restore accepts the public backup node" "$?" "0"
assert_contains "setup warns about the public backup node" "$rma_out" "$RMA_BACKUP_TEXT"
assert_eq "setup provisions the restored machine" "$(rma_stored DEPLOYMENT_COMPLETED)" "true"
assert_eq "setup keeps the public backup node" "$(jq -r '.monero.backup_nodes[0].host' "$RMA/config.json")" "9.9.9.9"

RMA_WIZARD='rma_submit() { [ ! -e "$RMA/submitted" ] || exit 9; : >"$RMA/submitted"; cp "$RMA/restored.json" "$RMA/config.json"; }; wizard_issue_file() { printf "%s/console.issue" "$PWD"; }; agetty() { :; }; container_engine() { echo true; }; export_build_provenance() { :; }; stage_wizard_spool() { :; }; load_baked_images() { :; }; preseed_token() { return 1; }; wizard_mint_token() { echo token; }; wizard_keep_requested() { return 1; }; firstboot_consume_rig() { return 2; }; firstboot_consume_restore() { [ "$RMA_REC" = 0 ] || return "$RMA_REC"; rma_submit; }; firstboot_consume_spool() { rma_submit; }; _resolve_host_ips() { echo "$1" >>"$RMA/lookups"; echo 192.168.50.10; }; preflight_remote_nodes() { :; }; ensure_appliance_dashboard_password() { :; }; apply_appliance_defaults() { :; }; wizard_spool_has() { return 0; }; wizard_spool_publish() { [ "$2" != error.txt ] || cat; }; record_machine_role() { :; }; setup_confirmed() { echo setup-reached; }; control_audit_provisioned() { return 0; }; firstboot_wizard'
rma_wizard() {
    rm -f "$RMA/config.json" "$RMA/lookups" "$RMA/submitted"
    mkdir -p "$RMA/data/firstboot"
    RMA_REC="$1" PITHEAD_PRESEED_DIR="$RMA/none" PITHEAD_INSTALL_BIN=/nonexistent PITHEAD_REGISTRY=registry STACK_VERSION=dev \
        PATH="$RMA/bin:$PATH" run_sourced "$RMA" eval "$RMA_WIZARD" 2>&1
}
rma_out=$(rma_wizard 0)
assert_rc "the setup page accepts a restored name" "$?" "0"
assert_contains "the restored name reaches setup" "$rma_out" "setup-reached"
assert_eq "the setup page does not look the restored name up" "$([ -e "$RMA/lookups" ] || echo none)" "none"
rma_out=$(rma_wizard 2)
assert_rc "the setup page refuses the same name when it is typed in" "$?" "9"
assert_contains "the refusal of a typed name says what to change" "$rma_out" "$RMA_TEXT"
printf '{"monero":{"mode":"remote","remote":{"host":"node.example"}},"tari":{"mode":"remote","remote":{"host":"169.254.169.254"}}}' >"$RMA/tari.json"
PITHEAD_CONFIG_RESTORED=1 run_sourced "$RMA" remote_node_addresses_allowed "$RMA/tari.json" >/dev/null 2>&1
assert_rc "a restore still checks the Tari node address" "$?" "1"
printf '{"monero":{"mode":"remote","remote":{"host":"169.254.169.254"}}}' >"$RMA/tari.json"
PITHEAD_CONFIG_RESTORED=1 run_sourced "$RMA" remote_node_addresses_allowed "$RMA/tari.json" >/dev/null 2>&1
assert_rc "a restore still refuses a link-local Monero address" "$?" "1"
unset RMA RMA_TEXT RMA_BACKUP_TEXT RMA_WIZARD rma_onion rma_out rma_got rma_host rma_spool
unset -f rma_config rma_run rma_class rma_stored rma_backup rma_backup_node rma_restore rma_wizard
