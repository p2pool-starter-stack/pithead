#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals are read by the sourced and eval'd production code
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
# shellcheck source=tests/integration/lib/run-hardening-restore.sh
source "$HERE/../lib/run-hardening-restore.sh"

TMP="$(mktemp -d)"
trap 'rm -r "$TMP"' EXIT
mkdir -p "$TMP/bin"
printf '#!/bin/sh\nexec "$@"\n' >"$TMP/bin/sudo"
cat >"$TMP/bin/systemctl" <<'STUB'
#!/bin/sh
echo "$1" >>"$SYSTEMCTL_LOG"
[ "$1" != show ] || { [ "$(grep -c show "$SYSTEMCTL_LOG")" -gt 1 ] && echo inactive || echo activating; }
STUB
printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/sleep"
chmod 755 "$TMP/bin/sudo" "$TMP/bin/systemctl" "$TMP/bin/sleep"
export PATH="$TMP/bin:$PATH" SYSTEMCTL_LOG="$TMP/systemctl.log"

IT_MODE=local IT_REMOTE_DIR="$TMP"
BASELINE_CONFIG='{"dashboard":{"auth":{"password":"baseline"},"control":{"enabled":false}}}'

restore() { # <apply-rc> <applied-config> <caddy-mode>
    : >"$SYSTEMCTL_LOG"
    echo '{"dashboard":{"auth":{"password":"temporary"}}}' >"$TMP/config.json"
    echo caddy >"$TMP/Caddyfile"
    chmod 664 "$TMP/Caddyfile"
    (
        APPLY_RC="$1" APPLIED="$2" MODE="$3"
        pithead() {
            cp "$TMP/config.json" "$TMP/applied-from.json"
            [ -z "$APPLIED" ] || printf '%s\n' "$APPLIED" >"$TMP/config.json"
            chmod "$MODE" "$TMP/Caddyfile"
            return "$APPLY_RC"
        }
        wait_status_ok() { return 0; }
        _remove_control_units() { return 0; }
        it_step() { :; }
        it_pass() { :; }
        it_warn() { :; }
        it_fail() { printf 'fail: %s\n' "$1"; }
        _hardening_restore_baseline
        printf 'lost=%s\n' "$HARDENING_BASELINE_LOST"
    )
}

echo "== the baseline restore waits for the control runner and verifies the result =="
out="$(restore 0 "" 644)"
assert_eq "a recovered baseline is accepted" "$out" "lost=0"
assert_eq "the control path is stopped before the runner is polled to idle" \
    "$(tr '\n' ' ' <"$SYSTEMCTL_LOG")" "stop show show "
assert_eq "apply reads the baseline config" "$(cat "$TMP/applied-from.json")" "$BASELINE_CONFIG"
assert_contains "a failed baseline apply blocks later phases" "$(restore 1 "" 644)" "lost=1"
assert_contains "a temporary login left in config.json blocks later phases" \
    "$(restore 0 '{"dashboard":{"auth":{"password":"temporary"}}}' 644)" "lost=1"
assert_contains "a Caddyfile left group-writable blocks later phases" "$(restore 0 "" 664)" "lost=1"

echo "== a lost baseline skips the phases that follow hardening =="
GATE_SRC="$(sed -n '/^    if \[ "${HARDENING_BASELINE_LOST:-0}" = 1 \]; then$/,/^    fi$/p' "$HERE/../run.sh")"
assert_contains "the gate is extractable" "$GATE_SRC" "rig_control_ok=0"
gate() { # <lost>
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
