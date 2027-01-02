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
trap 'docker rm -f "pithead-caddy-admin-$$" >/dev/null 2>&1; docker volume rm "pithead-caddy-admin-$$" >/dev/null 2>&1; rm -rf "$SANDBOX" "$TMP"' EXIT

source "$ROOT/tests/stack/lib/caddy-adapt-gate.sh"
CADDY_TEST_DOCKER="$(command -v docker)"
export CADDY_TEST_DOCKER
export CADDY_TEST_IMAGE="$CADDY_IMAGE" CADDY_TEST_TMP="$TMP"
export CADDY_TEST_ATTEMPT_LOG="$TMP/attempted.log" CADDY_TEST_ADAPT_LOG="$TMP/adapted.log"
export CADDY_TEST_DIAGNOSTIC_LOG="$TMP/diagnostic.log"
: >"$CADDY_TEST_ATTEMPT_LOG"
: >"$CADDY_TEST_ADAPT_LOG"
: >"$CADDY_TEST_DIAGNOSTIC_LOG"

caddy_adapt_gate_prepare || {
    echo "FAIL: the Caddyfile parser gate could not acquire the pinned Caddy image" >&2
    cat "$CADDY_TEST_DIAGNOSTIC_LOG" >&2
    exit 1
}

echo "== generated Caddyfiles parse with the shipped Caddy =="
caddy_adapt_gate_collision_check || {
    cat "$CADDY_TEST_DIAGNOSTIC_LOG" >&2
    exit 1
}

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

gate_rc=0
if [ "$suite_failures" -ne 0 ]; then
    echo "FAIL: $suite_failures existing Caddyfile render suite(s) failed" >&2
    gate_rc=1
fi
caddy_adapt_gate_count_gate || gate_rc=1
if [ -s "$CADDY_TEST_DIAGNOSTIC_LOG" ]; then
    echo "--- docker and Caddy diagnostics ---" >&2
    cat "$CADDY_TEST_DIAGNOSTIC_LOG" >&2
    echo "--- end diagnostics ---" >&2
fi
[ "$gate_rc" -eq 0 ] || exit 1

echo "== the shipped Caddy runs the rendered file with no admin endpoint =="
(
    # shellcheck source=/dev/null
    cd "$SANDBOX" && source "$ROOT/pithead" 2>/dev/null
    set +e
    HOST_IP=box.lan DASHBOARD_SECURE=true DASHBOARD_AUTH_HASH_B64="" generate_caddyfile "$TMP/live.Caddyfile" >/dev/null 2>&1
)
docker volume create "pithead-caddy-admin-$$" >/dev/null
docker run --rm -i -v "pithead-caddy-admin-$$:/etc/caddy" --entrypoint sh "$CADDY_TEST_IMAGE" -c 'cat >/etc/caddy/Caddyfile' <"$TMP/live.Caddyfile"
docker run -d --name "pithead-caddy-admin-$$" --read-only --tmpfs /tmp --tmpfs /config --tmpfs /data --tmpfs /var/log/caddy \
    --cap-drop ALL --cap-add NET_BIND_SERVICE --security-opt no-new-privileges:true \
    -v "pithead-caddy-admin-$$:/etc/caddy:ro" "$CADDY_TEST_IMAGE" >/dev/null
live_probe() { docker exec "pithead-caddy-admin-$$" wget -S -q -O /dev/null -T 2 "$@" 2>&1 | sed -n 's/^ *HTTP\/1\.1 \([0-9]*\).*/\1/p'; }
for _ in $(seq 30); do
    [ "$(live_probe http://127.0.0.1:2019/)" = 204 ] && break
    sleep 1
done
[ "$(live_probe http://127.0.0.1:2019/)" = 204 ] || {
    echo "FAIL: the compose healthcheck URL did not answer 204 from the shipped Caddy" >&2
    exit 1
}
for request in /load /id/ /config/apps /reverse_proxy/upstreams; do
    [ "$(live_probe --post-data '{}' "http://127.0.0.1:2019$request")" = 404 ] &&
        [ "$(live_probe --header 'Host: localhost:2019' "http://127.0.0.1:2019$request")" = 404 ] || {
        echo "FAIL: the shipped Caddy answered an admin path on its admin port" >&2
        exit 1
    }
done
[ "$(live_probe http://127.0.0.1:2019/config/)" = 204 ] &&
    [ -z "$(docker exec "pithead-caddy-admin-$$" wget -q -O - -T 2 http://127.0.0.1:2019/config/ 2>/dev/null)" ] || {
    echo "FAIL: the previous release's health probe path did not answer an empty 204" >&2
    exit 1
}
docker exec "pithead-caddy-admin-$$" cat /proc/net/tcp /proc/net/tcp6 2>/dev/null |
    awk '$4 == "0A" { print $2 }' | grep -v -q -e '^0100007F:07E3$' -e ':01BB$' -e ':0050$' && {
    echo "FAIL: the shipped Caddy listens on a port it was not given" >&2
    exit 1
}
echo "  ✓ both release health probes answer an empty 204; admin paths answer 404 and nothing else listens"
