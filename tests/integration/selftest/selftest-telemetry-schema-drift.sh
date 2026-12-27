#!/usr/bin/env bash
set -euo pipefail
echo "== telemetry schema drift verdict names the actual columns (#4659) =="
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$HERE/lib.sh"
export INTEGRATION_RUN_SUITE=1
source "$HERE/lib/run-scenario.sh"
td="$(mktemp -d)"
trap 'rm -rf "$td"' EXIT
DB="$td/mining_data.db"
seed_db() {
    rm -f "$DB"
    python3 - "$DB" "$1" <<'PY'
import sqlite3
import sys

path, arm = sys.argv[1], sys.argv[2]
conn = sqlite3.connect(path)
for stmt in (
    "CREATE TABLE blocks (ts REAL, height INTEGER, difficulty REAL)",
    "CREATE TABLE xvb_history (ts REAL, avg_1h REAL, avg_24h REAL, fail_count INTEGER, donation_fraction REAL, mode TEXT)",
    "CREATE TABLE network_history (ts REAL, difficulty REAL, height INTEGER, reward REAL, pool_hashrate REAL)",
    "CREATE TABLE disk_growth (ts REAL, monero_db_bytes INTEGER, disk_used_gb REAL, disk_total_gb REAL)",
):
    conn.execute(stmt)
if arm == "fresh":
    conn.execute("CREATE TABLE worker_history (ts REAL, name TEXT, h15 REAL, accepted INTEGER, rejected INTEGER, rate REAL, source TEXT)")
if arm == "extra":
    conn.execute("CREATE TABLE worker_history (ts REAL, name TEXT, h15 REAL, accepted INTEGER, rejected INTEGER, rate REAL, source TEXT, rig_id TEXT)")
conn.commit()
PY
}
it_pass() { echo "[PASS] $1"; }
it_fail() { echo "[FAIL] $1 ${2:-}"; }
rx() {
    local cmd="$1" prog
    prog="${cmd#*python3 -c \'}"
    prog="${prog%%\'*}"
    prog="${prog//\/data\/mining_data.db/$DB}"
    python3 -I -c "$prog"
}
expect() {
    [[ "$2" == *"$3"* ]] || {
        echo "FAIL: $1 arm did not produce [$3]" >&2
        echo "verdict was: $2" >&2
        exit 1
    }
}
out="$(seed_db fresh && assert_telemetry_tables_present)"
expect fresh-schema "$out" "[PASS] telemetry DB is valid and has the expected post-upgrade schema (#196: blocks/xvb_history/network_history/disk_growth/worker_history)"
[[ "$out" != *"[FAIL]"* ]] || {
    echo "FAIL: fresh schema reported a failure: $out" >&2
    exit 1
}
out="$(seed_db extra && assert_telemetry_tables_present)"
expect extra-column "$out" "[FAIL] telemetry DB is valid and has the expected post-upgrade schema (#196)"
expect extra-column "$out" "schema drift in: worker_history: want ['ts', 'name', 'h15', 'accepted', 'rejected', 'rate', 'source'] got ['ts', 'name', 'h15', 'accepted', 'rejected', 'rate', 'source', 'rig_id']"
out="$(seed_db missing && assert_telemetry_tables_present)"
expect missing-table "$out" "schema drift in: worker_history: want ['ts', 'name', 'h15', 'accepted', 'rejected', 'rate', 'source'] got []"
rx() { :; }
out="$(seed_db fresh && assert_telemetry_tables_present)"
expect no-verdict "$out" "could not query the telemetry DB in the dashboard container"
echo "telemetry schema drift self-diagnosis: PASS"
