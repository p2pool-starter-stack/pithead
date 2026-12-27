#!/usr/bin/env bash
# Parse every existing render scenario with the exact Caddy image shipped by Compose.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

if ! docker info >/dev/null 2>&1; then
    if [ -n "${CI:-}${GITHUB_ACTIONS:-}" ]; then
        echo "FAIL: Docker daemon is required for the Caddyfile parser gate in CI" >&2
        exit 1
    fi
    echo "SKIP: Docker daemon not available"
    exit 0
fi

CADDY_IMAGE="$(awk '
    $0 == "  caddy:" { service = 1; next }
    service && /^  [[:alnum:]_-]+:$/ { exit }
    service && $1 == "image:" { print $2; exit }
' "$ROOT/docker-compose.yml")"
[[ "$CADDY_IMAGE" =~ @sha256:[a-f0-9]{64}$ ]] || {
    echo "FAIL: services.caddy.image is not pinned by sha256 in docker-compose.yml" >&2
    exit 1
}
case "$CADDY_IMAGE" in */*) ;; *) CADDY_IMAGE="docker.io/library/$CADDY_IMAGE" ;; esac

# shellcheck source=tests/stack/lib.sh
source "$ROOT/tests/stack/lib.sh"
mk_tmpdir TMP
trap 'rm -rf "$SANDBOX" "$TMP"' EXIT

source "$ROOT/tests/stack/lib/caddy-adapt-gate.sh"
CADDY_TEST_DOCKER="$(command -v docker)"
export CADDY_TEST_DOCKER
export CADDY_TEST_IMAGE="$CADDY_IMAGE" CADDY_TEST_TMP="$TMP"
export CADDY_TEST_ATTEMPT_LOG="$TMP/attempted.log" CADDY_TEST_ADAPT_LOG="$TMP/adapted.log"
export CADDY_TEST_FAILURE_LOG="$TMP/failed.log" CADDY_TEST_UNCHECKED_LOG="$TMP/unchecked.log"
export CADDY_TEST_ENV_LOG="$TMP/environment.log" CADDY_TEST_STDERR_LOG="$TMP/adapt-stderr.log"
: >"$CADDY_TEST_ATTEMPT_LOG"
: >"$CADDY_TEST_ADAPT_LOG"
: >"$CADDY_TEST_FAILURE_LOG"
: >"$CADDY_TEST_UNCHECKED_LOG"
: >"$CADDY_TEST_ENV_LOG"
: >"$CADDY_TEST_STDERR_LOG"

caddy_adapt_gate_prepare || {
    echo "FAIL: the Caddyfile parser gate could not acquire the pinned Caddy image" >&2
    sed -n '1,60p' "$CADDY_TEST_STDERR_LOG" >&2
    exit 1
}

echo "== generated Caddyfiles parse with the shipped Caddy =="

cat >"$TMP/invalid.caddyfile" <<'EOF'
https://example.invalid {
    bind 127.0.0.1    basic_auth {
        admin $2y$14$UNITTESTbcrypthashvalue000000000000000000000000000000
    }
}
EOF
invalid_rc=0
docker run --rm -i "$CADDY_IMAGE" caddy adapt --config - --adapter caddyfile \
    <"$TMP/invalid.caddyfile" >"$TMP/invalid.json" 2>"$TMP/invalid.err" || invalid_rc=$?
invalid_class="$(caddy_adapt_gate_classify "$invalid_rc" "$TMP/invalid.err")"
case "$invalid_class" in
runtime)
    echo "FAIL: the #1037 collision check never reached Caddy (exit $invalid_rc)" >&2
    sed -n '1,40p' "$TMP/invalid.err" >&2
    exit 1
    ;;
adapt)
    echo "FAIL: Caddy accepted the bind/basic_auth directive collision" >&2
    sed -n '1,40p' "$TMP/invalid.json" >&2
    exit 1
    ;;
esac
echo "  ✓ parser rejects a bind/basic_auth directive collision"

STACK_WITH_ADAPT="$TMP/pithead-with-caddy-adapt"
cp "$ROOT/pithead" "$STACK_WITH_ADAPT"
cat "$ROOT/tests/stack/lib/caddy-adapt-gate.sh" >>"$STACK_WITH_ADAPT"
cat >>"$STACK_WITH_ADAPT" <<'EOF'
caddy_adapt_gate_install_override
EOF
chmod +x "$STACK_WITH_ADAPT"

export STACK="$STACK_WITH_ADAPT"
set +e
run_suite() (
    local source_rc
    # shellcheck disable=SC2034  # read by sourced assertions and domain_ran
    PASS=0
    FAIL=0
    # shellcheck source=/dev/null
    source "$1"
    source_rc=$?
    domain_ran "$1" 0 "$source_rc"
    [ "$source_rc" -eq 0 ] && [ "$FAIL" -eq 0 ]
)

suite_failures=0
run_suite "$ROOT/tests/stack/dashboard/test-dashboard.sh" || ((suite_failures += 1))
run_suite "$ROOT/tests/stack/dashboard/test-dashboard-onion.sh" || ((suite_failures += 1))
run_suite "$ROOT/tests/stack/dashboard/test-dashboard-login.sh" || ((suite_failures += 1))
run_suite "$ROOT/tests/stack/appliance/test-appliance-caddyfile-optional-env.sh" || ((suite_failures += 1))
run_suite "$ROOT/tests/stack/appliance/test-appliance-identity.sh" || ((suite_failures += 1))

caddy_adapt_gate_dump() {
    sed -n '1,120p' "$CADDY_TEST_STDERR_LOG" >&2
    sed -n '1,40p' "$CADDY_TEST_ENV_LOG" >&2
}

if [ "$suite_failures" -ne 0 ]; then
    echo "FAIL: $suite_failures existing Caddyfile render suite(s) failed" >&2
    caddy_adapt_gate_dump
    exit 1
fi
if ! caddy_adapt_gate_count_gate; then
    caddy_adapt_gate_dump
    exit 1
fi
