#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export ROOT
scratch=$(command mktemp -d "${TMPDIR:-/tmp}/boot-gate-evidence.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    [ ! -f "${place:-}/trace" ] || sed 's/^/  trace: /' "$place/trace" >&2
    [ ! -f "${place:-}/log" ] || sed 's/^/  log: /' "$place/log" >&2
    exit 1
}
SOURCE="${BOOT_SOURCE:-$ROOT/os/overlay/pithead-boot}"
sed -n '/^gate_wait_started=/,$p' "$SOURCE" | sed 's|/dev/tty1 /dev/ttyS0|"$place/console"|' >"$scratch/loop.sh"
{ echo 'gate_polling || true' && tail -n 1 "$SOURCE"; } >"$scratch/end.sh"
[ -s "$scratch/loop.sh" ] && grep -q '^fail_boot ' "$scratch/end.sh" && grep -q 'in "$place/console"; do' "$scratch/loop.sh" || fail 'the production gate was not selected'

stub() {
    { printf '#!/usr/bin/env bash\n' && cat; } >"$place/$1"
    chmod +x "$place/$1"
}
fixture() {
    place=$scratch/$1
    mkdir -p "$place"/{bin,tls,tmp}
    printf 'old\n' >"$place/tls/wizard.crt"
    printf 'old\n' >"$place/served"
    echo 0 >"$place/clock"
    printf '{"to":"candidate"}\n' >"$place/inflight"
    : >"$place/trace"
    stub bin/curl <<<'echo "probe $(cat served)" >>trace; printf "401 0"'
    stub bin/docker <<'STUB'
case "$*" in
'compose ps -aq tor') echo cid ;;
inspect*) echo 'running unhealthy' ;;
'compose restart caddy') cp tls/wizard.crt served; echo restart >>trace ;;
*) exit 100 ;;
esac
STUB
    stub pithead <<<'echo "$1" >>trace; exec "./do-$1"'
    stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"fail\",\"message\":\"monerod is down (created)\"}]}"; exit 1'
    stub do-status <<<'echo "All expected services are up."'
    stub do-render <<<'exit 0'
    stub do-local-miner <<<'exit 0'
}
mktemp() {
    [[ "$*" != *"${NO_CAPTURE:-/none}"* ]] || return 1
    command mktemp "$@"
}
mv() {
    [ "${!#}" != "${NO_PUBLISH:-/none}" ] || return 1
    command mv "$@"
}
gate() (
    cd "$place" || exit 99
    set +e +u
    # shellcheck source=os/overlay/pithead-boot
    source "$SOURCE"
    set -u
    export TMPDIR="$place/tmp" PATH="$place/bin:$PATH" PITHEAD_TLS_DIR="$place/tls"
    # shellcheck disable=SC2034
    BOOT_DOCTOR_JSON="$place/doctor.json" BOOT_STATUS_LOG="$place/status.log" BOOT_FAIL_COUNT="$place/count"
    # shellcheck disable=SC2034
    OS_INFLIGHT="$place/inflight" hold_chain=0 migration_fingerprint='' gate_target=https://localhost/
    # shellcheck disable=SC2034
    gate_resolve_args=() BOOT_GATE_WAIT_SECONDS=${WINDOW:-60} BOOT_GATE_PROBE_SECONDS=${PROBE_SECONDS:-2}
    # shellcheck disable=SC2034
    PITHEAD_REBOOT_CMD=refused_at
    refused_at() { printf '%s\n' "$SECONDS" >"$place/refused"; }
    gate_probe_header() { :; }
    gate_url() { printf 'https|localhost|443\n'; }
    boot_gate_passed() { :; }
    commit_config_stamp() { :; }
    restore_data_floor_after_fallback() { :; }
    boot_publish_os_update_verdict() { :; }
    sync() { :; }
    rauc() { echo "rauc $*" >>trace; }
    # shellcheck disable=SC2034
    BOOT_GATE_CLOCK=${CLOCK:-/dev/null}
    sleep() { gate_clock && echo "$((gate_now + $1))" >"$place/clock" && SECONDS=$((SECONDS + ${CLOCK_STEP:-$1})); }
    # shellcheck disable=SC2034
    gate_deadline=20 gate_final_deadline=60 gate_timeout_reason=${LOOP_TIMEOUT:-} gate_unavailable_reason=${LOOP_UNAVAILABLE:-} gate_remint_state=${REMINT:-}
    SECONDS=0
    [ "$1" = loop ] || SECONDS=20
    # shellcheck disable=SC1090
    source "$scratch/$1.sh"
) >"$place/log" 2>&1
committed() { grep -qx 'rauc status mark-good' "$place/trace"; }
refuses() {
    gate "$1" && fail "$name returned success"
    ! committed || fail "$name marked the slot good"
    [ "$(cat "$place/refused")" -le 60 ] || fail "$name refused at second $(cat "$place/refused") of 60"
    [ "$(jq -r '.blocking | join("|")' "$place/inflight")" = "$2" ] ||
        fail "$name recorded $(jq -c .blocking "$place/inflight")"
    [ -z "$(find "$place" -name '*.pithead.*' -print -quit)$(find "$place/tmp" -mindepth 1 -print -quit)" ] ||
        fail "$name left a temporary capture"
}
commits() { gate "$1" && committed || fail "$name did not commit"; }
begin() { name=$1 && fixture "${1// /-}"; }

down='monerod is down (created)'
late='Health probe exceeded its time budget:'
none='Health probe returned no usable result:'

console_tee='echo "console $1" >>trace; exec "$(PATH=${PATH#*:} command -v tee)" "$@"'
deadline_cases() {
    begin 'network fault with complete evidence'
    commits end

    begin 'stalled final Tor lookup'
    stub bin/curl <<<'printf "000 0"; exit 7'
    stub bin/docker <<<'exec sleep 45'
    PROBE_SECONDS=30 refuses loop ''

    begin 'stalled final doctor'
    stub bin/curl <<<'[ -e decision ] || exit 7; printf "401 0"'
    stub bin/docker <<<'touch decision; case "$*" in inspect*) echo "running unhealthy" ;; *) echo cid ;; esac'
    stub do-doctor <<<'trap "" TERM; mktemp >/dev/null; sleep 45'
    PROBE_SECONDS=30 refuses loop "$late doctor"

    begin 'slow slot that turns healthy inside the reserved time'
    mkfifo "$place/console"
    stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"ok\"}]}"'
    stub bin/curl <<<'echo probe >>trace; [ "$(grep -c probe trace)" -ge 7 ] || exit 7; printf "401 0"'
    stub bin/docker <<<'case "$*" in inspect*) echo "running healthy" ;; *) echo cid ;; esac'
    stub bin/tee <<<"$console_tee"
    CLOCK=$place/clock commits loop
    ! grep -q '^console ' "$place/trace" || fail 'the console was written inside the last ten seconds'

    begin 'blocked console before the reserved time'
    mkfifo "$place/console"
    stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"ok\"}]}"'
    stub bin/curl <<<'echo probe >>trace; [ "$(grep -c probe trace)" -ge 20 ] || exit 7; printf "401 0"'
    stub bin/docker <<<'case "$*" in inspect*) echo "running healthy" ;; *) echo cid ;; esac'
    stub bin/tee <<<"$console_tee"
    CLOCK=$place/clock WINDOW=200 commits loop
    [ "$(grep -c '^console ' "$place/trace")" = 3 ] || fail "the blocked console was written $(grep -c '^console ' "$place/trace") times"

    begin 'network fault behind a dashboard that answers late'
    stub bin/curl <<<'echo probe >>trace; [ "$(grep -c probe trace)" -ge 20 ] || exit 7; printf "401 0"'
    WINDOW=200 commits loop

    begin 'Tor that is still starting at the reserve point'
    stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"ok\"}]}"'
    stub bin/docker <<<'case "$*" in inspect*) echo "running starting" ;; *) echo cid ;; esac'
    stub do-status <<<'echo "  … tor starting (health check pending)"; echo "All expected services are up."'
    commits loop
    grep -q 'network, not the slot (container tor: starting' "$place/log" || fail 'a starting Tor was not recorded as advisory'

    begin 'Tor that turns healthy during the last decision'
    stub do-doctor <<<'touch recovered; echo "{\"checks\":[{\"status\":\"ok\"}]}"'
    stub bin/docker <<<'case "$*" in inspect*) if [ -e recovered ]; then echo "running healthy"; else echo "running unhealthy"; fi ;; *) echo cid ;; esac'
    commits end
    grep -q 'doctor reports healthy' "$place/log" || fail 'a recovered network was recorded as advisory'

    begin 'health check still pending at the last decision'
    stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"ok\"}]}"'
    stub do-status <<<'echo "  … dashboard starting (health check pending)"; echo "All expected services are up."'
    refuses end 'container dashboard: starting (health check pending)'

    begin 'round that ends at the reserve point'
    stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"ok\"}]}"'
    stub bin/curl <<<'if grep -q "^54" clock; then printf "401 0"; else echo "54.00 0.00" >clock; exit 7; fi'
    stub bin/docker <<<'case "$*" in inspect*) echo "running healthy" ;; *) echo cid ;; esac'
    CLOCK=$place/clock commits loop

    for step in 3600 -3600; do
        [ -r /proc/uptime ] || break
        begin "wall clock that steps by $step seconds"
        stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"ok\"}]}"'
        stub bin/curl <<<'echo probe >>trace; [ "$(grep -c probe trace)" -ge 2 ] || exit 7; printf "401 0"'
        CLOCK=/proc/uptime CLOCK_STEP=$step commits loop
    done

    begin 'Tor lookup that prints an id and fails'
    stub bin/docker <<<'case "$*" in inspect*) echo "running unhealthy" ;; *) echo cid; exit 1 ;; esac'
    refuses end ''
    begin 'Tor inspection that prints and hangs'
    stub bin/docker <<<'case "$*" in inspect*) echo "running unhealthy"; exec sleep 20 ;; *) echo cid ;; esac'
    refuses end ''
    for broken in ps inspect; do
        begin "Tor $broken failing on the advisory recheck"
        BROKEN=$broken
        export BROKEN
        stub do-doctor <<<'echo "{\"checks\":[{\"status\":\"fail\",\"message\":\"Monero node is NOT following the chain\"}]}"; exit 1'
        stub bin/docker <<'STUB'
case "$*" in inspect*) verb=inspect; echo 'running unhealthy' ;; *) verb=ps; echo cid ;; esac
[ "$verb" = "$BROKEN" ] && grep -qx doctor trace && exit 1
exit 0
STUB
        refuses end 'Monero node is NOT following the chain'
    done
}
evidence_cases() {
    begin 'status capture that cannot be created'
    NO_CAPTURE="$place/status.log" LOOP_TIMEOUT=status refuses end "$down|$late status|$none status"
    begin 'status capture that cannot be published'
    stub do-status <<<'echo "  ⚠ dashboard UNHEALTHY"; echo "1 service(s) need attention (see above)."; exit 1'
    NO_PUBLISH="$place/status.log" refuses end "$down|$none status"
    begin 'status that dies after a network row'
    stub do-status <<<'echo "  ⚠ tor UNHEALTHY"; exit 1'
    refuses end "$down|container tor: UNHEALTHY|$none status"
    for code in 2 127 139; do
        begin "status that names a network row and exits $code"
        stub do-status <<<"echo '  ⚠ tor UNHEALTHY'; exit $code"
        refuses end "$down|container tor: UNHEALTHY|$none status"
        begin "doctor that writes a report and exits $code"
        stub do-doctor <<<"echo '{\"checks\":[{\"status\":\"fail\",\"message\":\"$down\"}]}'; exit $code"
        refuses end "$none doctor"
    done
    begin 'doctor that reports again after an unusable attempt'
    stub do-status <<<'echo "  ⚠ dashboard UNHEALTHY"; echo "1 service(s) need attention (see above)."; exit 1'
    LOOP_UNAVAILABLE=doctor refuses end "$down|container dashboard: UNHEALTHY"
    begin 'doctor capture that cannot be created'
    NO_CAPTURE="$place/doctor.json" refuses end "$none doctor"
    begin 'doctor capture that cannot be published'
    NO_PUBLISH="$place/doctor.json" refuses end "$none doctor"
    begin 'doctor that fails without a report'
    stub do-doctor <<<'exit 1'
    refuses end "$none doctor"
    for decision in loop end; do
        for report in '' '{"checks":[]}' '{"checks":[null]}' '{"checks":[{"status":"fail","message":"down"}]}'; do
            begin "doctor that passes with report '${report//:/=}' at $decision"
            stub do-doctor <<<"echo '$report'"
            refuses $decision "$none doctor"
        done
        for report in '' 'NAME IMAGE'; do
            begin "status that passes with '$report' at $decision"
            stub do-doctor <<<"$healthy"
            stub do-status <<<"echo '$report'"
            refuses $decision "$none status"
        done
    done
    begin 'doctor that fails without naming a check'
    stub do-doctor <<<'echo "{\"checks\":[]}"; exit 1'
    refuses end "$none doctor"
}

real_status() {
    stub do-status <<'STUB'
set -euo pipefail
source "$ROOT/pithead"
env_get() { [ "$1" != COMPOSE_PROFILES ] || echo local_node; }
os_migration_hold_active() { return 1; }
monero_chain_status_line() { :; }
tari_chain_status_line() { :; }
dashboard_sync_progress() { :; }
print_clearnet_banner() { :; }
dashboard_onion_status() { return 1; }
announce_stratum_auth() { :; }
announce_stratum_tls() { :; }
stack_status || exit 1
STUB
    stub bin/docker <<'STUB'
case "$*" in
'compose ps') ;;
'compose config --services') printf 'tor\n'; [ "$BROKEN" != services ] || exit 1; echo monerod; [ "$BROKEN" != pending ] || echo dashboard ;;
'compose ps -aq monerod') [ "$BROKEN" != lookup ] || exit 1; echo monerod ;;
'compose ps -aq '*) echo "${*##* }" ;;
inspect*dashboard) echo 'running starting' ;;
inspect*monerod) [ "$BROKEN" != inspect ] || { echo 'running unhealthy' && exit 1; }; echo 'created none' ;;
inspect*tor) echo 'running unhealthy' ;;
*) exit 100 ;;
esac
STUB
}
status_cases() {
    export BROKEN=none
    begin 'real status naming only network faults'
    real_status
    PROBE_SECONDS=5 commits end
    tor_row='container tor: running but UNHEALTHY'
    begin 'real status without a service list'
    real_status
    BROKEN=services PROBE_SECONDS=5 refuses end "$down|$none status"
    for broken in lookup inspect; do
        begin "real status with a failed container $broken"
        real_status
        BROKEN=$broken PROBE_SECONDS=5 refuses end "$down|container monerod: unknown|$tor_row"
    done
    begin 'real status with a dashboard that is still starting'
    real_status
    BROKEN=pending PROBE_SECONDS=5 refuses end "$down|container dashboard: starting (health check pending)|container monerod: created|$tor_row"
}

healthy='echo "{\"checks\":[{\"status\":\"ok\"}]}"'
proxy_cases() {
    begin 'restarted proxy that answers from its default site'
    stub do-doctor <<<"$healthy"
    stub bin/curl <<<'echo "probe $(cat served)" >>trace; if grep -qx restart trace; then printf "200 0"; else printf "401 0"; fi'
    printf 'new\n' >"$place/tls/wizard.crt"
    REMINT=restart-pending refuses loop ''
    begin 'restarted proxy that serves the dashboard'
    stub do-doctor <<<"$healthy"
    printf 'new\n' >"$place/tls/wizard.crt"
    REMINT=restart-pending commits loop
    [ "$(cat "$place/trace")" = $'restart\nprobe new\ndoctor\nstatus\nrauc status mark-good\nlocal-miner' ] ||
        fail 'the replacement proxy was not probed between its restart and the commit'

}

cert_doctor='if grep -q old tls/wizard.crt; then
    echo "{\"checks\":[{\"status\":\"fail\",\"message\":\"The dashboard certificate does not cover: fixture\"}]}"
    exit 1
fi
echo "{\"checks\":[{\"status\":\"ok\"}]}"'
render_cases() {
    begin 'render that replaces the certificate and hangs once'
    stub do-doctor <<<"$cert_doctor"
    stub do-render <<'STUB'
echo new >tls/wizard.crt
[ -e hung ] || { touch hung; sleep 20; }
echo rendered >>trace
STUB
    commits loop
    [ "$(cat "$place/trace")" = $'probe old\ndoctor\nrender\nrestart\nrender\nrendered\nprobe new\ndoctor\nstatus\nrauc status mark-good\nlocal-miner' ] ||
        fail 'a timed-out render was not repaired before the commit'
    begin 'certificate advisory that clears before the commit'
    stub do-doctor <<<'[ "$(grep -c doctor trace)" -ge 2 ] || { echo "{\"checks\":[{\"status\":\"fail\",\"message\":\"The dashboard certificate does not cover: fixture\"}]}"; exit 1; }; echo "{\"checks\":[{\"status\":\"ok\"}]}"'
    stub do-status <<<'[ "$(grep -c status trace)" -ge 2 ] || echo "  … tor starting (health check pending)"; echo "All expected services are up."'
    commits loop
    grep -q 'doctor reports healthy' "$place/log" || fail 'a cleared certificate fault was recorded as advisory'

    begin 'certificate that no render can cover after every attempt first failed'
    stub do-doctor <<<"$cert_doctor"
    stub do-render <<<'[ $(($(grep -c "^render$" trace) % 2)) = 0 ]'
    WINDOW=200 commits loop
    grep -q 'as its only failing check' "$place/log" || fail 'the exhausted certificate repair was not recorded as advisory'

    begin 'render that replaces the certificate and always hangs'
    stub do-doctor <<<"$cert_doctor"
    stub do-render <<<'echo new >tls/wizard.crt; sleep 20; echo rendered >>trace'
    refuses loop "The dashboard certificate does not cover: fixture|container caddy: certificate render failed|$late render"
    ! grep -qx rendered "$place/trace" || fail 'a hanging render ran past its budget'
    begin 'render that replaces the certificate while Caddy cannot restart'
    stub do-doctor <<<"$cert_doctor"
    stub do-render <<<'echo new >tls/wizard.crt'
    stub bin/docker <<<'exit 1'
    refuses loop 'The dashboard certificate does not cover: fixture|container caddy: certificate restart failed'

}

tor_doctor() {
    stub do-doctor <<STUB
source "\$ROOT/pithead"
env_get() { :; }
id() { echo 0; }
is_appliance() { :; }
container_is_running() { :; }
tor_recovery_mount() { pwd; }
tor_recovery_state_saturated() { :; }
curl() {
    [[ "\$*" =~ --max-time\ ([0-9]+) ]] && echo "socks limit \${BASH_REMATCH[1]}" >>trace
    sleep 4
    return 28
}
doctor() {
    $1
    [ "\$DR_FAIL" -eq 0 ]
}
DR_OK=0 DR_WARN=0 DR_FAIL=0 PITHEAD_VERSION=fixture
doctor_json || exit 1
STUB
}
doctor_cases() {
    begin 'shared Tor outage with slow SOCKS failures'
    tor_doctor 'check_tor_clearnet_egress; check_tor_circuit_history; check_monerod_synchronized'
    stub do-status <<<'echo "  ⚠ tor UNHEALTHY"; echo "1 service(s) need attention (see above)."; exit 1'
    PROBE_SECONDS=7 commits end
    grep -q "circuit-build-time history is saturated and clearnet egress is down" "$place/log" || fail 'the slow Tor outage committed without its advisory'
    [ "$(grep '^socks limit' "$place/trace")" = $'socks limit 15\nsocks limit 15' ] || fail 'the gate doctor ran unexpected SOCKS requests'

    begin 'timed-out doctor with an open capture'
    tor_doctor '[ -s "$DR_JSON_FILE" ] || dr_ok started; cp "$DR_JSON_FILE" "$PWD/capture-seen"; command sleep 20'
    PROBE_SECONDS=3 refuses end "$late doctor"
    grep -q started "$place/capture-seen" || fail 'the doctor fixture never opened its inner capture'
    rm "$place/capture-seen"
    (
        cd "$place"
        TMPDIR=$place/tmp timeout --kill-after=2 3 ./do-doctor >/dev/null 2>&1 || true
    )
    [ -s "$place/capture-seen" ] || fail 'the direct doctor fixture never opened its inner capture'
    for _ in $(seq 30); do
        [ -n "$(find "$place/tmp" -mindepth 1 -print -quit)" ] || break
        command sleep 0.1
    done
    [ -z "$(find "$place/tmp" -mindepth 1 -print -quit)" ] || fail 'a terminated doctor left its inner capture'

}

groups=()
for group in deadline evidence status proxy render doctor; do
    "${group}_cases" &
    groups+=("$!")
done
result=0
for group in "${groups[@]}"; do wait "$group" || result=1; done
[ "$result" -eq 0 ] || exit 1
printf 'selftest-boot-gate-evidence: deadline, evidence, proxy repair and Tor diagnosis controls passed\n'
