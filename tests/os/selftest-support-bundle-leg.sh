#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/appliance-support-bundle-proof-leg.sh
. "$HERE/appliance-support-bundle-proof-leg.sh"
# shellcheck source=tests/os/support-bundle-fixture.sh
. "$HERE/support-bundle-fixture.sh"
td=$(mktemp -d)
trap 'rm -rf "$td"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then
        echo "  ok   — $1"
    else
        echo "  FAIL — $1 (expected $3, got $2)"
        fails=$((fails + 1))
    fi
}

ip=192.0.2.10
sleep() { :; }
date() {
    if [ "${1:-}" = +%s ]; then cat "$td/clock"; else command date "$@"; fi
}
advance() { echo $(($(cat "$td/clock") + $1)) >"$td/clock"; }

dashboard_curl() {
    local url="${!#}" a m="" out="" prev=""
    case "$url" in
    */api/state) printf '{"control_enabled":%s}' "$RT_STATE" ;;
    */api/config) printf '%s' "$RT_CONFIG" ;;
    *support-bundle-result*)
        advance "$APPLY_AFTER"
        head -n1 "$td/results"
        [ "$(wc -l <"$td/results")" -le 1 ] || sed -i 1d "$td/results"
        ;;
    *support-bundle-download*)
        for a in "$@"; do
            [ "$prev" = -m ] && m="$a"
            [ "$prev" = -o ] && out="$a"
            prev="$a"
        done
        printf '%s' "$m" >"$td/download-m"
        if [ "$DOWNLOAD_TAKES" -gt "$m" ] && [ "${OVERRUN:-}" != 1 ]; then
            advance "$m"
            return 28
        fi
        advance "$DOWNLOAD_TAKES"
        cp "${ZIP:-$td/zips/$(cat "$td/mode").zip}" "$out"
        ;;
    esac
}
dashboard_control_post() {
    echo post >>"$td/posts"
    echo "$1 $2" >"$td/request"
    printf '%s' "$POST"
}
accepted=$'{"id":"R1"}\n202'
applied='{"status":"applied"}'

echo "== the control channel counts as off only when the running dashboard says so =="
runtime_case() {
    RT_STATE="$1" RT_CONFIG="$2" SB_RUNTIME_TRIES=2
    if _sb_runtime_control_off; then echo off; else echo on; fi
}
check "runtime off and the config route 404" "$(runtime_case false 404)" off
check "a stale runtime still enabled with the config route served" "$(runtime_case true 200)" on
check "a runtime that reports off but still serves the config route" "$(runtime_case false 200)" on
check "a runtime that reports on though the config route is gone" "$(runtime_case true 404)" on
check "a state response whose flag is null" "$(runtime_case null 404)" on
check "a state response that is not JSON" "$(runtime_case '"x' 404)" on
RT_STATE=false RT_CONFIG=200 SB_RUNTIME_TRIES=1
_sb_runtime_control_off || true
check "the diagnostic reports a false flag as false" "$SB_RUNTIME" "control_enabled=false config=200"

echo "== switching the control channel off names the stage that failed =="
mkdir -p "$td/host" "$td/bin"
cat >"$td/host/pithead" <<'EOF'
#!/bin/sh
[ "$BREAK" != apply ] || exit 1
[ "$BREAK" != dotenv ] || exit 0
echo "DASHBOARD_CONTROL_ENABLED=$(jq -r .dashboard.control.enabled config.json)" >.env
EOF
cat >"$td/bin/install" <<EOF
#!/bin/sh
stat -c %a "\$3" >"$td/copy-mode"
[ "\$BREAK" != install ] || exit 1
exec "$(command -v install)" "\$@"
EOF
chmod +x "$td/host/pithead" "$td/bin/install"
_control_requests_drained() { [ "$BREAK" != drain ]; }
approval_capture_restore_snapshot() { [ "$BREAK" != snapshot ]; }
_ssh() {
    case "$1" in
    "bash -s -- T "*) guest "${1##* }" ;;
    "bash -s -- "*) guest "wrong-tag" ;;
    *) BREAK="$BREAK" PATH="$td/bin:$PATH" bash -c "${1//\/data\/pithead/"$td/host"}" ;;
    esac
}
stage_case() {
    BREAK="$1" RT_STATE="$2" RT_CONFIG="$3" SB_RUNTIME_TRIES=2
    echo '{"dashboard":{"control":{"enabled":true}}}' >"$td/host/config.json"
    echo 'DASHBOARD_CONTROL_ENABLED=true' >"$td/host/.env"
    if _sb_control_off; then SB_STAGE=passed; fi
    echo "$SB_STAGE $(jq .dashboard.control.enabled "$td/host/config.json") $(find "$td/host" -name 'config.sbproof' | wc -l | tr -d ' ')"
}
check "every stage passes and the edited copy is removed" "$(stage_case none false 404)" "passed false 0"
check "the edited copy is private while it exists" "$(cat "$td/copy-mode")" 600
check "requests that never drain" "$(stage_case drain false 404)" "drain true 0"
check "a snapshot that cannot be taken" "$(stage_case snapshot false 404)" "snapshot true 0"
check "a copy that cannot be installed leaves the config and no copy" "$(stage_case install false 404)" "apply true 0"
check "an apply that fails" "$(stage_case apply false 404)" "apply false 0"
check "an apply that leaves the host .env enabled" "$(stage_case dotenv false 404)" "dotenv false 0"
check "a host .env set to false with a stale runtime" "$(stage_case none true 200)" "runtime false 0"

echo "== each export is bounded at the limit from the accepted request to the finished download =="
mkdir -p "$td/zips" "$td/src/bundle"
echo x >"$td/src/bundle/manifest.json"
(cd "$td/src" && python3 -I -m zipfile -c "$td/good.zip" bundle)
export_case() {
    APPLY_AFTER="$1" DOWNLOAD_TAKES="$2" POST="${4:-$accepted}" ZIP="${ZIP:-$td/good.zip}"
    printf '%s\n' "${3:-$applied}" >"$td/results"
    echo 0 >"$td/clock"
    rm -rf "$td/out"
    mkdir -p "$td/out"
    : >"$td/download-m"
    : >"$td/posts"
    if _sb_export 2026-01-01T00:00:00Z 2026-01-01T00:01:00Z "$td/out"; then
        echo "pass:$SB_ELAPSED:$(cat "$td/download-m")"
    else
        echo "fail:$(cat "$td/download-m"):$SB_ERR"
    fi
}
busy=$(sed -n 's/.*error:"\([^"]*less than a minute[^"]*\)".*/\1/p' "$HERE/../../lib/pithead/46b-control-support-bundle.sh")
limited="{\"status\":\"rejected\",\"error\":\"$busy\"}"
check "a quick export passes and reports its elapsed time" "$(export_case 10 5)" "pass:15:290"
check "the request asks for the seeded window" "$(cat "$td/request")" 'support-bundle {"since":"2026-01-01T00:00:00Z","until":"2026-01-01T00:01:00Z"}'
check "a refused request is reported with its HTTP status" "$(export_case 10 5 "" $'{"id":"R1"}\n409')" "fail::the request was not accepted (409)"
check "an acceptance without a request id is refused" "$(export_case 10 5 "" $'{}\n202')" "fail::the request was not accepted (202)"
check "a failed collection is reported with the host's reason" "$(export_case 10 5 '{"status":"failed","error":"no space"}')" "fail::the request ended as 'failed' within 300s (no space)"
check "a request still pending at the limit starts no download" "$(export_case 100 5 '{"status":"pending"}')" "fail::the request ended as 'pending' within 300s ()"
check "a rate-limited request is retried with a fresh limit" "$(export_case 200 5 "$limited"$'\n'"$applied")" "pass:205:100"
check "a request that stays rate-limited ends as rejected" "$(export_case 10 5 "$limited")" "fail::the request ended as 'rejected' within 300s ($busy)"
check "a rate-limited request is sent at most six times" "$(wc -l <"$td/posts" | tr -d ' ')" 6
check "applied at 295 s, the download gets only the 5 s left" "$(export_case 295 120)" "fail:5:the dashboard download failed or did not finish within the 300s limit"
check "a download finishing at 299 s passes" "$(export_case 290 9)" "pass:299:10"
check "a download that ends past its own bound is over the limit" "$(OVERRUN=1 export_case 295 10)" "fail:5:the accepted export took 305s from request to finished download, over the 300s limit"
check "applied after the limit, no download starts" "$(export_case 301 1)" "fail::the 300s limit ran out before the download started"
echo junk >"$td/junk.zip"
check "a download that is not a zip" "$(ZIP="$td/junk.zip" export_case 10 5)" "fail:290:the download is not a readable zip or did not extract within 60s"
mkdir -p "$td/slow" "$td/late"
printf '#!/bin/sh\nexec sleep 5\n' >"$td/slow/python3"
cat >"$td/late/python3" <<EOF
#!/bin/sh
echo \$((\$(cat "$td/clock") + 30)) >"$td/clock"
exec "$(command -v python3)" "\$@"
EOF
chmod +x "$td/slow/python3" "$td/late/python3"
check "a stalled extraction is cut off by its own bound" "$(SB_UNZIP_LIMIT=1 PATH="$td/slow:$PATH" export_case 10 5)" "fail:290:the download is not a readable zip or did not extract within 1s"
check "the elapsed time stops when the download returns, not after extraction" "$(PATH="$td/late:$PATH" export_case 285 10)" "pass:295:15"

echo "== the whole leg passes only on a healthy baseline and one bundle per injected fault =="
for mode in baseline tor-wedged monerod-stopped both-faults; do
    fixture "$td/src/$mode/bundle" "${mode/both-faults/tor-wedged}"
done
addfail "$td/src/both-faults/bundle" status/monerod.json failed
printf '{"service":"monerod","reachable":false}\n' >"$td/src/both-faults/bundle/status/monerod.json"
for mode in leaky:seeded-secret early:sbproof-before-T late:sbproof-after-T; do
    cp -R "$td/src/baseline" "$td/src/${mode%%:*}"
    echo "${mode#*:}" >>"$td/src/${mode%%:*}/bundle/journal/all.log"
done
for mode in baseline tor-wedged monerod-stopped both-faults leaky early late; do
    (cd "$td/src/$mode" && python3 -I -m zipfile -c "$td/zips/$mode.zip" bundle)
done
# shellcheck disable=SC2034
SCRIPT_DIR="$HERE" SSH_ERR=/dev/null
ok() { echo ok >>"$td/rows"; }
bad() { echo "bad $1" >>"$td/rows"; }
info() { :; }
od() { echo ' T'; }
curl() { printf '%s' "$UNAUTH"; }
approval_restore_pending() { echo restore >>"$td/calls" && [ "$BREAK" != restore ]; }
sensitive_live_config() { [ "$BREAK" != live-config ]; }
guest() {
    echo "$1" >>"$td/calls"
    case "$1" in
    window)
        printf 'CANARY seeded-secret\nCTRDIAG none\n'
        [ "$BREAK" = no-window ] || echo 'WINDOW 2026-01-01T00:00:00Z 2026-01-01T00:01:00Z'
        ;;
    wedge-tor) echo tor-wedged >"$td/mode" ;;
    stop-monerod) echo monerod-stopped >"$td/mode" ;;
    release-tor | start-monerod) echo baseline >"$td/mode" ;;
    esac
    [ "$1" != "$BREAK" ]
}
leg() {
    BREAK="$1" ZIP="${2:+$td/zips/$2.zip}" UNAUTH="${3:-401}" RT_STATE="${4:-false}" RT_CONFIG="${5:-404}"
    APPLY_AFTER=10 DOWNLOAD_TAKES=5 POST="$accepted" SB_RUNTIME_TRIES=1
    echo '{"dashboard":{"control":{"enabled":true}}}' >"$td/host/config.json"
    echo "${6:-$applied}" >"$td/results"
    echo 0 >"$td/clock"
    echo baseline >"$td/mode"
    : >"$td/rows"
    : >"$td/calls"
    (set +e && phase_provision_support_bundle_proof 192.0.2.10 user pass)
    echo "$(grep -c '^ok' "$td/rows") ok$(sed -n 's/^bad support bundle (\([^)]*\)): .*/; \1/p; s/^bad support bundle proof: \([^(]*[^( ]\).*/; \1/p; s/^bad an /; /p' "$td/rows" | tr -d '\n')"
}
reason() { leg "$@" >/dev/null && sed -n 's/^bad support bundle //p' "$td/rows"; }
calls() { tr '\n' ' ' <"$td/calls"; }
faults="wedge-tor reseed-tor-state release-tor has-monerod stop-monerod reseed-tor-state start-monerod"
check "a healthy run reports seven passing rows" "$(leg none)" "7 ok"
check "the faults are injected one at a time and undone" "$(calls)" "window reseed-tor-state $faults cleanup restore "
check "one healthy bundle served for every round fails both fault rounds" "$(leg none baseline)" "5 ok; Tor wedged; monerod stopped"
check "one bundle carrying both faults fails the baseline" "$(leg none both-faults)" "2 ok; baseline"
check "no fault is injected after a failed baseline" "$(calls)" "window reseed-tor-state tor-state-probe cleanup restore "
check "a secret declared by the seed is searched for" "$(reason none leaky)" "(baseline): seeded secret #1 appears in the bundle"
check "a line from before the window is searched for" "$(reason none early)" "(baseline): a seeded line outside the window is present in the bundle"
check "a line from after the window is searched for" "$(reason none late)" "(baseline): a seeded line outside the window is present in the bundle"
check "an export that fails is red" "$(leg none "" 401 false 404 '{"status":"failed"}')" "2 ok; baseline"
check "no fault is injected after a failed export" "$(calls)" "window reseed-tor-state cleanup restore "
check "a stale runtime is the only failure reported" "$(leg none "" 401 true 200)" "1 ok; could not switch the control channel off"
check "nothing is seeded or exported on a stale runtime" "$(calls)" "restore "
check "an unauthenticated answer of 200 fails both rows" "$(leg none "" 200)" "5 ok; unauthenticated download of the support bundle answered HTTP 200; unauthenticated support bundle request answered HTTP 200"
seedfail="2 ok; seeding the window and the secrets on the guest failed"
check "a failed seed is red" "$(leg window)" "$seedfail"
check "a failed seed is still cleaned up" "$(calls)" "window cleanup restore "
check "a seed that prints no window is red, not skipped" "$(leg no-window)" "$seedfail"
check "a wedge that fails is red" "$(leg wedge-tor)" "7 ok; could not wedge Tor on the guest"
check "a Tor that does not recover is red" "$(leg release-tor)" "7 ok; Tor did not recover after the wedge"
check "a guest without monerod is red" "$(leg has-monerod)" "6 ok; no local monerod runs on this guest, so the monerod-stopped round could not run"
check "a monerod that does not stop is red" "$(leg stop-monerod)" "6 ok; could not stop monerod on the guest"
check "a monerod that does not stop is still started again" "$(calls)" "window reseed-tor-state ${faults/stop-monerod reseed-tor-state/stop-monerod} cleanup restore "
check "a monerod that does not start again is red" "$(leg start-monerod)" "7 ok; monerod did not start again"
check "a cleanup that fails is red" "$(leg cleanup)" "7 ok; cleanup of the seeded fixtures failed"
check "a configuration that is not restored is red" "$(leg restore)" "6 ok; could not restore the original configuration"
check "a restored configuration that cannot be read is red" "$(leg live-config)" "6 ok; could not restore the original configuration"

[ "$fails" -eq 0 ] || exit 1
echo "support bundle leg selftest: ok"
