#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/support-bundle-verdict.sh
. "$HERE/support-bundle-verdict.sh"
td=$(mktemp -d)
trap 'rm -rf "$td"' EXIT
printf 'SECRET-ONE\nSECRET-TWO\n' >"$td/canaries"
: >"$td/empty"

fixture() {
    local d="$1" rel
    mkdir -p "$d"
    for rel in $SB_PROOF_REQUIRED; do
        mkdir -p "$d/$(dirname "$rel")"
        printf 'content of %s\n' "$rel" >"$d/$rel"
    done
    printf 'line one\nsbproof-in-T x --rpc-login [redacted] y\nline three\n' >"$d/journal/all.log"
    printf '{"service":"monerod","reachable":false}\n' >"$d/status/monerod.json"
    printf 'Guard in=sbproof bridge_addr=[redacted]\n' >"$d/tor/state-guards.txt"
    printf '{"request": {"headers": {"User-Agent": ["sbproof"]}}}\n' >"$d/caddy/access.log"
    mkdir -p "$d/logs"
    for rel in $SB_PROOF_UNITS pithead-extra.timer; do : >"$d/logs/$rel.log"; done
    printf 'tor unit line\n' >"$d/logs/tor.service.log"
    printf 'sbproof-ctr-T --rpc-login [redacted]\n' >"$d/containers/tor.log"
    {
        printf '%s\n' "$SB_PROOF_REQUIRED" containers/tor.log | tr ' ' '\n' | jq -R '{path: ., state: "ok"}'
        for rel in $SB_PROOF_UNITS pithead-extra.timer; do jq -n --arg p "logs/$rel.log" '{path: $p, state: "empty"}'; done
    } | jq -s '{manifest_version: 1, files: (map(if .path == "logs/tor.service.log" then .state = "ok" else . end)), failures: [{step: "tor/control.txt", status: "timeout"}, {step: "status/monerod.json", status: "failed"}]}' >"$d/manifest.json"
}

setstate() {
    jq --arg p "$2" --arg s "$3" '.files |= map(if .path == $p then .state = $s else . end)' "$1/manifest.json" >"$td/m" && mv "$td/m" "$1/manifest.json"
}

expect() {
    local rc=0
    support_bundle_verdict "$3" "$4" sbproof-in-T sbproof-before-T sbproof-after-T "${5:-$td/canaries}" sbproof-ctr-T containers/tor.log >"$td/out" 2>&1 || rc=$?
    if [ "$2" = pass ] && [ "$rc" -ne 0 ]; then
        echo "FAIL: $1 was refused: $(cat "$td/out")"
        exit 1
    fi
    if [ "$2" = fail ] && [ "$rc" -eq 0 ]; then
        echo "FAIL: $1 was accepted"
        exit 1
    fi
}

fixture "$td/good"
for mode in baseline tor-wedged monerod-stopped; do expect "a complete bundle in $mode mode" pass "$td/good" "$mode"; done

fixture "$td/nomanifest"
rm "$td/nomanifest/manifest.json"
expect "a bundle without manifest.json" fail "$td/nomanifest" baseline

fixture "$td/missing"
rm "$td/missing/tor/state-guards.txt"
expect "a bundle missing a required file" fail "$td/missing" baseline

fixture "$td/emptyfile"
cp "$td/empty" "$td/emptyfile/rauc.txt"
expect "a bundle with an empty required file" fail "$td/emptyfile" baseline

fixture "$td/unlisted"
jq '.files |= map(select(.path != "host.txt"))' "$td/unlisted/manifest.json" >"$td/m" && mv "$td/m" "$td/unlisted/manifest.json"
expect "a file the manifest does not list" fail "$td/unlisted" baseline

fixture "$td/noin"
printf 'line one\n' >"$td/noin/journal/all.log"
expect "a bundle without the seeded in-window line" fail "$td/noin" baseline

fixture "$td/early"
printf 'sbproof-before-T\n' >>"$td/early/journal/all.log"
expect "a bundle with the line before the start" fail "$td/early" baseline

fixture "$td/late"
printf 'sbproof-after-T\n' >>"$td/late/logs.txt"
expect "a bundle with the line after the end in another file" fail "$td/late" baseline

fixture "$td/leak"
printf 'x SECRET-TWO y\n' >>"$td/leak/caddy/access.log"
expect "a bundle that carries a seeded secret" fail "$td/leak" baseline

expect "a run that seeded no secret" fail "$td/good" baseline "$td/empty"

fixture "$td/notor"
jq '.failures |= map(select(.step != "tor/control.txt"))' "$td/notor/manifest.json" >"$td/m" && mv "$td/m" "$td/notor/manifest.json"
expect "a wedged-Tor bundle whose manifest has no Tor failure" fail "$td/notor" tor-wedged
expect "the same bundle in baseline mode" pass "$td/notor" baseline

fixture "$td/unredacted"
printf 'sbproof-in-T x --rpc-login raw y\n' >"$td/unredacted/journal/all.log"
expect "a bundle whose in-window line keeps the login" fail "$td/unredacted" baseline

fixture "$td/notorstate"
printf 'Guard in=other\n' >"$td/notorstate/tor/state-guards.txt"
expect "a wedged-Tor bundle without the seeded Tor state line" fail "$td/notorstate" tor-wedged
expect "a baseline bundle may lack the seeded Tor state line" pass "$td/notorstate" baseline

fixture "$td/nocaddy"
printf '{"request": {}}\n' >"$td/nocaddy/caddy/access.log"
expect "a bundle without the seeded Caddy entry" fail "$td/nocaddy" baseline

fixture "$td/nomonero"
jq '.failures |= map(select(.step != "status/monerod.json"))' "$td/nomonero/manifest.json" >"$td/m" && mv "$td/m" "$td/nomonero/manifest.json"
expect "a stopped-monerod bundle whose manifest has no failure" fail "$td/nomonero" monerod-stopped

fixture "$td/reachable"
printf '{"service":"monerod","reachable":true}\n' >"$td/reachable/status/monerod.json"
expect "a stopped-monerod bundle whose snapshot says reachable" fail "$td/reachable" monerod-stopped
expect "an unknown mode" fail "$td/good" bogus
fixture "$td/noctr"
printf 'other tor line\n' >"$td/noctr/containers/tor.log"
expect "a bundle whose Tor container log lacks the seeded container line" fail "$td/noctr" baseline

fixture "$td/ctrinunit"
printf 'other tor line\n' >"$td/ctrinunit/containers/tor.log"
printf 'sbproof-ctr-T --rpc-login [redacted]\n' >"$td/ctrinunit/logs/tor.service.log"
expect "a bundle with the container line only in the Tor unit log" fail "$td/ctrinunit" baseline

fixture "$td/ctrinall"
printf 'other tor line\n' >"$td/ctrinall/containers/tor.log"
printf 'sbproof-ctr-T --rpc-login [redacted]\n' >>"$td/ctrinall/journal/all.log"
expect "a bundle with the container line only in journal/all.log" fail "$td/ctrinall" baseline

fixture "$td/ctrraw"
printf 'sbproof-ctr-T --rpc-login raw\n' >"$td/ctrraw/containers/tor.log"
expect "a bundle whose container line keeps its login" fail "$td/ctrraw" baseline

fixture "$td/nounit"
rm "$td/nounit/logs/monerod.service.log"
expect "a bundle without a per-unit log of the fixed unit list" fail "$td/nounit" baseline

fixture "$td/unlistedunit"
jq '.files |= map(select(.path != "logs/pithead-extra.timer.log"))' "$td/unlistedunit/manifest.json" >"$td/m" && mv "$td/m" "$td/unlistedunit/manifest.json"
expect "a per-unit log the manifest does not list" fail "$td/unlistedunit" baseline

fixture "$td/emptyok"
setstate "$td/emptyok" logs/monerod.service.log ok
expect "an empty per-unit log the manifest records as ok" fail "$td/emptyok" baseline

fixture "$td/fullempty"
setstate "$td/fullempty" logs/tor.service.log empty
expect "a per-unit log with entries the manifest records as empty" fail "$td/fullempty" baseline

fixture "$td/missingok"
setstate "$td/missingok" logs/xmrig.service.log missing
expect "an empty per-unit log of a unit that is not installed" pass "$td/missingok" baseline

lib_units=$(sed -n 's/^readonly PITHEAD_SUPPORT_UNITS="\(.*\)"$/\1/p' "$HERE/../../lib/pithead/07a-support-bundle-collect.sh")
[ -n "$lib_units" ] && [ "$lib_units" = "$SB_PROOF_UNITS" ] || {
    echo "FAIL: SB_PROOF_UNITS differs from PITHEAD_SUPPORT_UNITS in lib/pithead/07a-support-bundle-collect.sh"
    exit 1
}

echo "support bundle verdict selftest: ok"
