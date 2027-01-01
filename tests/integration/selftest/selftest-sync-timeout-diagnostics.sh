#!/usr/bin/env bash
# shellcheck disable=SC2034
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib.sh"
export INTEGRATION_RUN_SUITE=1
source "$HERE/../lib/run-state.sh"

echo "== first sync-timeout retains bounded, redacted Monero and Tor diagnostics =="

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
IT_MODE=local
MONERO_MODE=real
TOR_MODE=real
CALLS="$WORK/calls"

SECRET_PW="pw-$(printf 'q%.0s' $(seq 12))"
SECRET_COOKIE="$(printf 'ab%.0s' $(seq 32))"
SECRET_PEER=203.0.113.77
SECRET_ONION="$(printf 'b%.0s' $(seq 56)).onion"
SECRET_FP="$(printf 'AB%.0s' $(seq 20))"
SECRET_LAN=10.84.0.26
STUB_OUT="$WORK/stub"
REAL_GREP="$(command -v grep)"
mkdir -p "$STUB_OUT" "$WORK/bin"
export CALLS MONERO_MODE TOR_MODE SECRET_PW SECRET_COOKIE SECRET_PEER SECRET_ONION SECRET_FP SECRET_LAN STUB_OUT REAL_GREP

monero_fixture() {
    case "$MONERO_MODE" in
    real)
        printf '##info\n{"status":"OK","height":3000100,"target_height":3000183,"synchronized":false,"busy_syncing":true,"restricted":false,"outgoing_connections_count":7,"incoming_connections_count":2,"white_peerlist_size":900,"grey_peerlist_size":4000,"top_block_hash":"%s","MONERO_NODE_PASSWORD":"%s"}\n' "$SECRET_COOKIE" "$SECRET_PW"
        printf '##connections\n{"result":{"status":"OK","connections":[{"address":"%s:18080","height":3000183,"incoming":false,"current_download":1200,"current_upload":30,"recv_count":5000000,"send_count":40000,"peer_id":"%s"},{"address":"%s:18080","height":3000100,"incoming":true,"current_download":0,"current_upload":5,"recv_count":700,"send_count":300}]}}\n' "$SECRET_PEER" "$SECRET_FP" "$SECRET_LAN"
        printf '##published\n{"status":"OK","height":3000100,"target_height":3000183,"synchronized":false,"busy_syncing":true,"restricted":true,"outgoing_connections_count":0,"incoming_connections_count":0,"white_peerlist_size":0,"grey_peerlist_size":0}\n'
        ;;
    noinfo)
        printf '##info\n{"error":{"code":-1}}\n##connections\n{"result":{"status":"OK","connections":[{"height":3000183,"incoming":false}]}}\n##published\n'
        ;;
    restricted)
        printf '##info\n{"status":"OK","height":3000100,"target_height":3000183,"synchronized":false,"restricted":true,"outgoing_connections_count":0,"incoming_connections_count":0,"white_peerlist_size":0,"grey_peerlist_size":0}\n##connections\n{"error":{"code":-1,"message":"Method not allowed"}}\n##published\n'
        ;;
    esac
}

tor_fixture() {
    printf '##control\n250 OK\r\n250-status/circuit-established=1\r\n250 OK\r\n250-status/bootstrap-phase=NOTICE BOOTSTRAP PROGRESS=100 TAG=done SUMMARY="Done"\r\n250 OK\r\n'
    case "$TOR_MODE" in
    single)
        printf '250-circuit-status=7 LAUNCHED PURPOSE=GENERAL\r\n250 OK\r\n250-stream-status=9 NEW 0 %s:18083\r\n250 OK\r\n250 closing connection\r\n##state\nbins 0\n' "$SECRET_ONION"
        return
        ;;
    esac
    printf '250+circuit-status=\r\n1 LAUNCHED BUILD_FLAGS=NEED_CAPACITY PURPOSE=GENERAL\r\n2 EXTENDED $%s~relay BUILD_FLAGS=NEED_CAPACITY\r\n3 BUILT $%s~relay,$%s~r2 PURPOSE=HS_CLIENT_REND REND_QUERY=%s\r\n4 LAUNCHED PURPOSE=GENERAL\r\n5 GUARD_WAIT $%s~relay PURPOSE=GENERAL\r\n.\r\n250 OK\r\n' "$SECRET_FP" "$SECRET_FP" "$SECRET_FP" "$SECRET_ONION" "$SECRET_FP"
    printf '250+stream-status=\r\n10 NEW 0 %s:18083 SOCKS_USERNAME=%s\r\n11 SUCCEEDED 3 %s:9050\r\n12 CONTROLLER_WAIT 0 %s:18083\r\n.\r\n250 OK\r\n250 closing connection\r\n' "$SECRET_ONION" "$SECRET_PW" "$SECRET_PEER" "$SECRET_ONION"
    printf '##state\nCircuitBuildAbandonedCount 412\nTotalBuildTimes 1000\nbins 3\n'
}

rx() {
    echo "$1" >>"$CALLS"
    [ "${EXEC_SNIPPETS:-0}" = 1 ] && {
        bash -c "$1"
        return
    }
    case "$1" in
    *"docker exec monerod"*)
        [ "$MONERO_MODE" = fail ] && return 255
        [ "$MONERO_MODE" = hang ] && {
            sleep 30
            return
        }
        [ "$MONERO_MODE" = hugenl ] && {
            yes aaaa
            return 1
        }
        [ "$MONERO_MODE" = hugeepipe ] && {
            yes 'height=1 filler filler filler filler filler filler filler'
            return 1
        }
        [ "$MONERO_MODE" = hugeutf8 ] && {
            yes 'éééééééééé'
            return 1
        }
        [ "$MONERO_MODE" = huge ] && {
            yes 'height=1 filler filler filler filler filler filler filler'
            return
        }
        monero_fixture
        ;;
    *"docker exec tor"*)
        [ "$TOR_MODE" = fail ] && return 255
        tor_fixture
        ;;
    *) return 2 ;;
    esac
}
export -f monero_fixture tor_fixture

fresh() {
    OUT_DIR="$WORK/out-$1"
    rm -rf "$OUT_DIR"
    unset SYNC_TIMEOUT_DIAG_DONE
    : >"$CALLS"
}

OUT_FILE() { echo "$OUT_DIR/sync-timeout-diagnostics-${1:-subnet}.txt"; }

capture() {
    capture_sync_timeout_diagnostics "$@"
    sync_diag_wait
}

fresh full
capture subnet 2>/dev/null
assert_eq "collector returns success" "$?" 0
text="$(cat "$(OUT_FILE)")"
assert_contains "trigger and a collection timestamp are recorded" "$text" "trigger: subnet"
assert_contains "timestamp is UTC ISO-8601" "$text" "collected-at: 20"
assert_contains "monero sync summary retained" "$text" "height=3000100 target_height=3000183 synchronized=false busy_syncing=true"
assert_contains "unrestricted peer counts are a real reading" "$text" "peer_counts=real outgoing=7 incoming=2 white=900 grey=4000"
assert_contains "restricted published zeros are labelled not a reading" "$text" "monero.published-info: status=OK height=3000100 target_height=3000183 synchronized=false busy_syncing=true restricted=true peer_counts=not-a-reading"
assert_contains "transfer summary counts peers ahead of local, byte totals and current rates" "$text" "count=2 ahead_of_local=1 max_peer_height=3000183 incoming=1 recv_bytes_total=5000700 send_bytes_total=40300 current_download_kBps=1200 current_upload_kBps=35"
assert_contains "tor circuit summary counts GUARD_WAIT and pending circuits" "$text" "BUILT=1 EXTENDED=1 GUARD_WAIT=1 LAUNCHED=2 pending=4 total=5"
assert_contains "tor stream summary counts underscored statuses" "$text" "CONTROLLER_WAIT=1 NEW=1 SUCCEEDED=1 total=3"
assert_contains "tor bootstrap retained" "$text" "tor.bootstrap: progress=100 tag=done"
assert_contains "circuit-build-history counters retained" "$text" "CircuitBuildAbandonedCount=412 TotalBuildTimes=1000 CircuitBuildTimeBin_lines=3"
for secret in "$SECRET_PW" "$SECRET_COOKIE" "$SECRET_PEER" "$SECRET_ONION" "$SECRET_FP" "$SECRET_LAN" "AUTHENTICATE" "SOCKS_USERNAME"; do
    assert_eq "retained text carries none of: ${secret:0:8}…" "$(grep -c -F -- "$secret" "$(OUT_FILE)")" 0
done
assert_eq "the collector only talks to monerod and tor containers" "$(grep -vc 'docker exec \(monerod\|tor\)' "$CALLS")" 0
assert_eq "both probes are bounded by timeout on the box" "$(grep -c '^timeout -k 5 25 docker exec' "$CALLS")" 2

capture subnet 2>/dev/null
assert_eq "only the first timeout of a phase is captured" "$(wc -l <"$CALLS")" 2
capture scenario-two 2>/dev/null
assert_eq "a different phase gets its own capture" "$(wc -l <"$CALLS")" 4
assert_contains "the second phase file is labelled" "$(cat "$(OUT_FILE scenario-two)")" "trigger: scenario-two"

fresh restricted
MONERO_MODE=restricted capture subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "restricted RPC is not read as peers" "$text" "restricted=true peer_counts=not-a-reading(restricted-or-unknown)"
assert_eq "restricted zeros are never printed as counts" "$(grep -c 'outgoing=0\|incoming=0' "$(OUT_FILE)")" 0
assert_contains "refused get_connections is an explicit unavailable" "$text" "monero.connections: unavailable"

fresh unavailable
MONERO_MODE=fail TOR_MODE=fail capture subnet 2>/dev/null
assert_eq "unavailable probes never fail the caller" "$?" 0
text="$(cat "$(OUT_FILE)")"
assert_contains "monero unavailable is explicit" "$text" "monero.unrestricted-info: unavailable"
assert_contains "tor unavailable is explicit" "$text" "tor.control: unavailable"
assert_contains "probe errors are named" "$text" "probe-error: monero exited 255"
assert_contains "tor probe error is named" "$text" "probe-error: tor exited 255"

fresh huge
MONERO_MODE=huge capture subnet 2>/dev/null
assert_eq "truncating an oversized probe is not reported as a probe error" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0

fresh cap
SYNC_DIAG_MAX_BYTES=120 capture subnet 2>/dev/null
assert_eq "the retained file is cut at the retention bound" "$(wc -c <"$(OUT_FILE)")" 120

fresh hang
start=$SECONDS
SYNC_DIAG_LOCAL_SECONDS=2 MONERO_MODE=hang capture subnet 2>/dev/null
assert_eq "a hung probe is stopped by the local bound" "$((SECONDS - start < 15))" 1
assert_contains "a hung probe is named as a timeout" "$(cat "$(OUT_FILE)")" "probe-error: monero exited 124"
assert_contains "the tor probe still runs after a hung monero probe" "$(cat "$(OUT_FILE)")" "tor.circuits: BUILT=1"

fresh huge-epipe
MONERO_MODE=hugeepipe capture subnet 2>/dev/null
assert_eq "truncation is not a probe error when the producer exits 1 on EPIPE" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0
assert_contains "truncation is named with its bound" "$(cat "$(OUT_FILE)")" "probe-truncated: monero at $SYNC_DIAG_RAW_BYTES bytes"

fresh hugenl
MONERO_MODE=hugenl capture subnet 2>/dev/null
assert_eq "a cut that lands on a newline is still truncation, not a probe error" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0
assert_contains "a cut on a newline is named as truncation" "$(cat "$(OUT_FILE)")" "probe-truncated: monero at $SYNC_DIAG_RAW_BYTES bytes"

fresh hugeutf8
LC_ALL=C.UTF-8 MONERO_MODE=hugeutf8 capture subnet 2>/dev/null
assert_eq "multibyte output is bounded by bytes, not characters" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0
assert_contains "multibyte truncation is named" "$(cat "$(OUT_FILE)")" "probe-truncated: monero at $SYNC_DIAG_RAW_BYTES bytes"

fresh noinfo
MONERO_MODE=noinfo capture subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "an unusable info answer leaves the peers-ahead count unknown" "$text" "count=1 ahead_of_local=n/a max_peer_height=3000183"

for bad in '{}' '{"result":{}}' '{"result":{"connections":[]}}' '{"result":{"status":"OK","connections":false}}' '{"result":{"status":"BUSY"}}'; do
    assert_contains "a malformed get_connections answer is not a zero-peer reading: $bad" \
        "$(sync_diag_monero_summary $'##connections\n'"$bad")" "monero.connections: unavailable"
done

for bad in '' '552 Unrecognized key "circuit-status"' '250+circuit-status=' $'250+circuit-status=\n1 BUILT' '250-circuit-status='; do
    assert_contains "an incomplete or rejected circuit reply is not a zero count: ${bad//$'\n'/ }" \
        "$(sync_diag_tor_summary $'##control\n250 OK\n'"$bad")" "tor.circuits: unavailable(incomplete-or-rejected-reply)"
done
text="$(sync_diag_tor_summary $'##control\n250 OK\n250-circuit-status=\n250 OK\n250+stream-status=\n.\n250 OK')"
assert_contains "a complete empty circuit reply counts zero" "$text" "tor.circuits: pending=0 total=0"
assert_contains "a complete empty stream block counts zero" "$text" "tor.streams: total=0"
assert_contains "a missing circuit-established line is n/a" "$text" "tor.circuit-established: n/a"
assert_contains "missing state counters are unavailable" "$text" "tor.circuit-build-history: unavailable"

fresh redaction
orig_collect="$(declare -f sync_diag_collect)"
sync_diag_collect() {
    echo "leak MONERO_NODE_PASSWORD=$SECRET_PW"
    echo "leak peer $SECRET_PEER onion $SECRET_ONION"
    echo "kept-line"
}
capture subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
eval "$orig_collect"
assert_contains "the redaction filter runs over the retained text" "$text" "kept-line"
for secret in "$SECRET_PW" "$SECRET_PEER" "$SECRET_ONION"; do
    assert_eq "filter removes a secret the collector let through: ${secret:0:8}…" "$(grep -c -F -- "$secret" "$(OUT_FILE)")" 0
done

fresh single
TOR_MODE=single capture subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "a lone circuit in the single-line reply is counted" "$text" "LAUNCHED=1 pending=1 total=1"
assert_contains "a lone stream in the single-line reply is counted" "$text" "tor.streams: NEW=1 total=1"

fresh nodir
OUT_DIR=""
msg="$(capture subnet 2>&1)"
assert_eq "a missing output directory does not fail the caller" "$?" 0
assert_contains "a missing output directory is reported as not retained" "$msg" "diagnostics could not be retained"
assert_eq "nothing is probed without an output directory" "$(wc -l <"$CALLS")" 0

fresh unwritable
OUT_DIR=/proc/definitely/not/writable
msg="$(capture subnet 2>&1)"
assert_eq "an unwritable output directory does not fail the caller" "$?" 0
assert_contains "an uncreatable output directory is reported as not retained" "$msg" "diagnostics could not be retained in $OUT_DIR"

fresh blocked
mkdir -p "$(OUT_FILE)"
msg="$(capture subnet 2>&1)"
assert_eq "a failed write does not fail the caller" "$?" 0
assert_contains "a failed write is reported as not retained" "$msg" "diagnostics could not be retained in $(OUT_FILE)"
assert_eq "a failed write never claims the file was retained" "$(grep -c 'diagnostics retained in' <<<"$msg")" 0

fresh exec
cat >"$WORK/bin/docker" <<'STUB'
#!/usr/bin/env bash
[ "$1" = exec ] || exit 2
echo "$2" >>"$STUB_OUT/containers"
shift 2
exec "$@"
STUB
cat >"$WORK/bin/curl" <<'STUB'
#!/usr/bin/env bash
cat >>"$STUB_OUT/curl.stdin"
printf '%s\n' "$*" >>"$STUB_OUT/curl.args"
[ -z "${CURL_FAIL:-}" ] || [[ "$*" != *$CURL_FAIL* ]] || exit 28
case "$*" in
*127.0.0.1:18085/get_info*) printf '{"status":"OK","height":3100000,"target_height":3100083,"synchronized":false,"busy_syncing":true,"restricted":false,"outgoing_connections_count":0,"incoming_connections_count":0,"white_peerlist_size":12,"grey_peerlist_size":40}' ;;
*get_connections*127.0.0.1:18085/json_rpc*) printf '{"id":"0","jsonrpc":"2.0","result":{"status":"OK","untrusted":false}}' ;;
*127.0.0.1:18081/get_info*) printf '{"status":"OK","height":3100000,"target_height":3100083,"synchronized":false,"busy_syncing":true,"restricted":true,"outgoing_connections_count":0,"incoming_connections_count":0}' ;;
*) exit 7 ;;
esac
STUB
cat >"$WORK/bin/xxd" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "-p -c 256 /var/lib/tor/control_auth_cookie" ] || exit 2
echo "$SECRET_COOKIE"
STUB
cat >"$WORK/bin/nc" <<'STUB'
#!/usr/bin/env bash
echo "$*" >"$STUB_OUT/nc.args"
cat >"$STUB_OUT/nc.stdin"
printf '250 OK\r\n250-status/circuit-established=0\r\n250 OK\r\n250-status/bootstrap-phase=NOTICE BOOTSTRAP PROGRESS=85 TAG=ap_conn SUMMARY="Connecting"\r\n250 OK\r\n'
printf '250+circuit-status=\r\n1 GUARD_WAIT $%s~relay PURPOSE=GENERAL\r\n2 LAUNCHED PURPOSE=GENERAL\r\n.\r\n250 OK\r\n250-stream-status=\r\n250 OK\r\n' "$SECRET_FP"
sed 's/^/514 /' "$STUB_OUT/nc.stdin"
printf '250 closing connection\r\n'
STUB
cat >"$WORK/bin/grep" <<'STUB'
#!/usr/bin/env bash
a=()
for x in "$@"; do
    [ "$x" = /var/lib/tor/state ] && x="${STATE_FILE:-$STUB_OUT/state}"
    a+=("$x")
done
exec "$REAL_GREP" "${a[@]}"
STUB
chmod +x "$WORK/bin/"*
printf 'Guard in=default rsa_id=%s\nCircuitBuildAbandonedCount 7\nTotalBuildTimes 20\nCircuitBuildTimeBin 100 3\nCircuitBuildTimeBin 200 5\n' "$SECRET_FP" >"$STUB_OUT/state"
PATH="$WORK/bin:$PATH" EXEC_SNIPPETS=1 MONERO_NODE_USERNAME=rpcuser MONERO_NODE_PASSWORD="$SECRET_PW" \
    capture subnet "monero synced" 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "the executed snippets name the first timed-out wait" "$text" "trigger: subnet, first timed-out wait: monero synced"
assert_contains "the executed monero snippet reads the loopback admin RPC" "$text" "monero.unrestricted-info: status=OK height=3100000 target_height=3100083 synchronized=false busy_syncing=true restricted=false peer_counts=real outgoing=0 incoming=0 white=12 grey=40"
assert_contains "a node with no peers is a zero reading, not unavailable" "$text" "monero.connections: count=0 ahead_of_local=0 max_peer_height=n/a incoming=0 recv_bytes_total=0 send_bytes_total=0"
assert_contains "the executed monero snippet reads the published RPC" "$text" "monero.published-info: status=OK height=3100000 target_height=3100083 synchronized=false busy_syncing=true restricted=true peer_counts=not-a-reading"
assert_contains "the executed tor snippet counts circuits" "$text" "tor.circuits: GUARD_WAIT=1 LAUNCHED=1 pending=2 total=2"
assert_contains "an empty single-line stream reply counts nothing" "$text" "tor.streams: total=0"
assert_contains "the executed tor snippet reads bootstrap progress" "$text" "tor.bootstrap: progress=85 tag=ap_conn"
assert_contains "the executed tor snippet reads the state file counters" "$text" "tor.circuit-build-history: CircuitBuildAbandonedCount=7 TotalBuildTimes=20 CircuitBuildTimeBin_lines=2"
assert_eq "the executed snippets report no probe error" "$(grep -c 'probe-' "$(OUT_FILE)")" 0
assert_eq "the executed snippets enter only monerod and tor" "$(sort -u "$STUB_OUT/containers" | tr '\n' ' ')" "monerod tor "
assert_eq "the RPC login reaches curl on stdin" "$(grep -c -F "user = \"rpcuser:$SECRET_PW\"" "$STUB_OUT/curl.stdin")" 3
assert_eq "the RPC login never reaches curl's arguments" "$(grep -c -F -- "$SECRET_PW" "$STUB_OUT/curl.args")" 0
assert_eq "the control port gets the cookie" "$(grep -c -F "AUTHENTICATE $SECRET_COOKIE" "$STUB_OUT/nc.stdin")" 1
assert_eq "only read-only control verbs are sent" "$(tr -d '\r' <"$STUB_OUT/nc.stdin" | cut -d' ' -f1 | sort -u | tr '\n' ' ')" "AUTHENTICATE GETINFO QUIT "
assert_eq "the control connection is local and bounded" "$(cat "$STUB_OUT/nc.args")" "-w 3 127.0.0.1 9051"
for secret in "$SECRET_PW" "$SECRET_COOKIE" "$SECRET_FP" "AUTHENTICATE" "rpcuser"; do
    assert_eq "an echoed control reply leaks none of: ${secret:0:8}…" "$(grep -c -F -- "$secret" "$(OUT_FILE)")" 0
done

fresh background
orig_collect="$(declare -f sync_diag_collect)"
sync_diag_collect() {
    sleep 3
    echo slow-record
}
start=$SECONDS
capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "the capture does not delay the waits and assertions that follow" "$((SECONDS - start < 2))" 1
sync_diag_wait
assert_eq "waiting for the capture leaves the record complete" "$(cat "$(OUT_FILE)")" "slow-record"

fresh short-write
sync_diag_collect() { printf '%3000s\n' end; }
msg="$(
    ulimit -f 1
    capture subnet 2>&1
)"
assert_contains "a short write is reported as not retained" "$msg" "diagnostics could not be retained"
assert_eq "a short write never claims the file was retained" "$(grep -c 'diagnostics retained in' <<<"$msg")" 0

fresh redact-fails
sync_diag_collect() { printf 'one\ntwo\n'; }
msg="$(
    redact() {
        head -n 1
        return 1
    }
    capture subnet 2>&1
)"
assert_contains "a failed redaction filter is reported as not retained" "$msg" "diagnostics could not be retained"
assert_eq "nothing is written past a failed redaction filter" "$([ -e "$(OUT_FILE)" ] && echo written || echo absent)" absent
eval "$orig_collect"

fresh failed-probes
cat >"$WORK/bin-fail-curl" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
exit 28
STUB
mkdir -p "$WORK/bin-fail"
mv "$WORK/bin-fail-curl" "$WORK/bin-fail/curl"
cat >"$WORK/bin-fail/nc" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '250 OK\r\n'
exit 1
STUB

chmod +x "$WORK/bin-fail/"*
PATH="$WORK/bin-fail:$WORK/bin:$PATH" EXEC_SNIPPETS=1 capture subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "a failed curl inside the snippet is a probe error" "$text" "probe-error: monero exited 28"
assert_contains "a failed control connection is a probe error" "$text" "probe-error: tor exited 1"
assert_contains "a control reply cut after authentication counts nothing" "$text" "tor.circuits: unavailable"

for request in 18085/get_info get_connections 18081/get_info; do
    fresh "curl-${request//\//-}"
    CURL_FAIL="$request" PATH="$WORK/bin:$PATH" EXEC_SNIPPETS=1 capture subnet 2>/dev/null
    assert_contains "one failed request is a probe error: $request" "$(cat "$(OUT_FILE)")" "probe-error: monero exited 28"
done

fresh state-unreadable
STATE_FILE="$WORK/absent" PATH="$WORK/bin:$PATH" EXEC_SNIPPETS=1 capture subnet 2>/dev/null
assert_contains "an unreadable Tor state file is a probe error" "$(cat "$(OUT_FILE)")" "probe-error: tor exited 4"

echo "selftest-sync-timeout-diagnostics: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ]
