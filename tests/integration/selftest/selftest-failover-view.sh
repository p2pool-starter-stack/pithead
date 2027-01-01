#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE/.."
# shellcheck source=tests/integration/lib.sh
source "$ROOT/lib.sh"
INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-failover-view.sh
source "$ROOT/lib/run-failover-view.sh"
echo "== failover view: aggregates, banner, fake stratum and pool reorder =="
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail=0
check() {
    local desc="$1" want="$2" rc
    shift 2
    "$@" >/dev/null 2>&1
    rc=$?
    { [ "$rc" = "$want" ] || { [ "$want" = refused ] && [ "$rc" -ge 1 ] && [ "$rc" -le 5 ]; }; } || {
        echo "FAIL: $desc (rc=$rc, want $want)" >&2
        fail=1
    }
}

row() {
    jq -cn --arg n "$1" --arg s "$2" --arg m "$3" --argjson h15 "$4" --argjson h60 "$5" --argjson t "$6" \
        --argjson live "${7:-null}" --argjson stale "${8:-false}" --argjson conns "${9:-1}" --arg ip "${10:-192.0.2.10}" \
        '{name:$n,ip:$ip,status:$s,mining:{state:$m,pool:"pool.example:3399"},h15:$h15,h60:$h60,proxy_connections:$conns,proxy_h15:$h15,proxy_h60:$h60,telemetry_h10:$t,telemetry_live:$live,rigforge:{stale:$stale}}'
}
state() {
    local alive="$1" total="$2" badge="$3"
    shift 3
    jq -cn --argjson alive "$alive" --arg total "$total" --arg badge "$badge" --slurpfile rows <(printf '%s\n' "$@") \
        '{proxy_workers:$alive,hashrate:{total:$total},workers:$rows,badges:(if $badge == "" then [] else [{text:$badge,variant:"bad"}] end)}'
}

here="$(state 2 "2.80 kH/s" "" "$(row rig1 online mining_here 1000 900 1200)" "$(row rig2 online mining_here 2000 1900 2100)")"
moved="$(state 1 "1.90 kH/s" "" "$(row rig1 online on_backup 0 0 1200)" "$(row rig2 online mining_here 2000 1900 2100)")"
blended="$(state 2 "3.20 kH/s" "" "$(row rig1 online on_backup 0 0 1200)" "$(row rig2 online mining_here 2000 1900 2100)")"
alive_blended="$(state 2 "1.90 kH/s" "" "$(row rig1 online on_backup 0 0 1200)" "$(row rig2 online mining_here 2000 1900 2100)")"
fallback="$(state 1 "900.00 H/s" "" "$(row rig1 online mining_here 0 900 1200)")"
paused_one="$(state 1 "2.00 kH/s" "Mining paused here: stratum closed, 1 rig on backup pool" "$(row rig1 online on_backup 0 0 1200)" "$(row rig2 online mining_here 2000 1900 2100)")"
paused_wrong="$(state 1 "2.00 kH/s" "Mining paused here: stratum closed, 2 rigs on backup pool" "$(row rig1 online on_backup 0 0 1200)")"
paused_bare="$(state 1 "2.00 kH/s" "Mining paused here: stratum closed" "$(row rig1 online on_backup 0 0 1200)")"
paused_two="$(state 0 "0.00 H/s" "Mining paused here: node out of sync, 2 rigs on backup pool" "$(row rig1 offline on_backup 0 0 1200)" "$(row rig2 online on_backup 0 0 1)")"

check "healthy both-here aggregates agree" 0 _failover_aggregates_json "$here"
check "a moved rig drops out of both aggregates" 0 _failover_aggregates_json "$moved"
check "telemetry blended into Total Hashrate is refused" refused _failover_aggregates_json "$blended"
check "a moved rig still counted in Workers Alive is refused" refused _failover_aggregates_json "$alive_blended"
check "the 1m fallback is what the total uses" 0 _failover_aggregates_json "$fallback"
live_rig="$(row rig1 online mining_here 5000 50000 15000 15000)"
check "the rig's own live rate is what the total uses" 0 _failover_aggregates_json "$(state 1 "15.00 kH/s" "" "$live_rig")"
check "the obsolete 10-minute total is refused over a live rate" refused _failover_aggregates_json "$(state 1 "5.00 kH/s" "" "$live_rig")"
check "the proxy 1m rate is refused over a live rate" refused _failover_aggregates_json "$(state 1 "50.00 kH/s" "" "$live_rig")"
proxy_rig="$(row rig1 online mining_here 5000 50000 null)"
check "without a live rate the proxy 1m rate is what the total uses" 0 _failover_aggregates_json "$(state 1 "50.00 kH/s" "" "$proxy_rig")"
check "without a live rate the 10-minute total is refused" refused _failover_aggregates_json "$(state 1 "5.00 kH/s" "" "$proxy_rig")"
zero_rig="$(row rig1 online mining_here 4000 4000 0 0)"
check "a rig measuring 0 H/s counts 0" 0 _failover_aggregates_json "$(state 1 "0.00 H/s" "" "$zero_rig")"
check "a measured 0 replaced by the proxy rate is refused" refused _failover_aggregates_json "$(state 1 "4.00 kH/s" "" "$zero_rig")"
check "a live rate taken from a stale RigForge feed is refused" refused _failover_aggregates_json "$(state 1 "15.00 kH/s" "" "$(row rig1 online mining_here 5000 50000 15000 15000 true)")"
check "a live rate that is not the rig's own reading is refused" refused _failover_aggregates_json "$(state 1 "15.00 kH/s" "" "$(row rig1 online mining_here 5000 50000 9000 15000)")"
old_name="$(row old online mining_here 9000 6000 15000 null false 0)"
check "a renamed rig counts its reading once" 0 _failover_aggregates_json "$(state 2 "15.00 kH/s" "" "$old_name" "$live_rig")"
check "a renamed rig's old row added to its reading is refused" refused _failover_aggregates_json "$(state 2 "21.00 kH/s" "" "$old_name" "$live_rig")"
check "a reading counted on the old row too is refused" refused _failover_aggregates_json "$(state 2 "30.00 kH/s" "" "$(row old online mining_here 9000 0 15000 15000 false 0)" "$live_rig")"
check "a row that lost its connection counts its 1m rate beside another rig's reading" 0 _failover_aggregates_json "$(state 2 "21.00 kH/s" "" "$(row other online mining_here 9000 6000 null null false 0 192.0.2.11)" "$live_rig")"
check "a row that lost its connection never counts its 10-minute rate" 0 _failover_aggregates_json "$(state 1 "0.00 H/s" "" "$(row old online mining_here 9000 0 null null false 0)")"
check "a connected rig between shares counts its 10-minute rate" 0 _failover_aggregates_json "$(state 1 "9.00 kH/s" "" "$(row slow online mining_here 9000 0 null)")"
check "a reading on a row whose connection count is unknown passes" 0 _failover_aggregates_json "$(state 1 "15.00 kH/s" "" "$(row rig1 online mining_here 5000 50000 15000 15000 false null)")"
check "one rig's reading for a name with two connections is refused" refused _failover_aggregates_json "$(state 1 "15.00 kH/s" "" "$(row shared online mining_here 17000 17000 15000 15000 false 2)")"
check "a moved rig's live rate stays out of the total" 0 _failover_aggregates_json "$(state 1 "1.90 kH/s" "" "$(row rig1 online on_backup 0 0 9000 9000)" "$(row rig2 online mining_here 2000 1900 2100)")"
check "malformed totals are refused" refused _failover_aggregates_json '{"proxy_workers":1,"hashrate":{"total":"n/a"},"workers":[]}'
check "banner names one rig singular" 0 _failover_banner_matches "$paused_one"
check "banner with the wrong rig count is refused" refused _failover_banner_matches "$paused_wrong"
check "banner without the rig count is refused" refused _failover_banner_matches "$paused_bare"
check "banner names two rigs plural" 0 _failover_banner_matches "$paused_two"
check "no banner and no rig on a backup pool is refused" refused _failover_banner_matches "$here"
snapshot_rc() (
    body="$1"
    # shellcheck disable=SC2329
    api_state() { printf '%s' "$body"; }
    _failover_snapshot
)
check "a valid state snapshot is accepted" 0 snapshot_rc "$here"
check "an empty object is not a state snapshot" refused snapshot_rc '{}'
check "a non-JSON body is not a state snapshot" refused snapshot_rc 'oops'
paused_noreason="$(state 1 "2.00 kH/s" "Mining paused here: , 1 rig on backup pool" "$(row rig1 online on_backup 0 0 1200)")"
big="$(state 1 "5.04 MH/s" "" "$(row rig1 online on_backup 0 0 40000)" "$(row rig2 online mining_here 5000000 5000000 5000000)")"
big_ok="$(state 1 "5.00 MH/s" "" "$(row rig1 online on_backup 0 0 40000)" "$(row rig2 online mining_here 5000000 5000000 5000000)")"
check "a banner with an empty reason is refused" refused _failover_banner_matches "$paused_noreason"
check "a borrowed rig blended into a large Pithead's total is refused" refused _failover_aggregates_json "$big"
check "a large Pithead's exact total passes" 0 _failover_aggregates_json "$big_ok"
check "a missing predicate is not read as a refusal" 127 _failover_no_such_predicate "$here"

(
    rx() { printf '%s' "$1" >"$WORK/stop"; }
    FAILOVER_POOL_DIR=/tmp/failover-pool.test
    _failover_pool_stop
)
stop_cmd="$(cat "$WORK/stop" 2>/dev/null)"
[[ "$stop_cmd" == *'/pid'* && "$stop_cmd" != *pkill* ]] || {
    echo "FAIL: the pool stop must signal the recorded pid and never pkill -f its own command line" >&2
    fail=1
}
ran="$(
    trap - EXIT
    # shellcheck disable=SC2329
    _failover_view_restore() { printf restored; }
    _failover_trap_arm
    exit 3
)"
[ "$ran" = restored ] || {
    echo "FAIL: an abort after the trap is armed must restore" >&2
    fail=1
}
[ "$(
    trap 'printf foreign' EXIT
    # shellcheck disable=SC2329
    _failover_view_restore() { printf restored; }
    _failover_trap_arm
    exit 0
)" = restoredforeign ] || {
    echo "FAIL: the abort trap must restore first and then run the foreign EXIT trap" >&2
    fail=1
}

[ "$(_failover_row_field "$moved" rig1 '.mining.state')" = on_backup ] || {
    echo "FAIL: row field lookup" >&2
    fail=1
}
[ -z "$(_failover_row_field "$moved" absent '.mining.state')" ] || {
    echo "FAIL: absent row must read empty" >&2
    fail=1
}

[ "$FAILOVER_POOL_PORT" = "$(sed -n 's/^FAILOVER_POOL_PORT=//p' "$ROOT/lib/borrow-fixture.sh")" ] || {
    echo "FAIL: controller and bench disagree on the second pool port" >&2
    fail=1
}

port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 "$ROOT/fakes/fake_stratum.py" 127.0.0.1 "$port" "$WORK/log" &
pool=$!
for _ in $(seq 1 50); do
    python3 -c "import socket; socket.create_connection(('127.0.0.1', $port), 1).close()" 2>/dev/null && break
    sleep 0.1
done
reply="$(
    python3 - "$port" <<'PY'
import json
import socket
import sys

conn = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 5)
f = conn.makefile("rw")
f.write(json.dumps({"id": 1, "method": "login", "params": {"login": "x", "pass": "x"}}) + "\n")
f.flush()
login = json.loads(f.readline())
job = login["result"]["job"]
assert login["result"]["status"] == "OK" and len(job["blob"]) >= 152 and len(job["target"]) == 8
f.write(json.dumps({"id": 2, "method": "submit", "params": {"id": "x", "job_id": job["job_id"]}}) + "\n")
f.flush()
assert json.loads(f.readline())["result"]["status"] == "OK"
print("served")
PY
)"
kill "$pool" 2>/dev/null
wait "$pool" 2>/dev/null
[ "$reply" = served ] || {
    echo "FAIL: fake stratum did not serve a login and a submit" >&2
    fail=1
}
[ "$(grep -c '^login$' "$WORK/log")" = 1 ] || {
    echo "FAIL: fake stratum did not record the login" >&2
    fail=1
}

printf '{"pools":[{"url":"bench.example:3333","user":"w"},{"url":"other.example:3333","user":"w"}]}' >"$WORK/xmrig.json"
BENCH_HOST=bench.example
MINER_XMRIG_CONFIG="$WORK/xmrig.json"
# shellcheck source=tests/integration/lib/borrow-fixture.sh
source "$ROOT/lib/borrow-fixture.sh"
on_miner() { bash -c "$1"; }
miner_reload() { :; }
step() { :; }
wait_for() { :; }
failover_miner_pool 3399 || {
    echo "FAIL: failover_miner_pool" >&2
    fail=1
}
[ "$(jq -r '.pools | map(.url) | join(",")' "$WORK/xmrig.json")" = "bench.example:3399,bench.example:3333,other.example:3333" ] || {
    echo "FAIL: the second pool must lead and the stack pool stay second" >&2
    fail=1
}
repoint_miner || {
    echo "FAIL: repoint_miner" >&2
    fail=1
}
[ "$(jq -r '.pools | map(.url) | join(",")' "$WORK/xmrig.json")" = "bench.example:3333,other.example:3333" ] || {
    echo "FAIL: the rearm must drop the failover pool and lead with the stack pool" >&2
    fail=1
}

[ "$fail" = 0 ] && echo "selftest-failover-view: ok"
exit "$fail"
