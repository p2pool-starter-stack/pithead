#!/usr/bin/env bash
# shellcheck disable=SC2034

CHANNEL_CHECK_ATTEMPTS="${CHANNEL_CHECK_ATTEMPTS:-4}"
CHANNEL_CHECK_PAUSE="${CHANNEL_CHECK_PAUSE:-20}"

_channel_refusal() {
    case "$1" in
    *"update channel answered HTTP 403"* | *"update channel answered HTTP 429"*) return 0 ;;
    *"GitHub is refusing the shared Tor exits (HTTP 403 after"* | *"GitHub is refusing the shared Tor exits (HTTP 429 after"*) return 0 ;;
    esac
    return 1
}

_channel_check_with_retry() {
    local n=0 out
    CHANNEL_REFUSALS=0
    CHANNEL_OUT=""
    while [ "$n" -lt "$CHANNEL_CHECK_ATTEMPTS" ]; do
        n=$((n + 1))
        out=$(_ssh "rm -f /data/pithead/os-update-test-base && cd /data/pithead && PITHEAD_TOR_TIMEOUT=300 ./pithead rig-update check 2>&1")
        CHANNEL_OUT="$out"
        if ! _channel_refusal "$out"; then
            return 0
        fi
        CHANNEL_REFUSALS=$((CHANNEL_REFUSALS + 1))
        [ "$n" -lt "$CHANNEL_CHECK_ATTEMPTS" ] || break
        echo "rig-update leg: the release channel refused attempt $n of $CHANNEL_CHECK_ATTEMPTS over Tor; retrying on a fresh circuit" >&2
        sleep "$CHANNEL_CHECK_PAUSE"
    done
    return 1
}
