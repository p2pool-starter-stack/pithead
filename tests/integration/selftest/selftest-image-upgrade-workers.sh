#!/usr/bin/env bash
# The image-upgrade gate must assert the worker set its waiter actually accepted.
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HERE="$SELF/.."
# shellcheck source=tests/integration/lib.sh
source "$HERE/lib.sh"
# shellcheck source=tests/integration/lib/live-gates.sh
source "$HERE/lib/live-gates.sh"

echo "== image-upgrade accepted worker set =="
worker_names() { printf '%s\n' pithead; }
check_capture() {
    local accepted=unset
    if _pred_worker_set_capture another accepted; then return 1; fi
    [ "$accepted" = unset ]
    wait_for 0 0 "the exact pre-upgrade worker set" _pred_worker_set_capture pithead accepted
    worker_names() { :; } # The next dashboard poll drops the entry.
    [ "$accepted" = pithead ]
}
check_capture

gate="$(sed -n '/^run_image_upgrade() {$/,/^}$/p' "$HERE/lib/live-gates.sh")"
grep -Fq '_pred_worker_set_capture "$before_workers" after_workers' <<<"$gate"
[ "$(grep -Fc 'after_workers="$(worker_names)"' <<<"$gate")" = 1 ]
echo "image-upgrade accepted worker set: PASS"

echo "== image-upgrade stalled-miner diagnostic =="
stub="$(mktemp -d "${TMPDIR:-${RUNNER_TEMP:-/tmp}}/stall-diag.XXXXXX")"
trap 'rm -rf "$stub"' EXIT
printf '#!/bin/sh\nprintf "0 0 127.0.0.1:3333 127.0.0.1:40000\\n7 0 127.0.0.1:40001 127.0.0.1:3333\\n9 0 10.0.0.1:22 10.0.0.2:5000\\n"\n' >"$stub/ss"
printf '#!/bin/sh\n[ "$1" = show ] && echo 4669 && exit 0\nfor n in 1 2 3 4 5 6; do echo "xmrig line $n $(printf "x%%.0s" $(seq 1 200))"; done\n' >"$stub/systemctl"
printf '#!/bin/sh\nfor n in 1 2 3 4 5 6; do echo "xmrig line $n $(printf "x%%.0s" $(seq 1 200))"; done\n' >"$stub/journalctl"
chmod +x "$stub/ss" "$stub/systemctl" "$stub/journalctl"
rx() { PATH="$stub:$PATH" bash -c "$1"; }
logged=""
it_log() { logged="$1"; }
upgrade_miner_stall_diagnostic
[[ "$logged" == *'xmrig MainPID=4669;'* ]]
[[ "$logged" == *'largest Recv-Q=2 7;'* ]]
[ "$(grep -o 'xmrig line' <<<"$logged" | wc -l | tr -d ' ')" -le 6 ]
[ "${#logged}" -lt 900 ]
rx() { return 1; }
upgrade_miner_stall_diagnostic
[[ "$logged" == *'MainPID=unavailable;'* && "$logged" == *'Recv-Q=unavailable;'* ]]

failures=""
it_fail() { failures="$failures|$1"; }
upgrade_miner_stall_diagnostic() { failures="$failures|diagnostic"; }
forward_failure="$(sed -n '/^[[:space:]]*wait_for .*"the exact pre-upgrade worker set"/{N;p}' "$HERE/lib/live-gates.sh")"
[ -n "$forward_failure" ]
wait_for() { return 1; }
before_workers=miner after_workers=""
eval "$forward_failure"
[ "$failures" = "|workers returned after image upgrade|diagnostic" ]
wait_for() { return 0; }
failures=""
eval "$forward_failure"
[ -z "$failures" ]
echo "image-upgrade stalled-miner diagnostic: PASS"

echo "== image-upgrade workers and hashes in one reading =="
hashes_wait="$(grep -F '"hashes resumed after image upgrade"' "$HERE/lib/live-gates.sh")"
[ -n "$hashes_wait" ]
wait_for() { shift 3 && "$@"; }
SKIP_MINING_ASSERTS=0 EXPECTED_WORKERS=1 reading=""
api_state() { printf '%s\n' "$reading"; }
resumed() {
    failures="" reading="$1"
    eval "$hashes_wait"
    [ -z "$failures" ]
}
# A miner that reconnected under a second before the poll is listed but not yet counted.
if resumed '{"stratum":{"total_hashes":5},"proxy_workers":0}'; then exit 1; fi
if resumed '{"stratum":{"total_hashes":0},"proxy_workers":1}'; then exit 1; fi
resumed '{"stratum":{"total_hashes":5},"proxy_workers":1}'
echo "image-upgrade workers and hashes in one reading: PASS"
