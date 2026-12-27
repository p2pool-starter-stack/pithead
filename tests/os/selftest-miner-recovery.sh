#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-/tmp}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/miner-recovery.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/stack" "$work/python/mining_dashboard/helper"
cat >"$work/bin/systemctl" <<'SH'
#!/bin/bash
case "$*" in
'is-active --quiet xmrig.service') [ "$MINER_ACTIVE" = true ] ;;
'--no-block try-restart xmrig.service')
    flock -n "${PITHEAD_LOCK_FILE:-$PITHEAD_DIR/.pithead.lock}" true && echo restart-unlocked >>"$RECOVERY_CALLS"
    echo restart >>"$RECOVERY_CALLS"
    exit "${RESTART_RC:-0}"
    ;;
*) exit 99 ;;
esac
SH
cat >"$work/bin/podman" <<'SH'
#!/bin/bash
if [ "$1" = inspect ]; then
    [ "${INSPECT_FAIL:-0}" = 0 ] || exit 1
    if [ -n "${PROXY_STARTED_AT_FILE:-}" ] && [ -f "$PROXY_STARTED_AT_FILE" ]; then
        PROXY_STARTED_AT=$(cat "$PROXY_STARTED_AT_FILE")
    fi
    [ -n "${PROXY_STARTED_AT:-}" ] || exit 1
    printf '%s\n' "$PROXY_STARTED_AT"
    exit 0
fi
[ "$1 $2 $3 $4 $5 $6" = 'exec -i dashboard python - fixture-local' ] || exit 99
shift 5
flock -n "${PITHEAD_LOCK_FILE:-$PITHEAD_DIR/.pithead.lock}" true || echo lock-held-during-read >>"$RECOVERY_CALLS"
if [ -e "${HOLD_FLAG:-/nonexistent}" ]; then
    flock "$PITHEAD_DIR/.pithead.lock" bash -c 'touch "$1.ready"; while [ -e "$1" ]; do sleep 0.05; done' _ "$HOLD_FLAG" </dev/null >/dev/null 2>&1 &
    until [ -e "$HOLD_FLAG.ready" ]; do sleep 0.05; done
fi
[ "${API_FAIL:-0}" = 0 ] || exit 1
exec python3 - "$@"
SH
cat >"$work/python/mining_dashboard/helper/http.py" <<'PY'
import json
import os
import time
class Response:
    def raise_for_status(self):
        if os.environ.get("HTTP_FAIL") == "1":
            raise RuntimeError("unavailable")
    def json(self):
        return json.loads(os.environ["PROXY_WORKERS"])
def bounded_get(url, headers, timeout):
    assert url == "http://xmrig-proxy:3344/1/workers"
    hold = os.environ.get("PROXY_HOLD")
    if hold:
        with open(hold, "w") as marker:
            marker.write("reading")
        while os.path.exists(hold):
            time.sleep(0.05)
    assert headers == {"Authorization": "Bearer fixture-token"}
    assert timeout == 5
    return Response()
PY
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH" PYTHONPATH="$work/python"
export PITHEAD_DIR="$work/stack" PITHEAD_MINER_RECOVERY_STATE="$work/state"
export PITHEAD_MINER_RECOVERY_UPTIME="$work/uptime" RECOVERY_CALLS="$work/calls"
export PITHEAD_MINER_RECOVERY_HEALTHY_RECHECK=0 MINER_ACTIVE=true PROXY_AUTH_TOKEN=fixture-token PROXY_WORKERS='{"mode":"rig_id","workers":[]}'
export PROXY_HOST=xmrig-proxy PROXY_API_PORT=3344
export PITHEAD_MINER_RECOVERY_CONFIG="$work/worker.json"
printf '{"pools":[{"user":"fixture-local"}]}\n' >"$work/worker.json"
printf '{"local_miner":{"enabled":true}}\n' >"$work/stack/config.json"
tick() {
    printf '%s.00 0\n' "$1" >"$work/uptime"
    bash "$ROOT/os/overlay/pithead-miner-recovery" >"$work/output"
}
no_restart() { [ ! -s "$work/calls" ]; }
rm -f "$work/stack/.pithead.lock"
tick 100
[ "$(stat -c %a "$work/stack/.pithead.lock" 2>/dev/null || stat -f %Lp "$work/stack/.pithead.lock")" = 644 ]
tick 399
no_restart
tick 400
[ "$(cat "$work/calls")" = restart ]
grep -Fq 'disconnected for 300 seconds; restarting xmrig' "$work/output"
[ ! -e "$work/state" ]
rm "$work/calls"
tick 401
tick 700
no_restart
rm -f "$work/state"
export PROXY_STARTED_AT=1000
tick 1100
[ "$(cat "$work/state")" = 1100 ]
[ "$(cat "$work/state.proxy")" = 1000 ]
tick 1249
tick 1250
no_restart
export PROXY_STARTED_AT=2000
export HOLD_FLAG="$work/hold"
touch "$HOLD_FLAG"
printf '1255.00 0\n' >"$work/uptime"
timeout 20 bash "$ROOT/os/overlay/pithead-miner-recovery" >"$work/output"
no_restart
[ "$(cat "$work/state.proxy")" = 1000 ]
rm "$HOLD_FLAG"
until flock -n "$work/stack/.pithead.lock" true; do sleep 0.05; done
unset HOLD_FLAG
tick 1260
[ "$(cat "$work/calls")" = restart ]
grep -Fq 'proxy was recreated while the miner was disconnected; restarting xmrig' "$work/output"
[ ! -e "$work/state" ]
[ "$(cat "$work/state.proxy")" = 2000 ]
rm "$work/calls"
export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-local","fixture",1]]}'
tick 1300
no_restart
[ ! -e "$work/state" ]
export PROXY_STARTED_AT=3000
tick 1310
no_restart
[ "$(cat "$work/state.proxy")" = 3000 ]
export PROXY_WORKERS='{"mode":"rig_id","workers":[]}'
tick 1320
no_restart
[ "$(cat "$work/state")" = 1320 ]
export PROXY_STARTED_AT_FILE="$work/proxy-id"
printf '4000\n' >"$work/proxy-id"
export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-local","fixture",1]]}'
tick 3000
no_restart
[ "$(cat "$work/state.proxy")" = 4000 ]
export PROXY_HOLD="$work/recreate"
bash "$ROOT/os/overlay/pithead-miner-recovery" >"$work/output" &
bg=$!
bg_end=$((SECONDS + 20))
until [ -e "$PROXY_HOLD" ]; do
    [ "$SECONDS" -lt "$bg_end" ] || {
        kill "$bg"
        exit 1
    }
    sleep 0.05
done
printf '5000\n' >"$work/proxy-id"
rm -f "$PROXY_HOLD"
wait "$bg"
no_restart
[ "$(cat "$work/state.proxy")" = 4000 ]
export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-rig","fixture",1]]}'
unset PROXY_HOLD
tick 3030
[ "$(cat "$work/calls")" = restart ]
grep -Fq 'proxy was recreated while the miner was disconnected; restarting xmrig' "$work/output"
[ "$(cat "$work/state.proxy")" = 5000 ]
[ ! -e "$work/state" ]
export PROXY_STARTED_AT=6000
unset PROXY_STARTED_AT_FILE
rm -f "$work/state" "$work/state.proxy" "$work/calls"
export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-local","fixture",1]]}'
tick 3100
no_restart
[ "$(cat "$work/state.proxy")" = 6000 ]
export HTTP_FAIL=1
export PROXY_STARTED_AT=7000
tick 3130
no_restart
[ "$(cat "$work/state.proxy")" = 6000 ]
unset HTTP_FAIL
export PROXY_WORKERS='{"mode":"rig_id","workers":[]}'
rm -f "$work/state"
tick 3160
[ "$(cat "$work/calls")" = restart ]
grep -Fq 'proxy was recreated while the miner was disconnected; restarting xmrig' "$work/output"
[ "$(cat "$work/state.proxy")" = 7000 ]
rm -f "$work/state" "$work/state.proxy" "$work/calls"
unset PROXY_STARTED_AT
export PROXY_WORKERS='{"mode":"rig_id","workers":[]}'
export INSPECT_FAIL=1
rm -f "$work/state" "$work/state.proxy"
tick 1400
[ ! -e "$work/state.proxy" ]
[ "$(cat "$work/state")" = 1400 ]
tick 1699
no_restart
tick 1700
[ "$(cat "$work/calls")" = restart ]
grep -Fq 'disconnected for 300 seconds; restarting xmrig' "$work/output"
rm -f "$work/state" "$work/state.proxy" "$work/calls"
unset INSPECT_FAIL PROXY_STARTED_AT
for condition in active disabled rig busy custom-busy api http missing malformed string boolean negative connected; do
    tick 1000
    case "$condition" in
    active) export MINER_ACTIVE=false ;;
    disabled) printf '{"local_miner":{"enabled":false}}\n' >"$work/stack/config.json" ;;
    rig) echo rig >"$work/stack/machine-role" ;;
    busy)
        exec 8>"$work/stack/.pithead.lock"
        flock 8
        ;;
    custom-busy)
        export PITHEAD_LOCK_FILE="$work/custom.lock"
        exec 8>"$PITHEAD_LOCK_FILE"
        flock 8
        ;;
    api) export API_FAIL=1 ;;
    http) export HTTP_FAIL=1 ;;
    missing) export PROXY_WORKERS='{}' ;;
    malformed) export PROXY_WORKERS='invalid' ;;
    string) export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-local","fixture","0"]]}' ;;
    boolean) export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-local","fixture",false]]}' ;;
    negative) export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-local","fixture",-1]]}' ;;
    connected) export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-local","fixture",1],["fixture-rig","fixture",1]]}' ;;
    esac
    tick 1400
    no_restart
    case "$condition" in api | http | missing | malformed | string | boolean | negative) [ "$(cat "$work/state")" = 1000 ] ;; *) [ ! -e "$work/state" ] ;; esac
    export MINER_ACTIVE=true PROXY_WORKERS='{"mode":"rig_id","workers":[]}'
    unset API_FAIL HTTP_FAIL
    rm -f "$work/stack/machine-role" "$work/state"
    printf '{"local_miner":{"enabled":true}}\n' >"$work/stack/config.json"
    if [ "$condition" = busy ] || [ "$condition" = custom-busy ]; then
        flock -u 8
        exec 8>&-
    fi
    tick 1500
    no_restart
    rm -f "$work/state"
    unset PITHEAD_LOCK_FILE
done
for workers in '[["fixture-rig","fixture",1]]' '[["fixture-local","fixture",0],["fixture-rig","fixture",1]]'; do
    export PROXY_WORKERS="{\"mode\":\"rig_id\",\"workers\":$workers}"
    tick 1600
    tick 1899
    no_restart
    tick 1900
    [ "$(cat "$work/calls")" = restart ]
    rm "$work/calls"
done
printf '{"pools":[{"user":"fixture-local","rig-id":"fixture-id"}]}\n' >"$work/worker.json"
export PROXY_WORKERS='{"mode":"rig_id","workers":[["fixture-id","fixture",1]]}'
tick 1600
tick 1900
no_restart
export PROXY_WORKERS='{"mode":"user","workers":[["fixture-local","fixture",1]]}'
tick 1600
tick 1900
no_restart
export PROXY_WORKERS='{"mode":"none","workers":[]}'
tick 1600
tick 1900
no_restart
printf '{"pools":[{"user":"fixture-local"}]}\n' >"$work/worker.json"
export PROXY_WORKERS='{"mode":"rig_id","workers":[]}'
echo 9999 >"$work/state"
tick 2000
no_restart
[ "$(cat "$work/state")" = 2000 ]
echo invalid >"$work/state"
tick 2001
no_restart
export RESTART_RC=1
if tick 2301; then
    echo 'FAIL: restart failure hidden'
    exit 1
fi
[ -e "$work/state" ]
unset RESTART_RC
rm -f "$work/state" "$work/calls"
tick 2500
export HOLD_FLAG="$work/hold"
touch "$HOLD_FLAG"
printf '2800.00 0\n' >"$work/uptime"
timeout 20 bash "$ROOT/os/overlay/pithead-miner-recovery" >"$work/output"
no_restart
[ ! -e "$work/state" ]
rm "$HOLD_FLAG"
until flock -n "$work/stack/.pithead.lock" true; do sleep 0.05; done
unset HOLD_FLAG
for name in pithead-miner-recovery.service pithead-miner-recovery.timer; do
    grep -Fq "$name" "$ROOT/os/rootfs/Dockerfile"
done
grep -Fq '/usr/local/sbin/pithead-miner-recovery' "$ROOT/os/rootfs/Dockerfile"
grep -Fq 'ExecStart=/usr/local/sbin/pithead-miner-recovery' "$ROOT/os/overlay/pithead-miner-recovery.service"
grep -Fq 'OnUnitInactiveSec=30s' "$ROOT/os/overlay/pithead-miner-recovery.timer"
printf '%s\n' 'PASS: miner recovery debounce, proxy-recreation fast restart, identity bracket, refusals, decoder, failure and image wiring'

# shellcheck source=tests/os/appliance-miner-recovery-leg.sh
source "$ROOT/tests/os/appliance-miner-recovery-leg.sh"
T3375="$work/strand"
mkdir "$T3375"
TABLE=true
nft() {
    case "$*" in
    'list table ip pithead_t3375') [ "$TABLE" = true ] ;;
    'delete table ip pithead_t3375') TABLE=false ;;
    *) return 99 ;;
    esac
}
miner_cleanup
[ "$TABLE" = false ] && [ ! -e "$T3375" ]
miner_delete_table
jq() { echo 3333; }
ss() { :; }
rc=0
miner_arm >"$work/skip" || rc=$?
[ "$rc" = 77 ] && grep -Fq 'SKIP: by-design' "$work/skip"
[ ! -e "$T3375" ] && [ "$TABLE" = false ]

journalctl() { printf '%s\n' 'fixture guest journal'; }
timeout() {
    if [ "$1" = 10 ]; then
        shift
        "$@"
    else
        command timeout "$@"
    fi
}
systemctl() {
    case "$*" in
    *MainPID*) echo 123 ;;
    *LoadState*) echo not-found ;;
    *) return 0 ;;
    esac
}
ss() { echo 'LISTEN 0 8 127.0.0.1:3333 0.0.0.0:*'; }
systemd-run() { touch "$T3375/ready" "$work/watcher-started"; }
nft() {
    case "$*" in
    '-f -')
        cat >/dev/null
        [ -e "$work/watcher-started" ] || return 99
        touch "$work/table"
        return 1
        ;;
    'list table ip pithead_t3375') [ -e "$work/table" ] ;;
    'delete table ip pithead_t3375')
        rm "$work/table"
        touch "$work/deleted"
        ;;
    *) return 99 ;;
    esac
}
rm -f "$work/deleted"
if (miner_guest_dispatch arm); then
    echo 'FAIL: failed nft arming passed'
    exit 1
fi
[ -e "$work/deleted" ] && [ ! -e "$work/table" ] && [ ! -e "$T3375" ]
mkdir "$T3375"
touch "$work/table"
rm "$work/deleted"
sleep() { SECONDS=$((SECONDS + 601)); }
if (miner_guest_dispatch verdict old); then
    echo 'FAIL: missing strand passed'
    exit 1
fi
[ -e "$work/deleted" ] && [ ! -e "$work/table" ] && [ ! -e "$T3375" ]
printf '%s\n' 'PASS: real arming/verdict failures delete the table; unavailable injection is a skip'
mkdir "$T3375"
touch "$T3375/watcher" "$T3375/leg.sh" "$work/table"
echo pithead-miner-recovery.timer >"$T3375/paused"
systemctl() {
    case "$*" in
    *LoadState*) echo loaded ;;
    'stop pithead-t3375-watcher.service') return 1 ;;
    'is-active --quiet pithead-t3375-watcher.service') return 0 ;;
    'start pithead-miner-recovery.timer') return 1 ;;
    *) return 99 ;;
    esac
}
if miner_cleanup; then
    echo 'FAIL: failed watchdog shutdown passed'
    exit 1
fi
[ -e "$T3375/leg.sh" ] && [ -e "$T3375/paused" ]
if miner_watch_restore; then
    echo 'FAIL: failed paused-unit restore passed'
    exit 1
fi
[ -e "$T3375/paused" ]
printf '%s\n' 'PASS: failed watchdog restoration retains its control files'
export PITHEAD_MINER_RECOVERY_BIN="$work/recovery-bin"
printf '%s\n' 'printf proxy was recreated marker' >"$work/recovery-bin"
mkdir -p "$T3375"
printf '0\n' >"$T3375/backup-at"
journalctl() { printf '%s\n' 'pithead-t3375: nothing relevant'; }
rc=0
out=$(miner_fastpath_receipt) || rc=$?
[ "$rc" = 1 ]
[ "$out" = 'pithead-t3375: fastpath_restart=missing timer_restart=absent' ]
journalctl() {
    printf '%s\n' 'pithead-miner-recovery: active local miner disconnected for 300 seconds; restarting xmrig'
}
rc=0
out=$(miner_fastpath_receipt) || rc=$?
[ "$rc" = 1 ]
[ "$out" = 'pithead-t3375: fastpath_restart=missing timer_restart=observed' ]
journalctl() {
    printf '%s\n' \
        'pithead-miner-recovery: local miner proxy was recreated while the miner was disconnected; restarting xmrig' \
        'pithead-miner-recovery: active local miner disconnected for 300 seconds; restarting xmrig'
}
out=$(miner_fastpath_receipt)
[ "$out" = 'pithead-t3375: fastpath_restart=observed timer_restart=observed' ]
journalctl() {
    printf '%s\n' 'pithead-miner-recovery: local miner proxy was recreated while the miner was disconnected; restarting xmrig'
}
out=$(miner_fastpath_receipt)
[ "$out" = 'pithead-t3375: fastpath_restart=observed timer_restart=absent' ]
printf '%s\n' 'no fastpath marker here' >"$work/recovery-bin"
miner_fastpath_receipt
unset PITHEAD_MINER_RECOVERY_BIN
printf '%s\n' 'PASS: receipt distinguishes fastpath and timer restarts'
