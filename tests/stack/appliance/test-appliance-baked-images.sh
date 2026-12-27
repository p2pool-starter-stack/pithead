# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== unit: load_baked_images — the wizard loads only its own archive, provisioning loads the rest (#978) =="
mk_tmpdir BKI
mkdir -p "$BKI/images" "$BKI/bin" "$BKI/data"
printf 'dashboard-archive' >"$BKI/images/dashboard.tar.gz"
printf 'tor-archive' >"$BKI/images/tor.tar.gz"
printf 'caddy-archive' >"$BKI/images/caddy.tar.gz"
cat >"$BKI/bin/podman" <<'PODMAN'
#!/usr/bin/env bash
echo "[podman] $*" >>"${PODMAN_LOG:-/dev/null}"
case "$1" in
image) exit 1 ;;
esac
PODMAN
chmod +x "$BKI/bin/podman"
export PODMAN_LOG="$BKI/podman.log" PITHEAD_IMAGES_DIR="$BKI/images"
bki_load() { PITHEAD_ENGINE=podman PATH="$BKI/bin:$PATH" run_sourced "$BKI" load_baked_images; }
PITHEAD_LOAD_ONLY="dashboard caddy" bki_load >/dev/null 2>&1
assert_eq "PITHEAD_LOAD_ONLY loads exactly the named archives" "$(grep -c 'load -i' "$PODMAN_LOG")" "2"
assert_contains "the first named archive is loaded" "$(cat "$PODMAN_LOG")" "dashboard.tar.gz"
assert_contains "the second named archive is loaded" "$(cat "$PODMAN_LOG")" "caddy.tar.gz"
[ -s "$BKI/data/.loaded-dashboard.tar.gz.sha" ] && [ -s "$BKI/data/.loaded-caddy.tar.gz.sha" ] && [ ! -e "$BKI/data/.loaded-tor.tar.gz.sha" ] &&
    ok "only the named archives are recorded as loaded" || bad "only the named archives are recorded as loaded" "records: $(ls -A "$BKI/data")"
: >"$PODMAN_LOG"
bki_load >/dev/null 2>&1
assert_contains "an unfiltered load reaches the archives the wizard skipped" "$(cat "$PODMAN_LOG")" "tor.tar.gz"
assert_eq "an unfiltered load does not reload the archives already recorded" "$(grep -c 'load -i' "$PODMAN_LOG")" "1"
unset PODMAN_LOG PITHEAD_IMAGES_DIR
unset -f bki_load
rm -rf "$BKI"
unset BKI

echo "== unit: setup loads every baked archive before it provisions Tor on an appliance (#978) =="
mk_tmpdir SLB
slb_probe() {
    mutation_lock_acquire() { :; }
    load_baked_images() { echo load-baked-images >>"$SLB/log"; }
    check_prerequisites() {
        echo check-prerequisites >>"$SLB/log"
        return 0
    }
    ensure_config_exists() { exit 0; }
    setup_confirmed
}
for appliance in 1 0; do
    : >"$SLB/log"
    PITHEAD_APPLIANCE=$appliance run_sourced "$SLB" slb_probe >/dev/null 2>&1 || true
    if [ "$appliance" = 1 ]; then
        assert_eq "an appliance loads its archives, then checks prerequisites" "$(tr '\n' ' ' <"$SLB/log")" "load-baked-images check-prerequisites "
    else
        assert_eq "a DIY install loads nothing" "$(tr '\n' ' ' <"$SLB/log")" "check-prerequisites "
    fi
done
rm -rf "$SLB"
unset SLB appliance
unset -f slb_probe

echo "== unit: pithead-sync installs the RigForge Rust binary only on checksum pass (#4532) =="
RBSCRIPT="$ROOT/os/overlay/pithead-sync"
mk_tmpdir RBS
mkdir -p "$RBS/opt-pithead" "$RBS/opt-rigforge/prebuilt/rust" "$RBS/stub"
rb_seed() {
    printf '%s' "$1" >"$RBS/opt-rigforge/prebuilt/rust/rigforge"
    sha256sum "$RBS/opt-rigforge/prebuilt/rust/rigforge" | cut -d' ' -f1 >"$RBS/opt-rigforge/prebuilt/rust/.sha256"
}
rb_sync() {
    PATH="$RBS/stub:$PATH" PITHEAD_SYNC_SRC="$RBS/opt-pithead" PITHEAD_SYNC_DST="$RBS/data/pithead" \
        PITHEAD_SYNC_RIGFORGE_SRC="$RBS/opt-rigforge" PITHEAD_SYNC_RIGFORGE_DST="$RBS/data/rigforge" \
        PITHEAD_SYNC_RIGFORGE_BIN="$RBS/data/rigforge-bin/rigforge" \
        timeout 20 bash "$RBSCRIPT" 2>&1
}
RB_BIN="$RBS/data/rigforge-bin/rigforge"
printf 'program' >"$RBS/opt-rigforge/rigforge.sh"

out=$(rb_sync)
assert_rc "seed absent: sync runs clean" "$?" "0"
if [ -e "$RB_BIN" ]; then bad "seed absent: nothing installed" "present"; else ok "seed absent: nothing installed"; fi
assert_not_contains "seed absent: no refusal line" "$out" "REFUSED"

rb_seed 'rust-v1'
out=$(rb_sync)
assert_rc "good seed: sync runs clean" "$?" "0"
assert_eq "good seed: binary installed" "$(cat "$RB_BIN" 2>/dev/null)" "rust-v1"
assert_eq "good seed: mode 0755" "$(stat -c %a "$RB_BIN" 2>/dev/null)" "755"
assert_eq "good seed: directory not writable by others" "$(stat -c %a "$(dirname "$RB_BIN")")" "755"
assert_eq "good seed: the sync's own user and group own both" "$(stat -c %u:%g "$RB_BIN" "$(dirname "$RB_BIN")" | sort -u)" "$(id -u):$(id -g)"
if [ -e "$RBS/data/rigforge/prebuilt" ]; then bad "seed is never synced into the tree" "synced"; else ok "seed is never synced into the tree"; fi
assert_contains "good seed: install is announced" "$out" "rigforge binary installed"

printf 'tampered' >"$RBS/opt-rigforge/prebuilt/rust/rigforge"
printf 'program-v2' >"$RBS/opt-rigforge/rigforge.sh"
out=$(rb_sync)
assert_rc "tampered seed: sync still completes" "$?" "0"
assert_eq "tampered seed: previous binary kept" "$(cat "$RB_BIN")" "rust-v1"
assert_contains "tampered seed: one loud refusal line" "$out" "REFUSED rigforge binary: checksum mismatch"
assert_eq "tampered seed: exactly one refusal line" "$(printf '%s\n' "$out" | grep -c REFUSED)" "1"
assert_eq "tampered seed: the tree sync still ran" "$(cat "$RBS/data/rigforge/rigforge.sh")" "program-v2"
assert_contains "tampered seed: sync reports completion" "$out" "program tree synced"

rm -f "$RBS/opt-rigforge/prebuilt/rust/.sha256"
out=$(rb_sync)
assert_contains "seed without a checksum record is refused" "$out" "REFUSED rigforge binary"
assert_eq "seed without a checksum record: previous binary kept" "$(cat "$RB_BIN")" "rust-v1"

rb_seed 'rust-v2'
out=$(rb_sync)
assert_eq "replaced seed with a valid checksum installs the new version" "$(cat "$RB_BIN")" "rust-v2"
assert_not_contains "replaced seed: no refusal" "$out" "REFUSED"

out=$(rb_sync)
assert_not_contains "unchanged seed: no reinstall" "$out" "installed at"
assert_eq "unchanged seed: binary intact" "$(cat "$RB_BIN")" "rust-v2"
chmod 777 "$RB_BIN"
out=$(rb_sync)
assert_eq "mode drift on an unchanged binary is repaired" "$(stat -c %a "$RB_BIN")" "755"
assert_contains "mode drift: reinstall announced" "$out" "installed at"

chmod 777 "$(dirname "$RB_BIN")"
printf 'stale' >"$RB_BIN.new"
out=$(rb_sync)
assert_eq "mode drift on the install directory is repaired" "$(stat -c %a "$(dirname "$RB_BIN")")" "755"
assert_eq "a leftover temp file from an interrupted sync is cleared" "$(ls "$(dirname "$RB_BIN")")" "rigforge"

RB_INSTALL=$(command -v install)
export RB_INSTALL RB_LOG="$RBS/install.log"
cat >"$RBS/stub/id" <<'STUB'
#!/usr/bin/env bash
case "$1" in
-u) echo "$RB_UID" ;;
-g) echo "$RB_GID" ;;
esac
STUB
cat >"$RBS/stub/install" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$RB_LOG"
args=()
while [ $# -gt 0 ]; do
    case "$1" in
    -o | -g) shift 2 ;;
    *) args+=("$1") && shift ;;
    esac
done
"$RB_INSTALL" "${args[@]}" || exit 1
[ -z "${RB_TEAR:-}" ] || [ -d "${args[-1]}" ] || printf 'torn' >>"${args[-1]}"
STUB
chmod +x "$RBS/stub/id" "$RBS/stub/install"
RB_UID=4242 RB_GID=$(id -g) rb_sync >/dev/null
assert_eq "an owner change: directory and binary are reinstalled for the sync's own user" "$(grep -c -- '-o 4242 ' "$RB_LOG")" "2"
: >"$RB_LOG"
RB_UID=$(id -u) RB_GID=4343 rb_sync >/dev/null
assert_eq "a group change: directory and binary are reinstalled for the sync's own group" "$(grep -c -- '-g 4343 ' "$RB_LOG")" "2"
rb_seed 'rust-torn'
out=$(RB_UID=$(id -u) RB_GID=$(id -g) RB_TEAR=1 rb_sync)
assert_contains "a copy that differs from its record is refused" "$out" "REFUSED rigforge binary: install failed"
assert_eq "a copy that differs from its record: previous binary kept" "$(cat "$RB_BIN")" "rust-v2"
assert_eq "a copy that differs from its record: no temp file left" "$(ls "$(dirname "$RB_BIN")")" "rigforge"
rm -f "$RBS/stub/id" "$RBS/stub/install"

rb_seed 'evil'
printf '\n' >"$RBS/opt-rigforge/prebuilt/rust/.sha256"
out=$(rb_sync)
assert_contains "an empty record is refused" "$out" "REFUSED rigforge binary: checksum mismatch"
assert_eq "an empty record: previous binary kept" "$(cat "$RB_BIN")" "rust-v2"

rb_seed 'evil'
printf 'not-a-digest\n' >"$RBS/opt-rigforge/prebuilt/rust/.sha256"
out=$(rb_sync)
assert_contains "a malformed record is refused" "$out" "REFUSED rigforge binary: checksum mismatch"
assert_eq "a malformed record: previous binary kept" "$(cat "$RB_BIN")" "rust-v2"

rb_seed 'evil'
printf 'x' | sha256sum | cut -d' ' -f1 >"$RBS/opt-rigforge/prebuilt/rust/.sha256"
out=$(rb_sync)
assert_contains "another file's digest is refused" "$out" "REFUSED rigforge binary: checksum mismatch"
assert_eq "another file's digest: previous binary kept" "$(cat "$RB_BIN")" "rust-v2"

rb_seed 'rust-v3'
mv "$RBS/opt-rigforge/prebuilt/rust/.sha256" "$RBS/real-record"
ln -s "$RBS/real-record" "$RBS/opt-rigforge/prebuilt/rust/.sha256"
out=$(rb_sync)
assert_rc "a symlinked record: sync still completes" "$?" "0"
assert_eq "a symlinked record: exactly one refusal line" "$(printf '%s\n' "$out" | grep -c REFUSED)" "1"
assert_eq "a symlinked record: previous binary kept" "$(cat "$RB_BIN")" "rust-v2"
rm -f "$RBS/opt-rigforge/prebuilt/rust/.sha256"

rb_seed 'rust-v3'
mv "$RBS/opt-rigforge/prebuilt/rust/rigforge" "$RBS/real-seed"
ln -s "$RBS/real-seed" "$RBS/opt-rigforge/prebuilt/rust/rigforge"
out=$(rb_sync)
assert_contains "a symlinked seed is refused" "$out" "REFUSED rigforge binary: checksum mismatch"
assert_eq "a symlinked seed: previous binary kept" "$(cat "$RB_BIN")" "rust-v2"
rm -f "$RBS/opt-rigforge/prebuilt/rust/rigforge"

rb_seed 'rust-v4'
mv "$RBS/data/rigforge-bin" "$RBS/real-bin"
ln -s "$RBS/real-bin" "$RBS/data/rigforge-bin"
out=$(rb_sync)
assert_contains "a symlinked install directory is refused" "$out" "REFUSED rigforge binary"
assert_eq "a symlinked install directory: nothing written through it" "$(cat "$RBS/real-bin/rigforge")" "rust-v2"
rm -f "$RBS/data/rigforge-bin"
mv "$RBS/real-bin" "$RBS/data/rigforge-bin"

rm -f "$RB_BIN"
mkfifo -m 755 "$RB_BIN"
out=$(rb_sync)
assert_rc "a FIFO at the install path does not hang the sync" "$?" "0"
assert_eq "a FIFO at the install path is replaced" "$([ -f "$RB_BIN" ] && cat "$RB_BIN")" "rust-v4"

rm -f "$RB_BIN"
mkdir "$RB_BIN"
out=$(rb_sync)
assert_contains "a directory at the install path is refused" "$out" "REFUSED rigforge binary"
if [ -z "$(ls -A "$RB_BIN")" ]; then ok "a directory at the install path stays empty"; else bad "a directory at the install path stays empty" "written into"; fi

rm -rf "$RBS/data/rigforge-bin"
printf 'file' >"$RBS/data/rigforge-bin"
out=$(rb_sync)
assert_rc "a failed install: sync still completes" "$?" "0"
assert_contains "a failed install is refused by name" "$out" "REFUSED rigforge binary: install failed"
assert_contains "a failed install: the rest of the sync still ran" "$out" "program tree synced"
rm -rf "$RBS"
unset -f rb_seed rb_sync
unset RBS RBSCRIPT RB_BIN RB_INSTALL RB_LOG out
