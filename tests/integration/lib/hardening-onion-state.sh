# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"
HARDENING_ONION_SNAPSHOT=""
HARDENING_ONION_RUNNING=""

hardening_onion_running_state() {
    rx '
        set -o pipefail
        running=$(docker inspect dashboard --format "{{range .Config.Env}}{{println .}}{{end}}") || exit 1
        for key in DASHBOARD_CONTROL_ENABLED DASHBOARD_CHECK_UPDATES DASHBOARD_ONION_ENABLED DASHBOARD_ONION_ADDRESS DASHBOARD_ONION_CLIENT_AUTH; do
            printf "%s=%s\n" "$key" "$(printf "%s\n" "$running" | sed -n "s/^$key=//p" | head -n1)"
        done | sha256sum | sed "s/ .*//; s/^/dashboard /" || exit 1
        docker exec caddy wget -qO- -T 10 http://127.0.0.1:2019/config/ | jq -S -c . | sha256sum | sed "s/ .*//; s/^/caddy /"
    '
}

hardening_onion_snapshot() {
    [ -z "$HARDENING_ONION_SNAPSHOT" ] || return 1
    HARDENING_ONION_SNAPSHOT="$(rx "sudo -n python3 tests/integration/lib/hardening_onion_state.py save $(quote_arg "$(env_on_box TOR_DATA_DIR)")" 2>/dev/null)" || return 1
    [ -n "$HARDENING_ONION_SNAPSHOT" ] || return 1
    if [ "${_SAFETY_RESTORE_ARMED:-0}" != 1 ]; then arm_safety_abort_restore; fi
    HARDENING_ONION_RUNNING="$(hardening_onion_running_state 2>/dev/null)" || HARDENING_ONION_RUNNING=""
}

hardening_onion_assert_running() {
    local row="running dashboard and Caddy back on the phase-entry configuration (#2603)" current part differs=""
    if [ -z "$HARDENING_ONION_RUNNING" ]; then
        it_fail "$row" "running state was unreadable at phase entry"
    elif ! current="$(hardening_onion_running_state 2>/dev/null)" || [ -z "$current" ]; then
        it_fail "$row" "running state unreadable after the restore"
    else
        for part in dashboard caddy; do
            [ "$(sed -n "s/^$part //p" <<<"$current")" = "$(sed -n "s/^$part //p" <<<"$HARDENING_ONION_RUNNING")" ] ||
                differs="${differs:+$differs, }$part"
        done
        if [ -z "$differs" ]; then
            it_pass "$row"
        else
            it_fail "$row" "still running the trial configuration: $differs"
        fi
    fi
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

hardening_onion_restore() {
    [ -n "$HARDENING_ONION_SNAPSHOT" ] || return 0
    local helper="sudo -n python3 tests/integration/lib/hardening_onion_state.py" snapshot step=restore failed=0
    snapshot="$(quote_arg "$HARDENING_ONION_SNAPSHOT")"
    if ! _hardening_wait_control_idle; then
        _remove_control_units || true
        it_step "hardening onion restore failed at runner-idle; protected recovery copies retained"
        return 1
    fi
    if ! rx "$helper restore $snapshot" >/dev/null 2>&1; then
        failed=1
    elif step=apply && ! pithead apply -y >/dev/null 2>&1; then
        failed=1
    elif step=tor-start && ! rx "docker compose up -d tor" >/dev/null 2>&1; then
        failed=1
    elif step=health && ! wait_status_ok 240; then
        failed=1
    elif step=verify && ! rx "$helper verify $snapshot" >/dev/null; then
        failed=1
    fi
    if ! _remove_control_units; then
        if [ "$failed" = 0 ]; then step=units; fi
        failed=1
    fi
    if [ "$failed" = 0 ]; then
        step=cleanup
        rx "$helper cleanup $snapshot" >/dev/null 2>&1 || failed=1
    fi
    if [ "$failed" = 0 ]; then
        HARDENING_ONION_SNAPSHOT=""
        return 0
    fi
    it_step "hardening onion restore failed at $step; protected recovery copies retained"
    return 1
}

hardening_onion_settle() {
    [ -n "$HARDENING_ONION_SNAPSHOT" ] || return 0
    if hardening_onion_restore; then
        it_step "hardening onion restore completed before the run-level restore"
        return 0
    fi
    HARDENING_ONION_SNAPSHOT=""
    it_warn "hardening onion recovery copies retained under backups/; the run-level restore takes over"
    return 1
}
