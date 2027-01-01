#!/usr/bin/env bash
# The stack gate's Tari off -> local trial: which baselines it skips, and how it classes the skip.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/tests/integration/lib.sh"
INTEGRATION_RUN_SUITE=1 source "$ROOT/tests/integration/lib/run-tari-background-sync.sh"

# A local baseline stops at the unreadable template height, before anything is changed.
run_case() ( # <mode the box reports> <mode read exit>
    env_on_box() {
        printf '%s' "$reported"
        return "$read_rc"
    }
    api_state() { echo '{}'; }
    rx() { exit 9; }
    push_config() { exit 9; }
    pithead() { exit 9; }
    reported=$1 read_rc=$2 rc=0
    run_tari_background_sync >/dev/null || rc=$?
    echo "$rc:$IT_FAIL:$IT_SKIPPED_BY_DESIGN:$IT_SKIPPED_MISSING"
)
bad=0
for case in remote,0,0:0:1:0 local,0,1:1:0:0 off,0,0:0:0:1 unexpected,0,0:0:0:1 ,0,0:0:0:1 \
    ,1,0:0:0:1 remote,1,0:0:0:1 local,1,0:0:0:1; do
    IFS=, read -r mode read_rc expected <<<"$case"
    actual=$(run_case "$mode" "$read_rc") || actual="mutated ($?)"
    [ "$actual" = "$expected" ] || {
        printf 'FAIL: Tari mode <%s> read exit %s: expected %s, got %s\n' "$mode" "$read_rc" "$expected" "$actual"
        bad=1
    }
done
[ "$bad" = 0 ]
echo 'Tari background mode selftest PASS'
