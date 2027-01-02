# shellcheck shell=bash
# shellcheck source=/dev/null
source "${BASH_SOURCE[0]%/*}/redact-addr.sh"
OS_LOCK_BUSY='the guest mutation lock stayed busy, so nothing was run'
OS_LOCKED_REASON=""

_os_bounded_tail() { { echo && "$@"; } | tail -c 65536 | sed 1d; }

_os_redact_step() (
    set -o pipefail
    local text value
    text=$(cat)
    for value in "${ip:-}" "${PITHEAD_OS_MONERO_NODE_HOST:-}" "${PITHEAD_OS_TARI_NODE_HOST:-}" \
        "${PITHEAD_OS_MONERO_NODE_USERNAME:-}" "${PITHEAD_OS_MONERO_NODE_PASSWORD:-}"; do
        [ -z "$value" ] || text=${text//"$value"/[redacted]}
    done
    printf '%s\n' "$text" | os_redact_addr | os_redact_net | sed -E \
        -e 's/(\(?[A-Z][A-Z0-9_]+\)?:) .* → .*/\1 [redacted change]/' \
        -e 's/: .* → .*/: [redacted change]/' \
        -e 's/[^ ]+ → [^ ]+/[redacted change]/g'
)

_ssh_locked() {
    local out rc=0 shown seconds="${OS_LOCK_WAIT:-300}"
    OS_LOCKED_REASON=""
    if ! [[ $seconds =~ ^[1-9][0-9]{0,2}$ ]] || [ "$seconds" -gt 300 ]; then
        OS_LOCKED_REASON='OS_LOCK_WAIT must be a whole number of seconds from 1 to 300'
        printf '  %s\n' "$OS_LOCKED_REASON" >&2
        return 64
    fi
    for _ in 1 2; do
        rc=0
        out=$(
            set -o pipefail
            _os_bounded_tail _ssh "exec 2>&1
cd /data/pithead && exec 9>>.pithead.lock || exit 1
flock -w $seconds 9 || { echo '$OS_LOCK_BUSY'; exit 75; }
export PITHEAD_LOCK_HELD=\$\$
$1"
        ) || rc=$?
        [ "$rc" -eq 75 ] && [ "$out" = "$OS_LOCK_BUSY" ] || break
    done
    [ "$rc" -ne 0 ] || return 0
    shown=$(
        set -o pipefail
        {
            printf '%s\n' "$out"
            [ ! -s "${SSH_ERR:-}" ] || _os_bounded_tail cat -- "$SSH_ERR"
        } | _os_redact_step | tail -n 60
    ) || shown='(redaction failed; output withheld)'
    printf '  guest step under the mutation lock failed (exit %s); last lines:\n%s\n' "$rc" "$(printf '%s\n' "$shown" | sed 's/^/     | /')" >&2
    OS_LOCKED_REASON="exit $rc: $(printf '%s\n' "$shown" | sed '/^[[:space:]]*$/d' | tail -n 5 | tr -d '\r' | tr '\n' ' ' | tail -c 600)"
    return "$rc"
}

_control_runner_ready() {
    # shellcheck disable=SC2034
    local deadline=$(($(date +%s) + ${1:-120})) SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}"
    OS_LOCKED_REASON=""
    # shellcheck disable=SC2016
    until _ssh 'systemctl is-active --quiet pithead-control.path && [ "$(systemctl show -p ActiveState --value pithead-control.service)" = inactive ]'; do
        if [ "$(date +%s)" -ge "$deadline" ]; then
            # shellcheck disable=SC2034
            OS_LOCKED_REASON='the control runner never became ready, so nothing was run'
            return 1
        fi
        sleep 3
    done
}
