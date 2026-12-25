#!/usr/bin/env bash
# Pure CLI recovery contract: no engine or bench access.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-${RUNNER_TEMP:-/tmp}}/pithead-tor-recovery.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
trap 'chmod 700 "$WORK/cli-control" 2>/dev/null || true; chmod 700 "$WORK/tor" 2>/dev/null || true; chmod 700 "$WORK/tor/p2pool" 2>/dev/null || true; rm -rf "$WORK"' EXIT
# shellcheck source=lib/pithead/02e-tor-recovery.sh
source "$ROOT/lib/pithead/02e-tor-recovery.sh"
# shellcheck source=lib/pithead/02f-tor-recovery-reasons.sh
source "$ROOT/lib/pithead/02f-tor-recovery-reasons.sh"
echo "== tor recovery CLI distinguishes refusals from unexpected failures =="
cat >"$WORK/cli-fixture.sh" <<'SH'
#!/usr/bin/env bash
source "$1"
trap on_err ERR
CASE="$2" MODE="$3" WORK="$4"
export_build_provenance() { :; }
require_deployed() { if [ "$CASE" = unexpected ]; then false; fi; }
mutation_lock_acquire() { _PITHEAD_LOCK_OWNED=1; }
mutation_lock_release() { printf 'released\n' >>"$WORK/released"; }
tor_recovery_mount() { printf '%s\n' "$WORK/cli-tor"; }
env_get() { printf '%s\n' "$WORK/cli-control"; }
sudo() { "$@"; }
tor_recovery_heal_outage() { return 0; }
tor_recovery_egress_down() { return 0; }
tor_recovery_identities() { [ "$CASE" != identity ] || return 1; printf 'identity\n'; }
docker() { printf 'mutation\n' >>"$WORK/cli-actions"; return 99; }
case "$CASE" in
mount) tor_recovery_mount() { return 1; } ;;
unsaturated)
    tor_recovery_heal_outage() { return 1; }
    tor_recovery_circuit_status() { return 1; }
    tor_recovery_bootstrap_persistent() { return 1; }
    ;;
lock) mutation_lock_acquire() { _PITHEAD_LOCK_OWNED=0; } ;;
evidence)
    tor_recovery_heal_outage() { return 1; }
    docker() { printf 'false\n'; }
    tor_recovery_bootstrap_stalled() { return 1; }
    ;;
esac
# Direct dispatch under production errexit, never in an if/|| that disables it.
main tor-recover "$MODE"
printf 'continued\n'
SH
mkdir -p "$WORK/cli-tor" "$WORK/cli-control"
cli_case() { # <case> <mode> <status> <message> <unexpected diagnostic: yes/no>
    local scenario="$1" mode="$2" expected="$3" message="$4" unexpected="$5" output rc=0
    rm -f "$WORK/released" "$WORK/cli-actions" "$WORK/cli-control/tor-recovery-at"
    printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n' >"$WORK/cli-tor/state"
    case "$scenario" in
    unsaturated) printf 'CircuitBuildTimeBin 1 2\n' >>"$WORK/cli-tor/state" ;;
    cooldown) date +%s >"$WORK/cli-control/tor-recovery-at" ;;
    invalid-cooldown) printf 'invalid\n' >"$WORK/cli-control/tor-recovery-at" ;;
    empty-cooldown) : >"$WORK/cli-control/tor-recovery-at" ;;
    unreadable-cooldown) date +%s >"$WORK/cli-control/tor-recovery-at" && chmod 000 "$WORK/cli-control/tor-recovery-at" ;;
    unwritable) chmod 500 "$WORK/cli-control" ;;
    unenterable) date +%s >"$WORK/cli-control/tor-recovery-at" && chmod 000 "$WORK/cli-control" ;;
    esac
    output=$(bash "$WORK/cli-fixture.sh" "$ROOT/pithead" "$scenario" "$mode" "$WORK" 2>&1) || rc=$?
    chmod 700 "$WORK/cli-control"
    [ "$rc" = "$expected" ] || {
        printf '%s: expected exit %s, got %s\n%s\n' "$scenario" "$expected" "$rc" "$output" >&2
        exit 1
    }
    [[ "$output" = *"$message"* ]] || {
        printf '%s: missing %s\n%s\n' "$scenario" "$message" "$output" >&2
        exit 1
    }
    if [ "$unexpected" = yes ]; then
        [[ "$output" = *"aborted unexpectedly"* && "$output" = *"bash -x"* ]]
    else
        [[ "$output" != *"aborted unexpectedly"* && "$output" != *"bash -x"* ]]
        if [ "$scenario" != lock ]; then [ -s "$WORK/released" ]; fi
    fi
    if [ "$expected" = 0 ]; then [[ "$output" = *continued* ]]; else [[ "$output" != *continued* ]]; fi
    [ ! -e "$WORK/cli-actions" ]
}
for mode in check apply; do
    cli_case unsaturated "$mode" 1 'circuit history is not saturated' no
    cli_case mount "$mode" 1 'data mount is ambiguous' no
    cli_case lock "$mode" 1 'mutation lock is unavailable' no
    cli_case invalid-cooldown "$mode" 1 'invalid cooldown record' no
    cli_case evidence "$mode" 1 'not corroborated' no
    cli_case identity "$mode" 1 'onion identities cannot be verified' no
    cli_case unexpected "$mode" 1 'aborted unexpectedly' yes
done
refusal="cooldown record at $WORK/cli-control/tor-recovery-at; Tor was not stopped. Run as the owner of the control directory or with sudo."
cli_case empty-cooldown apply 1 "invalid cooldown record at $WORK/cli-control/tor-recovery-at; remove it and retry." no
cli_case unreadable-cooldown apply 1 "unreadable or invalid cooldown record at $WORK/cli-control/tor-recovery-at; remove it and retry." no
cli_case unwritable apply 1 "$refusal" no
cli_case unenterable apply 1 "$refusal" no
cli_case cooldown apply 1 'six-hour cooldown is active' no
cli_case ordinary check 0 'Read-only check passed' no
# A sourced caller still receives a nonzero refusal rather than an exit from its shell.
source_output=$(bash -c 'source "$1"; tor_recovery_refusal; printf "caller retained\n"' _ "$ROOT/pithead")
[ "$source_output" = 'caller retained' ]
sudo() { "$@"; }
echo "== tor recovery refuses unsafe state and preserves identities =="
mkdir -p "$WORK/tor/p2pool" "$WORK/control/audit"
printf 'identity\n' >"$WORK/tor/p2pool/hs_ed25519_secret_key"
printf 'chain-data\n' >"$WORK/chain"
printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n' >"$WORK/tor/state"
bad='{"status":"OK","synchronized":false,"height":42,"outgoing_connections_count":0}'
good='{"status":"OK","synchronized":true,"height":43,"outgoing_connections_count":2}'
tor_recovery_signature "$WORK/tor/state" "$bad" "$bad"
# monerod keeps synchronized=true after losing every peer (#3033): peerless at one height is still stalled.
stale_sync='{"status":"OK","synchronized":true,"height":42,"outgoing_connections_count":0}'
tor_recovery_signature "$WORK/tor/state" "$stale_sync" "$stale_sync"
moved='{"status":"OK","synchronized":true,"height":43,"outgoing_connections_count":0}'
if tor_recovery_signature "$WORK/tor/state" "$stale_sync" "$moved"; then exit 1; fi
if tor_recovery_signature "$WORK/tor/state" "$bad" "$good"; then exit 1; fi
printf 'CircuitBuildTimeBin 1 2\n' >>"$WORK/tor/state"
if tor_recovery_signature "$WORK/tor/state" "$bad" "$bad"; then exit 1; fi
sed -i.bak '/CircuitBuildTimeBin/d' "$WORK/tor/state"
rm -f "$WORK/tor/state.bak"
ln -s state "$WORK/tor/linked"
if tor_recovery_signature "$WORK/tor/linked" "$bad" "$bad"; then exit 1; fi

realpath() { if command -v grealpath >/dev/null; then grealpath "$@"; else command realpath "$@"; fi; }
TOR_EXPECTED="$WORK/tor"
MOUNT_COUNT=x
env_get() { case "$1" in TOR_DATA_DIR) printf '%s\n' "$TOR_EXPECTED" ;; esac }
docker() {
    case "$*" in
    *'.Config.Labels'*) printf 'tor\n' ;;
    *'.Source'*) printf '%s\n' "$WORK/tor" ;;
    *'.Destination'*) printf '%s\n' "$MOUNT_COUNT" ;;
    esac
}
[ "$(tor_recovery_mount)" = "$WORK/tor" ]
MOUNT_COUNT=xx
if tor_recovery_mount >/dev/null; then exit 1; fi
MOUNT_COUNT=x
ln -s tor "$WORK/tor-symlink"
TOR_EXPECTED="$WORK/tor-symlink"
if tor_recovery_mount >/dev/null; then exit 1; fi
TOR_EXPECTED="$WORK/tor"
mv "$WORK/tor/state" "$WORK/tor/state-real"
ln -s state-real "$WORK/tor/state"
if tor_recovery_mount >/dev/null; then exit 1; fi
rm "$WORK/tor/state"
mv "$WORK/tor/state-real" "$WORK/tor/state"

require_deployed() { :; }
mutation_lock_acquire() { [ "${ACTIVE:-0}" = 0 ] && _PITHEAD_LOCK_OWNED=1; }
mutation_lock_release() { :; }
tor_recovery_mount() { printf '%s\n' "$WORK/tor"; }
env_get() { case "$1" in CONTROL_DIR) printf '%s\n' "$WORK/control" ;; TOR_AUTO_HEAL) printf '%s\n' "${AUTO_HEAL:-true}" ;; esac }
tor_recovery_info() {
    if [ -e "$WORK/started" ]; then printf '%s\n' "$good"; else printf '%s\n' "$bad"; fi
}
sleep() { :; }
timeout() {
    shift
    "$@"
}
log() { :; }
warn() { :; }
control_audit() { printf '%s\n' "$5" >>"$WORK/audit"; }
sudo() {
    local rc=0
    if [ "${LOCK_TOR:-0}" = 1 ]; then
        chmod 700 "$WORK/tor"
        chmod 700 "$WORK/tor/p2pool"
        chmod 600 "$WORK/tor/p2pool/hs_ed25519_secret_key"
        [ ! -e "$WORK/tor/state" ] || chmod 600 "$WORK/tor/state"
    fi
    "$@" || rc=$?
    if [ "${LOCK_TOR:-0}" = 1 ]; then
        chmod 000 "$WORK/tor/p2pool/hs_ed25519_secret_key"
        [ ! -e "$WORK/tor/state" ] || chmod 000 "$WORK/tor/state"
        chmod 000 "$WORK/tor/p2pool" "$WORK/tor"
    fi
    return "$rc"
}
docker() {
    case "$*" in
    'exec tor /usr/local/bin/tor-control-signal.sh NEWNYM') printf 'newnym\n' >>"$WORK/actions" ;;
    'exec tor /usr/local/bin/tor-control-signal.sh GUARDS')
        [ "${GUARD_STALL:-0}" = 1 ] || return 3
        printf 'dropguards\n' >>"$WORK/actions"
        ;;
    'compose stop tor')
        printf 'stop\n' >>"$WORK/actions"
        if [ "${STOP_FAIL:-0}" = 1 ]; then return 1; fi
        if [ "${STOP_FAIL:-0}" = 3 ]; then
            : >"$WORK/restarted"
            return 1
        fi
        if [ "${STOP_FAIL:-0}" = 4 ]; then
            STOP_FAIL=0
            printf 'changed identity\n' >"$WORK/tor/p2pool/hs_ed25519_secret_key"
            return 1
        fi
        : >"$WORK/stopped"
        if [ "${STOP_FAIL:-0}" = 2 ]; then return 1; fi
        ;;
    'compose start tor')
        printf 'start\n' >>"$WORK/actions"
        if [ "${ALTER_IDENTITY:-0}" = 1 ]; then printf 'changed identity\n' >"$WORK/tor/p2pool/hs_ed25519_secret_key"; fi
        : >"$WORK/started"
        rm -f "$WORK/stopped"
        ;;
    'compose restart monerod') printf 'redial\n' >>"$WORK/actions" ;;
    *'com.docker.compose.service'*) printf 'tor\n' ;;
    *'.State.Running'*) if [ -e "$WORK/stopped" ]; then printf 'false\n'; else printf 'true\n'; fi ;;
    *'.State.StartedAt'*) if [ -e "$WORK/restarted" ]; then printf 'later\n'; else printf 'earlier\n'; fi ;;
    *'.State.Health.Status'*) printf 'healthy\n' ;;
    esac
}

ACTIVE=1
if tor_recover apply; then exit 1; fi
[ ! -e "$WORK/actions" ]
ACTIVE=0
before=$(sha256sum "$WORK/tor/p2pool/hs_ed25519_secret_key")
chain_before=$(sha256sum "$WORK/chain")
LOCK_TOR=1
chmod 000 "$WORK/tor/p2pool/hs_ed25519_secret_key" "$WORK/tor/state" "$WORK/tor/p2pool" "$WORK/tor"
if cat "$WORK/tor/state" >/dev/null 2>&1; then
    echo 'protected Tor state was readable without sudo' >&2
    exit 1
fi
tor_recover check
[ ! -e "$WORK/actions" ] && [ ! -e "$WORK/control/tor-recovery-at" ]
tor_recover apply
LOCK_TOR=0
chmod 700 "$WORK/tor"
chmod 700 "$WORK/tor/p2pool"
chmod 600 "$WORK/tor/p2pool/hs_ed25519_secret_key"
[ "$(cat "$WORK/actions")" = "$(printf 'stop\nstart\nredial')" ]
[ -f "$WORK/tor/state.backup.$(cat "$WORK/control/tor-recovery-at")" ]
[ "$before" = "$(sha256sum "$WORK/tor/p2pool/hs_ed25519_secret_key")" ]
[ "$chain_before" = "$(sha256sum "$WORK/chain")" ]
[ ! -e "$WORK/tor/state" ]
[ "$(tail -1 "$WORK/audit")" = applied ]
if tor_recover apply; then exit 1; fi
[ "$(wc -l <"$WORK/actions" | tr -d ' ')" = 3 ]
log_file="$WORK/control/audit/control.log"
for lines in 10 100000; do
    rm "$WORK/started" "$WORK/actions" "$WORK"/tor/state.backup.*
    printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n' >"$WORK/tor/state"
    printf '0\n' >"$WORK/control/tor-recovery-at"
    seq "$lines" >"$log_file"
    chmod 400 "$WORK/control/tor-recovery-at" "$log_file"
    (
        # shellcheck source=lib/pithead/42-control-approval-helpers.sh
        source "$ROOT/lib/pithead/42-control-approval-helpers.sh"
        sudo() {
            [ "$1" != tee ] || chmod 600 "${*: -1}"
            "$@"
        }
        tor_recover apply
    )
    [ "$(cat "$WORK/actions")" = "$(printf 'stop\nstart\nredial')" ]
    [ "$(wc -c <"$log_file")" -lt 524288 ]
    grep -q '"status":"started"' "$log_file"
    grep -q '"status":"applied"' "$log_file"
done
printf 'kept\n' >"$WORK/linked-log"
ln -sf "$WORK/linked-log" "$log_file"
chmod 400 "$WORK/linked-log"
(
    # shellcheck source=lib/pithead/42-control-approval-helpers.sh
    source "$ROOT/lib/pithead/42-control-approval-helpers.sh"
    warn() { printf 'refused\n' >"$WORK/link-warning"; }
    sudo() {
        [ "$1" != tee ] || chmod 600 "$WORK/linked-log"
        "$@"
    }
    tor_recovery_audit applied
)
[ "$(cat "$WORK/linked-log")" = kept ]
[ -f "$WORK/link-warning" ]
rm "$log_file"
seq 100000 >"$log_file"
chmod 400 "$log_file"
python3 -I - "$ROOT/lib/pithead/42-control-approval-helpers.sh" "$log_file" <<'PY'
import os, subprocess, sys

_, tty = os.openpty()
script = 'source "$1"; control_audit "$2" "" operator tor-recover started 2>/dev/null'
subprocess.run(["bash", "-c", script, "_", *sys.argv[1:]], stdin=tty, timeout=20, check=True)
PY
[ "$(wc -l <"$log_file")" -le 2001 ]
rm "$WORK/control/tor-recovery-at" "$WORK/started" "$WORK/actions"
rm "$WORK"/tor/state.backup.*
printf 'CircuitBuildAbandonedCount 1000\nTotalBuildTimes 1000\n' >"$WORK/tor/state"
sudo() { if [ "$1" = mv ]; then return 1; else "$@"; fi; }
if tor_recover apply; then exit 1; fi
[ "$(cat "$WORK/actions")" = "$(printf 'stop\nstart\nredial')" ]
[ -f "$WORK/tor/state" ]
[ "$before" = "$(sha256sum "$WORK/tor/p2pool/hs_ed25519_secret_key")" ]
[ -f "$WORK/control/tor-recovery-at" ]
if tor_recover apply; then exit 1; fi
[ "$(cat "$WORK/actions")" = "$(printf 'stop\nstart\nredial')" ]
rm "$WORK/control/tor-recovery-at" "$WORK/started" "$WORK/actions"
sudo() { "$@"; }
STOP_FAIL=1
if tor_recover apply; then exit 1; fi
[ "$(cat "$WORK/actions")" = stop ]
rm "$WORK/control/tor-recovery-at" "$WORK/actions"
STOP_FAIL=2
if tor_recover apply; then exit 1; fi
[ "$(cat "$WORK/actions")" = "$(printf 'stop\nstart\nredial')" ]
rm "$WORK/control/tor-recovery-at" "$WORK/started" "$WORK/actions"
STOP_FAIL=3
if tor_recover apply; then exit 1; fi
[ "$(cat "$WORK/actions")" = "$(printf 'stop\nredial')" ]
rm "$WORK/control/tor-recovery-at" "$WORK/actions" "$WORK/restarted"
STOP_FAIL=4
if tor_recover apply; then exit 1; fi
[ "$(cat "$WORK/actions")" = "$(printf 'stop\nstop')" ]
[ "$(docker inspect tor --format '{{.State.Running}}')" = false ]
printf 'identity\n' >"$WORK/tor/p2pool/hs_ed25519_secret_key"
rm "$WORK/control/tor-recovery-at" "$WORK/stopped" "$WORK/actions"
STOP_FAIL=0
ALTER_IDENTITY=1
if tor_recover apply; then exit 1; fi
[ "$(cat "$WORK/actions")" = "$(printf 'stop\nstart\nstop')" ]
[ "$(docker inspect tor --format '{{.State.Running}}')" = false ]
[ "$(tail -1 "$WORK/audit")" = failed ]
ALTER_IDENTITY=0
mkdir -p "$WORK/bin"
printf 'cookie-for-test\n' >"$WORK/cookie"
cat >"$WORK/bin/nc" <<'SH'
#!/bin/sh
cat >"$TOR_CAPTURE"
printf '250 OK\r\n250 OK\r\n'
SH
chmod +x "$WORK/bin/nc"
TOR_CAPTURE="$WORK/signal" TOR_COOKIE_FILE="$WORK/cookie" PATH="$WORK/bin:$PATH" \
    sh "$ROOT/build/tor/control-signal.sh" NEWNYM >"$WORK/signal-result"
grep -q '^SIGNAL NEWNYM' "$WORK/signal"
! grep -q 'DROPGUARDS' "$WORK/signal"
[ "$(cat "$WORK/signal-result")" = 'NEWNYM accepted' ]
cat >"$WORK/bin/nc" <<'SH'
#!/bin/sh
cat >"$TOR_CAPTURE"
cat "$TOR_REPLY"
SH
printf '250 OK\r\n250-status/circuit-established=0\r\n250+circuit-status=\r\n1 BUILT $A~a\r\n2 LAUNCHED\r\n3 EXTENDED $B~b\r\n4 CLOSED\r\n.\r\n250 OK\r\n250 closing connection\r\n' >"$WORK/reply"
status_signal() { TOR_REPLY="$WORK/reply" TOR_CAPTURE="$WORK/signal" TOR_COOKIE_FILE="$WORK/cookie" PATH="$WORK/bin:$PATH" sh "$ROOT/build/tor/control-signal.sh" "$@"; }
[ "$(status_signal STATUS)" = 'circuit-established=0 pending=2 built=1' ]
grep -q '^GETINFO status/circuit-established circuit-status' "$WORK/signal"
! grep -q 'SIGNAL' "$WORK/signal"
printf '515 Authentication failed\r\n' >"$WORK/reply"
if status_signal STATUS >"$WORK/signal-result"; then exit 1; fi
[ ! -s "$WORK/signal-result" ]
printf '250 OK\r\n250 OK\r\n' >"$WORK/reply"
if status_signal STATUS >"$WORK/signal-result"; then exit 1; fi
if status_signal DROPGUARDS; then exit 1; fi
if status_signal STATUS NEWNYM; then exit 1; fi

# The dashboard can request only the fixed circuit signal; the host validates the shape.
# shellcheck source=lib/pithead/22a-config-document.sh
source "$ROOT/lib/pithead/22a-config-document.sh"
# shellcheck source=lib/pithead/49-control-request-loop.sh
source "$ROOT/lib/pithead/49-control-request-loop.sh"
control_write_result() { printf '%s\n' "$3" >"$WORK/result"; }
id=12345678-1234-4123-8123-123456789abc
jq -n --arg id "$id" '{id:$id,action:"tor-newnym",actor:"tor-heal"}' >"$WORK/request.json"
AUTO_HEAL=false
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = rejected ]
AUTO_HEAL=true
ACTIVE=1
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = rejected ]
[ ! -e "$WORK/control/tor-newnym-budget" ]
ACTIVE=0
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ "$(tail -1 "$WORK/actions")" = newnym ]
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = rejected ]
[ "$(tail -1 "$WORK/actions")" = newnym ]
read -r first count <"$WORK/control/tor-newnym-budget"
[ "$count" = 1 ]
printf '%s 1\n' "$((first - 1801))" >"$WORK/control/tor-newnym-budget"
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = rejected ]
[ "$(grep -c '^newnym$' "$WORK/actions")" = 2 ]
jq '.extra="DROPGUARDS"' "$WORK/request.json" >"$WORK/rejected.json"
control_process_request "$WORK/rejected.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = rejected ]
[ "$(grep -c '^newnym$' "$WORK/actions")" = 2 ]

guard_reply() {
    printf '250-status/bootstrap-phase=NOTICE BOOTSTRAP PROGRESS=%s TAG=%s SUMMARY="x"\r\n' "$1" "$2"
    printf '250-status/circuit-established=%s\r\n250-uptime=%s\r\n250+entry-guards=\r\n%s\r\n.\r\n250 OK\r\n' "$3" "$4" "$5"
}
cat >"$WORK/bin/nc" <<'SH'
#!/bin/sh
input=$(cat)
printf '%s\n' "$input" >>"$TOR_CAPTURE"
case "$input" in
*GETINFO*) cat "$TOR_STATE_REPLY" ;;
*) printf '250 OK\r\n250 OK\r\n' ;;
esac
SH
guard_signal() {
    rm -f "$WORK/signal"
    TOR_CAPTURE="$WORK/signal" TOR_STATE_REPLY="$1" TOR_COOKIE_FILE="$WORK/cookie" PATH="$WORK/bin:$PATH" \
        sh "$ROOT/build/tor/control-signal.sh" GUARDS >"$WORK/signal-result"
}
up_guard='$0123456789ABCDEF0123456789ABCDEF01234567~guard up 2026-11-15 10:00:00'
guard_reply 95 circuit_create 0 600 "$up_guard" >"$WORK/state-stall"
guard_signal "$WORK/state-stall"
grep -q '^DROPGUARDS' "$WORK/signal"
[ "$(cat "$WORK/signal-result")" = 'DROPGUARDS accepted' ]
guard_reply 95 circuit_create 0 120 "$up_guard" >"$WORK/state-young"
guard_reply 100 "done" 1 600 "$up_guard" >"$WORK/state-healthy"
guard_reply 95 circuit_create 1 600 "$up_guard" >"$WORK/state-established"
guard_reply 95 circuit_create 0 600 '$0123456789ABCDEF0123456789ABCDEF01234567~guard down' >"$WORK/state-guard-down"
for scenario in young healthy established guard-down; do
    rc=0
    guard_signal "$WORK/state-$scenario" || rc=$?
    [ "$rc" = 3 ]
    ! grep -q "^DROPGUARDS" "$WORK/signal" || exit 1
done

rm -f "$WORK/control/tor-newnym-budget" "$WORK/actions"
GUARD_STALL=1
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = applied ]
[ "$(jq -r .action "$WORK/result")" = tor-dropguards ]
[ "$(cat "$WORK/actions")" = dropguards ]
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(jq -r .status "$WORK/result")" = rejected ]
read -r first count <"$WORK/control/tor-newnym-budget"
[ "$count" = 1 ]
printf '%s 1\n' "$((first - 1801))" >"$WORK/control/tor-newnym-budget"
control_process_request "$WORK/request.json" "$WORK/control"
control_process_request "$WORK/request.json" "$WORK/control"
[ "$(grep -c '^dropguards$' "$WORK/actions")" = 2 ]
[ "$(jq -r .status "$WORK/result")" = rejected ]
[ "$(grep -c '^stop$' "$WORK/actions" || true)" = 0 ]
echo 'tor recovery unit PASS'
