#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/os/appliance-support-bundle-proof-leg.sh
. "$HERE/appliance-support-bundle-proof-leg.sh"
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
    local url="${!#}"
    case "$url" in
    */api/state) printf '{"control_enabled":%s}' "$RT_STATE" ;;
    */api/config) printf '%s' "$RT_CONFIG" ;;
    *support-bundle-result*)
        advance "$APPLY_AFTER"
        printf '{"status":"applied"}'
        ;;
    *support-bundle-download*)
        local m="" out="" prev=""
        for a in "$@"; do
            [ "$prev" = -m ] && m="$a"
            [ "$prev" = -o ] && out="$a"
            prev="$a"
        done
        printf '%s' "$m" >"$td/download-m"
        if [ "$DOWNLOAD_TAKES" -gt "$m" ]; then
            advance "$m"
            return 28
        fi
        advance "$DOWNLOAD_TAKES"
        cp "$td/good.zip" "$out"
        ;;
    esac
}
dashboard_control_post() { printf '{"id":"R1"}\n202'; }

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

_control_requests_drained() { :; }
approval_capture_restore_snapshot() { :; }
_ssh() { :; }
RT_STATE=true RT_CONFIG=200 SB_RUNTIME_TRIES=2
if _sb_control_off; then stage=passed; else stage=$SB_STAGE; fi
check "a host .env set to false with a stale runtime fails the runtime stage" "$stage" runtime

echo "== each export is bounded at the limit from the accepted request to the finished download =="
mkdir -p "$td/src/bundle"
printf 'x\n' >"$td/src/bundle/manifest.json"
(cd "$td/src" && python3 -I -m zipfile -c "$td/good.zip" bundle)
export_case() {
    APPLY_AFTER="$1" DOWNLOAD_TAKES="$2"
    echo 0 >"$td/clock"
    rm -rf "$td/out"
    mkdir -p "$td/out"
    : >"$td/download-m"
    if _sb_export 2026-01-01T00:00:00Z 2026-01-01T00:01:00Z "$td/out"; then
        echo "pass:$SB_ELAPSED:$(cat "$td/download-m")"
    else
        echo "fail:$(cat "$td/download-m")"
    fi
}
check "a quick export passes and reports its elapsed time" "$(export_case 10 5)" "pass:15:290"
check "applied at 295 s, the download gets only the 5 s left" "$(export_case 295 120)" "fail:5"
check "a download finishing at 299 s passes" "$(export_case 290 9)" "pass:299:10"
check "applied after the limit, no download starts" "$(export_case 301 1)" "fail:"
mkdir -p "$td/slow"
printf '#!/bin/sh\nexec sleep 5\n' >"$td/slow/python3"
chmod +x "$td/slow/python3"
check "a stalled extraction is cut off by its own bound" "$(SB_UNZIP_LIMIT=1 PATH="$td/slow:$PATH" export_case 10 5)" "fail:290"
mkdir -p "$td/late"
cat >"$td/late/python3" <<EOF
#!/bin/sh
echo \$((\$(cat "$td/clock") + 30)) >"$td/clock"
exec "$(command -v python3)" "\$@"
EOF
chmod +x "$td/late/python3"
check "the elapsed time stops when the download returns, not after extraction" "$(PATH="$td/late:$PATH" export_case 285 10)" "pass:295:15"

echo "== the seed cleanup never publishes a partial Tor state =="
real_grep=$(command -v grep)
mkdir -p "$td/bin" "$td/tor"
printf 'TOR_DATA_DIR=%s\nCADDY_LOG_DIR=%s\n' "$td/tor" "$td" >"$td/env"
printf '#!/bin/sh\nexit 0\n' >"$td/bin/podman"
cat >"$td/bin/grep" <<EOF
#!/bin/sh
if [ "\${SB_GREP_BREAK:-}" = 1 ] && [ "\$1" = -vF ]; then
    head -n1 "\$4"
    exit 2
fi
exec "$real_grep" "\$@"
EOF
chmod +x "$td/bin/podman" "$td/bin/grep"
cleanup_case() {
    printf '%s' "$2" >"$td/tor/state"
    chmod 640 "$td/tor/state"
    local rc=0
    SB_GREP_BREAK="$1" SBPROOF_ENV="$td/env" PATH="$td/bin:$PATH" bash "$HERE/support-bundle-guest-seed.sh" T1 cleanup 2>/dev/null || rc=$?
    printf '%s|%s' "$rc" "$(cat "$td/tor/state")"
}
full=$'Guard in=real\nTorKey sbproofkey-T1\nGuard in=sbproof bridge_addr=sbproofkey-T1\nVersion 1\n'
check "a filter that writes one line and exits 2 leaves the state unchanged" "$(cleanup_case 1 "$full")" "21|${full%$'\n'}"
check "a clean filter removes only the seeded lines" "$(cleanup_case 0 "$full")" $'0|Guard in=real\nVersion 1'
check "a state holding only seeded lines becomes empty" "$(cleanup_case 0 $'TorKey sbproofkey-T1\n')" "0|"
check "the replaced state keeps the original mode" "$(stat -c %a "$td/tor/state")" 640
check "no temporary file is left behind" "$(find "$td/tor" -name 'state.sbproof.*' | wc -l | tr -d ' ')" 0

[ "$fails" -eq 0 ] || exit 1
echo "support bundle leg selftest: ok"
