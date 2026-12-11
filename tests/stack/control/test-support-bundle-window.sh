# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
: "${SANDBOX:?}"
: "${SB:?test-control-support-bundle.sh sets up the journalctl stub this fragment reuses}"

SW="$SANDBOX/bundlewindow"
mkdir -p "$SW/bin"

echo "== support bundle: a journal over the cap keeps every boot and names what it dropped (#4595) =="
(
    # shellcheck disable=SC1090
    source "$ROOT/pithead" >/dev/null 2>&1
    bundle_support_cap_py >"$SW/cap.py"
)
python3 -I - "$SW/fixture.log" <<'PYFIX'
import sys

noise = "x" * 120
out = []
for boot, (day, count) in enumerate((("24", 60000), ("25", 40000), ("26", 60000))):
    out.append("-- Boot %032d --\n" % boot)
    out.append("2026-11-%sT00:00:01+0000 host kernel: boot%d first message\n" % (day, boot))
    for i in range(count):
        sec = i % 3600
        stamp = "2026-11-%sT%02d:%02d:%02d+0000" % (day, 1 + (i // 3600) % 22, sec // 60, sec % 60)
        out.append("%s host svc[1]: boot%d line %06d %s\n" % (stamp, boot, i, noise))
        if i % 10 == 0:
            out.append("%s host podman[2]: 2026-11-%s container health_status abc (name=tor, health_status=healthy, health_failing_streak=0)\n" % (stamp, day))
            out.append('%s host podman[2]: @ - - [26/Nov/2026:12:00:00 +0000] "GET /v4.0.0/libpod/containers/abc/json HTTP/1.1" 200 1234\n' % stamp)
    out.append("2026-11-%sT23:59:58+0000 host podman[2]: container health_status def (name=tor, health_status=unhealthy, health_failing_streak=3)\n" % day)
    out.append("2026-11-%sT23:59:59+0000 host svc[1]: boot%d last message\n" % (day, boot))
    out.append('2026-11-%sT23:59:59+0000 host dashboard[1]: "GET /login?x=/_ping HTTP/1.1" 401\n' % day)
with open(sys.argv[1], "w") as fh:
    fh.writelines(out)
PYFIX
sw_size=$(wc -c <"$SW/fixture.log" | tr -d ' ')
assert_eq "the fixture is over the 16 MiB cap" "$([ "$sw_size" -gt 16777216 ] && echo yes || echo no)" "yes"
python3 -I "$SW/cap.py" "$SW/out.log" 16777216 "$SW/meta.json" 1 0 "2026-11-24T00:00:00Z" "2026-11-26T23:59:59Z" <"$SW/fixture.log"
sw_out=$(cat "$SW/out.log")
for sw_b in 0 1 2; do
    assert_contains "boot $sw_b keeps its first message" "$sw_out" "boot$sw_b first message"
    assert_contains "boot $sw_b keeps its last message" "$sw_out" "boot$sw_b last message"
done
assert_eq "the output fits the cap" "$([ "$(wc -c <"$SW/out.log")" -le 16777216 ] && echo yes || echo no)" "yes"
assert_not_contains "healthy checks are not left in the file" "$sw_out" "health_status=healthy"
assert_not_contains "podman API polls are not left in the file" "$sw_out" "GET /v4.0.0/libpod"
assert_contains "a request that only looks like a podman poll is kept" "$sw_out" "GET /login?x=/_ping"
assert_contains "a failing health check survives" "$sw_out" "health_status=unhealthy"
assert_contains "a marker says which time range was dropped" "$sw_out" "omitted here (2026-11-"
assert_eq "the meta says the file was truncated" "$(jq -r .truncated "$SW/meta.json")" "true"
assert_eq "the meta lists a dropped range per boot with dropped lines" \
    "$(jq -r '[.dropped_ranges[] | select(.since != null and .until != null and .lines > 0)] | length >= 2' "$SW/meta.json")" "true"
assert_eq "the meta lists the kept range" "$(jq -r '.kept_range.since < .kept_range.until' "$SW/meta.json")" "true"
assert_eq "the meta counts the collapsed health checks" "$(jq -r '.collapsed["podman health checks"] > 0' "$SW/meta.json")" "true"

python3 -I - "$SW/recent.log" <<'PYRECENT'
import sys

out = ["-- Boot %032d --\n" % 0]
out += ["2026-11-24T10:%02d:%02d+0000 host svc[1]: old %04d %s\n" % (i // 60, i % 60, i, "x" * 60) for i in range(300)]
out.append("-- Boot %032d --\n" % 1)
out += ["2026-11-26T23:%02d:%02d+0000 host svc[1]: recent-%04d %s\n" % (i // 60, i % 60, i, "y" * 60) for i in range(120)]
open(sys.argv[1], "w").writelines(out)
PYRECENT
python3 -I "$SW/cap.py" "$SW/recent.out" 20000 "$SW/recent.json" 1 0 a b <"$SW/recent.log"
assert_contains "the most recent hour is kept in full even when it alone exceeds its share" "$(cat "$SW/recent.out")" "recent-0000"
assert_contains "…through its last line" "$(cat "$SW/recent.out")" "recent-0119"
assert_contains "the earlier boot still keeps its first line" "$(cat "$SW/recent.out")" "old 0000"
printf -- '-- No entries --\n' | python3 -I "$SW/cap.py" "$SW/none.log" 16777216 "$SW/none.json" 0 0 a b
assert_eq "a unit that is not installed and has no journal is missing, not ok" "$(jq -r .state "$SW/none.json")" "missing"
printf -- '-- No entries --\n' | python3 -I "$SW/cap.py" "$SW/none.log" 16777216 "$SW/none.json" 1 0 a b
assert_eq "an installed unit with no journal is empty, not ok" "$(jq -r .state "$SW/none.json")" "empty"

echo "== support bundle: container logs and earlier-boot kernel lines are collected on the appliance (#4595) =="
cat >"$SW/bin/podman" <<'STUB'
#!/usr/bin/env bash
case "$*" in
"ps -a --format {{.Names}}") printf 'tor\nwallet-rpc\ntari-wallet\n' ;;
logs*)
    name="${*: -1}"
    echo "2026-11-26T12:00:00.000000000Z $name: container output Bootstrapped 100% (done) --rpc-login rpcuser:podpassvalue"
    ;;
esac
STUB
chmod +x "$SW/bin/podman"
sw_id="c403c403-0000-4000-8000-0000000000a1"
rm -f "$SB/staged/.support-bundle-stamp" "$SB/journal.log"
(
    export PITHEAD_APPLIANCE=1 PITHEAD_ENGINE=podman PATH="$SW/bin:$SB/bin:$PATH"
    run_sourced_e "$SANDBOX" control_process_request "$(sb_req "$sw_id" support-bundle)" "$SB"
) >/dev/null 2>&1
assert_eq "the bundle applies" "$(jq -r .status "$SB/results/$sw_id.json")" "applied"
sb_unzip "$SB/results/$sw_id.zip" "$SW/x"
for sw_c in tor wallet-rpc tari-wallet; do
    assert_contains "container $sw_c has a log file" "$(cat "$SW/x/bundle/containers/$sw_c.log")" "$sw_c: container output"
done
assert_contains "container logs are redacted" "$(cat "$SW/x/bundle/containers/tor.log")" "[redacted]"
assert_not_contains "container logs do not leak the login" "$(cat "$SW/x/bundle/containers/tor.log")" "podpassvalue"
assert_contains "tor.txt is built from the Tor container log" "$(cat "$SW/x/bundle/tor.txt")" "tor: container output"
assert_contains "the kernel log is read for the earlier boot" "$(cat "$SB/journal.log")" "-k -b -1"
assert_eq "the manifest lists the kept range of the whole journal" \
    "$(jq -r '.files[] | select(.path == "journal/all.log") | .kept_range.since != null' "$SW/x/bundle/manifest.json")" "true"
assert_eq "a unit that is not installed is reported as missing" \
    "$(jq -r '.files[] | select(.path == "logs/docker-control.service.log") | .state' "$SW/x/bundle/manifest.json")" "missing"
