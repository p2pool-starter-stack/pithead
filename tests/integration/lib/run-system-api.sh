# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"

_system_api_get() {
    local host="$1" port="$2" path="$3" user="${4:-}" password="${5:-}" scheme="${6:-https}" curl_cmd
    curl_cmd="curl -ksS --max-time 15 -w '\n%{http_code}' --resolve $(quote_arg "$host:$port:127.0.0.1") $(quote_arg "$scheme://$host:$port$path")"
    if [ -n "$user" ]; then
        printf 'user = "%s:%s"\n' "$user" "$password" | rx "$curl_cmd -K -" --stdin 2>/dev/null
    else
        rx "$curl_cmd" 2>/dev/null
    fi
}

_system_api_cpu_sampled() {
    _system_api_get "$1" "$2" /metrics "$3" "$4" | grep -qx 'pithead_host_collector_up{collector="cpu"} 1'
}

_system_api_field() { printf '%s' "$1" | jq -r --arg key "$2" '.[$key] // "" | tostring' 2>/dev/null; }

run_system_api() {
    # shellcheck disable=SC2034
    IT_CURRENT_SCENARIO="system-api"
    echo ""
    it_log "── system information API and host metrics (#3975, #3976) ─"

    local config host port user="it-system" password reply facts metrics family baseline_secrets
    password="it-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
    baseline_secrets="$(secret_fingerprint)"
    config="$(printf '%s' "$BASELINE_CONFIG" | jq --arg user "$user" --arg password "$password" \
        '.dashboard.mode="both" | .dashboard.secure=true | .dashboard.auth={username:$user,password:$password} | .dashboard.onion.enabled=false')"
    push_config "$config"
    it_step "apply with dashboard.mode=both and a login…"
    pithead apply -y >"$OUT_DIR/system-api.apply.log" 2>&1
    assert_rc "apply of dashboard.mode=both succeeds (#3975)" "$?" "0"
    wait_status_ok 240 || true
    host="$(env_on_box HOST_IP)"
    port="$(env_on_box HOST_PORT)"
    [ -n "$port" ] || port=443

    reply="$(_system_api_get "$host" "$port" /api/system)"
    assert_eq "/api/system answers 401 without credentials (#3975)" "${reply##*$'\n'}" "401"
    reply="$(_system_api_get "$host" "$port" /api/system "$user" "$password")"
    assert_eq "/api/system answers 200 with the login (#3975)" "${reply##*$'\n'}" "200"
    facts="${reply%$'\n'*}"

    assert_eq "os_name is the host's, not the container's (#3975)" "$(_system_api_field "$facts" os_name)" \
        "$(rx '. /etc/os-release && printf %s "$NAME"')"
    assert_eq "os_version is the host's (#3975)" "$(_system_api_field "$facts" os_version)" \
        "$(rx '. /etc/os-release && printf %s "$VERSION_ID"')"
    assert_eq "kernel matches uname (#3975)" "$(_system_api_field "$facts" kernel)" "$(rx 'uname -r')"
    assert_eq "arch matches uname (#3975)" "$(_system_api_field "$facts" arch)" "$(rx 'uname -m')"
    assert_eq "timezone matches the host's localtime link (#3975)" "$(_system_api_field "$facts" timezone)" \
        "$(rx 'readlink -f /etc/localtime | sed "s|.*/zoneinfo/||"')"
    assert_eq "locale is the host's LANG (#3975)" "$(_system_api_field "$facts" locale)" \
        "$(rx 'sed -n "s/^LANG=//p" /etc/default/locale 2>/dev/null | tr -d "\"" | head -n 1')"
    assert_eq "memory_total_bytes matches the host's MemTotal (#3975)" "$(_system_api_field "$facts" memory_total_bytes)" \
        "$(rx "awk '/^MemTotal:/ {printf \"%.0f\", \$2 * 1024}' /proc/meminfo")"
    assert_eq "cpu, clock, uptime and LAN address are all read (#3975)" \
        "$(printf '%s' "$facts" | jq -r '[.cpu_model, .cpu_cores, .cpu_mhz, .uptime_seconds, .boot_time, .lan_ips[0]] | all(. != null)' 2>/dev/null)" "true"

    wait_for 180 5 "a CPU sample on /metrics" _system_api_cpu_sampled "$host" "$port" "$user" "$password" || true
    reply="$(_system_api_get "$host" "$port" /metrics "$user" "$password")"
    metrics="$(printf '%s\n' "${reply%$'\n'*}" | grep '^pithead_host_')"
    for family in cpu_used_percent load15 memory_available_bytes swap_total_bytes 'filesystem_avail_bytes{mount="data"}' \
        'network_receive_bytes_total{interface=' uptime_seconds; do
        assert_eq "/metrics carries pithead_host_$family (#3976)" \
            "$(printf '%s\n' "$metrics" | grep -cF "pithead_host_$family" | awk '{print ($1 > 0)}')" "1"
    done
    assert_eq "no host metric label carries an address (#3976)" \
        "$(printf '%s\n' "$metrics" | grep -oE '\{[^}]*\}' | grep -cE '([0-9]{1,3}\.){3}[0-9]{1,3}|([0-9a-f]{2}[:_-]){5}[0-9a-f]{2}|[0-9a-f]{12}')" "0"

    it_step "restoring the baseline config…"
    push_config "$BASELINE_CONFIG"
    pithead apply -y >"$OUT_DIR/system-api.restore.log" 2>&1
    assert_rc "apply of the baseline config succeeds after the system API phase (#3975)" "$?" "0"
    wait_status_ok 240 || true
    pithead status >/dev/null 2>&1
    assert_rc "status OK on the baseline config after the system API phase (#3975)" "$?" "0"
    assert_eq "secrets preserved across the system API round trip (#3975)" "$(secret_fingerprint)" "$baseline_secrets"
    if [ "$(env_on_box DASHBOARD_MODE)" != dashboard ]; then
        it_skip_leg "system API closed in dashboard-only mode" "the baseline does not run dashboard.mode=dashboard"
        return 0
    fi
    local scheme=https
    user="$(printf '%s' "$BASELINE_CONFIG" | jq -r '.dashboard.auth.username // "admin"')"
    password="$(printf '%s' "$BASELINE_CONFIG" | jq -r '.dashboard.auth.password // ""')"
    [ -n "$password" ] || user=""
    port="$(env_on_box HOST_PORT)"
    if [ "$(env_on_box DASHBOARD_SECURE)" = false ]; then
        scheme=http
        [ -n "$port" ] || port=80
    fi
    [ -n "$port" ] || port=443
    host="$(env_on_box HOST_IP)"
    reply="$(_system_api_get "$host" "$port" /api/system "$user" "$password" "$scheme")"
    assert_eq "/api/system answers 404 in dashboard-only mode (#3975)" "${reply##*$'\n'}" "404"
    reply="$(_system_api_get "$host" "$port" /metrics "$user" "$password" "$scheme")"
    assert_eq "/metrics stays served in dashboard-only mode (#3976)" "${reply##*$'\n'}" "200"
    assert_eq "/metrics carries no host family in dashboard-only mode (#3976)" \
        "$(printf '%s\n' "$reply" | grep -c '^pithead_host_')" "0"
}
