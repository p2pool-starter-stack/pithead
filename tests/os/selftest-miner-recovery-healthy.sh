#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-/tmp}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/miner-recovery-healthy.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/stack"
cat >"$work/bin/systemctl" <<'SH'
#!/bin/bash
case "$*" in
'is-active --quiet xmrig.service') exit 0 ;;
'--no-block try-restart xmrig.service') echo restart >>"$RECOVERY_CALLS" ;;
*) exit 99 ;;
esac
SH
cat >"$work/bin/podman" <<'SH'
#!/bin/bash
if [ "$1" = inspect ]; then
    cat "$PROXY_STARTED_AT_FILE"
    exit 0
fi
[ "$1 $2 $3 $4 $5 $6" = 'exec -i dashboard python - fixture-local' ] || exit 99
echo exec >>"$EXEC_LOG"
cat >/dev/null
printf '%s\n' "$(cat "$READING_FILE")"
SH
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"
export PITHEAD_DIR="$work/stack" PITHEAD_MINER_RECOVERY_STATE="$work/state"
export PITHEAD_MINER_RECOVERY_UPTIME="$work/uptime" RECOVERY_CALLS="$work/calls"
export PITHEAD_MINER_RECOVERY_CONFIG="$work/worker.json"
export EXEC_LOG="$work/exec.log" READING_FILE="$work/reading" PROXY_STARTED_AT_FILE="$work/proxy-id"
printf '{"pools":[{"user":"fixture-local"}]}\n' >"$work/worker.json"
printf '{"local_miner":{"enabled":true}}\n' >"$work/stack/config.json"
printf '1000\n' >"$work/proxy-id"
: >"$EXEC_LOG"
: >"$RECOVERY_CALLS"
tick() {
    printf '%s.00 0\n' "$1" >"$work/uptime"
    bash "$ROOT/os/overlay/pithead-miner-recovery" >"$work/output"
}
execs() { wc -l <"$EXEC_LOG" | tr -d ' '; }
echo reset >"$READING_FILE"
tick 100
[ "$(execs)" = 1 ]
for t in 130 160 190 219; do
    tick "$t"
    [ "$(execs)" = 1 ] || {
        echo "FAIL: a connected miner was read again at $t" >&2
        exit 1
    }
done
tick 220
[ "$(execs)" = 2 ]
printf '2000\n' >"$work/proxy-id"
tick 250
[ "$(execs)" = 3 ]
echo idle >"$READING_FILE"
tick 400
[ "$(execs)" = 4 ]
[ ! -e "$work/state.healthy" ]
[ "$(cat "$work/state")" = 400 ]
tick 430
[ "$(execs)" = 5 ]
tick 699
[ ! -s "$RECOVERY_CALLS" ]
tick 700
[ "$(cat "$RECOVERY_CALLS")" = restart ]
grep -Fq 'disconnected for 300 seconds; restarting xmrig' "$work/output"
echo "PASS: a connected miner is read about every two minutes; a stall still restarts after 300 seconds"
