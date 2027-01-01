_wr_dial() {
    local host="$1" port="$2" path="$3" token="$4" bodyf="$5" pin code
    shift 5
    rm -f "$bodyf"
    pin=$(_control_worker_curl_pin "$host" "$port") || {
        printf '000'
        return 0
    }
    code=$(printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$token" | jq -Rs .)" |
        curl -sS -o "$bodyf" -w '%{http_code}' --max-time 10 --max-filesize "$CURL_CAP_SMALL" \
            --resolve "$pin" --config - "$@" "http://$host:$port$path" 2>/dev/null) || code=000
    printf '%s' "$code"
}

_wr_rig_state() {
    case "$1" in
    200)
        jq -e 'type == "object"' "$2" >/dev/null 2>&1 || return 2
        jq -e "$3" "$2" >/dev/null 2>&1 && return 0
        ;;
    404 | 503 | 401 | 403) ;;
    000) return 3 ;;
    *) return 2 ;;
    esac
    return 1
}

_wr_in_flight() {
    local results="$1" worker="$2" host="$3" cport="$4" token="$5" bodyf="$6" code f change_id state unread=1 path
    for path in /update/status /status; do
        code=$(_wr_dial "$host" "$cport" "$path" "$token" "$bodyf")
        state=0
        _wr_rig_state "$code" "$bodyf" '(.status == "started" and .verb != "restart" and (.age_seconds // 0) < 10800) or .update.state == "pending"' || state=$?
        case "$state" in
        0) return 0 ;;
        2) return 2 ;;
        3) unread=3 ;;
        esac
    done
    while IFS= read -r f; do
        jq -e --arg w "$worker" '.worker == $w and .status == "accepted" and .version != null' "$f" >/dev/null 2>&1 || continue
        change_id=$(jq -r '.change_id // ""' "$f" 2>/dev/null)
        [[ "$change_id" =~ ^[0-9a-f]{16}$ ]] || return 0
        code=$(_wr_dial "$host" "$cport" "/status?change_id=$change_id" "$token" "$bodyf")
        [ "$code" = 200 ] && jq -e --arg c "$change_id" '.change_id == $c and (.status | IN("applied", "noop", "throttled", "rolled_back", "failed", "rejected", "superseded"))' "$bodyf" >/dev/null 2>&1 && continue
        return 0
    done < <(find "$results" -maxdepth 1 -type f -name '*.json' -mmin -30 2>/dev/null)
    return "$unread"
}

_wr_release() {
    local host="$1" cport="$2" rport="$3" token="$4" bodyf="$5" code baseline change_id
    baseline=$(_wr_dial "$host" "$rport" /1/summary "$token" "$bodyf")
    code=$(_wr_dial "$host" "$cport" /release "$token" "$bodyf" -X POST --data "")
    case "$code" in
    202) ;;
    404) printf 'unsupported' && return 0 ;;
    401 | 403) printf 'refused' && return 0 ;;
    000) printf 'unreachable' && return 0 ;;
    *) printf 'failed' && return 0 ;;
    esac
    change_id=$(jq -r '.change_id // ""' "$bodyf" 2>/dev/null)
    [[ "$change_id" =~ ^[0-9a-f]{16}$ ]] || {
        printf 'unconfirmed'
        return 0
    }
    local deadline=$((SECONDS + ${CONTROL_WR_POLL_CAP:-45}))
    while [ "$SECONDS" -lt "$deadline" ]; do
        sleep 2
        code=$(_wr_dial "$host" "$cport" "/status?change_id=$change_id" "$token" "$bodyf")
        if [ "$code" = 200 ] && [ "$(jq -r '.change_id // ""' "$bodyf" 2>/dev/null)" = "$change_id" ]; then
            case "$(jq -r '.status // ""' "$bodyf" 2>/dev/null)" in
            failed | rejected) printf 'failed' && return 0 ;;
            applied) printf 'released' && return 0 ;;
            esac
        fi
        if [ "$baseline" = 200 ] && [ "$(_wr_dial "$host" "$rport" /1/summary "$token" "$bodyf")" = 401 ]; then
            printf 'released'
            return 0
        fi
    done
    printf 'unconfirmed'
}

_wr_forget() {
    local entry="$1" cdir="$2" tmp owner
    jq -e --slurpfile e <(printf '%s' "$entry") "$WORKER_LIST_JQ"'any(worker_list[]; . == $e[0])' "$CONFIG_FILE" >/dev/null 2>&1 || return 1
    owner=$(stat -c '%u:%g' "$CONFIG_FILE" 2>/dev/null || stat -f '%u:%g' "$CONFIG_FILE" 2>/dev/null) || owner=""
    tmp=$(mktemp "${CONFIG_FILE}.remove.XXXXXXXXXX") || return 1
    if ! { jq --slurpfile e <(printf '%s' "$entry") 'del(.workers.list[] | select(. == $e[0]))' "$CONFIG_FILE" >"$tmp" &&
        chmod 600 "$tmp" && { [ -z "$owner" ] || chown "$owner" "$tmp"; } && mv -- "$tmp" "$CONFIG_FILE"; }; then
        rm -f -- "$tmp"
        return 1
    fi
    (render_masked_config "$cdir") >/dev/null 2>&1 || true
}

_wr_reject() {
    control_write_result "$1" "$3" "$(jq -n --arg e "$5" '{status:"rejected",error:$e,ts:(now|floor)}')"
    control_audit "$2" "$3" "$4" "worker-remove" "rejected" "$6"
}

_wr_locked() (
    local file="$1" id="$2" actor="$3" cdir="$4" worker="$5"
    local results="$cdir/results" auditf="$cdir/audit/control.log"
    local bodyf="$cdir/staged/.$id.body" entry release="not-attempted" rc=0
    mutation_lock_acquire apply >/dev/null 2>&1
    trap mutation_lock_release EXIT
    entry=$(jq -c --arg n "$worker" "$WORKER_LIST_JQ"'[worker_list[] | select(.name == $n)] | if length == 1 then .[0] else empty end' "$CONFIG_FILE" 2>/dev/null)
    if [ -z "$entry" ]; then
        _wr_reject "$results" "$auditf" "$id" "$actor" "worker '$worker' needs exactly one record in workers.list[] to be removed. Nothing was changed." "${worker:0:128}"
        return 0
    fi
    resolve_worker_target "$worker" "remove" || true
    local host="$RESOLVED_HOST" cport="$RESOLVED_CPORT" token="$RESOLVED_TOKEN" rport
    _wr_in_flight "$results" "$worker" "$host" "$cport" "$token" "$bodyf" || rc=$?
    case "$rc" in
    0)
        rm -f "$bodyf"
        _wr_reject "$results" "$auditf" "$id" "$actor" "an update is in flight on worker '$worker' — remove it after the update has finished. Nothing was changed." "${worker:0:128}"
        return 0
        ;;
    2)
        rm -f "$bodyf"
        _wr_reject "$results" "$auditf" "$id" "$actor" "worker '$worker' did not report its update state — retry in a minute. Nothing was changed." "${worker:0:128}"
        return 0
        ;;
    3)
        if [ -n "$host" ] || { [ -n "$RESOLVE_WORKER_DIALABLE_HOST" ] && [ -z "$(_resolve_host_ips "$RESOLVE_WORKER_DIALABLE_HOST")" ]; }; then
            release="unreachable"
        fi
        ;;
    *)
        rport=$(jq -r --slurpfile e <(printf '%s' "$entry") '(.workers.api_port // 8080) as $p | $e[0].port // $p' "$CONFIG_FILE" 2>/dev/null)
        is_valid_port "$rport" || rport=8080
        release=$(_wr_release "$host" "$cport" "$rport" "$token" "$bodyf")
        ;;
    esac
    rm -f "$bodyf"
    if [ "$release" = released ] && [ "$(jq -r '.duplicate_identity // false' "$file")" = "true" ]; then
        release="released-one-copy"
    fi
    control_audit "$auditf" "$id" "$actor" "remove-log-pull" "not-available" "${worker:0:128}"
    control_audit "$auditf" "$id" "$actor" "remove-release" "$release" "${worker:0:128}"
    if ! _wr_forget "$entry" "$cdir"; then
        control_audit "$auditf" "$id" "$actor" "remove-forget" "failed" "${worker:0:128}"
        control_audit "$auditf" "$id" "$actor" "worker-remove" "failed" "${worker:0:128}"
        control_write_result "$results" "$id" "$(jq -n --arg w "$worker" --arg r "$release" \
            '{status:"failed",worker:$w,release:$r,log_pull:"not available",error:"the record changed or could not be written, so it was kept",ts:(now|floor)}')"
        return 0
    fi
    control_audit "$auditf" "$id" "$actor" "remove-forget" "forgotten" "${worker:0:128}"
    local status="removed-not-revoked" revoked=false
    if [ "$release" = released ]; then
        status="removed" revoked=true
    fi
    control_write_result "$results" "$id" "$(jq -n --arg s "$status" --arg w "$worker" --arg r "$release" --argjson v "$revoked" \
        '{status:$s,worker:$w,release:$r,revoked:$v,log_pull:"not available",ts:(now|floor)}')"
    control_audit "$auditf" "$id" "$actor" "worker-remove" "$status" "${worker:0:128}"
)

control_worker_remove() {
    local file="$1" id="$2" actor="$3" cdir="$4"
    local results="$cdir/results" auditf="$cdir/audit/control.log" worker
    worker=$(jq -r '.worker // ""' "$file")
    control_audit "$auditf" "$id" "$actor" "worker-remove" "started" "${worker:0:128}"
    if ! jq -e --arg n "$worker" "$WORKER_LIST_JQ"'any(worker_list[]; .name == $n)' "$CONFIG_FILE" >/dev/null 2>&1; then
        _wr_reject "$results" "$auditf" "$id" "$actor" "worker '$worker' has no record in workers.list[] — there is nothing to remove." "${worker:0:128}"
        return 0
    fi
    if [ "${CONTROL_WA_BUDGET:-0}" -le 0 ]; then
        _wr_reject "$results" "$auditf" "$id" "$actor" "too many worker changes in one cycle — retry in a moment." "${worker:0:128}"
        return 0
    fi
    CONTROL_WA_BUDGET=$((CONTROL_WA_BUDGET - 1))
    control_write_result "$results" "$id" "$(jq -n --arg w "$worker" '{status:"running",worker:$w,ts:(now|floor)}')"
    if ! _wr_locked "$file" "$id" "$actor" "$cdir" "$worker"; then
        control_audit "$auditf" "$id" "$actor" "worker-remove" "failed" "${worker:0:128}"
        control_write_result "$results" "$id" "$(jq -n '{status:"failed",error:"the removal did not finish (another pithead operation may be running) — check the audit log and retry.",ts:(now|floor)}')"
    fi
}
