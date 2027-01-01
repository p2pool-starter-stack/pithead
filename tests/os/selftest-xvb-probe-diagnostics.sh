#!/usr/bin/env bash
# The XvB Tor probe names the step that failed and keeps its redacted output.
set -euo pipefail
export TMPDIR="${TMPDIR:-${RUNNER_TEMP:-/tmp}}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:?}/xvb-probe-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
source "$ROOT/tests/integration/lib.sh"
source "$ROOT/tests/integration/lib/live-xvb-support.sh"
HERE="$ROOT/tests/integration" OUT_DIR="$work" IT_MODE=local IT_REMOTE_DIR="$work" IT_DASHBOARD_CURL=""
wallet=4$(printf '%094d' 0 | tr 0 A)
printf 'MONERO_WALLET_ADDRESS=%s\n' "$wallet" >"$work/.env"
mkdir "$work/bin"
cat >"$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
"inspect $FAIL_AT") echo "no such object: $2" >&2 && exit 1 ;;
inspect*) echo value ;;
*)
    read -r wallet
    echo "probe traceback for $wallet"
    [ "$FAIL_AT" != run ]
    ;;
esac
STUB
chmod +x "$work/bin/docker"
export PATH="$work/bin:$PATH" FAIL_AT
for case in "tor:inspect the tor address" "dashboard:inspect the dashboard image" "run:run the probe container"; do
    FAIL_AT=${case%%:*}
    if trigger_dashboard_xvb_fetch; then exit 1; fi
    grep -qx "XvB probe step failed: ${case#*:}" "$work/xvb-egress-probe.log"
done
grep -q 'probe traceback' "$work/xvb-egress-probe.log"
if grep -q "$wallet" "$work/xvb-egress-probe.log"; then exit 1; fi
FAIL_AT=none
trigger_dashboard_xvb_fetch
: >"$work/.env"
if trigger_dashboard_xvb_fetch; then exit 1; fi
grep -qx 'XvB probe step failed: read the wallet from .env' "$work/xvb-egress-probe.log"
echo 'XvB probe diagnostics selftest PASS'
