#!/usr/bin/env bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"
# shellcheck source=tests/os/lib/tari-wallet-checks.sh
source "${BASH_SOURCE[0]%/*}/lib/tari-wallet-checks.sh"
# The view-only Tari payout wallet under the appliance's quadlets (#462/#2731). Sourced by
# tests/os/run.sh.
#
# The e2e channel proves the wallet on Docker; this is its only Podman coverage. The wallet volume
# must be writable by the image's uid-1000 user or the wallet crash-loops creating its config dir,
# which is how #462 shipped. The leg sets a view key and spend key with a host-side apply (the
# dashboard refuses those keys by design) and checks that the wallet stays up, reports healthy,
# owns its volume, wrote its own config into it and names only the local node. A scratch guest has no synced Tari
# chain, so finding payouts is the e2e row's job, not this one. The address and keys are the public
# synthetic pair for private scalar 1 (the Ristretto basepoint): apply checks that the view key
# belongs to the address, and no funds use them. The config is restored after.
TARI_WALLET_TEST_ADDRESS=12M2aZjsSvTTcaFyzLxARkvwdxv8UHJeJBA6E1pEoP967ydCL8tv17vktNDHhqDgFg5LxtHrp9Wsd1cuhyW1p6fzimM
TARI_WALLET_TEST_VIEW_KEY=0100000000000000000000000000000000000000000000000000000000000000
TARI_WALLET_TEST_SPEND_KEY=e2f2ae0a6abc4e71a884a961c500515f58e30b6aa582dd8db6a65945e08d2d76

# Prints "<running> <restart-count>" for the tari-wallet container, or nothing.
_tari_wallet_state() {
    _ssh "podman inspect tari-wallet --format '{{.State.Running}} {{.RestartCount}}'" 2>/dev/null | tr -d '\r'
}

tari_wallet_log_tail() {
    _ssh "podman logs --tail $1 tari-wallet 2>&1" 2>/dev/null | tr -d '\r' | os_redact_addr | sed 's/^/     | /'
}

tari_wallet_snapshot_stderr() {
    local captured
    captured=$(tr -d '\r' <"${SSH_ERR:-/dev/null}" 2>/dev/null | sed '/^Warning: Permanently added /d' | os_redact_addr | tail -3 | paste -s -d ';' - | cut -c1-200)
    printf '%s\n' "${captured:-no stderr from the guest}"
}

_tari_wallet_snapshot() {
    local snapshot
    snapshot=$(_ssh "podman exec dashboard python -c 'import hashlib, sys
import grpc
from mining_dashboard.client.tari.generated import types_pb2, wallet_pb2, wallet_pb2_grpc

def report(name, fn):
    try:
        return fn()
    except grpc.RpcError as error:
        status = error.code()
        sys.stderr.write(\"%s: %s\n\" % (name, getattr(status, \"name\", status)))
        sys.exit(3)

channel = grpc.insecure_channel(\"127.0.0.1:18143\")
wallet = wallet_pb2_grpc.WalletStub(channel)
version = report(\"GetVersion\", lambda: wallet.GetVersion(wallet_pb2.GetVersionRequest(), timeout=10)).version
address = report(\"GetCompleteAddress\", lambda: wallet.GetCompleteAddress(types_pb2.Empty(), timeout=10)).one_sided_address_base58
if not address:
    sys.exit(\"wallet address unavailable\")
state = report(\"GetState\", lambda: wallet.GetState(wallet_pb2.GetStateRequest(), timeout=10))
print(version, hashlib.sha256(address.encode()).hexdigest(), state.scanned_height, state.balance.available_balance)
'") || return 1
    printf '%s\n' "${snapshot//$'\r'/}"
}

# 0: readable and clean; 1: integrity error; 2: logs unavailable.
tari_wallet_integrity_log_status() {
    local log grep_rc
    log=$(_ssh "podman logs --tail 200 tari-wallet" 2>&1) || return 2
    [ -n "$log" ] || return 2
    printf '%s\n' "$log" | grep -Eiq '(database|sqlite).*(error|corrupt|malformed|integrity)|integrity.*(failed|error)'
    grep_rc=${PIPESTATUS[1]}
    case "$grep_rc" in 0) return 1 ;; 1) return 0 ;; *) return 2 ;; esac
}

tari_wallet_swap_filter() {
    printf '%s' ".tari.mode = \"local\" | .tari.wallet_address = \"$TARI_WALLET_TEST_ADDRESS\" | .tari.view_key = \"$TARI_WALLET_TEST_VIEW_KEY\" | .tari.spend_public_key = \"$TARI_WALLET_TEST_SPEND_KEY\" | .tari.payout_scan_birthday = \"1425\" | .local_miner.enabled = false"
}

phase_provision_tari_wallet() {
    local unexercised=bad deadline state restarts health owner argv node pid1 t0 stop_rc stop_s exit_code running dispositions before after version identity height balance after_version after_identity after_height after_balance image_name image_digest expected_image db_before db_after log_status snapshot_rc snapshot_error
    [ "${1:-0}" -eq 0 ] || unexercised=info
    info "phase: the view-only Tari payout wallet under podman quadlets (#462/#2731)"
    if ! SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}" _ssh true 2>/dev/null; then
        "$unexercised" "guest is unreachable — the Tari payout wallet was NOT exercised (#2731)"
        return 0
    fi
    _control_requests_drained || {
        "$unexercised" "Tari wallet: the control spool never drained — a host-side apply here would kill a request in flight"
        return 0
    }
    approval_capture_restore_snapshot || {
        "$unexercised" "Tari wallet: could not snapshot the guest's config.json"
        return 0
    }
    if ! _ssh "set -eu
cd /data/pithead
jq -c '$(tari_wallet_swap_filter)' config.json >config.json.tari-wallet-test
mv config.json.tari-wallet-test config.json
./pithead apply -y" >/dev/null 2>&1; then
        bad "Tari wallet: ./pithead apply -y did not accept a view key and spend key"
        approval_restore_pending || bad "Tari wallet: cleanup after a failed apply also failed"
        return 0
    fi
    expected_image='ghcr.io/tari-project/minotari_console_wallet:v6.3.0-mainnet@sha256:f7ed5e6242d2ab8ec166a28cfcf588d24b1274ea7fad581c63066a030ce521fb'
    tari_wallet_use_image "$expected_image"
    deadline=$(($(date +%s) + 300))
    state=""
    while [ "$(date +%s)" -lt "$deadline" ]; do
        state=$(_tari_wallet_state)
        [ "${state%% *}" = true ] && break
        sleep 10
    done
    if [ "${state%% *}" != true ]; then
        bad "Tari wallet: the tari-wallet container never ran (${state:-absent})"
        # The wallet's own words, which the guest journal does not carry.
        tari_wallet_log_tail 15
    else
        # One wallet start, then 60 s: a wallet that cannot write its volume exits within seconds.
        restarts="${state##* }"
        sleep 60
        state=$(_tari_wallet_state)
        if [ "$state" = "true $restarts" ]; then
            ok "Tari wallet: tari-wallet stays running with no restart for 60 s"
        else
            bad "Tari wallet: tari-wallet did not stay up (was 'true $restarts', now '${state:-absent}')"
        fi
    fi
    deadline=$(($(date +%s) + 120))
    health=""
    while [ "$(date +%s)" -lt "$deadline" ]; do
        health=$(_ssh "podman inspect tari-wallet --format '{{.State.Health.Status}}'" 2>/dev/null | tr -d '\r\n')
        [ "$health" = healthy ] && break
        sleep 10
    done
    if [ "$health" = healthy ]; then
        ok "Tari wallet: the wallet reports healthy under its Quadlet health command"
    else
        bad "Tari wallet: the wallet health status is '${health:-unavailable}', not healthy"
    fi
    # Read from inside the container: the mount root it sees is the volume root, whatever the engine
    # named the volume (job 1512's by-name lookup found none on this channel).
    owner=$(_ssh "podman exec tari-wallet stat -c %u /var/tari/wallet" 2>/dev/null | tr -d '\r\n')
    if [ "$owner" = 1000 ]; then
        ok "Tari wallet: the wallet volume root is owned by the image's uid 1000"
    else
        bad "Tari wallet: the wallet volume root is owned by '${owner:-unknown}', not uid 1000"
    fi
    # The wallet's base is the active identity's directory under the volume (#3096); Tari appends
    # the network to it. Ownership above and the persisted database below prove writability.
    if _ssh "podman exec tari-wallet sh -c 'test -f /var/tari/wallet/payout-\$(cat /var/tari/wallet/.payout-active)/mainnet/config/wallet/log4rs.yml'" 2>/dev/null; then
        ok "Tari wallet: the wallet wrote its own config into its active identity directory under /var/tari/wallet"
    else
        bad "Tari wallet: config not found under the active identity directory of /var/tari/wallet"
    fi
    node="http://$(_ssh "sed -n 's/^TARI_GRPC_ADDRESS=//p' /data/pithead/.env" 2>/dev/null | tr -d '\r\n' | cut -d: -f1):9000"
    # Every process's argv, not PID 1's: the container runs under an init (#2657), so PID 1 is the init.
    argv=$(_ssh "podman exec tari-wallet sh -c 'cat /proc/[0-9]*/cmdline'" 2>/dev/null | tr '\0' ' ')
    case "$argv" in
    *"wallet.http_server_url=$node "*"wallet.fallback_http_server_url=$node "*) ok "Tari wallet: both scan URLs name the local node ($node)" ;;
    *) bad "Tari wallet: the scan URLs do not both name the local node $node" ;;
    esac
    pid1=$(_ssh "podman exec tari-wallet cat /proc/1/comm" 2>/dev/null | tr -d '\r\n')
    if tari_wallet_pid1_is_init "$pid1"; then
        ok "Tari wallet: PID 1 is podman's init ($pid1), not the wallet (#2657)"
    else
        bad "Tari wallet: PID 1 is '${pid1:-unknown}', not an init (#2657)"
    fi
    dispositions=$(_ssh "podman exec tari-wallet sh -c 'for s in /proc/[0-9]*/status; do grep -q \"^Name:.*minotari_consol\" \"\$s\" && { printf \"%s \" \"\$s\"; grep -E \"^(SigIgn|SigCgt|SigBlk):\" \"\$s\"; }; done'" 2>/dev/null | tr -d '\r' | tr '\n' ' ')
    if [ -n "$dispositions" ]; then info "Tari wallet: signal dispositions (#2899): $dispositions"; else bad "Tari wallet: could not read the wallet process's signal dispositions (#2899)"; fi
    read -r image_name image_digest <<<"$(_ssh "podman inspect tari-wallet --format '{{.ImageName}} {{.ImageDigest}}'" 2>/dev/null | tr -d '\r\n')"
    if tari_wallet_image_is_pinned "$image_name" "$image_digest" "$expected_image"; then
        ok "Tari wallet: running the pinned v6.3.0 image"
    else
        bad "Tari wallet: running image differs from the pinned v6.3.0 image"
    fi
    before=$(_tari_wallet_snapshot)
    snapshot_rc=$?
    snapshot_error=''
    if [ "$snapshot_rc" -ne 0 ]; then snapshot_error=$(tari_wallet_snapshot_stderr); fi
    read -r version identity height balance <<<"$before"
    if [ "$snapshot_rc" -eq 0 ] && [ -n "$identity" ] && [[ "$version" = *6.3.0* ]] && [[ "$height" =~ ^[0-9]+$ ]] && [[ "$balance" =~ ^[0-9]+$ ]]; then
        ok "Tari wallet: pinned wallet answers address and state RPCs before stop"
    else
        bad "Tari wallet: pinned wallet did not answer address and state RPCs before stop${snapshot_error:+ — $snapshot_error}"
        tari_wallet_log_tail 40
    fi
    db_before=$(_ssh "podman exec tari-wallet find /var/tari/wallet -name console_wallet.db -type f -exec stat -c %i {} \;" 2>/dev/null | tr -d '\r\n')
    if [[ "$db_before" =~ ^[0-9]+$ ]]; then ok "Tari wallet: persisted SQLite database exists before stop"; else bad "Tari wallet: persisted SQLite database was not found before stop"; fi
    t0=$(date +%s)
    _ssh "podman stop tari-wallet" >/dev/null 2>&1
    stop_rc=$?
    stop_s=$(($(date +%s) - t0))
    exit_code=$(_ssh "podman inspect tari-wallet --format '{{.State.ExitCode}}'" 2>/dev/null | tr -d '\r\n')
    running=$(_ssh "podman inspect tari-wallet --format '{{.State.Running}}'" 2>/dev/null | tr -d '\r\n')
    if tari_wallet_stop_ok "$stop_rc" "$stop_s" "$running"; then
        ok "Tari wallet: podman stop completed in ${stop_s}s with the container down (#2657)"
    else
        bad "Tari wallet: podman stop took ${stop_s}s (rc $stop_rc) and the container is running='${running:-unknown}' (#2657)"
    fi
    info "Tari wallet: stop grace $(_ssh "podman inspect tari-wallet --format '{{.Config.StopTimeout}}'" 2>/dev/null | tr -d '\r\n') s; shutdown lines: $(_ssh "podman logs --tail 200 tari-wallet 2>&1 | grep -Ei 'shutting down|grpc mode|done\.|shutdown signal' | tail -n 6" 2>/dev/null | os_redact_addr | tr '\r\n' ' ')"
    if tari_wallet_stop_graceful "$exit_code"; then
        ok "Tari wallet: the stop ended the wallet without SIGKILL, exit code ${exit_code} (#2919)"
    else
        bad "Tari wallet: the stop exit code was '${exit_code:-unknown}'; a wallet that shuts down on SIGTERM exits 0, and 137 means it was still running at the timeout (#2919)"
    fi
    _ssh "podman start tari-wallet" >/dev/null 2>&1 || bad "Tari wallet: the wallet did not start again after the stop (#2657)"
    deadline=$(($(date +%s) + 120))
    health=""
    while [ "$(date +%s)" -lt "$deadline" ]; do
        health=$(_ssh "podman inspect tari-wallet --format '{{.State.Health.Status}}'" 2>/dev/null | tr -d '\r\n')
        [ "$health" = healthy ] && break
        sleep 5
    done
    if [ "$health" = healthy ]; then ok "Tari wallet: the stopped wallet restarted healthy (#2899)"; else bad "Tari wallet: the stopped wallet did not restart healthy (#2899)"; fi
    after=$(_tari_wallet_snapshot)
    snapshot_rc=$?
    snapshot_error=''
    if [ "$snapshot_rc" -ne 0 ]; then snapshot_error=$(tari_wallet_snapshot_stderr); fi
    read -r after_version after_identity after_height after_balance <<<"$after"
    if [ "$snapshot_rc" -eq 0 ] && [ -n "$identity" ] && [ "$after_version" = "$version" ] && [ "$after_identity" = "$identity" ] && [ "$after_balance" = "$balance" ] && [[ "$height" =~ ^[0-9]+$ ]] && [[ "$after_height" =~ ^[0-9]+$ ]] && [ "$after_height" -ge "$height" ]; then
        ok "Tari wallet: the restarted wallet preserved its public identity and reported state (#2899)"
    else
        bad "Tari wallet: the restarted wallet's identity or reported state changed or its RPC failed (#2899)${snapshot_error:+ — $snapshot_error}"
        tari_wallet_log_tail 40
    fi
    db_after=$(_ssh "podman exec tari-wallet find /var/tari/wallet -name console_wallet.db -type f -exec stat -c %i {} \;" 2>/dev/null | tr -d '\r\n')
    if [ -n "$db_before" ] && [ "$db_after" = "$db_before" ]; then ok "Tari wallet: the same persisted SQLite database reopened after restart (#2899)"; else bad "Tari wallet: the persisted SQLite database changed or is missing after restart (#2899)"; fi
    tari_wallet_integrity_log_status
    log_status=$?
    case "$log_status" in
    0) ok "Tari wallet: no database-integrity error reported after restart (#2899)" ;;
    1) bad "Tari wallet: database-integrity error reported after restart (#2899)" ;;
    *) bad "Tari wallet: could not read the wallet log after restart (#2899)" ;;
    esac
    approval_restore_pending || bad "Tari wallet cleanup (restoring the original config) failed"
}
_tari_wallet_phase_self_test() (
    local rows out key long
    rows=$(mktemp) || exit 1
    out=$(mktemp) || exit 1
    trap 'rm -f "$rows" "$out"' EXIT
    key=$(printf 'ab%.0s' {1..32})
    long=$(printf 'E%.0s' {1..95})
    ok() { printf '%s\n' "$1" >>"$rows"; }
    info() { :; }
    bad() { printf '%s\n' "$1" >>"$rows"; }
    sleep() { :; }
    _control_requests_drained() { return 0; }
    approval_capture_restore_snapshot() { return 0; }
    approval_restore_pending() { return 0; }
    _tari_wallet_state() { printf 'true 0\n'; }
    tari_wallet_integrity_log_status() { return 0; }
    _ssh() {
        case "$1" in
        *"python -c"*)
            if [ "$TARI_TEST_SNAPSHOT_OK" = 1 ]; then
                printf '6.3.0 deadbeef 1 2\n'
            else
                printf 'GetState: DEADLINE_EXCEEDED\n' >"$SSH_ERR"
                return 3
            fi
            ;;
        *"podman logs --tail 40"*) printf 'wallet reopened %s view_key=%s\n' "$long" "$key" ;;
        *Health.Status*) printf 'healthy\n' ;;
        *State.ExitCode*) printf '0\n' ;;
        *State.Running*) printf 'false\n' ;;
        *TARI_GRPC_ADDRESS*) printf '127.0.0.1:18142\n' ;;
        *cmdline*) printf 'wallet.http_server_url=http://127.0.0.1:9000 wallet.fallback_http_server_url=http://127.0.0.1:9000 ' ;;
        *'stat -c %u'*) printf '1000\n' ;;
        *console_wallet.db*) printf '4242\n' ;;
        *ImageName*) printf 'ghcr.io/tari-project/minotari_console_wallet sha256:f7ed5e6242d2ab8ec166a28cfcf588d24b1274ea7fad581c63066a030ce521fb\n' ;;
        */proc/1/comm*) printf 'podman-init\n' ;;
        *SigIgn*) printf '/proc/9/status SigIgn: 0\n' ;;
        esac
    }
    TARI_TEST_SNAPSHOT_OK=''
    phase_provision_tari_wallet 0 >"$out"
    [ "$(grep -cxF '     | wallet reopened [redacted-address] view_key=[redacted]' "$out")" = 2 ] || exit 1
    grep -q 'did not answer address and state RPCs before stop — GetState: DEADLINE_EXCEEDED' "$rows" || exit 1
    grep -q "RPC failed (#2899) — GetState: DEADLINE_EXCEEDED" "$rows" || exit 1
    : >"$rows"
    TARI_TEST_SNAPSHOT_OK=1
    phase_provision_tari_wallet 0 >"$out"
    if grep -q 'wallet reopened' "$out"; then exit 1; fi
    grep -q 'the restarted wallet preserved its public identity and reported state (#2899)' "$rows" || exit 1
    if grep -q 'DEADLINE_EXCEEDED' "$rows"; then exit 1; fi
)
_tari_wallet_self_test() {
    local f=0
    SSH_ERR=$(mktemp) || return 1
    tari_wallet_pid1_is_init podman-init && tari_wallet_pid1_is_init catatonit || f=$((f + 1))
    tari_wallet_pid1_is_init minotari_console && f=$((f + 1))
    tari_wallet_pid1_is_init '' && f=$((f + 1))
    tari_wallet_stop_ok 0 2 false || f=$((f + 1))
    tari_wallet_stop_ok 0 45 false || f=$((f + 1))
    tari_wallet_stop_ok 0 75 false && f=$((f + 1))
    tari_wallet_stop_ok 0 2 true && f=$((f + 1))
    tari_wallet_stop_ok 1 2 false && f=$((f + 1))
    tari_wallet_stop_ok 0 2 '' && f=$((f + 1))
    tari_wallet_stop_graceful 0 || f=$((f + 1))
    tari_wallet_stop_graceful 143 && f=$((f + 1))
    tari_wallet_stop_graceful 137 && f=$((f + 1))
    tari_wallet_stop_graceful '' && f=$((f + 1))
    tari_wallet_stop_graceful abc && f=$((f + 1))
    tari_wallet_image_is_pinned wrong sha256:good repo/wallet@sha256:good || f=$((f + 1))
    tari_wallet_image_is_pinned repo/wallet@sha256:good '' repo/wallet@sha256:good || f=$((f + 1))
    tari_wallet_image_is_pinned repo/wallet@sha256:good sha256:wrong repo/wallet@sha256:good && f=$((f + 1))
    tari_wallet_image_is_pinned wrong '' repo/wallet@sha256:good && f=$((f + 1))
    (
        _ssh() {
            local code=${1#*python -c \'}
            code=${code%\'}
            python3 - "$code" 2>"$SSH_ERR" <<'PY'
import os, sys, types
for name in ('mining_dashboard', 'mining_dashboard.client', 'mining_dashboard.client.tari'):
    module = types.ModuleType(name)
    module.__path__ = []
    sys.modules[name] = module
grpc = types.ModuleType('grpc')
grpc.insecure_channel = lambda _: None
class RpcError(Exception):
    def __init__(self, status): self.status = status
    def code(self): return self.status
grpc.RpcError = RpcError
sys.modules['grpc'] = grpc
generated = types.ModuleType('mining_dashboard.client.tari.generated')
generated.types_pb2 = types.SimpleNamespace(Empty=lambda: None)
generated.wallet_pb2 = types.SimpleNamespace(GetVersionRequest=lambda: None, GetStateRequest=lambda: None)
def stall(name):
    if os.environ.get('TARI_TEST_STALL_RPC') == name:
        raise RpcError(types.SimpleNamespace(name='DEADLINE_EXCEEDED'))
class Wallet:
    def GetVersion(self, *args, **kwargs):
        stall('GetVersion'); return types.SimpleNamespace(version='6.3.0')
    def GetCompleteAddress(self, *args, **kwargs):
        stall('GetCompleteAddress'); return types.SimpleNamespace(one_sided_address_base58=os.environ['TARI_TEST_ADDRESS'])
    def GetState(self, *args, **kwargs):
        stall('GetState'); return types.SimpleNamespace(scanned_height=1, balance=types.SimpleNamespace(available_balance=2))
generated.wallet_pb2_grpc = types.SimpleNamespace(WalletStub=lambda _: Wallet())
sys.modules[generated.__name__] = generated
exec(sys.argv[1])
PY
        }
        export TARI_TEST_ADDRESS=public-test-address
        snapshot=$(_tari_wallet_snapshot) || exit 1
        [[ "$snapshot" = '6.3.0 1703fc6dc8c522dae6b309a8363e0c0ddd56559a543b3a7f7a6f83747b8ce2ed 1 2' ]] || exit 1
        export TARI_TEST_ADDRESS=''
        _tari_wallet_snapshot >/dev/null 2>&1 && exit 1
        export TARI_TEST_ADDRESS=public-test-address
        for stalled in GetVersion GetCompleteAddress GetState; do
            export TARI_TEST_STALL_RPC=$stalled
            rc=0
            out=$(_tari_wallet_snapshot) || rc=$?
            [ "$rc" -ne 0 ] || exit 1
            [ -z "$out" ] || exit 1
            [ "$(tari_wallet_snapshot_stderr)" = "$stalled: DEADLINE_EXCEEDED" ] || exit 1
        done
        : >"$SSH_ERR"
        [ "$(tari_wallet_snapshot_stderr)" = 'no stderr from the guest' ] || exit 1
        exit 0
    ) || f=$((f + 1))
    (
        long=$(printf 'E%.0s' {1..95})
        printf 'wallet reopened %s\nGetState: DEADLINE_EXCEEDED\n' "$long" >"$SSH_ERR"
        out=$(tari_wallet_snapshot_stderr) || exit 1
        [[ "$out" == *'GetState: DEADLINE_EXCEEDED'* ]] || exit 1
        [[ "$out" == *'[redacted-address]'* ]] || exit 1
        [[ "$out" != *"$long"* ]] || exit 1
        printf "Warning: Permanently added '192.0.2.7' (ED25519) to the list of known hosts.\nGetState: DEADLINE_EXCEEDED\n" >"$SSH_ERR"
        [ "$(tari_wallet_snapshot_stderr)" = 'GetState: DEADLINE_EXCEEDED' ] || exit 1
        printf '%0400d\n' 0 >"$SSH_ERR"
        out=$(tari_wallet_snapshot_stderr) || exit 1
        [ "${#out}" -le 200 ] || exit 1
    ) || f=$((f + 1))
    (
        _ssh() { return 255; }
        tari_wallet_integrity_log_status
    )
    [ "$?" -eq 2 ] || f=$((f + 1))
    (
        _ssh() { printf 'wallet opened\n'; }
        tari_wallet_integrity_log_status
    ) || f=$((f + 1))
    (
        _ssh() { printf 'SQLite database corrupt\n'; }
        tari_wallet_integrity_log_status
    )
    [ "$?" -eq 1 ] || f=$((f + 1))
    _tari_wallet_phase_self_test || f=$((f + 1))
    rm -f "$SSH_ERR"
    [ "$f" -eq 0 ] || {
        printf 'appliance-tari-wallet-leg self-test: %s failed\n' "$f" >&2
        return 1
    }
    printf 'appliance-tari-wallet-leg self-test passed\n'
}
if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = --self-test ]; then
    set -uo pipefail
    _tari_wallet_self_test
fi
