# --- The same rule across a DIY host reboot (#2749) ----------------------------------------------
# pithead-lan-guard.service restores rule then marker before docker.service (as 02a). The nodes run
# restart "no"; pithead-lan-hold.service starts them after the guard (Requires=). Docker restarts
# no crash, so the 2-minute pithead-lan.timer check starts a node that exited non-zero (#3290). The appliance needs neither: pithead-boot runs `up` first.
LAN_GUARD_BOOT_UNIT="pithead-lan-guard.service"
LAN_GUARD_HOLD_UNIT="pithead-lan-hold.service"
LAN_GUARD_CHECK_SERVICE="pithead-lan-check.service"
LAN_GUARD_CHECK_TIMER="pithead-lan.timer"

render_lan_guard_check_service() { # <install dir> <engine>
    cat <<EOF
[Unit]
Description=Stop LAN-publishing pithead nodes if their source rule disappears

[Service]
Type=oneshot
User=root
WorkingDirectory=$1
Environment=PITHEAD_ENGINE=$2
ExecStart=$1/pithead lan-guard-check
EOF
}

render_lan_guard_check_timer() {
    cat <<EOF
[Unit]
Description=Check the pithead LAN-only source rule every 2 minutes

[Timer]
OnBootSec=2min
OnUnitActiveSec=2min
AccuracySec=1s
Unit=$LAN_GUARD_CHECK_SERVICE

[Install]
WantedBy=timers.target
EOF
}

provision_lan_guard_check_units() { # [steal]
    [ "$OS_TYPE" = Linux ] && command -v systemctl >/dev/null 2>&1 || return 0
    local unit_dir owner svc timer
    unit_dir=$(control_unit_dir)
    if [ -z "$(lan_guard_watched_ports)" ]; then
        remove_lan_guard_check_units || warn "lan-guard:check-removal-incomplete — $LAN_GUARD_CHECK_TIMER could not be removed."
        return 0
    fi
    if [ -e "$unit_dir/$LAN_GUARD_CHECK_SERVICE" ] && [ "${1:-}" != steal ] &&
        [ "${PITHEAD_STEAL_CONTROL_UNITS:-0}" != 1 ]; then
        owner=$(control_units_owner_dir "$LAN_GUARD_CHECK_SERVICE" lan-guard-check)
        if [ -z "$owner" ] || { [ "$owner" != "$(pwd -P)" ] && [ -d "$owner" ]; }; then
            warn "lan-guard:foreign-check — $LAN_GUARD_CHECK_SERVICE belongs to another install."
            return 1
        fi
    fi
    [[ "$PWD" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
    svc=$(render_lan_guard_check_service "$PWD" "$(container_engine)")
    timer=$(render_lan_guard_check_timer)
    if [ "$(cat "$unit_dir/$LAN_GUARD_CHECK_SERVICE" 2>/dev/null)" = "$svc" ] &&
        [ "$(cat "$unit_dir/$LAN_GUARD_CHECK_TIMER" 2>/dev/null)" = "$timer" ] &&
        systemctl is-active "$LAN_GUARD_CHECK_TIMER" >/dev/null 2>&1; then return 0; fi
    local -a enable_args=(enable --now)
    case "$unit_dir" in /run/*) enable_args=(enable --runtime --now) ;; esac
    if printf '%s\n' "$svc" | sudo tee "$unit_dir/$LAN_GUARD_CHECK_SERVICE" >/dev/null &&
        printf '%s\n' "$timer" | sudo tee "$unit_dir/$LAN_GUARD_CHECK_TIMER" >/dev/null &&
        sudo systemctl daemon-reload && sudo systemctl "${enable_args[@]}" "$LAN_GUARD_CHECK_TIMER" >/dev/null 2>&1; then
        log "The LAN-only source rule is checked every 2 minutes ($LAN_GUARD_CHECK_TIMER)."
    else
        warn "lan-guard:check-install-failed — could not start $LAN_GUARD_CHECK_TIMER."
        return 1
    fi
}

remove_lan_guard_check_units() {
    local unit_dir rc=0
    unit_dir=$(control_unit_dir)
    [ -e "$unit_dir/$LAN_GUARD_CHECK_SERVICE" ] || [ -e "$unit_dir/$LAN_GUARD_CHECK_TIMER" ] || return 0
    if [ -e "$unit_dir/$LAN_GUARD_CHECK_SERVICE" ] &&
        [ "$(control_units_owner_dir "$LAN_GUARD_CHECK_SERVICE" lan-guard-check)" != "$(pwd -P)" ]; then return 0; fi
    sudo systemctl disable --now "$LAN_GUARD_CHECK_TIMER" >/dev/null 2>&1 || [ ! -e "$unit_dir/$LAN_GUARD_CHECK_TIMER" ] || rc=1
    clear_systemd_unit_state "$LAN_GUARD_CHECK_TIMER" || rc=1
    clear_systemd_unit_state "$LAN_GUARD_CHECK_SERVICE" wait || rc=1
    [ "$rc" = 0 ] || return "$rc"
    sudo rm -f "$unit_dir/$LAN_GUARD_CHECK_TIMER" "$unit_dir/$LAN_GUARD_CHECK_SERVICE" || rc=1
    sudo systemctl daemon-reload >/dev/null 2>&1 || rc=1
    [ ! -e "$unit_dir/$LAN_GUARD_CHECK_TIMER" ] && [ ! -e "$unit_dir/$LAN_GUARD_CHECK_SERVICE" ] || rc=1
    removed_systemd_units_absent "$LAN_GUARD_CHECK_TIMER" "$LAN_GUARD_CHECK_SERVICE" || rc=1
    return "$rc"
}

lan_guard_container() { if [ "$1" = 18142 ]; then echo tari; else echo monerod; fi; } # <port> -> its node

render_lan_guard_boot_unit() {
    local ipt="$1" marker="$2" p lg_jump i owner
    owner=$(boot_unit_owner)
    shift 2
    local -a srcs
    read -r -a srcs <<<"$LAN_GUARD_SOURCES"
    cat <<EOF
[Unit]
Description=pithead LAN-only sources on the *_lan_access node ports, restored before containers start
Before=docker.service pithead-egress.service
# After firewall loaders (they could flush our rules); egress inserts its DROP above our jumps.
After=ufw.service firewalld.service netfilter-persistent.service nftables.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=-$ipt -N DOCKER-USER
ExecStart=-$ipt -N $LAN_GUARD_CHAIN
ExecStart=$ipt -F $LAN_GUARD_CHAIN
ExecStart=$ipt -A $LAN_GUARD_CHAIN -j DROP
EOF
    [ -n "$owner" ] && printf '# pithead-owner=%s\n' "$owner"
    for ((i = ${#srcs[@]} - 1; i >= 0; i--)); do
        printf 'ExecStart=%s -I %s 1 -s %s -j RETURN\n' "$ipt" "$LAN_GUARD_CHAIN" "${srcs[$i]}"
    done
    for p in "$@"; do
        lg_jump="-p tcp -m tcp --dport $p -m conntrack --ctstate NEW -m comment --comment $LAN_GUARD_TAG -j $LAN_GUARD_CHAIN"
        printf 'ExecStart=-%s -D DOCKER-USER %s\n' "$ipt" "$lg_jump"
        printf 'ExecStart=%s -I DOCKER-USER 1 %s\n' "$ipt" "$lg_jump"
    done
    # Last, so the nodes' marker is written only once every rule above is in: the current boot id.
    printf 'ExecStartPost=/bin/sh -c "mkdir -p %s && rm -f %s && cat %s > %s"\n' "${marker%/*}" "$marker" "$BOOT_ID_FILE" "$marker"
    cat <<EOF

[Install]
WantedBy=docker.service
EOF
}

render_lan_guard_hold_unit() {
    local docker="$1" ipt="$2" p c containers=() owner
    owner=$(boot_unit_owner)
    shift 2
    for p in "$@"; do
        c=$(lan_guard_container "$p")
        [[ " ${containers[*]} " == *" $c "* ]] || containers+=("$c")
    done
    cat <<EOF
[Unit]
Description=pithead starts the *_lan_access node containers only once their LAN-only source rule is in place
Requires=$LAN_GUARD_BOOT_UNIT docker.service
After=$LAN_GUARD_BOOT_UNIT docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
EOF
    [ -n "$owner" ] && printf '# pithead-owner=%s\n' "$owner"
    printf 'ExecStartPre=%s -C %s -j DROP\n' "$ipt" "$LAN_GUARD_CHAIN"
    for p in "$@"; do
        printf 'ExecStartPre=%s -C DOCKER-USER -p tcp -m tcp --dport %s -m conntrack --ctstate NEW -m comment --comment %s -j %s\n' \
            "$ipt" "$p" "$LAN_GUARD_TAG" "$LAN_GUARD_CHAIN"
    done
    for c in "${containers[@]}"; do printf 'ExecStart=-%s start %s\n' "$docker" "$c"; done
    cat <<EOF

[Install]
WantedBy=multi-user.target docker.service
EOF
}

start_lan_guard_hold() {
    tor_egress_boot_unit_applies && [ -e "$(control_unit_dir)/$LAN_GUARD_HOLD_UNIT" ] && lan_guard_marker_current || return 0
    sudo systemctl start "$LAN_GUARD_HOLD_UNIT" >/dev/null 2>&1 ||
        warn "lan-guard:hold-start-failed — could not start $LAN_GUARD_HOLD_UNIT; a Docker restart will not bring the nodes back until it runs."
}

install_lan_guard_units() {
    install_lan_guard_unit "$1" "$LAN_GUARD_BOOT_UNIT" "$2" && install_lan_guard_unit "$1" "$LAN_GUARD_HOLD_UNIT" "$3"
}

install_lan_guard_unit() {
    boot_unit_current "$1/$2" "$3" && return 0
    printf '%s\n' "$3" | sudo tee "$1/$2" >/dev/null &&
        sudo systemctl daemon-reload && sudo systemctl enable "$2" >/dev/null 2>&1
}

provision_lan_guard_boot_unit() {
    tor_egress_boot_unit_applies || return 0
    local ipt docker unit_dir guard hold p c containers=()
    ipt=$(system_binary iptables) || return 1
    docker=$(command -v docker) || return 1
    unit_dir=$(control_unit_dir)
    for p in "$@"; do
        c=$(lan_guard_container "$p")
        [[ " ${containers[*]} " == *" $c "* ]] || containers+=("$c")
    done
    [[ "$PWD" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
    guard=$(render_lan_guard_boot_unit "$ipt" "$PWD/$LAN_GUARD_MARKER" "$@")
    hold=$(render_lan_guard_hold_unit "$docker" "$ipt" "$@")
    { boot_unit_current "$unit_dir/$LAN_GUARD_BOOT_UNIT" "$guard" && boot_unit_current "$unit_dir/$LAN_GUARD_HOLD_UNIT" "$hold"; } ||
        boot_unit_locked install_lan_guard_units "$unit_dir" "$guard" "$hold" || return 1
    systemctl is-active --quiet "$LAN_GUARD_BOOT_UNIT" || sudo systemctl start "$LAN_GUARD_BOOT_UNIT" >/dev/null 2>&1 || return 1
    for c in "${containers[@]}"; do
        if [ "$c" = tari ]; then export TARI_RESTART=no; else export MONERO_RESTART=no; fi
    done
    log "At boot, ${containers[*]} start only once the LAN-only source rule is back ($LAN_GUARD_HOLD_UNIT); Docker does not restart them; after a crash $LAN_GUARD_CHECK_TIMER does, within 2 minutes, while the rule is live."
}

remove_lan_guard_boot_unit() {
    local unit_dir
    unit_dir=$(control_unit_dir)
    if [ -e "$unit_dir/$LAN_GUARD_HOLD_UNIT" ] || [ -e "$unit_dir/$LAN_GUARD_BOOT_UNIT" ]; then
        boot_unit_locked delete_lan_guard_boot_units
    else
        lan_guard_wants_clear "$LAN_GUARD_HOLD_UNIT" "$LAN_GUARD_BOOT_UNIT"
    fi
}

lan_guard_wants_clear() {
    local wants unit unit_dir
    command -v systemctl >/dev/null 2>&1 || return 0
    unit_dir=$(control_unit_dir)
    wants=$(systemctl show -p Wants --value docker.service multi-user.target 2>/dev/null) || return 1
    for unit in "$@"; do
        case " ${wants//$'\n'/ } " in *" $unit "*) [ -e "$unit_dir/$unit" ] || return 1 ;; esac
    done
}

delete_lan_guard_boot_units() {
    local unit_dir lg_unit lg_kept lg_gone=() lg_removed=0 rc=0
    unit_dir=$(control_unit_dir)
    for lg_unit in "$LAN_GUARD_HOLD_UNIT" "$LAN_GUARD_BOOT_UNIT"; do
        if [ -e "$unit_dir/$lg_unit" ]; then
            lg_kept=0
            boot_unit_kept "$unit_dir/$lg_unit" || lg_kept=$?
            [ "$lg_kept" != 2 ] || rc=1
            [ "$lg_kept" = 1 ] || continue
            if ! sudo systemctl disable "$lg_unit" >/dev/null 2>&1 ||
                ! clear_systemd_unit_state "$lg_unit"; then
                rc=1
                continue
            fi
            sudo rm -f "$unit_dir/$lg_unit" || rc=1
            [ ! -e "$unit_dir/$lg_unit" ] || rc=1
            lg_removed=1
        fi
        lg_gone+=("$lg_unit")
    done
    [ "${#lg_gone[@]}" != 0 ] || return "$rc"
    if [ "$lg_removed" != 0 ]; then
        sudo systemctl daemon-reload >/dev/null 2>&1 || rc=1
        removed_systemd_units_absent "${lg_gone[@]}" || rc=1
    fi
    lan_guard_wants_clear "${lg_gone[@]}" || rc=1
    return "$rc"
}

# Egress check only reports dashboard status; a LAN check failure blocks apply.
provision_firewall_check_units() {
    provision_egress_check_units || true
    provision_lan_guard_check_units
}
