#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

# shellcheck source=tests/stack/lib.sh
source "$ROOT/tests/stack/lib.sh"
# shellcheck source=tests/stack/lib/caddy-adapt-gate.sh
source "$ROOT/tests/stack/lib/caddy-adapt-gate.sh"

mk_tmpdir GATE_TMP
trap 'rm -rf "$SANDBOX" "$GATE_TMP"' EXIT

mkdir -p "$GATE_TMP/bin" "$GATE_TMP/script"
cat >"$GATE_TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
FAKE_DOCKER_SCRIPT="${0%/*}/../script"
op="$1"
[ "$op" != image ] || op=inspect
case "$op $*" in
info* | volume* | rm*) exit 0 ;;
exec*" /proc/net/tcp "* | exec*" -O - "*) exit 0 ;;
exec*Host:* | exec*--post-data*) echo "  HTTP/1.1 404 Not Found" >&2 && exit 1 ;;
exec*) echo "  HTTP/1.1 204 No Content" >&2 && exit 0 ;;
esac
printf '%s\n' "$*" >>"$FAKE_DOCKER_SCRIPT/args"
case "$op $*" in
"run "*"caddy adapt"* | inspect* | pull*) ;;
*) exit 0 ;;
esac
printf '%s\n' "$op" >>"$FAKE_DOCKER_SCRIPT/calls"
n="$(grep -cx "$op" "$FAKE_DOCKER_SCRIPT/calls")"
step="$FAKE_DOCKER_SCRIPT/$op.$n"
[ -e "$step.rc" ] || step="$FAKE_DOCKER_SCRIPT/$op.default"
[ ! -e "$step.sleep" ] || exec sleep "$(cat "$step.sleep")"
[ "$op" != run ] || cat >/dev/null
[ ! -e "$step.out" ] || cat "$step.out"
[ ! -e "$step.err" ] || cat "$step.err" >&2
exit "$(cat "$step.rc")"
STUB
chmod +x "$GATE_TMP/bin/docker"

FAKE_DOCKER_SCRIPT="$GATE_TMP/script"
export CADDY_TEST_DOCKER="$GATE_TMP/bin/docker" CADDY_TEST_TMP="$GATE_TMP"
PINNED='docker.io/library/caddy:2.11.9@sha256:0000000000000000000000000000000000000000000000000000000000000000'
export CADDY_TEST_ATTEMPT_LOG="$GATE_TMP/attempted.log" CADDY_TEST_ADAPT_LOG="$GATE_TMP/adapted.log"
export CADDY_TEST_DIAGNOSTIC_LOG="$GATE_TMP/diagnostic.log"
printf 'https://example.invalid {\n}\n' >"$GATE_TMP/target"

REFUSAL='docker: Error response from daemon: toomanyrequests: too many failed login attempts'
COLLISION="{\"level\":\"error\",\"ts\":1.5,\"msg\":\"parsing caddyfile tokens for 'bind': unknown subdirective: admin, at -:3\"}"
UNKNOWN_DIRECTIVE='{"level":"error","ts":1.5,"msg":"-:2: unrecognized directive: toomanyrequests"}'

script() {
    printf '%s\n' "$2" >"$FAKE_DOCKER_SCRIPT/$1.rc"
    [ -z "${3:-}" ] || printf '%s\n' "$3" >"$FAKE_DOCKER_SCRIPT/$1.out"
    [ -z "${4:-}" ] || printf '%s\n' "$4" >"$FAKE_DOCKER_SCRIPT/$1.err"
}
reset() {
    rm -f "${FAKE_DOCKER_SCRIPT:?}"/*
    : >"$FAKE_DOCKER_SCRIPT/calls"
    export CADDY_TEST_IMAGE="$PINNED"
    : >"$CADDY_TEST_ATTEMPT_LOG"
    : >"$CADDY_TEST_ADAPT_LOG"
    : >"$CADDY_TEST_DIAGNOSTIC_LOG"
    : >"$GATE_TMP/deadlines"
    script inspect.default 1
    script pull.default 0
    script run.default 0 '{"admin":{"disabled":true}}'
}
timeout() {
    printf '%s\n' "${*:1:4}" >>"$GATE_TMP/deadlines"
    command timeout "$@"
}
calls() { grep -cx "$1" "$FAKE_DOCKER_SCRIPT/calls" || true; }
capture() {
    GATE_RC=0
    "$@" >"$GATE_TMP/output" 2>&1 || GATE_RC=$?
    GATE_OUT="$(cat "$GATE_TMP/output")"
}

echo "== the pinned image is acquired before any render =="
reset
script inspect.default 0
script pull.default 1 "" "$REFUSAL"
capture caddy_adapt_gate_prepare
assert_eq "a local pinned image needs no registry" "$GATE_RC/$(calls pull)" "0/0"
assert_eq "and is the one used" "$CADDY_TEST_IMAGE" "$PINNED"

reset
script inspect.2 0
capture caddy_adapt_gate_prepare
assert_eq "nor does a copy pulled from the mirror earlier" "$GATE_RC/$(calls pull)/$CADDY_TEST_IMAGE" "0/0/${PINNED/#docker.io/mirror.gcr.io}"

reset
capture caddy_adapt_gate_prepare
assert_eq "a missing image is pulled once" "$GATE_RC/$(calls pull)" "0/1"
assert_eq "from the mirror, by the pinned digest" "$(grep '^pull' "$FAKE_DOCKER_SCRIPT/args")/$CADDY_TEST_IMAGE" \
    "pull ${PINNED/#docker.io/mirror.gcr.io}/${PINNED/#docker.io/mirror.gcr.io}"
assert_eq "the local checks and the pull each get 120 seconds" "$(cat "$GATE_TMP/deadlines")" \
    "--kill-after=5 120 $CADDY_TEST_DOCKER image
--kill-after=5 120 $CADDY_TEST_DOCKER image
--kill-after=5 120 $CADDY_TEST_DOCKER pull"

reset
script pull.1 1 "" "$REFUSAL"
capture caddy_adapt_gate_prepare
assert_eq "a mirror refusal falls back to Docker Hub" "$GATE_RC/$(calls pull)/$CADDY_TEST_IMAGE" "0/2/$PINNED"
assert_contains "the recovered refusal is still recorded" "$(cat "$CADDY_TEST_DIAGNOSTIC_LOG")" "toomanyrequests"

reset
script pull.default 1 "" "$(seq -f 'layer progress %g' 1 60)"
script pull.3 1 "" "$(seq -f 'layer progress %g' 1 60)
incorrect username or password"
capture caddy_adapt_gate_prepare
assert_eq "a persistent refusal fails after three pulls" "$GATE_RC/$(calls pull)" "1/3"
assert_contains "the last pull's own message survives earlier noise" "$(cat "$CADDY_TEST_DIAGNOSTIC_LOG")" "incorrect username or password"
assert_contains "the diagnostic names the attempt and exit" "$(cat "$CADDY_TEST_DIAGNOSTIC_LOG")" "attempt 3 of 3 exited 1"

reset
printf '30\n' >"$FAKE_DOCKER_SCRIPT/pull.default.sleep"
capture caddy_adapt_gate_prepare 0.2
assert_eq "a stalled pull is cut off" "$GATE_RC/$(calls pull)" "1/3"
assert_contains "and says so" "$(cat "$CADDY_TEST_DIAGNOSTIC_LOG")" "no answer within 0.2s"

echo "== only a docker runtime failure is retried =="
reset
printf 'x\n' >"$CADDY_TEST_ATTEMPT_LOG"
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_eq "a good file is adapted in one run" "$GATE_RC/$(calls run)" "0/1"
assert_eq "and recorded" "$(cat "$CADDY_TEST_ADAPT_LOG")" "$GATE_TMP/target"
assert_eq "a run gets 60 seconds" "$(cat "$GATE_TMP/deadlines")" "--kill-after=5 60 $CADDY_TEST_DOCKER run"

reset
script run.default 0 '{"apps":{}}'
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_contains "a file that keeps the admin endpoint fails" "$GATE_RC $GATE_OUT" "Caddy keeps its admin endpoint (exit 0)"
assert_eq "and is not counted as adapted" "$GATE_RC/$(caddy_adapt_gate_line_count "$CADDY_TEST_ADAPT_LOG")" "1/0"

reset
script run.1 125 "" "$REFUSAL"
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_eq "exit 125 recovers on the second run" "$GATE_RC/$(calls run)" "0/2"
assert_eq "the recovered file counts as adapted" "$(caddy_adapt_gate_line_count "$CADDY_TEST_ADAPT_LOG")" "1"
assert_contains "the recovered failure is still recorded" "$(cat "$CADDY_TEST_DIAGNOSTIC_LOG")" "toomanyrequests"

reset
script run.default 125 "" "$REFUSAL"
capture env CADDY_TEST_GATE_RUN_ATTEMPTS=many CADDY_TEST_GATE_PULL_ATTEMPTS=many \
    timeout 20 bash -c 'source "$1"; caddy_adapt_gate_adapt "$2"' _ "$ROOT/tests/stack/lib/caddy-adapt-gate.sh" "$GATE_TMP/target"
assert_eq "a persistent runtime failure stops after two runs whatever the environment says" "$GATE_RC/$(calls run)" "1/2"
assert_contains "the message blames docker" "$GATE_OUT" "docker could not run the pinned image (exit 125)"
assert_contains "and carries docker's own text" "$GATE_OUT" "toomanyrequests"

reset
script run.default 1 "" "$UNKNOWN_DIRECTIVE"
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_eq "a rejection naming a registry word is not retried" "$GATE_RC/$(calls run)" "1/1"
assert_contains "it is reported as a rejection" "$GATE_OUT" "Caddy rejected the file (exit 1)"
assert_contains "with Caddy's own text" "$GATE_OUT" "unrecognized directive: toomanyrequests"

for case in "1::Error response from daemon: unexpected" "137::" "2::$UNKNOWN_DIRECTIVE" "127::" "0::"; do
    reset
    script run.1 "${case%%::*}" "" "${case#*::}"
    capture caddy_adapt_gate_adapt "$GATE_TMP/target"
    assert_eq "an exit without a Caddy verdict fails without a retry" "$GATE_RC/$(calls run)" "1/1"
    assert_contains "and is not called a rejection" "$GATE_OUT" "no verdict from Caddy (exit ${case%%::*})"
done

echo "== each failure prints its own diagnostic =="
reset
printf 'a\nb\n' >"$CADDY_TEST_ATTEMPT_LOG"
script run.1 125 "" "$(seq -f 'earlier noise %g' 1 100)"
script run.2 1 "" "$(seq -f '{"level":"warn","msg":"noise %g"}' 1 100)
$UNKNOWN_DIRECTIVE"
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_contains "a rejection after a retry shows Caddy's error" "$GATE_OUT" "unrecognized directive"
assert_contains "it names the render" "$GATE_OUT" "render 2 ($GATE_TMP/target)"
assert_not_contains "and not the earlier attempt's output" "$GATE_OUT" "earlier noise"

echo "== the collision check needs Caddy's own rejection =="
reset
script run.default 1 "" "$COLLISION"
capture caddy_adapt_gate_collision_check
assert_eq "the expected rejection passes" "$GATE_RC" "0"
assert_contains "and is announced" "$GATE_OUT" "✓ parser rejects"
for case in "137::" "1::" "125::$REFUSAL" "1::$UNKNOWN_DIRECTIVE"; do
    reset
    script run.default "${case%%::*}" "" "${case#*::}"
    capture caddy_adapt_gate_collision_check
    assert_eq "any other failure does not pass" "$GATE_RC" "1"
    assert_not_contains "nor announce a rejection" "$GATE_OUT" "✓"
done
reset
capture caddy_adapt_gate_collision_check
assert_contains "an accepted collision fails" "$GATE_RC $GATE_OUT" "1 FAIL: Caddy accepted"

echo "== diagnostics print known docker phrases and Caddy's record, nothing else =="
SENSITIVE='Error response from daemon: Get "https://planted-user:planted-pass@registry.planted.example/v2/?X-Amz-Signature=planted-sig": toomanyrequests
proxyconnect tcp: dial tcp 10.9.8.7:3128: connect: connection refused
lookup planted-proxy on 10.9.8.6:53: no such host
dial tcp [fd00:9::7]:443: i/o timeout
x509: certificate is valid for planted-proxy, not registry-1.docker.io
pull access denied for planted.example.net/caddy
{"password":"planted-pass","identitytoken":"planted-token"} AWSAccessKeyId=planted
Authorization: Basic planted'
for op in pull run; do
    reset
    script "$op.default" 125 "" "$SENSITIVE"
    if [ "$op" = pull ]; then
        capture caddy_adapt_gate_prepare
    else
        capture caddy_adapt_gate_adapt "$GATE_TMP/target"
    fi
    emitted="$GATE_OUT$(cat "$CADDY_TEST_DIAGNOSTIC_LOG")"
    for planted in planted 10.9.8 fd00; do
        assert_not_contains "a diagnostic drops credentials, hosts and addresses" "$emitted" "$planted"
    done
    for kept in toomanyrequests "connection refused" "no such host" "i/o timeout" "certificate is valid for" "access denied"; do
        assert_contains "and keeps the error class" "$emitted" "$kept"
    done
done
reset
script run.default 125 "" "planted unknown failure"
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_contains "unknown text is counted" "$GATE_OUT" "(1 stderr line(s); text outside known docker phrases is withheld)"
assert_not_contains "but not printed" "$GATE_OUT" "planted"
reset
printf '125\n' >"$FAKE_DOCKER_SCRIPT/run.default.rc"
printf 'Error response from daemon: planted cause' >"$FAKE_DOCKER_SCRIPT/run.default.err"
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_contains "a partly known message says that text was withheld" "$GATE_OUT" "Error response from daemon
    (1 stderr line(s); text outside known docker phrases is withheld)"
for cause in EOF "connection timed out" "server gave HTTP response" "Temporary failure in name resolution" "no basic auth credentials"; do
    reset
    script run.default 125 "" "Error response from daemon: Get \"https://planted.example/v2/\": $cause"
    capture caddy_adapt_gate_adapt "$GATE_TMP/target"
    assert_contains "a common registry failure keeps its class" "$GATE_OUT" "    $cause"
done
reset
script run.default 125 "" "docker: $(printf 'wrapped %.0s' $(seq 1 200)): permission denied"
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_contains "the cause at the end of a long line is printed" "$GATE_OUT" "permission denied"
for record in '{"level":"error","ts":1.5,"msg":"Caddyfile:2: unrecognized directive: foo"}' \
    '{"level":"error","ts":1.5,"msg":"-:2: unrecognized directive: foo"}'; do
    reset
    script run.default 1 "" "$record"
    capture caddy_adapt_gate_adapt "$GATE_TMP/target"
    assert_contains "Caddy's record keeps its line number" "$GATE_OUT" "    $record"
done
reset
script run.default 1 "" '{"level":"error","ts":1.5,"msg":"bad site 10.9.8.7 fd00:9::7 fd00:1:2:3:4:5:6:7 at -:3"}'
capture caddy_adapt_gate_adapt "$GATE_TMP/target"
assert_contains "but not an address" "$GATE_OUT" '"bad site [address] [address] [address] at -:3"'

echo "== the count gate needs every render adapted =="
reset
capture caddy_adapt_gate_count_gate
assert_eq "no render at all fails" "$GATE_RC" "1"
printf 'a\nb\n' >"$CADDY_TEST_ATTEMPT_LOG"
printf 'a\n' >"$CADDY_TEST_ADAPT_LOG"
capture caddy_adapt_gate_count_gate
assert_contains "a render that was not adapted fails" "$GATE_RC $GATE_OUT" "1 FAIL: Caddy adapted 1 of 2"
printf 'b\n' >>"$CADDY_TEST_ADAPT_LOG"
capture caddy_adapt_gate_count_gate
assert_eq "all adapted passes" "$GATE_RC" "0"

echo "== the instrumented render =="
reset
generate_caddyfile() { [ "$1" != "$GATE_TMP/broken" ] || return 7; }
caddy_adapt_gate_install_override
capture generate_caddyfile "$GATE_TMP/target"
assert_eq "a good render is attempted and adapted" \
    "$GATE_RC/$(caddy_adapt_gate_line_count "$CADDY_TEST_ATTEMPT_LOG")/$(calls run)" "0/1/1"
capture generate_caddyfile "$GATE_TMP/broken"
assert_eq "a failed render keeps its status and is not adapted" "$GATE_RC/$(calls run)" "7/1"

echo "== the #1246 rows replay their own render =="
cat >"$GATE_TMP/run-fragment" <<'RUN'
source "$1/tests/stack/lib.sh"
STACK="$2"
source "$1/tests/stack/appliance/test-appliance-caddyfile-optional-env.sh"
RUN
cat >"$GATE_TMP/failing-stack" <<'STACK_STUB'
generate_caddyfile() {
    echo "render-marker mode=${PITHEAD_APPLIANCE:-} onion=${DASHBOARD_ONION_ENABLED:-} docker=${DOCKER_HOST:-}${SSH_AUTH_SOCK:-}${XDG_RUNTIME_DIR:-} $(hostname -I) auth=${DASHBOARD_AUTH_HASH_B64:+set} ${BASH_SOURCE[0]##*/}"
    : "${DASHBOARD_AUTH_HASH_B64:-}"
    return 1
}
STACK_STUB
printf '#!/bin/sh\necho 10.9.8.7\n' >"$GATE_TMP/bin/hostname"
chmod +x "$GATE_TMP/bin/hostname"
printf 'inherited-file-marker\n' >"$GATE_TMP/inherited"
capture env PATH="$GATE_TMP/bin:$PATH" PITHEAD_APPLIANCE=1 DASHBOARD_ONION_ENABLED=true DOCKER_HOST=fake- SSH_AUTH_SOCK=dae XDG_RUNTIME_DIR=mon \
    CADDY_TEST_STDERR_LOG="$GATE_TMP/inherited" CADDY_TEST_DIAGNOSTIC_LOG="$GATE_TMP/inherited" \
    bash "$GATE_TMP/run-fragment" "$ROOT" "$GATE_TMP/failing-stack"
assert_contains "a failed row prints the render output, isolated from the host" "$GATE_OUT" "render-marker mode=0 onion= docker=fake-daemon 192.168.1.50"
assert_eq "each of the three rc rows prints its own render" \
    "$(grep -A1 -Fe "--- render output" "$GATE_TMP/output" | sed -n 's/.*192.168.1.50 //p')" "auth= failing-stack
auth=set failing-stack
auth=set pithead-mutant"
assert_not_contains "no discovered host address is printed" "$GATE_OUT" "10.9.8.7"
assert_not_contains "no inherited file is printed" "$GATE_OUT" "inherited-file-marker"

reset
script run.default 125 "" "$REFUSAL"
{
    cat "$ROOT/pithead" "$ROOT/tests/stack/lib/caddy-adapt-gate.sh"
    echo caddy_adapt_gate_install_override
} >"$GATE_TMP/gated-stack"
chmod +x "$GATE_TMP/gated-stack"
capture bash "$GATE_TMP/run-fragment" "$ROOT" "$GATE_TMP/gated-stack"
row="${GATE_OUT#*✗*survives a .env}"
assert_contains "a refused run reddens the row with docker's message under it" "${row%%it renders a real Caddyfile*}" "toomanyrequests"

echo "== the whole gate, with one render per suite =="
mkdir -p "$GATE_TMP/tree/tests"
for entry in "$ROOT"/*; do
    [ "${entry##*/}" = tests ] || ln -s "$entry" "$GATE_TMP/tree/"
done
cp -R "$ROOT/tests/stack" "$GATE_TMP/tree/tests/stack"
SUITES=(dashboard/test-dashboard dashboard/test-dashboard-onion dashboard/test-dashboard-login
    appliance/test-appliance-caddyfile-optional-env appliance/test-appliance-identity)
for suite in "${SUITES[@]}"; do
    cat >"$GATE_TMP/tree/tests/stack/$suite.sh" <<'SUITE'
(
    cd "$SANDBOX" && source "$STACK"
    set +e
    HOST_IP=box.lan DASHBOARD_SECURE=true generate_caddyfile
) >/dev/null 2>&1
case "$1" in *"/${RED_SUITE:-none}.sh") bad "planted row" "planted" ;; *) ok "planted row" ;; esac
SUITE
done
whole_gate() {
    reset
    script run.1 1 "" "$COLLISION"
    [ "$#" -eq 0 ] || "$@"
    capture env PATH="$GATE_TMP/bin:$PATH" RED_SUITE="${RED_SUITE:-}" \
        bash "$GATE_TMP/tree/tests/stack/standalone/test_caddyfile.sh"
}
whole_gate
assert_eq "five good renders pass" "$GATE_RC" "0"
assert_contains "the live checks are reached" "$GATE_OUT" "✓ both release health probes"
assert_eq "every container uses the image that was acquired" \
    "$(grep -E '^run ' "$FAKE_DOCKER_SCRIPT/args" | grep -oE '[^ ]*caddy:2[^ ]*' | sort -u)" \
    "mirror.gcr.io/library/$(sed -n 's/^ *image: \(caddy:.*\)$/\1/p' "$ROOT/docker-compose.yml")"

whole_gate script run.3 1 "" "$UNKNOWN_DIRECTIVE"
assert_eq "one rejected render fails the gate" "$GATE_RC" "1"
assert_not_contains "when no suite row sees it" "$GATE_OUT" "✗"
assert_contains "the count says so" "$GATE_OUT" "FAIL: Caddy adapted 4 of 5 generated files"
assert_contains "and Caddy's record is printed" "$GATE_OUT" "unrecognized directive: toomanyrequests"
assert_not_contains "and no live container is started" "$GATE_OUT" "== the shipped Caddy runs"

whole_gate script run.3 125 "" "$REFUSAL"
assert_eq "a recovered docker failure passes" "$GATE_RC" "0"
assert_contains "its cause is printed at the end" "${GATE_OUT#*Caddy adapted all 5}" "toomanyrequests"

for suite in "${SUITES[@]}"; do
    RED_SUITE="$suite" whole_gate
    assert_contains "one red suite fails the gate although every render was adapted" \
        "$GATE_RC $GATE_OUT" "FAIL: 1 existing Caddyfile render suite(s) failed
  ✓ Caddy adapted all 5"
    assert_eq "with a failing status" "$GATE_RC" "1"
done

whole_gate script pull.default 1 "" "$REFUSAL"
assert_eq "a refused pull fails the gate before any run" "$GATE_RC/$(calls run)" "1/0"
assert_contains "with the registry's message" "$GATE_OUT" "toomanyrequests"

killed_collision() {
    script run.1 125 "" "$REFUSAL"
    script run.2 137
}
whole_gate killed_collision
assert_eq "a killed collision check fails the gate" "$GATE_RC/$(calls run)" "1/2"
assert_not_contains "and does not claim a rejection" "$GATE_OUT" "✓ parser rejects"
assert_contains "the final failure is printed" "$GATE_OUT" "did not get the expected Caddy rejection (inconclusive, exit 137)"
assert_contains "the earlier docker failure is printed too" "$GATE_OUT" "toomanyrequests"

if [ "$FAIL" -ne 0 ]; then
    echo "FAIL: caddy adapt gate (#4808) — $PASS passed, $FAIL failed"
    exit 1
fi
echo "PASS: caddy adapt gate (#4808) — $PASS passed"
