#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work=$(mktemp -d "${TMPDIR:-/tmp}/harness-lock.XXXXXX")
trap 'rm -rf "$work"' EXIT
# shellcheck source=/dev/null
source "$HERE/appliance-config-approval-leg.sh"
fail() {
    echo "selftest-harness-lock: FAIL $*" >&2
    exit 1
}
_control_requests_drained() { return 0; }
SSH_ERR="$work/ssh.err"
_ssh() { bash -c "${1//\/data\/pithead/$work}" 2>"$SSH_ERR"; }
mkdir -p "$work/data/control"
cat >"$work/pithead" <<'STUB'
#!/usr/bin/env bash
[ "$*" = 'apply -y' ] && [ -n "${PITHEAD_LOCK_HELD:-}" ] || exit 23
! flock -n .pithead.lock true || exit 24
cat config.json >>applied
if [ -f refuse ]; then
    printf 'dashboard %s: %s\n' password fixture-credential
    echo 'Configuration changed while preparing apply.'
    exit 7
fi
STUB
chmod +x "$work/pithead"
reset() {
    rm -f "$work/applied" "$work/released"
    echo changed >"$work/config.json"
    echo original >"$work/data/control/.os1966-original-config.json"
    # shellcheck disable=SC2034
    APPROVAL_RESTORE_SNAPSHOT="$work/data/control/.os1966-original-config.json"
}
hold() {
    rm -f "$work/held"
    (
        flock 9
        : >"$work/held"
        sleep "$1"
        cat "$work/config.json" >"$work/released"
    ) 9>>"$work/.pithead.lock" &
    until [ -f "$work/held" ]; do sleep 0.1; done
}

reset
hold 2
approval_restore_pending || fail 'the restore did not outlast a passing lock holder'
wait
[ "$(cat "$work/released")" = changed ] || fail 'config.json changed while another process held the lock'
[ "$(cat "$work/applied")" = original ] || fail 'apply did not run on the restored config'

reset
hold 3
if OS_LOCK_WAIT=1 approval_restore_pending 2>"$work/out"; then fail 'a busy lock was accepted'; fi
[ "$(cat "$work/config.json")" = changed ] && [ ! -e "$work/applied" ] || fail 'a busy lock still ran the script'
grep -Fq 'stayed busy' "$work/out" || fail 'a busy lock gave no reason'
wait

: >"$work/refuse"
for restore in approval_restore_pending reserved_node_clearnet_fixture; do
    reset
    echo '{"p2pool":{}}' >"$work/config.json"
    if "$restore" 2>"$work/out"; then fail "$restore accepted a failed apply"; fi
    grep -Fq 'exit 7' "$work/out" && grep -Fq 'Configuration changed while preparing apply.' "$work/out" ||
        fail "$restore lost the exit code or the reason"
    if grep -Fq fixture-credential "$work/out"; then fail "$restore printed a password"; fi
done
os_redact_addr() { return 1; }
reset
if approval_restore_pending 2>"$work/out"; then fail 'an unredactable failed apply was accepted'; fi
grep -Fq 'withheld' "$work/out" || fail 'a failed redaction was not reported'
if grep -Fq fixture-credential "$work/out"; then fail 'a failed redaction printed the output'; fi
echo 'selftest-harness-lock: PASS'
