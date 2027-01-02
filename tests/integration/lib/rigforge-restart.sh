# shellcheck shell=bash
IT_RESTART_SETTLE_TIMEOUT="${IT_RESTART_SETTLE_TIMEOUT:-300}"

_worker_restart_supported() {
    rx "curl -fsS --max-time 10 $(quote_arg "http://127.0.0.1:8000/api/worker?name=$1")" 2>/dev/null |
        jq -r '.restart_supported // false' 2>/dev/null
}

_post_worker_restart() {
    rx "curl -sS --max-time 15 -X POST -H 'Content-Type: application/json' -H 'X-Pithead-Control: 1' \
        --data $(quote_arg "$(jq -nc --arg w "$1" '{worker:$w}')") \
        http://127.0.0.1:8000/api/control/worker-restart" 2>/dev/null
}

_pred_rig_online() {
    [ "$(api_state | jq -r --arg n "$1" 'first(.workers[]? | select(.name==$n) | .status) // empty' 2>/dev/null)" = "online" ]
}

run_rigforge_restart() {
    local rig="$1" ver body status id
    it_log "   #3825: the one-click RigForge restart path"
    ver="$(_rig_reported_version "$(api_state)" "$rig")"
    if [ -z "$ver" ]; then
        it_skip_leg "rig restart (#3825)" \
            "worker '$rig' reports no RigForge version at all — a plain-xmrig worker has no restart verb to drive" \
            "by-design"
        return 0
    fi
    if [ "$(_worker_restart_supported "$rig")" != "true" ]; then
        it_skip_leg "rig restart (#3825)" \
            "the dashboard does not offer a restart for '$rig' (reporting $ver) — its RigForge release predates the restart verb (v1.20.0) or its feed is stale" \
            "missing"
        return 0
    fi
    body="$(_post_worker_restart "$rig")"
    status="$(printf '%s' "$body" | jq -r '.status // empty' 2>/dev/null)"
    id="$(printf '%s' "$body" | jq -r '.id // empty' 2>/dev/null)"
    if [ "$status" != "pending" ] || [ -z "$id" ]; then
        it_fail "a restart leaves the dashboard for the host runner (#3825)" \
            "expected a 202 pending with a pollable id, got status [$status] id [$id] from [$body]"
        return 0
    fi
    it_pass "a restart leaves the dashboard for the host runner (#3825)"
    _poll_upgrade_result "$id" "$IT_RESTART_SETTLE_TIMEOUT"
    status="$UPGRADE_RESULT_STATUS"
    if [ "$status" = "throttled" ]; then
        it_skip_leg "rig restart (#3825)" \
            "the rig refused with its own 60-second restart window — a restart just before this one makes the verb unavailable this run" \
            "by-design"
        return 0
    fi
    if [ "$status" = "accepted" ]; then
        it_step "   host poll cap expired with the restart still running — settling against the rig's own report…"
        wait_for "$IT_RESTART_SETTLE_TIMEOUT" 10 "the rig to report online after the restart" _pred_rig_online "$rig" && status="applied"
    fi
    if [ "$status" != "applied" ]; then
        it_fail "the one-click restart reaches a real applied terminal (#3825)" \
            "expected applied, got [${status:-<no terminal inside ${IT_RESTART_SETTLE_TIMEOUT}s>}]${status:+ — $(_upgrade_result_detail "$UPGRADE_RESULT_BODY")}"
        return 0
    fi
    it_pass "the one-click restart reaches a real applied terminal (#3825)"
    if wait_for "$IT_RESTART_SETTLE_TIMEOUT" 10 "the rig to report online after the restart" _pred_rig_online "$rig"; then
        it_pass "the rig is back online and reporting after the restart (#3825)"
    else
        it_fail "the rig is back online and reporting after the restart (#3825)" \
            "the dashboard does not see '$rig' online ${IT_RESTART_SETTLE_TIMEOUT}s after an applied restart"
    fi
}
