reset_dashboard() {
    local assume_yes=0 arg
    for arg in "$@"; do
        case "$arg" in
        -y | --yes) assume_yes=1 ;;
        *) error "Unknown option for reset-dashboard: $arg. Run '$0 help'." ;;
        esac
    done

    echo -e "${C_RED}[WARNING] This is a DESTRUCTIVE action.${C_RESET}"
    echo "It will stop the dashboard/p2pool containers and WIPE their data directories."
    if [ "$assume_yes" -eq 0 ]; then
        read -r -p "Are you sure you want to continue? (y/N): " CONFIRM || true
        if [[ ! "$CONFIRM" =~ ^[Yy] ]]; then
            log "Reset cancelled."
            return
        fi
    fi

    # After the confirmation, never before it: the hold must not span a human wait, which is the
    # placement rule `setup` already follows (#1391). Everything below this line mutates — the
    # containers are removed and both data directories are deleted — so a lock timeout here has
    # genuinely changed nothing, which is exactly what the timeout message promises the operator.
    mutation_lock_acquire reset-dashboard

    log "Resetting dashboard and p2pool..."
    # Resolve what to delete from .env (the LIVE deployment's data dirs), NOT a fresh config.json
    # parse — otherwise editing a *.data_dir in config.json before `reset-dashboard` (without an
    # `apply`) would wipe a directory the running stack never used, possibly one the user just
    # pointed at. Refuse to guess if .env doesn't name them, and re-check they're safe to rm (#139).
    local dashboard_dir p2pool_dir
    dashboard_dir=$(env_get DASHBOARD_DATA_DIR)
    p2pool_dir=$(env_get P2POOL_DATA_DIR)
    if [ -z "$dashboard_dir" ] || [ -z "$p2pool_dir" ]; then
        error "Could not read DASHBOARD_DATA_DIR / P2POOL_DATA_DIR from .env — refusing to guess what to delete. Run '$0 setup' or '$0 apply' first."
    fi
    assert_safe_dir "$dashboard_dir"
    assert_safe_dir "$p2pool_dir"

    log "Stopping dashboard and p2pool containers..."
    docker compose rm -s -f -v dashboard p2pool

    log "Removing data directories..."
    [ -d "$dashboard_dir" ] && sudo rm -rf "$dashboard_dir"
    [ -d "$p2pool_dir" ] && sudo rm -rf "$p2pool_dir"

    log "Recreating data directories..."
    mkdir -p "$dashboard_dir" "$p2pool_dir"
    # shellcheck disable=SC2174
    mkdir -p -m 755 "$p2pool_dir/stats"
    # Owned by the non-root uid the dashboard + p2pool containers run as (#255). mkdir runs first
    # (above) and chown last (#550) — an unprivileged mkdir into an already chown -R'd tree
    # EACCESes for any operator uid != APP_UID, and here that abort would land AFTER the data wipe.
    sudo chown -R "$APP_UID":"$APP_GID" "$p2pool_dir" "$dashboard_dir"

    log "Bringing services back up..."
    # p2pool can dial clearnet, so assert the Tor-only egress firewall BEFORE it starts (#270/#291).
    # Idempotent if it's already present from `up`; closes the gap where running reset-dashboard on a
    # `down` stack would otherwise bring p2pool up with no firewall installed at all.
    apply_tor_egress_firewall
    # Route through compose_up_checked so a subnet collision (#180) gets explained, like every other
    # up-path. #557: wrapped in `if !` (mirroring the apply call site) — a bare call lets a compose
    # failure trip errexit inside compose_up_checked's own pipeline, before the #180 explanation
    # prints and before the mktemp temp file is cleaned up.
    if ! compose_up_checked -d dashboard p2pool; then
        warn "Data directories were reset, but dashboard/p2pool did NOT come back up ('docker compose up' failed)."
        warn "Fix the cause shown above, then re-run '$0 up' to bring them back."
        exit 1
    fi
    mutation_lock_release
}

# --- Two-tier reset (config / factory) -----------------------------------------------------------
# The appliance has no uninstall — its equivalents are these two reset tiers. A full wipe costs
# days of chain resync, so config-reset is the cheap tier: clear the configuration, keep every
# data directory. factory-reset is the deep one: wipe /data back to a blank machine.

# On the appliance, reboot into the first-boot path; elsewhere, just say what to run by hand. The
# reboot command is overridable so the test suite can assert it fires without rebooting the runner.
reset_reboot_or_hint() {
    if is_appliance; then
        _console "Rebooting into first-boot setup..."
        if ! ${PITHEAD_REBOOT_CMD:-systemctl reboot}; then
            if [ -z "${1:-}" ]; then
                warn "Reboot command failed — reboot the machine by hand to reach the setup wizard."
            elif rm -f "$1"; then
                warn "Reboot command failed — the factory reset was NOT done and nothing was erased. Run '$0 factory-reset' again to retry."
            else
                warn "Reboot command failed and the reset marker could not be removed — the next boot WILL erase /data unless $1 is deleted first."
            fi
        fi
    else
        log "Reconfigure with '$0 firstboot-wizard' (or '$0 setup') when you're ready."
    fi
}

remove_tari_wallet_volumes() {
    local volumes labels vol
    volumes=$(docker volume ls -q) || error "Could not list Docker volumes; stopped before removing .env. Retry when the engine is available."
    for vol in tari_wallet_db tari_wallet_data; do
        printf '%s\n' "$volumes" | grep -Fx "pithead_$vol" >/dev/null || continue
        labels=$(docker volume inspect "pithead_$vol" --format '{{index .Labels "com.docker.compose.project"}}/{{index .Labels "com.docker.compose.volume"}}') ||
            error "Could not inspect pithead_$vol; stopped before removing .env. Retry when the engine is available."
        if [ "$labels" = "pithead/$vol" ]; then
            docker volume rm "pithead_$vol" >/dev/null ||
                error "Could not remove pithead_$vol; stopped before removing .env. Retry when the volume is available."
        fi
    done
}

# config-reset: back to unprovisioned, chains kept. Removing config.json is most of the mechanism
# — pithead-firstboot's ConditionPathExists is `!config.json` AND `!machine-role`, and pithead-boot's
# is the same two paths OR'd instead — but machine-role (lib/pithead/08-uninstall-firstboot.sh)
# is written for every provisioned machine, coordinator or rig, not just rigs, so leaving it behind
# holds pithead-boot's OR condition true and never lets the AND go false: the wizard would not
# re-arm. Every data directory (chains, Tor onion keys, wallets, dashboard history) stays: only
# config.json, machine-role and the files rendered from config.json go, so reconfiguring costs no
# resync and the onion address survives.
reset_compose_down() {
    local attempt tries="${PITHEAD_RESET_DOWN_TRIES:-3}"
    docker compose stop -t "${PITHEAD_RESET_CADDY_STOP_S:-30}" caddy >/dev/null 2>&1 || true
    for ((attempt = 1; attempt <= tries; attempt++)); do
        docker compose down --remove-orphans && return 0
        [ "$attempt" -lt "$tries" ] || break
        warn "Stack shutdown failed (attempt $attempt of $tries) — a container's root filesystem can stay mounted for a moment after it exits. Retrying."
        sleep "${PITHEAD_RESET_DOWN_RETRY_S:-10}"
    done
    return 1
}

config_reset() {
    local assume_yes=0 arg
    for arg in "$@"; do
        case "$arg" in
        -y | --yes) assume_yes=1 ;;
        *) error "Unknown option for config-reset: $arg. Run '$0 help'." ;;
        esac
    done
    [ -f "$CONFIG_FILE" ] ||
        error "No $CONFIG_FILE here — already unprovisioned. The setup wizard opens on its own when config.json is absent."

    echo -e "${C_RED}[WARNING] This is a DESTRUCTIVE action.${C_RESET}"
    echo "It clears your configuration and reopens the setup wizard."
    log "Kept: chains, wallets, Tor onion keys, dashboard history — every data directory stays. Only config.json, the files rendered from it, and the machine-role marker that holds the wizard shut go."
    if [ "$assume_yes" -eq 0 ]; then
        printf "Type 'config-reset' to continue: "
        read -r arg || true
        [ "$arg" = "config-reset" ] || {
            log "Aborted — nothing changed."
            return 1
        }
    fi

    # After the typed confirmation, so the hold never spans a human wait (#1391), and before the
    # first mutation below — this verb REMOVES config.json, so a window taken any later would let a
    # timeout abandon a box whose configuration was already half gone.
    mutation_lock_acquire config-reset

    reset_slot_record_good || error "Could not preserve the boot slot before reset — configuration was not cleared."
    restore_save_reset_paths
    detect_os 2>/dev/null || true
    if reset_compose_down; then
        remove_deactivated_profile_containers
    else
        warn "Stack shutdown failed — continuing with the config wipe. Containers may still be running; fix the Compose error shown above."
    fi
    remove_tor_egress_when_idle ||
        warn "A stack container is still active or could not be checked, so the Tor-only egress rules stay; '$0 down' stops the stack and removes them."
    lan_guard_teardown config-reset # only once the engine shows both nodes stopped (#2749)
    remove_tari_wallet_volumes
    rm -f "$CONFIG_FILE" "$ENV_FILE" Caddyfile machine-role
    log "Configuration cleared — the first-boot wizard owns the next boot."
    # The reboot stays INSIDE the window on purpose. Releasing after the wipe but before the reboot
    # would leave a gap in which another verb could start against a box that has no config.json yet
    # still has its old containers' state — the half-reset window this lock exists to prevent.
    reset_reboot_or_hint
    mutation_lock_release
}

# factory-reset: the deep wipe. /data cannot be reformatted while it is mounted and holding the
# container store and the /var overlay, so the wipe runs one layer down: a marker on the ESP (which
# survives the wipe) arms pithead-data-reset, which reformats /data before it mounts on the next
# boot, then the box comes up blank into the wizard. Appliance-only — a normal install's clean exit
# is 'uninstall', where the operator owns the data dirs and can remove them deliberately.
factory_reset() {
    local assume_yes=0 arg
    for arg in "$@"; do
        case "$arg" in
        -y | --yes) assume_yes=1 ;;
        *) error "Unknown option for factory-reset: $arg. Run '$0 help'." ;;
        esac
    done
    is_appliance ||
        error "factory-reset wipes the appliance data partition and only runs on the appliance. On a normal install, 'uninstall' is the clean exit — it keeps your data dirs for you to remove yourself."

    echo -e "${C_RED}[WARNING] This ERASES EVERYTHING on the data partition.${C_RESET}"
    echo "Chains, wallets, Tor onion keys, dashboard history, and all settings go. The box reboots"
    echo "to a blank setup wizard, and the chain resync that follows costs days."
    if [ "$assume_yes" -eq 0 ]; then
        printf "Type 'factory-reset' to continue: "
        read -r arg || true
        [ "$arg" = "factory-reset" ] || {
            log "Aborted — nothing changed."
            return 1
        }
    fi

    # Taken after the typed confirmation so the hold never spans a human wait (#1391). The marker
    # write below is a single line, but it is not the mutation that matters: arming it commits the
    # machine to a reboot that reformats /data, and an operation already holding the window would
    # otherwise be rebooted out from under itself mid-write.
    mutation_lock_acquire factory-reset

    # Arm the boot-time wipe. The marker lives on the ESP, not /data, precisely because /data is
    # what gets erased. If the ESP is not writable the wipe cannot be armed, so refuse loudly
    # rather than reboot into a box that quietly did nothing.
    local marker="$PRESEED_DIR/pithead-reset"
    : >"$marker" 2>/dev/null ||
        error "Could not arm the reset marker at $marker (ESP not mounted?) — nothing was wiped."
    log "Reset armed. Rebooting to reformat /data and reopen the wizard..."
    reset_reboot_or_hint "$marker"
    mutation_lock_release
}
