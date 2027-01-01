# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"
: "${SANDBOX:?}"

DB="$SANDBOX/diybundle"
mkdir -p "$DB/bin" "$DB/work"
DB_ADDR="44nep4y8xiQPH96nSQgkChrvUXLrLb73HK5sSGa6hVt3thisdUwb9BtFKdw9iQ89GE7yWW8xvRqG6HZrAro79hPDvYSrqCG"
DB_ONION="abcdefghijklmnopqrstuvwxyz234567abcdefghijklmnopqrstuvwx.onion"

cat >"$DB/bin/docker" <<'STUB'
#!/usr/bin/env bash
[ -z "${DB_ENGINE_DOWN:-}" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
case "$*" in
"compose ps --all --format {{.Name}}") echo "WARN the attribute version is obsolete" >&2; printf 'stack-alpha-1\nstack-beta-1\n' ;;
"compose ps --all") printf 'NAME STATUS\nstack-alpha-1 running\nstack-beta-1 exited\n' ;;
logs*)
    echo "$*" >>"$DB_DOCKER_LOG"
    name="${*: -1}"
    case "$name" in
    stack-alpha-1)
        echo "alpha: window marker --rpc-login rpcuser:dockpassvalue --wallet $DB_ADDR"
        echo "alpha: served $DB_ONION" >&2
        for i in $(seq 1 300); do echo "alpha: bulk-$i"; done
        ;;
    stack-beta-1) echo "beta: stopped container marker" ;;
    esac
    ;;
esac
STUB
cat >"$DB/bin/journalctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
*"-n 1"*)
    if [ -n "${DB_JOURNAL_DENIED:-}" ]; then
        echo "No journal files were opened due to insufficient permissions." >&2
        exit 1
    fi
    if [ -n "${DB_JOURNAL_PARTIAL:-}" ]; then
        echo "Hint: You are currently not seeing messages from other users and the system." >&2
        echo "      Users in groups 'adm', 'systemd-journal' can see all messages." >&2
        echo "      Pass -q to turn off this notice." >&2
    fi
    exit 0
    ;;
*"--disk-usage"*) echo "Archived and active journals take up 8.0M in the file system." ;;
*"-o short-unix"*) echo "$(($(date +%s) - 360000)).000000 host x: oldest" ;;
*"-u pithead-egress.service"*) echo "Nov 15 10:30:00 host egress: journal marker --rpc-login egressuser:egresspassvalue" ;;
esac
STUB
cat >"$DB/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
*list-unit-files*)
    printf 'pithead-egress.service enabled enabled\n'
    printf 'pithead-egress.timer enabled enabled\n'
    ;;
esac
exit 0
STUB
chmod +x "$DB/bin/"*
printf '{"dashboard":{"auth":{"password":"dashseedsecret"}}}\n' >"$DB/work/config.json"
printf 'PROXY_STRATUM_PASSWORD=envseedsecret\nSTRATUM_PORT=3333\n' >"$DB/work/.env"

db_iso() { date -u -d "@$(($(date +%s) + $1))" +%Y-%m-%dT%H:%M:%SZ; }
db_run() {
    (
        cd "$DB/work" || exit
        rm -f support-bundle-*.zip
        export PATH="$DB/bin:$PATH" PITHEAD_APPLIANCE=0 DB_ADDR DB_ONION DB_DOCKER_LOG="$DB/docker.log"
        # shellcheck source=/dev/null
        source "$STACK"
        set +e
        log() { :; }
        doctor_json() {
            echo "doctor report onion $DB_ONION" >&2
            echo '{"checks":[],"summary":{}}'
        }
        render_masked_config() {
            mkdir -p "$1/masked"
            printf '{"dashboard":{"auth":{"password":{"__secret__":true}}}}\n' >"$1/masked/config.json"
        }
        stack_support_bundle "$@"
        echo "RC:$?"
    ) 2>&1
}
db_unzip() {
    rm -rf "$2"
    mkdir -p "$2"
    python3 -I -m zipfile -e "$1" "$2" >/dev/null
}
db_man() { jq -r "$2" "$1/bundle/manifest.json"; }
db_zips() { find "$DB/work" -maxdepth 1 -name 'support-bundle-*.zip'; }

echo "== support-bundle (DIY): a windowed zip with container logs, DIY units and a manifest (#4130) =="
rm -f "$DB/docker.log"
out="$(db_run --since "$(db_iso -7200)" --until "$(db_iso -600)")"
assert_contains "the verb succeeds" "$out" "RC:0"
zip="$(db_zips)"
assert_eq "one zip is written in the current directory" "$(printf '%s\n' "$zip" | grep -c .)" "1"
assert_eq "no tarball is written" "$(find "$DB/work" -maxdepth 1 -name '*.tar.gz' | wc -l | tr -d ' ')" "0"
assert_eq "the zip is mode 600" "$(stat -c '%a' "$zip")" "600"
assert_eq "the stock zip reader accepts it" "$(python3 -I -m zipfile -t "$zip" >/dev/null 2>&1 && echo ok)" "ok"
db_unzip "$zip" "$DB/x1"
assert_contains "a running container's log is collected" "$(cat "$DB/x1/bundle/containers/stack-alpha-1.log")" "alpha: window marker"
assert_contains "a stopped container's log is collected" "$(cat "$DB/x1/bundle/containers/stack-beta-1.log")" "beta: stopped container marker"
assert_contains "a container's stderr is collected" "$(cat "$DB/x1/bundle/containers/stack-alpha-1.log")" "alpha: served"
assert_eq "the 200-line limit is gone" "$([ "$(wc -l <"$DB/x1/bundle/containers/stack-alpha-1.log")" -gt 250 ] && echo yes)" "yes"
win_since="$(db_man "$DB/x1" '.window.requested.since')"
win_until="$(db_man "$DB/x1" '.window.requested.until')"
assert_contains "docker logs is asked for the window start" "$(cat "$DB/docker.log")" "--since $win_since"
assert_contains "docker logs is asked for the window end, inclusive of its last second" \
    "$(cat "$DB/docker.log")" "--until $(date -u -d "$win_until + 1 second" +%Y-%m-%dT%H:%M:%SZ)"
assert_contains "the egress unit's journal is collected" "$(cat "$DB/x1/bundle/logs/pithead-egress.service.log")" "egress: journal marker"
assert_eq "every DIY unit has an entry in the manifest" \
    "$(db_man "$DB/x1" '[.files[].path] | map(select(. == "logs/pithead-egress.service.log" or . == "logs/pithead-egress.timer.log" or . == "logs/pithead-lan-guard.service.log" or . == "logs/pithead-lan-hold.service.log" or . == "logs/pithead-lan.timer.log")) | length')" "5"
assert_eq "an installed DIY unit with nothing in the window is empty" \
    "$(db_man "$DB/x1" '.files[] | select(.path == "logs/pithead-egress.timer.log") | .state')" "empty"
assert_eq "a DIY unit that is not installed is missing" \
    "$(db_man "$DB/x1" '.files[] | select(.path == "logs/pithead-lan.timer.log") | .state')" "missing"
assert_eq "appliance-only sources are not collected" \
    "$(db_man "$DB/x1" '[.files[].path] | map(select(startswith("journal/") or . == "rauc.txt")) | length')" "0"
assert_eq "the manifest has the same top-level fields as the appliance zip" \
    "$(db_man "$DB/x1" '[has("manifest_version","pithead_version","collected_at","window","journald","size_policy","files","failures")] | all')" "true"
assert_eq "a compose warning on stderr is not taken for a container" \
    "$(db_man "$DB/x1" '[.files[].path | select(startswith("containers/"))] | length')" "2"
assert_eq "a clean collection records no failed step" "$(db_man "$DB/x1" '.failures | length')" "0"
assert_eq "a container file has an ok state and a window in the manifest" \
    "$(db_man "$DB/x1" '.files[] | select(.path == "containers/stack-alpha-1.log") | (.state == "ok") and (.window.until != null)')" "true"
assert_eq "doctor, the masked config, the redacted env and the container list stay in the bundle" \
    "$(for f in doctor.json doctor.txt config.masked.json env.redacted compose-ps.txt; do [ -s "$DB/x1/bundle/$f" ] && printf y; done)" "yyyyy"
assert_contains "the env keeps its structure" "$(cat "$DB/x1/bundle/env.redacted")" "STRATUM_PORT=3333"

echo "== support-bundle (DIY): no seeded secret reaches the zip =="
for secret in dockpassvalue egresspassvalue envseedsecret "$DB_ADDR" "$DB_ONION"; do
    assert_not_contains "a seeded value is ABSENT from the whole zip" "$(grep -rF "$secret" "$DB/x1" || true)" "$secret"
done
assert_contains "the redactor fired on a container log" "$(cat "$DB/x1/bundle/containers/stack-alpha-1.log")" "[redacted"
assert_contains "the redactor fired on a journal file" "$(cat "$DB/x1/bundle/logs/pithead-egress.service.log")" "[redacted]"

echo "== support-bundle (DIY): a stopped engine or an unreadable journal does not fail the bundle =="
out="$(DB_ENGINE_DOWN=1 DB_JOURNAL_DENIED=1 db_run)"
assert_contains "the verb still succeeds" "$out" "RC:0"
db_unzip "$(db_zips)" "$DB/x2"
assert_contains "the engine failure is in the manifest" "$(db_man "$DB/x2" '[.failures[] | select(.step == "containers") | .reason] | join(" ")')" "not reachable"
assert_contains "the journal failure is in the manifest" "$(db_man "$DB/x2" '[.failures[] | select(.step == "journal") | .reason] | join(" ")')" "not readable"
assert_eq "no unit file claims an empty journal when it could not be read" \
    "$(db_man "$DB/x2" '[.files[].path] | map(select(startswith("logs/"))) | length')" "0"
assert_contains "the container list says the engine was not reachable" "$(cat "$DB/x2/bundle/compose-ps.txt")" "not reachable"

echo "== support-bundle (DIY): a user who sees only their own journal gets a journal failure, not empty units =="
out="$(DB_JOURNAL_PARTIAL=1 db_run)"
assert_contains "the verb succeeds with partial journal access" "$out" "RC:0"
db_unzip "$(db_zips)" "$DB/x4"
assert_contains "partial journal access is a journal failure in the manifest" \
    "$(db_man "$DB/x4" '[.failures[] | select(.step == "journal") | .reason] | join(" ")')" "not seeing messages from other users and the system"
assert_eq "partial journal access lists no DIY unit as present and empty" \
    "$(db_man "$DB/x4" '[.files[].path] | map(select(startswith("logs/"))) | length')" "0"
assert_eq "partial journal access still collects the container logs" \
    "$(db_man "$DB/x4" '[.files[].path | select(startswith("containers/"))] | length')" "2"

echo "== support-bundle (DIY): the window is validated like recovery-bundle =="
assert_contains "a start after the end is refused" "$(db_run --since "$(db_iso -60)" --until "$(db_iso -3600)")" "after end time"
assert_eq "a refused window writes nothing" "$(db_zips | wc -l | tr -d ' ')" "0"
assert_contains "a future end is refused" "$(db_run --until "$(db_iso 7200)")" "in the future"
assert_contains "an unparsable time is refused" "$(db_run --since yesterday)" "RFC 3339"
assert_contains "an unknown option is refused with usage" "$(db_run --bogus x)" "Usage: pithead support-bundle"
assert_contains "--hours still works" "$(db_run --hours 5)" "RC:0"

echo "== support-bundle (DIY): the dashboard control request builds the same zip (#4130) =="
mkdir -p "$DB/ctl/results" "$DB/ctl/audit" "$DB/ctl/staged"
printf '{"id":"d4130d41-0000-4000-8000-000000000001","action":"support-bundle","actor":"admin","since":"%s","until":"%s"}\n' \
    "$(db_iso -7200)" "$(db_iso -600)" >"$DB/ctl/req.json"
(
    export PATH="$DB/bin:$PATH" PITHEAD_APPLIANCE=0 DB_ADDR DB_ONION DB_DOCKER_LOG="$DB/docker.log"
    bash -Eeuo pipefail -c '
        cd "$1"
        source "$2"
        doctor_json() { echo "{\"checks\":[]}"; }
        render_masked_config() { return 0; }
        control_process_request "$3" "$4"
    ' _ "$DB/work" "$STACK" "$DB/ctl/req.json" "$DB/ctl"
) >/dev/null 2>&1
assert_eq "the control request applies" "$(jq -r .status "$DB/ctl/results/d4130d41-0000-4000-8000-000000000001.json")" "applied"
db_unzip "$DB/ctl/results/d4130d41-0000-4000-8000-000000000001.zip" "$DB/x3"
assert_contains "the control zip carries a container log" "$(cat "$DB/x3/bundle/containers/stack-beta-1.log")" "beta: stopped container marker"
assert_contains "the control zip carries a DIY unit journal" "$(cat "$DB/x3/bundle/logs/pithead-egress.service.log")" "egress: journal marker"

export SW="$SANDBOX/bundlewindow"
mkdir -p "$SW/bin"

echo "== support bundle: an engine that cannot list containers is a failure in the manifest (#4595) =="
mkdir -p "$SW/eng/bin" "$SW/eng/tmp"
printf '#!/bin/sh\necho "cannot connect to the podman socket at tcp://192.168.77.5:2376" >&2\nexit 125\n' >"$SW/eng/bin/podman"
chmod +x "$SW/eng/bin/podman"
(
    # shellcheck source=/dev/null
    source "$ROOT/pithead" >/dev/null 2>&1
    container_engine() { echo podman; }
    PATH="$SW/eng/bin:$PATH" bundle_support_container_logs "$SW/eng/tmp" 1024 "2026-11-26T00:00:00Z" "2026-11-26T23:59:59Z"
)
assert_contains "the failed container listing is a containers step failure" "$(cat "$SW/eng/tmp/steps.tsv" 2>/dev/null)" "containers	failed	podman ps exit 125: cannot connect to the podman socket"
assert_not_contains "…with the engine's address redacted" "$(cat "$SW/eng/tmp/steps.tsv" 2>/dev/null)" "192.168.77.5"

mkdir -p "$SW/hf/bin" "$SW/hf/tmp"
printf '#!/bin/sh\necho "unable to interpret time value" >&2\nexit 125\n' >"$SW/hf/bin/podman"
chmod +x "$SW/hf/bin/podman"
(
    # shellcheck source=/dev/null
    source "$ROOT/pithead" >/dev/null 2>&1
    container_engine() { echo podman; }
    bundle_support_cap_py >"$SW/hf/tmp/cap.py"
    PATH="$SW/hf/bin:$PATH" bundle_support_podman_health_events "$SW/hf/tmp" 1024 "2026-11-26T00:00:00Z" "2026-11-26T23:59:59Z" "2026-11-27T00:00:00Z"
)
assert_contains "the failed events read is listed with its reason" "$(cat "$SW/hf/tmp/steps.tsv" 2>/dev/null)" "podman-events/health.log	failed	exit 125: unable to interpret time value"
assert_eq "the failed events file shows as empty, not ok" "$(jq -r .state "$SW/hf/tmp/meta/podman-events__health.log.json" 2>/dev/null)" "empty"

echo "== support bundle: a journal over the cap keeps every boot and names what it dropped (#4595) =="
(
    # shellcheck source=/dev/null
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
            out.append('%s host podman[2]: @ - - [26/Nov/2026] "GET /v4.0.0/libpod/containers/abc/json HTTP/1.1" 200 1234\n' % stamp)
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

for sw_bad in 2026-13-45T00:00:00 0001-01-01T00:10:00; do
    rm -f "$SW/bad-out.log" "$SW/bad-meta.json"
    printf '2026-11-26T10:00:00+0000 host a[1]: first\n%s+0000 host a[1]: badstamp\n' "$sw_bad" >"$SW/bad.log"
    python3 -I "$SW/cap.py" "$SW/bad-out.log" 16777216 "$SW/bad-meta.json" 1 0 "2026-11-26T00:00:00Z" "2026-11-26T23:59:59Z" <"$SW/bad.log"
    assert_contains "a last line stamped $sw_bad does not lose the file" "$(cat "$SW/bad-out.log" 2>/dev/null)" "badstamp"
    assert_eq "…and the meta reads ok" "$(jq -r .state "$SW/bad-meta.json" 2>/dev/null)" "ok"
done

python3 -I - "$SW/exec.log" <<'PYEXEC'
import sys

lines = [
    "2026-11-26T10:00:00+0000 host podman[3]: 2026-11-26 container exec abc (image=x, name=dashboard, exitCode=0)\n",
    "2026-11-26T10:00:01+0000 host podman[3]: 2026-11-26 container exec_died abc (image=x, name=dashboard)\n",
    "2026-11-26T10:00:02+0000 host podman[3]: 2026-11-26 container exec_died abc (image=x, name=dashboard, exitCode=1) failedexec\n",
    "2026-11-26T10:00:03+0000 host podman[3]: 2026-11-26 container exec abc (image=x, name=tor, exitCode=0) torexec\n",
] + [
    "2026-11-26T10:00:04+0000 host podman[3]: " + " container exec " * 1550 + "name=dashboard," * 1550 + "exitCode=1 craftedexec\n"
] * 3 + [
    "2026-11-26T10:00:05+0000 host podman[3]: " + '"GET /' * 8000 + "/containers/" + "a" * 8000 + " craftedapi\n",
    "2026-11-26T10:00:06+0000 host podman[3]: " + " container health_status " * 1900 + "craftedhealth\n",
    '2026-11-26T10:00:07+0000 host podman[3]: @ - - "HEAD /_ping HTTP/1.1" 200 0 unversionedping\n',
    '2026-11-26T10:00:08+0000 host podman[3]: @ - - "GET /containers/abc/json HTTP/1.1" 200 9 unversionedinspect\n',
    '2026-11-26T10:00:09+0000 host podman[3]: @ - - "GET /v4.0.0/libpod/_ping HTTP/1.1" 200 0 libpodping\n',
]
with open(sys.argv[1], "w") as fh:
    fh.writelines(lines)
PYEXEC
sw_rc=0
timeout 5 python3 -I "$SW/cap.py" "$SW/exec-out.log" 16777216 "$SW/exec-meta.json" 1 0 "2026-11-26T00:00:00Z" "2026-11-26T23:59:59Z" <"$SW/exec.log" || sw_rc=$?
assert_eq "three 48 KB crafted podman lines are capped within 5 seconds" "$sw_rc" "0"
sw_out=$(cat "$SW/exec-out.log")
assert_eq "the meta counts two collapsed dashboard exec events" "$(jq -r '.collapsed["podman exec events"]' "$SW/exec-meta.json")" "2"
assert_contains "a failed dashboard exec is kept" "$sw_out" "failedexec"
assert_contains "an exec in another container is kept" "$sw_out" "torexec"
assert_contains "a crafted exec line with a failed exit is kept" "$sw_out" "craftedexec"
assert_contains "a crafted request line is kept" "$sw_out" "craftedapi"
assert_contains "a crafted health line is kept" "$sw_out" "craftedhealth"
assert_contains "an unversioned ping is kept" "$sw_out" "unversionedping"
assert_contains "an unversioned inspect is kept" "$sw_out" "unversionedinspect"
assert_not_contains "a versioned ping is collapsed" "$sw_out" "libpodping"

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
(
    ulimit -f 256
    python3 -I "$SW/cap.py" "$SW/spool.log" 16777216 "$SW/spool.json" 1 0 a b <"$SW/fixture.log"
)
assert_eq "a spool that cannot be written marks the file failed, not absent" "$(jq -r .state "$SW/spool.json")" "failed"
assert_contains "…with the reason in the meta" "$(jq -r .reason "$SW/spool.json")" "spool failed"
assert_contains "…and a line in the file saying so" "$(cat "$SW/spool.log")" "was not collected"

echo "== support bundle: container logs and earlier-boot kernel lines are collected on the appliance (#4595) =="
cat >"$SW/bin/podman" <<'STUB'
#!/usr/bin/env bash
case "$*" in
events*)
    ev_since="" ev_until="" ev_filter="" ev_stream=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --since) ev_since="$2"; shift 2 ;;
        --since=*) ev_since="${1#--since=}"; shift ;;
        --until) ev_until="$2"; shift 2 ;;
        --until=*) ev_until="${1#--until=}"; shift ;;
        --filter) ev_filter="$2"; shift 2 ;;
        --filter=*) ev_filter="${1#--filter=}"; shift ;;
        --stream) ev_stream="$2"; shift 2 ;;
        --stream=*) ev_stream="${1#--stream=}"; shift ;;
        *) shift ;;
        esac
    done
    printf '%s\n' "events --since $ev_since --until $ev_until --filter $ev_filter --stream $ev_stream" >>"$SW/podman-events.log"
    ev_rfc() { case "$1" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ;; *) echo "unable to interpret time value '$1'" >&2; exit 125 ;; esac; }
    ev_rfc "$ev_since"; ev_rfc "$ev_until"
    [ "$ev_filter" = "event=health_status" ] && [ "$ev_stream" = "false" ] || { echo "bad events options" >&2; exit 125; }
    printf '2026-11-26 12:00:00.1 +0000 UTC container health_status abc (name=tor, health_status=healthy, health_failing_streak=0)\n2026-11-26 12:01:00.1 +0000 UTC container health_status def (name=monerod, health_status=unhealthy, health_failing_streak=3, cmd=monerod --rpc-login rpcuser:podpassvalue)\n'
    ;;
"ps -a --format {{.Names}}") printf 'tor\nwallet-rpc\ntari-wallet\n' ;;
logs*)
    name="${*: -1}"
    echo "2026-11-26T12:00:00.000000000Z $name: container output Bootstrapped 100% (done) --rpc-login rpcuser:podpassvalue"
    ;;
esac
STUB
chmod +x "$SW/bin/podman"
mkdir -p "$SW/kbin"
cat >"$SW/kbin/journalctl" <<KSTUB
#!/usr/bin/env bash
case "\$*" in
*--list-boots*) printf -- '-1 aaaa Mon 2026-11-10 00:00:00 UTC—Tue 2026-11-11 00:00:00 UTC\\n 0 bbbb Tue 2026-11-11 00:05:00 UTC—Wed 2026-11-12 00:00:00 UTC\\n' ;;
*"-k -b 0"*) echo "\$*" >>"\${SB_JOURNAL_LOG:-/dev/null}"; echo "-- No entries --" ;;
*) exec "$SB/bin/journalctl" "\$@" ;;
esac
KSTUB
chmod +x "$SW/kbin/journalctl"
sw_id="c403c403-0000-4000-8000-0000000000a1"
rm -f "$SB/staged/.support-bundle-stamp" "$SB/journal.log"
(
    export PITHEAD_APPLIANCE=1 PITHEAD_ENGINE=podman PATH="$SW/kbin:$SW/bin:$SB/bin:$PATH"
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
assert_not_contains "a boot with no kernel lines leaves no empty header" "$(cat "$SW/x/bundle/journal/kernel.log")" "-- Boot 0 --"
assert_contains "each boot of the kernel log starts at a boot line the cap can split on" "$(cat "$SW/x/bundle/journal/kernel.log")" "-- Boot -1 --"
assert_eq "the manifest lists the kept range of the whole journal" \
    "$(jq -r '.files[] | select(.path == "journal/all.log") | .kept_range.since != null' "$SW/x/bundle/manifest.json")" "true"
assert_contains "a failing health event is collected from podman events" "$(cat "$SW/x/bundle/podman-events/health.log")" "health_status=unhealthy"
assert_not_contains "healthy health events are dropped" "$(cat "$SW/x/bundle/podman-events/health.log")" "health_status=healthy"
assert_eq "the manifest lists the podman health events file" "$(jq -r '.files[] | select(.path == "podman-events/health.log") | .state' "$SW/x/bundle/manifest.json")" "ok"
assert_not_contains "the podman health events file is redacted like the other captures" "$(cat "$SW/x/bundle/podman-events/health.log")" "podpassvalue"
assert_eq "podman events was asked for the window in RFC 3339" "$(grep -cE -- '--since [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z --until [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z' "$SW/podman-events.log")" "1"
assert_contains "podman events was filtered to health_status only" "$(cat "$SW/podman-events.log")" "--filter event=health_status"
assert_eq "the kept range carries the rewritten RFC 3339 stamp" "$(jq -r '.files[] | select(.path == "podman-events/health.log") | .kept_range.since' "$SW/x/bundle/manifest.json")" "2026-11-26T12:01:00"
assert_eq "a unit that is not installed is reported as missing" \
    "$(jq -r '.files[] | select(.path == "logs/docker-control.service.log") | .state' "$SW/x/bundle/manifest.json")" "missing"
