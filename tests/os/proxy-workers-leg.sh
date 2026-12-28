# shellcheck shell=bash
# shellcheck source=tests/os/proxy-workers-verdict.sh
source "${BASH_SOURCE[0]%/*}/proxy-workers-verdict.sh"

PW_OVERSIZED_RIG_ID_LENGTH=6000
PW_OVERSIZED_BATCH=50
PW_OVERSIZED_MAX_BATCHES=8

_pw_exec() {
    local payload
    payload=$(base64 <"${PW_SCRIPT_DIR:-$SCRIPT_DIR}/$1" | tr -d '\n') || return 1
    shift
    SSH_TIMEOUT="${PW_SSH_TIMEOUT:-300}" _ssh "printf %s '$payload' | base64 -d | podman exec -i dashboard python3 - $*"
}

_pw_probe() {
    PW_RC=0
    PW_OUT=$(_pw_exec proxy-workers-probe.py 2>/dev/null) || PW_RC=$?
}

_pw_wait() {
    local deadline=$((SECONDS + $2))
    while :; do
        _pw_probe
        proxy_workers_verdict "$1" "$PW_RC" "$PW_OUT" "${3:-}" && return 0
        [ "$SECONDS" -lt "$deadline" ] || return 1
        sleep 5
    done
}

# shellcheck disable=SC2154
_pw_state() {
    curl -sSk -u "$dash_user:$dash_pass" -m 10 "https://$ip/api/state" 2>/dev/null
}

_pw_state_workers() {
    _pw_state | jq -r '(.workers // []) | length' 2>/dev/null
}

_pw_last_update() {
    _pw_state | jq -r '.last_update // empty' 2>/dev/null
}

_pw_load() {
    local out rc=0
    PW_LOADED=1
    out=$(_pw_exec proxy-workers-load.py "$1" "$2" "$3" 2>/dev/null) || rc=$?
    info "  synthetic stratum logins ($3): ${out:-no output} (exit $rc)"
    return "$rc"
}

_pw_dashboard_identity() {
    _ssh "podman inspect -f '{{.Id}} {{.State.StartedAt}} {{.RestartCount}} {{.State.Status}}' dashboard" 2>/dev/null
}

_pw_dashboard_updates() {
    local seen="" now changes=0 deadline=$((SECONDS + $1))
    while [ "$SECONDS" -lt "$deadline" ]; do
        now=$(_pw_last_update)
        if [ -n "$now" ] && [ "$now" != "$seen" ]; then
            [ -z "$seen" ] || changes=$((changes + 1))
            seen=$now
        fi
        [ "$changes" -lt 2 ] || return 0
        sleep 10
    done
    return 1
}

_pw_check_real() {
    if _pw_wait real "${PW_REAL_WAIT:-240}"; then
        proxy_workers_parse "$PW_OUT"
        PW_BASELINE=$PW_WORKERS
        ok "xmrig-proxy /1/workers with the appliance's real local miner: $(proxy_workers_row real "$PW_RC" "$PW_OUT") (#1360)"
    else
        bad "xmrig-proxy /1/workers with the appliance's real local miner needs at least 1 worker under the cap: $(proxy_workers_row real "$PW_RC" "$PW_OUT") (#1360)"
        return 1
    fi
}

_pw_check_fleet() {
    _pw_load "$PROXY_WORKERS_FLEET_MIN" 64 fleet || {
        bad "1,000 synthetic stratum logins were not all delivered (#1360)"
        return 1
    }
    if _pw_wait fleet "${PW_FLEET_WAIT:-90}" $((PW_BASELINE + PROXY_WORKERS_FLEET_MIN)); then
        ok "xmrig-proxy /1/workers with 1,000 distinct 64-character rig ids stays at most 256 KiB: $(proxy_workers_row fleet "$PW_RC" "$PW_OUT") (#1360)"
    else
        bad "xmrig-proxy /1/workers with 1,000 distinct 64-character rig ids must hold the real miner and 1,000 more workers in at most 256 KiB: $(proxy_workers_row fleet "$PW_RC" "$PW_OUT") (#1360)"
        return 1
    fi
}

_pw_check_oversized() {
    local before after batch=0 refused=0 shown
    before=$(_pw_dashboard_identity)
    [ -n "$before" ] || {
        bad "dashboard container identity was unreadable before the oversized load (#1360)"
        return 1
    }
    while [ "$batch" -lt "$PW_OVERSIZED_MAX_BATCHES" ]; do
        batch=$((batch + 1))
        _pw_load "$PW_OVERSIZED_BATCH" "$PW_OVERSIZED_RIG_ID_LENGTH" "over$batch" || {
            bad "oversized synthetic stratum logins were not delivered (batch $batch, #1360)"
            return 1
        }
        _pw_probe
        if proxy_workers_verdict over "$PW_RC" "$PW_OUT"; then
            refused=1
            break
        fi
    done
    if [ "$refused" -eq 1 ]; then
        ok "xmrig-proxy /1/workers over the cap is refused with ResponseTooLarge after $((batch * PW_OVERSIZED_BATCH)) oversized logins: $(proxy_workers_row over "$PW_RC" "$PW_OUT" $((batch * PW_OVERSIZED_BATCH)) "$PW_OVERSIZED_RIG_ID_LENGTH") (#1360)"
    else
        bad "xmrig-proxy /1/workers never passed the cap after $((batch * PW_OVERSIZED_BATCH)) oversized logins (last probe: $(proxy_workers_row over "$PW_RC" "$PW_OUT" $((batch * PW_OVERSIZED_BATCH)) "$PW_OVERSIZED_RIG_ID_LENGTH"), #1360)"
        return 1
    fi
    if _pw_dashboard_updates "${PW_UPDATE_WAIT:-240}"; then
        ok "dashboard API snapshots keep advancing for two polls after /1/workers went over the cap (#1360)"
    else
        bad "dashboard API snapshots stopped advancing while /1/workers is over the cap (#1360)"
        return 1
    fi
    after=$(_pw_dashboard_identity)
    if [ "$after" = "$before" ] && [[ "$after" == *" running" ]]; then
        ok "dashboard container was not restarted by the oversized worker list (#1360)"
    else
        bad "dashboard container changed or stopped under the oversized worker list (#1360)"
        return 1
    fi
    shown=$(_pw_state_workers)
    info "  dashboard worker list while /1/workers is over the cap: ${shown:-unreadable} entries (#1360)"
}

_pw_restore() {
    [ "${PW_LOADED:-0}" -eq 1 ] || return 0
    local restart_out
    restart_out=$(_ssh "podman restart -t 20 xmrig-proxy 2>&1" 2>&1) || {
        bad "xmrig-proxy could not be restarted to clear the synthetic workers (#1360): $(printf '%s' "$restart_out" | tr '\n' ' ' | cut -c1-300)"
        return 1
    }
    if ! _pw_wait real "${PW_RESTORE_WAIT:-420}"; then
        bad "xmrig-proxy /1/workers did not return to the real local miner after the proxy restart: $(proxy_workers_row real "$PW_RC" "$PW_OUT") (#1360)"
        return 1
    fi
    local deadline=$((SECONDS + ${PW_RESTORE_WAIT:-420})) shown=""
    while [ "$SECONDS" -lt "$deadline" ]; do
        shown=$(_pw_state_workers)
        [[ "$shown" =~ ^[0-9]+$ ]] && [ "$shown" -ge 1 ] && [ "$shown" -le "$PW_BASELINE" ] && break
        sleep 10
    done
    if [[ "$shown" =~ ^[0-9]+$ ]] && [ "$shown" -ge 1 ] && [ "$shown" -le "$PW_BASELINE" ]; then
        ok "dashboard worker list is back to the real miner after the proxy restart ($shown entries, baseline $PW_BASELINE, $(proxy_workers_row real "$PW_RC" "$PW_OUT"), #1360)"
    else
        bad "dashboard worker list did not return after the proxy restart (last: ${shown:-unreadable}, #1360)"
        return 1
    fi
}

_stack_proxy_workers_leg() {
    local rc=0
    PW_LOADED=0 PW_BASELINE=0
    _pw_check_real || rc=1
    [ "$rc" -ne 0 ] || _pw_check_fleet || rc=1
    [ "$rc" -ne 0 ] || _pw_check_oversized || rc=1
    _pw_restore || rc=1
    return "$rc"
}
