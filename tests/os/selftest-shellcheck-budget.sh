#!/usr/bin/env bash
set -Eeuo pipefail

git_vars_text=$(git rev-parse --local-env-vars)
mapfile -t git_vars <<<"$git_vars_text"
unset "${git_vars[@]}"

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
: "${TMPDIR:=/tmp}"
T=$(mktemp -d "$TMPDIR/shellcheck-budget'q.XXXXXX")
trap 'rm -rf "$T"' EXIT

guard="$ROOT/scripts/lint/shellcheck-budget.py"
label="$T/slow-file.sh"

fail() {
    printf 'selftest-shellcheck-budget: FAIL: %s\n' "$*" >&2
    exit 1
}

python3 "$guard" 30 "$label" true || fail 'a command inside the budget must pass through'

rc=0
python3 "$guard" 30 "$label" sh -c 'exit 3' || rc=$?
[ "$rc" -eq 3 ] || fail "a command failing inside the budget must keep its status, got $rc"

start=$SECONDS
rc=0
out=$(python3 "$guard" 1 "$label" sleep 45678 2>&1) || rc=$?
elapsed=$((SECONDS - start))
[ "$rc" -ne 0 ] || fail 'a command past the budget must fail'
[ "$elapsed" -lt 10 ] || fail "a past-budget command was still running after ${elapsed}s"
! pgrep -f 'sleep 45678' >/dev/null || fail 'the past-budget command was not killed'
grep -Fq "$label" <<<"$out" || fail 'the budget failure must name the file'
grep -Fq 'budget' <<<"$out" || fail 'the budget failure must name the budget'
grep -Fq 'source=/dev/null' <<<"$out" || fail 'the budget failure must point at the source hint'

if [ -r /proc/self/status ]; then
    hold='import sys, time; held = b"x" * (256 << 20); time.sleep(float(sys.argv[1]))'
    start=$SECONDS
    rc=0
    out=$(SHELLCHECK_FILE_MEMORY_MIB=64 python3 "$guard" 60 "$label" python3 -c "$hold" 45 2>&1) || rc=$?
    elapsed=$((SECONDS - start))
    [ "$rc" -eq 1 ] || fail "a file past the memory limit must fail, got $rc"
    [ "$elapsed" -lt 10 ] || fail "a file past the memory limit was still running after ${elapsed}s"
    grep -Fq "$label" <<<"$out" || fail 'the memory failure must name the file'
    grep -Fq 'past its 64 MiB budget' <<<"$out" || fail 'the memory failure must name the limit'
    grep -Fq 'source=/dev/null' <<<"$out" || fail 'the memory failure must point at the source hint'
    SHELLCHECK_FILE_MEMORY_MIB=1024 python3 "$guard" 60 "$label" python3 -c "$hold" 0.5 || fail 'a file under the memory limit must pass'
    SHELLCHECK_FILE_MEMORY_MIB=64 python3 "$guard" 60 pithead python3 -c "$hold" 0.5 || fail 'the generated CLI must have no memory limit'
    rc=0
    out=$(SHELLCHECK_FILE_MEMORY_MIB=64 python3 "$guard" 60 "$label" python3 -c "$hold" 0 2>&1) || rc=$?
    [ "$rc" -eq 1 ] || fail "a short-lived file past the memory limit must fail, got $rc"
    grep -Fq 'past its 64 MiB budget' <<<"$out" || fail 'the short-lived memory failure must name the limit'

    with_peak() {
        SHELLCHECK_FILE_MEMORY_MIB="$1" python3 -I - "$guard" "$label" "$2" <<'EOF'
import os
import runpy
import sys
import types

guard, name, peak = sys.argv[1], sys.argv[2], int(sys.argv[3])
wait4 = os.wait4


def finished(pid, _options):
    pid, status, _usage = wait4(pid, 0)
    return pid, status, types.SimpleNamespace(ru_maxrss=peak)


os.wait4 = finished
sys.exit(runpy.run_path(guard)["main"](["30", name, "true"]))
EOF
    }
    for case in '64 64' ':3584'; do
        setting=${case%[ :]*}
        mib=${case#*[ :]}
        with_peak "$setting" $((mib * 1024)) || fail "a peak at the $mib MiB limit must pass"
        rc=0
        out=$(with_peak "$setting" $((mib * 1024 + 1)) 2>&1) || rc=$?
        [ "$rc" -eq 1 ] || fail "a peak just past the $mib MiB limit must fail, got $rc"
        grep -Fq "past its $mib MiB budget" <<<"$out" || fail "a peak just past the limit must name $mib MiB"
    done

    rc=0
    out=$(
        python3 -I - "$guard" "$label" 2>&1 <<'EOF'
import os
import runpy
import sys
import time

guard, name = sys.argv[1], sys.argv[2]
wait4 = os.wait4
calls = []


def exits_after_the_first_look(pid, options):
    calls.append(pid)
    if len(calls) > 1:
        return wait4(pid, options)
    os.waitid(os.P_PID, pid, os.WEXITED | os.WNOWAIT)
    time.sleep(1.1)
    return 0, 0, None


os.wait4 = exits_after_the_first_look
sys.exit(runpy.run_path(guard)["main"](["1", name, "true"]))
EOF
    ) || rc=$?
    [ "$rc" -eq 1 ] || fail "a file that exits as it passes the budget must fail, got $rc"
    grep -Fq "lint-sh: $label held the pinned shellcheck past its 1 second budget" <<<"$out" || fail 'a file that exits as it passes the budget must be named'
else
    printf 'selftest-shellcheck-budget: SKIP: no /proc here, so the memory limit is not checked\n'
fi

rc=0
out=$(python3 "$guard" 30 "$label" sh -c 'kill -9 $$' 2>&1) || rc=$?
[ "$rc" -eq 137 ] || fail "a killed command must keep the signal status, got $rc"
grep -Fq "$label: the pinned shellcheck was killed by signal 9" <<<"$out" || fail 'a killed command must be named'
grep -Fq '30 second' <<<"$out" || fail 'a killed command must name the budget'

rc=0
python3 "$guard" 0 "$label" true >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "a zero budget must be refused, got $rc"
rc=0
python3 "$guard" "$label" true >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "a missing budget must be refused, got $rc"
rc=0
SHELLCHECK_FILE_MEMORY_MIB=0 python3 "$guard" 30 "$label" true >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "a zero memory limit must be refused, got $rc"
rc=0
SHELLCHECK_FILE_MEMORY_MIB=9223372036854775808 python3 "$guard" 30 "$label" true >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "an out-of-range memory limit must be refused, got $rc"

SC_PIN=$(make -s --no-print-directory -C "$ROOT" print-shellcheck-version)
SHFMT_PIN=$(make -s --no-print-directory -C "$ROOT" print-shfmt-version)
SC_CALLS="$T/calls"
export SC_PIN SHFMT_PIN SC_CALLS
calls=$SC_CALLS
fakebin="$T/bin"
repo="$T/repo"
mkdir -p "$fakebin" "$repo/scripts/lint" "$repo/tests/os/legs" "$repo/tests/stack"
cat >"$fakebin/shellcheck" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
    printf 'ShellCheck\nversion: %s\n' "$SC_PIN"
    exit 0
fi
record=$(printf '%s\x1f' "$@")
printf '%s\n' "$record" >>"$SC_CALLS"
[ "${!#}" != "${SC_SLOW:-}" ] || exec sleep 45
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
cp "$guard" "$repo/scripts/lint/"
fixture_dir=tests/os
odd='tests/os/odd name;touch INJECTED.sh'
for f in pithead tests/os/run.sh tests/stack/run.sh $fixture_dir/peer.sh $fixture_dir/legs/leg.sh; do
    printf '#!/usr/bin/env bash\n' >"$repo/$f"
done
git -C "$repo" init -q
git -C "$repo" add -A
printf '#!/usr/bin/env bash\n' >"$repo/$odd"
: >"$calls"
PATH="$fakebin:$PATH" make -s -C "$repo" -o pithead lint-sh >"$T/make.out" 2>&1 || fail "make lint-sh with recording shellcheck failed: $(tail -5 "$T/make.out" | tr -d '\000')"

[ ! -e "$repo/INJECTED.sh" ] || fail 'a filename with shell punctuation ran as a command'
calls_for() {
    grep -F -x -c -- "$1" "$calls" || true
}
us=$'\x1f'
[ "$(grep -c "${us}tests/os/run.sh${us}\$" "$calls")" -eq 1 ] || fail "tests/os/run.sh must be checked exactly once: $(tr "$us" ' ' <"$calls")"
[ "$(calls_for "--severity=warning${us}tests/os/run.sh${us}")" -eq 1 ] || fail 'tests/os/run.sh must be checked without -x'
[ "$(grep -c "${us}tests/stack/run.sh${us}\$" "$calls")" -eq 1 ] || fail 'tests/stack/run.sh must be checked exactly once'
[ "$(calls_for "--severity=warning${us}tests/stack/run.sh${us}")" -eq 1 ] || fail 'tests/stack/run.sh must be checked without -x'
[ "$(calls_for "-x${us}--severity=warning${us}$fixture_dir/peer.sh${us}")" -eq 1 ] || fail 'a tests/os peer must keep -x'
[ "$(calls_for "-x${us}--severity=warning${us}$fixture_dir/legs/leg.sh${us}")" -eq 1 ] || fail 'a nested tests/os file must keep -x'
[ "$(calls_for "-x${us}--severity=warning${us}${odd}${us}")" -eq 1 ] || fail 'a filename with spaces and punctuation must stay one argument'

rc=0
SC_SLOW=tests/stack/run.sh PATH="$fakebin:$PATH" make -s -C "$repo" -o pithead lint-sh SHELLCHECK_FILE_BUDGET=5 >"$T/slow.out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail 'tests/stack/run.sh must be held to the budget'
grep -Fq 'lint-sh: tests/stack/run.sh held the pinned shellcheck past its 5 second budget' "$T/slow.out" || fail 'the tests/stack/run.sh budget failure must name the file'

printf 'selftest-shellcheck-budget: PASS\n'
