#!/usr/bin/env bash
: "${STACK_SUITE:?source this fragment through tests/stack/run.sh}"

echo "== unit: boot heal removes empty directories beneath an unmounted overlay merged dir (#3591) =="
HEAL="$ROOT/os/overlay/pithead-overlay-heal"
HEAL_TREE="$SANDBOX/overlay-heal"
mkdir -p "$HEAL_TREE"
heal_out="" heal_raw="" heal_checked=0 heal_rc=0

heal_run() {
    heal_rc=0
    heal_raw=$(PITHEAD_OVERLAY_GRAPHROOT="$1" bash "$HEAL" 2>&1) || heal_rc=$?
    heal_checked=$(printf '%s\n' "$heal_raw" | grep -cx '<6>pithead-overlay-heal: checked' || true)
    heal_out=$(printf '%s\n' "$heal_raw" | grep -vx '<6>pithead-overlay-heal: checked' || true)
}
heal_removed() { printf '%s\n' "$heal_out" | grep -c 'pithead-overlay-heal: removed' || true; }
heal_left() { printf '%s\n' "$heal_out" | grep -c 'pithead-overlay-heal: left in place' || true; }

assert_rc "the heal script ships in the overlay" "$([ -f "$HEAL" ] && echo 0 || echo 1)" 0

clean="$HEAL_TREE/clean"
mkdir -p "$clean/overlay/aaa/merged" "$clean/overlay/aaa/diff/etc" "$clean/overlay/bbb/work"
: >"$clean/overlay/aaa/diff/etc/hosts"
heal_run "$clean"
assert_rc "a clean tree heals with exit 0" "$heal_rc" 0
assert_eq "a clean tree logs nothing" "$heal_out" ""
assert_eq "every run logs one completion line, even on a clean tree" "$heal_checked" "1"
assert_eq "a clean tree keeps its layer files" "$([ -f "$clean/overlay/aaa/diff/etc/hosts" ] && echo yes)" "yes"
assert_eq "a clean tree keeps the merged dir itself" "$([ -d "$clean/overlay/aaa/merged" ] && echo yes)" "yes"
assert_eq "a clean tree keeps its work dir" "$([ -d "$clean/overlay/bbb/work" ] && echo yes)" "yes"

heal_run "$HEAL_TREE/no-such-graphroot"
assert_rc "a graphroot with no overlay directory heals with exit 0" "$heal_rc" 0
assert_eq "a graphroot with no overlay directory logs nothing" "$heal_out" ""
assert_eq "a graphroot with no overlay directory still logs the completion line" "$heal_checked" "1"

dirt="$HEAL_TREE/dirt"
mkdir -p "$dirt/overlay/c1/merged/srv" "$dirt/overlay/c2/merged/a/b/c" "$dirt/overlay/c3/merged"
heal_run "$dirt"
assert_rc "an empty srv beneath merged heals with exit 0" "$heal_rc" 0
assert_eq "the empty srv is gone" "$([ -e "$dirt/overlay/c1/merged/srv" ] && echo present || echo gone)" "gone"
assert_eq "the merged dir that held it stays" "$([ -d "$dirt/overlay/c1/merged" ] && echo yes)" "yes"
assert_eq "nested empty directories are all removed" "$([ -e "$dirt/overlay/c2/merged/a" ] && echo present || echo gone)" "gone"
assert_eq "an already empty merged dir stays" "$([ -d "$dirt/overlay/c3/merged" ] && echo yes)" "yes"
assert_eq "one warning per removed path" "$(heal_removed)" "4"
assert_eq "a run that removed directories logs one completion line" "$heal_checked" "1"
assert_contains "the removal names the path" "$heal_out" "$dirt/overlay/c1/merged/srv"
assert_contains "the removal is logged at warning priority" "$heal_out" "<4>pithead-overlay-heal: removed"
assert_eq "an empty-directory removal leaves nothing to report" "$(heal_left)" "0"

heal_run "$dirt"
assert_eq "a second run on the healed tree logs nothing" "$heal_out" ""

mixed="$HEAL_TREE/mixed"
mkdir -p "$mixed/overlay/m1/merged/x" "$mixed/overlay/m1/merged/srv" "$mixed/overlay/m1/merged/link-dir"
printf 'payload\n' >"$mixed/overlay/m1/merged/x/file"
ln -s /nonexistent "$mixed/overlay/m1/merged/link-dir/dangling"
: >"$mixed/overlay/m1/merged/empty-file"
heal_run "$mixed"
assert_rc "a tree holding files heals with exit 0" "$heal_rc" 0
assert_eq "a file beneath merged is never removed" "$(cat "$mixed/overlay/m1/merged/x/file" 2>/dev/null)" "payload"
assert_eq "a symlink beneath merged is never removed" "$([ -L "$mixed/overlay/m1/merged/link-dir/dangling" ] && echo yes)" "yes"
assert_eq "an empty file beneath merged is never removed" "$([ -f "$mixed/overlay/m1/merged/empty-file" ] && echo yes)" "yes"
assert_eq "the empty sibling of a file is still removed" "$([ -e "$mixed/overlay/m1/merged/srv" ] && echo present || echo gone)" "gone"
assert_eq "only the empty directory is logged as removed" "$(heal_removed)" "1"
assert_contains "the leftover file is reported" "$heal_out" "pithead-overlay-heal: left in place"
assert_contains "the report names the leftover file" "$heal_out" "$mixed/overlay/m1/merged/x/file"
assert_contains "the report names the leftover symlink" "$heal_out" "$mixed/overlay/m1/merged/link-dir/dangling"
assert_contains "the report names the leftover empty file" "$heal_out" "$mixed/overlay/m1/merged/empty-file"
assert_eq "only non-directory entries are reported" "$(heal_left)" "3"

linked="$HEAL_TREE/linked"
mkdir -p "$linked/overlay/l1" "$linked/outside/srv"
ln -s "$linked/outside" "$linked/overlay/l1/merged"
heal_run "$linked"
assert_rc "a merged symlink heals with exit 0" "$heal_rc" 0
assert_eq "a symlinked merged dir is not followed" "$([ -d "$linked/outside/srv" ] && echo yes)" "yes"

if [ "$(id -u)" = 0 ] && [ "$(uname -s)" = Linux ] && command -v mountpoint >/dev/null 2>&1; then
    mounted="$HEAL_TREE/mounted"
    mkdir -p "$mounted/overlay/k1/merged"
    if mount -t tmpfs tmpfs "$mounted/overlay/k1/merged" 2>/dev/null; then
        mkdir -p "$mounted/overlay/k1/merged/srv"
        heal_run "$mounted"
        assert_rc "a tree with a mounted merged dir heals with exit 0" "$heal_rc" 0
        assert_eq "an empty dir inside a mounted merged dir is left alone" "$([ -d "$mounted/overlay/k1/merged/srv" ] && echo yes)" "yes"
        assert_eq "a mounted merged dir logs nothing" "$heal_out" ""
        umount "$mounted/overlay/k1/merged"
        mkdir -p "$mounted/overlay/k2/merged/nested"
        if mount -t tmpfs tmpfs "$mounted/overlay/k2/merged/nested" 2>/dev/null; then
            mkdir -p "$mounted/overlay/k2/merged/nested/keep"
            : >"$mounted/overlay/k2/merged/nested/keep-file"
            heal_run "$mounted"
            assert_eq "a file on a nested mount is not reported" "$heal_out" ""
            assert_eq "an empty dir on a nested mount is left alone" "$([ -d "$mounted/overlay/k2/merged/nested/keep" ] && echo yes)" "yes"
            umount "$mounted/overlay/k2/merged/nested"
        fi
        busy="$HEAL_TREE/busy"
        mkdir -p "$busy/overlay/k3/merged/nested"
        if mount -t tmpfs tmpfs "$busy/overlay/k3/merged/nested" 2>/dev/null; then
            heal_run "$busy"
            assert_eq "an empty nested mount point that cannot be removed is not logged as removed" "$(heal_removed)" "0"
            assert_eq "an empty nested mount point is still there" "$([ -d "$busy/overlay/k3/merged/nested" ] && echo yes)" "yes"
            umount "$busy/overlay/k3/merged/nested"
        fi
    else
        ok "mounted merged dir case skipped: tmpfs mount is not permitted here"
    fi
else
    ok "mounted merged dir case skipped: needs root on Linux"
fi
unset clean dirt mixed linked mounted busy heal_out heal_raw heal_checked heal_rc
