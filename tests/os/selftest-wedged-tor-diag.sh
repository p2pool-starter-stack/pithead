#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
PHASE="$HERE/phases/update-wedged-tor-legs.sh"
# shellcheck source=tests/os/lib/redact-addr.sh
source "$HERE/lib/redact-addr.sh"
fail() {
    echo "selftest-wedged-tor-diag: $1" >&2
    exit 1
}
diag_def=$(sed -n '/^_wedged_dashboard_diag() {$/,/^}$/p' "$PHASE")
plant_def=$(sed -n '/^_wedged_tor_plant() {$/,/^}$/p' "$PHASE")
[ -n "$diag_def" ] && [ -n "$plant_def" ] || fail "the wedge diagnostics functions are missing"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
addr=$(printf '4%.0s' {1..94})
cred=synthetic-pw-7f3a
endpoint=192.0.2.77
TOR_HEALTH=healthy
export addr cred endpoint work TOR_HEALTH
guest_cd() { builtin cd "$work/pithead"; }
docker() {
    case "$1 ${2:-}" in
    'ps -a') echo 'dashboard Up 2 minutes' ;;
    'logs --tail') printf '%s-tail-marker wallet %s MONERO_NODE_PASSWORD=%s\n' "${*: -1}" "$addr" "$cred" ;;
    'compose ps') echo tor ;;
    'inspect --format') echo "$TOR_HEALTH" ;;
    esac
    return 0
}
curl() {
    case "$*" in
    *localhost*) printf 'marker http 200\n' ;;
    *)
        printf 'curl: (7) Failed to connect to %s port 443 after 1 ms: Connection refused\n' "$endpoint" >&2
        printf '000'
        return 7
        ;;
    esac
}
sleep() { :; }
export -f guest_cd docker curl sleep
guest() { bash -c "cd() { guest_cd; }; $1"; }
reset_guest() {
    rm -rf "$work/pithead" "$work/tor"
    mkdir -p "$work/pithead" "$work/tor"
    printf 'TOR_DATA_DIR=%s\n' "$work/tor" >"$work/pithead/.env"
    printf 'CircuitBuildTimeBin 1 1\nGuard x\n' >"$work/tor/state"
}
info() { :; }
run_diag() { (
    eval "$1"
    # shellcheck disable=SC2034
    ip=$endpoint
    _ssh() { guest "$1"; }
    reset_guest
    _wedged_dashboard_diag 2>&1
); }
out=$(run_diag "$diag_def")
case "$out" in *"$endpoint"*) fail "the refused host curl printed the guest endpoint" ;; esac
case "$out" in *"$addr"* | *"$cred"*) fail "the dashboard diagnostics printed a secret: $out" ;; esac
case "$out" in *'dashboard diag: host http 000 (curl exit 7)'*) ;; *) fail "the refused host curl lost its status: $out" ;; esac
case "$out" in *'dashboard diag: marker http 200'*) ;; *) fail "the guest marker status was dropped" ;; esac
for want in dashboard-tail-marker caddy-tail-marker; do
    case "$out" in *"dashboard diag: $want"*) ;; *) fail "the $want tail was dropped: $out" ;; esac
done
case "$(run_diag "${diag_def//| os_redact_addr/}")" in *"$addr"*) ;; *) fail "the fixture does not detect a missing diagnostics filter" ;; esac
run_plant() { (
    set +o pipefail
    eval "$1"
    _ssh() {
        local script
        script=$(cat)
        guest "$script"
    }
    reset_guest
    _wedged_tor_plant 2>&1
); }
rc=0
plant_out=$(TOR_HEALTH=healthy run_plant "$plant_def") || rc=$?
[ "$rc" -eq 1 ] || fail "a plant that never wedged tor returned $rc, not 1: $plant_out"
case "$plant_out" in *"$addr"* | *"$cred"*) fail "the plant output printed a secret" ;; esac
case "$plant_out" in *'wedge plant: tor health after 25 min: healthy'*) ;; *) fail "the plant lost its health line: $plant_out" ;; esac
case "$plant_out" in *'wedge plant: tor: tor-tail-marker'*) ;; *) fail "the plant tor tail was dropped: $plant_out" ;; esac
TOR_HEALTH=unhealthy run_plant "$plant_def" >/dev/null || fail "a planted wedge did not return 0"
mutant=$(TOR_HEALTH=healthy run_plant "${plant_def//| os_redact_addr/}") || true
case "$mutant" in *"$addr"*) ;; *) fail "the fixture does not detect a missing plant filter" ;; esac
echo "selftest-wedged-tor-diag: PASS"
