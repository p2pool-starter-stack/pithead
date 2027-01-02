tor_recovery_bootstrap_persistent() {
    local first second
    first=$(tor_recovery_bootstrap_sample) || return 1
    sleep 180
    second=$(tor_recovery_bootstrap_sample) || return 1
    [ "$first" = "$second" ] || return 1
    second=${second##*bootstrap}
    printf '%s\n' "${second%-no-circuit}"
}

tor_recovery_circuit_status() {
    timeout 10 docker exec tor /usr/local/bin/tor-control-signal.sh STATUS 2>/dev/null
}

tor_recovery_circuits_wedged() {
    local status i seen=
    for i in 1 2; do
        status=$(tor_recovery_circuit_status) || return 1
        [[ "$status" =~ ^circuit-established=([01])\ pending=([0-9]{1,6})(\ built=[0-9,]*)?$ ]] || return 1
        [ "${BASH_REMATCH[1]}" = 0 ] || [ "${BASH_REMATCH[2]}" -ge "$TOR_RECOVERY_PENDING_LIMIT" ] || return 1
        seen+="${seen:+ then }circuit-established ${BASH_REMATCH[1]} pending ${BASH_REMATCH[2]}"
        [ "$i" = 2 ] || sleep 60
    done
    printf '%s\n' "$seen"
}

TOR_RECOVERY_CACHE_FILES="cached-microdesc-consensus cached-microdescs cached-microdescs.new cached-certs"
TOR_RECOVERY_CACHE_BACKUPS_KEPT=2
TOR_RECOVERY_CONSENSUS_STALE_SEC=43200

tor_recovery_consensus_age() {
    local file="$1/cached-microdesc-consensus" mtime
    sudo test -f "$file" && sudo test ! -L "$file" || return 1
    mtime=$(sudo stat -c %Y -- "$file") || return 1
    [[ "$mtime" =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "$(($(date +%s) - mtime))"
}

tor_recovery_record() {
    local value=0
    if [ -e "$1" ] || [ -L "$1" ]; then
        [ -f "$1" ] && [ ! -L "$1" ] || return 1
        value=
        read -r value <"$1" || [ -n "$value" ] || return 1
    fi
    [[ "$value" =~ ^[0-9]{1,12}$ ]] || return 1
    printf '%s\n' "$((10#$value))"
}

tor_recovery_cooldown_left() {
    local last left
    last=$(tor_recovery_record "$1/tor-recovery-at") || last=0
    left=$((last + TOR_RECOVERY_COOLDOWN_SEC - $(date +%s)))
    [ "$left" -gt 0 ] || left=0
    [ "$left" -le "$TOR_RECOVERY_COOLDOWN_SEC" ] || left=$TOR_RECOVERY_COOLDOWN_SEC
    printf '%s\n' "$left"
}

tor_recovery_backup_state() {
    if [ "$3" != saturated ] && ! sudo test -e "$1" && ! sudo test -L "$1"; then
        return 0
    fi
    sudo test -f "$1" && ! sudo test -L "$1" || return 1
    sudo test ! -e "$2" && sudo test ! -L "$2" || return 1
    [ "$3" != saturated ] || tor_recovery_state_saturated "$1" || return 1
    sudo mv -n -- "$1" "$2" && ! sudo test -e "$1" && sudo test -f "$2"
}

tor_recovery_move_cache() {
    local name made=0
    for name in $TOR_RECOVERY_CACHE_FILES; do
        sudo test -e "$1/$name" || sudo test -L "$1/$name" || continue
        sudo test -f "$1/$name" && sudo test ! -L "$1/$name" || return 1
        [ "$made" = 1 ] || sudo mkdir -- "$2" || return 1
        made=1
        sudo mv -n -- "$1/$name" "$2/$name" && sudo test ! -e "$1/$name" || return 1
    done
    tor_recovery_prune_cache_backups "$1" "${2##*/}"
}

tor_recovery_prune_cache_backups() {
    local old
    sudo find "$1" -mindepth 1 -maxdepth 1 -type d -name 'directory-cache.backup.*' |
        sed 's|.*/||' | grep -xE 'directory-cache\.backup\.[0-9]+' | grep -vxF -- "$2" | sort -t. -k3,3n |
        awk -v kept="$((TOR_RECOVERY_CACHE_BACKUPS_KEPT - 1))" '{ names[NR] = $0 } END { for (i = 1; i <= NR - kept; i++) print names[i] }' |
        while IFS= read -r old; do
            sudo rm -rf -- "${1:?}/$old" || warn "Could not remove old Tor directory-cache backup $old."
        done
    return 0
}

tor_recovery_node_state() {
    local seen
    if seen=$(docker inspect "$1" --format '{{.State.Running}}' 2>/dev/null); then
        printf '%s\n' "$seen"
    elif seen=$(docker ps -a --format '{{.Names}}' 2>/dev/null) && grep -qx tor <<<"$seen" && ! grep -qx "$1" <<<"$seen"; then
        printf 'absent\n'
    else
        return 1
    fi
}

tor_recovery_redial() {
    case "$(tor_recovery_node_state "$1")" in
    false | absent) return 0 ;;
    true) docker compose restart "$1" && return 0 ;;
    *) warn "$2 could not be inspected after Tor started." ;;
    esac
    warn "$2 re-dial failed; restart $1 manually."
    return 1
}

tor_recovery_redial_nodes() {
    local failed=0
    tor_recovery_redial monerod Monero || failed=1
    tor_recovery_redial tari Tari || failed=1
    return "$failed"
}

tor_recovery_peerless_reason() {
    case "${TOR_RECOVERY_PEERLESS:-}" in
    tari)
        [ "$(docker inspect tari --format '{{.State.Running}}' 2>/dev/null)" = true ] || return 1
        printf 'peerless-tari - the dashboard read no peers and the container runs\n'
        ;;
    monerod)
        tor_recovery_info | jq -e '.status == "OK" and .outgoing_connections_count == 0' >/dev/null 2>&1 || return 1
        printf 'peerless-monerod - the host read no outgoing peers\n'
        ;;
    *) return 1 ;;
    esac
}

tor_recovery_reason() {
    local age
    if age=$(tor_recovery_consensus_age "$1") && [ "$age" -gt "$TOR_RECOVERY_CONSENSUS_STALE_SEC" ]; then
        printf 'stale-consensus - cached consensus %s s old\n' "$age"
    elif tor_recovery_peerless_reason; then
        return 0
    elif tor_recovery_state_saturated "$1/state"; then
        printf 'saturated\n'
    else
        tor_recovery_unsaturated_reason
    fi
}

tor_recovery_unsaturated_reason() {
    local reason seen
    if tor_recovery_heal_outage "$(env_get CONTROL_DIR)"; then
        reason="sustained-outage - two failed heal rounds"
    elif seen=$(tor_recovery_circuits_wedged); then
        reason="circuits-pending - $seen in two readings 60 s apart"
    elif seen=$(tor_recovery_bootstrap_persistent); then
        reason="bootstrap-stalled - bootstrap $seen percent with no circuit in two samples 180 s apart"
    else
        return 1
    fi
    tor_recovery_egress_down || return 1
    printf '%s and both clearnet targets failing\n' "$reason"
}
