#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export RIG_LOCK_FILE="$WORK/rig.lock"
export RIG_LOCK_HOLDER="$WORK/rig.holder"
export RIG_LOCK_PARENT_ACTOR=e2e-controller
export RIG_LOCK_PARENT_NONCE=0123456789abcdef0123456789abcdef
export RIG_LOCK_PARENT_FD=9
export RIG_LOCK_PARENT_PROOF="$WORK/rig.proof"

echo "== a real parent lock carries an exact, unspoofable identity =="
: >"$RIG_LOCK_FILE"
mkfifo "$WORK/lease"
: >"$RIG_LOCK_PARENT_PROOF"
exec 8<>"$RIG_LOCK_FILE"
flock -n -x 8
lease_guardian() { while IFS= read -r challenge; do printf '%s\n' "$challenge" >"$RIG_LOCK_PARENT_PROOF"; done <"$WORK/lease"; }
lease_guardian &
lease_child=$!
exec 9>"$WORK/lease"
printf '%s nonce=%s parent continuity selftest\n' "$RIG_LOCK_PARENT_ACTOR" "$RIG_LOCK_PARENT_NONCE" >"$RIG_LOCK_HOLDER"
assert_eq "lock is a regular non-symlink file" "$([ -f "$RIG_LOCK_FILE" ] && [ ! -L "$RIG_LOCK_FILE" ] && echo yes)" yes
assert_eq "holder is a regular non-symlink file" "$([ -f "$RIG_LOCK_HOLDER" ] && [ ! -L "$RIG_LOCK_HOLDER" ] && echo yes)" yes
assert_eq "holder's first fields are the exact actor and nonce" \
    "$(awk '{print $1, $2}' "$RIG_LOCK_HOLDER")" \
    "$RIG_LOCK_PARENT_ACTOR nonce=$RIG_LOCK_PARENT_NONCE"

flock -E 75 -n -x "$RIG_LOCK_FILE" -c true 2>/dev/null
busy_rc=$?
assert_rc "the held kernel flock reports the protocol's busy rc" "$busy_rc" 75
rig_lock_parent_verify
assert_rc "the matching parent identity verifies against the busy flock" "$?" 0
exec 8>&-
flock -E 75 -n -x "$RIG_LOCK_FILE" true 2>/dev/null
lease_rc=$?
exec 9>&-
wait "$lease_child" 2>/dev/null || true
assert_rc "an inherited descriptor keeps the lease after its parent copy closes" "$lease_rc" 75
exec 8<>"$RIG_LOCK_FILE"
flock -n -x 8
lease_guardian &
lease_child=$!
exec 9>"$WORK/lease"
exec 7>"$RIG_LOCK_PARENT_PROOF"
RIG_LOCK_PARENT_FD=7
verify_fails() {
    rig_lock_parent_verify >/dev/null 2>&1
    [ "$?" -ne 0 ]
}
verify_fails
assert_rc "the writable proof file is not accepted as the lease channel" "$?" 0
printf '' >&7
assert_rc "verification does not overwrite or close caller descriptor 7" "$?" 0
RIG_LOCK_PARENT_FD=9

verify_fails() {
    rig_lock_parent_verify >/dev/null 2>&1
    [ "$?" -ne 0 ]
}

echo "== incomplete, malformed, and mismatched claims fail closed =="
saved_nonce="$RIG_LOCK_PARENT_NONCE"
unset RIG_LOCK_PARENT_NONCE
verify_fails
assert_rc "a half-set identity is refused" "$?" 0
RIG_LOCK_PARENT_NONCE=ABCDEF0123456789abcdef0123456789
verify_fails
assert_rc "a nonce outside 32 lowercase hex characters is refused" "$?" 0
RIG_LOCK_PARENT_NONCE="$saved_nonce"
printf 'another-controller nonce=%s pithead test\n' "$RIG_LOCK_PARENT_NONCE" >"$RIG_LOCK_HOLDER"
verify_fails
assert_rc "a different holder actor is refused" "$?" 0
printf '%s nonce=%s pithead test\n' "$RIG_LOCK_PARENT_ACTOR" "$RIG_LOCK_PARENT_NONCE" >"$RIG_LOCK_HOLDER"

mv "$RIG_LOCK_HOLDER" "$WORK/real-holder"
ln -s "$WORK/real-holder" "$RIG_LOCK_HOLDER"
verify_fails
assert_rc "a symlink holder is refused" "$?" 0
rm "$RIG_LOCK_HOLDER"
mv "$WORK/real-holder" "$RIG_LOCK_HOLDER"

echo "== nested cleanup cannot erase its parent's holder =="
INT_DIR="$HERE/.." bash -c '
    source "$INT_DIR/lib.sh"
    source "$INT_DIR/lib/rig-key-ledger.sh"
    _RIG_LOCK_PARENT_VERIFIED=1
    rig_key_mark dash rig DONATION 0
    rig_key_clear dash rig DONATION
'
assert_eq "the parent holder survives the child ledger EXIT trap" "$([ -f "$RIG_LOCK_HOLDER" ] && echo yes)" yes

echo "== a matching breadcrumb never substitutes for a held flock =="
exec 9>&-
wait "$lease_child" 2>/dev/null || true
exec 8>&-
mv "$RIG_LOCK_FILE" "$WORK/real-lock"
ln -s "$WORK/real-lock" "$RIG_LOCK_FILE"
verify_fails
assert_rc "a symlink lock is refused" "$?" 0
rm "$RIG_LOCK_FILE"
mv "$WORK/real-lock" "$RIG_LOCK_FILE"
verify_fails
assert_rc "a free lock is refused even when the holder still matches" "$?" 0

echo "selftest-parent-lock: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ] || exit 1
