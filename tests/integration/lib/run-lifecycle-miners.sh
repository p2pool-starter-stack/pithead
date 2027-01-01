# shellcheck shell=bash
: "${INTEGRATION_RUN_SUITE:?source via the suite runner}"
lifecycle_proxy_started() { rx "docker inspect --format '{{.State.StartedAt}}' xmrig-proxy" 2>/dev/null; }
lifecycle_proxy_workers() {
    local script
    script=$(
        cat <<'PY'
import json, os
from mining_dashboard.helper.http import bounded_get
r=bounded_get('http://{}:{}/1/workers'.format(os.environ['PROXY_HOST'], os.environ['PROXY_API_PORT']),
              headers={'Authorization': 'Bearer '+os.environ['PROXY_AUTH_TOKEN']}, timeout=5)
r.raise_for_status()
rows=r.json()['workers']
assert type(rows) is list
for row in rows:
    assert type(row) is list and len(row) >= 4 and type(row[0]) is str
    assert all(type(v) is int and v >= 0 for v in row[2:4])
print(json.dumps(rows))
PY
    )
    printf -v script '%q' "$script"
    rx "timeout --kill-after=2 15 docker compose exec -T dashboard python3 -c $script"
}
lifecycle_worker_set() {
    lifecycle_proxy_workers | jq -ce '[.[] | select(.[2] >= 1) | .[0]] | unique'
}
lifecycle_miners_returned() {
    local rows
    rows=$(lifecycle_proxy_workers) || return 1
    jq -e --argjson names "$1" --argjson shares "$2" '
        . as $workers | (type == "array") and
        all($names[]; . as $name | any($workers[];
            .[0] == $name and .[2] >= 1 and (if $shares then .[3] >= 1 else true end)))' <<<"$rows" >/dev/null
}
lifecycle_mining_load() {
    [ -n "${LIFECYCLE_MINER_STATE:-}" ] && [ -e "$LIFECYCLE_MINER_STATE" ] || return 0
    LIFECYCLE_MINER_NAMES=$(jq -ce '.names | select(type == "array")' "$LIFECYCLE_MINER_STATE") || return 1
    LIFECYCLE_MINER_STOPPED=$(jq -er '.stopped | select(. == 0 or . == 1)' "$LIFECYCLE_MINER_STATE")
}
lifecycle_mining_save() {
    [ -n "${LIFECYCLE_MINER_STATE:-}" ] || return 0
    local temporary
    temporary=$(mktemp "${LIFECYCLE_MINER_STATE}.XXXXXX") || return 1
    if ! jq -nc --argjson names "$LIFECYCLE_MINER_NAMES" --argjson stopped "${LIFECYCLE_MINER_STOPPED:-0}" '{names:$names,stopped:$stopped}' >"$temporary" ||
        ! mv "$temporary" "$LIFECYCLE_MINER_STATE"; then
        rm -f "$temporary"
        return 1
    fi
}
lifecycle_mining_diagnostics() {
    [ -n "${LIFECYCLE_MINER_DIAGNOSTICS:-}" ] || return 0
    {
        printf 'lifecycle mining diagnostic: %s\n' "$1"
        rx "timeout --kill-after=2 10 docker inspect --format 'proxy status={{.State.Status}} exit={{.State.ExitCode}} oom_killed={{.State.OOMKilled}} error={{.State.Error}} started={{.State.StartedAt}} finished={{.State.FinishedAt}} restarts={{.RestartCount}} networks={{json .NetworkSettings.Networks}}' xmrig-proxy
            timeout --kill-after=2 10 docker logs --tail 20 xmrig-proxy 2>&1
            timeout --kill-after=2 10 docker network inspect --format '{{.Name}} driver={{.Driver}}' mining_net
            timeout --kill-after=2 10 docker compose exec -T dashboard python3 -c 'import os; print(\"proxy endpoint=\" + os.environ.get(\"PROXY_HOST\", \"\") + \":\" + os.environ.get(\"PROXY_API_PORT\", \"\"))'
            timeout --kill-after=2 10 systemctl show xmrig.service -p LoadState -p ActiveState -p SubState -p Result -p ExecMainStatus" 2>&1 | tail -n 40
    } >>"$LIFECYCLE_MINER_DIAGNOSTICS" || true
}
lifecycle_proxy_guard_held() {
    [ "$(rx "timeout --kill-after=2 10 docker logs --since 10m dashboard 2>&1 | grep -c 'Mining work is not valid'" 2>/dev/null)" -gt 0 ] 2>/dev/null
}
lifecycle_mining_row() {
    if [ -n "${LIFECYCLE_MINER_ROWS:-}" ] && [ "$BASH_SUBSHELL" -gt "${LIFECYCLE_MINER_SHELL:-0}" ]; then
        printf '%s\037%s\037%s\037%s\n' "$1" "$2" "${3:-}" "${4:-}" >>"$LIFECYCLE_MINER_ROWS"
        return 0
    fi
    case "$1" in
    pass) it_pass "$2" ;;
    fail) it_fail "$2" "$3" ;;
    skip) it_skip_leg "$2" "$3" "$4" ;;
    esac
}
lifecycle_mining_flush() {
    [ -n "${LIFECYCLE_MINER_ROWS:-}" ] && [ -s "$LIFECYCLE_MINER_ROWS" ] || return 0
    [ "$BASH_SUBSHELL" -le "${LIFECYCLE_MINER_SHELL:-0}" ] || return 0
    local verdict name detail class
    while IFS=$'\037' read -r verdict name detail class; do
        LIFECYCLE_MINER_ROWS='' lifecycle_mining_row "$verdict" "$name" "$detail" "$class"
    done <"$LIFECYCLE_MINER_ROWS"
    : >"$LIFECYCLE_MINER_ROWS"
}
lifecycle_apply_left_stack_down() {
    local containers
    [ "${LIFECYCLE_MINER_STOPPED:-0}" = 1 ] && [ "$1" = apply ] &&
        containers=$(rx 'docker ps -a --format "{{.Names}}"' 2>/dev/null) && ! grep -qx xmrig-proxy <<<"$containers"
}
lifecycle_mining_step() {
    local label=$1 before after names end detail rc=0
    shift
    lifecycle_mining_flush
    if [ "${SKIP_MINING_ASSERTS:-0}" = 1 ]; then
        lifecycle_mining_row skip "$label workers reconnect and accept post-restart shares (#3375)" "SKIP_MINING_ASSERTS=1" "by-design"
        "$@"
        return $?
    fi
    lifecycle_mining_load || return 1
    if [ "${LIFECYCLE_MINER_STOPPED:-0}" = 1 ]; then
        before=absent
        names=${LIFECYCLE_MINER_NAMES:-'[]'}
    else
        end=$((SECONDS + ${BOUND_PRECONDITION:-420}))
        until before=$(lifecycle_proxy_started) && names=$(lifecycle_worker_set); do
            [ "$SECONDS" -lt "$end" ] && sleep 5 && continue
            detail="proxy inspection or live worker set unreadable for ${BOUND_PRECONDITION:-420}s"
            if lifecycle_proxy_guard_held; then
                detail+="; the dashboard log shows a guard stop in the last 10 minutes (#4046: P2Pool reported monerod unsynchronized) and the proxy was not readmitted within the bound"
            fi
            lifecycle_mining_row fail "$label mining precondition" "$detail"
            lifecycle_mining_diagnostics "$label precondition"
            return 1
        done
    fi
    if [ "$label" = config-reset ]; then
        LIFECYCLE_MINER_NAMES=$names
        LIFECYCLE_MINER_STOPPED=1
        lifecycle_mining_save || return 1
    fi
    if [ "$names" = '[]' ]; then
        lifecycle_mining_row skip "$label workers reconnect and accept post-restart shares (#3375)" "no online workers before lifecycle mutation" "by-design"
        "$@" || return $?
        LIFECYCLE_MINER_NAMES=$names
        lifecycle_apply_left_stack_down "$label" && return 0
        case "$label" in
        down | node-down | uninstall | config-reset) LIFECYCLE_MINER_STOPPED=1 ;;
        restore) : ;;
        *) LIFECYCLE_MINER_STOPPED=0 ;;
        esac
        lifecycle_mining_save
        return $?
    fi
    LIFECYCLE_MINER_NAMES=$names
    lifecycle_mining_save || return 1
    "$@" || rc=$?
    [ "$rc" = 0 ] || return "$rc"
    case "$label" in down | node-down | uninstall | config-reset)
        LIFECYCLE_MINER_STOPPED=1
        lifecycle_mining_save
        return $?
        ;;
    esac
    if [ "${LIFECYCLE_MINER_STOPPED:-0}" = 1 ] && [ "$label" = restore ]; then return 0; fi
    lifecycle_apply_left_stack_down "$label" && return 0
    after=$(lifecycle_proxy_started) || {
        lifecycle_mining_row fail "$label proxy restarts" "proxy inspection failed after a live-returning step"
        lifecycle_mining_diagnostics "$label proxy inspection"
        return 1
    }
    LIFECYCLE_MINER_STOPPED=0
    lifecycle_mining_save || return 1
    [ "$after" != "$before" ] || return 0
    end=$((SECONDS + ${BOUND_RECONNECT:-480}))
    until lifecycle_miners_returned "$names" false; do
        [ "$SECONDS" -lt "$end" ] || {
            lifecycle_mining_row fail "$label workers reconnect" "worker set did not return within BOUND_RECONNECT"
            lifecycle_mining_diagnostics "$label reconnect timeout"
            return 1
        }
        sleep 5
    done
    end=$((SECONDS + 600))
    until lifecycle_miners_returned "$names" true; do
        [ "$SECONDS" -lt "$end" ] || {
            lifecycle_mining_row fail "$label workers accept shares" "a worker did not accept a post-restart share within 600 seconds"
            lifecycle_mining_diagnostics "$label share timeout"
            return 1
        }
        sleep 5
    done
    lifecycle_mining_row pass "$label workers reconnect and accept post-restart shares (#3375)"
}

lifecycle_raw_pithead() { rx "$IT_PITHEAD $*"; }
pithead() {
    case "${LIFECYCLE_MINING_ACTIVE:-0}:$1" in
    1:restart | 1:apply | 1:up | 1:down | 1:backup | 1:restore | 1:setup | 1:uninstall)
        lifecycle_mining_step "$1" lifecycle_raw_pithead "$@"
        ;;
    *) lifecycle_raw_pithead "$@" ;;
    esac
}

run_lifecycle() {
    local LIFECYCLE_MINING_ACTIVE=1 LIFECYCLE_MINER_STOPPED=0 LIFECYCLE_MINER_NAMES directory rc
    directory=$(mktemp -d "${TMPDIR:-${RUNNER_TEMP:-/tmp}}/lifecycle-mining.XXXXXX") || return 1
    local LIFECYCLE_MINER_STATE="$directory/state.json" LIFECYCLE_MINER_DIAGNOSTICS="$directory/diagnostics.log"
    local LIFECYCLE_MINER_ROWS="$directory/rows.tsv" LIFECYCLE_MINER_SHELL=$BASH_SUBSHELL
    if _run_lifecycle; then rc=0; else rc=$?; fi
    lifecycle_mining_flush
    if [ -s "$LIFECYCLE_MINER_DIAGNOSTICS" ]; then
        redact <"$LIFECYCLE_MINER_DIAGNOSTICS" || rc=1
    fi
    rm -rf "$directory" || return 1
    return "$rc"
}
