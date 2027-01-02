control_tor_recover() {
    local cdir="$1" id="$2" actor="$3" action="${4:-tor-recover}" output status=applied detail="" reason stamp="$1/tor-recovery-at" before attempted=true
    before=$(cat "$stamp" 2>/dev/null) || before=
    if ! output=$( (tor_recover apply) 2>&1); then
        status=failed
        detail=$(printf '%s\n' "$output" | bundle_redact_log | tail -c 4096)
        [ -n "$detail" ] || detail="Tor recovery refused or failed host verification"
    fi
    [ "$(cat "$stamp" 2>/dev/null)" != "$before" ] || attempted=false
    reason=$(printf '%s\n' "$output" | bundle_redact_log |
        sed -nE -e 's/.*Tor recovery reset reason: (.*)\.$/\1/p' -e 's/.*Tor circuit history is saturated; (.*)\.$/saturated - \1/p' | tail -n 1 | cut -c1-300)
    control_write_result "$cdir/results" "$id" "$(jq -n --arg status "$status" --arg action "$action" --arg error "$detail" --arg reason "$reason" --argjson attempted "$attempted" --argjson left "$(tor_recovery_cooldown_left "$cdir")" '{status:$status,action:$action,error:$error,reason:$reason,attempted:$attempted,cooldown_sec:$left,ts:(now|floor)}')"
    control_audit "$cdir/audit/control.log" "$id" "$actor" "$action" "$status" "$reason"
}

CONTROL_TOR_RESET_COOLDOWN_S=1800

control_tor_reset() {
    local cdir="$1" id="$2" actor="$3" stamp="$1/tor-reset-at" last=0 now error=""
    now=$(date +%s)
    if [ -L "$stamp" ]; then
        last=invalid
    elif [ -f "$stamp" ]; then
        read -r last <"$stamp" || last=invalid
    fi
    if ! [[ "$last" =~ ^[0-9]+$ ]]; then
        error="the Reset Tor state record is invalid, so the reset was not attempted"
    elif [ "$last" -le "$now" ] && [ $((now - last)) -lt "$CONTROL_TOR_RESET_COOLDOWN_S" ]; then
        error="Reset Tor state was already requested $(((now - last) / 60)) minutes ago — wait $(((CONTROL_TOR_RESET_COOLDOWN_S - (now - last) + 59) / 60)) more minutes before asking again"
    fi
    if [ -n "$error" ]; then
        control_write_result "$cdir/results" "$id" "$(jq -n --arg e "$error" '{status:"rejected",action:"tor-reset",error:$e,ts:(now|floor)}')"
        control_audit "$cdir/audit/control.log" "$id" "$actor" tor-reset rejected
    elif ! printf '%s\n' "$now" >"$stamp"; then
        control_write_result "$cdir/results" "$id" "$(jq -n '{status:"failed",action:"tor-reset",error:"the Reset Tor state record could not be written",ts:(now|floor)}')"
        control_audit "$cdir/audit/control.log" "$id" "$actor" tor-reset failed
    else
        control_tor_recover "$cdir" "$id" "$actor" tor-reset
    fi
}

stack_redial_after_restart() {
    stack_redial_monerod
    if [ -n "$(docker inspect tari --format '{{.State.Running}}' 2>/dev/null)" ]; then
        log "Restarting tari so it starts after Tor is bootstrapped, not alongside it..."
        docker compose restart tari
    fi
}
