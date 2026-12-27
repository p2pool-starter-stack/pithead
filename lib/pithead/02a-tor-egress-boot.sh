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

boot_unit_owner_state() {
    if [ -d "$1" ]; then
        echo present
        return 0
    fi
    sudo sh -c '
        if test -d "$1"; then echo present; exit; fi
        if err=$(LC_ALL=C stat "$1" 2>&1 >/dev/null); then echo gone; exit; fi
        case "$err" in *": No such file or directory" | *": Not a directory") echo gone ;; esac
    ' sh "$1" 2>/dev/null
}

boot_unit_kept() {
    local owner shown
    if owner=$(boot_unit_owner_dir "$1"); then
        [ -n "$owner" ] && [ "$owner" != "$(pwd -P)" ] || return 1
        shown=${owner//\\/\\\\}
        case "$(boot_unit_owner_state "$owner")" in
        present)
            log "Keeping ${1##*/}: it belongs to another checkout ($shown) that still exists. To take it over, run 'PITHEAD_STEAL_CONTROL_UNITS=1 ./pithead up' here with the protection on."
            return 0
            ;;
        gone)
            log "Removing ${1##*/}: the checkout that installed it ($shown) no longer exists."
            return 1
            ;;
        esac
    fi
    warn "boot-unit:owner-unknown — could not check which checkout owns ${1##*/}, so it was not removed. Retry with working sudo."
    return 2
}

boot_unit_current() {
    [ "$(cat "$1" 2>/dev/null)" = "$2" ] && systemctl is-enabled "${1##*/}" >/dev/null 2>&1
}

boot_unit_lock_holder() {
    sudo sh -c 'umask 077; exec flock -w "$1" "$2" sh -c "echo locked; exec cat >/dev/null"' \
        sh "$PITHEAD_LOCK_TIMEOUT" "${PITHEAD_UNIT_DIR:-/run}/pithead-boot-units.lock"
}

boot_unit_locked() {
    if ! command -v flock >/dev/null 2>&1; then
        "$@"
        return
    fi
    (
        rc=0 state="" COPROC=()
        coproc boot_unit_lock_holder 2>/dev/null
        lock_out=${COPROC[0]:-} lock_in=${COPROC[1]:-} lock_pid=${COPROC_PID:-}
        [ -z "$lock_out" ] || read -r state <&"$lock_out" || true
        if [ "$state" != locked ]; then
            warn "boot-unit:lock-failed — could not lock the firewall boot units against another checkout; they were not changed."
            exit 1
        fi
        "$@" || rc=$?
        exec {lock_in}>&-
        wait "$lock_pid" || true
        exit "$rc"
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
    local want
    want=$(render_tor_egress_boot_unit "$(command -v iptables)" "$@")
    boot_unit_current "$(control_unit_dir)/$TOR_EGRESS_BOOT_UNIT" "$want" || boot_unit_locked install_tor_egress_boot_unit "$want" ||
        warn "egress-boot:unit-install-failed — could not install $TOR_EGRESS_BOOT_UNIT. The firewall is live now, but a host reboot will bring the containers back WITHOUT it until './pithead up' runs."
}

install_tor_egress_boot_unit() {
    printf '%s\n' "$1" | sudo tee "$(control_unit_dir)/$TOR_EGRESS_BOOT_UNIT" >/dev/null &&
        sudo systemctl daemon-reload && sudo systemctl enable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1 &&
        log "Tor-egress firewall will be restored at boot, before Docker starts the containers ($TOR_EGRESS_BOOT_UNIT)."
}

remove_tor_egress_boot_unit() {
    [ ! -e "$(control_unit_dir)/$TOR_EGRESS_BOOT_UNIT" ] || boot_unit_locked delete_tor_egress_boot_unit
}

delete_tor_egress_boot_unit() {
    local unit_file kept=0
    unit_file="$(control_unit_dir)/$TOR_EGRESS_BOOT_UNIT"
    [ -e "$unit_file" ] || return 0
    boot_unit_kept "$unit_file" || kept=$?
    [ "$kept" != 0 ] || return 0
    [ "$kept" = 1 ] || return 1
    sudo systemctl disable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1 || true
    if ! sudo rm -f "$unit_file" || [ -e "$unit_file" ]; then
        warn "egress-boot:unit-left — could not delete $TOR_EGRESS_BOOT_UNIT."
        return 1
    fi
    sudo systemctl daemon-reload >/dev/null 2>&1 || true
}
