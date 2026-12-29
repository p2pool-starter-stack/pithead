#!/usr/bin/env bash
# Exercise the target probe with fake Docker/API, including failure and signal cleanup.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-pool-sync-fault.sh
source "$HERE/../lib/run-pool-sync-fault.sh"
td=$(mktemp -d "${TMPDIR:-${RUNNER_TEMP:-/tmp}}/selftest-p2pool-sync.XXXXXX")
trap 'rm -rf -- "$td"' EXIT
mkdir "$td/bin"
p2pool_sidechain_sync_snippet >"$td/probe.sh"
cat >"$td/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
    'compose stop p2pool')
        rm "$STATE/running"
        [ "$CASE" != stop-fails ] || exit 1
        if [ "$CASE" = interrupted ]; then kill -TERM "$PPID"; fi ;;
    'compose start p2pool') touch "$STATE/running" ;;
    'compose restart dashboard') touch "$STATE/restarted" ;;
    'exec dashboard python3 -c'*)
        case "$6" in
            DELETE*) cat "$STATE/rows" && echo 0 >"$STATE/rows" && echo 4 >"$STATE/count" ;;
            *MAX*) cat "$STATE/history" ;;
            SELECT*) cat "$STATE/rows" ;;
            *) exit 1 ;;
        esac ;;
    'compose ps --services --status running') [ ! -f "$STATE/running" ] || echo p2pool ;;
    'exec dashboard printenv DASHBOARD_PROXY_SECRET') echo fixture-secret ;;
    *) exit 1 ;;
esac
DOCKER
cat >"$td/bin/sudo" <<'SUDO'
#!/usr/bin/env bash
set -euo pipefail
shift # -n; everything following runs only inside this fixture's scratch directory.
if [ "$1" = cp ]; then
    [ ! -f "$STATE/running" ] || exit 1 # Both backup and restore must precede restart.
    if [ "$CASE" = backup-fails ] && [ "${5##*/}" = original ]; then exit 1; fi
    if [ "$CASE" = restore-fails ] && [ "${4##*/}" = original ]; then exit 1; fi
fi
exec "$@"
SUDO
cat >"$td/bin/date" <<'DATE'
#!/usr/bin/env bash
set -euo pipefail
n=$(cat "$STATE/clock")
echo "$n"
echo "$((n + 30))" >"$STATE/clock"
DATE
cat >"$td/bin/sleep" <<'SLEEP'
#!/usr/bin/env bash
exit 0
SLEEP
cat >"$td/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
[ ! -f "$STATE/running" ] || exit 1
[ "$1" = --header ] && [ "$(cat "${2#@}")" = 'X-Pithead-Proxy-Secret: fixture-secret' ] || exit 22
case "${*: -1}" in
    */overview.mjs)
        [ "$6" = -o ]
        if [ "$CASE" = missing-module ]; then
            echo unrelated >"$7"
        else
            echo 'P2Pool is syncing its sidechain' >"$7"
            for ((i=0; i<1000; i++)); do echo 'padding ensures the served module is fully downloaded'; done >>"$7"
        fi ;;
    */api/state)
        if [ "$CASE" = transient ] && [ ! -f "$STATE/first-api" ]; then touch "$STATE/first-api"; exit 1; fi
        height=$(jq -r '.pool_statistics.sidechainHeight' "$STATE/data dir/stats/pool/stats")
        [ "$height" -lt 14973050 ] ||
            jq -r '.pool_statistics | "\(.sidechainHeight) \(.sidechainDifficulty)"' "$STATE/data dir/stats/pool/stats" >>"$STATE/joined"
        syncing=false
        [ "$height" != 3 ] || syncing=true
        [ "$CASE" != pre-fix ] || syncing=false
        [ "$CASE" != sticky ] || syncing=true
        n=$(jq -r '.shares_found // 0' "$STATE/data dir/stats/local/stratum")
        [ -f "$STATE/seen" ] || echo "$n" >"$STATE/seen"
        delta=$((n - $(cat "$STATE/seen")))
        [ "$delta" -ge 0 ] || delta=0
        before=$(cat "$STATE/bootstrap")
        now=0
        [ "$height" -ge 2160 ] || now=1
        record=1
        [ "$before$now" = 00 ] || record=0
        case "$CASE:$before$now" in burst-recorded:11 | join-recorded:10) record=1 ;; esac
        [ "$CASE" != nothing-recorded ] || record=0
        count=$(($(cat "$STATE/count") + delta * record))
        echo $(($(cat "$STATE/rows") + delta * record)) >"$STATE/rows"
        echo "$now" >"$STATE/bootstrap"
        echo "$n" >"$STATE/seen"
        echo "$count" >"$STATE/count"
        if [ "$CASE" = missing-flag ]; then
            printf '{"pool":{"sidechain_height":%s},"shares_window":{"count":%s}}\n' "$height" "$count"
        else
            printf '{"pool":{"syncing":%s,"sidechain_height":%s},"shares_window":{"count":%s}}\n' "$syncing" "$height" "$count"
        fi
        if [ "$CASE" = raw-drift ]; then
            echo '{"pool_statistics":{"sidechainHeight":4}}' >"$STATE/data dir/stats/pool/stats"
        fi ;;
    *) exit 1 ;;
esac
CURL
chmod +x "$td/bin/"*
echo "== P2Pool syncing fault detects bootstrap and restores every return path =="
for CASE in success transient empty-history low-history floor-history burst-recorded join-recorded nothing-recorded pre-fix missing-flag sticky raw-drift missing-module stop-fails backup-fails restore-fails interrupted; do
    export CASE STATE="$td/$CASE"
    mkdir -p "$STATE/data dir/stats/pool" "$STATE/scratch"
    echo 0 >"$STATE/clock"
    touch "$STATE/running"
    # A different, real-looking file must come back byte-for-byte, with its mode preserved.
    echo '{"pool_statistics":{"hashRate":9000000,"sidechainHeight":14000000}}' >"$STATE/original"
    cp "$STATE/original" "$STATE/data dir/stats/pool/stats"
    chmod 600 "$STATE/data dir/stats/pool/stats"
    mkdir -p "$STATE/data dir/stats/local"
    echo '{"shares_found":7,"last_share_found_time":1}' >"$STATE/stratum-original"
    cp "$STATE/stratum-original" "$STATE/data dir/stats/local/stratum"
    chmod 600 "$STATE/data dir/stats/local/stratum"
    echo 4 >"$STATE/count"
    echo 0 >"$STATE/rows"
    echo 0 >"$STATE/bootstrap"
    history=330000000 joined=330000000
    case "$CASE" in
    empty-history) history=0 joined=25000000 ;;
    low-history) history=24999999 joined=25000000 ;;
    floor-history) history=25000001 joined=25000001 ;;
    esac
    echo "$history" >"$STATE/history"
    rc=0
    PATH="$td/bin:$PATH" TMPDIR="$STATE/scratch" bash "$td/probe.sh" "$STATE/data dir" >"$STATE/log" 2>&1 || rc=$?
    [ -f "$STATE/running" ]
    if [ "$CASE" = restore-fails ]; then
        [ "$rc" -ne 0 ]
        [ -n "$(ls -A "$STATE/scratch")" ]
        [ "$(grep -c 'original stats restored' "$STATE/log")" = 0 ]
        continue
    fi
    cmp -s "$STATE/original" "$STATE/data dir/stats/pool/stats"
    [ "$(stat -c %a "$STATE/data dir/stats/pool/stats")" = 600 ]
    cmp -s "$STATE/stratum-original" "$STATE/data dir/stats/local/stratum"
    [ "$(stat -c %a "$STATE/data dir/stats/local/stratum")" = 600 ]
    [ -z "$(ls -A "$STATE/scratch")" ]
    [ "$(cat "$STATE/rows")" = 0 ]
    if [ "$CASE" = success ] || [ "$CASE" = transient ] || [[ "$CASE" == *-history ]]; then
        [ "$rc" -eq 0 ]
        for height in 14973050 14973051 14973052; do
            grep -Fxq "$height $joined" "$STATE/joined"
        done
        grep -Fxq 'p2pool-sync: bootstrap syncing=true with raw height 3' "$STATE/log"
        grep -Fxq 'p2pool-sync: served overview contains sidechain sync message' "$STATE/log"
        grep -Fxq 'p2pool-sync: synced stats clear syncing=false' "$STATE/log"
        grep -Fxq 'p2pool-share: 75 low-difficulty bootstrap shares add nothing to shares in window' "$STATE/log"
        grep -Fxq 'p2pool-share: shares counted while joining the sidechain are not recorded' "$STATE/log"
        grep -Fxq 'p2pool-share: a share on the joined sidechain is recorded' "$STATE/log"
        [ -f "$STATE/restarted" ]
    elif [[ "$CASE" == *-recorded ]]; then
        [ "$rc" -ne 0 ]
        case "$CASE" in
        burst-recorded) want='bootstrap burst: recorded 75 rows, want 0' ;;
        join-recorded) want='join poll: recorded 3 rows, want 0' ;;
        nothing-recorded) want='share on the joined sidechain: recorded 0 rows, want 1' ;;
        esac
        grep -Fxq "p2pool-share: $want" "$STATE/log"
        if [ "$CASE" = nothing-recorded ]; then
            [ ! -f "$STATE/restarted" ]
        else
            [ -f "$STATE/restarted" ]
        fi
    else
        [ "$rc" -ne 0 ]
    fi
done
echo 'selftest-p2pool-sync-fault: 17 cases passed (positive, empty history, low history, history at the floor, share burst, join, lost share, pre-fix, recovery, missing evidence, raw drift, preparation, restoration, signal)'

echo "== P2Pool syncing fault redacts failed target diagnostics before assertions =="
OUT_DIR="$td"
env_on_box() { printf '%s' "$td/data dir"; }
quote_arg() { printf '%q' "$1"; }
it_step() { :; }
rx() {
    cat >/dev/null
    echo secret-diagnostic
    return 1
}
redact() { sed 's/secret-diagnostic/REDACTED/g'; }
assert_rc() { [ "$2" = 1 ]; }
assert_contains() { [ "$2" = REDACTED ]; }
fault_p2pool_sidechain_sync
grep -Fxq REDACTED "$OUT_DIR/p2pool-sidechain-sync.log"
echo 'selftest-p2pool-sync-fault: failed target diagnostics redacted before assertions'
