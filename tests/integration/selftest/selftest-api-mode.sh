#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
export INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-api-mode.sh
source "$HERE/../lib/run-api-mode.sh"
TD="$(mktemp -d)"
trap 'rm -rf "$TD"' EXIT
OUT_DIR="$TD"
BASELINE_CONFIG='{"dashboard":{"mode":"dashboard"}}'

push_config() {
    printf '%s\n' "$1" >>"$TD/pushed"
    printf '%s' "$1" | jq -r '.dashboard.mode' >"$TD/mode"
}
pithead() { :; }
wait_status_ok() { :; }
wait_for() { :; }
service_state() { echo "running healthy"; }
env_on_box() {
    case "$1" in
    DASHBOARD_MODE) cat "$TD/mode" 2>/dev/null || echo dashboard ;;
    HOST_IP) echo bench.invalid ;;
    esac
}
rx() {
    cat >/dev/null
    case "$1" in
    *pithead-boot-health*) printf '{"sync":{}}\n200' ;;
    */api/state*) printf '200' ;;
    *) printf '%s' "$ROOT_CODE" ;;
    esac
}

verdict() {
    ROOT_CODE="$1"
    IT_FAIL=0
    : >"$TD/pushed"
    run_api_mode >"$TD/out" 2>&1
    echo "$IT_FAIL"
}

echo "== the api-mode phase passes headless and fails on a served UI =="
failed=0
check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "not ok - $1: expected [$3], got [$2]"
        failed=1
    fi
}

check "a headless answer passes every row" "$(verdict 404)" 0
check "a served UI fails exactly the / row" "$(verdict 200)" 1
verdict 404 >/dev/null
check "the phase applies api mode, then the baseline" \
    "$(jq -r '.dashboard.mode' "$TD/pushed" | tr '\n' ' ')" "api dashboard "
exit "$failed"
