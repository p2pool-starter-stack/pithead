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
addr=$(printf '4%.0s' {1..94})
cred=synthetic-pw-7f3a
endpoint=192.0.2.77
export addr cred endpoint
guest_out() { printf 'wallet %s\nMONERO_NODE_PASSWORD=%s\n%s\n' "$addr" "$cred" "$1"; }
curl() {
    printf 'curl: (7) Failed to connect to %s port 443 after 1 ms: Connection refused\n' "$endpoint" >&2
    printf '000'
    return 7
}
run_diag() { (
    eval "$1"
    # shellcheck disable=SC2034
    ip=$endpoint
    _ssh() { guest_out caddy-tail-marker; }
    _wedged_dashboard_diag 2>&1
); }
out=$(run_diag "$diag_def")
case "$out" in *"$endpoint"*) fail "the refused host curl printed the guest endpoint" ;; esac
case "$out" in *"$addr"* | *"$cred"*) fail "the dashboard diagnostics printed a secret" ;; esac
case "$out" in *'dashboard diag: host http 000 (curl exit 7)'*) ;; *) fail "the refused host curl lost its status: $out" ;; esac
case "$out" in *'dashboard diag: '*'caddy-tail-marker'*) ;; *) fail "the dashboard and caddy tails were dropped" ;; esac
case "$out" in *'[redacted-address]'*) ;; *) fail "the dashboard diagnostics were not redacted" ;; esac
mutant=$(run_diag "${diag_def//| os_redact_addr/}")
case "$mutant" in *"$addr"*) ;; *) fail "the fixture does not detect a missing diagnostics filter" ;; esac
info() { :; }
run_plant() { (
    set +o pipefail
    eval "$1"
    plant_rc=$2
    _ssh() {
        cat >/dev/null
        guest_out wedge-plant-tail-marker
        return "$plant_rc"
    }
    _wedged_tor_plant
); }
rc=0
plant_out=$(run_plant "$plant_def" 1) || rc=$?
[ "$rc" -eq 1 ] || fail "a failed plant returned $rc, not 1"
case "$plant_out" in *"$addr"* | *"$cred"*) fail "the plant output printed a secret" ;; esac
case "$plant_out" in *wedge-plant-tail-marker*) ;; *) fail "the plant tail was dropped" ;; esac
run_plant "$plant_def" 0 >/dev/null || fail "a planted wedge did not return 0"
mutant=$(run_plant "${plant_def//| os_redact_addr/}" 1) || true
case "$mutant" in *"$addr"*) ;; *) fail "the fixture does not detect a missing plant filter" ;; esac
echo "selftest-wedged-tor-diag: PASS"
