#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$HERE/../lib.sh"

REPO="$(cd -P "$HERE/../../.." && pwd -P)"

cfo() { (
    # shellcheck source=/dev/null
    source "$REPO/pithead" </dev/null >/dev/null 2>&1
    "$@"
); }

ROOT=$(mktemp -d)
trap 'rm -rf -- "$ROOT"' EXIT

cfo_replace_case() {
    mkdir -p "$1" || return 1
    printf 'NEW\n' >"$1/src"
    printf 'OLD\n' >"$1/dest"
    chmod 644 "$1/dest"
    install_file "$1/src" "$1/dest" || return 1
    [ "$(cat "$1/dest")" = NEW ] && [ "$(stat -c '%a' "$1/dest")" = 600 ] &&
        [ -z "$(find "$1" -maxdepth 1 -name 'dest.pithead.*' -print -quit)" ]
}

cfo_mode_case() {
    mkdir -p "$1" || return 1
    printf 'PUB\n' >"$1/pub-src"
    install_file "$1/pub-src" "$1/pub" 644 || return 1
    [ "$(stat -c '%a' "$1/pub")" = 644 ]
}

cfo_failure_case() {
    mkdir -p "$1" || return 1
    printf 'KEEP\n' >"$1/keep"
    chmod 640 "$1/keep"
    install_file "$1/no-such-source" "$1/keep" 2>/dev/null && return 1
    [ "$(cat "$1/keep")" = KEEP ] && [ "$(stat -c '%a' "$1/keep")" = 640 ] &&
        [ -z "$(find "$1" -maxdepth 1 -name 'keep.pithead.*' -print -quit)" ]
}

cfo_marker_case() {
    mkdir -p "$1" || return 1
    install_file /dev/null "$1/marker" || return 1
    [ -f "$1/marker" ] && [ ! -s "$1/marker" ] && [ "$(stat -c '%a' "$1/marker")" = 600 ]
}

cfo_restore_case() {
    mkdir -p "$1" || return 1
    printf 'ARCHIVE\n' >"$1/arch"
    printf 'STALE\n' >"$1/rdest"
    chmod 644 "$1/rdest"
    restore_setup_publish_file "$1/arch" "$1/rdest" || return 1
    [ "$(cat "$1/rdest")" = ARCHIVE ] && [ "$(stat -c '%a' "$1/rdest")" = 600 ] &&
        [ -z "$(find "$1" -maxdepth 1 -name 'rdest.restore.*' -print -quit)" ]
}

cfo_spool_case() {
    local spool="$1" snap rc=0
    wizard_spool_publish "$spool" config.json printf %s spooled || return 1
    [ "$(cat "$spool/config.json")" = spooled ] || return 1
    wizard_spool_publish "$spool" big.txt printf %s xxxxxxxxxxxx || return 1
    snap=$(wizard_spool_snapshot "$spool" big.txt 4) || rc=$?
    [ "$rc" = 3 ] || return 1
    [ ! -e "$snap" ] || return 1
    snap=$(wizard_spool_snapshot "$spool" config.json 64) || return 1
    [ "$(cat "$snap")" = spooled ]
}

cfo_sync_case() {
    local root="$1"
    mkdir -p "$root/sync-src" "$root/sync-dst" || return 1
    printf '#!/bin/sh\n' >"$root/sync-src/pithead"
    printf '1.0.0\n' >"$root/sync-src/VERSION"
    printf 'k\n' >"$root/sync-src/cosign.pub"
    printf 'CA\n' >"$root/sync-src/cosign.registry-ca.crt"
    (
        cd "$REPO" || exit 1
        PITHEAD_SYNC_SRC="$root/sync-src" PITHEAD_SYNC_DST="$root/sync-dst" \
            PITHEAD_SYNC_RIGFORGE_SRC="$root/no-rigforge" \
            bash os/overlay/pithead-sync >/dev/null 2>&1
    ) || return 1
    [ "$(cat "$root/sync-dst/VERSION")" = 1.0.0 ] || return 1
    [ "$(stat -c '%a' "$root/sync-dst/VERSION")" = 644 ] || return 1
    [ -x "$root/sync-dst/pithead" ] || return 1
    [ "$(cat "$root/sync-dst/cosign.registry-ca.crt")" = CA ] || return 1
    [ -z "$(find "$root/sync-dst" -name '*.pithead.*' -print -quit)" ] || return 1
    rm -f "$root/sync-src/cosign.registry-ca.crt"
    (
        cd "$REPO" || exit 1
        PITHEAD_SYNC_SRC="$root/sync-src" PITHEAD_SYNC_DST="$root/sync-dst" \
            PITHEAD_SYNC_RIGFORGE_SRC="$root/no-rigforge" \
            bash os/overlay/pithead-sync >/dev/null 2>&1
    ) || return 1
    [ ! -e "$root/sync-dst/cosign.registry-ca.crt" ]
}

cfo_boot_case() {
    local root="$1"
    mkdir -p "$root/boot" || return 1
    printf '#!/bin/sh\nstat -c %%a - <&1\necho All expected services are up\n' >"$root/boot/pithead"
    chmod 755 "$root/boot/pithead"
    (
        cd "$root/boot" || exit 1
        source "$REPO/os/overlay/pithead-boot-stack-health" </dev/null >/dev/null 2>&1
        export BOOT_STATUS_LOG="$root/boot/status.log"
        boot_status
    ) || return 1
    [ "$(cat "$root/boot/status.log")" = $'600\nAll expected services are up' ] || return 1
    [ "$(stat -c '%a' "$root/boot/status.log")" = 600 ] || return 1
    [ -z "$(find "$root/boot" -name 'status.log.pithead.*' -print -quit)" ]
}

cfo_banner_case() { coreutils_banner | grep -qiE 'coreutils|stat'; }

cfo_probe_case() {
    local rc=0
    detect_coreutils || rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '    detect_coreutils returned %s before probing: its probe directory or first probe file could not be created (TMPDIR=%s)\n' "$rc" "${TMPDIR:-unset}"
        return 1
    fi
    [ "${#GNU_FEATURES[@]}" -eq 0 ] || {
        printf '    detect_coreutils missing behaviors: %s\n' "${GNU_FEATURES[*]}"
        return 1
    }
}

cfo_probe_detects_case() {
    local shim="$1" want="$2" tool="$3"
    mkdir -p "$shim" || return 1
    printf '#!/bin/sh\nexit 1\n' >"$shim/$tool"
    chmod +x "$shim/$tool"
    PATH="$shim:$PATH" detect_coreutils || return 1
    printf '%s\n' "${GNU_FEATURES[@]}" | grep -qx -- "$want"
}

cfo_probe_du_shim_case() {
    local shim="$1" body="$2" want="$3"
    mkdir -p "$shim" || return 1
    printf '%s\n' "$body" >"$shim/du" || return 1
    chmod +x "$shim/du" || return 1
    PATH="$shim:$PATH" detect_coreutils || return 1
    local feats
    feats=$(printf '%s\n' "${GNU_FEATURES[@]}")
    if [ "$want" = reported ]; then
        grep -qx -- 'du -sk' <<<"$feats"
    else
        ! grep -qx -- 'du -sk' <<<"$feats"
    fi
}

CFO_DU_SPLIT='#!/bin/sh
printf "8\t%s\n" "${3:-probe-dir}"
pipe=$(readlink /proc/$$/fd/1)
holders() {
    for f in /proc/[0-9]*/fd/0; do
        [ "$(readlink "$f" 2>/dev/null)" = "$pipe" ] && echo "$f"
    done
}
seen=0
i=0
while [ "$i" -lt 200 ]; do
    if [ -n "$(holders)" ]; then seen=1; elif [ "$seen" = 1 ]; then break; fi
    [ "$seen" = 0 ] && [ "$i" -ge 20 ] && break
    sleep 0.05
    i=$((i + 1))
done
printf "8\ttotal\n"'

CFO_DU_FAIL_AFTER_LINE='#!/bin/sh
printf "8\t%s\n" "${3:-probe-dir}"
exit 1'

cfo_doctor_case() {
    local mode="$1" appliance="$2" out
    CFO_BANNER="$3"
    shift 3
    coreutils_banner() { printf '%s\n' "$CFO_BANNER"; }
    case "$mode" in
    ok) detect_coreutils() {
        GNU_FEATURES=()
        return 0
    } ;;
    missing) detect_coreutils() {
        GNU_FEATURES=('date -d' 'mv -T')
        return 0
    } ;;
    fail) detect_coreutils() {
        GNU_FEATURES=()
        return 1
    } ;;
    esac
    out=$(PITHEAD_APPLIANCE="$appliance" check_coreutils 2>&1)
    printf '%s\n' "$out" | grep -qx 'Coreutils:' || return 1
    local want
    for want in "$@"; do
        case "$want" in
        !*) printf '%s' "$out" | grep -qF -- "${want#!}" && return 1 ;;
        *) printf '%s' "$out" | grep -qF -- "$want" || return 1 ;;
        esac
    done
    return 0
}

run_case() {
    local label="$1"
    shift
    if cfo "$@"; then
        it_pass "$label"
    else
        it_fail "$label"
    fi
}

echo "== unit: install_file lands by rename, never in place (#4495) =="
run_case "install_file replaces an existing destination at 600, temp cleaned up" \
    cfo_replace_case "$ROOT/replace"
run_case "install_file honors an explicit mode on a new destination" \
    cfo_mode_case "$ROOT/mode"
run_case "install_file failure leaves destination bytes and mode untouched, temp cleaned up" \
    cfo_failure_case "$ROOT/failure"
run_case "install_file /dev/null creates the empty 600 marker the wizard stages" \
    cfo_marker_case "$ROOT/marker"

echo "== unit: the operations stack suites stub, unstubbed (#4495) =="
run_case "restore_setup_publish_file publishes over an existing destination (cp stub removed)" \
    cfo_restore_case "$ROOT/restore"
run_case "wizard-spool publish (mv -T) and snapshot (ln -P, stat -c, head -c) round-trip, oversize refused (cp/mv stubs removed)" \
    cfo_spool_case "$ROOT/spool"
run_case "pithead-sync lands the program tree at 644 by rename and drops the absent CA" \
    cfo_sync_case "$ROOT/sync"
run_case "boot_status fills a 0600 status log and lands it by rename" \
    cfo_boot_case "$ROOT/bootc"

echo "== unit: doctor names the coreutils implementation it probes (#4495) =="
echo "    coreutils implementation on this runner: $(cfo coreutils_banner)"
run_case "doctor Coreutils: all behaviors present prints one OK line naming the implementation" \
    cfo_doctor_case ok 0 'stat (fake coreutils) 1.0' \
    '✓ OK' 'stat (fake coreutils) 1.0 — all file-utility behaviors pithead needs' '!WARN'
run_case "doctor Coreutils: missing behaviors warn by name with the apt remedy on a DIY host" \
    cfo_doctor_case missing 0 'stat (fake coreutils) 1.0' \
    '⚠ WARN' 'coreutils: stat (fake coreutils) 1.0 — missing: date -d mv -T' "apt-get install -y coreutils" '!✓ OK'
run_case "doctor Coreutils: missing behaviors on an appliance name them without a shell remedy" \
    cfo_doctor_case missing 1 'stat (fake coreutils) 1.0' \
    '⚠ WARN' 'missing behaviors pithead needs: date -d mv -T. Contact support.' '!apt-get'
run_case "doctor Coreutils: a probe that cannot run gets its own warning" \
    cfo_doctor_case fail 0 'stat (fake coreutils) 1.0' \
    '⚠ WARN' 'the behavior probe could not run' '!missing:' '!✓ OK'
run_case "doctor Coreutils: an empty banner is reported as unknown, not blank" \
    cfo_doctor_case ok 0 '' 'coreutils implementation unknown — all file-utility behaviors'
if [ "$(uname -s)" = Linux ]; then
    run_case "coreutils_banner names the implementation" cfo_banner_case
    run_case "detect_coreutils finds every needed behavior on this runner ($(uname -sr))" \
        cfo_probe_case
    run_case "detect_coreutils reports a date that rejects -d" \
        cfo_probe_detects_case "$ROOT/shim-date" 'date -d' date
    run_case "detect_coreutils reports a timeout that rejects -k" \
        cfo_probe_detects_case "$ROOT/shim-timeout" 'timeout -k' timeout
    run_case "detect_coreutils reports an nproc that prints no count" \
        cfo_probe_detects_case "$ROOT/shim-nproc" nproc nproc
    run_case "detect_coreutils reports a du that fails" \
        cfo_probe_du_shim_case "$ROOT/shim-du-broken" "$CFO_DU_FAIL_AFTER_LINE" reported
    run_case "detect_coreutils does not report a working du missing when its lines arrive in separate writes" \
        cfo_probe_du_shim_case "$ROOT/shim-du-split" "$CFO_DU_SPLIT" absent
else
    it_pass "detect_coreutils behavior asserts are Linux-only; BSD userland is out of scope (#4495)"
fi

echo "selftest-coreutils-fileops: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
