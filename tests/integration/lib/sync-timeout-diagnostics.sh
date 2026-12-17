# shellcheck shell=bash

SYNC_DIAG_MAX_BYTES=16384
SYNC_DIAG_RAW_BYTES=262144

sync_diag_section() {
    awk -v s="##$1" '/^##/ { on = ($0 == s); next } on' <<<"$2"
}

sync_diag_monero_cmd() {
    local snippet
    snippet='c() { printf "user = %s\n" "$(printf "%s:%s" "${MONERO_NODE_USERNAME:-}" "${MONERO_NODE_PASSWORD:-}" | jq -Rs .)" | curl -sS --max-time 5 --max-filesize 1048576 --digest --config - "$@"; }
echo "##info"; c http://127.0.0.1:18085/get_info; echo
echo "##connections"; c -H "Content-Type: application/json" -d "{\"jsonrpc\":\"2.0\",\"id\":\"0\",\"method\":\"get_connections\"}" http://127.0.0.1:18085/json_rpc; echo
echo "##published"; c http://127.0.0.1:18081/get_info; echo'
    printf 'timeout 25 docker exec monerod sh -c %s' "$(quote_arg "$snippet")"
}

sync_diag_tor_cmd() {
    local snippet
    snippet='cookie=$(xxd -p -c 256 /var/lib/tor/control_auth_cookie 2>/dev/null) || exit 3
echo "##control"
printf "AUTHENTICATE %s\r\nGETINFO status/circuit-established\r\nGETINFO status/bootstrap-phase\r\nGETINFO circuit-status\r\nGETINFO stream-status\r\nQUIT\r\n" "$cookie" | nc -w 3 127.0.0.1 9051
echo "##state"
grep -E "^(CircuitBuildAbandonedCount|TotalBuildTimes) " /var/lib/tor/state
echo "bins $(grep -c "^CircuitBuildTimeBin " /var/lib/tor/state)"'
    printf 'timeout 25 docker exec tor sh -c %s' "$(quote_arg "$snippet")"
}

sync_diag_info_line() {
    jq -r '
        def n: if type == "number" then tostring else "n/a" end;
        def b: if type == "boolean" then tostring else "n/a" end;
        def s: if type == "string" then gsub("[^A-Za-z0-9_ -]"; "") | .[0:24] else "n/a" end;
        "status=\(.status | s) height=\(.height | n) target_height=\(.target_height | n) synchronized=\(.synchronized | b) busy_syncing=\(.busy_syncing | b) restricted=\(.restricted | b)"
        + (if .restricted == false then
            " peer_counts=real outgoing=\(.outgoing_connections_count | n) incoming=\(.incoming_connections_count | n) white=\(.white_peerlist_size | n) grey=\(.grey_peerlist_size | n)"
          else " peer_counts=not-a-reading(restricted-or-unknown)" end)' 2>/dev/null <<<"$1" || echo "unparsable"
}

sync_diag_monero_summary() {
    local raw="$1" info conns pub height
    info="$(sync_diag_section info "$raw")"
    conns="$(sync_diag_section connections "$raw")"
    pub="$(sync_diag_section published "$raw")"
    if [ -n "$info" ] && jq -e 'type == "object"' >/dev/null 2>&1 <<<"$info"; then
        echo "monero.unrestricted-info: $(sync_diag_info_line "$info")"
        height="$(jq -r '.height | if type == "number" then floor else "" end' <<<"$info" 2>/dev/null)"
    else
        echo "monero.unrestricted-info: unavailable (no usable body from the loopback admin RPC)"
        height=""
    fi
    if [ -n "$conns" ] && jq -e '(.result.connections | type) == "array"' >/dev/null 2>&1 <<<"$conns"; then
        echo "monero.connections: $(jq -r --arg h "$height" '
            .result.connections as $c
            | "count=\($c | length) ahead_of_local=\(if $h == "" then "n/a" else ($h | tonumber) as $l | [$c[] | select((.height | type) == "number" and .height > $l)] | length end)"
              + " max_peer_height=\([$c[] | .height | numbers] | max // "n/a")"
              + " incoming=\([$c[] | select(.incoming == true)] | length)"
              + " download_total=\([$c[] | .current_download | numbers] | add // 0)"
              + " upload_total=\([$c[] | .current_upload | numbers] | add // 0)"' <<<"$conns" 2>/dev/null || echo unparsable)"
    else
        echo "monero.connections: unavailable (no usable get_connections answer)"
    fi
    if [ -n "$pub" ] && jq -e 'type == "object"' >/dev/null 2>&1 <<<"$pub"; then
        echo "monero.published-info: $(sync_diag_info_line "$pub")"
    else
        echo "monero.published-info: unavailable (no usable body from the published RPC)"
    fi
}

sync_diag_tor_summary() {
    local raw="$1" control state bootstrap
    control="$(sync_diag_section control "$raw" | tr -d '\r')"
    state="$(sync_diag_section state "$raw" | tr -d '\r')"
    if [ "$(grep -c '^250 OK$' <<<"$control")" -lt 1 ]; then
        echo "tor.control: unavailable (control connection or authentication failed)"
    else
        echo "tor.circuit-established: $(sed -n 's/^250-status\/circuit-established=\([01]\)$/\1/p' <<<"$control" | head -n 1)"
        bootstrap="$(sed -n 's/^250-status\/bootstrap-phase=.*PROGRESS=\([0-9]*\) TAG=\([a-z_]*\).*/progress=\1 tag=\2/p' <<<"$control" | head -n 1)"
        echo "tor.bootstrap: ${bootstrap:-n/a}"
        echo "tor.circuits: $(awk '
            /^250[-+]circuit-status=/ {
                plus = ($0 ~ /^250\+/)
                sub(/^250[-+]circuit-status=/, "")
                if (NF >= 2 && $2 ~ /^[A-Z]+$/) { c[$2]++; t++ }
                on = plus
                next
            }
            on && /^\.$/ { on = 0 }
            on && $2 ~ /^[A-Z]+$/ { c[$2]++; t++ }
            END { for (k in c) printf "%s=%d\n", k, c[k]; printf "total=%d\npending=%d\n", t, c["LAUNCHED"] + c["EXTENDED"] }' <<<"$control" | sort | tr '\n' ' ')"
        echo "tor.streams: $(awk '
            /^250[-+]stream-status=/ {
                plus = ($0 ~ /^250\+/)
                sub(/^250[-+]stream-status=/, "")
                if (NF >= 2 && $2 ~ /^[A-Z]+$/) { c[$2]++; t++ }
                on = plus
                next
            }
            on && /^\.$/ { on = 0 }
            on && $2 ~ /^[A-Z]+$/ { c[$2]++; t++ }
            END { for (k in c) printf "%s=%d\n", k, c[k]; printf "total=%d\n", t }' <<<"$control" | sort | tr '\n' ' ')"
    fi
    echo "tor.circuit-build-history: $(awk '
        $1 == "CircuitBuildAbandonedCount" && $2 ~ /^[0-9]+$/ { printf "CircuitBuildAbandonedCount=%s ", $2 }
        $1 == "TotalBuildTimes" && $2 ~ /^[0-9]+$/ { printf "TotalBuildTimes=%s ", $2 }
        $1 == "bins" && $2 ~ /^[0-9]+$/ { printf "CircuitBuildTimeBin_lines=%s", $2 }' <<<"$state")"
}

sync_diag_probe() {
    local out rc=0 LC_ALL=C
    out="$(
        rx "$2" 2>/dev/null | head -c "$((SYNC_DIAG_RAW_BYTES + 1))"
        rc="${PIPESTATUS[0]}"
        printf .
        exit "$rc"
    )" || rc=$?
    out="${out%.}"
    if [ "${#out}" -gt "$SYNC_DIAG_RAW_BYTES" ]; then
        out="${out:0:SYNC_DIAG_RAW_BYTES}"
        echo "probe-truncated: $1 at $SYNC_DIAG_RAW_BYTES bytes (producer exited $rc after the cut)" >&2
        rc=0
    fi
    [ "$rc" -eq 0 ] || echo "probe-error: $1 exited $rc" >&2
    printf '%s\n' "$out"
    return "$rc"
}

sync_diag_collect() {
    local label="$1" raw rc errs
    errs="$(mktemp 2>/dev/null)" || errs=/dev/null
    echo "sync-timeout diagnostics (read-only), trigger: $label"
    echo "collected-at: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    raw="$(sync_diag_probe monero "$(sync_diag_monero_cmd)" 2>"$errs")" || true
    sync_diag_monero_summary "$raw"
    raw="$(sync_diag_probe tor "$(sync_diag_tor_cmd)" 2>>"$errs")" || true
    sync_diag_tor_summary "$raw"
    echo "collected-end: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    [ "$errs" = /dev/null ] || {
        sort -u "$errs"
        rm -f "$errs"
    }
    return 0
}

capture_sync_timeout_diagnostics() {
    local key="${1//[^A-Za-z0-9_-]/_}"
    case " ${SYNC_TIMEOUT_DIAG_DONE:-} " in *" $key "*) return 0 ;; esac
    SYNC_TIMEOUT_DIAG_DONE="${SYNC_TIMEOUT_DIAG_DONE:-} $key"
    local file="${OUT_DIR:-}/sync-timeout-diagnostics-$key.txt"
    if [ -n "${OUT_DIR:-}" ] && mkdir -p "$OUT_DIR" 2>/dev/null; then
        (
            set +e +u
            sync_diag_collect "$1" | redact | head -c "$SYNC_DIAG_MAX_BYTES"
        ) >"$file" 2>/dev/null || true
        it_warn "sync-timeout diagnostics retained in $file"
    else
        it_warn "sync-timeout diagnostics could not be retained (no output directory)"
    fi
    return 0
}
