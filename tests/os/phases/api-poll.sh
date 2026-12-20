# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
phase_api_poll() {
    # shellcheck disable=SC2034
    local img token="" jar="" scode="" marker="" tries=0 code="" pv_user="" pv_pass="" PROVISION_DASHBOARD_HOST=fixture-box rc=0 OS_RESERVED_NODE_CONSUMER=0
    _phase_provision_initial || {
        bad "api-poll: guest provisioning failed before measurement"
        return 1
    }
    SSH_TIMEOUT=6600 _ssh 'timeout 6400 bash -s' <"$SCRIPT_DIR/api-poll-guest.sh" || rc=$?
    if [ "$rc" = 0 ]; then
        ok "engine API polling is the dashboard's inspect sweep and the proxies' _ping; health still reads (#4887)"
    else
        printf 'Guest stderr: %s\n' "$(tr -d '\r' <"$SSH_ERR" 2>/dev/null | tail -c 2048)"
        bad "engine API polling measurement or correlation failed (#4887)"
    fi
}
