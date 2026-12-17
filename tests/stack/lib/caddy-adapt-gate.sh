# shellcheck shell=bash

CADDY_TEST_GATE_READY="${CADDY_TEST_GATE_READY:-0}"
CADDY_TEST_GATE_REASON=""

caddy_adapt_gate_prepare() {
    local attempts="${CADDY_TEST_GATE_PULL_ATTEMPTS:-3}" attempt=1 rc err
    CADDY_TEST_GATE_READY=0
    CADDY_TEST_GATE_REASON=""
    : >"$CADDY_TEST_STDERR_LOG"
    while [ "$attempt" -le "$attempts" ]; do
        err="$CADDY_TEST_TMP/gate-pull.$attempt"
        rc=0
        "$CADDY_TEST_DOCKER" pull "$CADDY_TEST_IMAGE" >/dev/null 2>"$err" || rc=$?
        if [ "$rc" -eq 0 ]; then
            CADDY_TEST_GATE_READY=1
            return 0
        fi
        {
            printf 'docker pull %s attempt %s of %s exited %s\n' \
                "$CADDY_TEST_IMAGE" "$attempt" "$attempts" "$rc"
            sed -n '1,20p' "$err"
        } >>"$CADDY_TEST_STDERR_LOG"
        CADDY_TEST_GATE_REASON="docker could not pull the pinned Caddy image (attempt $attempt of $attempts, exit $rc)"
        attempt=$((attempt + 1))
    done
    return 1
}

caddy_adapt_gate_adapt() {
    local target="$1" adapted rc class attempt=1 err
    if [ "$CADDY_TEST_GATE_READY" != 1 ]; then
        printf '%s\n' "$target" >>"$CADDY_TEST_UNCHECKED_LOG"
        printf '%s: %s\n' "$target" "$CADDY_TEST_GATE_REASON" >>"$CADDY_TEST_ENV_LOG"
        return 0
    fi
    while :; do
        err="$CADDY_TEST_TMP/gate-adapt.$attempt"
        rc=0
        adapted="$("$CADDY_TEST_DOCKER" run --rm -i "$CADDY_TEST_IMAGE" \
            caddy adapt --config - --adapter caddyfile <"$target" 2>"$err")" || rc=$?
        if [ "$rc" -eq 0 ]; then
            if [ -n "$adapted" ]; then
                printf '%s\n' "$target" >>"$CADDY_TEST_ADAPT_LOG"
                return 0
            else
                class=reject
            fi
        elif [ "$rc" -eq 125 ]; then
            class=runtime
        else
            class=reject
        fi
        {
            printf 'caddy adapt of %s: exit %s, class %s, attempt %s\n' "$target" "$rc" "$class" "$attempt"
            sed -n '1,40p' "$err"
        } >>"$CADDY_TEST_STDERR_LOG"
        if [ "$class" = reject ]; then
            printf '%s\n' "$target" >>"$CADDY_TEST_FAILURE_LOG"
            return 1
        fi
        if [ "$attempt" -ge "${CADDY_TEST_GATE_RUN_ATTEMPTS:-2}" ]; then
            printf '%s\n' "$target" >>"$CADDY_TEST_UNCHECKED_LOG"
            printf '%s: docker could not run the pinned image (exit %s)\n' "$target" "$rc" >>"$CADDY_TEST_ENV_LOG"
            return 0
        fi
        attempt=$((attempt + 1))
    done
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
