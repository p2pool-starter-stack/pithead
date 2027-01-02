# shellcheck shell=bash
# shellcheck disable=SC2034

HARDENING_ENTRY_DASHBOARD=""

_hardening_dashboard_settings() {
    rx "jq -cS '.dashboard | {auth, control}' config.json"
}

_hardening_capture_entry() {
    HARDENING_ENTRY_DASHBOARD="$(_hardening_dashboard_settings)" || HARDENING_ENTRY_DASHBOARD=""
}

_hardening_baseline_recovered() {
    local live
    [ -n "$HARDENING_ENTRY_DASHBOARD" ] || return 1
    live="$(_hardening_dashboard_settings)" || return 1
    [ "$live" = "$HARDENING_ENTRY_DASHBOARD" ] && rx 'test "$(stat -c %a Caddyfile)" = 644'
}

_hardening_restore_baseline() {
    local fails
    HARDENING_BASELINE_LOST=1
    if ! hardening_onion_restore; then
        it_fail "dashboard onion identity and environment restored exactly (#2603)" "restore failed; protected recovery copies retained"
        return 0
    fi
    it_pass "dashboard onion identity and environment restored exactly (#2603)"
    it_pass "control systemd units removed after the hardening phase (#477)"
    fails="$IT_FAIL"
    hardening_onion_assert_running
    if ! _hardening_baseline_recovered; then
        it_fail "baseline login and Caddyfile recovered after the hardening phase (#3418)" "temporary settings remain"
    elif [ "$IT_FAIL" -eq "$fails" ]; then
        HARDENING_BASELINE_LOST=0
    fi
}
