#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work=$(mktemp -d "${TMPDIR:-/tmp}/harness-lock.XXXXXX")
trap 'rm -rf "$work"' EXIT
# shellcheck source=/dev/null
source "$HERE/appliance-config-approval-leg.sh"
# shellcheck source=/dev/null
source "$HERE/lib/lock-holder-fixture.sh"
fail() {
    echo "selftest-harness-lock: FAIL $*" >&2
    exit 1
}
_control_requests_drained() { return 0; }
SSH_ERR="$work/ssh.err"
_ssh() { bash -c "${1//\/data\/pithead/$work}" 2>"$SSH_ERR"; }
mkdir -p "$work/data/control" "$work/bin"
cat >"$work/pithead" <<'STUB'
#!/usr/bin/env bash
[ "$*" = 'apply -y' ] && [ -n "${PITHEAD_LOCK_HELD:-}" ] || exit 23
if flock -n .pithead.lock true; then exit 24; fi
{ jq -c . config.json 2>/dev/null || cat config.json; } >>applied
if [ -f refuse ]; then
    printf 'dashboard %s: %s\n' password fixture-credential
    printf 'MONERO node endpoint (MONERO_NODE_HOST): %s → %s — the stack trusts it.\n' old-node.example new-node
    printf 'TARI node endpoint (TARI_GRPC_ADDRESS): unset → 192.0.2.44:18142 — the stack trusts it.\n'
    printf 'Stratum bind address: %s → %s (workers)\n' first-bind second-bind
    echo 'node at 192.0.2.66 refused, peer.example:18081 timed out'
    echo 'Configuration changed while preparing apply.'
    exit "$(cat refuse)"
fi
STUB
cat >"$work/bin/systemctl" <<STUB
#!/usr/bin/env bash
n=\$(cat "$work/not-ready" 2>/dev/null || echo 0)
case "\$1" in
is-active) [ "\$n" -le 0 ] || { echo \$((n - 1)) >"$work/not-ready"; exit 3; } ;;
show) cat "$work/runner" ;;
esac
STUB
chmod +x "$work/pithead" "$work/bin/systemctl"
PATH="$work/bin:$PATH"
echo inactive >"$work/runner"
reset() {
    rm -f "$work/applied" "$work/refuse"
    echo '{"p2pool":{}}' >"$work/config.json"
    echo original >"$work/data/control/.os1966-original-config.json"
    # shellcheck disable=SC2034
    APPROVAL_RESTORE_SNAPSHOT="$work/data/control/.os1966-original-config.json"
}
hold() { hold_lock "$work" "$1" || fail 'the lock holder never got the lock'; }
released() { wait "$LOCK_HOLDER" || fail 'the lock holder failed'; }

if (
    flock() { return 1; }
    hold_lock "$work" 30
); then fail 'a lock holder without the lock was accepted'; fi

reset
hold 2
approval_restore_pending || fail 'the restore did not outlast a passing lock holder'
released
cmp -s "$work/released" <(echo '{"p2pool":{}}') || fail 'config.json changed while another process held the lock'
[ "$(cat "$work/applied")" = original ] || fail 'apply did not run on the restored config'

reset
hold 4
if OS_LOCK_WAIT=1 approval_restore_pending 2>"$work/out"; then fail 'a busy lock was accepted'; fi
cmp -s "$work/config.json" <(echo '{"p2pool":{}}') && [ ! -e "$work/applied" ] || fail 'a busy lock still ran the script'
[ "$(grep -c 'stayed busy' "$work/out")" = 1 ] || fail 'a busy lock gave no reason'
released

reset
hold 3
OS_LOCK_WAIT=2 reserved_node_clearnet_fixture || fail 'a lock that cleared during the one retry was refused'
released
[ "$(wc -l <"$work/applied")" -eq 1 ] || fail 'the retry did not apply exactly once'

for value in 0 301 900 -1 1.5 08 abc $'5\ntouch '"$work/injected"$'\nflock -w 5'; do
    reset
    if OS_LOCK_WAIT="$value" approval_restore_pending 2>"$work/out"; then fail "OS_LOCK_WAIT=$value was accepted"; fi
    [ ! -e "$work/applied" ] && [ ! -e "$work/injected" ] || fail "OS_LOCK_WAIT=$value ran a guest command"
done

reset
echo 75 >"$work/refuse"
if reserved_node_clearnet_fixture 2>"$work/out"; then fail 'an apply that exits 75 was accepted'; fi
[ "$(wc -l <"$work/applied")" -eq 1 ] || fail 'an apply that may have changed the guest ran again'

reset
echo 2 >"$work/not-ready"
(
    sleep() { :; }
    reserved_node_clearnet_fixture
) || fail 'a control runner that came back was refused'
[ "$(cat "$work/not-ready")" = 0 ] && [ -e "$work/applied" ] || fail 'the fixture did not wait for the control runner'
reset
echo activating >"$work/runner"
if _control_runner_ready 0 || [ "$OS_LOCKED_REASON" != 'the control runner never became ready, so nothing was run' ]; then
    fail 'a busy control runner was accepted'
fi
echo inactive >"$work/runner"

masked() {
    local secret
    for secret in fixture-credential old-node new-node 192.0.2.44 first-bind second-bind 192.0.2.66 peer.example 192.0.2.9 node-name; do
        if grep -Fq "$secret" "$1"; then fail "$2 printed $secret"; fi
    done
}
for restore in approval_restore_pending reserved_node_clearnet_fixture; do
    reset
    echo 7 >"$work/refuse"
    if "$restore" 2>"$work/out"; then fail "$restore accepted a failed apply"; fi
    grep -Fq 'exit 7' "$work/out" && grep -Fq 'Configuration changed while preparing apply.' "$work/out" ||
        fail "$restore lost the exit code or the reason"
    grep -Fq '(MONERO_NODE_HOST): [redacted change]' "$work/out" || fail "$restore lost the name of the changed setting"
    masked "$work/out" "$restore"
done

reset
echo 7 >"$work/refuse"
(
    export PITHEAD_OS_MONERO_NODE_HOST=192.0.2.44 PITHEAD_OS_MONERO_RPC_PORT=1 PITHEAD_OS_MONERO_ZMQ_PORT=2
    export PITHEAD_OS_TARI_NODE_HOST=192.0.2.45 PITHEAD_OS_TARI_GRPC_PORT=3
    remote_node_v4() { printf '%s' "$1"; }
    sensitive_live_config() { echo '{}'; }
    approval_capture_restore_snapshot() { return 0; }
    local_node_login_edit() { return 0; }
    bad() { printf '%s\n' "$1" >>"$work/row"; }
    ! _reserved_node_regressions 2>/dev/null
) || fail 'a failed clearnet fixture did not stop the leg'
[ "$(wc -l <"$work/row")" -eq 1 ] && grep -Fq 'host-side (exit 7: ' "$work/row" &&
    grep -Fq 'Configuration changed while preparing apply.' "$work/row" || fail 'the failed row does not carry the exit code and the reason'
masked "$work/row" 'the failed row'

(
    # shellcheck disable=SC2034
    ip=192.0.2.9 PITHEAD_OS_TARI_NODE_HOST=node-name
    _ssh() {
        echo 'ssh: connect to host 192.0.2.9 port 22: Connection refused; node-name is down' >"$SSH_ERR"
        return 255
    }
    if approval_restore_pending 2>"$work/out"; then exit 1; fi
    grep -Fq 'exit 255' "$work/out" && grep -Fq 'Connection refused' "$work/out"
) || fail 'an unreachable guest gave no reason'
masked "$work/out" 'an unreachable guest'

(
    _ssh() {
        head -c 3000000 /dev/zero | tr '\0' A
        echo
        for _ in $(seq 100); do printf 'word %.0s' $(seq 1000) && echo; done
        echo 'last line'
        return 9
    }
    rc=0
    _ssh_locked true 2>"$work/out" || rc=$?
    [ "$rc" = 9 ] && [ "$(wc -c <"$work/out")" -lt 70000 ] && grep -Fq 'last line' "$work/out" && ! grep -Fq AAAA "$work/out"
) || fail 'a long output was not cut to its last complete lines'

os_redact_addr() { return 1; }
reset
echo 7 >"$work/refuse"
if approval_restore_pending 2>"$work/out"; then fail 'an unredactable failed apply was accepted'; fi
grep -Fq 'withheld' "$work/out" || fail 'a failed redaction was not reported'
masked "$work/out" 'a failed redaction'
echo 'selftest-harness-lock: PASS'
