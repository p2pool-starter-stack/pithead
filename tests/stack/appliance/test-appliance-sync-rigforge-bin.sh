# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== unit: pithead-sync installs the RigForge Rust binary only on checksum pass (#4532) =="
RBSCRIPT="$ROOT/os/overlay/pithead-sync"
mk_tmpdir RBS
mkdir -p "$RBS/opt-pithead" "$RBS/opt-rigforge/prebuilt/rust"
rb_seed() {
    printf '%s' "$1" >"$RBS/opt-rigforge/prebuilt/rust/rigforge"
    (cd "$RBS/opt-rigforge/prebuilt/rust" && sha256sum rigforge >rigforge.sha256)
}
rb_sync() {
    PITHEAD_SYNC_SRC="$RBS/opt-pithead" PITHEAD_SYNC_DST="$RBS/data/pithead" \
        PITHEAD_SYNC_RIGFORGE_SRC="$RBS/opt-rigforge" PITHEAD_SYNC_RIGFORGE_DST="$RBS/data/rigforge" \
        PITHEAD_SYNC_RIGFORGE_BIN="$RBS/data/rigforge-bin/rigforge" \
        bash "$RBSCRIPT" 2>&1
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
if [ -e "$RBS/data/rigforge/prebuilt" ]; then bad "seed is never synced into the tree" "synced"; else ok "seed is never synced into the tree"; fi
assert_contains "good seed: install is announced" "$out" "rigforge binary installed"

printf 'tampered' >"$RBS/opt-rigforge/prebuilt/rust/rigforge"
out=$(rb_sync)
assert_rc "tampered seed: sync still completes" "$?" "0"
assert_eq "tampered seed: previous binary kept" "$(cat "$RB_BIN")" "rust-v1"
assert_contains "tampered seed: one loud refusal line" "$out" "REFUSED rigforge binary: checksum mismatch"
assert_eq "tampered seed: exactly one refusal line" "$(printf '%s\n' "$out" | grep -c REFUSED)" "1"
assert_eq "tampered seed: the tree sync still ran" "$(cat "$RBS/data/rigforge/rigforge.sh")" "program"
assert_contains "tampered seed: sync reports completion" "$out" "program tree synced"

rm -f "$RBS/opt-rigforge/prebuilt/rust/rigforge.sha256"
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

printf '%s  other\n' "$(sha256sum <"$RBS/opt-rigforge/prebuilt/rust/rigforge" | cut -d' ' -f1)" >"$RBS/opt-rigforge/prebuilt/rust/rigforge.sha256"
printf 'evil' >"$RBS/opt-rigforge/prebuilt/rust/rigforge"
out=$(rb_sync)
assert_contains "a record naming another file is refused" "$out" "REFUSED rigforge binary: checksum mismatch"
assert_eq "a record naming another file: previous binary kept" "$(cat "$RB_BIN")" "rust-v2"

rb_seed 'rust-v3'
mv "$RBS/opt-rigforge/prebuilt/rust/rigforge" "$RBS/real-seed"
ln -s "$RBS/real-seed" "$RBS/opt-rigforge/prebuilt/rust/rigforge"
out=$(rb_sync)
assert_contains "a symlinked seed is refused" "$out" "REFUSED rigforge binary"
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
mkdir "$RB_BIN"
out=$(rb_sync)
assert_contains "a directory at the install path is refused" "$out" "REFUSED rigforge binary"
if [ -z "$(ls -A "$RB_BIN")" ]; then ok "a directory at the install path stays empty"; else bad "a directory at the install path stays empty" "written into"; fi
rm -rf "$RBS"
unset -f rb_seed rb_sync
unset RBS RBSCRIPT RB_BIN out
