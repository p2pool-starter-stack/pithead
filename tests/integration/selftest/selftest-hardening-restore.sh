#!/usr/bin/env bash
# shellcheck disable=SC2034
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
# shellcheck source=tests/integration/lib/hardening-onion-state.sh
INTEGRATION_RUN_SUITE=1 source "$HERE/../lib/hardening-onion-state.sh"
# shellcheck source=tests/integration/lib/run-hardening-restore.sh
source "$HERE/../lib/run-hardening-restore.sh"

TMP="$(mktemp -d)"
trap 'rm -r "$TMP"' EXIT
mkdir -p "$TMP/bin"
cat >"$TMP/bin/sudo" <<'STUB'
#!/bin/sh
[ "$1" != -n ] || shift
case "$*" in
*"hardening_onion_state.py restore"*)
    echo onion-restore >>"$SYSTEMCTL_LOG"
    printf '%s\n' "$RESTORED" >config.json
    echo caddy >Caddyfile
    chmod "$MODE" Caddyfile
    exit "$RESTORE_RC"
    ;;
*hardening_onion_state.py*) exit 0 ;;
esac
exec "$@"
STUB
printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/docker"
cat >"$TMP/bin/systemctl" <<'STUB'
#!/bin/sh
echo "$1" >>"$SYSTEMCTL_LOG"
[ "$1" != show ] || { [ "$(grep -c show "$SYSTEMCTL_LOG")" -gt 1 ] && echo inactive || echo activating; }
STUB
printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/sleep"
chmod 755 "$TMP/bin/sudo" "$TMP/bin/systemctl" "$TMP/bin/sleep" "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH" SYSTEMCTL_LOG="$TMP/systemctl.log"

BOX="$TMP/box"
mkdir "$BOX"
IT_MODE=local IT_REMOTE_DIR="$BOX"
ENTRY='{"dashboard":{"auth":{"password":"entry"},"control":{"enabled":false}}}'
TEMPORARY='{"dashboard":{"auth":{"password":"temporary"}}}'

restore() {
    : >"$SYSTEMCTL_LOG"
    echo "$ENTRY" >"$BOX/config.json"
    (
        export RESTORE_RC="$1" RESTORED="$2" MODE="$3"
        RUNNING_DIFFERS="${4:-0}" HARDENING_ONION_SNAPSHOT=protected-copy
        pithead() { :; }
        wait_status_ok() { return 0; }
        _remove_control_units() { return 0; }
        hardening_onion_assert_running() { [ "$RUNNING_DIFFERS" = 0 ] || it_fail running; }
        it_step() { :; }
        it_pass() { :; }
        it_fail() {
            printf 'fail: %s\n' "$1"
            IT_FAIL=$((IT_FAIL + 1))
        }
        _hardening_capture_entry
        echo "$TEMPORARY" >"$BOX/config.json"
        _hardening_restore_baseline
        printf 'lost=%s\n' "$HARDENING_BASELINE_LOST"
        hardening_onion_settle
    )
}

echo "== the baseline restore waits for the control runner and verifies the result =="
out="$(restore 0 "$ENTRY" 644)"
assert_eq "a recovered baseline is accepted" "$out" "lost=0"
assert_eq "the control path is stopped and the runner idle before the restore" \
    "$(tr '\n' ' ' <"$SYSTEMCTL_LOG")" "stop show show onion-restore "
assert_contains "a failed restore blocks later phases" "$(restore 1 "$ENTRY" 644)" "lost=1"
assert_contains "a temporary login left in config.json blocks later phases" \
    "$(restore 0 "$TEMPORARY" 644)" "lost=1"
assert_contains "a Caddyfile left group-writable blocks later phases" "$(restore 0 "$ENTRY" 664)" "lost=1"
assert_contains "a stack still running the trial configuration blocks later phases" \
    "$(restore 0 "$ENTRY" 644 1)" "lost=1"
printf '#!/bin/sh\necho "$1" >>"$SYSTEMCTL_LOG"\n[ "$1" != show ] || echo active\n' >"$TMP/bin/systemctl"
out="$(restore 0 "$ENTRY" 644)"
assert_contains "a runner that stays busy blocks later phases" "$out" "lost=1"
assert_eq "neither the phase cleanup nor the retry restores under a busy runner" \
    "$(grep -c onion-restore "$SYSTEMCTL_LOG")" "0"

echo "== a lost baseline skips the phases that follow hardening =="
GATE_SRC="$(sed -n '/^    if \[ "${HARDENING_BASELINE_LOST:-0}" = 1 \]; then$/,/^    fi$/p' "$HERE/../run.sh")"
assert_contains "the gate is extractable" "$GATE_SRC" "rig_control_ok=0"
gate() {
    local rig_control_ok=1 _gated
    local HARDENING_BASELINE_LOST="$1" RUN_ROTATE_ONION=1 RUN_SUBNET=1
    local RUN_XVB_ROUTING=0 RUN_ALERT_EGRESS=0 RUN_MERGEMINE_SUBMIT=0 RUN_TARI_STRANDED=0
    local RUN_MONERO_STRANDED=0 RUN_MERGEMINE_LOCALNET=0 RUN_FAILOVER_VIEW=0
    it_skip_phase() { printf '%s ' "$1"; }
    eval "$GATE_SRC"
    printf 'ok=%s' "$rig_control_ok"
}
assert_eq "a lost baseline skips each requested later phase" "$(gate 1)" "rotate-onion subnet ok=0"
assert_eq "a recovered baseline skips nothing" "$(gate 0)" "ok=1"

echo "selftest-hardening-restore: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
