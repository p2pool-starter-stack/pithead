dashboard_holds_miner() {
    dashboard_state 3 | jq -e '.miner_held == true' >/dev/null 2>&1
}

monero_not_ready() {
    local attempt=1 out
    while [ "$attempt" -le 3 ]; do
        out=$(dashboard_state 3) || out=""
        if printf '%s' "$out" | jq -e '.monero_ready == false' >/dev/null 2>&1; then
            return 0
        fi
        if printf '%s' "$out" | jq -e '.monero_ready == true' >/dev/null 2>&1; then
            return 1
        fi
        attempt=$((attempt + 1))
        [ "$attempt" -le 3 ] || break
        sleep 1
    done
    return 1
}

tor_bootstrap_incomplete() {
    local out
    out=$(docker exec tor /usr/local/bin/tor-healthcheck.sh 2>/dev/null) || true
    grep -qE '^Tor health: bootstrap progress=[0-9]+ tag=[a-z_]+\.$' <<<"$out"
}

capture_pre_upgrade_state() {
    local svc line
    TOR_PRE_STALLED=0
    ! tor_bootstrap_incomplete || TOR_PRE_STALLED=1
    PRE_UPGRADE_RESTARTS=" "
    for svc in dashboard p2pool tor; do
        line=$(docker inspect --type container --format '{{.Id}}={{.RestartCount}}' "$svc" 2>/dev/null) || continue
        PRE_UPGRADE_RESTARTS+="$line "
    done
}

upgrade_compose_up() {
    local services batch
    compose_up_checked -d "$@" && return 0
    case "${COMPOSE_UP_ERROR:-}" in *"dependency failed to start"*tor*) ;; *) return 1 ;; esac
    [ "${TOR_PRE_STALLED:-0}" = 1 ] || return 1
    docker exec tor /usr/local/bin/tor-healthcheck.sh >/dev/null 2>&1 || tor_bootstrap_incomplete || return 1
    warn "Upgrade: Tor was already stalled in bootstrap before the upgrade, so starting the services that wait for it without that wait."
    services=$(docker compose config --services) || return 1
    for batch in "$(grep -vxE 'tor|wallet-rpc|tari-wallet' <<<"$services")" "$(grep -xE 'wallet-rpc|tari-wallet' <<<"$services")"; do
        [ -n "$batch" ] || continue
        # shellcheck disable=SC2086
        compose_up_checked -d --no-deps "$@" $batch || return 1
    done
}

wait_services_healthy() {
    local -a svcs=(dashboard p2pool tor) state=() bound=() deferrable=()
    local i cid line cs hs sp iv rt rc ec oom steady elapsed=0 started=$SECONDS ok hold=0 pending
    UPGRADE_NOTICES=""
    for i in "${!svcs[@]}"; do
        state[i]=unknown
        bound[i]=120
    done
    while true; do
        ok=1
        for i in "${!svcs[@]}"; do
            state[i]=unknown
            deferrable[i]=0
            cs=""
            ec=0
            oom=false
            steady=1
            cid=$(docker compose ps -a -q "${svcs[$i]}" 2>/dev/null) || cid=""
            if [ -n "$cid" ] && line=$(docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} {{if .Config.Healthcheck}}{{.Config.Healthcheck.StartPeriod.Seconds}} {{.Config.Healthcheck.Interval.Seconds}} {{.Config.Healthcheck.Retries}}{{else}}0 0 0{{end}} {{.RestartCount}} {{.State.ExitCode}} {{.State.OOMKilled}}' "$cid" 2>/dev/null); then
                read -r cs hs sp iv rt rc ec oom <<<"$line"
                case "$sp" in '' | *[!0-9]*) sp=0 ;; esac
                case "$iv" in '' | *[!0-9]*) iv=0 ;; esac
                case "$rt" in '' | *[!0-9]*) rt=0 ;; esac
                case "$rc" in '' | 0) ;; *) [[ "${PRE_UPGRADE_RESTARTS:-}" == *" $cid=$rc "* ]] || steady=0 ;; esac
                bound[i]=$((sp + iv * rt + 60))
                [ "${bound[$i]}" -lt 120 ] && bound[i]=120
                if [ "$cs" = running ]; then
                    state[i]=${hs:-unknown}
                    [ "${svcs[$i]}" != p2pool ] || bound[i]=$((bound[i] + 600))
                else
                    state[i]=${cs:-unknown}
                fi
            fi
            if [ "${svcs[$i]}" = p2pool ]; then
                case "${state[$i]}" in
                created | exited | stopped | unhealthy)
                    [ "$hold" = 1 ] || ! dashboard_holds_miner || hold=1
                    case "$cs:${ec:-0}:${oom:-false}" in
                    exited:0:false | exited:137:false | exited:143:false | stopped:0:false | stopped:137:false | stopped:143:false | created:* | running:*)
                        [ "$hold" = 0 ] || [ "$steady" = 0 ] || state[i]=held
                        ;;
                    esac
                    ;;
                esac
            fi
            if [ "$cs" = running ] && [ "$steady" = 1 ] && [ "$elapsed" -ge "${bound[$i]}" ]; then
                case "${svcs[$i]}:${state[$i]}" in
                p2pool:unhealthy) ! monero_not_ready || deferrable[i]=1 ;;
                tor:starting | tor:unhealthy)
                    [ "${TOR_PRE_STALLED:-0}" != 1 ] || ! tor_bootstrap_incomplete || deferrable[i]=1
                    ;;
                esac
            fi
            case "${state[$i]}:${deferrable[$i]}" in healthy:* | none:* | held:* | *:1) ;; *) ok=0 ;; esac
        done
        [ "$ok" = 1 ] && break
        pending=""
        UNHEALTHY_SERVICES=""
        for i in "${!svcs[@]}"; do
            case "${state[$i]}:${deferrable[$i]}" in healthy:* | none:* | held:* | *:1) continue ;; esac
            if [ "$elapsed" -ge "${bound[$i]}" ]; then
                warn "Upgrade: ${svcs[$i]} did not become healthy within ${bound[$i]}s (status: ${state[$i]})."
                UNHEALTHY_SERVICES="${UNHEALTHY_SERVICES:+$UNHEALTHY_SERVICES, }${svcs[$i]} (status: ${state[$i]})"
            else
                pending="${pending:+$pending, }${svcs[$i]} (status: ${state[$i]})"
            fi
        done
        if [ -n "$UNHEALTHY_SERVICES" ]; then
            UNHEALTHY_SERVICES+="${pending:+; still within its own limit: $pending}"
            return 1
        fi
        [ -n "$pending" ] || break
        sleep 2
        elapsed=$((elapsed + 2))
        if [ $((SECONDS - started)) -gt "$elapsed" ]; then
            elapsed=$((SECONDS - started))
        fi
    done
    for i in "${!svcs[@]}"; do
        [ "${deferrable[$i]}" = 1 ] || continue
        case "${svcs[$i]}" in
        p2pool) line="P2Pool waits for the Monero node, which is not ready (syncing, down, or not synchronized). The new version is kept. Check './pithead doctor' and the Monero sync on the dashboard." ;;
        tor) line="Tor was already stalled in bootstrap before the upgrade and has not finished. The new version is kept. Check './pithead doctor'. A stall at 95% is not cleared by a restart: run './pithead tor-recover check' and see $DOCS_URL/docs/operations.md#troubleshooting. Once Tor is healthy, run './pithead restart monerod' if Monero sync does not resume." ;;
        esac
        warn "Upgrade: $line"
        UPGRADE_NOTICES="${UPGRADE_NOTICES:+$UPGRADE_NOTICES }$line"
    done
    [ -n "$UPGRADE_NOTICES" ] || log "All enabled services healthy."
    return 0
}
