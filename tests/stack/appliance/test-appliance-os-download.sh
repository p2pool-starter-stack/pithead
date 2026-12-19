# shellcheck shell=bash
: "${STACK_SUITE:?is unset: this file is a tests/stack/run.sh fragment, not a script — run tests/stack/run.sh}"

echo "== black-box: control os-download runs on the host, in the background =="
cat >"$OSC/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "[curl] $*" >>"${CURL_LOG:-/dev/null}"
url="${*: -1}"
out=""
prev=""
for a in "$@"; do
    [ "$prev" = "-o" ] && out="$a"; [ "$prev" = "-w" ] && wfmt="$a"
    prev="$a"
done
case "$url" in
*api.github.com*)
    cat "${CURL_API_RESPONSE:?}"
    printf '\n%s' "${GH_STUB_CODE:-200}"
    ;;
*releases/download/*) [ "$wfmt" = "%{http_code}" ] && { printf '200'; exit 0; }
    n=0
    [ -f "${CURL_COUNT:-/nonexistent}" ] && n=$(cat "$CURL_COUNT")
    n=$((n + 1))
    [ -n "${CURL_COUNT:-}" ] && printf '%s' "$n" >"$CURL_COUNT"
    if [ "${CURL_RC:-0}" = "28" ]; then
        head -c "${CURL_PARTIAL_BYTES:-300}" "${CURL_BUNDLE:?}" >"$out"
        exit 28
    fi
    have=0
    [ -f "$out" ] && have=$(wc -c <"$out" | tr -d ' ')
    if [ "$n" -le "${CURL_RC28_TIMES:-0}" ]; then
        tail -c "+$((have + 1))" "${CURL_BUNDLE:?}" | head -c 300 >>"$out"
        exit 28
    fi
    if [ -n "${CURL_RC:-}" ] && [ "$CURL_RC" != "0" ]; then exit "$CURL_RC"; fi
    if [ "$n" -le "${CURL_FAIL_TIMES:-0}" ]; then exit 56; fi
    if [ -n "${CURL_SLOW:-}" ]; then
        tail -c "+$((have + 1))" "${CURL_BUNDLE:?}" | head -c 300 >>"$out"
        sleep "$CURL_SLOW"
        have=$((have + 300))
    fi
    tail -c "+$((have + 1))" "${CURL_BUNDLE:?}" >>"$out"; printf '\n200'
    ;;
*) exit 22 ;;
esac
exit 0
EOF
cat >"$OSC/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "[systemctl] $*" >>"${SYSCTL_LOG:?}"
[ "$1" = "is-active" ] && exit 3
exit 0
EOF
cat >"$OSC/bin/systemd-run" <<'EOF'
#!/usr/bin/env bash
echo "[systemd-run] $*" >>"${SYSCTL_LOG:?}"
exit 0
EOF
chmod +x "$OSC/bin/curl" "$OSC/bin/systemctl" "$OSC/bin/systemd-run"
osdl() {
    (cd "$OSC" && PATH="$OSC/bin:$PATH" RAUC_LOG="$OSC/rauc.log" CURL_LOG="$OSC/curl.log" \
        SYSCTL_LOG="$OSC/sysctl.log" CURL_API_RESPONSE="$OSC/api.json" CURL_BUNDLE="$OSC/fixture.raucb" \
        CURL_COUNT="$OSC/curl-count" PITHEAD_APPLIANCE=1 PITHEAD_OS_UPDATE_DIR="$OSDIR" \
        PITHEAD_VARIANT_FILE="$OSC/variant-release" PITHEAD_RAUC_SYSTEM_CONF="$OSC/system.conf" \
        PITHEAD_OS_DL_ATTEMPT=60 PITHEAD_OS_DL_TICK=1 env "$@" ./pithead os-download-run 2>&1)
}
rm -f "$OSDIR"/pithead-os-*
os_intent "$UOS" os-check
osrun >/dev/null
os_reset

: >"$OSC/curl.log"
: >"$OSC/sysctl.log"
rm -f "$OSC/curl-count"
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
assert_eq "a download request answers downloading at once" "$(jq -r '.status' "$OSRES/$UOS.json" 2>/dev/null)" "downloading"
assert_eq "the request fetched no bundle bytes" "$(grep -c 'releases/download' "$OSC/curl.log" || true)" "0"
assert_contains "the request launched the host loop" "$(cat "$OSC/sysctl.log")" "os-download-run"
assert_eq "the state file records the running download" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloading"
assert_eq "the state file carries the announced total" "$(jq -r '.total' "$OSSTATE" 2>/dev/null)" "1000"
os_reset

osdl CURL_RC=28 CURL_PARTIAL_BYTES=300 PITHEAD_OS_DL_MAX_ATTEMPTS=2 >/dev/null
assert_eq "an exhausted attempt cap stores a failed outcome" "$(jq -r '.outcome' "$OSSTATE" 2>/dev/null)" "failed"
assert_eq "the failed download leaves the step idle" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "idle"
assert_contains "the stored error names the attempt cap" "$(jq -r '.error' "$OSSTATE" 2>/dev/null)" "did not finish within 2 attempts"
assert_eq "the failed outcome reports the bytes so far" "$(jq -r '.bytes' "$OSSTATE" 2>/dev/null)" "300"
assert_eq "the failed outcome reports the total" "$(jq -r '.total' "$OSSTATE" 2>/dev/null)" "1000"
assert_eq "the loop made one attempt per window" "$(cat "$OSC/curl-count")" "2"
assert_eq "the partial file is kept for the resume" "$(wc -c <"$OSDIR/pithead-os-v9.9.9.raucb.partial" | tr -d ' ')" "300"
assert_eq "the request's result carries the failure" "$(jq -r '.status' "$OSRES/$UOS.json" 2>/dev/null)" "failed"
os_reset

rm -f "$OSC/curl-count"
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
assert_eq "a restarted download clears the failed outcome" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloading"
assert_eq "the restarted download reports the kept bytes" "$(jq -r '.bytes' "$OSSTATE" 2>/dev/null)" "300"
osdl CURL_RC28_TIMES=1 >/dev/null
assert_eq "the loop resumed across the closed window" "$(cat "$OSC/curl-count")" "2"
assert_eq "the resumed download completes" "$(jq -r '.status' "$OSRES/$UOS.json" 2>/dev/null)" "downloaded"
assert_eq "the second window started from the bytes the first kept" "$(jq -r '.resumed_from' "$OSRES/$UOS.json" 2>/dev/null)" "600"
assert_contains "curl was asked to continue the transfer" "$(cat "$OSC/curl.log")" "-C -"
assert_eq "the staged bundle is complete" "$(wc -c <"$OSDIR/pithead-os-v9.9.9.raucb" | tr -d ' ')" "1000"
assert_eq "the state file records the staged download" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloaded"
assert_eq "the stored state carries the final bytes" "$(jq -r '.bytes' "$OSSTATE" 2>/dev/null)" "1000"
os_reset

rm -f "$OSDIR"/pithead-os-v9.9.9.raucb* "$OSC/curl-count"
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
osdl CURL_RC=56 PITHEAD_OS_DL_RETRY_DELAY=0 PITHEAD_OS_DL_MAX_ATTEMPTS=2 >/dev/null
assert_eq "a failed transfer stores the failed outcome" "$(jq -r '.outcome' "$OSSTATE" 2>/dev/null)" "failed"
assert_contains "the stored error names the attempt cap" "$(jq -r '.error' "$OSSTATE" 2>/dev/null)" "did not finish within 2 attempts"
assert_contains "the stored error carries the last failure" "$(jq -r '.error' "$OSSTATE" 2>/dev/null)" "failed over Tor"
assert_eq "a failed transfer is retried within the loop" "$(cat "$OSC/curl-count")" "2"
assert_eq "the request's result carries the failure reason" "$(jq -r '.status' "$OSRES/$UOS.json" 2>/dev/null)" "failed"
os_reset

rm -f "$OSDIR"/pithead-os-v9.9.9.raucb* "$OSC/curl-count"
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
osdl CURL_FAIL_TIMES=1 PITHEAD_OS_DL_RETRY_DELAY=0 >/dev/null
assert_eq "a transient failure does not end the download" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloaded"
assert_eq "the loop dialed again after the transient failure" "$(cat "$OSC/curl-count")" "2"
os_reset

UOSB="88888888-8888-4888-8888-888888888888"
rm -f "$OSDIR"/pithead-os-v9.9.9.raucb* "$OSC/curl-count"
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
osdl CURL_SLOW=4 >/dev/null &
dlpid=$!
seen=""
for _ in $(seq 1 15); do
    if [ "$(jq -r '.bytes' "$OSSTATE" 2>/dev/null)" = "300" ]; then
        seen=yes
        break
    fi
    sleep 1
done
assert_eq "progress is stored while the download runs" "$seen" "yes"
assert_eq "the stored step is downloading mid-transfer" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloading"
os_intent "$UOSB" os-download "v9.9.9"
osrun >/dev/null
assert_eq "a request during the download attaches to it" "$(jq -r '.status' "$OSRES/$UOSB.json" 2>/dev/null)" "downloading"
assert_eq "the attached request reports the stored bytes" "$(jq -r '.bytes' "$OSRES/$UOSB.json" 2>/dev/null)" "300"
assert_eq "the second request dialed nothing" "$(cat "$OSC/curl-count")" "1"
wait "$dlpid" || true
assert_eq "the loop finished with the page closed" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloaded"
assert_eq "the attached request receives the outcome" "$(jq -r '.status' "$OSRES/$UOSB.json" 2>/dev/null)" "downloaded"
assert_eq "the first request receives the outcome too" "$(jq -r '.status' "$OSRES/$UOS.json" 2>/dev/null)" "downloaded"
rm -f "$OSRES/$UOSB.json"
os_reset
rm -f "$OSDIR"/pithead-os-v9.9.9.raucb* "$OSC/curl-count"
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
osdl CURL_SLOW=30 >/dev/null &
dlpid=$!
seen=""
for _ in $(seq 1 15); do
    [ "$(jq -r '.bytes' "$OSSTATE" 2>/dev/null)" = "300" ] && seen=yes && break
    sleep 1
done
loop_pid=""
for q in "$dlpid" $(pgrep -P "$dlpid" 2>/dev/null) $(pgrep -P "$dlpid" 2>/dev/null | xargs -r -n1 pgrep -P 2>/dev/null); do
    if tr '\0' ' ' <"/proc/$q/cmdline" 2>/dev/null | grep -q 'os-download-run'; then loop_pid=$q; fi
done
assert_eq "the running loop was found to signal" "$([ -n "$loop_pid" ] && echo found || echo missing)" "found"
[ -z "$loop_pid" ] || kill -TERM "$loop_pid" 2>/dev/null || true
wait "$dlpid" 2>/dev/null || true
assert_eq "a loop stopped by SIGTERM keeps the step downloading" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloading"
assert_eq "a loop stopped by SIGTERM records no failure" "$(jq -r '.outcome // "none"' "$OSSTATE" 2>/dev/null)" "none"
assert_eq "the bytes fetched before the signal are kept" "$(wc -c <"$OSDIR/pithead-os-v9.9.9.raucb.partial" | tr -d ' ')" "300"
os_reset
rm -f "$OSDIR"/pithead-os-v9.9.9.raucb* "$OSC/curl-count"
head -c 1000 "$OSC/fixture.raucb" >"$OSDIR/pithead-os-v9.9.9.raucb.partial"
printf '{"step":"downloading","version":"v9.9.9","bytes":1000,"total":1000}\n' >"$OSSTATE"
osdl >/dev/null
assert_eq "a partial that already holds every byte is promoted" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloaded"
assert_eq "the complete partial is promoted without a dial" "$(cat "$OSC/curl-count" 2>/dev/null || echo 0)" "0"
rm -f "$OSDIR"/pithead-os-v9.9.9.raucb*

rm -f "$OSDIR"/pithead-os-v9.9.9.raucb* "$OSC/curl-count"
head -c 300 "$OSC/fixture.raucb" >"$OSDIR/pithead-os-v9.9.9.raucb.partial"
printf '{"step":"downloading","version":"v9.9.9","bytes":300,"total":1000}\n' >"$OSSTATE"
: >"$OSC/sysctl.log"
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
assert_eq "a request for an interrupted download attaches to its state" "$(jq -r '.bytes' "$OSRES/$UOS.json" 2>/dev/null)" "300"
assert_contains "the request relaunches the loop that died" "$(cat "$OSC/sysctl.log")" "os-download-run"
os_reset
guard() {
    (cd "$OSC" && PATH="$OSC/bin:$PATH" PITHEAD_APPLIANCE=1 PITHEAD_OS_UPDATE_DIR="$OSDIR" \
        bash -c 'source ./pithead >/dev/null 2>&1; OS_DL_CDIR="$PWD/data/control" OS_DL_TAG=v9.9.9 OS_DL_SIZE=1000 OS_DL_SIGNALLED="$1" OS_DL_ACTIVE="$2" os_download_exit_guard' _ "$1" "$2") >/dev/null 2>&1
}
guard 1 1
assert_eq "a loop stopped by a signal leaves the download resumable" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloading"
guard 0 0
assert_eq "a loop that already finished leaves a newer start alone" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloading"
guard 0 1
assert_eq "a loop that died unexpectedly stores a failed outcome" "$(jq -r '.outcome' "$OSSTATE" 2>/dev/null)" "failed"
assert_contains "the stored error says it stopped unexpectedly" "$(jq -r '.error' "$OSSTATE" 2>/dev/null)" "stopped unexpectedly"
unset -f guard
: >"$OSDIR/.download-request"
(cd "$OSC" && PATH="$OSC/bin:$PATH" PITHEAD_APPLIANCE=1 PITHEAD_OS_UPDATE_DIR="$OSDIR" \
    bash -c 'source ./pithead >/dev/null 2>&1; os_download_attach "$PWD/data/control" "$1"; os_download_attach "$PWD/data/control" bad' _ \
    $'11111111-1111-4111-8111-111111111111\n22222222-2222-4222-8222-222222222222') >/dev/null 2>&1
assert_eq "an id that smuggles a second line is never recorded" "$(wc -l <"$OSDIR/.download-request" | tr -d ' ')" "0"
printf '9.9.9' >"$OSC/VERSION"
printf '{"step":"downloading","version":"v9.9.9","bytes":0,"total":1000}\n' >"$OSSTATE"
osdl >/dev/null
assert_eq "a resumed download of the version already running ends failed" "$(jq -r '.outcome' "$OSSTATE" 2>/dev/null)" "failed"
assert_contains "the stored error says the machine is already on it" "$(jq -r '.error' "$OSSTATE" 2>/dev/null)" "already on v9.9.9"
printf '1.3.1' >"$OSC/VERSION"
rm -f "$OSDIR"/pithead-os-v9.9.9.raucb* "$OSC/curl-count"
head -c 300 "$OSC/fixture.raucb" >"$OSDIR/pithead-os-v9.9.9.raucb.partial"
printf '{"step":"downloading","version":"v9.9.9","bytes":300,"total":1000}\n' >"$OSSTATE"
: >"$OSC/sysctl.log"
(cd "$OSC" && PATH="$OSC/bin:$PATH" SYSCTL_LOG="$OSC/sysctl.log" PITHEAD_APPLIANCE=1 PITHEAD_OS_UPDATE_DIR="$OSDIR" \
    bash -c 'source ./pithead >/dev/null 2>&1; os_download_resume') >/dev/null 2>&1
assert_contains "the boot pass relaunches an unfinished download" "$(cat "$OSC/sysctl.log")" "os-download-run"
: >"$OSC/sysctl.log"
printf '{"step":"idle"}\n' >"$OSSTATE"
(cd "$OSC" && PATH="$OSC/bin:$PATH" SYSCTL_LOG="$OSC/sysctl.log" PITHEAD_APPLIANCE=1 PITHEAD_OS_UPDATE_DIR="$OSDIR" \
    bash -c 'source ./pithead >/dev/null 2>&1; os_download_resume') >/dev/null 2>&1
assert_eq "the boot pass launches nothing for an idle state" "$(grep -c 'os-download-run' "$OSC/sysctl.log" || true)" "0"
printf '{"step":"downloading","version":"v9.9.9","bytes":300,"total":1000}\n' >"$OSSTATE"
osdl >/dev/null
assert_eq "the restarted loop completes the bundle" "$(jq -r '.step' "$OSSTATE" 2>/dev/null)" "downloaded"
assert_eq "the restarted loop resumed from the kept bytes" "$(wc -c <"$OSDIR/pithead-os-v9.9.9.raucb" | tr -d ' ')" "1000"
assert_contains "the restarted loop asked curl to continue" "$(tail -3 "$OSC/curl.log")" "-C -"
os_reset
osdl >/dev/null
assert_eq "a loop with nothing to resume exits without a dial" "$(cat "$OSC/curl-count")" "1"

dials_before=$(grep -c 'releases/download' "$OSC/curl.log" || true)
os_intent "$UOS" os-download "v9.9.9"
osrun >/dev/null
assert_eq "an already-staged bundle answers downloaded" "$(jq -r '.status' "$OSRES/$UOS.json" 2>/dev/null)" "downloaded"
assert_eq "no second transfer for a staged bundle" "$(grep -c 'releases/download' "$OSC/curl.log" || true)" "$dials_before"
os_reset

unset -f osrun osdl os_intent os_reset os_restage
rm -rf "$OSC"
unset OSC OSREQS OSRES OSSTATE OSDIR UOS UOS2 UOSB dlpid seen dials_before
