# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
caddy_admin_hb64="$(printf '%s' '$2y$14$UNITTESTbcrypthashvalue000000000000000000000000000000' | openssl base64 -A)"
caddy_admin_health=$'http://:2019 {\n\tbind 127.0.0.1\n\trespond / 204\n\trespond /config/ 204\n\trespond 404\n}'
caddy_admin_old="$ROOT/tests/stack/fixtures/caddy/v2.0.4-https-login.Caddyfile"
caddy_admin_render() {
    (
        # shellcheck disable=SC1090
        cd "$SANDBOX" && source "$STACK" 2>/dev/null
        set +e
        HOST_IP=box.lan DASHBOARD_AUTH_USER=admin DASHBOARD_SECURE="$1" HOST_PORT="$2" DASHBOARD_AUTH_HASH_B64="$3" \
            generate_caddyfile >/dev/null 2>&1
        cat Caddyfile
    )
}
caddy_admin_missing() {
    local line missing=""
    while IFS= read -r line; do
        case $'\n'"$2"$'\n' in *$'\n'"$line"$'\n'*) ;; *) missing="${missing}[$line]" ;; esac
    done <<<"$1"
    printf '%s' "${missing:-none}"
}

echo "== unit: generate_caddyfile turns Caddy's admin endpoint off =="
caddy_http="$(caddy_admin_render false "" "")"
caddy_https="$(caddy_admin_render true "" "$caddy_admin_hb64")"
caddy_custom="$(caddy_admin_render true 8443 "")"
assert_eq "plain HTTP: the file opens with a global block that turns the admin endpoint off" \
    "$(printf '%s\n' "$caddy_http" | sed -n '1,3p')" $'{\n\tadmin off\n\tservers {'
assert_eq "HTTPS on 443: the global block turns the admin endpoint and Caddy's own redirect off" \
    "$(printf '%s\n' "$caddy_https" | sed -n '1,4p')" $'{\n\tadmin off\n\tauto_https disable_redirects\n\tservers {'
assert_eq "HTTPS on a custom port: the global block turns the admin endpoint and Caddy's own redirect off" \
    "$(printf '%s\n' "$caddy_custom" | sed -n '1,4p')" $'{\n\tadmin off\n\tauto_https disable_redirects\n\tservers {'
assert_eq "every render has exactly one admin line" \
    "$(printf '%s\n' "$caddy_http" "$caddy_https" "$caddy_custom" | grep -c $'^\tadmin off$')" "3"
assert_contains "HTTPS on 443 still answers :80 itself" "$caddy_https" $'\nhttp:// {\n'
assert_not_contains "HTTPS on a custom port leaves :80 alone" "$caddy_custom" $'\nhttp:// {\n'
assert_contains "plain HTTP: the loopback health site answers / and /config/ and nothing else" "$caddy_http" "$caddy_admin_health"
assert_contains "HTTPS on 443: the loopback health site answers / and /config/ and nothing else" "$caddy_https" "$caddy_admin_health"
assert_contains "HTTPS on a custom port: the loopback health site answers / and /config/ and nothing else" "$caddy_custom" "$caddy_admin_health"
assert_contains "the health site answers the 2.0.4 compose probe path with 204" "$caddy_https" $'\trespond /config/ 204\n\trespond 404'

echo "== static: nothing in the stack talks to Caddy's admin endpoint =="
caddy_admin_users="$(cd "$ROOT" && grep -rnE 'caddy (reload|stop)([^a-z]|$)|localhost:2019|127\.0\.0\.1:2019/[A-Za-z]|CADDY_ADMIN' \
    lib os build dashboard/mining_dashboard scripts tests/integration tests/os .github docker-compose.yml pithead install.sh 2>/dev/null)"
assert_eq "no caddy reload, caddy stop or admin-endpoint address outside the unit tests" "$caddy_admin_users" ""

echo "== black-box: an upgrade renders the new Caddyfile before compose up starts Caddy =="
caddy_admin_dir="$SANDBOX/caddy-admin-upgrade"
mkdir -p "$caddy_admin_dir"
cp "$caddy_admin_old" "$caddy_admin_dir/Caddyfile"
caddy_at_up="$(
    cd "$caddy_admin_dir" || exit
    # shellcheck disable=SC1090
    source "$STACK" 2>/dev/null
    set +e
    for f in is_appliance is_source_checkout; do eval "$f() { return 1; }"; done
    for f in mutation_lock_acquire mutation_lock_release log require_env ensure_onion_password parse_and_validate_config \
        load_preserved_state ensure_directories resolve_dashboard_host render_env tari_upgrade_space_precheck \
        provision_node_onions inject_service_configs provision_ssh_access provision_console_login migrate_compose_project \
        apply_tor_egress_firewall migrate_dashboard_data verify_release_images wait_services_healthy update_current_symlink \
        provision_control_runner provision_egress_check_units provision_lan_guard_check_units; do eval "$f() { :; }"; done
    compose_up_checked() { cp Caddyfile Caddyfile.at-up; }
    PITHEAD_ENV_STAGE="$PWD/.env.stage" ENV_FILE="$PWD/.env" HOST_IP=box.lan DASHBOARD_AUTH_USER=admin \
        DASHBOARD_SECURE=true DASHBOARD_AUTH_HASH_B64="$caddy_admin_hb64" stack_upgrade >/dev/null 2>&1
    cat Caddyfile.at-up 2>/dev/null
)"
assert_eq "upgrade from 2.0.4: Caddy starts with the admin endpoint off" \
    "$(printf '%s\n' "$caddy_at_up" | sed -n '1,4p')" $'{\n\tadmin off\n\tauto_https disable_redirects\n\tservers {'
assert_contains "upgrade from 2.0.4: Caddy starts with the loopback health site" "$caddy_at_up" "$caddy_admin_health"
assert_eq "upgrade from 2.0.4: every site the old Caddyfile served is still served" \
    "$(caddy_admin_missing "$(grep -E '^[^ {}].* \{$' "$caddy_admin_old")" "$caddy_at_up")" "none"
assert_eq "upgrade from 2.0.4: every upstream the old Caddyfile proxied to is still proxied to" \
    "$(caddy_admin_missing "$(grep -E '^ +reverse_proxy ' "$caddy_admin_old" | sed 's/^ *//')" "$(printf '%s\n' "$caddy_at_up" | sed 's/^[[:space:]]*//')")" "none"
