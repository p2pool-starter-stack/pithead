#!/usr/bin/env bash
# Pure guest-proof controls against the generated CLI; no containers or SSH.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
work=$(mktemp -d "${TMPDIR:?}/tor-recovery-refusal-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
echo '== guest healthy Tor recovery refusal controls =='
mkdir -p "$work/stack/tor" "$work/stack/control" "$work/bin"
cp "$ROOT/pithead" "$work/stack/pithead"
printf 'DEPLOYMENT_COMPLETED=true\nTOR_DATA_DIR=%s\nCONTROL_DIR=%s\n' \
    "$work/stack/tor" "$work/stack/control" >"$work/stack/.env"
printf 'CircuitBuildTimeBin 1 2\n' >"$work/stack/tor/state"
cat >"$work/bin/sudo" <<'STUB'
#!/usr/bin/env bash
if [ "${SUDO_STATE_READ_FAIL:-0}" = 1 ] && [ "$1" = cat ]; then exit 2; fi
exec "$@"
STUB
cat >"$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$*" in
*'.Config.Labels'*) printf 'tor\n' ;;
*'.Source'*) printf '%s\n' "$TOR_FIXTURE_DATA" ;;
*'.Destination'*) printf 'x\n' ;;
*) echo 'unexpected Docker command in read-only fixture' >&2; exit 99 ;;
esac
STUB
cat >"$work/bin/awk" <<'STUB'
#!/usr/bin/env bash
[ "${STATE_PARSE_ERROR:-0}" = 0 ] || exit 2
exec /usr/bin/awk "$@"
STUB
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH" TOR_FIXTURE_DATA="$work/stack/tor"
sed "s|^cd /data/pithead$|cd '$work/stack'|" \
    "$ROOT/tests/os/tor-recovery-refusal-guest.sh" >"$work/guest.sh"
bash "$work/guest.sh" >"$work/pass" 2>"$work/errors" || {
    cat "$work/errors" >&2
    exit 1
}
grep -Fq 'PASS: guest healthy Tor recovery check' "$work/pass"
[ ! -s "$work/errors" ]
# Restore the pre-fix dispatch in the real generated CLI: the guest assertion must fail.
sed '/local _PITHEAD_TOR_RECOVERY_CLI=1/d' "$ROOT/pithead" >"$work/stack/pithead"
if bash "$work/guest.sh" >"$work/pre-fix" 2>&1; then
    echo 'FAIL: guest assertion accepted the pre-fix CLI' >&2
    exit 1
fi
grep -Fq 'unexpected-abort advice' "$work/pre-fix"
cp "$ROOT/pithead" "$work/stack/pithead"
printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n' >"$work/stack/tor/state"
if bash "$work/guest.sh" >"$work/saturated" 2>&1; then exit 1; fi
grep -Fq 'healthy-refusal precondition is not established' "$work/saturated"
cp "$ROOT/pithead" "$work/stack/pithead"
printf 'CircuitBuildTimeBin 1 2\n' >"$work/stack/tor/state"
for failure in read parse; do
    if [ "$failure" = read ]; then
        export SUDO_STATE_READ_FAIL=1
    else
        export STATE_PARSE_ERROR=1
    fi
    if bash "$work/guest.sh" >"$work/$failure-error" 2>&1; then exit 1; fi
    if [ "$failure" = read ]; then
        grep -Fq 'live Tor state could not be read' "$work/$failure-error"
    else
        grep -Fq 'Tor history classification failed' "$work/$failure-error"
    fi
    unset SUDO_STATE_READ_FAIL STATE_PARSE_ERROR
done
exec 8>>"$work/stack/.pithead.lock"
flock 8
bash "$work/guest.sh" >"$work/lock-released" 2>&1 8>&- &
guest_pid=$!
while kill -0 "$guest_pid" 2>/dev/null && ! grep -Fq 'lock held (exit 75); retrying' "$work/lock-released"; do sleep 0.1; done
flock -u 8
wait "$guest_pid" || {
    cat "$work/lock-released" >&2
    exit 1
}
grep -Fq 'lock held (exit 75); retrying' "$work/lock-released"
grep -Fq 'PASS: guest healthy Tor recovery check' "$work/lock-released"
flock 8
sed 's/-ge 25 /-ge 2 /' "$work/guest.sh" >"$work/guest-short.sh"
if bash "$work/guest-short.sh" >"$work/lock-stuck" 2>&1 8>&-; then exit 1; fi
grep -Fq 'healthy Tor recovery check exits 75, expected 1' "$work/lock-stuck"
exec 8>&-
sed "2i\\
if [ \"\${1:-}\" = tor-recover ] \&\& [ ! -e '$work/failed-once' ]; then touch '$work/failed-once'; exit 17; fi" \
    "$ROOT/pithead" >"$work/stack/pithead"
if bash "$work/guest.sh" >"$work/other-exit" 2>&1; then exit 1; fi
grep -Fq 'healthy Tor recovery check exits 17, expected 1' "$work/other-exit"
cp "$ROOT/pithead" "$work/stack/pithead"
rm "$work/stack/tor/state"
if bash "$work/guest.sh" >"$work/missing-state" 2>&1; then exit 1; fi

# Execute the real provisioning prefix with fake transport; later legs cannot suppress this row.
eval "$(sed -n '/^_phase_provision_initial_body() {/,/    # The fresh-chain sync gate/p' "$ROOT/tests/os/phases/provision-initial.sh" | sed '$d')
}"
# shellcheck disable=SC2034 # The extracted provisioning function reads these globals.
SERIAL="$work/serial" SSH_ERR="$work/ssh-err" SCRIPT_DIR="$ROOT/tests/os" jar="$work/jar" ip=fixture
printf 'pit-FIXTUR\n' >"$SERIAL"
source "$ROOT/tests/os/lib/redact-addr.sh"
info() { :; }
ok() { printf '%s\n' "$*" >>"$work/rows"; }
bad() { printf '%s\n' "$*" >>"$work/failed-rows"; }
_build_image() { echo fixture; }
_vm_boot_disk() { :; }
_wait_ssh() { :; }
_wait_setup_page() { :; }
phase_wizard_redirect() { :; }
phase_provision_registry_cut() { :; }
phase_provision_registry_untouched() { :; }
phase_provision_baked_stack() { :; }
phase_provision_no_pull_before_load() { :; }
stage_dashboard_exposure_addresses() { :; }
provision_wizard_refusals() { :; }
provision_node_preflight() { :; }
provision_node_preflight_accepts_reserved_name() { :; }
provision_setup_failure_recovery() { :; }
provision_browser_submit() { echo 200; }
wizard_miner_connection_card_valid() { :; }
provisioning_settled() { printf 'settled\n' >"$work/settled"; }
provisioning_setup_failed() { return 1; }
provisioning_state() { echo settled; }
curl() {
    case "$*" in
    *'/auth'*) printf 'wizard_session\n' >"$jar" ;;
    *'/api/handoff'*) printf '{"password":"%032d"}\n' 0 ;;
    *'/handoff-ack'*) echo 200 ;;
    *) echo 301 ;;
    esac
}
_ssh() {
    case "$*" in
    *'podman ps'*) echo 'dashboard caddy' ;;
    'timeout 40 bash -s')
        [ "$SSH_TIMEOUT" = 45 ] && [ -s "$work/settled" ] || return 91
        cat >"$work/streamed-script"
        [ "$guest_rc" = 0 ] || printf 'FAIL: healthy Tor recovery check exits 75, expected 1 TOKEN=hidden\n' >"$SSH_ERR"
        return "$guest_rc"
        ;;
    esac
}
for guest_rc in 0 1 124; do
    rm -f "$work/rows" "$work/failed-rows" "$work/settled" "$work/streamed-script"
    _phase_provision_initial_body
    cmp "$ROOT/tests/os/tor-recovery-refusal-guest.sh" "$work/streamed-script"
    if [ "$guest_rc" = 0 ]; then
        grep -Fq 'guest healthy Tor recovery refusal exits 1' "$work/rows"
        [ ! -e "$work/failed-rows" ]
    else
        grep -Fq "refusal proof failed (#3262): exit $guest_rc, guest stderr: FAIL: healthy Tor recovery check exits 75, expected 1" "$work/failed-rows"
        if grep -Fq 'TOKEN=hidden' "$work/failed-rows"; then exit 1; fi
        if grep -Fq 'guest healthy Tor recovery refusal exits 1' "$work/rows"; then exit 1; fi
    fi
done
echo 'guest healthy Tor recovery refusal selftest PASS'
