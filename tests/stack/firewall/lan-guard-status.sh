# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== a degraded start (status 3) is named by stack_up and accepted by every caller (#5116) =="
STACK_UP_STUBS='validate_config_document() { :; }; warn_missing_data_dirs() { :; }; migrate_compose_project() { :; }; provision_egress_check_units() { :; }; provision_lan_guard_check_units() { :; }; verify_release_images() { :; }; provision_local_miner() { :; }; print_clearnet_banner() { :; }; announce_dashboard_url() { :; }; print_first_run_epilogue() { :; }; mutation_lock_acquire() { :; }; mutation_lock_release() { :; }'

lg_out="$(COMPOSE_UP_DEGRADED_RC=0 LG_LIVE=0 lg "$STACK_UP_STUBS; stack_up; echo up-rc=\$STACK_UP_RC")"
assert_contains "stack_up with the rule not live records the degraded status, whatever the caller exports" "$lg_out" "up-rc=3"
assert_contains "...and names the held binding in its result line" "$lg_out" \
    "Stack started, but requested LAN binding(s) TARI_GRPC_BIND:18142 are held on 127.0.0.1."
assert_not_contains "...and does not report plain success" "$lg_out" "Stack started successfully!"

UP_BB="$SANDBOX/up-blackbox"
mkdir -p "$UP_BB/units"
cp "$STACK" "$UP_BB/pithead"
python3 - "$UP_BB/pithead" "$STACK_UP_STUBS" <<'PYEOF'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); lines = p.read_text().splitlines(keepends=True)
idx = max(i for i, l in enumerate(lines) if l.rstrip() == '    main "$@"')
stub = chr(10).join([
    sys.argv[2],
    'require_deployed() { :; }; systemctl() { :; }; sudo() { :; }; container_engine() { echo docker; }',
    'apply_tor_egress_iptables() { :; }; provision_tor_egress_boot_unit() { :; }; apply_host_egress_audit() { :; }',
    'lan_guard_published() { echo TARI_GRPC_BIND:18142; }',
    'compose_up_checked() { echo up >>containers-started; return "${UP_BB_RC:-0}"; }',
]) + chr(10)
lines.insert(idx, stub)
p.write_text(''.join(lines))
PYEOF
chmod +x "$UP_BB/pithead"
: >"$UP_BB/.env"
up_bb() { (cd "$UP_BB" && PITHEAD_APPLIANCE=0 PITHEAD_UNIT_DIR="$UP_BB/units" ./pithead up 2>&1); }
up_bb_out="$(UP_BB_RC=3 up_bb)"
up_bb_rc=$?
assert_rc "executed ./pithead up exits 3 on a degraded start" "$up_bb_rc" "3"
assert_contains "...and names the held binding" "$up_bb_out" "held on 127.0.0.1"
assert_not_contains "...and prints no crash message for a started stack" "$up_bb_out" "aborted unexpectedly"

printf 'MONERO_CLEARNET_SYNC=true\n' >"$UP_BB/.env"
printf '[Service]\nExecStart=/usr/bin/true\n' >"$UP_BB/units/pithead-egress-sync.service"
rm -f "$UP_BB/containers-started"
up_bb_out="$(up_bb)"
up_bb_rc=$?
assert_rc "executed ./pithead up fails when the egress-sync runner is refused (#5116)" "$up_bb_rc" "1"
assert_contains "...for that refusal" "$up_bb_out" "not a Pithead unit"
assert_not_contains "...and reports no started stack" "$up_bb_out" "Stack started"
assert_eq "...and starts no container" "$(test -e "$UP_BB/containers-started" && echo started || echo none)" "none"

lg_out="$(LG_LIVE=0 lg "$STACK_UP_STUBS; apply_tor_egress_firewall() { return 1; }; compose_up_checked() { echo containers-started; }; prompt_start_stack </dev/null")"
lg_rc=$?
assert_rc "setup's start prompt fails when a startup step fails" "$lg_rc" 1
assert_not_contains "...and starts no container" "$lg_out" "containers-started"

rm -f "$LG_JUMP_FILE" "$LGD/data/lan-guard/enforced"
lg_out="$(LG_LIVE=1 LG_FORWARD_JUMP=after lg "$STACK_UP_STUBS; stack_up; echo rc=\$?")"
assert_contains "a rule staged before Docker's network is enforced after it: stack_up returns success" "$lg_out" "rc=0"
assert_contains "...and reports plain success with no held binding" "$lg_out" "Stack started successfully!"
assert_not_contains "...and names no binding on loopback" "$lg_out" "held on 127.0.0.1"

lg_out="$(LG_LIVE=0 lg "$STACK_UP_STUBS; PITHEAD_DEFER_LOCAL_MINER=1 prompt_start_stack </dev/null; echo rc=\$?")"
assert_contains "setup's start prompt accepts a degraded start" "$lg_out" "rc=0"
assert_contains "...and the stack_up line still names the held binding" "$lg_out" "held on 127.0.0.1"

: >"$LGD/.env.apply-incomplete"
APPLY_STUBS='load_preserved_state() { P2POOL_ONION=p2pool.onion; }; parse_and_validate_config() { :; }; ensure_onion_password() { :; }; validate_stratum_port_change() { :; }; is_deployed() { return 0; }; ensure_directories() { :; }; resolve_dashboard_host() { :; }; render_env() { cp "$ENV_FILE" "$1"; }; apply_lock_revision() { :; }; provision_node_onions() { :; }; inject_service_configs() { :; }; generate_caddyfile() { :; }; provision_onion_client_auth() { :; }; provision_control_runner() { :; }; provision_firewall_check_units() { :; }; provision_ssh_access() { :; }; provision_console_login() { :; }; render_local_miner_config() { :; }; migrate_compose_project() { :; }; apply_tor_egress_firewall() { :; }; migrate_dashboard_data() { :; }; reconcile_appliance_hostname() { :; }; provision_local_miner() { :; }; announce_dashboard_url() { :; }; mutation_lock_acquire() { :; }; mutation_lock_release() { :; }'
lg_out="$(LG_LIVE=0 lg "$APPLY_STUBS; apply -y; echo rc=\$?")"
rm -f "$LGD/.env.apply-incomplete"
assert_contains "apply finishing an interrupted recreate returns success when the rule is not live" "$lg_out" "rc=0"
assert_contains "...and reports the configuration applied" "$lg_out" "Configuration applied."
assert_not_contains "...and does not say the containers were NOT recreated" "$lg_out" "NOT recreated"

printf '{"p2pool":{"stratum_password":"auto"}}\n' >"$LGD/config.json"
ROTATE_STUBS='require_deployed() { :; }; parse_and_validate_config() { MONERO_MODE=remote; TARI_MODE=remote; }; mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; resolve_dashboard_host() { :; }; render_env() { :; }; inject_service_configs() { :; }; announce_stratum_auth() { echo announced; }'
lg_out="$(LG_LIVE=0 lg "$ROTATE_STUBS; rotate_secrets -y; echo rc=\$?")"
assert_contains "rotate-secrets keeps a degraded recreate as success" "$lg_out" "rc=0"
assert_contains "...and reports the secrets rotated" "$lg_out" "Secrets rotated."
assert_contains "...and still gives the stratum password notice" "$lg_out" "The stratum access-password CHANGED"
assert_contains "...and announces the new stratum password" "$lg_out" "announced"
assert_not_contains "...and does not say the containers were NOT recreated" "$lg_out" "NOT recreated"

lg_out="$(LG_LIVE=0 lg "$STACK_UP_STUBS; backup_diagnose_tor() { echo diagnosed; }; backup_recover_tor_state() { echo recovered; }; backup_restart_stack; echo rc=\$?")"
assert_contains "the backup restart accepts a degraded start" "$lg_out" "rc=0"
assert_not_contains "...without diagnosing it as a failed start" "$lg_out" "diagnosed"

BOOT_DEG="$SANDBOX/boot-degraded"
rm -rf "$BOOT_DEG"
mkdir -p "$BOOT_DEG/bin"
printf '#!/bin/sh\nexit 0\n' >"$BOOT_DEG/bin/sync"
chmod +x "$BOOT_DEG/bin/sync"
cat >"$BOOT_DEG/pithead" <<'STUB'
#!/bin/bash
os_migration_fingerprint() { echo fp-1; }
os_disarm_prepared_migration() { :; }
os_migration_marker_file() { echo "$PWD/.os-migration-pending"; }
os_data_floor_file() { echo "$PWD/.os-data-floor"; }
mutation_lock_acquire() { :; }
mutation_lock_release() { :; }
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
case "$1" in
up) echo "up:$*" >>order; exit 3 ;;
*) exit 0 ;;
esac
STUB
chmod +x "$BOOT_DEG/pithead"
touch "$BOOT_DEG/.os-migration-pending" "$BOOT_DEG/.os-data-floor.prev"
boot_rel_out="$(cd "$BOOT_DEG" && PATH="$BOOT_DEG/bin:$PATH" PITHEAD_LOCK_FILE="$BOOT_DEG/.pithead.lock" PITHEAD_RELEASE_UP_TRIES=3 PITHEAD_RELEASE_UP_PAUSE=0 PITHEAD_BOOT_CONSOLES=/dev/null bash -c "source '$ROOT/os/overlay/pithead-boot' 2>/dev/null; release_held_chain_services; echo rc=\$?" 2>"$BOOT_DEG/err")"
assert_contains "the held chain services are released when their up is degraded" "$boot_rel_out" "rc=0"
assert_eq "...after a single up, with no retry" "$(grep -c '^up:' "$BOOT_DEG/order")" "1"
assert_eq "...and clears the migration hold" "$(test -e "$BOOT_DEG/.os-migration-pending" && echo kept || echo cleared)" "cleared"
assert_not_contains "...and no FAULT is alerted" "$(cat "$BOOT_DEG/err")" "FAULT"

boot_net_out="$(cd "$BOOT_DEG" && PATH="$BOOT_DEG/bin:$PATH" PITHEAD_BOOT_CONSOLES=/dev/null bash -c "source '$ROOT/os/overlay/pithead-boot' 2>/dev/null; boot_up_once() { return 3; }; boot_up_with_network_retry; echo rc=\$?" 2>&1)"
assert_contains "the boot's first up is not a failed boot when it is degraded" "$boot_net_out" "rc=0"
assert_contains "...and the boot console names the held LAN bindings" "$boot_net_out" "LAN bindings are held on 127.0.0.1"

PROVISION_TOR_STUBS='provision_onion_client_auth() { :; }; resolve_pull_policy() { echo never; }; compose_up() { return "${COMPOSE_UP_DEGRADED_RC:-3}"; }; wait_for_onion() { echo "$1.onion"; }; provision_dashboard_onion() { :; }; MONERO_MODE=remote; TARI_MODE=remote'
lg_out="$(LG_LIVE=0 lg "$PROVISION_TOR_STUBS; provision_tor; echo rc=\$? p2pool=\$P2POOL_ONION")"
assert_contains "setup's Tor start accepts a degraded start and reads the P2Pool address (#5116)" "$lg_out" "rc=0 p2pool=p2pool.onion"
lg_out="$(LG_LIVE=0 lg "$PROVISION_TOR_STUBS; compose_up() { return 1; }; provision_tor")"
lg_rc=$?
assert_rc "...and a failed Tor start still fails it" "$lg_rc" 1
for tor_start in provision_tor "provision_node_onions 1"; do
    lg_out="$(LG_LIVE=0 lg "$PROVISION_TOR_STUBS; render_env() { :; }; compose_up() { false; echo carried-on; }; $tor_start")"
    lg_rc=$?
    assert_rc "$tor_start stops at a failed command inside the Tor start" "$lg_rc" 1
    assert_not_contains "...and does not carry on past it ($tor_start)" "$lg_out" "carried-on"
done

RECONCILE_STUBS='docker() { case "$*" in "compose config --format json") echo "{\"services\":{\"svc\":{\"image\":\"img:1\"}}}" ;; "compose config --services") echo svc ;; "compose ps -a -q svc") echo cid ;; "image inspect --format {{.Id}} img:1") echo new-id ;; "inspect --format {{.Image}} cid") if [ -e recreated ]; then echo new-id; else echo old-id; fi ;; esac; }; compose_up_checked() { : >recreated; return 3; }'
rm -f "$LGD/recreated"
lg_out="$(LG_LIVE=0 lg "$RECONCILE_STUBS; reconcile_compose_images; echo rc=\$?")"
assert_contains "reconcile_compose_images accepts a degraded recreate of a stale container (#5116)" "$lg_out" "rc=0"
assert_contains "...and the stale container was recreated" "$lg_out" "Recreating svc"
rm -f "$LGD/recreated"
lg_out="$(LG_LIVE=0 lg "$RECONCILE_STUBS; compose_up_checked() { return 1; }; reconcile_compose_images || echo rc=\$?")"
assert_contains "...and a failed recreate still fails it" "$lg_out" "rc=1"

RESET_STUBS='env_get() { case "$1" in DASHBOARD_DATA_DIR) echo "$PWD/dash" ;; P2POOL_DATA_DIR) echo "$PWD/p2pool" ;; esac; }; assert_safe_dir() { :; }; mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; docker() { :; }; sudo() { :; }; compose_up_checked() { return 3; }'
lg_out="$(LG_LIVE=0 lg "$RESET_STUBS; reset_dashboard -y; echo rc=\$?")"
assert_contains "reset-dashboard accepts a degraded start of the dashboard and p2pool (#5116)" "$lg_out" "rc=0"
assert_not_contains "...and does not say they did NOT come back up" "$lg_out" "did NOT come back up"
lg_out="$(LG_LIVE=0 lg "$RESET_STUBS; compose_up_checked() { return 1; }; reset_dashboard -y")"
assert_contains "...and a failed start still reports that they did NOT come back up" "$lg_out" "did NOT come back up"

UPGRADE_STUBS='is_appliance() { return 1; }; mutation_lock_acquire() { :; }; mutation_lock_release() { :; }; require_env() { :; }; ensure_onion_password() { :; }; parse_and_validate_config() { :; }; load_preserved_state() { :; }; ensure_directories() { :; }; resolve_dashboard_host() { :; }; render_env() { cp "$ENV_FILE" "$1"; }; tari_upgrade_space_precheck() { :; }; provision_node_onions() { :; }; inject_service_configs() { :; }; generate_caddyfile() { :; }; provision_ssh_access() { :; }; provision_console_login() { :; }; migrate_compose_project() { :; }; apply_tor_egress_firewall() { :; }; migrate_dashboard_data() { :; }; reconcile_compose_images() { :; }; verify_release_images() { :; }; compose_up_checked() { return 3; }; wait_services_healthy() { :; }; update_current_symlink() { :; }; provision_control_runner() { :; }; provision_egress_check_units() { :; }; provision_lan_guard_check_units() { :; }'
lg_out="$(LG_LIVE=0 lg "$UPGRADE_STUBS; is_source_checkout() { return 0; }; stack_upgrade; echo rc=\$?")"
assert_contains "upgrade accepts a degraded start on a source checkout (#5116)" "$lg_out" "rc=0"
assert_contains "...and reports the stack upgraded" "$lg_out" "Stack upgraded."
lg_out="$(LG_LIVE=0 lg "$UPGRADE_STUBS; is_source_checkout() { return 1; }; stack_upgrade; echo rc=\$?")"
assert_contains "upgrade accepts a degraded start of the release images (#5116)" "$lg_out" "rc=0"
lg_out="$(LG_LIVE=0 lg "$UPGRADE_STUBS; is_source_checkout() { return 1; }; compose_up_checked() { return 1; }; stack_upgrade")"
assert_contains "...and a failed start still fails the upgrade" "$lg_out" "Upgrade failed during 'docker compose up'"
assert_not_contains "...without reporting the stack upgraded" "$lg_out" "Stack upgraded."

RESTORE_ROOT="$(mktemp -d "$SANDBOX/restore.XXXXXX")"
mkdir -p "$RESTORE_ROOT/pithead-v1.0.0" "$RESTORE_ROOT/pithead-v2.0.0"
printf '#!/bin/sh\necho "prev-up:$*" >>order\nexit 3\n' >"$RESTORE_ROOT/pithead-v1.0.0/pithead"
chmod +x "$RESTORE_ROOT/pithead-v1.0.0/pithead"
ln -s pithead-v1.0.0 "$RESTORE_ROOT/current"
lg_out="$(LG_LIVE=0 lg "cd '$RESTORE_ROOT/pithead-v2.0.0'; tari_started_newer_major_than() { return 1; }; tari_wallet_db_opened_by_other_image_than() { return 1; }; restore_previous_stack; echo rc=\$?")"
assert_contains "the rollback accepts a degraded start of the previous stack (#5116)" "$lg_out" "rc=0"
assert_not_contains "...and does not report that it could not restart it" "$lg_out" "Could not restart the previous stack"
assert_eq "...and starts the previous stack with one up" "$(cat "$RESTORE_ROOT/pithead-v1.0.0/order")" "prev-up:up"

echo "== repairing the marker directory keeps the configured binding in one plain up (#5115) =="
mkdir -p "$LGD/data/lan-guard"
rm -f "$LGD/data/lan-guard/enforced" "$LGD/compose.log" "$LGD/args.log"
chmod 0555 "$LGD/data/lan-guard"
lg_out="$(LG_LIVE=1 LG_COMPOSE="$LGD/compose.log" LG_ARGS_LOG="$LGD/args.log" lg "$LG_CHOWN; compose_up -d")"
lg_rc=$?
chmod 0755 "$LGD/data/lan-guard"
assert_rc "the repaired start is a plain success" "$lg_rc" 0
assert_eq "...with the configured binding, not loopback" "$(cat "$LGD/compose.log")" "compose-bind=from-env-file"
assert_eq "...and one up that forces no recreate" "$(cat "$LGD/args.log")" "compose up --no-build -d"
