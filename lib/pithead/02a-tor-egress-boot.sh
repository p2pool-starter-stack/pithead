# --- Tor-only egress across a DIY host reboot (#2460) --------------------------------------------
# DOCKER-USER lives in the kernel, so a reboot empties it, while every container comes back on its
# own (`restart: unless-stopped`) the moment dockerd starts. Nothing ran `pithead up` in between,
# so a DIY host rebooted into a mining stack with no fail-closed egress at all: production ran 17
# days that way, dashboard green. The appliance does not have this gap — pithead-boot runs `up`,
# which installs the firewall before compose — so this is the Docker/DIY path only.
#
# The fix is a oneshot unit ordered Before=docker.service and pulled in by it (WantedBy), so every
# docker start — boot, or socket activation — first puts the tagged rules into DOCKER-USER. Docker
# adopts an existing DOCKER-USER without flushing it and adds the FORWARD jump itself: the same
# mechanism the before-compose install in stack_up already relies on.
#
# The unit carries the rules INLINE, rendered from tor_egress_rules, and never calls this CLI:
# - no checkout path in it, so an upgrade's new versioned dir or a deleted sibling checkout cannot
#   strand it (the control-runner units needed an ownership protocol for exactly that);
# - no `docker` call, which under socket activation would wait on docker.service, which waits on
#   this unit: a boot-time deadlock.
# The rules are box-global (one tag, one chain), so the unit is too: the last apply writes it, as
# the last apply writes the live rules.
TOR_EGRESS_BOOT_UNIT="pithead-egress.service"

render_tor_egress_boot_unit() {
    local ipt="$1" subnet="$2" tor_ip="$3" rule i ip chain marker marker2 cmd qmarker qmarker2 qipt qtag qip
    local audit_body audit_line audit_cmd
    shift 3
    local -a rules
    mapfile -t rules < <(tor_egress_rules "$subnet" "$tor_ip")
    cat <<EOF
[Unit]
Description=pithead Tor-only egress firewall, restored before Docker starts containers
Before=docker.service
# A firewall manager that loads after us could flush what we insert.
After=ufw.service firewalld.service netfilter-persistent.service nftables.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=-$ipt -N DOCKER-USER -w 5
EOF
    for rule in "${rules[@]}"; do
        printf 'ExecStart=-%s -D DOCKER-USER -m comment --comment %s %s -w 5\n' "$ipt" "$TOR_EGRESS_TAG" "$rule"
    done
    for ip in "$@"; do
        printf 'ExecStart=-%s -D DOCKER-USER -m comment --comment %s -s %s -j ACCEPT -w 5\n' "$ipt" "$TOR_EGRESS_TAG" "$ip"
    done
    for ((i = ${#rules[@]} - 1; i >= 0; i--)); do
        printf 'ExecStart=%s -I DOCKER-USER 1 -m comment --comment %s %s -w 5\n' "$ipt" "$TOR_EGRESS_TAG" "${rules[$i]}"
    done
    for ip in "$@"; do
        case "$ip" in
        *.26) chain=monero ;;
        *.27) chain=tari ;;
        *.28) marker="$(tor_egress_choice_marker)/p2pool" ;;
        *.29)
            marker="$(tor_egress_choice_marker)/xvb"
            marker2="$(tor_egress_choice_marker)/donation"
            ;;
        *) return 1 ;;
        esac
        if [ -n "${chain:-}" ]; then marker="$(clearnet_state_dir)/$chain.synced"; fi
        printf -v qmarker '%q' "$marker"
        printf -v qmarker2 '%q' "${marker2:-$marker}"
        printf -v qipt '%q' "$ipt"
        printf -v qtag '%q' "$TOR_EGRESS_TAG"
        printf -v qip '%q' "$ip"
        if [ -n "${chain:-}" ]; then
            cmd="if test ! -e $qmarker && test ! -L $qmarker; then $qipt -I DOCKER-USER 1 -m comment --comment $qtag -s $qip -j ACCEPT -w 5; fi"
        else
            cmd="if { test -d $qmarker && test ! -L $qmarker; } || { test -d $qmarker2 && test ! -L $qmarker2; }; then $qipt -I DOCKER-USER 1 -m comment --comment $qtag -s $qip -j ACCEPT -w 5; fi"
        fi
        printf "ExecStart=/bin/bash -c '%s'\n" "$cmd"
        chain=
        marker2=
    done
    if command -v nft >/dev/null 2>&1 && audit_body=$(render_host_egress_audit_nft appliance); then
        audit_cmd='printf "%%s\n"'
        while IFS= read -r audit_line; do
            audit_line="${audit_line//%/%%}"
            audit_line="${audit_line//\\/\\\\}"
            audit_line="${audit_line//\"/\\\"}"
            audit_cmd+=" \"$audit_line\""
        done <<<"$audit_body"
        audit_cmd+=' | nft -f -'
        printf "ExecStart=-/bin/bash -c '%s'\n" "$audit_cmd"
    fi
    cat <<EOF

[Install]
RequiredBy=docker.service
EOF
}

# Where this host needs the boot unit: a systemd DIY host on Docker. The appliance (podman +
# netavark, its own boot path) and hosts without systemd never get one.
tor_egress_boot_unit_applies() {
    [ "$OS_TYPE" == "Linux" ] || return 1
    command -v systemctl >/dev/null 2>&1 || return 1
    ! is_appliance || return 1
    [ "$(container_engine)" = docker ]
}

SYSTEM_BIN_DIRS=(/usr/sbin /usr/bin /sbin /bin)
system_binary() {
    local d
    for d in "${SYSTEM_BIN_DIRS[@]}"; do
        if [ -f "$d/$1" ] && [ -x "$d/$1" ]; then
            printf '%s' "$d/$1"
            return 0
        fi
    done
    return 1
}

provision_tor_egress_boot_unit() {
    tor_egress_boot_unit_applies || return 0
    local ipt unit_dir want
    if ! ipt=$(system_binary iptables); then
        warn "egress-boot:no-system-iptables — there is no iptables in ${SYSTEM_BIN_DIRS[*]}, so $TOR_EGRESS_BOOT_UNIT is not installed: after a host reboot the containers come back WITHOUT the Tor-only rules until './pithead up' runs."
        return 0
    fi
    unit_dir=$(control_unit_dir)
    want=$(render_tor_egress_boot_unit "$ipt" "$@")
    if [ "$(cat "$unit_dir/$TOR_EGRESS_BOOT_UNIT" 2>/dev/null)" = "$want" ] &&
        systemctl is-enabled "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1; then
        return 0
    fi
    if printf '%s\n' "$want" | sudo tee "$unit_dir/$TOR_EGRESS_BOOT_UNIT" >/dev/null &&
        sudo systemctl daemon-reload && sudo systemctl reenable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1; then
        log "Tor-egress firewall will be restored at boot, before Docker starts the containers ($TOR_EGRESS_BOOT_UNIT)."
    else
        warn "egress-boot:unit-install-failed — could not install $TOR_EGRESS_BOOT_UNIT. The firewall is live now, but a host reboot will bring the containers back WITHOUT it until './pithead up' runs."
    fi
}

systemd_unit_records() {
    local listing
    listing=$(systemctl list-units --all --plain --no-legend "$@" 2>/dev/null) || return 1
    awk 'NF && !($2 == "not-found" && $3 == "inactive" && $4 == "dead")' <<<"$listing"
}

systemd_unit_record_absent() {
    local records
    records=$(systemd_unit_records "$1") && [ -z "$records" ]
}

clear_systemd_unit_state() {
    local state attempt
    if [ "${2:-}" = wait ]; then
        for ((attempt = 0; ; attempt++)); do
            state=$(systemctl show -p ActiveState --value "$1" 2>/dev/null) || return 1
            case "$state" in activating | active | deactivating | reloading) ;; *) break ;; esac
            [ "$attempt" -lt "${PITHEAD_UNIT_SETTLE_TRIES:-360}" ] || return 1
            sleep 0.5
        done
    elif ! sudo systemctl stop "$1" >/dev/null 2>&1; then
        systemd_unit_record_absent "$1" || return 1
    fi
    sudo systemctl reset-failed "$1" >/dev/null 2>&1 || systemd_unit_record_absent "$1"
}

removed_systemd_units_absent() {
    local records
    records=$(systemd_unit_records "$@") || {
        warn "systemd:inventory-unreadable — could not list $* after deleting the unit files."
        return 1
    }
    [ -n "$records" ] || return 0
    warn "systemd:record-remains — systemd still lists a deleted unit: ${records//$'\n'/; }"
    return 1
}

remove_tor_egress_boot_unit() {
    local unit_dir
    unit_dir=$(control_unit_dir)
    [ -e "$unit_dir/$TOR_EGRESS_BOOT_UNIT" ] || return 0
    if ! sudo systemctl disable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1 ||
        ! clear_systemd_unit_state "$TOR_EGRESS_BOOT_UNIT"; then
        warn "egress-boot:stop-failed — could not disable, stop and clear $TOR_EGRESS_BOOT_UNIT; its unit file stays so a retry can remove it."
        return 1
    fi
    if ! sudo rm -f "$unit_dir/$TOR_EGRESS_BOOT_UNIT" ||
        [ -e "$unit_dir/$TOR_EGRESS_BOOT_UNIT" ] ||
        ! sudo systemctl daemon-reload >/dev/null 2>&1 ||
        ! removed_systemd_units_absent "$TOR_EGRESS_BOOT_UNIT"; then
        warn "egress-boot:removal-incomplete — $TOR_EGRESS_BOOT_UNIT removal could not be verified."
        return 1
    fi
}
