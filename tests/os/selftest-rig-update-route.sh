#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib/skip-accounting.sh
. "$HERE/../integration/lib/skip-accounting.sh"
# shellcheck source=tests/os/require-complete-verdict.sh
. "$HERE/require-complete-verdict.sh"
# shellcheck source=tests/os/rig-update-leg.sh
. "$HERE/rig-update-leg.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/rig-update-route.XXXXXX")"
trap 'rm -rf "$work"' EXIT
tree="$work/rigforge"
template="$tree/systemd/rigforge-control-update-check.path.template"
mkdir -p "$tree/systemd" "$work/bin"
echo '{"ACCESS_TOKEN":"selftest"}' >"$tree/config.json"
cat >"$work/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "cat rigforge-control-update-check.path" ] && [ -e "$ROUTE_WORK/unit" ]
STUB
cat >"$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
*"-X POST"*) echo '{"change_id":"0123456789abcdef"}' ;;
*) echo '{"status":"applied","update_check":{"kind":"appliance","os":{"running":"2.0.3","available":"2.0.4","newer":true},"listing_seen_at":"2026-12-25T00:00:00Z"}}' ;;
esac
STUB
printf '#!/usr/bin/env bash\nexit 1\n' >"$work/bin/pgrep"
chmod +x "$work/bin/"*
export ROUTE_WORK="$work"

reachable=1
_ssh() {
    [ "$reachable" = 1 ] || return 255
    local cmd="${1//\/opt\/rigforge/$tree}"
    PATH="$work/bin:$PATH" bash -c "${cmd//\/data\/rigforge/$tree}"
}
it_warn() { :; }
it_err() { :; }
ok() { oks=$((oks + 1)); }
bad() {
    bads=$((bads + 1))
    last_bad="$1"
}

FAILURES=0
PASSES=0
check() {
    if [ "$2" = "$3" ]; then PASSES=$((PASSES + 1)); else
        FAILURES=$((FAILURES + 1))
        echo "selftest-rig-update-route: FAIL: $1 — expected [$3], got [$2]" >&2
    fi
}
run() {
    oks=0 bads=0 last_bad=""
    IT_SKIPPED_LEGS=0 IT_SKIPPED_BY_DESIGN=0 IT_SKIPPED_MISSING=0
    rig_update_route_leg 2.0.3 v2.0.4 "$1"
    counts="ok=$oks bad=$bads by-design=$IT_SKIPPED_BY_DESIGN missing=$IT_SKIPPED_MISSING"
}
says() { case "$last_bad" in *"$1"*) echo yes ;; *) echo "no: $last_bad" ;; esac }

for mode in seam real; do
    reachable=1
    rm -f "$tree/rigforge.sh" "$template" "$work/unit"

    run "$mode"
    check "$mode: an image without a RigForge tree fails" "$counts" "ok=0 bad=1 by-design=0 missing=0"

    install -m 755 /dev/null "$tree/rigforge.sh"
    run "$mode"
    check "$mode: a RigForge that predates the route is a by-design skip" "$counts" "ok=0 bad=0 by-design=1 missing=0"
    check "$mode: that skip satisfies --require-complete" "$(require_complete_verdict 1 "$IT_SKIPPED_MISSING")" ""

    : >"$template"
    run "$mode"
    check "$mode: a shipped route without its unit fails" "$counts" "ok=0 bad=1 by-design=0 missing=0"
    check "$mode: the failure names the absent unit" "$(says 'has no rigforge-control-update-check.path unit')" yes

    : >"$work/unit"
    run "$mode"
    check "$mode: a shipped and installed route is driven" "$counts" \
        "ok=$([ "$mode" = real ] && echo 3 || echo 2) bad=0 by-design=0 missing=0"

    reachable=0
    run "$mode"
    check "$mode: an unreachable rig fails" "$counts" "ok=0 bad=1 by-design=0 missing=0"
    check "$mode: the failure names the unread probe" "$(says 'could not read from the rig')" yes
done

if [ "$FAILURES" -ne 0 ]; then
    echo "selftest-rig-update-route: $FAILURES failed, $PASSES passed" >&2
    exit 1
fi
echo "selftest-rig-update-route OK ($PASSES checks)"
