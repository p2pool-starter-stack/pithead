#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/monerod-powercut-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2034
OS_RUN_SUITE=1 SCRIPT_DIR="$ROOT/tests/os" VM=selftest SERIAL="$work/serial"
# shellcheck source=tests/os/lib/redact-addr.sh
source "$ROOT/tests/os/lib/redact-addr.sh"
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

msg=$(powercut_control_verdict 1 4 'ERROR: Failed to open db' 'monerod did not answer get_info' 1)
case "$msg" in "REPRODUCED #2773"*"answer get_info"*"Failed to open db"*) ;; *) fail "reproduction not reported with its error line: $msg" ;; esac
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

s4_out=$(
    info() { printf '%s\n' "$*"; }
    _ssh() {
        case "$1" in
        *Mounts*) echo /data/monero-fixture ;;
        df*) echo 999999999 ;;
        *fallocate*) echo FILLED >&2 ;;
        esac
    }
    _monerod_height() { :; }
    _boot_id() { return 1; }
    _powercut_full_volume_body "a b c" 2>&1
)
case "$s4_out" in *FILLED* | *"scenario 4"*) fail "scenario 4 filled the volume of a monerod that answers no get_info: $s4_out" ;; esac
case "$s4_out" in *"S4 skipped: monerod does not answer get_info"*) ;; *) fail "scenario 4 did not log why it skipped: $s4_out" ;; esac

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
monerod:exit-code=*) echo "exit-code=${POWERCUT_STUB_EXIT:-0} running=$([ "${POWERCUT_STUB_MONEROD:-up}" = up ] && echo true || echo false)" ;;
monerod:*Running*StartedAt*)
    state="false ${POWERCUT_STUB_EXIT:-0}"
    [ "${POWERCUT_STUB_MONEROD:-up}" = down ] && [ ! -e "${POWERCUT_STUB_RACE:-/nonexistent}" ] || state="true 0"
    [ -z "${POWERCUT_STUB_RACE:-}" ] || : >"$POWERCUT_STUB_RACE"
    echo "$state $(date -d "@${POWERCUT_STUB_STARTED:-$(date +%s)}" "+%F %T.5 %z %Z")"
    exit "${POWERCUT_STUB_INSPECT_RC:-0}"
    ;;
caddy:*Running*) [ "${POWERCUT_STUB_CADDY:-up}" = up ] && echo true || echo false ;;
xmrig-proxy:*Running*) echo false ;;
tari:*Running*) echo false ;;
monerod:*Running*)
    [ "${POWERCUT_STUB_MONEROD:-up}" = up ] || [ -e "${POWERCUT_STUB_RACE:-/nonexistent}" ] && echo true || echo false
    [ -z "${POWERCUT_STUB_RACE:-}" ] || : >"$POWERCUT_STUB_RACE"
    ;;
*:*StartedAt.Unix*) echo "${POWERCUT_STUB_STARTED:-$(date +%s)}" ;;
--stream=false:*)
    echo "${POWERCUT_STUB_DIED-135}"
    exit "${POWERCUT_STUB_EVENTS_RC:-0}"
    ;;
*:*ExitCode*) [ -e "${POWERCUT_STUB_RACE:-/nonexistent}" ] && echo 0 || echo "${POWERCUT_STUB_EXIT:-0}" ;;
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

control() {
    (
        export POWERCUT_STUB_DIED="${POWERCUT_STUB_DIED-135}" POWERCUT_STUB_MONEROD="$2" PATH="$work/bin:$PATH"
        POWERCUT_CONTAINERS_SEC=1 POWERCUT_RPC_SEC=1 POWERCUT_STARTED=$(date +%s)
        ok() { :; }
        bad() { :; }
        info() { printf '%s\n' "$*"; }
        sleep() { command sleep 1; }
        _ssh() { bash -c "$1"; }
        _monerod_height() { printf '%s' "${CONTROL_HEIGHT:-}"; }
        _powercut_evidence() { :; }
        _powercut_error_line() { :; }
        _powercut_control_apply() { return 0; }
        _powercut_cycle() {
            POWERCUT_FAIL_STAGE=recovery
            _powercut_recovered "$2" "$3"
        }
        _wait_ssh() { return 1; }
        _powercut_scenario_control "$1"
    )
}
out=$(control "monerod tari " up)
case "$out" in *REPRODUCED*) fail "a missing tari was reported as a reproduction: $out" ;; esac
case "$out" in *"failed check: containers did not return (missing: tari)"*) ;; *) fail "the failed check is not named: $out" ;; esac
out=$(control "monerod " down)
case "$out" in *"REPRODUCED #2773"*"failed check: monerod did not return"*) ;; *) fail "a monerod that did not return is not a reproduction: $out" ;; esac
out=$(control "monerod " up)
case "$out" in *"REPRODUCED #2773"*"failed check: monerod did not answer get_info"*) ;; *) fail "a silent monerod is not a reproduction: $out" ;; esac

export POWERCUT_STUB_STARTED POWERCUT_STUB_EXIT POWERCUT_STUB_EVENTS_RC
for died in 78 ''; do
    out=$(POWERCUT_STUB_STARTED=1 POWERCUT_STUB_EXIT=1 POWERCUT_STUB_DIED=$died control "monerod " down)
    case "$out" in *REPRODUCED*) fail "a monerod with died exit '$died' was reported as a reproduction: $out" ;; esac
done
out=$(POWERCUT_STUB_EXIT=1 POWERCUT_STUB_DIED='' control "monerod " down)
case "$out" in *"REPRODUCED #2773"*"monerod exit code 1;"*) ;; *) fail "a monerod stopped in this boot without a died event lost its inspect exit code: $out" ;; esac
out=$(POWERCUT_STUB_EXIT=1 POWERCUT_STUB_DIED='' control "monerod " up)
case "$out" in *REPRODUCED*) fail "a running monerod's inspect exit code was taken as a crash: $out" ;; esac
exit_code() (
    export POWERCUT_STUB_DIED='' POWERCUT_STUB_MONEROD="${POWERCUT_STUB_MONEROD:-down}" POWERCUT_STUB_EXIT=1
    export POWERCUT_STUB_RACE POWERCUT_STUB_INSPECT_RC
    _ssh() { PATH="$work/bin:$PATH" bash -c "$1"; }
    _powercut_exit_code
)
out=$(POWERCUT_STUB_RACE="$work/restarted" exit_code)
[ "$out" = 1 ] || fail "a restart during the read changed the stopped instance's exit code: $out"
out=$(POWERCUT_STUB_INSPECT_RC=125 exit_code)
[ "$out" = unreadable ] || fail "a failed inspect that printed a state was accepted: $out"
out=$(POWERCUT_STUB_STARTED=1 exit_code)
[ -z "$out" ] || fail "an exit code from an earlier boot was accepted: $out"
out=$(POWERCUT_STUB_MONEROD=up exit_code)
[ -z "$out" ] || fail "a running monerod reported an exit code: $out"
out=$(POWERCUT_STUB_DIED=1 POWERCUT_STUB_EVENTS_RC=125 control "monerod " up)
case "$out" in *REPRODUCED*) fail "a failed event read was taken as a crash: $out" ;; esac
out=$(CONTROL_HEIGHT=5 POWERCUT_STUB_DIED=$'0\n0\n0\n0' control "monerod " up)
case "$out" in *REPRODUCED*) fail "a monerod that answers get_info was reported as a reproduction: $out" ;; esac
case "$out" in *"not reproduced"*"exceeded the died-event bound"*"monerod died 4 times"*) ;; *) fail "the exceeded died-event bound is not reported: $out" ;; esac
for read in _powercut_exit_code _powercut_died; do
    out=$(
        _ssh() {
            echo 1
            return 255
        }
        "$read"
    )
    [ "$out" = unreadable ] || fail "$read accepted the output of a failed connection: $out"
done

addr=$(printf '4%.0s' {1..95})
secret='rpc-login=monero:synthetic-pw'
started_line='2026-01-01 00:00:00.000 I New log categories: *:WARNING,daemon.rpc.payment:ERROR'
error_line() (
    _ssh() {
        printf '%b' "$LOG"
        return "${LOG_RC:-0}"
    }
    _powercut_error_line || true
)
out=$(LOG="E Failed to open db\n$started_line\n" error_line)
[ "$out" = 'E Failed to open db' ] || fail "the log-categories line hid the error line: $out"
out=$(LOG="$started_line\n" error_line)
[ -z "$out" ] || fail "the log-categories line was reported as an error: $out"
stamp='2026-01-01 00:00:00.000'
out=$(LOG="$stamp\tI 0 errors\n$stamp\tE Exception in main: Permission denied\n$stamp\tI 0 errors\n" error_line)
[ "$out" = "$stamp"$'\tE Exception in main: Permission denied' ] || fail "the error-level line was not selected: $out"
out=$(LOG="$stamp\tE Exception in main\nmv: cannot stat: failed\n" error_line)
[ "$out" = 'mv: cannot stat: failed' ] || fail "a later entrypoint failure was not selected: $out"
db_failed='Failed to commit a transaction to the db: Input/output error'
out=$(LOG="$stamp\tE Exception in cleanup_handle_incoming_blocks: $db_failed\n$stamp\tW $db_failed\n" error_line)
[ "$out" = "$stamp"$'\tE Exception in cleanup_handle_incoming_blocks: '"$db_failed" ] || fail "a later warning hid the error: $out"
out=$(LOG="$stamp\tW $db_failed\n$stamp\tW Still syncing\n" error_line)
[ "$out" = "$stamp"$'\tW '"$db_failed" ] || fail "a failure warning was lost although no error was logged: $out"
no_template='/usr/local/bin/entrypoint.sh: line 68: /home/ubuntu/bitmonero.conf.template: No such file or directory'
out=$(LOG="$stamp\tE Exception in main\nInitializing Monero configuration from template...\n$no_template\n" error_line)
[ "$out" = "$no_template" ] || fail "the entrypoint's missing-template diagnostic was not selected: $out"
out=$(LOG_RC=1 LOG='Error: no such container\n' error_line)
[ "$out" = 'monerod log unreadable' ] || fail "a failed log read is not reported as unreadable: $out"
out=$(LOG='' error_line)
[ "$out" = 'monerod log unreadable' ] || fail "an empty log read is not reported as unreadable: $out"
out=$(LOG="E refused $addr $secret\n" error_line)
case "$out" in *"$addr"* | *synthetic-pw*) fail "the error line is not redacted: $out" ;; esac
case "$out" in *'[redacted-address]'*) ;; *) fail "the redacted error line was lost: $out" ;; esac

evidence_out=$(
    _monerod_evidence() { :; }
    _ssh() {
        case "$1" in
        *State.Error*) printf 'state-error: %s %s\n' "$addr" "$secret" ;;
        *ContainerExitCode*) printf '78\n' ;;
        *) echo 0 ;;
        esac
    }
    _powercut_evidence
)
case "$evidence_out" in *"$addr"* | *synthetic-pw*) fail "the power-cut evidence is not redacted: $evidence_out" ;; esac
case "$evidence_out" in *'LAN-only guard (#2749)'*) ;; *) fail "the exit code did not come from the died event: $evidence_out" ;; esac

evidence_out=$(
    export POWERCUT_STUB_DIED='' POWERCUT_STUB_EXIT=78 POWERCUT_STUB_MONEROD=down
    _monerod_evidence() { :; }
    _ssh() { PATH="$work/bin:$PATH" bash -c "$1"; }
    _powercut_evidence
)
case "$evidence_out" in *'inspect: exit-code=78 running=false'*'LAN-only guard (#2749)'*) ;; *) fail "the inspect exit code is missing from the evidence: $evidence_out" ;; esac

out=$(
    _ssh() { PATH="$work/bin:$PATH" bash -c "$1"; }
    _powercut_started
)
[[ "$out" =~ ^[1-9][0-9]*\  ]] || fail "the container start time was not read through the guest: $out"

phase_file="$ROOT/tests/os/phases/monerod-powercut.sh"
[ "$(grep -c 'StartedAt.Unix' "$phase_file")" = 1 ] || fail "the StartedAt parse is written more than once"
bash -n "$phase_file"
grep -qF 'monerod-powercut) _run_phase monerod-powercut phase_monerod_powercut' "$ROOT/tests/os/run.sh" || fail "phase is not dispatched"
grep -q "printf 'tests/os/run.sh --image .*|monerod-powercut|.*all\]" "$ROOT/tests/os/run.sh" || fail "phase is not in the usage text"
grep -qF -- '--- monerod evidence (#2471) ---' "$ROOT/tests/os/phases/provision-power-cut.sh" || fail "evidence block moved"
echo 'selftest-monerod-powercut: PASS'
