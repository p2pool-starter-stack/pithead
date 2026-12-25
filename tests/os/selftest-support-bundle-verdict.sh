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
    printf '{"service":"monerod","reachable":true}\n' >"$d/status/monerod.json"
    printf 'Guard in=other\n' >"$d/tor/state-guards.txt"
    printf '{"request": {"headers": {"User-Agent": ["sbproof"]}}}\n' >"$d/caddy/access.log"
    mkdir -p "$d/logs"
    for rel in $SB_PROOF_UNITS pithead-extra.timer; do : >"$d/logs/$rel.log"; done
    printf 'tor unit line\n' >"$d/logs/tor.service.log"
    printf 'sbproof-ctr-T --rpc-login [redacted]\n' >"$d/containers/tor.log"
    {
        printf '%s\n' "$SB_PROOF_REQUIRED" containers/tor.log | tr ' ' '\n' | jq -R '{path: ., state: "ok"}'
        for rel in $SB_PROOF_UNITS pithead-extra.timer; do jq -n --arg p "logs/$rel.log" '{path: $p, state: "empty"}'; done
    } | jq -s '{manifest_version: 1, files: (map(if .path == "logs/tor.service.log" then .state = "ok" else . end)), failures: []}' >"$d/manifest.json"
    case "${2:-baseline}" in
    tor-wedged)
        printf 'Guard in=sbproof bridge_addr=[redacted]\n' >"$d/tor/state-guards.txt"
        addfail "$d" tor/control.txt timeout
        ;;
    monerod-stopped)
        printf '{"service":"monerod","reachable":false}\n' >"$d/status/monerod.json"
        addfail "$d" status/monerod.json failed
        ;;
    esac
}

addfail() {
    jq --arg s "$2" --arg t "$3" '.failures += [{step: $s, status: $t}]' "$1/manifest.json" >"$td/m" && mv "$td/m" "$1/manifest.json"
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
expect "a complete healthy bundle in baseline mode" pass "$td/good" baseline
fixture "$td/torfault" tor-wedged
expect "a complete bundle with the Tor step timed out in tor-wedged mode" pass "$td/torfault" tor-wedged
fixture "$td/monfault" monerod-stopped
expect "a complete bundle with the monerod snapshot failed in monerod-stopped mode" pass "$td/monfault" monerod-stopped

expect "a healthy bundle in tor-wedged mode" fail "$td/good" tor-wedged
expect "a healthy bundle in monerod-stopped mode" fail "$td/good" monerod-stopped
expect "a baseline bundle whose Tor control step timed out" fail "$td/torfault" baseline
expect "a baseline bundle whose monerod snapshot failed" fail "$td/monfault" baseline

fixture "$td/broken" tor-wedged
printf '{"service":"monerod","reachable":false}\n' >"$td/broken/status/monerod.json"
addfail "$td/broken" status/monerod.json failed
expect "the same bundle with both faults as a baseline" fail "$td/broken" baseline

fixture "$td/monstep"
addfail "$td/monstep" status/monerod.json timeout
expect "a baseline bundle whose manifest records the monerod snapshot as timed out" fail "$td/monstep" baseline

fixture "$td/unreach"
printf '{"service":"monerod","reachable":false}\n' >"$td/unreach/status/monerod.json"
expect "a baseline bundle whose monerod snapshot says unreachable" fail "$td/unreach" baseline

fixture "$td/quietkernel"
: >"$td/quietkernel/journal/kernel.log"
setstate "$td/quietkernel" journal/kernel.log empty
expect "an empty kernel log the manifest records as empty" pass "$td/quietkernel" baseline
fixture "$td/kerneltimeout"
: >"$td/kerneltimeout/journal/kernel.log"
setstate "$td/kerneltimeout" journal/kernel.log empty
addfail "$td/kerneltimeout" journal/kernel.log timeout
expect "an empty kernel log whose capture timed out" fail "$td/kerneltimeout" baseline
fixture "$td/emptykernelok"
: >"$td/emptykernelok/journal/kernel.log"
expect "an empty kernel log the manifest records as ok" fail "$td/emptykernelok" baseline
fixture "$td/nokernel"
rm "$td/nokernel/journal/kernel.log"
setstate "$td/nokernel" journal/kernel.log empty
expect "a kernel log that is absent though the manifest records it as empty" fail "$td/nokernel" baseline

fixture "$td/ctrunlisted"
jq '.files |= map(select(.path != "containers/tor.log"))' "$td/ctrunlisted/manifest.json" >"$td/m" && mv "$td/m" "$td/ctrunlisted/manifest.json"
expect "a container log the manifest does not list" fail "$td/ctrunlisted" baseline
fixture "$td/ctrempty"
setstate "$td/ctrempty" containers/tor.log empty
expect "a container log the manifest records as empty" fail "$td/ctrempty" baseline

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

fixture "$td/notor" tor-wedged
jq '.failures |= map(select(.step != "tor/control.txt"))' "$td/notor/manifest.json" >"$td/m" && mv "$td/m" "$td/notor/manifest.json"
expect "a wedged-Tor bundle whose manifest has no Tor failure" fail "$td/notor" tor-wedged

fixture "$td/unredacted"
printf 'sbproof-in-T x --rpc-login raw y\n' >"$td/unredacted/journal/all.log"
expect "a bundle whose in-window line keeps the login" fail "$td/unredacted" baseline

fixture "$td/notorstate" tor-wedged
printf 'Guard in=other\n' >"$td/notorstate/tor/state-guards.txt"
expect "a wedged-Tor bundle without the seeded Tor state line" fail "$td/notorstate" tor-wedged
expect "a baseline bundle may lack the seeded Tor state line" pass "$td/good" baseline

fixture "$td/nocaddy"
printf '{"request": {}}\n' >"$td/nocaddy/caddy/access.log"
expect "a bundle without the seeded Caddy entry" fail "$td/nocaddy" baseline

fixture "$td/nomonero" monerod-stopped
jq '.failures |= map(select(.step != "status/monerod.json"))' "$td/nomonero/manifest.json" >"$td/m" && mv "$td/m" "$td/nomonero/manifest.json"
expect "a stopped-monerod bundle whose manifest has no failure" fail "$td/nomonero" monerod-stopped

fixture "$td/reachable" monerod-stopped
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

lib_units=$(
    # shellcheck source=lib/pithead/07a-support-bundle-collect.sh
    . "$HERE/../../lib/pithead/07a-support-bundle-collect.sh"
    printf '%s' "$PITHEAD_SUPPORT_UNITS"
)
[ -n "$lib_units" ] && [ "$lib_units" = "$SB_PROOF_UNITS" ] || {
    echo "FAIL: SB_PROOF_UNITS differs from PITHEAD_SUPPORT_UNITS in lib/pithead/07a-support-bundle-collect.sh"
    exit 1
}

echo "support bundle verdict selftest: ok"
