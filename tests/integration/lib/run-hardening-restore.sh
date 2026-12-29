# shellcheck shell=bash
# shellcheck disable=SC2034

HARDENING_ENTRY_DASHBOARD=""

_hardening_dashboard_settings() {
    rx "jq -cS '.dashboard | {auth, control}' config.json"
}

_hardening_capture_entry() {
    HARDENING_ENTRY_DASHBOARD="$(_hardening_dashboard_settings)" || HARDENING_ENTRY_DASHBOARD=""
}

_hardening_wait_control_idle() {
    rx 'command -v systemctl >/dev/null 2>&1 || exit 0
        sudo systemctl stop pithead-control.path >/dev/null 2>&1 || true
        for _ in $(seq 1 120); do
            case "$(systemctl show -p ActiveState --value pithead-control.service 2>/dev/null)" in
            activating | active | deactivating | reloading) sleep 5 ;;
            *) exit 0 ;;
            esac
        done
        exit 1'
}

_hardening_baseline_recovered() {
    local live
    [ -n "$HARDENING_ENTRY_DASHBOARD" ] || return 1
    live="$(_hardening_dashboard_settings)" || return 1
    [ "$live" = "$HARDENING_ENTRY_DASHBOARD" ] && rx 'test "$(stat -c %a Caddyfile)" = 644'
}

_hardening_restore_baseline() {
    HARDENING_BASELINE_LOST=1
    if ! _hardening_wait_control_idle; then
        it_fail "control runner idle before the baseline restore (#3418)" "pithead-control.service did not finish"
    elif ! hardening_onion_restore; then
        it_fail "dashboard onion identity and environment restored exactly (#2603)" "restore failed; protected recovery copies retained"
    else
        it_pass "dashboard onion identity and environment restored exactly (#2603)"
        it_pass "control systemd units removed after the hardening phase (#477)"
        hardening_onion_assert_running
        if _hardening_baseline_recovered; then
            HARDENING_BASELINE_LOST=0
        else
            it_fail "baseline login and Caddyfile recovered after the hardening phase (#3418)" "temporary settings remain"
        fi
    fi
}
