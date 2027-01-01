#!/usr/bin/env bash
#
# Drive the integration mini-stack (issue #54, tier 3) through the control-plane state machine
# and assert the REAL dashboard holds/releases and rejects/readmits the REAL miner containers,
# driven by the controllable fakes. Needs docker (compose v2). Runs in CI; also `make
# test-mini-stack`.
#
# Scenarios:
#    1. boot syncing              → dashboard HOLDS itest-p2pool + itest-xmrig-proxy (#35)
#    2. monerod synced, Tari not  → still HELD (the gate needs both required chains)
#    3. both chains synced        → dashboard RELEASES them
#    +. healthchecks (#79)        → REAL loop fires a liveness heartbeat to the fake-hc receiver
#                                   (pure dead-man's switch; node-health alerting is Telegram #121)
#    4. Tari down (required)      → dashboard REJECTS workers (stops itest-xmrig-proxy) (#31)
#    5. Tari back                 → dashboard READMITS workers
#    6. monerod down              → dashboard REJECTS workers (#31/#564)
#    +. alert sinks (#2263)       → Telegram, webhook, and ntfy receive the real down edge
#    7. monerod back              → dashboard READMITS workers (#564)
#    8. monerod busy/mid-reorg    → dashboard REJECTS, then READMITS on recovery
#    9. monerod + Tari both down  → REJECTS; recovering only one does NOT readmit; both does
#   10. dashboard restart         → the one-way sync latch survives (#35 persistence)
#   11. Tari OPTIONAL, Tari down  → dashboard keeps mining, workers stay accepted (#562)
#   12. payout confirmation       → both wallet fakes reach /api/state and alert once (#2267)
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$HERE/docker-compose.fake.yml"
PASS=0
FAIL=0

c_ok() {
    PASS=$((PASS + 1))
    printf '  \033[1;32m✓\033[0m %s\n' "$1"
}
c_bad() {
    FAIL=$((FAIL + 1))
    printf '  \033[1;31m✗\033[0m %s\n      %s\n' "$1" "${2:-}"
}
log() { printf '\033[1;36m[mini-stack]\033[0m %s\n' "$1"; }

if ! docker compose version >/dev/null 2>&1; then
    echo "SKIP: docker compose not available"
    exit 0
fi

LOCK_FILE="$(mktemp)"
chmod 644 "$LOCK_FILE"
compose() { PITHEAD_LOCK_FILE="$LOCK_FILE" docker compose -f "$COMPOSE_FILE" "$@"; }
cstate() { docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null || echo "missing"; }
ctl() { curl -fsS --max-time 5 "$1" -d "$2" >/dev/null; } # POST JSON to a fake /control

# Poll a container until it reaches an expected state, or time out.
wait_state() { # wait_state <container> <expected-state> [timeout_s]
    local c="$1" want="$2" timeout="${3:-60}" end
    end=$(($(date +%s) + timeout))
    while :; do
        [ "$(cstate "$c")" = "$want" ] && return 0
        [ "$(date +%s)" -ge "$end" ] && return 1
        sleep 1
    done
}

assert_state() { # assert_state <label> <container> <expected> [timeout]
    if wait_state "$2" "$3" "${4:-60}"; then
        c_ok "$1 ($2 → $3)"
    else
        c_bad "$1" "$2 is '$(cstate "$2")', expected '$3'"
    fi
}

# Assert a container STAYS in a state for a window — proves the gate does NOT release/act
# prematurely (e.g. holds while only one required chain is synced). At UPDATE_INTERVAL=2 a
# few seconds spans multiple control-loop cycles.
assert_stays() { # assert_stays <label> <container> <state> <seconds>
    sleep "$4"
    if [ "$(cstate "$2")" = "$3" ]; then
        c_ok "$1 ($2 stays $3 for ${4}s)"
    else
        c_bad "$1" "$2 became '$(cstate "$2")', expected to stay '$3'"
    fi
}

# The fakes publish control ports to the Docker host. scripts/test-container.sh supplies the host alias because its loopback is the outer runner, not the daemon host (#2078); native runs use local.
HOST_ADDR="${PITHEAD_TEST_HOST:-127.0.0.1}"
# shellcheck source=tests/integration/mini-stack/control-roundtrip.sh
source "$HERE/control-roundtrip.sh"
# shellcheck source=tests/integration/mini-stack/upgrade-all-roundtrip.sh
source "$HERE/upgrade-all-roundtrip.sh"
set_monerod() { ctl "http://$HOST_ADDR:28081/control" "{\"mode\":\"$1\"}" || c_bad "set monerod $1" "control POST failed"; }
set_tari() { ctl "http://$HOST_ADDR:28152/control" "{\"mode\":\"$1\"}" || c_bad "set tari $1" "control POST failed"; }

# Healthchecks.io e2e (#79): the fake receiver records each ping path to /hc/pings.log. Poll it
# until an (extended-regex) pattern shows up, proving the REAL dashboard loop fired that request.
hc_pings() { compose exec -T fake-hc cat /tmp/pings.log 2>/dev/null; }
sink_requests() { compose exec -T fake-sink cat /tmp/requests.log 2>/dev/null; }

# wait_for_line <getter-fn> <log-name> <label> <ere-pattern> [timeout]: poll a fake's log (via its
# reader function) until a line matches, or time out. hc_pings/sink_requests are the two readers.
wait_for_line() {
    local getter="$1" logname="$2" label="$3" pat="$4" timeout="${5:-40}" end
    end=$(($(date +%s) + timeout))
    while :; do
        "$getter" | grep -Eq "$pat" && {
            c_ok "$label"
            return 0
        }
        [ "$(date +%s)" -ge "$end" ] && {
            c_bad "$label" "no line matching /$pat/ in the $logname log (got: $("$getter" | tr '\n' ' '))"
            return 1
        }
        sleep 1
    done
}
wait_hc() { wait_for_line hc_pings ping "$1" "$2" "${3:-40}"; }        # wait_hc <label> <pattern> [timeout]
wait_sink() { wait_for_line sink_requests sink "$1" "$2" "${3:-40}"; } # wait_sink <label> <pattern> [timeout]
wait_sink_alerts() {
    local timeout=40 end
    end=$(($(date +%s) + timeout))
    while :; do
        if sink_requests | python3 -c '
import json, sys
rows = [json.loads(line) for line in sys.stdin if line.strip()]
paths = {"/botitest-token/sendMessage", "/webhook", "/ntfy"}
alerts = [row for row in rows if row["method"] == "POST" and "Monero node is DOWN" in row["body"]]
assert paths == {row["path"] for row in alerts}
assert len(alerts) == len(paths)
ntfy = next(row for row in alerts if row["path"] == "/ntfy")
assert ntfy.get("headers", {}).get("Authorization") == "Bearer itest-token"
'; then
            c_ok "alert sinks: Telegram, webhook, and ntfy received the monerod-down alert"
            return 0
        fi
        [ "$(date +%s)" -ge "$end" ] && {
            c_bad "alert sinks: Telegram, webhook, and ntfy received the monerod-down alert" "$(sink_requests | tr '\n' ' ')"
            return 1
        }
        sleep 1
    done
}

# Poll until the dashboard's REAL process answers /api/state (it binds 127.0.0.1:8000 inside the
# container) — used after every boot/restart/recreate below, since the container reaching
# "running" says nothing about the python process inside it being ready yet.
wait_dashboard_api() { # wait_dashboard_api [tries]
    local tries="${1:-30}"
    for _ in $(seq 1 "$tries"); do
        compose exec -T dashboard python3 -c \
            "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/api/health', timeout=3)" >/dev/null 2>&1 && return 0
        sleep 2
    done
    return 1
}

teardown() {
    log "tearing down"
    if [ "$FAIL" -gt 0 ]; then
        compose logs --no-color dashboard 2>&1 | tail -300 || true
    fi
    compose --profile wallet-outage down -v --remove-orphans >/dev/null 2>&1 || true
    worker_upgrade_all_cleanup
    control_roundtrip_cleanup
    rm -f "$LOCK_FILE"
}
trap teardown EXIT

if ! control_roundtrip_setup; then
    c_bad "control fixture" "host-side sandbox setup failed"
    exit 1
fi
source "$HERE/run-payout-scenario.sh"
log "building images"
if ! compose build >/dev/null 2>&1; then
    c_bad "build" "docker compose build failed"
    exit 1
fi

log "starting the mini-stack (fakes boot mid-sync)"
compose up -d >/dev/null 2>&1

log "waiting for the dashboard API"
wait_dashboard_api && c_ok "dashboard API is up" || c_bad "dashboard API is up" "no /api/state after ~60s"
assert_payout_control_roundtrip
assert_svc_restart_control_roundtrip
assert_worker_upgrade_all

log "scenario 0: /api/state exposes a well-formed #170 topology + egress contract"
contract="$(
    compose exec -T dashboard python3 - <<'PY' 2>&1
import json
import os
import urllib.request

NODES = {"rigs", "browser", "xmrig-proxy", "caddy", "dashboard", "p2pool",
         "monerod", "tari", "docker", "host-time-sync", "host-updates", "host-containers",
         "tor", "internet"}


def bail(msg):
    print("FAIL:", msg)
    raise SystemExit(1)


st = json.load(urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8000/api/state", headers={"X-Pithead-Proxy-Secret": os.environ["DASHBOARD_PROXY_SECRET"]}), timeout=5))
eg, topo = st.get("egress"), st.get("topology")
if not isinstance(eg, dict) or not isinstance(topo, dict):
    bail("egress/topology section missing")
if topo.get("summary") != eg.get("summary"):
    bail("topology and egress summaries disagree")
ids = {n["id"] for n in topo["nodes"]}
if ids != NODES:
    bail("topology node ids %s != canonical set" % sorted(ids))
for e in topo["edges"]:
    if e["from"] not in NODES or e["to"] not in NODES:
        bail("edge endpoint off the map: %s" % e)
if not any("egress" in b.get("text", "") for b in st.get("badges", [])):
    bail("no egress header badge in /api/state")
if not isinstance(st.get("db_healthy"), bool):
    bail("db_healthy missing or not a bool")
print("OK level=%s nodes=%d edges=%d db_healthy=%s"
      % (topo["summary"]["level"], len(ids), len(topo["edges"]), st["db_healthy"]))
PY
)"
case "$contract" in
OK*) c_ok "/api/state #170 contract — $contract" ;;
*) c_bad "/api/state #170 topology+egress contract" "$contract" ;;
esac

# 1. Booting mid-sync → the gate holds both miner containers (stops them). (#35)
log "scenario 1: holds the miner while both chains sync"
assert_state "held: itest-p2pool stopped" itest-p2pool exited 90
assert_state "held: itest-xmrig-proxy stopped" itest-xmrig-proxy exited 90

# 2. Monerod synced but Tari still syncing, Tari REQUIRED → STILL held (the gate needs both).
log "scenario 2: keeps holding while Tari (required) is still syncing"
set_monerod synced
assert_stays "still held on monerod-only" itest-p2pool exited 8

# 3. Tari synced too → release both. (#35)
log "scenario 3: releases the miner once both chains are synced"
set_tari synced
assert_state "released: itest-p2pool running" itest-p2pool running 90
assert_state "released: itest-xmrig-proxy running" itest-xmrig-proxy running 90

# 3b. Healthchecks e2e (#79): the loop fires a real liveness HEARTBEAT to the ping URL (path "/ph").
#     Proves the ping is actually wired into the running loop over a real HTTP call — not just
#     unit-mocked. It's a pure dead-man's switch (no health-aware /fail; that's Telegram #121).
log "scenario 3b: the dashboard fires a real healthchecks heartbeat"
wait_hc "healthchecks: real loop fired a liveness heartbeat" '^/ph$' 40

# Live readiness and sync progress never reject, even beyond the shortened outage window.
for tari_phase in starting migrating syncing; do
    set_tari "$tari_phase"
    assert_stays "Tari $tari_phase never rejects workers" itest-xmrig-proxy running 8
done
set_tari synced

# 4. Required Tari down rejects workers after the same debounce as Monero.
log "scenario 4: stopped Tari while required rejects workers"
compose stop fake-tari >/dev/null 2>&1
assert_state "Tari outage (required) stops itest-xmrig-proxy" itest-xmrig-proxy exited 90
if [ "$(cstate itest-p2pool)" = "running" ]; then
    c_ok "Tari outage (required) leaves itest-p2pool running"
else
    c_bad "Tari outage (required) leaves itest-p2pool running" "itest-p2pool is '$(cstate itest-p2pool)'"
fi

# 5. Confirmed Tari recovery readmits workers.
log "scenario 5: Tari recovers and readmits workers"
compose start fake-tari >/dev/null 2>&1
# A running container is not yet proof its HTTP control listener is ready.
tari_control_ready=0
for ((try = 0; try < 30; try++)); do
    if ctl "http://$HOST_ADDR:28152/control" '{"mode":"synced"}'; then
        tari_control_ready=1
        break
    fi
    sleep 1
done
[ "$tari_control_ready" = 1 ] && c_ok "Tari control ready after restart" || c_bad "Tari control ready after restart" "no control reply within 30s"
assert_state "itest-xmrig-proxy readmitted after Tari recovers" itest-xmrig-proxy running 90

# 6. Monero down rejects for both local and remote nodes; p2pool keeps running.
log "scenario 6: rejects workers when monerod is down"
set_monerod down
assert_state "rejected on monerod outage: itest-xmrig-proxy stopped" itest-xmrig-proxy exited 90
if [ "$(cstate itest-p2pool)" = "running" ]; then
    c_ok "monerod-outage rejection leaves itest-p2pool running (only the proxy fails over)"
else
    c_bad "monerod-outage rejection leaves itest-p2pool running" "itest-p2pool is '$(cstate itest-p2pool)'"
fi
wait_sink_alerts

# 7. monerod recovers → readmit (after the recovery-hysteresis window). (#564)
log "scenario 7: readmits workers when monerod recovers"
set_monerod synced
assert_state "readmitted after monerod recovery: itest-xmrig-proxy running" itest-xmrig-proxy running 90

# 8. monerod busy (HTTP 200 but status != OK, e.g. mid-reorg) — the client must distrust the
#    heights and treat the node as unreachable, not synced, the same as a clean outage.
log "scenario 8: rejects workers when monerod reports busy/mid-reorg"
set_monerod busy
assert_state "rejected on monerod busy: itest-xmrig-proxy stopped" itest-xmrig-proxy exited 90
set_monerod synced
assert_state "readmitted after monerod busy clears: itest-xmrig-proxy running" itest-xmrig-proxy running 90

# 9. Double outage requires both nodes to recover before readmission.
log "scenario 9: double outage — both required nodes must recover"
set_monerod down
set_tari down
assert_state "rejected on double outage: itest-xmrig-proxy stopped" itest-xmrig-proxy exited 90
set_monerod synced
assert_stays "Monero recovery alone does not readmit while required Tari is down" itest-xmrig-proxy exited 8
set_tari synced
assert_state "readmitted after both required nodes recover" itest-xmrig-proxy running 90

log "scenario 9b: P2Pool isolated past the grace rejects workers; recovery readmits"
p2pool_stats() { docker exec itest-p2pool sh -c "mkdir -p /stats/local && printf '%s' '$1' > /stats/local/p2p"; }
P2P_OK='{"connections":3,"incoming_connections":1,"peer_list_size":9,"uptime":900,"zmq_last_active":2}'
P2P_ISOLATED='{"connections":0,"incoming_connections":0,"peer_list_size":0,"uptime":900,"zmq_last_active":2}'
p2pool_stats "$P2P_OK"
assert_stays "healthy P2Pool does not reject workers" itest-xmrig-proxy running 6
p2pool_stats "$P2P_ISOLATED"
sleep 3
p2pool_stats "$P2P_OK"
assert_stays "a P2Pool peer dip shorter than the grace does not reject workers" itest-xmrig-proxy running 10
p2pool_stats "$P2P_ISOLATED"
assert_state "rejected on P2Pool with no sidechain peers: itest-xmrig-proxy stopped" itest-xmrig-proxy exited 90
p2pool_stats "$P2P_OK"
assert_state "readmitted after P2Pool regains peers: itest-xmrig-proxy running" itest-xmrig-proxy running 90
p2pool_stats '{"connections":3,"incoming_connections":1,"peer_list_size":9,"uptime":900,"zmq_last_active":900}'
assert_state "rejected on P2Pool with no ZMQ messages: itest-xmrig-proxy stopped" itest-xmrig-proxy exited 90
p2pool_stats "$P2P_OK"
assert_state "readmitted after P2Pool ZMQ resumes: itest-xmrig-proxy running" itest-xmrig-proxy running 90
docker exec itest-p2pool rm -f /stats/local/p2p

log "scenario 9c: a monerod that reports not synchronized past the grace rejects workers"
set_monerod syncing
sleep 3
set_monerod synced
assert_stays "a monerod sync dip shorter than the grace does not reject workers" itest-xmrig-proxy running 10
set_monerod syncing
assert_state "rejected on monerod not synchronized: itest-xmrig-proxy stopped" itest-xmrig-proxy exited 90
set_monerod synced
assert_state "readmitted after monerod synchronizes: itest-xmrig-proxy running" itest-xmrig-proxy running 90

# 10. Dashboard restart after release → the one-way latch is persisted, so the miner is NOT
#     re-held: both containers stay running across the restart. (#35 persistence)
log "scenario 10: a dashboard restart does not re-hold a released miner"
compose restart dashboard >/dev/null 2>&1
wait_dashboard_api
assert_stays "itest-p2pool stays up across restart" itest-p2pool running 6
assert_stays "itest-xmrig-proxy stays up across restart" itest-xmrig-proxy running 6

# 11. Remote Monero with Tari OPTIONAL (dashboard.tari_required=false) → the sync gate releases on monerod alone,
#     and a Tari outage does not reject workers.
#     TARI_REQUIRED is baked into the dashboard container at boot, so this needs its own compose
#     cycle rather than a live toggle.
log "scenario 11: Tari-optional — sync gate releases on monerod alone; Tari outage does not reject workers"
compose down -v --remove-orphans >/dev/null 2>&1 || true
LOCAL_MONERO_HOST=local-monerod TARI_REQUIRED=false TELEGRAM_BOT_TOKEN='' NOTIFY_WEBHOOK_URLS='' NTFY_URL='' compose up -d >/dev/null 2>&1
wait_dashboard_api && c_ok "Tari-optional stack: dashboard API is up" || c_bad "Tari-optional stack: dashboard API is up" "no /api/state after ~60s"
# Tari is non-blocking, so monerod alone gates the sync-hold; release it to reach steady state.
set_monerod synced
assert_state "Tari-optional: released itest-xmrig-proxy running" itest-xmrig-proxy running 90
set_tari down
assert_stays "Tari-optional: itest-xmrig-proxy keeps mining through a Tari outage" itest-xmrig-proxy running 8
set_monerod down
assert_state "Tari-optional: remote monerod outage still rejects workers" itest-xmrig-proxy exited 90
# A dead recorder returns the same empty string as a quiet one: a missing container, a failed
# exec or an unreadable log would all read as "no requests" and pass this control vacuously.
# Prove fake-sink is up FIRST, so emptiness means the sinks stayed silent (#2263).
sink_state="$(cstate itest-fake-sink)"
if [ "$sink_state" != running ]; then
    c_bad "disabled alert sinks make no requests" "recorder itest-fake-sink is '$sink_state' — an empty log proves nothing"
elif [ -z "$(sink_requests)" ]; then
    c_ok "disabled alert sinks make no requests"
else
    c_bad "disabled alert sinks make no requests" "$(sink_requests | tr '\n' ' ')"
fi

scenario_payout_confirmation

log "scenario 13: Telegram command round-trip"
set_monerod synced
set_tari synced
if compose run --rm --no-deps -T p2pool sh -c 'mkdir -p /stats/network; cat > /stats/network/stats' <"$HERE/telegram-network-stats.json" >/dev/null &&
    TELEGRAM_COMMANDS_ENABLED=true compose up -d --force-recreate dashboard >/dev/null 2>&1 &&
    wait_dashboard_api && compose exec -T dashboard python3 - <"$HERE/telegram-command-wire.py"; then
    c_ok "Telegram commands cross the real HTTP transport"
else
    c_bad "Telegram commands cross the real HTTP transport" "command wire assertions failed"
fi

echo ""
log "mini-stack: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
