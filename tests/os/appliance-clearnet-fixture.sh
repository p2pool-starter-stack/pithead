# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"
CLEARNET_FIXTURE_DIAG=""

_control_apply_idle() {
    local deadline=$(($(date +%s) + ${1:-60})) SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}"
    while :; do
        _ssh 'systemctl is-active --quiet pithead-control.path && [ "$(systemctl is-active pithead-control.service)" != activating ] && flock -n /data/pithead/.pithead.lock true' && return 0
        [ "$(date +%s)" -lt "$deadline" ] || break
        sleep 3
    done
    CLEARNET_FIXTURE_DIAG="${CLEARNET_FIXTURE_DIAG:+$CLEARNET_FIXTURE_DIAG$'\n'}the control runner or the mutation lock stayed busy or unreachable for the whole wait"
    return 1
}

_clearnet_apply_once() {
    local raw rc=0 here
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    raw=$(mktemp)
    _ssh 'set -euo pipefail
cd /data/pithead
jq ".p2pool.clearnet = true" config.json >config.json.os2333-clearnet
chmod 600 config.json.os2333-clearnet
mv config.json.os2333-clearnet config.json
./pithead apply -y
jq -e ".p2pool.clearnet == true" config.json >/dev/null' >"$raw" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
        [ ! -s "${SSH_ERR:-}" ] || cat -- "$SSH_ERR" >>"$raw"
        os_redact_addr <"$raw" >"$raw.redacted" || echo "the apply output could not be redacted, so it is withheld" >"$raw.redacted"
        CLEARNET_FIXTURE_DIAG="${CLEARNET_FIXTURE_DIAG:+$CLEARNET_FIXTURE_DIAG$'\n'}clearnet apply exit=$rc$'\n'$(bash "$here/../../scripts/sanitize-test-log.sh" --lines 12 --width 240 "$raw.redacted")"
    fi
    rm -f "$raw" "$raw.redacted"
    return "$rc"
}

reserved_node_clearnet_fixture() {
    CLEARNET_FIXTURE_DIAG=""
    for _ in 1 2; do
        _control_requests_drained && _control_apply_idle || return 1
        _clearnet_apply_once && return 0
    done
    return 1
}

_clearnet_fixture_self_test() (
    local idle_probes=0 now=0 f=0 count
    count=$(mktemp)
    trap 'rm -f "$count"' RETURN
    date() { echo "$now"; }
    sleep() { now=$((now + 3)); }
    _ssh() {
        idle_probes=$((idle_probes + 1))
        [ "$idle_probes" -gt "$busy_probes" ]
    }
    busy_probes=2
    _control_apply_idle 60 || f=$((f + 1))
    busy_probes=999 idle_probes=0 now=0
    _control_apply_idle 9 && f=$((f + 1))
    _control_requests_drained() { return 0; }
    _control_apply_idle() { return 0; }
    _ssh() {
        echo >>"$count"
        [ "$(wc -l <"$count")" -gt "$fail_calls" ] && return 0
        printf 'noise\n[ERROR] failed to apply the config: conflict for 4%s\n' "$(printf '%94s' '' | tr ' ' A)"
        return 1
    }
    fail_calls=1
    reserved_node_clearnet_fixture || f=$((f + 1))
    [ "$(wc -l <"$count")" -eq 2 ] || f=$((f + 1))
    fail_calls=5
    : >"$count"
    reserved_node_clearnet_fixture && f=$((f + 1))
    [ "$(wc -l <"$count")" -eq 2 ] || f=$((f + 1))
    case "$CLEARNET_FIXTURE_DIAG" in *'exit=1'*'failed to apply'*) ;; *) f=$((f + 1)) ;; esac
    [ "$(printf '%s\n' "$CLEARNET_FIXTURE_DIAG" | grep -c 'exit=1')" -eq 2 ] || f=$((f + 1))
    case "$CLEARNET_FIXTURE_DIAG" in *'[redacted-address]'*) ;; *) f=$((f + 1)) ;; esac
    case "$CLEARNET_FIXTURE_DIAG" in *4AAAAAAAAAA*) f=$((f + 1)) ;; esac
    fail_calls=5
    : >"$count"
    _control_apply_idle() { [ "$(wc -l <"$count")" -eq 0 ]; }
    reserved_node_clearnet_fixture && f=$((f + 1))
    case "$CLEARNET_FIXTURE_DIAG" in *'exit=1'*) ;; *) f=$((f + 1)) ;; esac
    [ "$f" -eq 0 ]
)
