#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/boot-gate-deadline.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
# shellcheck source=os/overlay/pithead-boot
source "${BOOT_SOURCE:-$ROOT/os/overlay/pithead-boot}"
declare -F gate_run >/dev/null || fail 'health probes have no shared deadline wrapper'
BOOT_DOCTOR_JSON="$scratch/doctor.json"
BOOT_STATUS_LOG="$scratch/status.log"
BOOT_GATE_CLOCK=/dev/null
BOOT_GATE_PROBE_SECONDS=1
started=$SECONDS
result=0
gate_run doctor bash -c 'trap "" TERM; sleep 30' || result=$?
[ "$result" -ne 0 ] || fail 'a stuck probe succeeded'
[ "$((SECONDS - started))" -le 5 ] || fail 'a stuck probe escaped its kill bound'
[ "$gate_timeout_reason" = doctor ] || fail 'the timeout cause was lost'
BOOT_GATE_PROBE_SECONDS=30
gate_deadline=$SECONDS
gate_run doctor touch "$scratch/expired" && fail 'an expired gate ran another probe'
[ ! -e "$scratch/expired" ] || fail 'an expired gate executed a command'
unset gate_deadline
mkdir "$scratch/stack"
cat >"$scratch/stack/pithead" <<'STUB'
#!/usr/bin/env bash
case "$1" in
doctor) printf '{"checks":[{"status":"ok"}]}\n' ;;
status) printf '  ⚠ dashboard UNHEALTHY\n1 service(s) need attention (see above).\n' && exit 1 ;;
esac
STUB
chmod +x "$scratch/stack/pithead"
(
    cd "$scratch/stack"
    gate_ready 200 10 && fail 'an unhealthy status with exit zero committed'
    [ "$(boot_status_blocking)" = 'container dashboard: UNHEALTHY' ] || fail 'the blocking container was lost'
)
(
    cd "$scratch/stack"
    timeout() {
        printf '{"checks":[{"status":"fail","message":"The dashboard certificate does not cover: test"}]}\n'
        return 124
    }
    gate_doctor_ran=0
    gate_ready 200 10 && fail 'a partial timed-out doctor committed'
    [ "$gate_doctor_ran" -eq 0 ] || fail 'a timed-out doctor became a certificate advisory'
)
awk '/^gate_wait_started=/{capture=1} capture{print}' "$ROOT/os/overlay/pithead-boot" >"$scratch/loop.sh"
[ -s "$scratch/loop.sh" ] || fail 'the production gate loop was not selected'
for scenario in unhealthy early-timeout slow-dashboard slow-doctor slow-status slow-render late-success late-status healthy; do
    result=0
    (
        cd "$scratch/stack"
        SECONDS=0
        BOOT_GATE_WAIT_SECONDS=60
        gate_target=https://localhost/.pithead-boot-health
        gate_resolve_args=()
        gate_advisory=''
        OS_INFLIGHT="$scratch/no-update"
        hold_chain=0
        migration_fingerprint=''
        sync() { :; }
        commit_config_stamp() { :; }
        restore_data_floor_after_fallback() { :; }
        boot_publish_os_update_verdict() { :; }
        docker() { return 1; }
        gate_probe_header() { :; }
        curl() {
            printf '200 10'
            [ "$scenario" != slow-dashboard ] || return 28
            [ "$scenario" != early-timeout ] || [ "$SECONDS" -gt 0 ] || return 28
        }
        sleep() { SECONDS=$((SECONDS + $1)); }
        gate_blocked_only_by_cert() { [ "$scenario" = slow-render ]; }
        gate_cert_advisory_ready() { return 1; }
        boot_gate_passed() { touch "$scratch/committed-$scenario"; }
        rauc() { touch "$scratch/committed-$scenario"; }
        fail_boot() {
            [ "$SECONDS" -le 63 ] || fail "deadline exceeded: $scenario ($SECONDS seconds)"
            if grep -qs 'earlier run' "$BOOT_DOCTOR_JSON" "$BOOT_STATUS_LOG"; then
                printf 'stale\n' >"$scratch/stale-$scenario"
            fi
            printf '%s\n' "${gate_timeout_reason:-unhealthy}" >"$scratch/reason-$scenario"
            exit 1
        }
        timeout() {
            [ "$1" != 1800 ] || return 0
            [ "$1" = --kill-after=2 ] || fail 'probe has no forced-kill grace'
            local budget=$2 operation=$4 duration=0
            [ "$3" != env ] || operation=$6
            [ "$3" != curl ] || {
                curl
                return
            }
            shift 2
            case "$scenario:$operation" in
            slow-doctor:doctor | slow-status:status | slow-render:render) duration=120 ;;
            unhealthy:doctor) duration=20 ;;
            late-success:doctor) SECONDS=60 ;;
            esac
            if [ "$duration" -gt "$budget" ]; then
                SECONDS=$((SECONDS + budget + 2))
                printf '{"checks":[{"status":"fail","message":"The dashboard certificate does not cover: test"}]}\n'
                return 124
            fi
            SECONDS=$((SECONDS + duration))
            case "$operation" in
            doctor)
                printf '{"checks":[{"status":"%s"}]}\n' "$([ "$scenario" = slow-render ] && echo fail || echo ok)"
                [ "$scenario" != slow-render ]
                ;;
            status)
                case "$scenario" in
                unhealthy | early-timeout | slow-doctor | slow-render) printf '  ⚠ dashboard UNHEALTHY\nAll expected services are up.\n' ;;
                *) printf 'All expected services are up.\n' ;;
                esac
                [ "$scenario" != late-status ] || SECONDS=60
                ;;
            local-miner) return 0 ;;
            *) return 0 ;;
            esac
        }
        printf '{"checks":[{"status":"fail","message":"earlier run"}]}\n' >"$BOOT_DOCTOR_JSON"
        printf '  ✗ caddy earlier run\n' >"$BOOT_STATUS_LOG"
        # shellcheck disable=SC1090
        source "$scratch/loop.sh"
    ) >"$scratch/$scenario.log" 2>&1 || result=$?
    if [ "$scenario" = healthy ]; then
        [ "$result" -eq 0 ] && [ -f "$scratch/committed-$scenario" ] || fail 'healthy slot did not commit'
    else
        [ "$result" -eq 1 ] && [ -s "$scratch/reason-$scenario" ] || {
            cat "$scratch/$scenario.log" >&2
            fail "failure did not reach bounded recovery: $scenario"
        }
        [ ! -f "$scratch/committed-$scenario" ] || fail "failed slot committed: $scenario"
        [ ! -e "$scratch/stale-$scenario" ] || fail "evidence from an earlier run reached the rollback cause: $scenario"
    fi
done
[ "$(cat "$scratch/reason-early-timeout")" = unhealthy ] || fail 'a recovered probe timeout was reported as the final cause'
(
    gate_target=https://localhost/.pithead-boot-health
    gate_resolve_args=()
    gate_probe_header() { :; }
    timeout() {
        printf '200 10'
        return 124
    }
    gate_timeout_reason=''
    gate_probe_dashboard
    [ "$gate_timeout_reason" = dashboard ] || fail 'dashboard timeout cause was lost in a subshell'
    [ "$code" = 000 ] && [ "$size" = 0 ] || fail 'partial dashboard timeout output remained healthy'
    if gate_ready "$code" "$size"; then fail 'a partial timed-out dashboard response committed'; fi
)
(
    cd "$scratch/stack"
    gate_remint_state=restart-pending
    PITHEAD_CADDY_RESTART_CMD=false
    gate_target=https://localhost/.pithead-boot-health
    gate_resolve_args=()
    gate_probe_header() { :; }
    timeout() {
        shift 2
        "$@"
    }
    curl() { printf '200 10'; }
    gate_ready 200 10 && fail 'a pending Caddy restart permitted commit'
    gate_probe_dashboard
    [ "$code" = 000 ] || fail 'the dashboard was probed behind a failed Caddy restart'
    [ "$gate_remint_state" = restart-pending ] || fail 'a failed Caddy restart lost its pending state'
    PITHEAD_CADDY_RESTART_CMD=true
    cat >pithead <<'HEALTHY'
#!/usr/bin/env bash
case "$1" in
doctor) printf '{"checks":[{"status":"ok"}]}\n' ;;
status) printf 'All expected services are up.\n' ;;
esac
HEALTHY
    chmod +x pithead
    gate_probe_dashboard
    [ "$gate_remint_state" = reminted ] || fail 'the probe did not retry the Caddy restart'
    gate_ready "$code" "$size" || fail 'a recovered Caddy restart still prevented commit'
    [ "$gate_remint_state" = reminted ] || fail 'a successful restart did not clear its pending state'
)
printf '{"to":"fault"}\n' >"$scratch/inflight.json"
printf '{"checks":[]}\n' >"$BOOT_DOCTOR_JSON"
printf '  ⚠ dashboard UNHEALTHY\n' >"$BOOT_STATUS_LOG"
for failures in 1 2; do
    rm -f "$scratch/rebooted" "$scratch/extra-status"
    result=0
    (
        BOOT_FAIL_COUNT="$scratch/failure-count"
        OS_INFLIGHT="$scratch/inflight.json"
        gate_deadline=$SECONDS
        gate_timeout_reason=doctor
        gate_remint_state=restart-pending
        PITHEAD_REBOOT_CMD="touch $scratch/rebooted"
        boot_status() { touch "$scratch/extra-status"; }
        fail_boot 'the stack never became healthy (serving + doctor + status)'
    ) >"$scratch/recovery-$failures.log" 2>&1 || result=$?
    [ "$result" -eq 1 ] || fail 'failed boot returned success'
    [ "$(cat "$scratch/failure-count")" = "$failures" ] || fail 'failure budget changed'
    [ -e "$scratch/extra-status" ] || fail 'recovery did not refresh the container status'
    if [ "$failures" -eq 1 ]; then
        [ -e "$scratch/rebooted" ] || fail 'first failure did not reboot'
    else
        [ ! -e "$scratch/rebooted" ] || fail 'fallback failure rebooted again'
    fi
done
jq -e '.blocking == ["container dashboard: UNHEALTHY", "container caddy: certificate restart failed", "Health probe exceeded its time budget: doctor"]' \
    "$scratch/inflight.json" >/dev/null || fail 'fallback lost its retained cause'
printf '{"to":"fault"}\n' >"$scratch/inflight.json"
: >"$BOOT_STATUS_LOG"
cat >"$scratch/stack/pithead" <<'STUB'
#!/usr/bin/env bash
case "$1" in
doctor) printf '{"checks":[{"status":"ok"}]}\n' ;;
status) printf '  ⚠ dashboard UNHEALTHY\n1 service(s) need attention (see above).\n' && exit 1 ;;
esac
STUB
(
    cd "$scratch/stack"
    BOOT_FAIL_COUNT="$scratch/refused-count"
    OS_INFLIGHT="$scratch/inflight.json"
    gate_deadline=$SECONDS
    gate_timeout_reason=''
    PITHEAD_REBOOT_CMD=true
    fail_boot 'the stack never became healthy (serving + doctor + status)' || true
) >"$scratch/refused.log" 2>&1 || true
jq -e '.blocking | index("container dashboard: UNHEALTHY") != null' "$scratch/inflight.json" >/dev/null ||
    fail 'a refused dashboard fault boot recorded no cause'
printf '{"to":"fault"}\n' >"$scratch/inflight.json"
printf '  ⚠ tor UNHEALTHY\n' >"$BOOT_STATUS_LOG"
(
    cd "$scratch/stack"
    BOOT_FAIL_COUNT="$scratch/stale-count"
    OS_INFLIGHT="$scratch/inflight.json"
    gate_deadline=$SECONDS
    gate_timeout_reason=status
    PITHEAD_REBOOT_CMD=true
    fail_boot 'the stack never became healthy (serving + doctor + status)' || true
) >"$scratch/stale.log" 2>&1 || true
jq -e '.blocking == ["container dashboard: UNHEALTHY", "Health probe exceeded its time budget: status"]' "$scratch/inflight.json" >/dev/null ||
    fail 'the rollback cause named an earlier fault instead of the current one'
(
    cd "$scratch/stack"
    gate_deadline=$((SECONDS + 60))
    gate_timeout_reason=''
    timeout() {
        shift 2
        "$@"
    }
    : >"$BOOT_STATUS_LOG"
    gate_probe_header() { :; }
    gate_url() { printf 'https|localhost|443\n'; }
    gate_target_url() { printf 'https://localhost/\n'; }
    gate_resolve_spec() { :; }
    curl() { printf '200 10'; }
    gate_tor_transport_verdict() { printf 'wedged\n'; }
    rauc() { touch "$scratch/late-commit"; }
    gate_network_advisory_commit && fail 'a late network advisory committed past an unhealthy container'
    [ ! -e "$scratch/late-commit" ] || fail 'a late network advisory marked the slot good'
    [ "$(boot_status_blocking)" = 'container dashboard: UNHEALTHY' ] || fail 'a late network advisory never read the status rows'
)
{ echo 'gate_polling || true' && tail -n 1 "$ROOT/os/overlay/pithead-boot"; } >"$scratch/tail.sh"
grep -q '^fail_boot ' "$scratch/tail.sh" || fail 'the production window end was not selected'
window_end() {
    local curl_output=$1 curl_result=$2 doctor_result=$3 loop_reason=$4 remint=$5 result=0
    local network_fault='Monero node is NOT following the chain'
    local doctor_fault=${6:-$network_fault} status_result=${7:-0}
    rm -f "$scratch/window-commit"
    printf '{"to":"fault"}\n' >"$scratch/inflight.json"
    (
        cd "$scratch/stack"
        BOOT_FAIL_COUNT="$scratch/window-count"
        rm -f "$BOOT_FAIL_COUNT"
        OS_INFLIGHT="$scratch/inflight.json"
        PITHEAD_REBOOT_CMD=true
        gate_deadline=$SECONDS gate_final_deadline=$((SECONDS + 60))
        gate_timeout_reason=$loop_reason
        gate_remint_state=$remint
        printf '{"checks":[{"status":"fail","message":"%s"}]}\n' "$network_fault" >"$BOOT_DOCTOR_JSON"
        : >"$BOOT_STATUS_LOG"
        gate_probe_header() { :; }
        gate_url() { printf 'https|localhost|443\n'; }
        boot_gate_passed() { :; }
        commit_config_stamp() { :; }
        boot_publish_os_update_verdict() { :; }
        restore_data_floor_after_fallback() { :; }
        sync() { :; }
        rauc() { touch "$scratch/window-commit"; }
        timeout() {
            [ "$1" != 1800 ] || return 0
            shift 2
            case "$*" in
            curl*)
                printf '%s' "$curl_output"
                return "$curl_result"
                ;;
            *'pithead doctor'*)
                printf '{"checks":[{"status":"fail","message":"%s"}]}\n' "$doctor_fault"
                return "$doctor_result"
                ;;
            *'pithead status'*)
                printf 'All expected services are up.\n'
                return "$status_result"
                ;;
            *'compose ps'*) printf 'torcid\n' ;;
            *inspect*) printf 'running unhealthy\n' ;;
            esac
        }
        # shellcheck disable=SC1091
        source "$scratch/tail.sh"
    ) >"$scratch/window.log" 2>&1 || result=$?
    return "$result"
}
window_refused() {
    local cause=$1 label=$2
    shift 2
    window_end "$@" && fail "the window end committed: $label"
    [ ! -e "$scratch/window-commit" ] || fail "the window end marked the slot good: $label"
    jq -e --arg cause "$cause" '.gate == "failed" and (.blocking - ["Monero node is NOT following the chain"]) == ($cause | split("|"))' "$scratch/inflight.json" >/dev/null ||
        fail "the window end recorded the wrong cause: $label: $(cat "$scratch/inflight.json")"
}
window_end '200 10' 0 1 '' '' && [ -e "$scratch/window-commit" ] || {
    cat "$scratch/window.log" >&2
    fail 'the window end refused a network-only fault'
}
budget='Health probe exceeded its time budget:'
window_refused "$budget dashboard" 'hanging dashboard' '000 0' 28 1 dashboard ''
window_refused "$budget dashboard" 'dashboard that hangs only now' '000 0' 28 1 '' ''
window_refused "$budget dashboard" 'partial dashboard reply' '200 10' 28 1 '' ''
window_refused "$budget dashboard" 'killed dashboard probe' '200 10' 137 1 '' ''
window_refused "$budget doctor" 'refused dashboard after a stuck doctor' '000 0' 7 1 doctor ''
window_refused "$budget doctor" 'answered dashboard before a stuck doctor' '200 10' 0 124 dashboard ''
window_refused "$budget status" 'stuck status' '200 10' 0 1 '' '' '' 124
for probe in dashboard doctor status; do
    window_refused 'slot fault' "recovered $probe before a slot fault" '200 10' 0 1 "$probe" '' 'slot fault'
done
window_refused "slot fault|$budget render" 'stuck render before a slot fault' '200 10' 0 1 render '' 'slot fault'
window_refused "$budget dashboard" 'refused dashboard after a hanging one' '000 0' 7 1 dashboard ''
window_refused "container caddy: certificate restart failed|$budget caddy-restart" 'stuck Caddy restart' '200 10' 0 1 caddy-restart restart-pending
window_refused 'container caddy: certificate restart failed' 'pending Caddy restart' '200 10' 0 1 '' restart-pending
mkdir "$scratch/hung-bin"
printf '#!/usr/bin/env bash\nexec sleep 30\n' >"$scratch/hung-bin/docker"
chmod +x "$scratch/hung-bin/docker"
started=$SECONDS
verdict=$(
    PATH="$scratch/hung-bin:$PATH"
    BOOT_GATE_PROBE_SECONDS=1
    gate_deadline=$SECONDS
    gate_tor_transport_verdict
)
[ "$verdict" = down ] || fail 'a hung engine produced a Tor verdict'
[ "$((SECONDS - started))" -le 10 ] || fail 'a hung engine escaped the Tor probe bound'
(
    cd "$scratch/stack"
    unset gate_deadline
    gate_timeout_reason=''
    printf '{"checks":[{"status":"fail","message":"earlier fault"}]}\n' >"$BOOT_DOCTOR_JSON"
    printf '  ⚠ dashboard UNHEALTHY\n' >"$BOOT_STATUS_LOG"
    timeout() {
        printf 'partial'
        return 124
    }
    boot_doctor && fail 'a timed-out doctor succeeded'
    boot_status && fail 'a timed-out status succeeded'
    jq -e '.checks[0].message == "earlier fault"' "$BOOT_DOCTOR_JSON" >/dev/null || fail 'a timed-out doctor erased the earlier cause'
    [ "$(boot_status_blocking)" = 'container dashboard: UNHEALTHY' ] || fail 'a timed-out status erased the earlier cause'
    timeout() {
        printf '  ✗ caddy exited\n'
        return 124
    }
    boot_status && fail 'a timed-out status with a fault row succeeded'
    [ "$(boot_status_blocking)" = $'container dashboard: UNHEALTHY\ncontainer caddy: exited' ] || fail 'a timed-out status with a fault row lost a cause'
    [ -z "$(find "$scratch" -name '*.pithead.*' -print -quit)" ] || fail 'a timed-out probe left a temporary capture'
)
sed -n "/journalctl -u pithead-boot.*| awk '\$/,/^    '; then/p" "$HERE/phases/update-healthgate-leg.sh" | sed '1d;$d' >"$scratch/timing.awk"
[ -s "$scratch/timing.awk" ] || fail 'the KVM timing verdict was not selected'
for finish in 970 975 976 9 missing; do
    printf '[   10.000] host pithead-boot: health gate started; deadline 960 seconds\n' >"$scratch/journal"
    if [ "$finish" != missing ]; then
        printf '[ %s.000] host pithead-boot: the stack never became healthy (serving + doctor + status)\n' "$finish" >>"$scratch/journal"
    fi
    result=0
    awk -f "$scratch/timing.awk" "$scratch/journal" || result=$?
    case "$finish:$result" in
    970:0 | 975:0 | 976:1 | 9:1 | missing:1) ;;
    *) fail "KVM timing verdict accepted or rejected the wrong journal: $finish" ;;
    esac
done
printf 'selftest-boot-gate-deadline: probe, restart, recovery and journal controls passed (nine production-loop scenarios)\n'
