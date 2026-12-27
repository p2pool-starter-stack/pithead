# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"
_rig_active_pool() {
    printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "${IT_RIG_TOKEN:-}" | jq -Rs .)" |
        rx "curl -fsS --max-time 10 -K - $(quote_arg "http://$RIG_HOST:8081/1/summary")" --stdin 2>/dev/null |
        jq -r '.connection.pool // empty' 2>/dev/null
}
_pred_rig_pool_differs() {
    local pool
    pool="$(_rig_active_pool)"
    [ -n "$pool" ] && [ "$pool" != "$RIG_POOL_BEFORE" ]
}
_pred_rig_pool_returned() { [ "$(_rig_active_pool)" = "$RIG_POOL_BEFORE" ]; }
_rig_pool_leg() {
    if wait_for "$1" 10 "$3" "$2"; then
        it_pass "$3"
    else
        it_fail "$3" "the rig's active pool did not change as expected within $1s"
    fi
}
_assert_dashboard_logged() {
    local label="$1" pattern="$2" since="$3" line
    line="$(rx "docker compose logs --no-color --since $(quote_arg "${since:?}") dashboard 2>&1 | grep -aE $(quote_arg "$pattern") | tail -n 1 | cut -c 1-400" 2>/dev/null)"
    if [ -n "$line" ]; then
        it_step "dashboard log: ${line}"
        it_pass "$label"
    else
        it_fail "$label" "no dashboard log line matching ${pattern}"
    fi
}
_pred_proxy_running() { [ "$(svc_state_of "$(service_state xmrig-proxy)")" = "running" ]; }
_pred_guarded_services_healthy() {
    local s
    _pred_monerod_healthy && _pred_tor_healthy || return 1
    s="$(service_state p2pool)"
    [ "$(svc_state_of "$s")" = "running" ] && { [ "$(svc_health_of "$s")" = "healthy" ] || [ "$(svc_health_of "$s")" = "none" ]; }
}
READMIT_BOUND_SEC=150
prove_readmit_after_recreate() {
    if ! wait_for 600 10 "guarded services healthy after the pool recreate (#4166)" _pred_guarded_services_healthy; then
        it_fail "guarded services healthy after the pool recreate (#4166)" \
            "monerod, p2pool or tor did not report healthy within 600s of the pool recreate"
        return 0
    fi
    if wait_for "$READMIT_BOUND_SEC" 5 "xmrig-proxy running within the readmission bound (#4166)" _pred_proxy_running; then
        it_pass "xmrig-proxy running within the readmission bound after the pool recreate (#4166)"
    else
        it_fail "xmrig-proxy running within the readmission bound after the pool recreate (#4166)" \
            "xmrig-proxy still not running ${READMIT_BOUND_SEC}s after monerod, p2pool and tor reported healthy; dashboard reason lines:"
        rx "timeout 30 docker compose logs --no-color --since 60m dashboard 2>&1 | grep -a -e 'not valid' -e 'readmit' -e 'holding' | tail -n 5" 2>/dev/null |
            redact | sed 's/^/        /'
    fi
}
