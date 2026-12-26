# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/../lib/redact-addr.sh"
phase_api_poll() {
    # shellcheck disable=SC2034
    local img token="" jar="" scode="" marker="" tries=0 code="" pv_user="" pv_pass="" PROVISION_DASHBOARD_HOST=fixture-box rc=0 OS_RESERVED_NODE_CONSUMER=0
    _phase_provision_initial || {
        bad "api-poll: guest provisioning failed before measurement"
        return 1
    }
    SSH_TIMEOUT=11400 _ssh 'timeout 11100 bash -s' <"$SCRIPT_DIR/api-poll-guest.sh" || rc=$?
    if [ "$rc" = 0 ]; then
        ok "the shared snapshot cuts the dashboard's Podman API sweeps, both clients are named and container health still reads (#4887)"
    else
        printf 'Guest stderr: %s\n' "$(tr -d '\r' <"$SSH_ERR" 2>/dev/null | os_redact_addr | tail -c 2048)"
        bad "engine API polling measurement or correlation failed (#4887)"
    fi
}
