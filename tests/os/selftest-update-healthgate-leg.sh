#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE/../.."
# shellcheck disable=SC2034
OS_RUN_SUITE=1
# shellcheck source=tests/os/phases/update-healthgate-leg.sh
source "$HERE/phases/update-healthgate-leg.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
export TMPDIR="$scratch"
SERIAL="$scratch/serial"
LEG4_PITHEAD_BOOT_PROVED=1
: >"$SERIAL"
info() { :; }
ok() { printf 'ok %s\n' "$*" >>"$scratch/rows"; }
bad() { printf 'bad %s\n' "$*" >>"$scratch/rows"; }
date() { printf '%s' "$SECONDS"; }
sleep() { SECONDS=$((SECONDS + ${1%.*})); }
_build_bundle() {
    printf 'v3fault' >"$scratch/bundle"
    printf '%s' "$scratch/bundle"
}
_serve_update_dir() {
    tail -f /dev/null >/dev/null &
    printf '%s' "$!"
}
ip() { :; }
aged_version() { printf '0.0.1'; }
_os_step() {
    case "$1" in
    *check*) printf '{"status":"checked"}' ;;
    *download*) printf '{"status":"downloaded"}' ;;
    *verify*) printf '{"status":"verified"}' ;;
    *install*) printf '%s' "$install_reply" ;;
    esac
}
_boot_id() { printf 'boot'; }
_wait_new_boot() { :; }
_ssh() {
    [ "$1" = cat ] || return 0
    if [ -s "$scratch/marker-read" ]; then printf '%s' "$later_marker"; else printf '%s' "$first_marker"; fi
    printf 'read\n' >>"$scratch/marker-read"
}
red_row() {
    : >"$scratch/rows"
    : >"$scratch/marker-read"
    _update_healthgate_leg_body || true
    row=$(grep -A99 '^bad ' "$scratch/rows") || fail "$1: no red row"
    [[ $row == *"$2"* ]] || fail "$1: the wrong row was red: $(printf '%q' "$row")"
    ! LC_ALL=C grep -E $'planted|pool\\.example|192\\.0\\.2\\.|4{85}|[^ -~]' <<<"${row//—/-}" >/dev/null ||
        fail "$1: raw guest text reached the row: $(printf '%q' "$row")"
    [ "$(wc -l <<<"$row")" = 1 ] || fail "$1: guest text added a line: $(printf '%q' "$row")"
    printf 'PASS: %s prints no raw guest text\n' "$1"
}
wallet=$(printf '4%.0s' {1..95})
login='http://op:planted@pool.example.net:8931/x'
installed='{"status":"installed"}'
first_marker=v3fault later_marker=v2
for install_reply in "{\"status\":\"failed\",\"error\":\"$login\"}" \
    '{"status":"failed","error":"dial 192.0.2.10:8931 for pool.example.net/x"}' \
    "{\"status\":\"failed\",\"error\":\"payout $wallet\"}" \
    $'{"status":"failed"}\r\033[31m\nforged row'; do
    red_row 'a hostile install reply' 'could not check, download, verify and install'
done
install_reply=$installed
for hostile in "$login" "$login/v3" 192.0.2.10 $'v3fault\r\033[31mplanted' $'v3fault\nplanted'; do
    first_marker=$hostile later_marker=v2
    red_row 'a hostile marker after the fault boot' "got 'none or unrecognised'"
    first_marker=v3fault later_marker=$hostile
    red_row 'a hostile marker at the fallback deadline' "got 'none or unrecognised'"
done
first_marker=v3fault later_marker=v3fault
red_row 'a guest that stays on the fault slot' "got 'v3fault'"
