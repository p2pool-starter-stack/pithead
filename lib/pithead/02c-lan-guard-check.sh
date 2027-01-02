lan_guard_transition_ports() {
    local kp p ports=()
    for p in $(lan_guard_watched_ports); do ports+=("$p"); done
    for kp in $LAN_GUARD_BINDS; do
        p=${kp#*:}
        case "$(env_get_file "$1" "${kp%%:*}")" in
        '' | 127.0.0.1) ;;
        *) [[ " ${ports[*]} " == *" $p "* ]] || ports+=("$p") ;;
        esac
    done
    printf '%s\n' "${ports[@]}"
}

lan_guard_arm_transition() {
    local p rc=0 containers networks ports=()
    for p in $(lan_guard_transition_ports "$1"); do ports+=("$p"); done
    [ "${#ports[@]}" -gt 0 ] || return 0
    apply_lan_guard "${ports[@]}"
    lan_guard_enforced "${ports[@]}" || rc=$?
    if [ "$rc" = 4 ]; then
        # Only the first network creation can supply a missing FORWARD jump. A stopped
        # container or an existing network could still start with the port exposed.
        if containers=$(docker ps -a --filter label=com.docker.compose.project=pithead --format '{{.Names}}' 2>/dev/null) &&
            networks=$(docker network ls --format '{{.Name}}' 2>/dev/null); then
            [ -n "$containers" ] || grep -qxF mining_net <<<"$networks" || return 0
        fi
    fi
    if [ "$rc" -ne 0 ] || ! lan_guard_marker_current; then
        if [ "$rc" -ne 0 ]; then
            warn "lan-guard:transition-not-armed — $(lan_guard_reason "$rc")."
        else
            warn "lan-guard:transition-not-armed — the boot marker does not match this boot."
        fi
        lan_guard_unmark || warn "lan-guard:marker-kept — could not delete $LAN_GUARD_MARKER."
        lan_guard_check_now || true
        return 1
    fi
}

# The rule is installed and this boot's marker is current for every watched port.
lan_guard_holds() {
    local p ports=()
    for p in $(lan_guard_watched_ports); do ports+=("$p"); done
    [ "${#ports[@]}" -eq 0 ] || { lan_guard_enforced "${ports[@]}" && lan_guard_marker_current; }
}

LAN_GUARD_CRASH_LIMIT=3
LAN_GUARD_CRASH_WINDOW=1800
lan_guard_record() {
    local tmp
    mkdir -p "${1%/*}" || return 1
    tmp=$(mktemp "$1.XXXXXX") || return 1
    if ! printf '%s\n' "$2" >"$tmp" || ! chmod 644 "$tmp" || ! mv -f "$tmp" "$1"; then
        rm -f "$tmp"
        return 1
    fi
}
lan_guard_forget() { rm -f "$@" 2>/dev/null || sudo -n rm -f "$@" 2>/dev/null; }
lan_guard_node_record() { printf '%s/%s-%s' "${LAN_GUARD_MARKER%/*}" "$1" "$2"; }
lan_guard_forget_crashes() { lan_guard_forget "${LAN_GUARD_MARKER%/*}"/crashed-* || true; }
lan_guard_stop_identity() { docker inspect -f '{{.Id}} {{.State.FinishedAt}}' "$1" 2>/dev/null; }

lan_guard_note_stop() {
    local identity
    identity=$(lan_guard_stop_identity "$1") && lan_guard_record "$(lan_guard_node_record stopped "$1")" "$identity"
}

lan_guard_stopped_it() {
    local f recorded
    f=$(lan_guard_node_record stopped "$1")
    [ -f "$f" ] && read -r recorded <"$f" && [ "$recorded" = "$(lan_guard_stop_identity "$1")" ]
}

lan_guard_start_node() {
    if docker start "$1" >/dev/null 2>&1; then
        log "lan-guard:node-restarted — $1 $2 and was started again; the LAN-only source rule is in place."
    else
        warn "lan-guard:node-restart-failed — $1 $2 and could not be started."
        return 1
    fi
}

lan_guard_restart_crashed() {
    local f id was="" tries=0
    f=$(lan_guard_node_record crashed "$1")
    id=$(docker inspect -f '{{.Id}}' "$1" 2>/dev/null) || id=""
    [ ! -f "$f" ] || read -r was tries _ <"$f" || true
    [[ "$was" == "$id" && "$tries" =~ ^[0-9]+$ ]] || tries=0
    if [ "$tries" -ge "$LAN_GUARD_CRASH_LIMIT" ]; then
        warn "lan-guard:node-crash-loop — $1 exited with code $2 after $tries restarts in a row, so it is left down. Fix the cause and run './pithead up'."
        return 0
    fi
    lan_guard_record "$f" "$id $((tries + 1)) $(date +%s)" || true
    lan_guard_start_node "$1" "exited with code $2" || true
}

lan_guard_forget_running() {
    local f at
    for f in "${LAN_GUARD_MARKER%/*}"/crashed-*; do
        [ -f "$f" ] || continue
        read -r _ _ at <"$f" || true
        [[ "$at" =~ ^[0-9]+$ ]] || at=0
        [ "$(($(date +%s) - at))" -ge "$LAN_GUARD_CRASH_WINDOW" ] || continue
        [ "$(docker inspect -f '{{.State.Running}}' "${f##*/crashed-}" 2>/dev/null)" != true ] || lan_guard_forget "$f" || true
    done
}

lan_guard_recover_nodes() {
    local p c name code seen=" "
    lan_guard_forget_running
    for p in $(lan_guard_watched_ports); do
        c=$(lan_guard_container "$p")
        [[ "$seen" == *" $c "* ]] && continue
        seen+="$c "
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            if lan_guard_stopped_it "$name"; then
                ! lan_guard_start_node "$name" "was stopped by the LAN guard" ||
                    lan_guard_forget "$(lan_guard_node_record stopped "$name")" || true
                continue
            fi
            code=$(docker inspect -f '{{.State.ExitCode}}' "$name" 2>/dev/null) || continue
            case "$code" in '' | 0 | 143 | *[!0-9]*) continue ;; esac
            lan_guard_restart_crashed "$name" "$code"
        done < <(docker ps -a --filter label=com.docker.compose.project=pithead --filter "label=com.docker.compose.service=$c" --filter status=exited --format '{{.Names}}' 2>/dev/null)
    done
}

lan_guard_check() {
    local rc
    if command -v flock >/dev/null 2>&1 && { exec 8>>"$(mutation_lock_path)"; } 2>/dev/null && flock -n 8; then
        lan_guard_check_now
        rc=$?
        [ "$rc" = 0 ] && lan_guard_recover_nodes
        exec 8>&-
        return "$rc"
    fi
    exec 8>&-
    for _ in 1 2 3; do
        lan_guard_holds && return 0
        sleep "${LAN_GUARD_SETTLE:-2}"
    done
    lan_guard_check_now
}

lan_guard_check_now() {
    local p c name seen=" " names published rc=0
    local ports=() fixed_ports=()
    for p in $(lan_guard_watched_ports); do ports+=("$p"); done
    [ "${#ports[@]}" -gt 0 ] || return 0
    if lan_guard_enforced "${ports[@]}" && lan_guard_marker_current; then return 0; fi
    lan_guard_unmark || {
        warn "lan-guard:marker-kept — could not delete $LAN_GUARD_MARKER."
        rc=1
    }
    for p in "${ports[@]}"; do
        c=$(lan_guard_container "$p")
        names=$(docker ps --filter label=com.docker.compose.project=pithead --filter "label=com.docker.compose.service=$c" --format '{{.Names}}') || {
            names="$c"
            rc=1
        }
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            [[ "$seen" == *" $name "* ]] && continue
            if published=$(docker port "$name" "$p/tcp" 2>/dev/null); then
                [ -n "$published" ] || continue
                grep -qv '^127\.0\.0\.1:' <<<"$published" || continue
            fi
            seen+="$name "
            if lan_guard_enforced "${ports[@]}" && lan_guard_marker_current; then return 0; fi
            if docker stop "$name" >/dev/null; then
                lan_guard_note_stop "$name" || warn "lan-guard:stop-unrecorded — $name was stopped but the stop could not be recorded, so run './pithead up' once the firewall is fixed."
            else
                rc=1
            fi
        done <<<"$names"
    done
    for c in monerod tari; do
        names=$(docker ps --filter label=com.docker.compose.project=pithead --filter "label=com.docker.compose.service=$c" --format '{{.Names}}') || rc=1
        for name in $seen; do grep -qxF "$name" <<<"$names" && rc=1; done
    done
    if [ "$rc" -ne 0 ]; then
        for p in $LAN_GUARD_BINDS; do fixed_ports+=("${p#*:}"); done
        apply_lan_guard "${fixed_ports[@]}" || true
        lan_guard_unmark || warn "lan-guard:marker-kept — could not delete $LAN_GUARD_MARKER."
    fi
    warn "lan-guard:rule-or-marker-lost — LAN-publishing nodes were stopped or a stop could not be verified. Run './pithead up' after fixing the firewall."
    [ "$rc" = 0 ] || return "$rc"
    return 1
}

lan_guard_stopped_bind() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = false ] || return 1
    docker inspect -f "{{range (index .HostConfig.PortBindings \"$2/tcp\")}}{{if .HostIp}}{{.HostIp}}{{else}}0.0.0.0{{end}}:{{.HostPort}}{{println}}{{end}}" "$1" 2>/dev/null
}
