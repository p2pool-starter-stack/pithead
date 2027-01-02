#!/usr/bin/env bash
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
HERE=$(cd "$(dirname "$0")" && pwd)
python3 "$HERE/selftest-migration-recovery.py"
# shellcheck source=tests/os/migration-recovery.sh
source "$HERE/migration-recovery.sh"
SCRIPT_DIR=$HERE
T=$(mktemp -d "${TMPDIR:?}/migration-recovery.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() {
    echo "FAIL: $*" >&2
    exit 1
}
# Use actual Git ancestry, including a side branch and the candidate's own commits.
(
    mkdir "$T/repo"
    cd "$T/repo"
    git init -q --initial-branch=develop
    git config user.name fixture
    git config user.email fixture@example.invalid
    echo old >file
    git add file
    git commit -qm old
    old=$(git rev-parse HEAD)
    echo develop >file
    git commit -qam develop
    base=$(git rev-parse HEAD)
    git update-ref refs/remotes/origin/develop "$base"
    git checkout -qb candidate
    echo candidate >file
    git commit -qam candidate
    candidate=$(git rev-parse HEAD)
    git checkout -qb side "$old"
    echo side >file
    git commit -qam side
    side=$(git rev-parse HEAD)
    git checkout -q candidate
    migration_old_commit_valid "$old" && migration_old_commit_valid "$base" || fail 'merged old source rejected'
    [ "$MIGRATION_BASE_REF" = refs/remotes/origin/develop ] && [ "$MIGRATION_BASE_COMMIT" = "$base" ] || fail 'remote base identity not retained'
    for invalid in "$candidate" "$side" "${old:0:12}" "$(printf '%040d' 1)"; do
        if migration_old_commit_valid "$invalid" 2>/dev/null; then fail 'unmerged, PR or malformed source accepted'; fi
    done
    git update-ref refs/remotes/origin/develop "$old"
    migration_old_commit_valid "$base" || fail 'rewound remote-tracking ref hid a merged local base'
    [ "$MIGRATION_BASE_REF" = refs/heads/develop ] && [ "$MIGRATION_BASE_COMMIT" = "$base" ] || fail 'local base identity not retained'
    git update-ref refs/remotes/origin/develop "$base"
    git update-ref -d refs/remotes/origin/develop
    migration_old_commit_valid "$base" || fail 'mirror local base rejected'
    [ "$MIGRATION_BASE_REF" = refs/heads/develop ] && [ "$MIGRATION_BASE_COMMIT" = "$base" ] || fail 'mirror base identity not retained'
    for invalid in "$candidate" "$side"; do
        if migration_old_commit_valid "$invalid" 2>/dev/null; then fail 'mirror accepted PR or unmerged source'; fi
    done
    git update-ref refs/remotes/origin/develop "$(git hash-object -w file)"
    migration_old_commit_valid "$old" || fail 'non-commit remote ref prevented mirror fallback'
    git update-ref -d refs/heads/develop
    if migration_old_commit_valid "$old" 2>/dev/null; then fail 'non-commit develop line accepted'; fi
    git update-ref -d refs/remotes/origin/develop
    if migration_old_commit_valid "$old" 2>/dev/null; then fail 'missing develop reference accepted'; fi
    git update-ref refs/remotes/origin/develop "$base"
)
(
    mkdir "$T/line"
    cd "$T/line"
    git init -q --initial-branch=develop
    git config user.name fixture
    git config user.email fixture@example.invalid
    echo shared >file
    git add file
    GIT_COMMITTER_DATE=1700000000 git commit -qm shared
    shared=$(git rev-parse HEAD)
    echo develop >file
    GIT_COMMITTER_DATE=1700000100 git commit -qam develop
    develop=$(git rev-parse HEAD)
    git update-ref refs/remotes/origin/develop "$develop"
    git checkout -qb develop-v2.1.0 "$shared"
    echo line >file
    GIT_COMMITTER_DATE=1700000200 git commit -qam line
    line=$(git rev-parse HEAD)
    git update-ref refs/heads/develop-v2.1.0 "$line"
    git update-ref refs/remotes/origin/develop-v2.1.0 "$line"
    git checkout -qb candidate "$line"
    echo candidate >file
    GIT_COMMITTER_DATE=1700000300 git commit -qam candidate
    candidate=$(git rev-parse HEAD)
    migration_old_commit_valid "$line" || fail 'release-line baseline rejected on a develop-v* candidate'
    [ "$MIGRATION_BASE_REF" = refs/remotes/origin/develop-v2.1.0 ] &&
        [ "$MIGRATION_BASE_COMMIT" = "$line" ] || fail 'release-line base identity not retained'
    git update-ref -d refs/remotes/origin/develop-v2.1.0
    migration_old_commit_valid "$line" || fail 'mirror release-line baseline rejected'
    [ "$MIGRATION_BASE_REF" = refs/heads/develop-v2.1.0 ] || fail 'mirror release-line base identity not retained'
    git update-ref refs/remotes/origin/develop-v2.1.0 "$line"
    migration_old_commit_valid "$shared" || fail 'shared ancestor rejected'
    [ "$MIGRATION_BASE_REF" = refs/remotes/origin/develop-v2.1.0 ] ||
        fail 'shared baseline did not prefer the candidate release line'
    migration_old_commit_valid "$develop" || fail 'develop-only baseline rejected'
    [ "$MIGRATION_BASE_REF" = refs/remotes/origin/develop ] || fail 'develop-only base identity not retained'
    git update-ref refs/heads/develop-attacker "$candidate"
    git update-ref refs/remotes/origin/develop-notes "$candidate"
    git update-ref refs/heads/development "$candidate"
    if migration_old_commit_valid "$candidate" 2>/dev/null; then
        fail 'attacker-named develop-prefix branch accepted as a line'
    fi
    migration_old_commit_valid "$line" || fail 'develop-prefix branches displaced the release line'
    [ "$MIGRATION_BASE_REF" = refs/remotes/origin/develop-v2.1.0 ] || fail 'release line identity lost'
    for invalid in "$candidate" "${candidate:0:39}0"; do
        if migration_old_commit_valid "$invalid" 2>/dev/null; then fail 'release-line PR or malformed source accepted'; fi
    done
)
# Refuse an invalid selected source before the old guest's provisioning or seed.
(
    bad() { :; }
    unset PITHEAD_OLD_IMAGE
    _vm_boot_disk() { fail 'missing image reached guest destruction'; }
    if migration_prepare_old; then fail 'missing cached baseline accepted'; fi
    PITHEAD_OLD_IMAGE="$T/image"
    : >"$PITHEAD_OLD_IMAGE"
    _vm_boot_disk() { :; }
    _wait_ssh() { :; }
    _ssh() { git rev-parse HEAD; }
    _wizard_provision_capture() { fail 'PR source reached provisioning'; }
    if migration_prepare_old; then fail 'candidate branch baseline accepted'; fi
)
# Exercise successful old provisioning with the actual wizard POST and form parser.
# Own the Git refs too: GitHub's checkout need not contain origin/develop.
(
    cp "$HERE/../../VERSION" "$T/repo/VERSION"
    cd "$T/repo"
    OS_RUN_SUITE=1
    # shellcheck source=tests/os/phases/update.sh
    source "$HERE/phases/update.sh"
    SERIAL="$T/serial"
    printf 'pit-ABC123\n' >"$SERIAL"
    HARNESS_WALLET=fixture-monero HARNESS_TARI=fixture-tari ip=fixture
    _wait_setup_page() { :; }
    curl() {
        local cookie="" body="" url=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
            -c)
                cookie=$2
                shift
                ;;
            --data)
                body=$2
                shift
                ;;
            https://*) url=$1 ;;
            esac
            shift
        done
        case "$url" in
        */auth) printf 'wizard_session\n' >"$cookie" ;;
        */submit)
            printf '%s' "$body" >"$T/form"
            printf 200
            ;;
        */api/handoff) printf '{"username":"fixture","password":"fixture"}' ;;
        */handoff-ack) : ;;
        *) fail 'unexpected wizard request' ;;
        esac
    }
    _wizard_provision_capture 0
    ! grep -q 'tari_mode=' "$T/form" || fail 'ordinary capture changed wizard defaults'
    PITHEAD_OLD_IMAGE="$T/image"
    _vm_boot_disk() { :; }
    _wait_ssh() { :; }
    _ssh() {
        case "$1" in
        'cat /opt/pithead/BUILD_COMMIT') git rev-parse origin/develop ;;
        'cat /opt/pithead/VERSION') cat VERSION ;;
        jq\ -e*) bash -c "${1//\/data\/pithead\/config.json/$T/config.json}" ;;
        *) fail 'unexpected old preparation query' ;;
        esac
    }
    provisioning_settled() { :; }
    provisioning_setup_failed() { return 1; }
    sensitive_live_config() {
        python3 - "$HERE" "$T/form" <<'PYFIX'
import importlib.util, json, sys
from pathlib import Path
from urllib.parse import parse_qs
root = Path(sys.argv[1]).parents[1] / "dashboard/mining_dashboard"
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
form = load("form", root / "wizard/form.py")
documents = load("documents", root / "config/documents.py")
fields = {k: v[0] for k, v in parse_qs(Path(sys.argv[2]).read_text()).items()}
assert fields["tari_mode"] == "local"
config = form.build_config(fields, tari_default="off")
assert config["tari"]["wallet_address"] == "fixture-tari"
documents.reject_placeholders(config)
print(json.dumps(config))
PYFIX
    }
    dashboard_config_body() { jq -c '{config:.}' <<<"$1"; }
    sensitive_preview() {
        jq -e '.config.tari.mode == "local" and .config.tari.wallet_address == "fixture-tari"' <<<"$1" >/dev/null
        APPROVAL_REQUEST_ID=fixture
    }
    approval_commit() { printf '{"status":"applied"}'; }
    tari_commit_verdict() { :; }
    ok() { :; }
    bad() { fail "$*"; }
    printf '{"monero":{"mode":"local"}}' >"$T/config.json"
    migration_prepare_old || fail 'explicit local baseline preparation failed'
    for config in '{"monero":{"mode":"remote"}}' '{}' '{broken'; do
        printf '%s' "$config" >"$T/config.json"
        if migration_prepare_old 2>/dev/null; then fail 'non-local or unreadable persisted config accepted'; fi
    done
    rm "$T/config.json"
    if migration_prepare_old 2>/dev/null; then fail 'missing persisted config accepted'; fi
    mkdir "$T/config.json"
    if migration_prepare_old 2>/dev/null; then fail 'non-file persisted config accepted'; fi
    rmdir "$T/config.json"
)
# Missing recovery input must refuse before configuration capture or mutation.
(
    unset PITHEAD_OS_TARI_GRPC_PORT
    PITHEAD_OS_MONERO_NODE_HOST=monero.example PITHEAD_OS_TARI_NODE_HOST=tari.example
    PITHEAD_OS_MONERO_RPC_PORT=18081 PITHEAD_OS_MONERO_ZMQ_PORT=18083
    approval_capture_restore_snapshot() { fail 'missing node input reached capture'; }
    if migration_remote_recovery; then fail 'missing reserved node input accepted'; fi
)
# A healthy positive carried counter is insufficient; it must advance in fresh samples.
for mode in advancing stalled malformed unhealthy; do
    printf '0\n' >"$T/time"
    printf '10\n' >"$T/hashes"
    date() {
        local n
        n=$(cat "$T/time")
        echo "$n"
        echo "$((n + 600))" >"$T/time"
    }
    sleep() { :; }
    _ssh() {
        local h
        h=$(cat "$T/hashes")
        if [ "$mode" = advancing ]; then echo "$((h + 1))" >"$T/hashes"; fi
        if [ "$mode" = malformed ]; then echo 'ready 2 garbage'; else echo "ready 2 $h"; fi
    }
    migration_services_healthy() { [ "$mode" != unhealthy ]; }
    result=fail
    if migration_wait_for_mining 0; then result=pass; fi
    if [ "$mode" = advancing ]; then expected=pass; else expected=fail; fi
    [ "$result" = "$expected" ] || fail "mining poll $mode"
done
for mode in persists late never writer_fails; do
    (
        SCRIPT_DIR=$HERE MIGRATION_SEED_POLLS=3
        : >"$T/info"
        : >"$T/polls"
        ok() { :; }
        bad() { :; }
        info() { echo "$1" >>"$T/info"; }
        sleep() { :; }
        _ssh() {
            case "$1" in
            *'podman stop dashboard'*)
                echo "$1" >"$T/writer"
                [ "$mode" != writer_fails ] || {
                    echo 'writer: boom'
                    return 1
                }
                ;;
            *'podman inspect dashboard'*) printf 'sha256:%064d\n' 7 ;;
            *'podman exec dashboard'*)
                echo x >>"$T/polls"
                n=$(wc -l <"$T/polls")
                echo "attempt $n: no snapshot row"
                case "$mode" in
                persists | writer_fails) return 0 ;;
                late) [ "$n" -ge 3 ] ;;
                *) return 1 ;;
                esac
                ;;
            *'podman ps -a'*) echo 'Exited (1) 2 seconds ago' ;;
            *) fail "unexpected seed query: $1" ;;
            esac
        }
        if migration_seed_old; then rc=0; else rc=$?; fi
        case "$mode" in
        persists | late)
            [ "$rc" -eq 0 ] || fail "seed $mode failed"
            grep -q "podman inspect dashboard --format '{{range .Config.Env}}" "$T/writer" || fail 'writer does not read the dashboard environment'
            grep -q -- '--env-file' "$T/writer" || fail 'writer does not receive the dashboard environment'
            grep -q 'trap' "$T/writer" || fail 'writer leaves the environment file behind'
            ;;
        never)
            [ "$rc" -ne 0 ] || fail 'seed without a snapshot passed'
            grep -q 'no persisted snapshot after 3 polls; last exit 1, output: attempt 3: no snapshot row' "$T/info" || fail 'poll failure reason missing'
            grep -q 'dashboard state: Exited (1) 2 seconds ago' "$T/info" || fail 'dashboard state missing'
            ;;
        writer_fails)
            [ "$rc" -ne 0 ] || fail 'failed writer passed'
            grep -q 'the old writer failed, ssh exit 1, output: writer: boom' "$T/info" || fail 'writer failure reason missing'
            ;;
        esac
    )
done
unset -f date sleep _ssh
# The real phase must not substitute remote readiness for any held-boot evidence.
# shellcheck disable=SC2034 # sourced helpers read runner globals.
OS_RUN_SUITE=1
# shellcheck source=tests/os/phases/provision-migration.sh
source "$HERE/phases/provision-migration.sh"
# Inspect names come from the shipped Compose contract, not a copy of the query.
monero_container=$(awk '$0 == "  monerod:" {service=1} service && /container_name:/ {print $2; exit}' "$HERE/../../docker-compose.yml")
tari_container=$(awk '$0 == "  tari:" {service=1} service && /container_name:/ {print $2; exit}' "$HERE/../../docker-compose.yml")
[ -n "$monero_container" ] && [ -n "$tari_container" ] || fail 'chain container names missing from Compose'
(
    os_redact_addr() { cat; }
    _ssh() {
        case "$1" in
        *'podman inspect'*) printf 'p2pool running healthy\nxmrig-proxy exited\nactive\n{"monero":"remote","tari":"remote"}\nrestore-snapshot-present\n' ;;
        *'podman exec'*) printf 'not-ready {"synchronized":false}\n' && return 1 ;;
        *) fail "unexpected deadline-evidence query: $1" ;;
        esac
    }
    out=$(migration_mining_deadline_evidence 100)
    grep -q 'post-commit mining deadline' <<<"$out" || fail 'mining deadline evidence has no header'
    grep -q 'xmrig-proxy exited' <<<"$out" || fail 'mining deadline evidence lost service state'
    grep -q 'readiness sample at deadline: not-ready {"synchronized":false}' <<<"$out" || fail 'mining deadline evidence lost readiness sample'
)
for missing in none candidate commit hold claim stopped startup startup_monerod startup_tari marker fallback_fail remote_fail wait_fail clock_fail; do
    (
        pv_user=user pv_pass=pass marker=""
        calls="$T/calls"
        : >"$calls"
        ok() { :; }
        bad() { echo "$1" >>"$T/bad"; }
        info() { :; }
        sleep() { :; }
        migration_prepare_old() { :; }
        migration_seed_old() { echo seed >>"$calls"; }
        _build_bundle() {
            : >"$T/good"
            echo "$T/good"
        }
        preserve_migration_bundle() { echo "$1"; }
        _stage_bundle() { :; }
        _phase_provision_migration_space_refusal() { :; }
        _reboot_wait() { echo boot >>"$calls"; }
        _marker() { echo vmig; }
        assert_appliance_hostname_identity() { :; }
        podman() {
            [ "$#" -eq 3 ] && [ "$1" = inspect ] &&
                [ "$2" = "$monero_container" ] && [ "$3" = "$tari_container" ] || return 125
            local monero=true tari=true
            case "$missing" in
            startup) monero=false tari=false ;;
            startup_monerod) monero=false ;;
            startup_tari) tari=false ;;
            esac
            jq -nc --argjson monero "$monero" --argjson tari "$tari" \
                '[{State:{Running:$monero}},{State:{Running:$tari}}]'
        }
        _ssh() {
            case "$1" in
            'cat /opt/pithead/BUILD_COMMIT')
                if [ "$missing" = candidate ]; then printf '%040d\n' 1; else git rev-parse HEAD; fi
                ;;
            *'./pithead os-update'*) grep -qx seed "$calls" || fail 'upgrade before seed' ;;
            *'cat /data/pithead/.os-migration-pending'*) echo 2.0.0 ;;
            *'grub-editenv'*) [ "$missing" != commit ] ;;
            *'holding chain services'*) [ "$missing" != hold ] ;;
            *'migration marker claimed'*) [ "$missing" != claim ] ;;
            *'pithead-boot-status.log'*) [ "$missing" != stopped ] ;;
            *'podman inspect '*) eval "$1" ;;
            *'test -f /data/pithead/.os-migration-pending'*) [ "$missing" = marker ] ;;
            'date +%s') [ "$missing" != clock_fail ] && echo 100 ;;
            *'chain services released'*) return 0 ;;
            *) fail "unexpected guest query: $1" ;;
            esac
        }
        migration_remote_recovery() {
            grep -qx boot "$calls" || fail 'remote before boot'
            echo remote >>"$calls"
            [ "$missing" != remote_fail ]
        }
        migration_wait_for_mining() {
            grep -qx remote "$calls" || fail 'recovery without configuration'
            [ "$missing" != wait_fail ]
        }
        migration_mining_deadline_evidence() { echo evidence >>"$calls"; }
        approval_restore_pending() { echo restore >>"$calls"; }
        phase_provision_chain_fault_after_release() { grep -qx restore "$calls" || fail 'fault before restore'; }
        phase_provision_same_version_fallback() {
            echo same-version >>"$calls"
            [ "$missing" != fallback_fail ]
        }
        phase_provision_floor_fallback_leg() { echo floor >>"$calls"; }
        rm -f "$T/bad"
        if _phase_provision_migration; then rc=0; else rc=$?; fi
        if [ "$missing" = fallback_fail ]; then
            [ "$rc" -ne 0 ] || fail 'failed same-version fallback did not fail the phase'
            grep -qx same-version "$calls" || fail 'same-version leg did not run'
            ! grep -qx floor "$calls" || fail 'floor install started on an unverified guest'
            grep -q 'data-floor fallback leg was not exercised' "$T/bad" || fail 'unexercised floor leg not reported'
            exit 0
        fi
        trace=''
        case "$missing" in
        clock_fail) want='guest clock could not be read' ;;
        remote_fail) want='remote reconfiguration was not confirmed applied' trace='remote ' ;;
        wait_fail) want='mining never became ready after the applied remote commit' trace='remote evidence ' ;;
        *) want='' ;;
        esac
        if [ -n "$want" ]; then
            grep -q "$want" "$T/bad" || fail "$missing reported the wrong recovery verdict"
            [ "$(grep -xE 'remote|evidence' "$calls" | tr '\n' ' ')" = "$trace" ] || fail "$missing ran the wrong recovery steps"
            exit 0
        fi
        if [ "$missing" = none ]; then
            grep -qx remote "$calls" || fail 'complete commit proof did not recover'
        elif grep -qx remote "$calls"; then
            fail "$missing proof was replaced by remote readiness"
        fi
        grep -qx same-version "$calls" && grep -qx floor "$calls" || fail 'fallback coverage lost'
    )
done
for case in clean gate state hold; do
    (
        cd "$HERE/../.." || exit 1
        : >"$T/bad"
        ok() { :; }
        bad() { echo "$1" >>"$T/bad"; }
        _build_bundle() { echo "$T/fault"; }
        _floor_stage() { :; }
        _floor_os_update() { :; }
        _floor_fallback_wait() { :; }
        _floor_state() { if [ "$case" = state ]; then echo wrong; else echo "9||"; fi; }
        _ssh() {
            case "$1" in
            'cat /data/pithead/.os-data-floor') echo 9 ;;
            *'fallback stays armed'*) [ "$case" != gate ] ;;
            *'holding chain services'*) [ "$case" = hold ] ;;
            esac
        }
        if phase_provision_same_version_fallback; then rc=0; else rc=$?; fi
        if [ "$case" = clean ]; then
            [ "$rc" -eq 0 ] && [ ! -s "$T/bad" ] || fail 'clean fallback was reported unsettled'
        else
            [ "$rc" -ne 0 ] && [ -s "$T/bad" ] || fail "$case fallback failure returned success"
        fi
    )
done
echo 'selftest-migration-recovery: PASS'
