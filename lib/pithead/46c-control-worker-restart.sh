control_worker_restart() {
    local file="$1" id="$2" actor="$3" cdir="$4"
    local results="$cdir/results" auditf="$cdir/audit/control.log"
    control_audit "$auditf" "$id" "$actor" "worker-restart" "started"
    _wr_reject() {
        control_write_result "$results" "$id" "$(jq -n --arg e "$1" '{status:"rejected",error:$e,ts:(now|floor)}')"
        control_audit "$auditf" "$id" "$actor" "worker-restart" "rejected"
    }
    _wr_fail() {
        control_write_result "$results" "$id" "$(jq -n --arg e "$1" '{status:"failed",error:$e,ts:(now|floor)}')"
        control_audit "$auditf" "$id" "$actor" "worker-restart" "failed"
    }
    local worker
    worker=$(jq -r '.worker // ""' "$file")
    if duplicate_identity_refusal "$file" "$worker"; then
        _wr_reject "$DUPLICATE_IDENTITY_ERR"
        return 0
    fi
    if ! resolve_worker_target "$worker" "restart"; then
        _wr_reject "$RESOLVE_WORKER_ERR"
        return 0
    fi
    local host="$RESOLVED_HOST" cport="$RESOLVED_CPORT" token="$RESOLVED_TOKEN"
    if [ "${CONTROL_WR_BUDGET:-0}" -le 0 ]; then
        _wr_reject "another worker restart is already in this cycle — retry in a moment."
        return 0
    fi
    CONTROL_WR_BUDGET=$((CONTROL_WR_BUDGET - 1))
    control_write_result "$results" "$id" "$(jq -n --arg w "$worker" '{status:"running",worker:$w,ts:(now|floor)}')"
    local url="http://$host:$cport/restart" bodyf="$cdir/staged/.$id.body" code curl_pin
    if ! curl_pin=$(_control_worker_curl_pin "$host" "$cport"); then
        _wr_reject "worker '$worker' no longer resolves to a distinct rig address — nothing was dialed."
        return 0
    fi
    if ! code=$(printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$token" | jq -Rs .)" |
        curl -sS -X POST -o "$bodyf" -w '%{http_code}' --max-time 15 --max-filesize "$CURL_CAP_SMALL" \
            --resolve "$curl_pin" --config - "$url" 2>/dev/null); then
        rm -f "$bodyf"
        _wr_fail "could not reach worker '$worker' control API at $host:$cport — nothing was restarted."
        return 0
    fi
    if [ "$code" != "202" ]; then
        local rig_err
        rig_err=$(jq -r '.error // ""' "$bodyf" 2>/dev/null | head -c 500)
        rm -f "$bodyf"
        if [ "$code" = "429" ]; then
            control_write_result "$results" "$id" "$(jq -n --arg w "$worker" --arg r "$rig_err" \
                '{status:"throttled",worker:$w,reason:(if $r=="" then null else $r end),ts:(now|floor)}')"
            control_audit "$auditf" "$id" "$actor" "worker-restart" "throttled"
        elif [ "$code" = "404" ]; then
            _wr_reject "worker '$worker' does not offer a restart (HTTP 404) — its RigForge release predates the restart verb."
        else
            _wr_reject "worker '$worker' refused the restart (HTTP $code): ${rig_err:-no detail}."
        fi
        return 0
    fi
    local change_id
    if ! change_id=$(jq -ser 'select(length == 1) | .[0].change_id | strings | select(length == 16 and test("^[0-9a-f]{16}$"))' "$bodyf" 2>/dev/null); then
        rm -f "$bodyf"
        _wr_fail "worker '$worker' returned a malformed change ID; outcome unknown."
        return 0
    fi
    rm -f "$bodyf"
    local sbody scode status reason deadline=$((SECONDS + ${CONTROL_WR_POLL_CAP:-90}))
    while [ "$SECONDS" -lt "$deadline" ]; do
        sleep "${CONTROL_WR_POLL_SLEEP:-3}"
        sbody="$cdir/staged/.$id.status"
        if ! curl_pin=$(_control_worker_curl_pin "$host" "$cport"); then
            _wr_fail "worker '$worker' changed to a local address while its restart was pending — status was not fetched."
            return 0
        fi
        if ! scode=$(printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$token" | jq -Rs .)" |
            curl -sS -o "$sbody" -w '%{http_code}' --max-time 10 --max-filesize "$CURL_CAP_SMALL" \
                --resolve "$curl_pin" --config - "http://$host:$cport/status?change_id=$change_id" 2>/dev/null); then
            rm -f "$sbody"
            continue
        fi
        [ "$scode" = "200" ] || {
            rm -f "$sbody"
            continue
        }
        if [ "$(jq -r '.change_id // ""' "$sbody" 2>/dev/null)" != "$change_id" ]; then
            rm -f "$sbody"
            continue
        fi
        status=$(jq -r '.status // ""' "$sbody")
        case "$status" in
        applied | rejected | throttled | failed)
            if ! reason=$(jq -r '(.reason // "") | tostring | .[:500]' "$sbody"); then
                rm -f "$sbody"
                continue
            fi
            rm -f "$sbody"
            control_write_result "$results" "$id" "$(jq -n --arg s "$status" --arg c "$change_id" --arg w "$worker" --arg r "$reason" \
                '{status:$s,change_id:$c,worker:$w,reason:(if $r=="" then null else $r end),ts:(now|floor)}')"
            control_audit "$auditf" "$id" "$actor" "worker-restart" "$status"
            return 0
            ;;
        esac
        rm -f "$sbody"
    done
    control_write_result "$results" "$id" "$(jq -n --arg c "$change_id" --arg w "$worker" \
        '{status:"accepted",change_id:$c,worker:$w,note:"restart still running on the rig — check the rig if it does not report hashrate again soon",ts:(now|floor)}')"
    control_audit "$auditf" "$id" "$actor" "worker-restart" "accepted"
}
