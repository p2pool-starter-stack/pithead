#!/usr/bin/env bash
# shellcheck disable=SC2317,SC2329
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
td=$(mktemp -d)
trap 'rm -rf "$td"' EXIT
export ROOT
mkdir -p "$td/boot/bin" "$td/boot/data"
cp "$ROOT/os/overlay/pithead-boot-stack-health" "$td/boot/"
python3 - "$ROOT/os/overlay/pithead-boot" "$td/boot/pithead-boot" <<'PY'
import pathlib
import sys

script = pathlib.Path(sys.argv[1]).read_text()
script = script.replace('cd /data/pithead || exit 1', '''cd "$BOOT_TEST_ROOT" || exit 1
gate_url() { printf 'http|fixture|80'; }
gate_target_url() { printf 'http://fixture/'; }
gate_resolve_spec() { :; }
gate_probe_header() { :; }
gate_ready() { return 0; }
wait_lan_ipv4() { :; }
boot_addresses() { :; }
record_boot_addresses() { :; }
schema_hold_arm() { :; }
boot_gate_passed() { :; }
boot_publish_os_update_verdict() { :; }''')
script = script.replace('/usr/local/sbin/pithead-media-config', ':')
pathlib.Path(sys.argv[2]).write_text(script)
PY
cat >"$td/boot/pithead" <<'EOS'
#!/usr/bin/env bash
if [ "${BASH_SOURCE[0]}" != "$0" ]; then
    os_prepare_migration_hold() { return "$BOOT_TEST_MIGRATION_RC"; }
    os_migration_fingerprint() { printf 'fixture\n'; }
    mutation_lock_acquire() { :; }
    mutation_lock_release() { :; }
    os_disarm_prepared_migration() { :; }
    os_migration_marker_file() { printf '%s/.os-migration-pending\n' "$BOOT_TEST_ROOT"; }
    os_data_floor_file() { printf '%s/.os-data-floor\n' "$BOOT_TEST_ROOT"; }
    stamp_config_version() { :; }
    return 0
fi
next_status() {
    local n=0 seq=$2
    [ -f "$1" ] && n=$(cat "$1")
    echo $((n + 1)) >"$1"
    while [ "$n" -gt 0 ] && [ "$seq" != "${seq#*,}" ]; do
        seq=${seq#*,}
        n=$((n - 1))
    done
    return "${seq%%,*}"
}
case "$1" in
up)
    printf 'up hold=%s\n' "${PITHEAD_HOLD_CHAIN:-0}" >>"$BOOT_TEST_TRACE"
    next_status "$BOOT_TEST_ROOT/ups" "$BOOT_TEST_UP_SEQ"
    ;;
firstboot-wizard)
    source "$ROOT/lib/pithead/12-firstboot-wizard.sh"
    clear_legacy_wizard_snapshots() { :; }
    restore_submission_dir() { printf '%s/restore' "$BOOT_TEST_ROOT"; }
    clear_restore_stages() { :; }
    wizard_clear_restore_state() { :; }
    clear_setup_candidate() { :; }
    error() { exit 1; }
    warn() { :; }
    record_machine_role() { :; }
    machine_role_from_config() { printf both; }
    setup() {
        printf 'setup\n' >>"$BOOT_TEST_TRACE"
        exit "$BOOT_TEST_SETUP_RC"
    }
    wizard_keep_failed_config() { printf 'config-set-aside\n' >>"$BOOT_TEST_TRACE"; }
    control_consume_provisioning_marker() { printf 'marker-consumed\n' >>"$BOOT_TEST_TRACE"; }
    PRESEED_DIR=$BOOT_TEST_ROOT
    shift
    firstboot_wizard "$@"
    ;;
load-images | render | local-miner) : ;;
*) exit 92 ;;
esac
EOS
cat >"$td/boot/bin/rauc" <<'EOS'
#!/usr/bin/env bash
printf 'commit\n' >>"$BOOT_TEST_TRACE"
EOS
cat >"$td/boot/bin/sleep" <<'EOS'
#!/usr/bin/env bash
printf 'sleep %s\n' "$1" >>"$BOOT_TEST_TRACE"
EOS
cat >"$td/boot/bin/reboot-stub" <<'EOS'
#!/usr/bin/env bash
printf 'reboot\n' >>"$BOOT_TEST_TRACE"
EOS
cat >"$td/boot/bin/timeout" <<'EOS'
#!/usr/bin/env bash
shift
"$@"
EOS
printf '#!/usr/bin/env bash\nprintf "200 100\\n"\n' >"$td/boot/bin/curl"
chmod +x "$td/boot/pithead" "$td/boot/bin/"*

boot() {
    local migration_rc=$1 up_seq=$2 setup_rc=${3:-}
    rm -f "$td/boot/trace" "$td/boot/ups" "$td/boot/console" "$td/boot/.boot-gate-failures" "$td/boot/.restore-pending"
    : >"$td/boot/trace"
    : >"$td/boot/console"
    [ -z "$setup_rc" ] || : >"$td/boot/.restore-pending"
    BOOT_TEST_ROOT="$td/boot" BOOT_TEST_TRACE="$td/boot/trace" BOOT_TEST_MIGRATION_RC=$migration_rc \
        BOOT_TEST_UP_SEQ=$up_seq BOOT_TEST_SETUP_RC=${setup_rc:-0} \
        PITHEAD_BOOT_NETWORK_PAUSE=7 PITHEAD_BOOT_CONSOLES="$td/boot/console" \
        PITHEAD_REBOOT_CMD=reboot-stub PATH="$td/boot/bin:$PATH" \
        bash "$td/boot/pithead-boot" >"$td/boot/output" 2>&1
}

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    cat "$td/boot/trace" "$td/boot/output" >&2
    exit 1
}

expect_trace() {
    [ "$(cat "$td/boot/trace")" = "$2" ] || fail "$1"
}

expect_uncounted_wait() {
    [ ! -e "$td/boot/.boot-gate-failures" ] || fail "$1: the wait was counted as a failed start"
    grep -q 'waiting for the network' "$td/boot/console" || fail "$1: the console never reported the wait"
    grep -q 'waiting for the network' "$td/boot/output" || fail "$1: the journal never reported the wait"
}

boot 1 76,76,0 || fail "an ordinary boot did not recover"
expect_trace "ordinary boot retries until the registry answers" \
    $'up hold=0\nsleep 7\nup hold=0\nsleep 7\nup hold=0\ncommit'
expect_uncounted_wait "ordinary boot"

boot 0 76,76,0,0 || fail "a migration boot did not recover"
expect_trace "a migration boot holds the chain on every retry" \
    $'up hold=1\nsleep 7\nup hold=1\nsleep 7\nup hold=1\ncommit\nup hold=0'
expect_uncounted_wait "migration boot"

if boot 1 1; then fail "a refused signature booted"; fi
expect_trace "a refused signature fails the boot at once" $'up hold=0\nreboot'
[ "$(cat "$td/boot/.boot-gate-failures")" = 1 ] || fail "a refused signature was not counted"

boot 1 76,0 76 || fail "an offline restore did not recover"
expect_trace "an offline restore waits instead of failing the boot" \
    $'setup\nmarker-consumed\nup hold=0\nsleep 7\nup hold=0\ncommit'
[ ! -e "$td/boot/.restore-pending" ] || fail "an offline restore kept its pending marker"
expect_uncounted_wait "offline restore"

if boot 1 0 1; then fail "a failed restore booted"; fi
expect_trace "a failed restore still fails the boot" $'setup\nconfig-set-aside\nreboot'
[ -e "$td/boot/.restore-pending" ] || fail "a failed restore lost its pending marker"

printf 'boot network wait selftest: PASS (5 boot paths)\n'
