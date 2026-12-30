# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
# Control-deploy domain (#1105 Phase 1, module 9): the bundle-deploy layout mechanics —
# update_current_symlink's `current ->` pointer, migrate_dashboard_data's move/warn/conflict
# rules for the pre-#455 in-install-dir default, and their end-to-end wiring through a real
# deploy-box layout (shared data root outside the version dir). All three sections are fully
# self-contained (their own throwaway sandboxes under $SANDBOX) — no shared control/config
# sandbox, no re-derivation needed. Sourced by tests/stack/run.sh after lib.sh.
echo "== unit: update_current_symlink (#455) =="
# A non-versioned install dir (source checkout, plain `pithead/` extract) gets NO symlink —
# `current` only makes sense beside pithead-vX.Y.Z version dirs.
mkdir -p "$SANDBOX/plainroot/pithead"
run_sourced "$SANDBOX/plainroot/pithead" update_current_symlink >/dev/null 2>&1
if [ -e "$SANDBOX/plainroot/current" ]; then
    bad "no current symlink for a non-versioned dir" "created $SANDBOX/plainroot/current"
else
    ok "no current symlink for a non-versioned dir"
fi
# A versioned dir gets `../current -> <dirname>` (relative target, so the tree can move).
mkdir -p "$SANDBOX/deployroot/pithead-v9.9.9" "$SANDBOX/deployroot/pithead-v9.9.10"
run_sourced "$SANDBOX/deployroot/pithead-v9.9.9" update_current_symlink >/dev/null 2>&1
assert_eq "current -> pithead-v9.9.9 after first run" "$(readlink "$SANDBOX/deployroot/current")" "pithead-v9.9.9"
wallet_ref="ghcr.io/tari-project/minotari_console_wallet"
echo "$wallet_ref:v6.3.0-mainnet@sha256:f7ed" >"$SANDBOX/deployroot/.tari-wallet-db-image"
printf '    image: %s\n' "$wallet_ref:v6.0.1-pre.0-mainnet@sha256:6f1f" >"$SANDBOX/deployroot/pithead-v9.9.9/docker-compose.yml"
printf '    image: %s\n' "$wallet_ref:v6.3.0-mainnet@sha256:f7ed" >"$SANDBOX/deployroot/pithead-v9.9.10/docker-compose.yml"
run_sourced "$SANDBOX/deployroot/pithead-v9.9.9" update_current_symlink >/dev/null 2>&1
if [ -e "$SANDBOX/deployroot/.tari-wallet-db-image" ]; then
    ok "a release with an older wallet keeps the record of the newer one (#2919)"
else
    bad "a release with an older wallet keeps the record of the newer one (#2919)" "the record is gone"
fi
run_sourced "$SANDBOX/deployroot/pithead-v9.9.10" update_current_symlink >/dev/null 2>&1
assert_eq "current re-pointed to pithead-v9.9.10" "$(readlink "$SANDBOX/deployroot/current")" "pithead-v9.9.10"
if [ -e "$SANDBOX/deployroot/.tari-wallet-db-image" ]; then
    bad "a finished upgrade drops the record of the wallet database's version (#2919)" "the record is still there"
else
    ok "a finished upgrade drops the record of the wallet database's version (#2919)"
fi
echo "$wallet_ref:v6.3.0-mainnet@sha256:f7ed" >"$SANDBOX/deployroot/.tari-wallet-db-image"
(
    cd "$SANDBOX/deployroot/pithead-v9.9.9" || exit
    # shellcheck disable=SC1090
    source "$STACK"
    docker() { :; }
    remove_tari_wallet_volumes
)
if [ -e "$SANDBOX/deployroot/.tari-wallet-db-image" ]; then
    bad "removing the wallet volume drops the record with it (#2919)" "the record is still there"
else
    ok "removing the wallet volume drops the record with it (#2919)"
fi
unset wallet_ref
run_sourced "$SANDBOX/deployroot/pithead-v9.9.10" update_current_symlink >/dev/null 2>&1
assert_eq "current unchanged on re-run" "$(readlink "$SANDBOX/deployroot/current")" "pithead-v9.9.10"
mkdir -p "$SANDBOX/dirroot/pithead-v1.2.3" "$SANDBOX/dirroot/current"
out="$(run_sourced "$SANDBOX/dirroot/pithead-v1.2.3" update_current_symlink 2>&1)"
rc=$?
assert_rc "real-dir current: still rc 0 (never fails the upgrade)" "$rc" "0"
assert_contains "real-dir current: warns" "$out" "not a symlink"
if [ -d "$SANDBOX/dirroot/current" ] && [ ! -L "$SANDBOX/dirroot/current" ]; then
    ok "real-dir current left untouched"
else
    bad "real-dir current left untouched" "was replaced"
fi
echo "== unit: migrate_dashboard_data (#455) =="
# Direct unit calls with the parse-time globals set by hand; docker stubbed (no daemon in tests).
mig455() { # <workdir> <DASHBOARD_DIR> <is_default>
    (
        cd "$1" || exit 1
        # shellcheck disable=SC1090
        source "$STACK"
        set +e
        docker() { :; }
        # shellcheck disable=SC2034  # read by the sourced migrate_dashboard_data
        DASHBOARD_DIR="$2"
        # shellcheck disable=SC2034
        DASHBOARD_DIR_IS_DEFAULT="$3"
        migrate_dashboard_data
    )
}
M="$SANDBOX/mig"
mkdir -p "$M/data/dashboard" "$M/shared"
printf 'olddb' >"$M/data/dashboard/mining_data.db"
# move-if-default: the old in-install-dir data moves to the shared-root default, DB intact.
out="$(mig455 "$M" "$M/shared/dashboard" 1 2>&1)"
assert_rc "move-if-default succeeds" "$?" "0"
assert_eq "DB moved intact" "$(cat "$M/shared/dashboard/mining_data.db" 2>/dev/null)" "olddb"
if [ -e "$M/data/dashboard" ]; then bad "old default gone after move" "still exists"; else ok "old default gone after move"; fi
# idempotent: nothing at the old default any more -> silent no-op.
out="$(mig455 "$M" "$M/shared/dashboard" 1 2>&1)"
assert_rc "re-run is a no-op" "$?" "0"
assert_eq "DB survives the re-run" "$(cat "$M/shared/dashboard/mining_data.db" 2>/dev/null)" "olddb"
# warn-if-custom: an operator-pinned dashboard.data_dir is never migrated — warn and leave both.
mkdir -p "$M/data/dashboard"
printf 'olddb2' >"$M/data/dashboard/mining_data.db"
out="$(mig455 "$M" "$M/pinned" 0 2>&1)"
assert_rc "custom path: rc 0" "$?" "0"
assert_contains "custom path: warns about the leftover" "$out" "$M/data/dashboard"
assert_eq "custom path: old data untouched" "$(cat "$M/data/dashboard/mining_data.db")" "olddb2"
if [ -e "$M/pinned/mining_data.db" ]; then bad "custom path: nothing moved" "moved anyway"; else ok "custom path: nothing moved"; fi
# conflict: data at BOTH locations -> hard stop, nothing touched (never guess which DB is live).
out="$(mig455 "$M" "$M/shared/dashboard" 1 2>&1)"
assert_rc "both-populated: refuses" "$?" "1"
assert_eq "both-populated: old DB untouched" "$(cat "$M/data/dashboard/mining_data.db")" "olddb2"
assert_eq "both-populated: new DB untouched" "$(cat "$M/shared/dashboard/mining_data.db")" "olddb"
# empty pre-created target (an earlier ensure_directories mkdir) is not a conflict — the move runs.
rm -f "$M/shared/dashboard/mining_data.db"
out="$(mig455 "$M" "$M/shared/dashboard" 1 2>&1)"
assert_rc "empty pre-created target: move succeeds" "$?" "0"
assert_eq "empty pre-created target: DB moved" "$(cat "$M/shared/dashboard/mining_data.db" 2>/dev/null)" "olddb2"
# Wiring: stack_upgrade migrates BEFORE the containers are recreated and points `current` at the
# install only AFTER a successful 'compose up' — a failed upgrade must not move the pointer.
upg455_order=$(
    cd "$SANDBOX" || exit
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    require_env() { :; }
    ensure_onion_password() { :; }
    parse_and_validate_config() { :; }
    load_preserved_state() { :; }
    ensure_directories() { :; }
    resolve_dashboard_host() { :; }
    render_env() { :; }
    mv() { :; }
    inject_service_configs() { :; }
    generate_caddyfile() { :; }
    provision_control_runner() { :; }
    migrate_compose_project() { :; }
    is_source_checkout() { return 0; }
    log() { :; }
    docker() { :; }
    apply_tor_egress_firewall() { :; }
    migrate_dashboard_data() { echo migrate; }
    update_current_symlink() { echo symlink; }
    compose_up_checked() { echo compose; }
    wait_services_healthy() { return 0; }
    stack_upgrade
)
assert_eq "upgrade: migrate -> compose -> symlink (#455)" \
    "$(printf '%s\n' "$upg455_order" | grep -xE 'migrate|compose|symlink' | tr '\n' ',')" "migrate,compose,symlink,"
upg455_fail=$(
    cd "$SANDBOX" || exit
    # shellcheck disable=SC1090
    source "$STACK"
    set +e
    require_env() { :; }
    ensure_onion_password() { :; }
    parse_and_validate_config() { :; }
    load_preserved_state() { :; }
    ensure_directories() { :; }
    resolve_dashboard_host() { :; }
    render_env() { :; }
    mv() { :; }
    inject_service_configs() { :; }
    generate_caddyfile() { :; }
    provision_control_runner() { :; }
    migrate_compose_project() { :; }
    is_source_checkout() { return 0; }
    log() { :; }
    docker() { :; }
    apply_tor_egress_firewall() { :; }
    migrate_dashboard_data() { :; }
    update_current_symlink() { echo symlink; }
    compose_up_checked() { return 1; }
    wait_services_healthy() { return 0; }
    stack_upgrade
)
assert_not_contains "failed upgrade does NOT move the current pointer (#455)" "$upg455_fail" "symlink"
echo "== unit: apply recovery for carry_dashboard_data_move (#2360) =="
APPLY2360="$SANDBOX/apply2360"
APPLY2360_OLD="$APPLY2360/old"
APPLY2360_NEW="$APPLY2360/new"
APPLY2360_LOG="$APPLY2360/actions.log"
reset_apply2360() {
    rm -rf "$APPLY2360"
    mkdir -p "$APPLY2360_OLD"
    printf 'livedb' >"$APPLY2360_OLD/mining_data.db"
    printf '{}\n' >"$APPLY2360/config.json"
    printf 'DASHBOARD_DATA_DIR=%s\n' "$APPLY2360_OLD" >"$APPLY2360/.env"
    : >"$APPLY2360_LOG"
}
apply2360() {
    STACK="$STACK" APPLY2360="$APPLY2360" APPLY2360_NEW="$APPLY2360_NEW" APPLY2360_LOG="$APPLY2360_LOG" \
        FAIL_STEP="${FAIL_STEP:-}" RENDER_DIR="${RENDER_DIR:-}" "$BASH" -s <<'EOF'
        cd "$APPLY2360" || exit 1
        # shellcheck disable=SC1090
        source "$STACK"
        trap on_err ERR
        require_env() { :; }
        ensure_onion_password() { :; }
        load_preserved_state() { :; }
        ensure_directories() { mkdir -p "$APPLY2360_NEW"; }
        resolve_dashboard_host() { :; }
        is_deployed() { return 0; }
        onion_missing() { return 1; }
        # shellcheck disable=SC2034  # read by the sourced apply()'s "not provisioned" guard
        P2POOL_ONION=p2pa.onion
        inject_service_configs() {
            printf 'inject\n' >>"$APPLY2360_LOG"
            [ "${FAIL_STEP:-}" != inject-unexpected ] || return 17
            [ "${FAIL_STEP:-}" != inject ] || error "injected config failure"
        }
        generate_caddyfile() { :; }
        provision_control_runner() { :; }
        provision_onion_client_auth() { :; }
        provision_ssh_access() { :; }
        provision_console_login() { :; }
        render_local_miner_config() { :; }
        migrate_compose_project() { :; }
        apply_tor_egress_firewall() { :; }
        reconcile_appliance_hostname() { :; }
        migrate_dashboard_data() { printf 'migrate\n' >>"$APPLY2360_LOG"; }
        compose_up_checked() {
            printf 'compose\n' >>"$APPLY2360_LOG"
            [ "${FAIL_STEP:-}" != compose ] || return 1
            return 0
        }
        docker() { printf 'docker:%s\n' "$*" >>"$APPLY2360_LOG"; }
        mutation_lock_acquire() { :; }
        mutation_lock_release() { :; }
        describe_change() { printf 'CONFIRM\tdata dir changed\n'; }
        render_env() { printf 'DASHBOARD_DATA_DIR=%s\n' "${RENDER_DIR:-$APPLY2360_NEW}" >"$1"; }
        # shellcheck disable=SC2034  # read by the sourced apply/carry_dashboard_data_move
        parse_and_validate_config() {
            DASHBOARD_DIR="${RENDER_DIR:-$APPLY2360_NEW}"
            DASHBOARD_DIR_IS_DEFAULT=0
        }
        carry_dashboard_data_move() {
            printf 'carry:%s:%s\n' "$1" "$2" >>"$APPLY2360_LOG"
            [ "${FAIL_STEP:-}" != carry ] || error "injected carry failure"
            mkdir -p "$2"
            cp "$1/mining_data.db" "$2/mining_data.db"
        }
        mv() {
            printf 'publish-env\n' >>"$APPLY2360_LOG"
            [ "${FAIL_STEP:-}" != publish-unexpected ] || return 17
            [ "${FAIL_STEP:-}" != publish ] || error "injected environment publication failure"
            command mv "$@"
        }
        apply -y
EOF
}
reset_apply2360
apply2360 >/dev/null 2>&1
assert_rc "apply: successful carry and recreation are green" "$?" "0"
assert_contains "apply: carries with the pre-commit old path" "$(cat "$APPLY2360_LOG")" "carry:$APPLY2360_OLD:$APPLY2360_NEW"
assert_eq "apply: carry runs before committing the new env and compose" \
    "$(grep -xE 'carry:.*|publish-env|migrate|compose' "$APPLY2360_LOG" | tr '\n' ',')" \
    "carry:$APPLY2360_OLD:$APPLY2360_NEW,publish-env,migrate,compose,"

reset_apply2360
out="$(FAIL_STEP=carry apply2360 2>&1)"
assert_rc "apply: failed carry refuses the env switch" "$?" "1"
assert_not_contains "apply: failed carry never commits the new env" "$(cat "$APPLY2360_LOG")" "publish-env"

# An earlier apply's marker survives a refused carry, so the reverted re-apply still recreates.
reset_apply2360
: >"$APPLY2360/.env.apply-incomplete"
out="$(FAIL_STEP=carry apply2360 2>&1)"
if [ -f "$APPLY2360/.env.apply-incomplete" ]; then ok "apply: failed carry keeps an earlier apply's retry marker"; else bad "apply: failed carry keeps an earlier apply's retry marker" "marker deleted"; fi
: >"$APPLY2360_LOG"
out="$(RENDER_DIR="$APPLY2360_OLD" apply2360 2>&1)"
assert_rc "apply: unchanged apply after the refused carry is green" "$?" "0"
assert_not_contains "apply: unchanged apply after the refused carry is not a no-op" "$out" "No configuration changes detected"
assert_contains "apply: unchanged apply after the refused carry recreates" "$(cat "$APPLY2360_LOG")" "compose"

reset_apply2360
out="$(FAIL_STEP=publish apply2360 2>&1)"
assert_rc "apply: environment publication failure is red" "$?" "1"
assert_contains "apply: publication failure restarts the dashboard" "$(cat "$APPLY2360_LOG")" "docker:compose start dashboard"
assert_eq "apply: publication failure keeps the old active path" "$(run_sourced "$APPLY2360" env_get DASHBOARD_DATA_DIR)" "$APPLY2360_OLD"
if [ -e "$APPLY2360_NEW/mining_data.db" ]; then bad "apply: publication failure removes its unpublished copy" "DB remains"; else ok "apply: publication failure removes its unpublished copy"; fi
: >"$APPLY2360_LOG"
apply2360 >/dev/null 2>&1
assert_rc "apply: retry after publication failure is green" "$?" "0"
assert_contains "apply: publication retry carries again" "$(cat "$APPLY2360_LOG")" "carry:$APPLY2360_OLD:$APPLY2360_NEW"

# A real errexit unwinds apply's locals before EXIT; explicit error() does not (#2785).
reset_apply2360
out="$(FAIL_STEP=publish-unexpected apply2360 2>&1)"
assert_rc "apply: unexpected publication failure preserves its status" "$?" "17"
assert_not_contains "apply: unexpected failure recovery has no expired locals" "$out" "unbound variable"
assert_contains "apply: unexpected publication failure restarts dashboard" "$(cat "$APPLY2360_LOG")" "docker:compose start dashboard"
assert_eq "apply: unexpected failure keeps source intact" "$(cat "$APPLY2360_OLD/mining_data.db")" "livedb"
if [ -e "$APPLY2360_NEW/mining_data.db" ]; then bad "apply: unexpected failure clears unpublished copy" "DB remains"; else ok "apply: unexpected failure clears unpublished copy"; fi
apply2360 >/dev/null 2>&1
assert_rc "apply: retry after unexpected publication failure succeeds" "$?" "0"

reset_apply2360
out="$(FAIL_STEP=inject-unexpected apply2360 2>&1)"
assert_rc "apply: unexpected post-publication failure preserves its status" "$?" "17"
assert_not_contains "apply: unexpected post-publication recovery has no expired locals" "$out" "unbound variable"
assert_contains "apply: unexpected post-publication failure restarts dashboard" "$(cat "$APPLY2360_LOG")" "docker:compose start dashboard"
assert_eq "apply: unexpected post-publication failure keeps carried DB" "$(cat "$APPLY2360_NEW/mining_data.db")" "livedb"
if [ -f "$APPLY2360/.env.apply-incomplete" ]; then ok "apply: unexpected post-publication failure keeps retry marker"; else bad "apply: unexpected post-publication failure keeps retry marker" "marker missing"; fi

reset_apply2360
out="$(FAIL_STEP=inject apply2360 2>&1)"
assert_rc "apply: post-publication injection failure is red" "$?" "1"
assert_contains "apply: injection failure restarts the dashboard" "$(cat "$APPLY2360_LOG")" "docker:compose start dashboard"
assert_eq "apply: injection failure keeps the published path" "$(run_sourced "$APPLY2360" env_get DASHBOARD_DATA_DIR)" "$APPLY2360_NEW"
if [ -f "$APPLY2360/.env.apply-incomplete" ]; then ok "apply: injection failure keeps the retry marker"; else bad "apply: injection failure keeps the retry marker" "marker missing"; fi
: >"$APPLY2360_LOG"
apply2360 >/dev/null 2>&1
assert_rc "apply: retry after injection failure is green" "$?" "0"
assert_not_contains "apply: injection retry does not repeat the carry" "$(cat "$APPLY2360_LOG")" "carry:"
assert_contains "apply: injection retry recreates the dashboard" "$(cat "$APPLY2360_LOG")" "compose"
if [ -e "$APPLY2360/.env.apply-incomplete" ]; then bad "apply: successful retry clears its marker" "marker remains"; else ok "apply: successful retry clears its marker"; fi

reset_apply2360
out="$(FAIL_STEP=compose apply2360 2>&1)"
assert_rc "apply: recreation failure is red" "$?" "1"
assert_contains "apply: recreation failure restarts the dashboard" "$(cat "$APPLY2360_LOG")" "docker:compose start dashboard"
if [ -f "$APPLY2360/.env.apply-incomplete" ]; then ok "apply: recreation failure keeps the retry marker"; else bad "apply: recreation failure keeps the retry marker" "marker missing"; fi
: >"$APPLY2360_LOG"
apply2360 >/dev/null 2>&1
assert_rc "apply: retry after recreation failure is green" "$?" "0"
assert_not_contains "apply: recreation retry does not repeat the carry" "$(cat "$APPLY2360_LOG")" "carry:"
if [ -e "$APPLY2360/.env.apply-incomplete" ]; then bad "apply: successful recreation retry clears its marker" "marker remains"; else ok "apply: successful recreation retry clears its marker"; fi

for scope in rearm-tari-only rearm-sync-gate; do
    reset_apply2360
    printf '%s\n' "$scope" >"$APPLY2360/.env.apply-incomplete"
    FAIL_STEP=carry apply2360 >/dev/null 2>&1
    assert_rc "apply: failed carry with $scope remains red" "$?" "1"
    assert_eq "apply: failed carry preserves $scope payload" "$(cat "$APPLY2360/.env.apply-incomplete")" "$scope"
done
