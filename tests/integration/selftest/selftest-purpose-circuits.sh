#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/lib.sh"
# shellcheck disable=SC2034
INTEGRATION_RUN_SUITE=1
# shellcheck source=tests/integration/lib/run-state.sh
source "$HERE/lib/run-state.sh"
TD="$(mktemp -d)"
trap 'rm -rf "$TD"' EXIT

echo "== The probe's own logic =="
if python3 "$HERE/lib/purpose-circuit-probe.py" --self-test; then
    it_pass "purpose circuit probe self-test"
else
    it_fail "purpose circuit probe self-test"
fi

run_row() {
    local before=$IT_FAIL
    assert_purpose_circuits >"$TD/row.log" 2>&1
    row_failed=$((IT_FAIL - before))
    IT_FAIL=$before
}

rx() {
    printf '%s\n' "$1" >"$TD/command"
    printf '%s\n' "health: v4" "notify: v4"
    [ -z "$PROBE_VERDICT" ] || printf '%s\n' "$PROBE_VERDICT"
    return "$PROBE_RC"
}

echo "== The row passes only on exit 0 plus the probe's verdict =="
PROBE_RC=0
PROBE_VERDICT="purposes exit distinct circuits"
run_row
assert_eq "a probe exit 0 passes the purpose-circuit row" "$row_failed" 0
assert_contains "the row ships the probe through the dashboard image on mining_net" \
    "$(cat "$TD/command")" "--network mining_net"
assert_contains "the row hands the probe the Tor SOCKS proxy" "$(cat "$TD/command")" "TOR_SOCKS_PROXY=socks5h://"

payload="$(base64 <"$HERE/lib/purpose-circuit-probe.py" | tr -d '\n')"
assert_contains "the row ships the real probe file" "$(cat "$TD/command")" "${payload:0:60}"

PROBE_RC=0
PROBE_VERDICT=""
run_row
assert_eq "an exit 0 without the probe's own verdict line fails the row" "$row_failed" 1

PROBE_RC=1
PROBE_VERDICT="purposes did not get distinct exits"
run_row
assert_eq "a probe exit 1 fails the purpose-circuit row" "$row_failed" 1
assert_contains "the failure carries the probe's own output" "$(cat "$TD/row.log")" "health: v4"

echo "== The probe retries a transient no-answer instead of failing the row (#4393) =="
STUB="$TD/stub"
mkdir -p "$STUB/mining_dashboard/config" "$STUB/mining_dashboard/helper"
: >"$STUB/mining_dashboard/__init__.py"
: >"$STUB/mining_dashboard/config/__init__.py"
: >"$STUB/mining_dashboard/helper/__init__.py"
printf 'TOR_SOCKS_PROXY = "socks5h://stub:9050"\n' >"$STUB/mining_dashboard/config/config.py"
cat >"$STUB/mining_dashboard/helper/http.py" <<'PYEOF'
import os


class Reply:
    def __init__(self, body):
        self.text = body
        self.status_code = 200


def purpose_proxy(base, label):
    return label


def proxy_map(proxy):
    return {"label": proxy}


def bounded_get(url, timeout=0, proxies=None):
    counter = os.environ["PROBE_COUNTER"]
    with open(counter) as handle:
        calls = int(handle.read() or 0)
    with open(counter, "w") as handle:
        handle.write(str(calls + 1))
    plan = os.environ["PROBE_PLAN"].split(",")
    token = plan[min(calls, len(plan) - 1)]
    if token == "FAIL":
        raise TimeoutError("connect timed out")
    return Reply("ip=" + token + "\n")
PYEOF
probe_with_plan() {
    : >"$TD/calls"
    PYTHONPATH="$STUB" PROBE_COUNTER="$TD/calls" PROBE_PLAN="$1" python3 "$HERE/lib/purpose-circuit-probe.py" >"$TD/probe.out" 2>/dev/null
    printf 'rc=%s calls=%s' "$?" "$(cat "$TD/calls")"
}
assert_eq "both purposes answering with distinct exits pass on the first attempt" \
    "$(probe_with_plan 203.0.113.1,203.0.113.2)" "rc=0 calls=2"
assert_eq "one purpose timing out is retried with fresh identities and then passes" \
    "$(probe_with_plan FAIL,203.0.113.1,203.0.113.2,203.0.113.3)" "rc=0 calls=4"
assert_contains "the retry says why it ran" "$(cat "$TD/probe.out")" "attempt 1 did not settle (no answer)"
assert_eq "an exit collision is still retried once and passes" \
    "$(probe_with_plan 203.0.113.1,203.0.113.1,203.0.113.2,203.0.113.3)" "rc=0 calls=4"
assert_eq "a Tor that never answers fails after three bounded attempts" \
    "$(probe_with_plan FAIL)" "rc=1 calls=6"
assert_contains "the exhausted probe prints its failing verdict" "$(cat "$TD/probe.out")" "purposes did not get distinct exits"

[ "$IT_FAIL" -eq 0 ]
