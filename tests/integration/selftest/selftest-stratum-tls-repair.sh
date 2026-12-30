#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
# shellcheck disable=SC2034
INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-stratum-tls-repair.sh
source "$HERE/../lib/run-stratum-tls-repair.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
bad=0
expect() {
    if [ "$2" = "$3" ]; then printf '    ✓ %s\n' "$1"; else
        printf '    ✗ %s: expected [%s], got [%s]\n' "$1" "$2" "$3"
        bad=1
    fi
}

mkdir -p "$T/bin"
cat >"$T/bin/sudo" <<'EOF'
#!/usr/bin/env bash
[ "$1" != -n ] || shift
[ "${SUDO_WORKS:-1}" = 1 ] || exit 1
exec "${@//closed/root}"
EOF
cat >"$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
[ "$1" != exec ] || cat "$BOX/running-tls"
EOF
cat >"$T/bin/openssl" <<'EOF'
#!/usr/bin/env bash
[ "$1" != s_client ] || echo "${BOUNDED:-unbounded}" >>"$BOX/handshakes"
exit 1
EOF
cat >"$T/bin/timeout" <<'EOF'
#!/usr/bin/env bash
shift
BOUNDED=bounded exec "$@"
EOF
cat >"$T/bin/rm" <<'EOF'
#!/usr/bin/env bash
[ "${RM_WORKS:-1}" = 1 ] || exit 1
exec /bin/rm "$@"
EOF
chmod +x "$T/bin/"*
PATH="$T/bin:$PATH"

fails="" passes="" skips=0
it_pass() { passes="$passes|$1"; }
it_fail() { fails="$fails|$1"; }
it_skip_phase() { skips=$((skips + 1)); }
it_log() { :; }
it_step() { :; }
wait_status_ok() { :; }
_tls_repair_wait() { rx "$1" >/dev/null 2>&1; }
service_state() { echo "running healthy"; }
svc_state_of() { echo "${1%% *}"; }
env_on_box() { [ "$1" = PROXY_TLS_DIR ] && echo "$TLS_DIR"; }
push_config() { printf '%s\n' "$1" >"$BOX/config.json"; }
pithead() {
    [ "$1" = apply ] || return 0
    applies=$((applies + 1))
    [ "$applies" != "${FAIL_APPLY:-0}" ] || return 1
    jq -r '.p2pool.stratum_tls // false' "$BOX/config.json" >"$BOX/running-tls"
    [ "$(cat "$BOX/running-tls")" != true ] || touch "$TLS_DIR/cert.pem" "$TLS_DIR/key.pem"
}
run_phase() {
    export BOX="$T/$1"
    TLS_DIR="${2:+$BOX/$2}" OUT_DIR="$BOX/out" fails="" passes="" skips=0 applies=0
    mkdir -p "$BOX/out" "$BOX/tls" "$BOX/root/tls"
    # shellcheck disable=SC2034
    IT_MODE=local IT_REMOTE_DIR="$BOX" BASELINE_CONFIG='{"p2pool":{}}'
    [ -z "${3:-}" ] || touch "$BOX/$3"
    run_stratum_tls_repair >/dev/null 2>&1
}
restored="baseline restored: stratum TLS off and no key pair left (#261)"
unanswered="|the box answers whether it holds a stratum key pair (#261)"

echo "== stratum TLS repair phase guard and restore =="
for f in cert.pem key.pem; do
    run_phase "present-$f" tls "tls/$f"
    expect "$f present: the phase is skipped" "1 0 " "$skips $applies $fails"
    expect "$f present: the file is kept" yes "$([ -e "$BOX/tls/$f" ] && echo yes || echo no)"
done
run_phase root-only closed/tls root/tls/key.pem
expect "a pair only root can see: the phase is skipped" "1 0 " "$skips $applies $fails"
SUDO_WORKS=0 run_phase unreadable closed/tls root/tls/key.pem
expect "a folder nobody can read: the phase fails before any apply" "0 0 $unanswered" "$skips $applies $fails"
eval "real_$(declare -f rx)"
rx() { return 255; }
run_phase unreachable tls tls/key.pem
expect "a failed read: the phase fails before any apply" "0 0 $unanswered" "$skips $applies $fails"
expect "a failed read: the pair is kept" yes "$([ -e "$BOX/tls/key.pem" ] && echo yes || echo no)"
eval "$(declare -f real_rx | sed '1s/real_rx/rx/')"

run_phase no-dir ""
expect "an empty folder setting: the phase fails before any apply" "0 0 $unanswered" "$skips $applies $fails"

run_phase restored tls
expect "no pair: the phase applies three times" 3 "$applies"
expect "no pair: the restore row passes" yes "$([[ "$passes|" == *"|$restored|"* ]] && echo yes || echo no)"
expect "no pair: the created pair is gone" "" "$(ls "$BOX/tls")"
expect "every handshake probe has a time limit" bounded "$(sort -u "$BOX/handshakes")"
FAIL_APPLY=3 run_phase restore-failed tls
expect "a failed restore apply: the restore row fails" yes "$([[ "$fails|" == *"|$restored|"* ]] && echo yes || echo no)"
RM_WORKS=0 run_phase pair-left tls
expect "a pair that cannot be removed: the restore row fails" yes "$([[ "$fails|" == *"|$restored|"* ]] && echo yes || echo no)"

printf '\n%s: %d bad\n' "$([ "$bad" -eq 0 ] && echo PASS || echo FAIL)" "$bad"
[ "$bad" -eq 0 ]
