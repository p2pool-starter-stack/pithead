# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"

_api_mode_code() {
    local host="$1" port="$2" path="$3"
    rx "curl -ksS --max-time 15 -o /dev/null -w '%{http_code}' --resolve $(quote_arg "$host:$port:127.0.0.1") $(quote_arg "https://$host:$port$path")" 2>/dev/null
}

_api_mode_boot_probe() {
    local host="$1" port="$2" capability
    capability=$(printf 'pithead-boot-health-v1:' | sha256sum | cut -d' ' -f1)
    printf 'X-Pithead-Boot-Probe: %s\n' "$capability" |
        rx "curl -ksS --max-time 15 -w '\n%{http_code}' -H @- --resolve $(quote_arg "$host:$port:127.0.0.1") $(quote_arg "https://$host:$port/.pithead-boot-health")" --stdin 2>/dev/null
}

_pred_api_mode_dashboard_healthy() { [ "$(service_state dashboard)" = "running healthy" ]; }

run_api_mode() {
    # shellcheck disable=SC2034
    IT_CURRENT_SCENARIO="api-mode"
    echo ""
    it_log "── dashboard.mode=api phase (#4538) ─────────────"

    local config host port probe baseline_mode baseline_secrets
    baseline_mode="$(env_on_box DASHBOARD_MODE)"
    baseline_secrets="$(secret_fingerprint)"
    config="$(printf '%s' "$BASELINE_CONFIG" | jq '.dashboard.mode="api" | .dashboard.secure=true | del(.dashboard.auth) | .dashboard.control={enabled:false} | .dashboard.onion.enabled=false')"
    push_config "$config"
    it_step "apply with dashboard.mode=api…"
    pithead apply -y >"$OUT_DIR/api-mode.apply.log" 2>&1
    assert_rc "apply of dashboard.mode=api succeeds (#4538)" "$?" "0"
    wait_status_ok 240 || true
    pithead status >/dev/null 2>&1
    assert_rc "status OK in api mode (#4538)" "$?" "0"
    wait_for 180 5 "dashboard container healthy" _pred_api_mode_dashboard_healthy || true
    assert_eq "dashboard container is healthy in api mode (#4538)" "$(service_state dashboard)" "running healthy"

    host="$(env_on_box HOST_IP)"
    port="$(env_on_box HOST_PORT)"
    [ -n "$port" ] || port=443
    probe="$(_api_mode_boot_probe "$host" "$port")"
    assert_eq "boot-health probe answers 200 through Caddy in api mode (#4538)" "${probe##*$'\n'}" "200"
    assert_eq "boot-health probe reaches /api/state in api mode (#4538)" \
        "$(printf '%s' "${probe%$'\n'*}" | jq -r 'has("sync")' 2>/dev/null)" "true"
    assert_eq "/api/state answers 200 through Caddy in api mode (#4538)" "$(_api_mode_code "$host" "$port" /api/state)" "200"
    assert_eq "/ answers 404 through Caddy in api mode (#4538)" "$(_api_mode_code "$host" "$port" /)" "404"

    it_step "restoring the baseline dashboard mode…"
    push_config "$BASELINE_CONFIG"
    pithead apply -y >"$OUT_DIR/api-mode.restore.log" 2>&1
    assert_rc "apply of the baseline config succeeds after api mode (#4538)" "$?" "0"
    wait_status_ok 240 || true
    pithead status >/dev/null 2>&1
    assert_rc "status OK on the baseline config after api mode (#4538)" "$?" "0"
    assert_eq "secrets preserved across the api mode round trip (#4538)" "$(secret_fingerprint)" "$baseline_secrets"
    assert_eq "dashboard mode is back on the baseline value (#4538)" "$(env_on_box DASHBOARD_MODE)" "$baseline_mode"
}
