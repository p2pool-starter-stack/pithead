#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() {
    echo "selftest-coordinator-settled: $1" >&2
    cat "$work/trace" >&2
    exit 1
}

# shellcheck disable=SC2034
OS_RUN_SUITE=1 SERIAL="$work/serial" SSH_ERR="$work/ssh-err" ip=192.0.2.1
# shellcheck source=tests/os/phases/stack.sh
source "$here/phases/stack.sh"
# shellcheck source=tests/os/provisioning-settled.sh
source "$here/provisioning-settled.sh"
printf 'pit-ABC123\n' >"$SERIAL"
ok() { printf 'ok:%s\n' "$*" >>"$work/trace"; }
bad() { printf 'bad:%s\n' "$*" >>"$work/trace"; }
info() { :; }

(
    export PROVISIONING_POLL_S=0
    sleep() { :; }
    _vm_boot_disk() { :; }
    _wait_ssh() { :; }
    _wait_setup_page() { :; }
    wizard_state_poll() { WIZ_STATE='{}'; }
    stack_browser_config() { printf '{}'; }
    curl() {
        case "$*" in
        *'/auth'*)
            while [ "$1" != -c ]; do shift; done
            printf 'wizard_session\n' >"$2"
            ;;
        *'/api/handoff'*) printf '{"password":"fixture"}' ;;
        *'/submit'*) printf 200 ;;
        esac
        case "$*" in *'/api/state'*) printf '{}' ;; esac
    }
    _ssh() {
        case "$*" in *ActiveState* | *error.txt*)
            [ "${SSH_TIMEOUT:-5400}" -le 20 ] || echo "unbounded:${SSH_TIMEOUT:-5400}" >>"$work/trace"
            ;;
        esac
        case "$*" in
        *'podman ps'*) printf 'dashboard\ncaddy\np2pool\n' ;;
        *ActiveState*)
            echo probe >>"$work/trace"
            local first=activating
            case "$scenario" in
            finishes) [ "$(grep -c '^probe$' "$work/trace")" -lt 2 ] || first=inactive ;;
            failed) first=failed ;;
            dropped)
                [ "$(grep -c '^probe$' "$work/trace")" -eq 1 ] || return 255
                first=failed
                ;;
            esac
            printf '%s\ninactive\nyes\nno\n' "$first"
            ;;
        esac
    }
    date() {
        local now
        now=$(cat "$work/clock")
        if [ "$scenario" = finishes ]; then now=$((now + 60)); else now=$((now + 600)); fi
        echo "$now" | tee "$work/clock"
    }
    for scenario in finishes failed dropped stuck; do
        : >"$work/trace"
        echo 0 >"$work/clock"
        rc=0
        _provision_remote_node_coordinator img node 1 2 user pass '' 0 || rc=$?
        if [ "$scenario" = finishes ]; then
            [ "$rc" -eq 0 ] || fail "$scenario: refused a finished provisioning"
            awk '/^probe$/ { n++ } /^ok:coordinator: provisioning finished/ { seen = n >= 2 } END { exit !seen }' \
                "$work/trace" || fail "$scenario: did not wait for provisioning to finish"
        else
            [ "$rc" -eq 1 ] || fail "$scenario: returned $rc, not 1"
            grep -q '^bad:coordinator: provisioning never finished, or its setup failed' "$work/trace" ||
                fail "$scenario: no row says what happened"
        fi
        ! grep '^unbounded:' "$work/trace" || fail "$scenario: a stalled probe could outlive the wait"
    done
)

mkdir "$work/bin" "$work/guest" "$work/tmp"
cat >"$work/bin/podman" <<'SH'
#!/usr/bin/env bash
if [ -n "${FAIL_AT:-}" ] && [[ "$*" == *"$FAIL_AT"* ]]; then
    echo 'fixture: permission denied' >&2
    exit 125
fi
case "$*" in
'rm -f caddy') for dir in "$TMPDIR"/*/; do mkdir -p "$dir/up"; done ;;
*RestartCount*) echo x >>restarts && wc -l <restarts ;;
*ImageName*) echo fixture-image ;;
*State.Status*) echo running ;;
'inspect caddy') echo '[{"Config":{"Labels":{}}}]' ;;
esac
SH
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' >"$work/bin/timeout"
cat >"$work/guest/pithead" <<'SH'
#!/usr/bin/env bash
case "${0##*/} $1" in
'pithead status') echo 'caddy restarting' && exit 1 ;;
'pithead doctor') echo 'caddy is restarting or restarted during the health check' && exit 1 ;;
'pithead up')
    echo x >>ups
    printf 'PASSWORD=fixture-secret\nregistry.example:5000/pithead-tor and 192.0.2.0/24\nfixture: up was refused\n' >&2
    exit 1
    ;;
esac
SH
chmod +x "$work/bin/podman" "$work/bin/timeout" "$work/guest/pithead"
sed "s|^cd /data/pithead\$|cd '$work/guest'|" "$here/container-restart-leg.sh" >"$work/container-restart-leg.sh"
grep -Fq "cd '$work/guest'" "$work/container-restart-leg.sh" || fail 'the leg fixture did not leave /data/pithead'
: >"$work/trace"
_ssh() { TMPDIR="$work/tmp" PATH="$work/bin:$PATH" bash -c "$1" 2>"$SSH_ERR"; }
rc=0
SCRIPT_DIR="$work" _stack_container_restart_leg >"$work/out" || rc=$?
cat "$work/out" >>"$work/trace"
[ "$rc" -eq 1 ] || fail "leg: returned $rc, not 1"
grep -Fq 'restart detection leg: restoring caddy failed' "$work/out" || fail 'leg: the row does not name the failed step'
grep -Fq 'fixture: up was refused' "$work/out" || fail 'leg: the row does not say why up failed'
! grep -Eq 'fixture-secret|registry\.example|192\.0\.2\.' "$work/out" || fail 'leg: the row printed an unredacted value'
[ "$(wc -l <"$work/guest/ups")" -eq 2 ] || fail 'leg: restoring caddy was not attempted twice'

for step in 'inspect -f {{.ImageName}}' 'run -d'; do
    rc=0
    FAIL_AT="$step" SCRIPT_DIR="$work" _stack_container_restart_leg >"$work/out" || rc=$?
    [ "$rc" -ne 0 ] || fail "leg: passed although podman $step failed"
    grep -F 'failed step:' "$work/out" | grep -Fq "podman ${step%% *}" || {
        cat "$work/out" >>"$work/trace"
        fail "leg: the row does not name podman ${step%% *}"
    }
done
echo 'selftest-coordinator-settled: PASS'
