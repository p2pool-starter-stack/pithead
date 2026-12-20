#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
: "${TMPDIR:=/tmp}"
T=$(mktemp -d "$TMPDIR/shellcheck-budget'q.XXXXXX")
trap 'rm -rf "$T"' EXIT

guard="$ROOT/scripts/lint/shellcheck-budget.sh"
label="$T/slow-file.sh"

fail() {
    printf 'selftest-shellcheck-budget: FAIL: %s\n' "$*" >&2
    exit 1
}

bash "$guard" 30 "$label" true || fail 'a command inside the budget must pass through'

rc=0
bash "$guard" 30 "$label" sh -c 'exit 3' || rc=$?
[ "$rc" -eq 3 ] || fail "a command failing inside the budget must keep its status, got $rc"

start=$SECONDS
rc=0
out=$(bash "$guard" 1 "$label" sleep 45678 2>&1) || rc=$?
elapsed=$((SECONDS - start))
[ "$rc" -ne 0 ] || fail 'a command past the budget must fail'
[ "$elapsed" -lt 10 ] || fail "a past-budget command was still running after ${elapsed}s"
! pgrep -f 'sleep 45678' >/dev/null || fail 'the past-budget command was not killed'
grep -Fq "$label" <<<"$out" || fail 'the budget failure must name the file'
grep -Fq 'budget' <<<"$out" || fail 'the budget failure must name the budget'
grep -Fq 'source=/dev/null' <<<"$out" || fail 'the budget failure must point at the source hint'

rc=0
bash "$guard" 0 "$label" true >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "a zero budget must be refused, got $rc"
rc=0
bash "$guard" "$label" true >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "a missing budget must be refused, got $rc"

SC_PIN=$(make -s -C "$ROOT" print-shellcheck-version)
SHFMT_PIN=$(make -s -C "$ROOT" print-shfmt-version)
SC_CALLS="$T/calls"
export SC_PIN SHFMT_PIN SC_CALLS
calls=$SC_CALLS
fakebin="$T/bin"
repo="$T/repo"
caller="$T/caller"
mkdir -p "$fakebin" "$repo/scripts/lint" "$repo/tests/os/legs" "$caller"
cat >"$fakebin/shellcheck" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
    printf 'ShellCheck\nversion: %s\n' "$SC_PIN"
    exit 0
fi
record=$(printf '%s\x1f' "$@")
printf '%s\n' "$record" >>"$SC_CALLS"
EOF
cat >"$fakebin/shfmt" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
    printf 'v%s\n' "$SHFMT_PIN"
fi
exit 0
EOF
chmod +x "$fakebin/shellcheck" "$fakebin/shfmt"
cp "$ROOT/Makefile" "$repo/Makefile"
cp "$guard" "$repo/scripts/lint/shellcheck-budget.sh"
fixture_dir=tests/os
odd='tests/os/odd name;touch INJECTED.sh'
for f in pithead tests/os/run.sh $fixture_dir/peer.sh $fixture_dir/legs/leg.sh; do
    printf '#!/usr/bin/env bash\n' >"$repo/$f"
done
printf 'caller\n' >"$caller/tracked"
git -C "$caller" init -q
git -C "$caller" add tracked
printf 'stray\n' >"$caller/untracked"
cp "$caller/.git/index" "$T/caller-index"
export GIT_DIR="$caller/.git" GIT_WORK_TREE="$caller" GIT_INDEX_FILE="$caller/.git/index"
while IFS= read -r git_var; do
    unset "$git_var"
done < <(git rev-parse --local-env-vars)
git -C "$repo" init -q
git -C "$repo" add -A
printf '#!/usr/bin/env bash\n' >"$repo/$odd"
: >"$calls"
PATH="$fakebin:$PATH" make -s -C "$repo" -o pithead lint-sh >"$T/make.out" 2>&1 || fail "make lint-sh with recording shellcheck failed: $(tail -5 "$T/make.out" | tr -d '\000')"

cmp -s "$T/caller-index" "$caller/.git/index" || fail "the fixture changed the caller's git index"
[ ! -e "$repo/INJECTED.sh" ] || fail 'a filename with shell punctuation ran as a command'
calls_for() {
    grep -F -x -c -- "$1" "$calls" || true
}
us=$'\x1f'
[ "$(grep -c "${us}tests/os/run.sh${us}\$" "$calls")" -eq 1 ] || fail "tests/os/run.sh must be checked exactly once: $(tr "$us" ' ' <"$calls")"
[ "$(calls_for "--severity=warning${us}tests/os/run.sh${us}")" -eq 1 ] || fail 'tests/os/run.sh must be checked without -x'
[ "$(calls_for "-x${us}--severity=warning${us}$fixture_dir/peer.sh${us}")" -eq 1 ] || fail 'a tests/os peer must keep -x'
[ "$(calls_for "-x${us}--severity=warning${us}$fixture_dir/legs/leg.sh${us}")" -eq 1 ] || fail 'a nested tests/os file must keep -x'
[ "$(calls_for "-x${us}--severity=warning${us}${odd}${us}")" -eq 1 ] || fail 'a filename with spaces and punctuation must stay one argument'

printf 'selftest-shellcheck-budget: PASS\n'
