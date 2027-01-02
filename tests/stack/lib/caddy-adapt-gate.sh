# shellcheck shell=bash

CADDY_GATE_RECORD='^\{"level":"error",.*"msg":'
CADDY_GATE_DOCKER_PHRASES='error response from daemon|cannot connect to the docker daemon|toomanyrequests|too many failed login attempts|too many requests|rate limit|unauthorized|incorrect username or password|authentication required|access denied|access forbidden|manifest unknown|no matching manifest|invalid reference format|not found|no such image|no such host|server misbehaving|proxyconnect|connection refused|connection reset|connection timed out|temporary failure in name resolution|no basic auth credentials|server gave http response|no route to host|network is unreachable|i/o timeout|tls handshake timeout|context deadline exceeded|request canceled|\beof\b|certificate signed by unknown authority|certificate is valid for|certificate has expired|failed to verify certificate|bad gateway|service unavailable|gateway timeout|internal server error|unexpected http status: [0-9]{3}|status code:? [0-9]{3}|no space left on device|read-only file system|cannot allocate memory|permission denied|operation not permitted|failed to register layer|failed size validation|filesystem layer verification failed|oci runtime|failed to create task|executable file not found|exec format error|error mounting'

caddy_adapt_gate_classify() {
    local rc="$1" out="$2" err="$3"
    if [ "$rc" -eq 0 ] && [ -s "$out" ]; then
        printf 'adapt\n'
    elif [ "$rc" -eq 125 ]; then
        printf 'runtime\n'
    elif [ "$rc" -eq 1 ] && grep -qE "$CADDY_GATE_RECORD" "$err"; then
        printf 'reject\n'
    else
        printf 'inconclusive\n'
    fi
}

caddy_adapt_gate_diagnostic() {
    local err="$2" found
    printf '%s\n' "$1"
    found="$(grep -E "$CADDY_GATE_RECORD" "$err" | tail -n 5 | sed -E \
        -e 's#\b([0-9]{1,3}\.){3}[0-9]{1,3}\b#[address]#g' \
        -e 's#([[:xdigit:]]{1,4}:){1,7}:([[:xdigit:]]{1,4}(:[[:xdigit:]]{1,4})*)?#[address]#g' \
        -e 's#([[:xdigit:]]{1,4}:){7}[[:xdigit:]]{1,4}#[address]#g')" || true
    [ -n "$found" ] || found="$(grep -oiE "$CADDY_GATE_DOCKER_PHRASES" "$err" | awk '!seen[tolower($0)]++')" || true
    grep -qE "$CADDY_GATE_RECORD" "$err" ||
        found="${found:+$found
}($(grep -c '' "$err" || true) stderr line(s); text outside known docker phrases is withheld)"
    printf '%s\n' "$found" | sed 's/^/    /'
}

caddy_adapt_gate_prepare() {
    local deadline="${1:-120}" attempt=0 rc err="$CADDY_TEST_TMP/gate-pull.err"
    local pinned="$CADDY_TEST_IMAGE" mirrored="${CADDY_TEST_IMAGE/#docker.io\//mirror.gcr.io/}"
    for CADDY_TEST_IMAGE in "$pinned" "$mirrored"; do
        if timeout --kill-after=5 "$deadline" "$CADDY_TEST_DOCKER" image inspect "$CADDY_TEST_IMAGE" >/dev/null 2>&1; then
            return 0
        fi
    done
    for CADDY_TEST_IMAGE in "$mirrored" "$pinned" "$mirrored"; do
        attempt=$((attempt + 1))
        rc=0
        timeout --kill-after=5 "$deadline" "$CADDY_TEST_DOCKER" pull "$CADDY_TEST_IMAGE" >/dev/null 2>"$err" || rc=$?
        [ "$rc" -ne 0 ] || return 0
        caddy_adapt_gate_diagnostic "docker pull $CADDY_TEST_IMAGE: attempt $attempt of 3 exited $rc (124 means no answer within ${deadline}s)" "$err" >>"$CADDY_TEST_DIAGNOSTIC_LOG"
    done
    return 1
}

caddy_adapt_gate_run() {
    local label="$1" target="$2" attempt
    CADDY_GATE_ERR="$CADDY_TEST_TMP/gate-run.err"
    for attempt in 1 2; do
        CADDY_GATE_RC=0
        timeout --kill-after=5 60 "$CADDY_TEST_DOCKER" run --rm -i "$CADDY_TEST_IMAGE" \
            caddy adapt --config - --adapter caddyfile \
            <"$target" >"$CADDY_TEST_TMP/gate-run.out" 2>"$CADDY_GATE_ERR" || CADDY_GATE_RC=$?
        CADDY_GATE_CLASS="$(caddy_adapt_gate_classify "$CADDY_GATE_RC" "$CADDY_TEST_TMP/gate-run.out" "$CADDY_GATE_ERR")"
        [ "$CADDY_GATE_CLASS" = runtime ] && [ "$attempt" -eq 1 ] || break
        caddy_adapt_gate_diagnostic "$label: docker exited 125 before Caddy ran, retrying once" "$CADDY_GATE_ERR" >>"$CADDY_TEST_DIAGNOSTIC_LOG"
    done
}

caddy_adapt_gate_adapt() {
    local target="$1" label meaning
    label="render $(caddy_adapt_gate_line_count "$CADDY_TEST_ATTEMPT_LOG") ($target)"
    caddy_adapt_gate_run "$label" "$target"
    case "$CADDY_GATE_CLASS" in
    adapt)
        if jq -e '.admin.disabled == true' "$CADDY_TEST_TMP/gate-run.out" >/dev/null 2>&1; then
            printf '%s\n' "$target" >>"$CADDY_TEST_ADAPT_LOG"
            return 0
        fi
        meaning="Caddy keeps its admin endpoint"
        ;;
    runtime) meaning="docker could not run the pinned image" ;;
    reject) meaning="Caddy rejected the file" ;;
    *) meaning="no verdict from Caddy" ;;
    esac
    caddy_adapt_gate_diagnostic "$label: $meaning (exit $CADDY_GATE_RC)" "$CADDY_GATE_ERR" |
        tee -a "$CADDY_TEST_DIAGNOSTIC_LOG" >&2
    return 1
}

caddy_adapt_gate_collision_check() {
    local target="$CADDY_TEST_TMP/invalid.caddyfile"
    cat >"$target" <<'EOF'
https://example.invalid {
    bind 127.0.0.1    basic_auth {
        admin $2y$14$UNITTESTbcrypthashvalue000000000000000000000000000000
    }
}
EOF
    caddy_adapt_gate_run "#1037 collision check" "$target"
    if [ "$CADDY_GATE_CLASS" = reject ] && grep -qF "parsing caddyfile tokens for 'bind'" "$CADDY_GATE_ERR"; then
        echo "  ✓ parser rejects a bind/basic_auth directive collision"
        return 0
    fi
    if [ "$CADDY_GATE_CLASS" = adapt ]; then
        echo "FAIL: Caddy accepted the bind/basic_auth directive collision" >&2
    else
        caddy_adapt_gate_diagnostic "FAIL: the #1037 collision check did not get the expected Caddy rejection ($CADDY_GATE_CLASS, exit $CADDY_GATE_RC)" "$CADDY_GATE_ERR" >&2
    fi
    return 1
}

caddy_adapt_gate_line_count() {
    local n
    n="$(wc -l <"$1" 2>/dev/null || printf 0)"
    printf '%s\n' "$((n))"
}

caddy_adapt_gate_count_gate() {
    local attempted adapted
    attempted="$(caddy_adapt_gate_line_count "$CADDY_TEST_ATTEMPT_LOG")"
    adapted="$(caddy_adapt_gate_line_count "$CADDY_TEST_ADAPT_LOG")"
    if [ "$attempted" -gt 0 ] && [ "$attempted" -eq "$adapted" ]; then
        echo "  ✓ Caddy adapted all $adapted Caddyfiles generated by the existing render scenarios"
        return 0
    fi
    echo "FAIL: Caddy adapted $adapted of $attempted generated files" >&2
    return 1
}

caddy_adapt_gate_install_override() {
    eval "$(declare -f generate_caddyfile | sed '1s/generate_caddyfile/_generate_caddyfile_unchecked/')"
    generate_caddyfile() {
        local target="${1:-Caddyfile}"
        _generate_caddyfile_unchecked "$@" || return
        printf '%s\n' "$target" >>"$CADDY_TEST_ATTEMPT_LOG"
        caddy_adapt_gate_adapt "$target"
    }
}
