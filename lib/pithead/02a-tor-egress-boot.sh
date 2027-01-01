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
        shown=${owner//[[:cntrl:]]/?}
        shown=${shown//\\/\\\\}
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
ExecStart=-$ipt -N DOCKER-USER -w 5
EOF
    [ -n "$owner" ] && printf '# pithead-owner=%s\n' "$owner"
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
        if [ -n "${chain:-}" ]; then
            if [ "$(env_get PITHEAD_PROFILE 2>/dev/null)" = performance ]; then
                marker="$(tor_egress_choice_marker)/$chain"
                chain=
            else
                marker="$(clearnet_state_dir)/$chain.synced"
            fi
        fi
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
        audit_cmd='printf "%s\n"'
        while IFS= read -r audit_line; do
            audit_line="${audit_line//\\/\\\\}"
            audit_line="${audit_line//\"/\\\"}"
            audit_cmd+=" \"$audit_line\""
        done <<<"$audit_body"
        audit_cmd+=' | nft -f -'
        audit_cmd="${audit_cmd//\\/\\\\}"
        audit_cmd="${audit_cmd//%/%%}"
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
    local ipt want
    if ! ipt=$(system_binary iptables); then
        warn "egress-boot:no-system-iptables — there is no iptables in ${SYSTEM_BIN_DIRS[*]}, so $TOR_EGRESS_BOOT_UNIT is not installed: after a host reboot the containers come back WITHOUT the Tor-only rules until './pithead up' runs."
        return 0
    fi
    want=$(render_tor_egress_boot_unit "$ipt" "$@")
    boot_unit_current "$(control_unit_dir)/$TOR_EGRESS_BOOT_UNIT" "$want" || boot_unit_locked install_tor_egress_boot_unit "$want" ||
        warn "egress-boot:unit-install-failed — could not install $TOR_EGRESS_BOOT_UNIT. The firewall is live now, but a host reboot will bring the containers back WITHOUT it until './pithead up' runs."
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

install_tor_egress_boot_unit() {
    printf '%s\n' "$1" | sudo tee "$(control_unit_dir)/$TOR_EGRESS_BOOT_UNIT" >/dev/null &&
        sudo systemctl daemon-reload && sudo systemctl reenable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1 &&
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
    if ! sudo systemctl disable "$TOR_EGRESS_BOOT_UNIT" >/dev/null 2>&1 ||
        ! clear_systemd_unit_state "$TOR_EGRESS_BOOT_UNIT"; then
        warn "egress-boot:stop-failed — could not disable, stop and clear $TOR_EGRESS_BOOT_UNIT; its unit file stays so a retry can remove it."
        return 1
    fi
    if ! sudo rm -f "$unit_file" || [ -e "$unit_file" ] ||
        ! sudo systemctl daemon-reload >/dev/null 2>&1 ||
        ! removed_systemd_units_absent "$TOR_EGRESS_BOOT_UNIT"; then
        warn "egress-boot:removal-incomplete — $TOR_EGRESS_BOOT_UNIT removal could not be verified."
        return 1
    fi
}
