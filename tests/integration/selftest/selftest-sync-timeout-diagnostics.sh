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

monero_fixture() {
    case "$MONERO_MODE" in
    real)
        printf '##info\n{"status":"OK","height":3000100,"target_height":3000183,"synchronized":false,"busy_syncing":true,"restricted":false,"outgoing_connections_count":7,"incoming_connections_count":2,"white_peerlist_size":900,"grey_peerlist_size":4000,"top_block_hash":"%s","MONERO_NODE_PASSWORD":"%s"}\n' "$SECRET_COOKIE" "$SECRET_PW"
        printf '##connections\n{"result":{"connections":[{"address":"%s:18080","height":3000183,"incoming":false,"current_download":1200,"current_upload":30,"peer_id":"%s"},{"address":"%s:18080","height":3000100,"incoming":true,"current_download":0,"current_upload":5}]}}\n' "$SECRET_PEER" "$SECRET_FP" "$SECRET_LAN"
        printf '##published\n{"status":"OK","height":3000100,"target_height":3000183,"synchronized":false,"busy_syncing":true,"restricted":true,"outgoing_connections_count":0,"incoming_connections_count":0,"white_peerlist_size":0,"grey_peerlist_size":0}\n'
        ;;
    noinfo)
        printf '##info\n{"error":{"code":-1}}\n##connections\n{"result":{"connections":[{"height":3000183,"incoming":false}]}}\n##published\n'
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
    printf '250+circuit-status=\r\n1 LAUNCHED BUILD_FLAGS=NEED_CAPACITY PURPOSE=GENERAL\r\n2 EXTENDED $%s~relay BUILD_FLAGS=NEED_CAPACITY\r\n3 BUILT $%s~relay,$%s~r2 PURPOSE=HS_CLIENT_REND REND_QUERY=%s\r\n4 LAUNCHED PURPOSE=GENERAL\r\n.\r\n250 OK\r\n' "$SECRET_FP" "$SECRET_FP" "$SECRET_FP" "$SECRET_ONION"
    printf '250+stream-status=\r\n10 NEW 0 %s:18083 SOCKS_USERNAME=%s\r\n11 SUCCEEDED 3 %s:9050\r\n.\r\n250 OK\r\n250 closing connection\r\n' "$SECRET_ONION" "$SECRET_PW" "$SECRET_PEER"
    printf '##state\nCircuitBuildAbandonedCount 412\nTotalBuildTimes 1000\nbins 3\n'
}

rx() {
    echo "$1" >>"$CALLS"
    case "$1" in
    *"docker exec monerod"*)
        [ "$MONERO_MODE" = fail ] && return 255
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

fresh() {
    OUT_DIR="$WORK/out-$1"
    rm -rf "$OUT_DIR"
    unset SYNC_TIMEOUT_DIAG_DONE
    : >"$CALLS"
}

OUT_FILE() { echo "$OUT_DIR/sync-timeout-diagnostics-${1:-subnet}.txt"; }

fresh full
capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "collector returns success" "$?" 0
text="$(cat "$(OUT_FILE)")"
assert_contains "trigger and a collection timestamp are recorded" "$text" "trigger: subnet"
assert_contains "timestamp is UTC ISO-8601" "$text" "collected-at: 20"
assert_contains "monero sync summary retained" "$text" "height=3000100 target_height=3000183 synchronized=false busy_syncing=true"
assert_contains "unrestricted peer counts are a real reading" "$text" "peer_counts=real outgoing=7 incoming=2 white=900 grey=4000"
assert_contains "restricted published zeros are labelled not a reading" "$text" "monero.published-info: status=OK height=3000100 target_height=3000183 synchronized=false busy_syncing=true restricted=true peer_counts=not-a-reading"
assert_contains "transfer summary counts peers ahead of local" "$text" "count=2 ahead_of_local=1 max_peer_height=3000183 incoming=1 download_total=1200 upload_total=35"
assert_contains "tor circuit summary counts pending circuits" "$text" "BUILT=1 EXTENDED=1 LAUNCHED=2 pending=3 total=4"
assert_contains "tor stream summary retained" "$text" "NEW=1 SUCCEEDED=1 total=2"
assert_contains "tor bootstrap retained" "$text" "tor.bootstrap: progress=100 tag=done"
assert_contains "circuit-build-history counters retained" "$text" "CircuitBuildAbandonedCount=412 TotalBuildTimes=1000 CircuitBuildTimeBin_lines=3"
for secret in "$SECRET_PW" "$SECRET_COOKIE" "$SECRET_PEER" "$SECRET_ONION" "$SECRET_FP" "$SECRET_LAN" "AUTHENTICATE" "SOCKS_USERNAME"; do
    assert_eq "retained text carries none of: ${secret:0:8}…" "$(grep -c -F -- "$secret" "$(OUT_FILE)")" 0
done
assert_eq "the collector only talks to monerod and tor containers" "$(grep -vc 'docker exec \(monerod\|tor\)' "$CALLS")" 0
assert_eq "both probes are bounded by timeout" "$(grep -c '^timeout 25 docker exec' "$CALLS")" 2
assert_eq "no mutating tor control verb is sent" "$(grep -c 'SETCONF\|SIGNAL\|DisableNetwork' "$CALLS")" 0

capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "only the first timeout of a phase is captured" "$(wc -l <"$CALLS")" 2
capture_sync_timeout_diagnostics scenario-two 2>/dev/null
assert_eq "a different phase gets its own capture" "$(wc -l <"$CALLS")" 4
assert_contains "the second phase file is labelled" "$(cat "$(OUT_FILE scenario-two)")" "trigger: scenario-two"

fresh restricted
MONERO_MODE=restricted capture_sync_timeout_diagnostics subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "restricted RPC is not read as peers" "$text" "restricted=true peer_counts=not-a-reading(restricted-or-unknown)"
assert_eq "restricted zeros are never printed as counts" "$(grep -c 'outgoing=0\|incoming=0' "$(OUT_FILE)")" 0
assert_contains "refused get_connections is an explicit unavailable" "$text" "monero.connections: unavailable"

fresh unavailable
MONERO_MODE=fail TOR_MODE=fail capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "unavailable probes never fail the caller" "$?" 0
text="$(cat "$(OUT_FILE)")"
assert_contains "monero unavailable is explicit" "$text" "monero.unrestricted-info: unavailable"
assert_contains "tor unavailable is explicit" "$text" "tor.control: unavailable"
assert_contains "probe errors are named" "$text" "probe-error: monero exited 255"
assert_contains "tor probe error is named" "$text" "probe-error: tor exited 255"

fresh huge
MONERO_MODE=huge capture_sync_timeout_diagnostics subnet 2>/dev/null
size="$(wc -c <"$(OUT_FILE)")"
assert_eq "truncating an oversized probe is not reported as a probe error" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0
assert_num_ge "oversized probe output stays within the retention bound" "$((SYNC_DIAG_MAX_BYTES - size))" 0

fresh huge-epipe
MONERO_MODE=hugeepipe capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "truncation is not a probe error when the producer exits 1 on EPIPE" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0
assert_contains "truncation is named with its bound" "$(cat "$(OUT_FILE)")" "probe-truncated: monero at $SYNC_DIAG_RAW_BYTES bytes"

fresh hugenl
MONERO_MODE=hugenl capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "a cut that lands on a newline is still truncation, not a probe error" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0
assert_contains "a cut on a newline is named as truncation" "$(cat "$(OUT_FILE)")" "probe-truncated: monero at $SYNC_DIAG_RAW_BYTES bytes"

fresh hugeutf8
LC_ALL=C.UTF-8 MONERO_MODE=hugeutf8 capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "multibyte output is bounded by bytes, not characters" "$(grep -c 'probe-error' "$(OUT_FILE)")" 0
assert_contains "multibyte truncation is named" "$(cat "$(OUT_FILE)")" "probe-truncated: monero at $SYNC_DIAG_RAW_BYTES bytes"

fresh noinfo
MONERO_MODE=noinfo capture_sync_timeout_diagnostics subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "an unusable info answer leaves the peers-ahead count unknown" "$text" "count=1 ahead_of_local=n/a max_peer_height=3000183"

fresh redaction
orig_collect="$(declare -f sync_diag_collect)"
sync_diag_collect() {
    echo "leak MONERO_NODE_PASSWORD=$SECRET_PW"
    echo "leak peer $SECRET_PEER onion $SECRET_ONION"
    echo "kept-line"
}
capture_sync_timeout_diagnostics subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
eval "$orig_collect"
assert_contains "the redaction filter runs over the retained text" "$text" "kept-line"
for secret in "$SECRET_PW" "$SECRET_PEER" "$SECRET_ONION"; do
    assert_eq "filter removes a secret the collector let through: ${secret:0:8}…" "$(grep -c -F -- "$secret" "$(OUT_FILE)")" 0
done

fresh single
TOR_MODE=single capture_sync_timeout_diagnostics subnet 2>/dev/null
text="$(cat "$(OUT_FILE)")"
assert_contains "a lone circuit in the single-line reply is counted" "$text" "LAUNCHED=1 pending=1 total=1"
assert_contains "a lone stream in the single-line reply is counted" "$text" "tor.streams: NEW=1 total=1"

fresh nodir
OUT_DIR=""
capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "a missing output directory does not fail the caller" "$?" 0

fresh unwritable
OUT_DIR=/proc/definitely/not/writable
capture_sync_timeout_diagnostics subnet 2>/dev/null
assert_eq "an unwritable output directory does not fail the caller" "$?" 0

echo "selftest-sync-timeout-diagnostics: $IT_PASS passed, $IT_FAIL failed"
[ "$IT_FAIL" -eq 0 ]
