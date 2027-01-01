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
    local dir rc=0 here nl=$'\n'
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    dir=$(mktemp -d "${TMPDIR:-/tmp}/clearnet-apply.XXXXXX") || return 1
    _ssh 'set -euo pipefail
cd /data/pithead
flock -w 120 .pithead.lock sh -c "jq .p2pool.clearnet=true config.json >config.json.os2333-clearnet && chmod 600 config.json.os2333-clearnet && mv -f config.json.os2333-clearnet config.json"
./pithead apply -y
jq -e ".p2pool.clearnet == true" config.json >/dev/null' >"$dir/raw" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
        [ ! -s "${SSH_ERR:-}" ] || cat -- "$SSH_ERR" >>"$dir/raw"
        sed -E "/^Warning: Permanently added /d; s/([0-9]{1,3}\.){3}[0-9]{1,3}/[redacted-ip]/g; s/(dashboard hostname )'[^']*'/\1'[redacted-host]'/; s/^([^:=]*(TOKEN|PASSWORD|SECRET|KEY)[A-Z0-9_]*)(: |=).*/\1\3[redacted-secret]/; s/^([^:(]*).*→.*/\1: [redacted-change]/" "$dir/raw" | os_redact_addr >"$dir/redacted" || echo "the apply output could not be redacted, so it is withheld" >"$dir/redacted"
        CLEARNET_FIXTURE_DIAG="${CLEARNET_FIXTURE_DIAG:+$CLEARNET_FIXTURE_DIAG$nl}clearnet apply exit=$rc$nl$(bash "$here/../../scripts/sanitize-test-log.sh" --lines 12 --width 240 "$dir/redacted")"
    fi
    rm -rf "$dir"
    return "$rc"
}

reserved_node_clearnet_fixture() {
    CLEARNET_FIXTURE_DIAG=""
    for _ in 1 2; do
        _control_requests_drained && _control_apply_idle || return 1
        _clearnet_apply_once && {
            CLEARNET_FIXTURE_DIAG=""
            return 0
        }
    done
    return 1
}

_clearnet_apply_self_test() (
    local idle_probes=0 now=0 f=0 count
    TMPDIR=$(mktemp -d) && export TMPDIR || return 1
    SSH_ERR="$TMPDIR/ssh.err"
    count=$(mktemp)
    date() { echo "$now"; }
    sleep() { now=$((now + 3)); }
    _ssh() {
        case "$1" in *'pithead-control.path'*'pithead-control.service'*'flock -n /data/pithead/.pithead.lock true'*) ;; *) return 1 ;; esac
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
        printf "Warning: Permanently added '192.0.2.7' (ED25519) to the list of known hosts.\nstderr cause at 192.0.2.9:18081\n" >"$SSH_ERR"
        return 7
    }
    fail_calls=1
    reserved_node_clearnet_fixture || f=$((f + 1))
    [ "$(wc -l <"$count")" -eq 2 ] || f=$((f + 1))
    [ -z "$CLEARNET_FIXTURE_DIAG" ] || f=$((f + 1))
    fail_calls=5
    : >"$count"
    reserved_node_clearnet_fixture && f=$((f + 1))
    [ "$(wc -l <"$count")" -eq 2 ] || f=$((f + 1))
    case "$CLEARNET_FIXTURE_DIAG" in *'exit=7'*'failed to apply'*) ;; *) f=$((f + 1)) ;; esac
    [ "$(printf '%s\n' "$CLEARNET_FIXTURE_DIAG" | grep -cx 'clearnet apply exit=7')" -eq 2 ] || f=$((f + 1))
    case "$CLEARNET_FIXTURE_DIAG" in *'[redacted-address]'*) ;; *) f=$((f + 1)) ;; esac
    case "$CLEARNET_FIXTURE_DIAG" in *4AAAAAAAAAA*) f=$((f + 1)) ;; esac
    case "$CLEARNET_FIXTURE_DIAG" in *'stderr cause at [redacted-ip]:18081'*) ;; *) f=$((f + 1)) ;; esac
    case "$CLEARNET_FIXTURE_DIAG" in *192.0.2.* | *'Permanently added'*) f=$((f + 1)) ;; esac
    fail_calls=5
    : >"$count"
    _control_apply_idle() { [ "$(wc -l <"$count")" -eq 0 ]; }
    reserved_node_clearnet_fixture && f=$((f + 1))
    case "$CLEARNET_FIXTURE_DIAG" in *'exit=7'*) ;; *) f=$((f + 1)) ;; esac
    [ "$(wc -l <"$count")" -eq 1 ] || f=$((f + 1))
    : >"$count"
    _control_apply_idle() { return 0; }
    os_redact_addr() { return 1; }
    reserved_node_clearnet_fixture && f=$((f + 1))
    case "$CLEARNET_FIXTURE_DIAG" in *'exit=7'*'withheld'*) ;; *) f=$((f + 1)) ;; esac
    case "$CLEARNET_FIXTURE_DIAG" in *'failed to apply'* | *'stderr cause'*) f=$((f + 1)) ;; esac
    rm -f "$count" "$SSH_ERR"
    [ -z "$(ls -A "$TMPDIR")" ] || f=$((f + 1))
    rmdir "$TMPDIR"
    [ "$f" -eq 0 ]
)

_clearnet_fixture_self_test() {
    local f=0
    _clearnet_apply_self_test || f=$((f + 1))
    _clearnet_diag_self_test || f=$((f + 1))
    _clearnet_edit_lock_self_test || f=$((f + 1))
    [ "$f" -eq 0 ]
}

_clearnet_diag_self_test() (
    local f=0 here canary=synthetic-credential-value
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    describe_notification_change() { return 1; }
    describe_exposure_change() { return 1; }
    # shellcheck source=lib/pithead/39-describe-change.sh
    source "$here/../../lib/pithead/39-describe-change.sh"
    _ssh() {
        printf '  • %s\n' "$(describe_change PROXY_AUTH_TOKEN "old$canary" "new$canary" | cut -f2-)"
        printf '  • %s\n' "$(describe_change XMRIG_API_AUTH "old$canary" "new$canary" | cut -f2-)"
        printf '  • %s\n' "$(describe_change HOST_IP old.example.test new.example.test | cut -f2-)"
        printf 'WALLET_RPC_PASSWORD=%s\nWALLET_RPC_PASSWORD: %s\n' "$canary" "$canary"
        printf "Using dashboard hostname 'dash.example.test' from /etc/config.json.\n"
        return 7
    }
    _clearnet_apply_once
    case "$CLEARNET_FIXTURE_DIAG" in *"$canary"*) f=$((f + 1)) ;; esac
    case "$CLEARNET_FIXTURE_DIAG" in *example.test*) f=$((f + 1)) ;; esac
    case "$CLEARNET_FIXTURE_DIAG" in *'exit=7'*'Proxy control API token'*'Worker API auth'*WALLET_RPC_PASSWORD*) ;; *) f=$((f + 1)) ;; esac
    [ "$f" -eq 0 ]
)

_clearnet_edit_lock_self_test() (
    local f=0 root real_mv bin
    root=$(mktemp -d) bin=$(mktemp -d) real_mv=$(command -v mv)
    printf '{"p2pool":{"clearnet":false},"other":1}' >"$root/config.json"
    printf '#!/bin/sh\nexit 0\n' >"$root/pithead"
    chmod +x "$root/pithead"
    printf '#!/bin/sh\nsleep 2\nexec %s "$@"\n' "$real_mv" >"$bin/mv"
    chmod +x "$bin/mv"
    _ssh() { PATH="$bin:$PATH" bash -c "${1//\/data\/pithead/$root}"; }
    (
        cd "$root" && flock .pithead.lock sh -c 'sleep 1 && jq ".other = 2" config.json >other.tmp && '"$real_mv"' other.tmp config.json'
    ) &
    until ! flock -n "$root/.pithead.lock" true; do sleep 0.1; done
    _clearnet_apply_once || f=$((f + 1))
    wait
    [ "$(jq -c '[.p2pool.clearnet, .other]' "$root/config.json")" = '[true,2]' ] || f=$((f + 1))
    rm -f "$bin/mv" "$root"/config.json "$root"/pithead "$root"/.pithead.lock
    rmdir "$root" "$bin"
    [ "$f" -eq 0 ]
)
