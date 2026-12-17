#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

# shellcheck source=tests/stack/lib.sh
source "$ROOT/tests/stack/lib.sh"
# shellcheck source=tests/stack/lib/caddy-adapt-gate.sh
source "$ROOT/tests/stack/lib/caddy-adapt-gate.sh"

mk_tmpdir GATE_TMP
trap 'rm -rf "$SANDBOX" "$GATE_TMP"' EXIT

FAKEDOCKER="$GATE_TMP/fake-docker"
cat >"$FAKEDOCKER" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CADDY_TEST_CALL_LOG"
case "$1" in
pull)
    if [ -n "${CADDY_TEST_PULL_ERR:-}" ]; then
        printf '%s\n' "$CADDY_TEST_PULL_ERR" >&2
    fi
    exit "${CADDY_TEST_PULL_RC:-0}"
    ;;
run)
    if [ -n "${CADDY_TEST_RUN_OUT:-}" ]; then
        printf '%s\n' "$CADDY_TEST_RUN_OUT"
    fi
    if [ -n "${CADDY_TEST_RUN_ERR:-}" ]; then
        printf '%s\n' "$CADDY_TEST_RUN_ERR" >&2
    fi
    exit "${CADDY_TEST_RUN_RC:-0}"
    ;;
*) exit 64 ;;
esac
STUB
chmod +x "$FAKEDOCKER"

printf 'https://example.invalid {\n    reverse_proxy 127.0.0.1:8000\n}\n' >"$GATE_TMP/target"
printf '{"level":"info"}\n' >"$GATE_TMP/adapted.json"

gate_reset() {
    CADDY_TEST_RUN_OUT=""
    CADDY_TEST_RUN_ERR=""
    CADDY_TEST_PULL_ERR=""
    if [ -n "$2" ]; then
        CADDY_TEST_RUN_ERR="$(cat "$2")"
    fi
    export CADDY_TEST_RUN_OUT CADDY_TEST_RUN_ERR CADDY_TEST_PULL_ERR
    : >"$GATE_TMP/attempted.log"
    : >"$GATE_TMP/adapted.log"
    : >"$GATE_TMP/failed.log"
    : >"$GATE_TMP/unchecked.log"
    : >"$GATE_TMP/environment.log"
    : >"$GATE_TMP/adapt-stderr.log"
    : >"$GATE_TMP/calls.log"
    rm -f "$GATE_TMP"/gate-*.1 "$GATE_TMP"/gate-*.2 "$GATE_TMP"/gate-*.3
    export CADDY_TEST_DOCKER="$FAKEDOCKER"
    export CADDY_TEST_IMAGE='caddy:2.11.2@sha256:0000000000000000000000000000000000000000000000000000000000000000'
    export CADDY_TEST_TMP="$GATE_TMP"
    export CADDY_TEST_ATTEMPT_LOG="$GATE_TMP/attempted.log"
    export CADDY_TEST_ADAPT_LOG="$GATE_TMP/adapted.log"
    export CADDY_TEST_FAILURE_LOG="$GATE_TMP/failed.log"
    export CADDY_TEST_UNCHECKED_LOG="$GATE_TMP/unchecked.log"
    export CADDY_TEST_ENV_LOG="$GATE_TMP/environment.log"
    export CADDY_TEST_STDERR_LOG="$GATE_TMP/adapt-stderr.log"
    export CADDY_TEST_CALL_LOG="$GATE_TMP/calls.log"
    export CADDY_TEST_RUN_RC="$1"
    export CADDY_TEST_PULL_RC=0
    CADDY_TEST_GATE_READY=1
    CADDY_TEST_GATE_REASON=""
}
n_lines() { grep -c . "$1" || true; }
n_calls() { grep -c "^$1 " "$GATE_TMP/calls.log" || true; }
count_gate_rc() {
    local rc=0
    caddy_adapt_gate_count_gate >/dev/null 2>&1 || rc=$?
    printf '%s\n' "$rc"
}

echo "== the classifier reads the exit code and the stderr text into three classes =="
: >"$GATE_TMP/run-err"
assert_eq "a zero exit is an adapt" "$(caddy_adapt_gate_classify 0 "$GATE_TMP/run-err")" "adapt"
assert_eq "exit 125 with no docker signature is a runtime refusal" \
    "$(caddy_adapt_gate_classify 125 "$GATE_TMP/run-err")" "runtime"
printf 'Error: adapting configuration: unrecognized global option\n' >"$GATE_TMP/run-err"
assert_eq "a Caddy error at a non-zero exit is a reject" \
    "$(caddy_adapt_gate_classify 1 "$GATE_TMP/run-err")" "reject"

echo "== the gate retries a docker runtime refusal and never reads it as a Caddy reject =="
printf 'Error response from daemon: failed to connect to the docker API\n' >"$GATE_TMP/run-err"
gate_reset 125 "$GATE_TMP/run-err"
gate_rc=0
caddy_adapt_gate_adapt "$GATE_TMP/target" || gate_rc=$?
assert_eq "a runtime refusal is retried exactly once" "$(n_calls run)" "2"
assert_eq "the gate returns 0 so the render row keeps its own verdict" "$gate_rc" "0"
assert_eq "nothing is recorded as a Caddy reject" "$(n_lines "$GATE_TMP/failed.log")" "0"
assert_eq "the render is recorded as unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "1"
assert_contains "the unchecked reason names docker, not Caddy" "$(cat "$GATE_TMP/environment.log")" "docker could not run the pinned image"
assert_contains "docker's stderr reaches the failure log" "$(cat "$GATE_TMP/adapt-stderr.log")" "failed to connect to the docker API"
assert_contains "the failure log names the exit code and the class" "$(cat "$GATE_TMP/adapt-stderr.log")" "exit 125, class runtime"

echo "== a docker refusal that does not exit 125 is still not read as a Caddy reject =="
printf 'Error response from daemon: toomanyrequests: too many failed login attempts\n' >"$GATE_TMP/run-err"
gate_reset 1 "$GATE_TMP/run-err"
gate_rc=0
caddy_adapt_gate_adapt "$GATE_TMP/target" || gate_rc=$?
assert_eq "the refusal is retried rather than failed on the first attempt" "$(n_calls run)" "2"
assert_eq "and the gate still returns 0 for it" "$gate_rc" "0"
assert_eq "with no Caddy reject recorded" "$(n_lines "$GATE_TMP/failed.log")" "0"
assert_eq "and the render left unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "1"
assert_contains "the failure log names the class" "$(cat "$GATE_TMP/adapt-stderr.log")" "class runtime"

echo "== an exit 125 whose stderr carries no docker signature is still not a Caddy reject =="
: >"$GATE_TMP/run-err"
gate_reset 125 "$GATE_TMP/run-err"
gate_rc=0
caddy_adapt_gate_adapt "$GATE_TMP/target" || gate_rc=$?
assert_eq "the exit code alone is enough to retry it" "$(n_calls run)" "2"
assert_eq "and the gate still returns 0 for it" "$gate_rc" "0"
assert_eq "with no Caddy reject invented for it" "$(n_lines "$GATE_TMP/failed.log")" "0"
assert_eq "and the render left unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "1"
assert_contains "the unchecked reason still names docker" "$(cat "$GATE_TMP/environment.log")" "docker could not run the pinned image"

echo "== the gate retains a registry refusal instead of dropping the message =="
printf 'toomanyrequests: too many failed login attempts\n' >"$GATE_TMP/run-err"
gate_reset 125 "$GATE_TMP/run-err"
gate_rc=0
caddy_adapt_gate_adapt "$GATE_TMP/target" || gate_rc=$?
assert_eq "a registry refusal at run time is still a runtime refusal" "$(n_calls run)" "2"
assert_eq "and the gate still returns 0 for it" "$gate_rc" "0"
assert_contains "the registry message is retained, not swallowed" "$(cat "$GATE_TMP/adapt-stderr.log")" "toomanyrequests"

echo "== the gate fails on a Caddy reject and never retries one =="
printf 'Error: adapting configuration: unrecognized global option\n' >"$GATE_TMP/run-err"
gate_reset 1 "$GATE_TMP/run-err"
gate_rc=0
caddy_adapt_gate_adapt "$GATE_TMP/target" || gate_rc=$?
assert_eq "a Caddy reject is tried once, not retried" "$(n_calls run)" "1"
assert_eq "a Caddy reject fails the gate" "$gate_rc" "1"
assert_eq "a Caddy reject is recorded as a reject" "$(n_lines "$GATE_TMP/failed.log")" "1"
assert_eq "and never as unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "0"
assert_contains "Caddy's stderr reaches the failure log" "$(cat "$GATE_TMP/adapt-stderr.log")" "unrecognized global option"
assert_contains "the failure log names the class" "$(cat "$GATE_TMP/adapt-stderr.log")" "class reject"
assert_contains "the reject log names the file Caddy rejected" "$(cat "$GATE_TMP/failed.log")" "$GATE_TMP/target"

echo "== the gate treats an empty adapt output as a reject, not a silent pass =="
gate_reset 0 ""
gate_rc=0
caddy_adapt_gate_adapt "$GATE_TMP/target" || gate_rc=$?
assert_eq "an empty adapt output fails the gate" "$gate_rc" "1"
assert_eq "with no retry" "$(n_calls run)" "1"
assert_eq "and the reject is logged" "$(n_lines "$GATE_TMP/failed.log")" "1"

echo "== the gate adapts a good render and logs it once =="
gate_reset 0 ""
CADDY_TEST_RUN_OUT="$(cat "$GATE_TMP/adapted.json")"
export CADDY_TEST_RUN_OUT
gate_rc=1
caddy_adapt_gate_adapt "$GATE_TMP/target" && gate_rc=0
assert_eq "a non-empty adapt output passes the gate" "$gate_rc" "0"
assert_eq "and is recorded as adapted" "$(n_lines "$GATE_TMP/adapted.log")" "1"
assert_contains "the adapted log names the file that was checked" "$(cat "$GATE_TMP/adapted.log")" "$GATE_TMP/target"
assert_eq "with no reject logged" "$(n_lines "$GATE_TMP/failed.log")" "0"
assert_eq "and nothing unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "0"
assert_eq "exactly one docker run was made" "$(n_calls run)" "1"

echo "== the count gate refuses a run that checked nothing, skipped a file or hit a reject =="
gate_reset 0 ""
assert_eq "a run that rendered nothing is not a pass" "$(count_gate_rc)" "1"
printf '%s\n' "$GATE_TMP/target" >>"$GATE_TMP/attempted.log"
printf '%s\n' "$GATE_TMP/target" >>"$GATE_TMP/adapted.log"
assert_eq "every attempt adapted is a pass" "$(count_gate_rc)" "0"
printf '%s\n' "$GATE_TMP/other" >>"$GATE_TMP/attempted.log"
assert_eq "an attempt that was never adapted is not a pass" "$(count_gate_rc)" "1"
: >"$GATE_TMP/attempted.log"
printf '%s\n' "$GATE_TMP/target" >>"$GATE_TMP/attempted.log"
printf '%s\n' "$GATE_TMP/target" >>"$GATE_TMP/unchecked.log"
assert_eq "a render checked by neither path fails even when the two counts agree" "$(count_gate_rc)" "1"
: >"$GATE_TMP/unchecked.log"
printf '%s\n' "$GATE_TMP/target" >>"$GATE_TMP/failed.log"
assert_eq "a Caddy reject fails even when the two counts agree" "$(count_gate_rc)" "1"
assert_contains "the refusal counts what was adapted, attempted, rejected and unchecked" \
    "$(caddy_adapt_gate_count_gate 2>&1 >/dev/null)" "1 of 1 generated files (1 rejected, 0 unchecked)"

echo "== the gate acquires the image once, before any render, and fails loudly =="
gate_reset 0 ""
printf 'unauthorized: incorrect username or password\n' >"$GATE_TMP/pull-err"
export CADDY_TEST_PULL_RC=1
CADDY_TEST_PULL_ERR="$(cat "$GATE_TMP/pull-err")"
export CADDY_TEST_PULL_ERR
pull_rc=0
caddy_adapt_gate_prepare || pull_rc=$?
assert_eq "a refused pull fails the preflight" "$pull_rc" "1"
assert_eq "the preflight is bounded to three attempts" "$(n_calls pull)" "3"
assert_eq "the gate is left not ready" "$CADDY_TEST_GATE_READY" "0"
assert_contains "the registry refusal is retained in the failure log" "$(cat "$GATE_TMP/adapt-stderr.log")" "unauthorized: incorrect username or password"
assert_contains "the failure log names the attempt and the exit code" "$(cat "$GATE_TMP/adapt-stderr.log")" "attempt 3 of 3 exited 1"

gate_reset 0 ""
pull_rc=0
caddy_adapt_gate_prepare || pull_rc=$?
assert_eq "a pull that succeeds leaves the gate ready" "$pull_rc" "0"
assert_eq "and exactly one pull was made" "$(n_calls pull)" "1"
CADDY_TEST_RUN_OUT="$(cat "$GATE_TMP/adapted.json")"
export CADDY_TEST_RUN_OUT
gate_rc=1
caddy_adapt_gate_adapt "$GATE_TMP/target" && gate_rc=0
assert_eq "renders still adapt once the image is present" "$gate_rc" "0"

gate_reset 0 ""
export CADDY_TEST_PULL_RC=1
pull_rc=0
caddy_adapt_gate_prepare || pull_rc=$?
CADDY_TEST_GATE_READY=0
CADDY_TEST_GATE_REASON="docker could not pull the pinned Caddy image (attempt 3 of 3, exit 1)"
gate_rc=1
caddy_adapt_gate_adapt "$GATE_TMP/target" && gate_rc=0
assert_eq "a not-ready gate records the render as unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "1"
assert_eq "and returns 0 so the render row keeps its own verdict" "$gate_rc" "0"
assert_eq "with no Caddy reject invented for it" "$(n_lines "$GATE_TMP/failed.log")" "0"
assert_contains "the environment log says why the render went unchecked" "$(cat "$GATE_TMP/environment.log")" "could not pull the pinned Caddy image"

echo "== the instrumented CLI records every render and passes a Caddy reject through =="
generate_caddyfile() { printf 'https://example.invalid {\n}\n' >"${1:-Caddyfile}"; }
caddy_adapt_gate_install_override
renamed_once="$(declare -f _generate_caddyfile_unchecked)"
caddy_adapt_gate_install_override
assert_eq "a second install leaves the renamed render alone instead of nesting it in itself" \
    "$(declare -f _generate_caddyfile_unchecked)" "$renamed_once"

gate_reset 0 ""
CADDY_TEST_RUN_OUT="$(cat "$GATE_TMP/adapted.json")"
export CADDY_TEST_RUN_OUT
_generate_caddyfile_unchecked() { printf 'https://example.invalid {\n}\n' >"$1"; }
gate_rc=0
generate_caddyfile "$GATE_TMP/target" || gate_rc=$?
assert_eq "the override passes a good render through" "$gate_rc" "0"
assert_eq "and records the attempt" "$(n_lines "$GATE_TMP/attempted.log")" "1"
assert_contains "the attempt log names the file that was rendered" "$(cat "$GATE_TMP/attempted.log")" "$GATE_TMP/target"
assert_eq "plus the adapt" "$(n_lines "$GATE_TMP/adapted.log")" "1"

printf 'Error: adapting configuration: unrecognized global option\n' >"$GATE_TMP/run-err"
gate_reset 1 "$GATE_TMP/run-err"
_generate_caddyfile_unchecked() { printf 'https://example.invalid {\n}\n' >"$1"; }
gate_rc=0
generate_caddyfile "$GATE_TMP/target" || gate_rc=$?
assert_eq "the override fails the gate on a Caddy reject" "$gate_rc" "1"
assert_eq "and still records the attempt, so the count gate sees it" "$(n_lines "$GATE_TMP/attempted.log")" "1"
assert_eq "with the reject logged" "$(n_lines "$GATE_TMP/failed.log")" "1"
assert_eq "and nothing unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "0"

printf 'Error response from daemon: toomanyrequests: too many failed login attempts\n' >"$GATE_TMP/run-err"
gate_reset 125 "$GATE_TMP/run-err"
_generate_caddyfile_unchecked() { printf 'https://example.invalid {\n}\n' >"$1"; }
gate_rc=0
generate_caddyfile "$GATE_TMP/target" || gate_rc=$?
assert_eq "the override passes a docker runtime refusal through as a pass" "$gate_rc" "0"
assert_eq "and records the attempt" "$(n_lines "$GATE_TMP/attempted.log")" "1"
assert_eq "with the render unchecked, not rejected" "$(n_lines "$GATE_TMP/unchecked.log")" "1"
assert_eq "and nothing recorded as a Caddy reject" "$(n_lines "$GATE_TMP/failed.log")" "0"

gate_reset 0 ""
_generate_caddyfile_unchecked() { return 7; }
gate_rc=0
generate_caddyfile "$GATE_TMP/target" || gate_rc=$?
assert_eq "a render that fails keeps its own exit status" "$gate_rc" "7"
assert_eq "and no adapt is attempted for it" "$(n_calls run)" "0"
assert_eq "and nothing is recorded as attempted" "$(n_lines "$GATE_TMP/attempted.log")" "0"
assert_eq "and nothing is recorded as unchecked" "$(n_lines "$GATE_TMP/unchecked.log")" "0"

echo "== a reject whose text carries a docker signature is still refused, by the count gate =="
printf 'toomanyrequests: too many failed login attempts\n' >"$GATE_TMP/run-err"
gate_reset 1 "$GATE_TMP/run-err"
_generate_caddyfile_unchecked() { printf 'https://example.invalid {\n}\n' >"$1"; }
gate_rc=0
generate_caddyfile "$GATE_TMP/target" || gate_rc=$?
assert_eq "the signature promotes the exit to a runtime refusal, so the wrapper returns 0" "$gate_rc" "0"
assert_eq "and the render is left unchecked rather than silently passed" "$(n_lines "$GATE_TMP/unchecked.log")" "1"
assert_eq "the count gate is what refuses the run" "$(count_gate_rc)" "1"

echo "PASS: caddy adapt gate classification (#4808) — $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
