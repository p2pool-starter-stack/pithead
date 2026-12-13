TOR_RECOVERY_COOLDOWN_SEC=21600
TOR_RECOVERY_PENDING_LIMIT=64

# monerod's get_info with the REAL outgoing count (#2921). The published RPC is restricted and answers 0
# for the connection counts, so the count is taken from the in-container helper (which reads the admin
# listener on the container's loopback, with the login from the container's environment) and replaces
# the redacted field. When the helper gives no reading the field is null: neither the "0 outgoing" of the
# signature nor the "> 0" of the verification is then true, so an unavailable count never reads as either.
tor_recovery_info() {
    local user pass url body peers out
    user=$(env_get MONERO_NODE_USERNAME) || return 1
    pass=$(env_get MONERO_NODE_PASSWORD) || return 1
    url=$(env_get MONERO_RPC_URL) || return 1
    [ -n "$url" ] || url=http://127.0.0.1:18081
    if [ -n "$user" ]; then
        body=$(printf 'user = %s\n' "$(printf '%s:%s' "$user" "$pass" | jq -Rs .)" |
            curl -fsS --max-time 8 --max-filesize 65536 --digest --config - "$url/get_info") || return 1
    else
        body=$(curl -fsS --max-time 8 --max-filesize 65536 "$url/get_info") || return 1
    fi
    peers=$(docker exec monerod /usr/local/bin/monerod-peers.sh 2>/dev/null) || peers=
    out=$(printf '%s' "$peers" | jq -c 'if (.outgoing | type) == "number" and .outgoing >= 0 then .outgoing else null end' 2>/dev/null) || out=null
    [ -n "$out" ] || out=null
    printf '%s' "$body" | jq -c --argjson out "$out" '.outgoing_connections_count = $out'
}

tor_recovery_state_saturated() { # <state file>
    local state="$1"
    sudo test -f "$state" && sudo test ! -L "$state" || return 1
    sudo grep -qx 'CircuitBuildAbandonedCount 1000' "$state" || return 1
    sudo grep -qx 'TotalBuildTimes 1000' "$state" || return 1
    ! sudo grep -q '^CircuitBuildTimeBin ' "$state" || return 1
}

control_tor_history() ( # <control-dir> <id> <actor> <outage> <observed-at>
    local cdir="$1" id="$2" actor="$3" dir saturated=false record="$1/results/tor-heal-outage.json" old='{}' next now status est='' pend='' built='@' age=''
    PITHEAD_LOCK_TIMEOUT=0 mutation_lock_acquire tor-history || return 1
    [ "${_PITHEAD_LOCK_OWNED:-0}" = 1 ] || return 1
    now=$(date +%s)
    [ ! -L "$record" ] || return 1
    if [ -f "$record" ]; then old=$(cat "$record") || return 1; fi
    # Keep a recovery tombstone: a delayed request cannot resurrect a recovered outage.
    next=$(printf '%s' "$old" | jq -ce --arg outage "$4" --argjson at "$5" --argjson now "$now" '
        if $at > $now + 60 or $at < $now - 300 then error("stale observation")
        elif $at < (.observed_at // 0) or ($at == (.observed_at // 0) and $outage != "") then .
        elif $outage == "" then {outage:"",first:0,last:0,rounds:0,observed_at:$at}
        elif .outage != $outage then {outage:$outage,first:$now,last:$now,rounds:1,observed_at:$at}
        elif $now - .last >= 900 then .first=.last | .last=$now | .rounds=2 | .observed_at=$at
        else .observed_at=$at end') || return 1
    control_write_result "$cdir/results" tor-heal-outage "$next" || return 1
    if ! dir=$(tor_recovery_mount 2>/dev/null); then
        control_write_result "$cdir/results" "$id" "$(jq -n '{status:"failed",error:"Tor data mount is ambiguous",ts:(now|floor)}')"
        control_audit "$cdir/audit/control.log" "$id" "$actor" tor-history failed
        return 0
    fi
    tor_recovery_state_saturated "$dir/state" && saturated=true
    age=$(tor_recovery_consensus_age "$dir") || age=
    status=$(tor_recovery_circuit_status) || status=
    if [[ "$status" =~ ^circuit-established=([01])\ pending=([0-9]+)(\ built=([0-9,]*))?$ ]]; then
        est=${BASH_REMATCH[1]} pend=${BASH_REMATCH[2]}
        if [ "${status#* built=}" = "$status" ]; then built='@'; else built=${status#* built=}; fi
    fi
    control_write_result "$cdir/results" "$id" "$(jq -n --argjson s "$saturated" --arg est "$est" --arg pend "$pend" --arg built "$built" --arg age "$age" --argjson stale_after "$TOR_RECOVERY_CONSENSUS_STALE_SEC" '{status:"applied",action:"tor-history",saturated:$s,consensus_age_sec:(if $age == "" then null else ($age | tonumber) end),consensus_stale:(if $age == "" then false else ($age | tonumber) > $stale_after end),circuit_established:(if $est == "" then null else $est == "1" end),pending_circuits:(if $pend == "" then null else ($pend | tonumber) end),built_circuits:(if $built == "@" then null else ($built | split(",") | map(select(. != "") | tonumber)) end),ts:(now|floor)}')"
    if [ -n "$4" ] || [ "$saturated" = true ] || { [ -n "$age" ] && [ "$age" -gt "$TOR_RECOVERY_CONSENSUS_STALE_SEC" ]; }; then
        control_audit "$cdir/audit/control.log" "$id" "$actor" tor-history applied
    fi
)

control_tor_history_refusal() {
    local state=failed error="history observation unavailable"
    [ "$4" != "${PITHEAD_EX_LOCK_TIMEOUT:-75}" ] || { state=lock_refused error="host mutation lock held"; }
    control_write_result "$1/results" "$2" "$(jq -n --arg s "$state" --arg e "$error" '{status:$s,error:$e,ts:(now|floor)}')"
    control_audit "$1/audit/control.log" "$2" "$3" tor-history "$state"
}

tor_recovery_heal_outage() { # <control dir>; read-only
    local record="$1/results/tor-heal-outage.json"
    [ -f "$record" ] && [ ! -L "$record" ] || return 1
    jq -e --argjson now "$(date +%s)" '
        (.outage | type == "string" and test("^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$")) and
        ([.first,.last,.rounds,.observed_at] | all(type == "number" and . == floor and . >= 0)) and
        .rounds >= 2 and .last - .first >= 900 and .first <= .last and
        .last <= $now and $now - .first < 86400 and $now - .observed_at <= 3600 and
        .observed_at <= $now + 60' "$record" >/dev/null 2>&1
}

# Clearnet egress must still be down now: both independent targets fail through Tor's SOCKS.
tor_recovery_egress_down() {
    local prefix url auth
    command -v curl >/dev/null 2>&1 || return 1
    prefix=$(env_get NETWORK_PREFIX 2>/dev/null) || prefix=
    [ -n "$prefix" ] || prefix=172.28.0
    for url in https://www.google.com/generate_204 https://www.cloudflare.com/cdn-cgi/trace; do
        auth="tor-recover-$$-$RANDOM-$RANDOM"
        # Any HTTP response proves egress, including a target's 4xx/5xx; isolate fresh circuits.
        if curl -sS --max-time 15 --proxy-user "$auth:isolate" --socks5-hostname "${prefix}.25:9050" -o /dev/null "$url" 2>/dev/null; then
            return 1
        fi
    done
}

# monerod keeps its last `synchronized` value after losing every peer, so the flag is not part of the
# signature: zero outgoing peers at one height across the window is the stall (#3033).
tor_recovery_signature() { # <state file> <first Monero get_info> <second get_info>
    local first="$2" second="$3"
    tor_recovery_state_saturated "$1" || return 1
    jq -e --argjson next "$second" '
        .status == "OK" and
        (.outgoing_connections_count == 0) and
        ($next.status == "OK") and
        ($next.outgoing_connections_count == 0) and
        (.height == $next.height) and (.height | type == "number")
    ' <<<"$first" >/dev/null
}

# Used only when local chain RPC is unavailable. Both observations must name the same
# running Tor instance; recent warnings alone or unreadable RPC never authorize recovery.
tor_recovery_bootstrap_sample() {
    local identity verdict
    identity=$(docker inspect tor --format '{{.Id}} {{.State.StartedAt}} {{.State.Running}}' 2>/dev/null) || return 1
    [[ "$identity" = *" true" ]] || return 1
    verdict=$(timeout 10 docker exec tor /usr/local/bin/tor-recovery-diagnose.sh 2>/dev/null) || return 1
    [[ "$verdict" =~ ^bootstrap[0-9]{1,2}-no-circuit$ ]] || return 1
    printf '%s %s\n' "$identity" "$verdict"
}

tor_recovery_bootstrap_stalled() { # <state> <start of observation window>
    local warnings
    tor_recovery_bootstrap_persistent || return 1
    # A transient RPC outage must not bypass the ordinary chain-evidence refusals.
    # If it answers now, a fresh invocation must take the running-chain path.
    if tor_recovery_info >/dev/null 2>&1; then return 1; fi
    tor_recovery_state_saturated "$1" || return 1
    # Recent bounded output, collected after the observation window (not historical warnings).
    warnings=$(timeout 10 docker logs --since "$2" --tail 200 tor 2>&1) || return 1
    [ "${#warnings}" -le 65536 ] || return 1
    [ "$(grep -cF 'No valid circuit build time data out of 1000 times' <<<"$warnings")" -ge 2 ]
}

tor_recovery_mount() { # print the one canonical live Tor data mount, else refuse
    local expected actual label count
    expected=$(env_get TOR_DATA_DIR) || return 1
    [ -n "$expected" ] && [ -d "$expected" ] && [ ! -L "$expected" ] || return 1
    [ "$(realpath -ms -- "$expected")" = "$(realpath -m -- "$expected")" ] || return 1
    label=$(docker inspect tor --format '{{index .Config.Labels "com.docker.compose.service"}}' 2>/dev/null) || return 1
    [ "$label" = tor ] || return 1
    count=$(docker inspect tor --format '{{range .Mounts}}{{if eq .Destination "/var/lib/tor"}}x{{end}}{{end}}' 2>/dev/null) || return 1
    [ "$count" = x ] || return 1
    actual=$(docker inspect tor --format '{{range .Mounts}}{{if eq .Destination "/var/lib/tor"}}{{.Source}}{{end}}{{end}}' 2>/dev/null) || return 1
    [ "$actual" = "$(realpath -e -- "$expected")" ] || return 1
    sudo test ! -L "$actual/state" || return 1
    printf '%s\n' "$actual"
}

tor_recovery_identities() { # hash retained onion identity keys, refusing missing or symlinked keys
    local dir="$1" keys
    keys=$(sudo find "$dir" -mindepth 2 -name hs_ed25519_secret_key -print) || return 1
    keys=$(printf '%s\n' "$keys" | LC_ALL=C sort)
    [ -n "$keys" ] || return 1
    while IFS= read -r key; do
        sudo test -f "$key" && sudo test ! -L "$key" || return 1
        sudo sha256sum -- "$key" || return 1
    done <<<"$keys"
}

tor_recovery_stop_changed_identity() {
    docker compose stop tor || docker compose stop tor || true
    if [ "$(docker inspect tor --format '{{.State.Running}}' 2>/dev/null)" != false ]; then
        warn "Tor identity changed and the container could not be confirmed stopped; stop it immediately."
        return 1
    fi
    warn "Tor identity changed; Tor is stopped. Restore the identity before starting Tor."
}

tor_recovery_redial_monerod() {
    # A real Tor restart can leave a local node holding dead SOCKS peers.
    if docker inspect monerod --format '{{.State.Running}}' 2>/dev/null | grep -qx true; then
        docker compose restart monerod || warn "Monero re-dial failed; restart monerod manually."
    fi
}

tor_recovery_restore_start() { # <data dir> <original identity hashes>; recover after failed state operation
    local dir="$1" identities="$2"
    if [ "$(tor_recovery_identities "$dir")" != "$identities" ]; then
        tor_recovery_stop_changed_identity || true
        return 1
    fi
    docker compose start tor || docker compose start tor || true
    if [ "$(docker inspect tor --format '{{.State.Running}}' 2>/dev/null)" != true ]; then
        warn "Tor could not be restarted; start it manually after resolving the failure."
        return 1
    fi
    if [ "$(tor_recovery_identities "$dir")" != "$identities" ]; then
        tor_recovery_stop_changed_identity || true
        return 1
    fi
    tor_recovery_redial_monerod
    tor_recovery_redial_tari
}

tor_recovery_refusal() {
    # Exit only the CLI dispatch: explicit refusals bypass ERR without disabling errexit.
    # Sourced and host-control callers keep the existing nonzero return contract.
    [ "${_PITHEAD_TOR_RECOVERY_CLI:-0}" != 1 ] || exit 1
}

tor_recover() { # check | apply; explicit operator action only
    local mode="$1" reason outage dir state first second stamp now last backup healthy=0 info identities started_before started_after i
    case "$mode" in check | apply) ;; *) error "Usage: ./pithead tor-recover check|apply" ;; esac
    require_deployed
    # An active host operation is a refusal, not a queued mutation against changing state.
    PITHEAD_LOCK_TIMEOUT=0 mutation_lock_acquire tor-recover || {
        tor_recovery_refusal
        return 1
    }
    [ "${_PITHEAD_LOCK_OWNED:-0}" = 1 ] || {
        warn "Tor recovery refused: the host mutation lock is unavailable."
        tor_recovery_refusal
        return 1
    }
    dir=$(tor_recovery_mount) || {
        warn "Tor recovery refused: live container or data mount is ambiguous."
        mutation_lock_release
        tor_recovery_refusal
        return 1
    }
    state="$dir/state"
    stamp="$(env_get CONTROL_DIR)/tor-recovery-at"
    [ ! -L "$stamp" ] || {
        warn "Tor recovery refused: cooldown record is a symlink."
        mutation_lock_release
        tor_recovery_refusal
        return 1
    }
    now=$(date +%s)
    last=0
    if [ -f "$stamp" ]; then
        read -r last <"$stamp"
        [[ "$last" =~ ^[0-9]+$ ]] || {
            warn "Tor recovery refused: invalid cooldown record."
            mutation_lock_release
            tor_recovery_refusal
            return 1
        }
    fi
    if [ "$mode" = apply ] && [ $((now - last)) -lt "$TOR_RECOVERY_COOLDOWN_SEC" ]; then
        warn "Tor recovery refused: the persistent six-hour cooldown is active."
        mutation_lock_release
        tor_recovery_refusal
        return 1
    fi
    if tor_recovery_state_saturated "$state"; then
        reason=saturated
    elif ! reason=$(tor_recovery_unsaturated_reason "$dir"); then
        warn "Tor recovery refused: circuit history is not saturated."
        mutation_lock_release
        tor_recovery_refusal
        return 1
    fi
    first=
    outage=0
    if [ "$reason" != saturated ]; then
        :
    elif tor_recovery_heal_outage "$(env_get CONTROL_DIR)" && tor_recovery_egress_down; then
        outage=1
    elif [ "$(docker inspect monerod --format '{{.State.Running}}' 2>/dev/null)" = true ]; then
        first=$(tor_recovery_info) || first=
    fi
    if [ "$reason" != saturated ]; then
        log "Tor circuit history is not saturated; reset reason: $reason."
    elif [ "$outage" -eq 1 ]; then
        log "Tor circuit history is saturated; the dashboard heal recorded two failed recovery rounds over a sustained outage and clearnet egress is still down."
    elif [ -n "$first" ]; then
        sleep 180
        second=$(tor_recovery_info) || {
            warn "Tor recovery refused: second Monero reading unavailable."
            mutation_lock_release
            tor_recovery_refusal
            return 1
        }
        if ! tor_recovery_signature "$state" "$first" "$second"; then
            warn "Tor recovery refused: saturated circuit history and stalled, peerless Monero are not both established."
            mutation_lock_release
            tor_recovery_refusal
            return 1
        fi
        log "Tor circuit history is saturated; local Monero stayed peerless and at one height across three minutes."
    else
        if ! tor_recovery_bootstrap_stalled "$state" "$now"; then
            warn "Tor recovery refused: unavailable Monero RPC is not corroborated by sustained authenticated Tor bootstrap failure."
            mutation_lock_release
            tor_recovery_refusal
            return 1
        fi
        log "Tor circuit history is saturated; authenticated bootstrap made no progress below 100% with no established circuit across three minutes and repeated invalid timing warnings."
    fi
    identities=$(tor_recovery_identities "$dir") || {
        warn "Tor recovery refused: onion identities cannot be verified."
        mutation_lock_release
        tor_recovery_refusal
        return 1
    }
    if [ "$mode" = check ]; then
        log "Read-only check passed; onion identities are readable. Run './pithead tor-recover apply' to back up circuit state and restart Tor."
        mutation_lock_release
        return 0
    fi
    backup="$dir/state.backup.$now"
    sudo test ! -e "$backup" && sudo test ! -L "$backup" && sudo test ! -e "$dir/directory-cache.backup.$now" && sudo test ! -L "$dir/directory-cache.backup.$now" || {
        warn "Tor recovery refused: circuit-state backup target already exists."
        mutation_lock_release
        tor_recovery_refusal
        return 1
    }
    # Stamp before disruption: a failed attempt must not become an unbounded retry loop.
    printf '%s\n' "$now" >"$stamp" || {
        mutation_lock_release
        return 1
    }
    control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "started"
    started_before=$(docker inspect tor --format '{{.State.StartedAt}}' 2>/dev/null) || started_before=
    if ! docker compose stop tor; then
        if [ "$(tor_recovery_identities "$dir")" != "$identities" ]; then
            tor_recovery_stop_changed_identity || true
        else
            case "$(docker inspect tor --format '{{.State.Running}}' 2>/dev/null)" in
            false) tor_recovery_restore_start "$dir" "$identities" || true ;;
            true)
                started_after=$(docker inspect tor --format '{{.State.StartedAt}}' 2>/dev/null) || started_after=
                if [ -z "$started_before" ] || [ -z "$started_after" ]; then
                    warn "Tor start time is unknown; check Monero peers before retrying recovery."
                elif [ "$started_before" != "$started_after" ]; then
                    tor_recovery_redial_monerod
                    tor_recovery_redial_tari
                fi
                ;;
            *) warn "Tor stop status is unknown; check Tor before retrying recovery." ;;
            esac
        fi
        control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "failed"
        mutation_lock_release
        return 1
    fi
    if [ "$(tor_recovery_mount)" != "$dir" ] || ! tor_recovery_backup_state "$state" "$backup" "$reason" ||
        ! tor_recovery_move_cache "$dir" "$dir/directory-cache.backup.$now"; then
        warn "Tor recovery could not back up circuit state; starting Tor again."
        tor_recovery_restore_start "$dir" "$identities" || true
        control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "failed"
        mutation_lock_release
        return 1
    fi
    if [ "$(tor_recovery_identities "$dir")" != "$identities" ]; then
        tor_recovery_stop_changed_identity || true
        warn "Tor recovery failed before restart; circuit-state backup retained."
        control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "failed"
        mutation_lock_release
        return 1
    fi
    if ! docker compose start tor; then
        warn "Tor did not start; backup retained. Retrying start."
        tor_recovery_restore_start "$dir" "$identities" || true
        control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "failed"
        mutation_lock_release
        return 1
    fi
    if [ "$(tor_recovery_identities "$dir")" != "$identities" ]; then
        tor_recovery_stop_changed_identity || true
        control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "failed"
        mutation_lock_release
        return 1
    fi
    tor_recovery_redial_monerod
    tor_recovery_redial_tari
    for ((i = 0; i < 60; i++)); do
        if [ "$(docker inspect tor --format '{{.State.Health.Status}}' 2>/dev/null)" = healthy ]; then
            # Compose left the local node Created when Tor could not become healthy.
            # Start only that existing node; the caller restores the remaining baseline.
            if [ "$(docker inspect monerod --format '{{.State.Status}}' 2>/dev/null)" = created ]; then
                docker compose start monerod || break
            fi
            info=$(tor_recovery_info) || info='{}'
            if jq -e '.status == "OK" and .outgoing_connections_count > 0' <<<"$info" >/dev/null; then
                healthy=1
                break
            fi
        fi
        sleep 10
    done
    if [ "$healthy" -eq 1 ]; then
        log "Tor healthy; Monero has outgoing peers. Circuit-state backup retained."
        control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "applied"
    else
        warn "Tor or Monero connectivity is not verified; backup retained and Tor left running."
        control_audit "$(env_get CONTROL_DIR)/audit/control.log" "" "operator" "tor-recover" "failed"
    fi
    mutation_lock_release
    [ "$healthy" -eq 1 ]
}
