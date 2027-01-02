# shellcheck shell=bash
# shellcheck source=/dev/null
source "${BASH_SOURCE[0]%/*}/redact-addr.sh"
_ssh_locked() {
    local out rc=0 shown
    out=$(_ssh "exec 2>&1
cd /data/pithead && exec 9>>.pithead.lock || exit 1
flock -w ${OS_LOCK_WAIT:-300} 9 || { echo 'the guest mutation lock stayed busy, so nothing was run'; exit 75; }
export PITHEAD_LOCK_HELD=\$\$
$1") || rc=$?
    [ "$rc" -ne 0 ] || return 0
    shown=$({
        printf '%s\n' "$out"
        [ ! -s "${SSH_ERR:-}" ] || cat -- "$SSH_ERR"
    } | os_redact_addr) || shown='(redaction failed; output withheld)'
    printf '  guest step under the mutation lock failed (exit %s); last lines:\n%s\n' "$rc" "$(printf '%s\n' "$shown" | tail -n 60 | sed 's/^/     | /')" >&2
    return "$rc"
}
