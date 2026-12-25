#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/api-poll-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2034
OS_RUN_SUITE=1 SCRIPT_DIR="$ROOT/tests/os"
# shellcheck source=tests/os/phases/api-poll.sh
source "$ROOT/tests/os/phases/api-poll.sh"
ok() { printf '%s\n' "$*" >>"$work/pass"; }
bad() { printf '%s\n' "$*" >>"$work/fail"; }
_phase_provision_initial() { return "${provision_rc:-0}"; }
_ssh() {
    [ "$SSH_TIMEOUT" = 11400 ] && [ "$1" = 'timeout 11100 bash -s' ] || return 99
    cat >"$work/guest-script"
    return "${guest_rc:-0}"
}
phase_api_poll
[ ! -e "$work/fail" ]
cmp "$ROOT/tests/os/api-poll-guest.sh" "$work/guest-script"
grep -q '#4887' "$work/pass"
rm "$work/guest-script"
provision_rc=1
if phase_api_poll; then exit 1; fi
[ ! -e "$work/guest-script" ]
provision_rc=0 guest_rc=1
SSH_ERR="$work/ssh-err"
echo 'API poll guest failed at dashboard-stopped (line 1, exit 1)' >"$SSH_ERR"
phase_api_poll >"$work/phase-output"
grep -q 'Guest stderr: API poll guest failed at dashboard-stopped' "$work/phase-output"
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 2 ]

mkdir "$work/bin"
cat >"$work/bin/date" <<'FAKE'
#!/usr/bin/env bash
cat "$FAKE/clock"
FAKE
cat >"$work/bin/sleep" <<'FAKE'
#!/usr/bin/env bash
echo $(($(cat "$FAKE/clock") + $1)) >"$FAKE/clock"
FAKE
cat >"$work/bin/docker" <<'FAKE'
#!/usr/bin/env bash
app="$REPO/dashboard/mining_dashboard"
case "$*" in
compose*)
    [ "$PITHEAD_REGISTRY/$STACK_VERSION/$PITHEAD_VERSION" = localhost:5000/p/v9.9.9/9.9.9 ] || exit 1
    ttl=20
    for arg in "$@"; do
        case "$arg" in
        */before.yml | */after.yml)
            grep -q 'DASHBOARD_FAIL_CLOSED=true' "$arg" || exit 1
            src=$(sed -n 's/^ *- \(.*\):\/app.*containers.py:ro$/\1/p' "$arg")
            ttl=$(sed -n 's/^HEALTH_CACHE_TTL_SEC = //p' "$src")
            python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "${src%/*}/data_service.py" || exit 1
            ;;
        esac
    done
    echo "$ttl" >"$FAKE/ttl"
    echo up >"$FAKE/dashboard"
    ;;
"exec dashboard cat "*) cat "$app/${4#/app/mining_dashboard/}" ;;
"exec dashboard python3 -c "*) cat "$FAKE/ttl" ;;
"exec -i dashboard python3 -") printf 'dashboard healthy\ntor %s\n' "${COLLECTOR:-healthy}" ;;
"stop dashboard") [ "${BOUNCE:-0}" = 1 ] || echo down >"$FAKE/dashboard" ;;
"stop docker-proxy docker-control") echo down >"$FAKE/proxy" ;;
"start docker-proxy docker-control") echo up >"$FAKE/proxy" ;;
ps*) printf 'dashboard\ntor\nwallet-rpc\n' ;;
inspect*State.Running*)
    f=dashboard
    [ "$2" = dashboard ] || f=proxy
    [ "$(cat "$FAKE/$f")" = up ] && echo true || echo false
    ;;
inspect*Config.Image*) echo localhost:5000/p/pithead-dashboard:v9.9.9 ;;
inspect*Config.Env*) printf 'PITHEAD_VERSION=9.9.9\nNTFY_TOKEN=x\n' ;;
inspect*Health*) echo healthy ;;
*) exit 64 ;;
esac
FAKE
cat >"$work/bin/journalctl" <<'FAKE'
#!/usr/bin/env bash
[ "${JOURNAL_BROKEN:-0}" = 0 ] || [ "$(cat "$FAKE/dashboard")" = up ] || exit 1
echo 'Started podman.service - Podman API Service.'
if [ "$(cat "$FAKE/dashboard")" = up ]; then
    n=6
    [ "$(cat "$FAKE/ttl")" = 0 ] || n=${AFTER:-3}
    for ((i = 0; i < n; i++)); do
        echo '@ - - [21/Dec/2026:02:22:37 +0000] "GET /containers/tor/json HTTP/1.1" 200 8599 "" "Python/3.11 aiohttp/3.14.5"'
        echo '@ - - [21/Dec/2026:02:22:37 +0000] "GET /containers/caddy/json HTTP/1.1" 200 7963 "" "Python/3.11 aiohttp/3.14.5"'
    done
fi
[ "$(cat "$FAKE/proxy")" != up ] || echo '@ - - [21/Dec/2026:02:22:56 +0000] "GET /_ping HTTP/1.1" 200 2 "" "Wget"'
FAKE
chmod +x "$work/bin/"*
export REPO="$ROOT" FAKE="$work/state"
guest() {
    rm -rf "$FAKE" "$work/stack"
    mkdir "$FAKE" "$work/stack"
    echo 1000 >"$FAKE/clock"
    echo up | tee "$FAKE/dashboard" >"$FAKE/proxy"
    env "$@" PATH="$work/bin:$PATH" API_POLL_STACK_DIR="$work/stack" \
        bash -s <"$ROOT/tests/os/api-poll-guest.sh" >"$work/out" 2>"$work/err"
}
refuses() {
    local want=$1
    shift
    if guest "$@"; then
        echo "selftest-api-poll: guest passed with $*" >&2
        exit 1
    fi
    grep -q "$want" "$work/err" || {
        cat "$work/err" >&2
        exit 1
    }
    [ "$(cat "$FAKE/dashboard" "$FAKE/proxy" | tr '\n' ' ')" = 'up up ' ]
    [ "$(cat "$FAKE/ttl")" = 20 ]
    [ -z "$(ls -A "$work/stack")" ]
}
guest A=1 || {
    cat "$work/out" "$work/err" >&2
    exit 1
}
grep -q 'before window=3600s inspect=12 sweeps=6 ping=1 service_starts=1' "$work/out"
grep -q 'after window=3600s inspect=6 sweeps=3 ' "$work/out"
grep -q 'after .*GET /_ping client=Wget' "$work/out"
grep -q 'GET /containers/tor/json client=Python/3.11 aiohttp' "$work/out"
grep -q 'wallet-rpc podman=healthy dashboard=unmonitored' "$work/out"
grep -q 'api-poll: PASS' "$work/out"
[ -z "$(ls -A "$work/stack")" ]
refuses 'did not cut the sweeps' AFTER=6
refuses 'came back during its stopped window' BOUNCE=1
refuses 'failed at dashboard-stopped' JOURNAL_BROKEN=1
refuses 'failed at podman-health' COLLECTOR=none
echo 'selftest-api-poll: PASS'
