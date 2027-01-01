#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
export INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-system-api.sh
source "$HERE/../lib/run-system-api.sh"
TD="$(mktemp -d)"
trap 'rm -rf "$TD"' EXIT
OUT_DIR="$TD"
BASELINE_CONFIG='{"dashboard":{}}'
FACTS='{"os_name":"Ubuntu","os_version":"24.04","kernel":"6.8","arch":"x86_64","timezone":"Etc/UTC","locale":"C.UTF-8","memory_total_bytes":1024,"cpu_model":"m","cpu_cores":4,"cpu_mhz":1,"uptime_seconds":1,"boot_time":1,"lan_ips":["192.168.9.10"]}'
HOST_LINES='pithead_host_cpu_used_percent 1
pithead_host_load15 1
pithead_host_memory_available_bytes 1
pithead_host_swap_total_bytes 0
pithead_host_filesystem_avail_bytes{mount="data"} 1
pithead_host_uptime_seconds 1
pithead_host_collector_up{collector="cpu"} 1'

push_config() { printf '%s' "$1" | jq -r '.dashboard.mode // "dashboard"' >"$TD/mode"; }
pithead() { :; }
secret_fingerprint() { echo same; }
wait_status_ok() { :; }
wait_for() { :; }
env_on_box() {
    case "$1" in
    DASHBOARD_MODE) cat "$TD/mode" ;;
    HOST_IP) echo bench.invalid ;;
    esac
}
rx() {
    local login=0
    [ "${2:-}" != --stdin ] || { cat >/dev/null && login=1; }
    case "$1" in
    *curl*/api/system*)
        if [ "$(cat "$TD/mode")" = both ]; then
            [ "$login" = 1 ] && printf '%s\n200' "$FACTS" || printf 'denied\n401'
        else
            printf 'absent\n%s' "$CLOSED_CODE"
        fi
        ;;
    *curl*/metrics*)
        printf 'pithead_workers_total 1\n'
        [ "$(cat "$TD/mode")" != both ] || printf '%s\n%s\n' "$HOST_LINES" "$NETWORK_LINE"
        printf '\n200'
        ;;
    *'$NAME'*) printf '%s' "$HOST_OS_NAME" ;;
    *VERSION_ID*) printf '24.04' ;;
    *'uname -r'*) printf '6.8' ;;
    *'uname -m'*) printf 'x86_64' ;;
    *localtime*) printf 'Etc/UTC' ;;
    *default/locale*) printf 'C.UTF-8' ;;
    *meminfo*) printf '1024' ;;
    esac
}

verdict() {
    HOST_OS_NAME="$1"
    CLOSED_CODE="$2"
    NETWORK_LINE="$3"
    IT_FAIL=0
    run_system_api >"$TD/out" 2>&1
    echo "$IT_FAIL"
}

echo "== the system-api phase passes on matching host facts and fails on each wrong one =="
failed=0
network='pithead_host_network_receive_bytes_total{interface="eth0"} 1'
check() {
    local label="$1" want="$2" got="$3"
    if [ "$want" = pass ] && [ "$got" = 0 ]; then
        echo "ok: $label"
    elif [ "$want" = fail ] && [ "$got" != 0 ]; then
        echo "ok: $label"
    else
        echo "FAIL: $label (failures: $got)"
        cat "$TD/out"
        failed=1
    fi
}
check "matching facts pass" pass "$(verdict Ubuntu 404 "$network")"
check "a container's own os-release fails" fail "$(verdict 'Debian GNU/Linux' 404 "$network")"
check "a route left open in dashboard mode fails" fail "$(verdict Ubuntu 200 "$network")"
check "a missing network family fails" fail "$(verdict Ubuntu 404 '')"
check "an address in a label fails" fail "$(verdict Ubuntu 404 'pithead_host_network_receive_bytes_total{interface="192.168.9.10"} 1')"
exit "$failed"
