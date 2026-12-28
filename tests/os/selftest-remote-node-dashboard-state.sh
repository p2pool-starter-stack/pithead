#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export scratch
OS_RUN_SUITE=1
# shellcheck source=tests/os/phases/update-remote-node-leg.sh
source "$HERE/phases/update-remote-node-leg.sh" || exit $?
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
ok() { printf 'ok: %s\n' "$*" >>"$scratch/rows"; }
bad() { printf 'bad: %s\n' "$*" >>"$scratch/rows"; }
date() { cat "$scratch/clock"; }
sleep() { printf '%s\n' "$(($(cat "$scratch/clock") + $1))" >"$scratch/clock"; }
_ssh() { PATH="$scratch/bin:$PATH" bash -c "${1//\/data\/pithead/$scratch}"; }

mkdir "$scratch/bin"
cat >"$scratch/bin/curl" <<'STUB'
#!/usr/bin/env bash
header='' fail_on_error=0 format='' discard=0
while [ "$#" -gt 0 ]; do
    case "$1" in
    --header) [ "$2" = @- ] && header=$(cat); shift ;;
    -f) fail_on_error=1 ;;
    -w) format=$2; shift ;;
    -o) discard=1; shift ;;
    --max-time) shift ;;
    esac
    shift
done
code=403
[ "$header" != "X-Pithead-Proxy-Secret: planted" ] || code=200
[ "$code" = 200 ] || [ "$fail_on_error" = 0 ] || exit 22
[ "$code" != 200 ] || [ "$discard" = 1 ] || cat "$scratch/state.json"
printf '%s' "${format/'%{http_code}'/$code}"
STUB
printf '#!/bin/sh\nexit 0\n' >"$scratch/bin/docker"
chmod +x "$scratch/bin/curl" "$scratch/bin/docker"

run_row() {
    printf 'REMOTE_NODE_MIGRATION=monero\n%s\n' "$1" >"$scratch/.env"
    printf '%s\n' "$2" >"$scratch/state.json"
    printf '1000\n' >"$scratch/clock"
    : >"$scratch/rows"
    _update_remote_node_dashboard_row >"$scratch/diag"
}
down='{"monero":{"health":{"level":"red","reasons":["hostname no longer allowed, use an IP literal (monero.remote.host)"]}}}'

run_row 'DASHBOARD_PROXY_SECRET=planted' "$down"
[ "$(cat "$scratch/rows")" = 'ok: leg 6: the dashboard state reports the Monero node down with the migration message' ] ||
    fail "the row did not pass with the guest's proxy secret: $(cat "$scratch/rows" "$scratch/diag")"
[ "$(cat "$scratch/clock")" = 1000 ] || fail 'the row waited although the first answer was right'

for case in "$down" "${down/red/green}" "${down/hostname no longer allowed/0 outgoing peers}"; do
    secret=DASHBOARD_PROXY_SECRET=planted
    code=200
    [ "$case" != "$down" ] || secret='' code=403
    run_row "$secret" "$case"
    [ "$(cat "$scratch/rows")" = 'bad: leg 6: the dashboard state carries no migration message for the Monero node (5 min bound)' ] ||
        fail "the row did not fail for HTTP $code: $(cat "$scratch/rows")"
    [ "$(cat "$scratch/clock")" = 1300 ] || fail 'the poll did not stop at its 300 s bound'
    grep -qF "api-state-http=$code" "$scratch/diag" || fail "the diagnostics do not name HTTP $code: $(cat "$scratch/diag")"
    ! grep -qF planted "$scratch/diag" || fail 'the diagnostics print the proxy secret'
done
printf 'selftest-remote-node-dashboard-state: 4 cases passed\n'
