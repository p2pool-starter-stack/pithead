#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/tor-heal-saturated-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
guest="$ROOT/tests/os/tor-heal-saturated-guest.sh"
# shellcheck disable=SC2034
OS_RUN_SUITE=1 SCRIPT_DIR="$ROOT/tests/os"
# shellcheck source=tests/os/phases/tor-heal-saturated.sh
source "$ROOT/tests/os/phases/tor-heal-saturated.sh"
ok() { printf '%s\n' "$*" >>"$work/pass"; }
bad() { printf '%s\n' "$*" >>"$work/fail"; }
_phase_provision_initial() { return "${provision_rc:-0}"; }
_ssh() {
    [ "$SSH_TIMEOUT" = 13000 ] && [ "$1" = 'timeout 12500 bash -s' ]
    cat >"$work/guest-script"
    return "${guest_rc:-0}"
}
phase_tor_heal_saturated
cmp "$guest" "$work/guest-script"
grep -q '#3118' "$work/pass"
rm "$work/guest-script"
provision_rc=1
if phase_tor_heal_saturated; then exit 1; fi
[ ! -e "$work/guest-script" ]
provision_rc=0 guest_rc=17
SSH_ERR="$work/ssh-err"
echo "Tor heal guest failed at fixture-stage (line 1, exit 17) 4$(head -c 94 /dev/zero | tr '\0' A)" >"$SSH_ERR"
phase_tor_heal_saturated >"$work/phase-output"
grep -q 'Guest stderr: Tor heal guest failed at fixture-stage' "$work/phase-output"
if grep -q 'AAAAAAAAAAAAAAAAAAAA' "$work/phase-output"; then exit 1; fi
[ "$(wc -l <"$work/fail" | tr -d " ")" = 2 ]
grep -qx 'gateway=127.0.0.1' "$guest"

(
    work="$work/configure"
    mkdir -p "$work/stack"
    cd "$work/stack"
    printf '{}\n' >config.json
    cat >pithead <<'STUB'
#!/usr/bin/env bash
[ "$*" = 'apply -y' ] || exit 23
STUB
    chmod +x pithead
    # shellcheck disable=SC2034
    gateway=192.0.2.1
    eval "$(sed -n '/^configure() {/,/^}/p' "$guest")"
    configure false
    jq -e '.tor.auto_heal == false and (.notifications | has("tor") | not)' config.json >/dev/null
    configure true
    jq -e '.tor.auto_heal == true and (.notifications.webhooks | length == 1)' config.json >/dev/null
)

(
    control="$work/actions"
    mkdir -p "$control/results"
    eval "$(sed -n '/^newnym_applied() {/,/^}/p' "$guest")"
    printf '{"status":"applied","action":"tor-newnym","ts":99}\n' >"$control/results/old.json"
    printf '{"status":"rejected","action":"tor-newnym","ts":101}\n' >"$control/results/rejected.json"
    printf '{"status":"applied","action":"tor-history","ts":101}\n' >"$control/results/history.json"
    [ "$(newnym_applied 100)" -eq 0 ]
    printf '{"status":"applied","action":"tor-newnym","ts":100}\n' >"$control/results/first.json"
    printf '{"status":"applied","action":"tor-dropguards","ts":101}\n' >"$control/results/second.json"
    [ "$(newnym_applied 100)" -eq 2 ]
)

(
    work="$work/reset-verdict" control="$work/control" data="$work/data" before=0
    mkdir -p "$work" "$control" "$data"
    printf '100\n' >"$control/tor-recovery-at"
    identities() { echo key; }
    docker() { return 0; }
    sleep() { echo "$(($(cat "$work/clock") + 30))" >"$work/clock"; }
    date() { cat "$work/clock"; }
    backup_count() { find "$data" -name 'state.backup.*' | wc -l; }
    eval "$(sed -n '/^saturated() {/,/^}/p' "$guest")"
    export -f identities docker sleep date backup_count saturated
    export work control data before
    sed -n '/^stage=verify-recovery/,$p' "$guest" >"$work/verdict.sh"
    alerted='{"text":"its circuit-build-time history is saturated; NEWNYM cannot clear it"}'
    reset='{"text":"Tor heal reset circuit state and guards through tor-recover;"}'
    poisoned() { printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n'; }
    verdict() {
        echo key >"$work/identities"
        printf 'TotalBuildTimes 5\n' >"$data/state"
        poisoned >"$data/state.backup.100"
        printf '%s\n' "$alerted" "$reset" >"$work/alerts.jsonl"
        echo 0 >"$work/clock"
        eval "${1:-:}"
        bash -e "$work/verdict.sh"
    }
    verdict >/dev/null
    for broken in 'poisoned >"$data/state"' ': >"$data/state"' 'echo other >"$work/identities"' ': >"$data/state.backup.100"' 'rm "$data/state.backup.100"' \
        'printf "%s\n" "$alerted" >"$work/alerts.jsonl"' 'printf "%s\n" "$reset" >"$work/alerts.jsonl"' \
        'printf "%s\n" "$alerted" "$reset" "$reset" >"$work/alerts.jsonl"'; do
        if verdict "$broken" >/dev/null 2>&1; then
            echo "verdict accepted: $broken" >&2
            exit 1
        fi
    done
)

(
    work="$work/observe-disabled" control="$work/control" data="$work/data" before=0
    mkdir -p "$work" "$control/results" "$data"
    date() { cat "$work/clock"; }
    sleep() { echo "$(($(cat "$work/clock") + 1800))" >"$work/clock"; }
    backup_count() { find "$data" -name 'state.backup.*' | wc -l | tr -d ' '; }
    eval "$(sed -n '/^saturated() {/,/^}/p;/^write_poison() {/,/^}/p' "$guest")"
    export -f date sleep backup_count saturated write_poison
    export work control data before
    sed -n '/^stage=observe-disabled/,/^echo .PASS: auto-heal off/p' "$guest" >"$work/disabled.sh"
    observe() {
        rm -f "$control/results"/*.json "$data"/state.backup.*
        : >"$work/original-state"
        write_poison
        echo 1000 >"$work/clock"
        eval "${1:-:}"
        bash -e "$work/disabled.sh"
    }
    observe >/dev/null
    observe 'printf "TotalBuildTimes 5\n" >"$data/state"' >/dev/null
    observe 'printf "{\"status\":\"rejected\",\"action\":\"tor-newnym\",\"ts\":1001}\n" >"$control/results/a.json"' >/dev/null
    observe 'printf "{\"status\":\"applied\",\"action\":\"tor-newnym\",\"ts\":999}\n" >"$control/results/a.json"' >/dev/null
    for action in tor-newnym tor-dropguards tor-recover; do
        if observe "printf '{\"status\":\"applied\",\"action\":\"$action\",\"ts\":1001}\\n' >\"\$control/results/a.json\"" >/dev/null 2>&1; then
            echo "auto-heal off accepted an applied $action" >&2
            exit 1
        fi
    done
    if observe ': >"$data/state.backup.1"' >/dev/null 2>&1; then
        echo 'auto-heal off accepted a state backup' >&2
        exit 1
    fi
)

restore_case() (
    work="$work/restore-$1-$2"
    data="$work/data"
    mkdir -p "$data" "$work/stack"
    cd "$work/stack"
    printf 'original config\n' >"$work/config.json"
    printf 'changed config\n' >config.json
    printf 'original state\n' >"$work/original-state"
    printf 'changed state\n' >"$data/state"
    cat >pithead <<'STUB'
#!/usr/bin/env bash
[ "$*" = 'apply -y' ] || exit 23
printf 'apply completed\n'
STUB
    chmod +x pithead
    printf 'omitted-log-prefix\n' >"$work/diagnostic.log"
    head -c 5000 /dev/zero | tr '\0' _ >>"$work/diagnostic.log"
    printf '\nretained-log-tail --wallet 4%s\n' "$(head -c 94 /dev/zero | tr '\0' A)" >>"$work/diagnostic.log"
    # shellcheck disable=SC2034
    sink_started=$3
    systemctl() {
        printf 'sink stopped\n' >"$work/sink-stopped"
        return "${sink_stop_rc:-0}"
    }
    docker() {
        printf 'compose command: %s\n' "$*"
        if [ "$*" = 'compose stop tor' ]; then return "$stop_rc"; fi
    }
    stop_rc=$2
    eval "$(sed -n '/^scrub() {/p;/^restore() {/,/^}/p' "$guest")"
    trap restore EXIT
    exit "$1"
)
restore_case 0 0 1 >"$work/restore-success"
grep -q 'Guest restoration exit: 0; original exit: 0' "$work/restore-success"
cmp "$work/restore-0-0/original-state" "$work/restore-0-0/data/state"
if restore_case 17 0 0 >"$work/restore-original-failure"; then exit 1; else [ "$?" = 17 ]; fi
grep -q 'Guest restoration exit: 0; original exit: 17' "$work/restore-original-failure"
grep -q 'Guest command log: restore.log' "$work/restore-original-failure"
grep -q 'retained-log-tail' "$work/restore-original-failure"
if grep -q 'omitted-log-prefix' "$work/restore-original-failure"; then exit 1; fi
if grep -q 'AAAAAAAAAAAAAAAAAAAA' "$work/restore-original-failure"; then exit 1; fi
grep -q '\[redacted-address\]' "$work/restore-original-failure"
[ ! -e "$work/restore-17-0/sink-stopped" ]
if restore_case 0 19 1 >"$work/restore-failure"; then exit 1; else [ "$?" = 1 ]; fi
grep -q 'Guest restoration exit: 1; original exit: 0' "$work/restore-failure"
grep -q 'apply completed' "$work/restore-failure"
grep -qx 'changed state' "$work/restore-0-19/data/state"
if restore_case 17 19 1 >"$work/restore-both-failures"; then exit 1; else [ "$?" = 17 ]; fi
grep -q 'Guest restoration exit: 1; original exit: 17' "$work/restore-both-failures"
sink_stop_rc=21
if restore_case 0 0 1 >"$work/restore-sink-failure"; then exit 1; else [ "$?" = 1 ]; fi
grep -q 'Guest restoration exit: 1; original exit: 0' "$work/restore-sink-failure"
unset sink_stop_rc

poison_case() (
    mode=$1
    data="$work/poison-$mode"
    work="$work/poison-$mode"
    mkdir -p "$work"
    printf 'TotalBuildTimes 42\nCircuitBuildTimeBin 60000 7\nData 1\n' >"$work/original-state"
    docker() {
        case "$*" in
        'compose stop tor') return 0 ;;
        'compose start tor')
            if [ "$mode" = repaired ]; then
                printf 'TotalBuildTimes 5\nCircuitBuildTimeBin 60000 5\n' >"$data/state"
            fi
            ;;
        'exec tor sh -c '*) printf '250 OK\r\n250 OK\r\n' ;;
        *) return 0 ;;
        esac
    }
    sleep() { :; }
    eval "$(sed -n '/^saturated() {/,/^}/p;/^write_poison() {/,/^}/p;/^poison() {/,/^}/p' "$guest")"
    poison
    saturated "$data/state"
)
poison_case repaired
poison_case preserving

stages=$(grep -E '^stage=(observe-disabled|reset-tor|configure-enabled|inject-enabled|first-round-alert|recovery-stop|host-recovery|verify-recovery)$' "$guest" | tr '\n' ' ')
[ "$stages" = 'stage=observe-disabled stage=reset-tor stage=configure-enabled stage=inject-enabled stage=first-round-alert stage=recovery-stop stage=host-recovery stage=verify-recovery ' ]
grep -Fq 'newnym_applied "$started")" -lt 2' "$guest"

sed '/^cd \/data\/pithead/,$d' "$guest" >"$work/failure-preamble.sh"
cat >>"$work/failure-preamble.sh" <<'STUB'
stage=inside-helper
fail_helper() { false; }
fail_helper
STUB
if bash "$work/failure-preamble.sh" >"$work/failure-stage" 2>&1; then exit 1; fi
grep -q 'Tor heal guest failed at inside-helper' "$work/failure-stage"
tr '\n' ' ' <"$ROOT/dashboard/mining_dashboard/service/health/tor_heal_history.py" |
    sed 's/"[[:space:]]*"//g' >"$work/heal-texts"
grep -o 'contains("[^"]*")' "$guest" | sed 's/^contains("//; s/")$//' | sort -u >"$work/guest-texts"
[ "$(wc -l <"$work/guest-texts")" -eq 2 ]
while IFS= read -r text; do
    grep -Fq "$text" "$work/heal-texts"
done <"$work/guest-texts"
echo 'tor-heal-saturated harness controls PASS'
