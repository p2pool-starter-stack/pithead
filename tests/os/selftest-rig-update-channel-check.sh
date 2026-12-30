#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/rig-update-channel-check.sh
. "$HERE/rig-update-channel-check.sh"

FAILURES=0
PASSES=0
check() {
    if [ "$2" = "$3" ]; then PASSES=$((PASSES + 1)); else
        FAILURES=$((FAILURES + 1))
        echo "selftest-rig-update-channel-check: FAIL: $1 — expected [$3], got [$2]" >&2
    fi
}

CHANNEL_CHECK_PAUSE=0
CHANNEL_CHECK_ATTEMPTS=4
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
script=()
_ssh() {
    local n
    n=$(($(wc -l <"$tmp") + 1))
    echo x >>"$tmp"
    printf '%s\n' "${script[$((n - 1))]:-${script[$((${#script[@]} - 1))]}}"
}
run() {
    : >"$tmp"
    script=("$@")
    _channel_check_with_retry 2>/dev/null
    rc=$?
    calls=$(wc -l <"$tmp" | tr -d " ")
}

R403="the update channel answered HTTP 403 — nothing was changed."
R429="the update channel answered HTTP 429 — nothing was changed."
T403="GitHub is refusing the shared Tor exits (HTTP 403 after 4 tries) — nothing is wrong with this machine, and nothing was changed. Try again later."
T429="GitHub is refusing the shared Tor exits (HTTP 429 after 4 tries) — nothing is wrong with this machine, and nothing was changed. Try again later."
OK="running v2.0.0, release channel offers v2.0.1"

run "$OK"
check "an answered check passes on the first attempt" "$rc/$calls/$CHANNEL_REFUSALS" "0/1/0"

run "$R403" "$R429" "$OK"
check "403 then 429 then an answer retries twice and passes" "$rc/$calls/$CHANNEL_REFUSALS" "0/3/2"

run "$T403" "$T429" "$OK"
check "the all-refused Tor message retries twice and passes" "$rc/$calls/$CHANNEL_REFUSALS" "0/3/2"
check "the passing output is the last attempt" "$CHANNEL_OUT" "$OK"

run "$T403"
check "a channel that always refuses stops at the bound" "$rc/$calls/$CHANNEL_REFUSALS" "1/4/4"
_channel_refusal "$CHANNEL_OUT" && check "the final output is still a refusal" "yes" "yes" || check "the final output is still a refusal" "no" "yes"

run "tor did not start"
check "a defect in the check is not retried" "$rc/$calls/$CHANNEL_REFUSALS" "0/1/0"
_channel_refusal "$CHANNEL_OUT" && check "a defect is not read as a refusal" "yes" "no" || check "a defect is not read as a refusal" "no" "no"

run "the update channel answered HTTP 500 — nothing was changed."
check "a 5xx is not retried as a refusal" "$rc/$calls/$CHANNEL_REFUSALS" "0/1/0"

run "$R403"
announced=$(_channel_check_with_retry 2>&1 | grep -c "retrying on a fresh circuit")
check "no retry is announced after the last refusal" "$announced" "3"

if [ "$FAILURES" -ne 0 ]; then
    echo "selftest-rig-update-channel-check: $FAILURES failed, $PASSES passed" >&2
    exit 1
fi
echo "selftest-rig-update-channel-check OK ($PASSES checks)"
