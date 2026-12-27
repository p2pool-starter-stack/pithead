# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
echo "== unit: load_baked_images — a store damaged by an interrupted write is rebuilt =="
mk_tmpdir RSB
mkdir -p "$RSB/images" "$RSB/bin" "$RSB/data"
printf 'archive' >"$RSB/images/dashboard.tar.gz"
cat >"$RSB/bin/podman" <<'EOF'
#!/usr/bin/env bash
echo "[podman] $*" >>"${PODMAN_LOG:-/dev/null}"
case "$1" in
info) printf '%s\n' "${FAKE_GRAPHROOT:-}" ;;
image) exit 0 ;; # the image ALWAYS exists — that is the point of this test
load) exit 0 ;;
rm) exit 0 ;;
esac
EOF
chmod +x "$RSB/bin/podman"
export PODMAN_LOG="$RSB/podman.log" PITHEAD_IMAGES_DIR="$RSB/images" FAKE_GRAPHROOT="$RSB/store"
rbl() { PITHEAD_ENGINE=podman PATH="$RSB/bin:$PATH" run_sourced "$RSB" load_baked_images; }
mk_store() {
    rm -rf "$RSB/store"
    mkdir -p "$RSB/store/overlay/base/diff" "$RSB/store/overlay/top/diff"
    printf 'l/BASE' >"$RSB/store/overlay/top/lower"
    mkdir -p "$RSB/store/overlay-layers"
    printf '[{"id":"base"},{"id":"top"},{"id":"half","flags":{"incomplete":true}}]' >"$RSB/store/overlay-layers/layers.json"
}
mk_store
printf '%s' "$(sha256sum "$RSB/images/dashboard.tar.gz" | cut -d' ' -f1)" >"$RSB/data/.loaded-dashboard.tar.gz.sha"
: >"$PODMAN_LOG"
rbl >/dev/null 2>&1
[ -d "$RSB/store/overlay/top" ] &&
    ok "a healthy store is left alone — no needless re-pull" ||
    bad "a healthy store is left alone" "the store was rebuilt"
grep -q "load -i" "$PODMAN_LOG" &&
    bad "a healthy store still honours the digest record" "reloaded anyway" ||
    ok "a healthy store still honours the digest record"

mk_store
: >"$RSB/store/overlay/base/lower" # zero-length: the corruption itself
: >"$PODMAN_LOG"
rbl >/dev/null 2>&1
[ -d "$RSB/store/overlay" ] &&
    bad "a damaged store is torn down" "the store survived" ||
    ok "a damaged store is torn down"
grep -q "load -i" "$PODMAN_LOG" &&
    ok "a damaged store reloads the archive despite a matching record" ||
    bad "a damaged store reloads the archive" "no load call"

cat >"$RSB/bin/rm" <<'EOF'
#!/usr/bin/env bash
for a; do
    case "$a" in
    "$FAKE_GRAPHROOT" | "$FAKE_GRAPHROOT".broken-*)
        if [ -n "${FAKE_RM_FAILS:-}" ] && [ -e "$a" ]; then
            /bin/rm -f "$a"/overlay/*/lower
            echo "rm: fts_read failed: No such file or directory" >&2
            exit 1
        fi
        ;;
    esac
done
exec /bin/rm "$@"
EOF
cat >"$RSB/bin/mv" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "$FAKE_GRAPHROOT" ]; then
    compgen -G 'data/.loaded-*.sha' >/dev/null && : >record-at-move
    [ -z "${FAKE_MV_FAILS:-}" ] || exit 1
fi
exec /bin/mv "$@"
EOF
chmod +x "$RSB/bin/rm" "$RSB/bin/mv"
rble() { PITHEAD_ENGINE=podman PATH="$RSB/bin:$PATH" run_sourced_e "$RSB" load_baked_images >/dev/null 2>&1; }
left() { compgen -G "$RSB/$1.broken-*" >/dev/null; }

mk_store
: >"$RSB/store/overlay/base/lower"
: >"$PODMAN_LOG"
FAKE_RM_FAILS=1 rble
assert_rc "a delete that fails does not end the script" "$?" 0
[ -z "$(ls -A "$RSB/store" 2>/dev/null)" ] &&
    ok "a delete that fails leaves no half store behind" ||
    bad "a delete that fails leaves no half store behind" "the store still holds files"
grep -q "load -i" "$PODMAN_LOG" &&
    ok "the archive still loads after a delete that fails" ||
    bad "the archive still loads after a delete that fails" "no load call"
left store && ok "the undeleted copy waits beside the store" ||
    bad "the undeleted copy waits beside the store" "no copy"
rble
left store && bad "the next call deletes the leftover copy" "still there" ||
    ok "the next call deletes the leftover copy"

mk_store
rm -rf "$RSB/store/overlay/top"
rble
[ -e "$RSB/store/overlay-layers" ] &&
    bad "a layer record without its directory is repaired" "the store survived" ||
    ok "a layer record without its directory is repaired"
mk_store
rm -rf "$RSB/store/overlay"
rble
[ -e "$RSB/store/overlay-layers" ] &&
    bad "layer records without any overlay directory are repaired" "the store survived" ||
    ok "layer records without any overlay directory are repaired"

mk_store
: >"$RSB/store/overlay/base/lower"
rm -f "$RSB/record-at-move"
: >"$PODMAN_LOG"
FAKE_MV_FAILS=1 rble
assert_rc "a rename that fails does not end the script" "$?" 0
[ -e "$RSB/record-at-move" ] &&
    bad "the load records are gone before the store moves" "a record was still there" ||
    ok "the load records are gone before the store moves"
[ -e "$RSB/store/overlay/top/lower" ] && [ -e "$RSB/store/overlay/base/lower" ] &&
    ok "a rename that fails deletes nothing in place" ||
    bad "a rename that fails deletes nothing in place" "files are gone"
grep -q "load -i" "$PODMAN_LOG" &&
    ok "the archive still loads after a rename that fails" ||
    bad "the archive still loads after a rename that fails" "no load call"
rble
[ -e "$RSB/store/overlay" ] &&
    bad "the next call retries the rebuild" "the store survived" ||
    ok "the next call retries the rebuild"

mk_store
: >"$RSB/store/overlay/base/lower"
rm -rf "$RSB/real"
/bin/mv "$RSB/store" "$RSB/real"
ln -s "$RSB/real" "$RSB/store"
rble
[ -L "$RSB/store" ] && [ -d "$RSB/store" ] && [ ! -e "$RSB/real/overlay" ] && ! left real &&
    ok "a symlinked store is rebuilt where it points" ||
    bad "a symlinked store is rebuilt where it points" "link or old data wrong"
unset PODMAN_LOG PITHEAD_IMAGES_DIR FAKE_GRAPHROOT
unset -f rbl rble left mk_store
rm -rf "$RSB"
unset RSB
