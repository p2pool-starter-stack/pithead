#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/monerod-powercut-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2034
OS_RUN_SUITE=1 SCRIPT_DIR="$ROOT/tests/os" VM=selftest SERIAL="$work/serial"
# shellcheck source=tests/os/monerod-powercut-verdict.sh
source "$ROOT/tests/os/monerod-powercut-verdict.sh"
# shellcheck source=tests/os/phases/monerod-powercut.sh
source "$ROOT/tests/os/phases/monerod-powercut.sh"

fail() {
    echo "selftest-monerod-powercut: $*" >&2
    exit 1
}

[ "$(powercut_offsets unflushed | wc -w | tr -d ' ')" -ge 10 ] || fail "scenario 1 has fewer than 10 cuts"
for want in 0 1 3 8 15; do
    case " $(powercut_offsets unflushed) " in *" $want "*) ;; *) fail "offset $want missing from scenario 1" ;; esac
done
[ "$(powercut_offsets recovery)" = "5 20 60" ] || fail "scenario 2 offsets changed"
powercut_offsets nonsense && fail "an unknown scenario returned offsets"

[ "$(powercut_wait_seconds 8 3)" = 5 ] || fail "wait for an offset not yet reached"
[ "$(powercut_wait_seconds 3 8)" = 0 ] || fail "wait for an offset already passed"
powercut_wait_seconds x 3 && fail "a non-numeric offset was accepted"

powercut_died_verdict 3 >/dev/null || fail "3 died events must pass"
msg=$(powercut_died_verdict 4) && fail "4 died events must fail"
case "$msg" in *"4 times"*) ;; *) fail "died verdict does not name the count: $msg" ;; esac
powercut_died_verdict unreadable >/dev/null && fail "an unreadable count must fail"
powercut_died_verdict "" >/dev/null && fail "an empty count must fail"

case "$(powercut_exit_note 78)" in *"LAN-only guard (#2749)"*) ;; *) fail "exit 78 is not reported as the LAN-only guard" ;; esac
case "$(powercut_exit_note 1)" in *"exit code 1"*) ;; *) fail "exit 1 not reported" ;; esac
case "$(powercut_exit_note "")" in *unreadable*) ;; *) fail "an empty exit code must read as unreadable" ;; esac

gate="p2pool xmrig-proxy"
states=$'boot 1000\ncaddy true 1010 0\nmonerod true 1020 0\nxmrig-proxy true 1030 0\nend'
out=$(powercut_container_verdict "$gate" <<<"$states") || fail "all running did not pass: $out"
held_state=$'boot 1000\ncaddy true 1010 0\nmonerod true 1020 0\nxmrig-proxy false 1030 0\nend'
out=$(powercut_container_verdict "$gate" <<<"$held_state") || fail "a gate container held after starting in this boot failed: $out"
case "$out" in *"held=xmrig-proxy "*) ;; *) fail "the held gate container is not reported: $out" ;; esac
for code in 137 143; do
    powercut_container_verdict "$gate" <<<"${held_state/xmrig-proxy false 1030 0/xmrig-proxy false 1030 $code}" >/dev/null || fail "a gate stop with exit $code failed"
done
out=$(powercut_container_verdict "$gate" <<<"${held_state/xmrig-proxy false 1030 0/xmrig-proxy false 900 0}") && fail "a gate container last started before this boot passed"
case "$out" in *"missing=xmrig-proxy "*) ;; *) fail "the stale gate container is not named: $out" ;; esac
powercut_container_verdict "$gate" <<<"${held_state/xmrig-proxy false 1030 0/xmrig-proxy false 1030 1}" >/dev/null && fail "a crashed gate container passed"
out=$(powercut_container_verdict "$gate" <<<"${held_state/caddy true 1010 0/caddy false 1010 0}") && fail "a stopped non-gate container passed"
case "$out" in *"missing=caddy "*) ;; *) fail "the stopped non-gate container is not named: $out" ;; esac
powercut_container_verdict "$gate" <<<"${held_state/caddy true 1010 0/caddy absent 0 none}" >/dev/null && fail "an absent container passed"
rc=0
powercut_container_verdict "$gate" <<<$'boot 1000\ncaddy true 1010 0' >/dev/null || rc=$?
[ "$rc" = 2 ] || fail "a state read without its end marker was not unreadable (rc $rc)"
rc=0
powercut_container_verdict "$gate" <<<"" >/dev/null || rc=$?
[ "$rc" = 2 ] || fail "an empty state read was not unreadable (rc $rc)"
rc=0
powercut_container_verdict "$gate" <<<$'caddy true 1010 0\nend' >/dev/null || rc=$?
[ "$rc" = 2 ] || fail "a state read without the boot time was not unreadable (rc $rc)"

powercut_budget_allows 100 5400 || fail "budget refused an early start"
powercut_budget_allows 5400 5400 && fail "budget allowed a start at the limit"

msg=$(powercut_control_verdict 1 4 'ERROR: Failed to open db')
case "$msg" in "REPRODUCED #2773"*"Failed to open db"*) ;; *) fail "reproduction not reported with its error line: $msg" ;; esac
msg=$(powercut_control_verdict 0 6 '')
case "$msg" in "not reproduced"*) ;; *) fail "clean control not reported: $msg" ;; esac
powercut_control_verdict 0 6 '' >/dev/null || fail "the control verdict must never fail"
powercut_control_verdict 1 x '' >/dev/null || fail "an unreadable control must not fail"

ok() { printf '%s\n' "$*" >>"$work/pass"; }
bad() { printf '%s\n' "$*" >>"$work/fail"; }
_powercut_informational_on
bad "S3 must stay informational"
ok "S3 ok"
_powercut_informational_off
[ ! -e "$work/fail" ] || fail "an informational row reached the failure counter"
bad "real"
[ "$(wc -l <"$work/fail" | tr -d ' ')" = 1 ] || fail "bad() was not restored"

_phase_provision_initial() { return 1; }
if phase_monerod_powercut >"$work/out" 2>&1; then fail "provisioning failure did not fail the phase"; fi
grep -q 'provisioning failed before the first cut' "$work/fail"

_phase_provision_initial() { return 0; }
_ssh() { return 0; }
: >"$work/fail"
if phase_monerod_powercut >"$work/out" 2>&1; then fail "a guest without monerod passed"; fi
grep -q 'runs no monerod' "$work/fail"

FAKE_BOOT=900
tick() { printf '%s\n' $(($(cat "$work/now") + $1)) >"$work/now"; }
date() { [ "$1" = +%s ] && cat "$work/now"; }
sleep() { tick "${1%.*}"; }
virsh() {
    if [ "$1" = destroy ]; then cp "$work/now" "$work/cut"; fi
    return 0
}
_ssh() {
    tick 1
    case "$*" in
    "date +%s") cat "$work/now" ;;
    *"podman restart"*) cp "$work/now" "$work/started" ;;
    *"StartedAt"*) printf '%s %s %s\n' "$(cat "$work/started")" "$(cat "$work/now")" "$FAKE_BOOT" ;;
    esac
}
info() { :; }
for target in 0 1 3 8 15 60; do
    printf '%s\n' $((2000 + target * 100)) >"$work/now"
    printf '900\n' >"$work/started"
    rm -f "$work/cut"
    _powercut_cut "$target" "T$target" >/dev/null || fail "cut at offset $target failed"
    delta=$(($(cat "$work/cut") - $(cat "$work/started")))
    [ "$delta" -ge "$target" ] && [ "$delta" -le $((target + 2)) ] || fail "cut for offset $target landed $delta s after the container start"
done
unset -f date sleep virsh _ssh info

unset POWERCUT_FILL
s4_out=$(
    set -u
    ok() { :; }
    bad() { :; }
    info() { printf '%s\n' "$*"; }
    _ssh() { return 0; }
    virsh() {
        [ "$1" = domstate ] && echo running
        return 0
    }
    _wait_ssh() { return 0; }
    _powercut_scenario_full_volume "a b c"
    echo S4-RETURNED
) || fail "scenario 4 aborted when the data mount read came back empty"
case "$s4_out" in *"S4 skipped: the monerod data mount is unreadable"*S4-RETURNED*) ;; *) fail "scenario 4 did not skip cleanly: $s4_out" ;; esac

s3_out=$(
    set -u
    ok() { :; }
    bad() { printf 'bad: %s\n' "$*"; }
    info() { printf '%s\n' "$*"; }
    it_skip_leg() { printf 'skip: %s\n' "$*"; }
    _powercut_control_apply() { return 0; }
    _boot_id() { return 1; }
    _powercut_error_line() { printf 'ERROR: stale-stage probe'; }
    _wait_ssh() { return 1; }
    POWERCUT_STARTED=$(date +%s)
    POWERCUT_FAIL_STAGE=recovery
    _powercut_scenario_control "a b c"
    echo S3-RETURNED
) || fail "scenario 3 aborted when the boot-id read failed"
case "$s3_out" in *REPRODUCED*) fail "a failed boot-id read was reported as a reproduction: $s3_out" ;; esac
case "$s3_out" in *"S3 stopped at cut 1: the boot-id step failed"*S3-RETURNED*) ;; *) fail "scenario 3 did not name the failed boot-id step: $s3_out" ;; esac

mkdir -p "$work/bin"
cat >"$work/bin/podman" <<'STUB'
#!/usr/bin/env bash
case "$2:$4" in
caddy:*Running*) [ "${POWERCUT_STUB_CADDY:-up}" = up ] && echo true || echo false ;;
xmrig-proxy:*Running*) echo false ;;
*:*StartedAt.Unix*) date +%s ;;
*:*ExitCode*) echo 0 ;;
*) exit 1 ;;
esac
STUB
chmod +x "$work/bin/podman"
recovered_out=$(
    POWERCUT_CONTAINERS_SEC=2
    ok() { printf 'ok: %s\n' "$*"; }
    bad() { printf 'bad: %s\n' "$*"; }
    sleep() { :; }
    _ssh() {
        local cmd="$1"
        PATH="$work/bin:$PATH" bash -c "$cmd"
    }
    _monerod_height() { echo 5; }
    _powercut_died() { echo 0; }
    _powercut_evidence() { :; }
    _powercut_recovered "R1" "caddy xmrig-proxy " && echo R1-OK
    POWERCUT_STUB_CADDY=down
    export POWERCUT_STUB_CADDY
    _powercut_recovered "R2" "caddy xmrig-proxy " || echo R2-FAILED
)
case "$recovered_out" in *"ok: R1: every container returned within 2 s (xmrig-proxy started in this boot, then held stopped by the dashboard sync gate)"*R1-OK*) ;; *) fail "a held gate container was not accepted through the guest state read: $recovered_out" ;; esac
case "$recovered_out" in *"bad: R2: not every container returned within 2 s (missing: caddy ;"*R2-FAILED*) ;; *) fail "a stopped container was not reported through the guest state read: $recovered_out" ;; esac

phase_file="$ROOT/tests/os/phases/monerod-powercut.sh"
bash -n "$phase_file"
grep -qF 'monerod-powercut) _run_phase monerod-powercut phase_monerod_powercut' "$ROOT/tests/os/run.sh" || fail "phase is not dispatched"
grep -q "printf 'tests/os/run.sh --image .*|monerod-powercut|.*all\]" "$ROOT/tests/os/run.sh" || fail "phase is not in the usage text"
grep -qF -- '--- monerod evidence (#2471) ---' "$ROOT/tests/os/phases/provision-power-cut.sh" || fail "evidence block moved"
echo 'selftest-monerod-powercut: PASS'
