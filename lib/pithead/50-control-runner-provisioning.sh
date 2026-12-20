# The directory the dashboard control units live in — ONE rule, shared by the writer and both
# readers. The appliance's root is read-only by design, so /etc/systemd/system cannot take the unit
# (#791); /run/systemd/system is a first-class unit path, writable, and cleared every boot, which is
# fine because these units are derived and the boot path re-renders them. A DIY host keeps /etc.
# This was two rules until #1151: `provision_control_runner` knew about /run and `doctor` did not,
# so on a PROVISIONED appliance doctor reported "no runner units are installed" about units that
# were installed and running. That is the half of the boot health gate that never passed, so the
# slot never committed — and after #1065 the box reboots a healthy, correctly-updated appliance.
control_unit_dir() {
    if [ -n "${PITHEAD_UNIT_DIR:-}" ]; then
        printf '%s' "$PITHEAD_UNIT_DIR"
    elif is_appliance; then
        printf '%s' /run/systemd/system
    else
        printf '%s' /etc/systemd/system
    fi
}

# Physical directory the installed control units name, or "" when there is no service unit or its
# ExecStart is unparseable. One checkout has two spellings — the `current` symlink and the versioned
# dir it points at (production units carry the versioned spelling) — so this resolves to a PHYSICAL
# path; comparing the literal string would call our own unit foreign. A stranded unit usually names
# a directory that no longer exists, so resolve the deepest existing ancestor and keep the rest
# verbatim: the caller still gets a comparable, printable path instead of an empty answer.
# The egress check pair (#2599) passes its own service and verb.
control_units_owner_dir() { # [service] [verb]
    local unit_dir owner_dir dir tail
    unit_dir=$(control_unit_dir)
    owner_dir=$(sed -n "s|^ExecStart=\\(/.*\\)/pithead ${2:-control-run-pending}\$|\\1|p" \
        "$unit_dir/${1:-pithead-control.service}" 2>/dev/null | head -n 1)
    [ -n "$owner_dir" ] || return 0
    dir="$owner_dir" tail=""
    while [ -n "$dir" ] && [ "$dir" != "/" ] && [ ! -d "$dir" ]; do
        tail="/$(basename "$dir")$tail"
        dir=$(dirname "$dir")
    done
    printf '%s' "$(cd "$dir" 2>/dev/null && pwd -P)$tail"
}

# Bounded wait for the root runner to finish a request it already claimed (#2363): a `.claim.*`
# file next to $CONTROL_DIR exists only while control_run_pending is actively working one
# (49-control-request-loop.sh claims by mv before parsing a byte). Measured on systemd 255: none of
# the calls below (stop .path, unit rewrite, daemon-reload, enable --now) stops a running oneshot,
# so this does not rescue a runner from being killed. It makes the re-provision wait for an
# in-flight result before it swaps the units under it.
control_runner_wait_idle() {
    local waited=0 max_wait=30 cdir="${CONTROL_DIR:-$PWD/data/control}" own_claim=""
    # A dashboard commit runs a child `pithead apply -y` while its parent runner still holds the
    # claim; waiting on that one would wait on itself (control_run_pending exports its pid).
    [ -n "${PITHEAD_CONTROL_RUNNER_PID:-}" ] && own_claim="$cdir/.claim.$PITHEAD_CONTROL_RUNNER_PID"
    while compgen -G "$cdir/.claim.*" | grep -Fvxq "$own_claim"; do
        if [ "$waited" -ge "$max_wait" ]; then
            warn "Timed out after ${max_wait}s waiting for an in-flight control request to finish — re-provisioning the runner anyway. The request keeps running and writes its result when it finishes."
            return 0
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

# Install (or remove) the systemd trigger for the runner (#33): a path unit that fires
# `pithead control-run-pending` whenever a request file lands in the spool. Root, because `apply`
# needs iptables/chown; the service is a FIXED ExecStart with no parameter from the container, so
# a compromised dashboard cannot steer it into anything but the two known verbs. No-op on hosts
# without systemd (macOS/dev checkouts run the runner by hand).
provision_control_runner() {
    [ "$OS_TYPE" == "Linux" ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    local unit_dir engine pwd_p control_dir_p
    unit_dir=$(control_unit_dir)
    # Physical, never the literal $PWD (#2363): a boot-driven call (WorkingDirectory=/data/pithead,
    # the symlink) starts a fresh bash, which sources $PWD from getcwd(2) — already resolved. An
    # interactive `cd /data/pithead` shell keeps $PWD as the symlink text instead, and every
    # ExecStart/WorkingDirectory line below, plus the idempotence check, embeds it verbatim. Two
    # invocations of the SAME checkout then wrote two different strings, so a later apply with a
    # config that had not changed at all still failed the idempotence check and re-provisioned —
    # the "routine apply restarts the runner" bug, not just a rare one. control_units_owner_dir()
    # already compared physical paths for ownership; this brings the idempotence check and the
    # written unit content onto the same footing.
    pwd_p=$(pwd -P)
    # The engine this install was provisioned WITH, pinned into the unit below (#2059).
    engine=$(container_engine)
    # Enablement must be --runtime wherever the units are runtime units: on the appliance's
    # read-only root, systemd cannot write the /etc symlink a persistent enable needs.
    local -a enable_args=(enable --now)
    case "$unit_dir" in /run/*) enable_args=(enable --runtime --now) ;; esac
    if [ "${1:-}" = remove ]; then
        if [ -e "$unit_dir/pithead-control.path" ] || [ -e "$unit_dir/pithead-control.service" ]; then
            # The unit names are box-global but a box can hold several checkouts (release bench:
            # live stack + e2e harness + bundle-smoke tmp dirs). Only remove units whose ExecStart
            # points at THIS checkout — deleting a sibling's runner strands its dashboard control
            # requests unprocessed (the editor hangs at "Previewing…" until that stack's next
            # apply/upgrade reinstalls the units).
            # Ownership compares PHYSICAL paths: one checkout has two spellings — the `current`
            # symlink and the versioned dir it points at (production units carry the versioned
            # spelling). A literal $PWD compare would call our own unit foreign and never remove
            # it. If the unit's dir is gone, resolve the deepest existing ancestor and keep the
            # rest verbatim; an unparseable ExecStart is foreign (fail safe, leave it alone).
            if [ -e "$unit_dir/pithead-control.service" ]; then
                local owner_dir
                owner_dir=$(control_units_owner_dir)
                if [ -z "$owner_dir" ] || [ "$owner_dir" != "$(pwd -P)" ]; then
                    log "Leaving the dashboard control runner units alone — they belong to another checkout."
                    return 0
                fi
            fi
            log "Removing the dashboard control runner units..."
            local rc=0 unit
            mutation_lock_acquire apply
            sudo systemctl stop pithead-control.path >/dev/null 2>&1 || true
            control_runner_wait_idle
            if [ -e "$unit_dir/pithead-control.path" ]; then
                sudo systemctl disable --now pithead-control.path >/dev/null 2>&1 || rc=1
            fi
            for unit in pithead-control.path pithead-control.service; do
                [ -e "$unit_dir/$unit" ] || continue
                if [ "$unit" = pithead-control.service ]; then
                    clear_systemd_unit_state "$unit" wait || rc=1
                else
                    clear_systemd_unit_state "$unit" || rc=1
                fi
            done
            if [ "$rc" = 0 ]; then
                if ! sudo rm -f "$unit_dir/pithead-control.path" "$unit_dir/pithead-control.service" ||
                    [ -e "$unit_dir/pithead-control.path" ] || [ -e "$unit_dir/pithead-control.service" ] ||
                    ! sudo systemctl daemon-reload >/dev/null 2>&1 ||
                    ! removed_systemd_units_absent pithead-control.path pithead-control.service; then
                    rc=1
                fi
            fi
            mutation_lock_release
            if [ "$rc" != 0 ]; then
                warn "control-runner:removal-incomplete — pithead-control.path or pithead-control.service could not be stopped, cleared and removed."
                return 1
            fi
        fi
        return 0
    fi
    # $CONTROL_DIR carries the identical two-spellings problem one level removed: it is
    # "$PWD/data/control" as of parse_and_validate_config's own literal $PWD, so the SAME checkout
    # produces two different PathExistsGlob strings across a boot-driven call and an interactive
    # symlink `cd`. Disabled-control callers need not parse a control directory at all.
    if [ "${DASHBOARD_CONTROL_ENABLED:-false}" != "true" ] && [ "$(id -u)" != 0 ] && ! sudo -n true 2>/dev/null; then
        warn "Not installing the host runner the dashboard's log export needs: it needs root and passwordless sudo is not available. Re-run './pithead apply' with sudo access to enable the export."
        return 0
    fi
    control_dir_p=$(cd "$CONTROL_DIR" 2>/dev/null && pwd -P) || control_dir_p="$CONTROL_DIR"
    # Already installed for this checkout — keep the routine apply sudo-free. (-F: both paths
    # are literals — versioned dirs carry dots (pithead-v1.9.3), and the glob star must not
    # read as a regex repeat.)
    #
    # The engine pin is part of the skip condition, not just the template (#2059). A unit written
    # before that pin existed matches on its glob and ExecStart alone, so a template-only fix would
    # be silently inert on every box already provisioned — including the one the defect was measured
    # on. Falling through costs one sudo write, once, and then converges.
    if grep -qsF "PathExistsGlob=$control_dir_p/requests/*.json" "$unit_dir/pithead-control.path" &&
        grep -qsF "ExecStart=$pwd_p/pithead control-run-pending" "$unit_dir/pithead-control.service" &&
        grep -qsF "Environment=PITHEAD_ENGINE=$engine" "$unit_dir/pithead-control.service" &&
        grep -qsF "StartLimitIntervalSec=0" "$unit_dir/pithead-control.service"; then
        return 0
    fi
    # The grep above is an idempotence skip, not an ownership check. The removal branch got its
    # ownership guard when a disable-apply deleted the live stack's units; the install branch had
    # none, so any sibling checkout's apply/up (e2e harness, bundle-smoke tmp dir, disposable
    # install) silently repointed the box-global units at itself — the exact mechanism behind the
    # production control-channel stranding. A unit naming a DIFFERENT install that still exists on
    # disk is someone's live runner: refuse. A unit whose directory is gone is adoptable (the
    # failed-upgrade repair), our own unit converges (the post-restore proof depends on it), and an
    # unparseable ExecStart is left alone, fail-safe, like the removal branch. Deliberate takeover
    # has two spellings: the upgrade callsite passes the `steal` argument (after a successful
    # upgrade the units MUST repoint here — the old versioned dir still exists as the rollback, so
    # without the escape every one-click upgrade would refuse and strand the control channel), and
    # PITHEAD_STEAL_CONTROL_UNITS=1 is the operator's escape (manual migration, repair).
    if [ -e "$unit_dir/pithead-control.service" ] && [ "${1:-}" != "steal" ] &&
        [ "${PITHEAD_STEAL_CONTROL_UNITS:-0}" != "1" ]; then
        local install_owner
        install_owner=$(control_units_owner_dir)
        if [ -z "$install_owner" ]; then
            warn "Not installing the dashboard control runner: $unit_dir/pithead-control.service exists but its ExecStart is not one this tool wrote. Inspect it, or re-run with PITHEAD_STEAL_CONTROL_UNITS=1 to overwrite it; until a runner watches this install, dashboard config changes are not applied."
            return 0
        fi
        if [ "$install_owner" != "$(pwd -P)" ] && [ -d "$install_owner" ]; then
            warn "Not installing the dashboard control runner: the box-global units belong to the install at $install_owner. Run this from that checkout, or re-run with PITHEAD_STEAL_CONTROL_UNITS=1 to take the units over; until a runner watches this install, dashboard config changes are not applied."
            return 0
        fi
    fi
    # A fresh install has nothing running to drain and takes no lock (every appliance boot's
    # `pithead render` comes through here). A re-provision (drifted unit, adoption, steal) does:
    # stop the trigger BEFORE the rewrite below so no new claim can start, then wait for one
    # already in flight to finish and write its result (#2363) — same ordering as the removal
    # branch above, under the same mutation window (released after enable below).
    local drained=0
    if [ -e "$unit_dir/pithead-control.path" ] || [ -e "$unit_dir/pithead-control.service" ]; then
        mutation_lock_acquire apply
        drained=1
        sudo systemctl stop pithead-control.path >/dev/null 2>&1 || true
        control_runner_wait_idle
    fi
    log "Installing the dashboard control runner (systemd path unit)..."
    sudo tee "$unit_dir/pithead-control.service" >/dev/null <<EOF
[Unit]
Description=pithead dashboard control runner (#33)
# A recovered setup fault (or any other momentary "stack isn't fully set up yet" read) makes
# control-run-pending exit 1, and every request queued in the meantime fires the .path trigger
# again — several failures inside systemd's default 10s/5-start window. Once that default limit
# trips, the unit goes start-limit-hit and NOTHING re-arms it: not a new request landing in the
# spool, not the stack finishing setup — only a reboot, which resets systemd's own counters
# (#2219). Disabling the limit here removes the one place a transient failure could ever wedge
# the control channel; Restart=on-failure below is what actually retries it.
StartLimitIntervalSec=0

[Service]
Type=oneshot
User=root
WorkingDirectory=$pwd_p
# Retries a transient "not fully set up yet" (or any other one-off failure) without waiting for
# a new request to land — the request already queued is what needs the retry (#2219). 15s: a
# genuinely-stuck box (setup never completes) retries forever at this pace rather than fast-spinning
# — negligible cost either way for a sub-second oneshot — while staying well inside a dashboard
# operator's patience for one apply to land.
Restart=on-failure
RestartSec=15
# Pin the engine (#2059). A systemd unit does NOT read /etc/environment — that is PAM, for login
# shells — so the appliance image's own PITHEAD_ENGINE pin never reaches a unit, which is why
# pithead-boot, pithead-firstboot and pithead-setup-again each set it explicitly. This unit is
# rendered here rather than shipped in os/overlay/, and it was the one that did not.
#
# Without it container_engine() falls through to probing, and the probe prefers docker — which
# EXISTS on the appliance, as podman-docker ships /usr/bin/docker as a shim onto podman. So every
# dashboard-driven apply took the DOCKER branch on a podman/netavark box: it deleted the live
# inet pithead_egress table and reinstalled the rules into DOCKER-USER, a chain netavark never
# jumps to, leaving clearnet egress fail-open with the boot log reporting it enforced. That is
# #855's failure mode arriving through the one path #855 did not cover.
#
# DETECTED, never hardcoded to podman: the same renderer runs on the DIY channel, where docker is
# the correct answer. What the unit inherits is whatever the install itself was provisioned with.
Environment=PITHEAD_ENGINE=$engine
ExecStart=$pwd_p/pithead control-run-pending
EOF
    sudo tee "$unit_dir/pithead-control.path" >/dev/null <<EOF
[Unit]
Description=Watch the pithead control spool for dashboard requests (#33)

[Path]
PathExistsGlob=$control_dir_p/requests/*.json

[Install]
WantedBy=multi-user.target
EOF
    sudo systemctl daemon-reload
    sudo systemctl "${enable_args[@]}" pithead-control.path >/dev/null 2>&1 ||
        warn "Could not enable pithead-control.path — dashboard config changes will not be applied until it is enabled."
    [ "$drained" -eq 0 ] || mutation_lock_release
}
