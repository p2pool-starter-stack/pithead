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
# - no `docker` call, which under socket activation would wait on docker.service, which waits on
#   this unit: a boot-time deadlock.
# The rules are box-global (one tag, one chain), so the unit is too: the last apply writes it, as
# the last apply writes the live rules.
TOR_EGRESS_BOOT_UNIT="pithead-egress.service"

boot_unit_owner() {
    local p
    p=$(pwd -P 2>/dev/null) || return 0
    [[ "$p" != *[$'\n\r']* ]] || return 0
    printf '%s' "$p"
}

resolve_owner_path() {
    local dir="$1" tail=""
    while [ -n "$dir" ] && [ "$dir" != "/" ] && [ ! -d "$dir" ]; do
        tail="/$(basename "$dir")$tail"
        dir=$(dirname "$dir")
    done
    printf '%s' "$( (cd "$dir" 2>/dev/null && pwd -P) || printf '%s' "$dir")$tail"
}

boot_unit_owner_dir() {
    local text owner_dir
    text=$(cat "$1" 2>/dev/null) || text=$(sudo cat "$1" 2>/dev/null) || return 1
    owner_dir=$(LC_ALL=C sed -n '/^# pithead-owner=\//{s/^# pithead-owner=//p;q;}' <<<"$text")
    [ -n "$owner_dir" ] || return 0
    resolve_owner_path "$owner_dir"
}

boot_unit_foreign() {
    local state=present
    [ -n "$2" ] && [ "$2" != "$(pwd -P)" ] || return 1
    [ -d "$2" ] || state=$(sudo sh -c 'if test -d "$1"; then echo present; else echo gone; fi' sh "$2" 2>/dev/null)
    case "$state" in
    present) log "Keeping ${1##*/}: it belongs to another checkout (${2//\\/\\\\}) that still exists. To take it over, run './pithead up' here with the protection on." ;;
    gone) return 1 ;;
    *) return 2 ;;
    esac
}

boot_unit_kept() {
    local owner rc=0
    if owner=$(boot_unit_owner_dir "$1"); then boot_unit_foreign "$1" "$owner" || rc=$?; else rc=2; fi
    [ "$rc" != 2 ] || warn "boot-unit:owner-unknown — could not check which checkout owns ${1##*/}, so it was not removed. Retry with working sudo."
    return "$rc"
}

boot_unit_locked() {
    (
        unit_dir=$(control_unit_dir)
        if [ -d "$unit_dir" ] && command -v flock >/dev/null 2>&1; then
            if ! exec 7<"$unit_dir" || ! flock -w "$PITHEAD_LOCK_TIMEOUT" 7; then
                warn "boot-unit:lock-failed — could not lock $unit_dir against another checkout; its boot units were not changed."
                exit 1
            fi
        fi
        "$@"
    )
}

render_tor_egress_boot_unit() {
    local ipt="$1" subnet="$2" tor_ip="$3" rule i ip chain marker marker2 cmd qmarker qmarker2 qipt qtag qip
    local audit_body audit_line audit_cmd owner
    owner=$(boot_unit_owner)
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
ExecStart=-$ipt -N DOCKER-USER
EOF
    [ -n "$owner" ] && printf '# pithead-owner=%s\n' "$owner"
    for rule in "${rules[@]}"; do
        printf 'ExecStart=-%s -D DOCKER-USER -m comment --comment %s %s\n' "$ipt" "$TOR_EGRESS_TAG" "$rule"
    done
    for ip in "$@"; do
        printf 'ExecStart=-%s -D DOCKER-USER -m comment --comment %s -s %s -j ACCEPT\n' "$ipt" "$TOR_EGRESS_TAG" "$ip"
    done
    for ((i = ${#rules[@]} - 1; i >= 0; i--)); do
        printf 'ExecStart=%s -I DOCKER-USER 1 -m comment --comment %s %s\n' "$ipt" "$TOR_EGRESS_TAG" "${rules[$i]}"
    done
    # Check markers at boot: an old unit must not reopen a completed sync or a disabled choice
    # when its rewrite failed after the live firewall removed that exception.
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
            cmd="if test ! -e $qmarker && test ! -L $qmarker; then $qipt -I DOCKER-USER 1 -m comment --comment $qtag -s $qip -j ACCEPT; fi"
        else
            cmd="if { test -d $qmarker && test ! -L $qmarker; } || { test -d $qmarker2 && test ! -L $qmarker2; }; then $qipt -I DOCKER-USER 1 -m comment --comment $qtag -s $qip -j ACCEPT; fi"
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
WantedBy=docker.service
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

provision_tor_egress_boot_unit() { # <subnet> <tor_ip> [sync-ip ...]
    tor_egress_boot_unit_applies || return 0
    command -v iptables >/dev/null || return 0
    boot_unit_locked install_tor_egress_boot_unit "$@" ||
        warn "egress-boot:unit-install-failed — could not install $TOR_EGRESS_BOOT_UNIT. The firewall is live now, but a host reboot will bring the containers back WITHOUT it until './pithead up' runs."
}

install_tor_egress_boot_unit() {
    local unit_dir want
    unit_dir=$(control_unit_dir)
    want=$(render_tor_egress_boot_unit "$(command -v iptables)" "$@")
    if [ "$(cat "$unit_dir/$TOR_EGRESS_BOOT_UNIT" 2>/dev/null)" = "$want" ] &&
        systemctl is-enabled "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1; then
        return 0
    fi
    printf '%s\n' "$want" | sudo tee "$unit_dir/$TOR_EGRESS_BOOT_UNIT" >/dev/null &&
        sudo systemctl daemon-reload && sudo systemctl enable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1 &&
        log "Tor-egress firewall will be restored at boot, before Docker starts the containers ($TOR_EGRESS_BOOT_UNIT)."
}

remove_tor_egress_boot_unit() { boot_unit_locked delete_tor_egress_boot_unit; }

delete_tor_egress_boot_unit() {
    local unit_dir kept=0
    unit_dir=$(control_unit_dir)
    [ -e "$unit_dir/$TOR_EGRESS_BOOT_UNIT" ] || return 0
    boot_unit_kept "$unit_dir/$TOR_EGRESS_BOOT_UNIT" || kept=$?
    [ "$kept" != 0 ] || return 0
    [ "$kept" = 1 ] || return 1
    sudo systemctl disable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1 || true
    sudo rm -f "$unit_dir/$TOR_EGRESS_BOOT_UNIT" || true
    sudo systemctl daemon-reload >/dev/null 2>&1 || true
}
