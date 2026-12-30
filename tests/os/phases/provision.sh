# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
# shellcheck source=tests/os/phases/provision-initial.sh
source "$SCRIPT_DIR/phases/provision-initial.sh" || return $?
# shellcheck source=tests/os/phases/provision-local-miner-api.sh
source "$SCRIPT_DIR/phases/provision-local-miner-api.sh" || return $?
# shellcheck source=tests/os/phases/provision-reboot.sh
source "$SCRIPT_DIR/phases/provision-reboot.sh" || return $?
# shellcheck source=tests/os/phases/provision-offline-boot.sh
source "$SCRIPT_DIR/phases/provision-offline-boot.sh" || return $?
# shellcheck source=tests/os/phases/provision-power-cut.sh
source "$SCRIPT_DIR/phases/provision-power-cut.sh" || return $?
# shellcheck source=tests/os/phases/provision-migration.sh
source "$SCRIPT_DIR/phases/provision-migration.sh" || return $?
phase_provision() {
    # The sourced legs use these locals through Bash's dynamic function scope.
    # shellcheck disable=SC2034
    local img token="" jar="" scode="" marker="" tries=0 code=""
    # pv_user/pv_pass are set by the initial leg and read by the reboot and migration legs,
    # so they belong to the phase, not to one leg.
    local pv_user="" pv_pass=""
    # shellcheck disable=SC2034 # provision_browser_config reads both through dynamic scope.
    local PROVISION_DASHBOARD_HOST=fixture-box
    _phase_provision_initial || return
    _phase_provision_local_miner_api || return
    _phase_provision_reboot || return
    _phase_provision_offline_boot || return
    _phase_provision_power_cut || return
    _phase_provision_migration || return
    netwatch_mining_hour "Pithead appliance"
}
