# Resolve a worker name to its dial target (host + control_port + token) from the HOST's OWN
# config.json — never the caller's intent (#122 SSRF). Shared by control_worker_apply and
# control_worker_upgrade, which had drifted this whole resolution+validation block out of sync
# line-for-line: the worker-name charset pin, the three WORKER_LIST_JQ lookups, and the
# host/port/token guards. On success sets RESOLVED_HOST/RESOLVED_CPORT/RESOLVED_TOKEN and returns
# 0. On failure sets RESOLVE_WORKER_ERR to the operator-facing rejection message (leaving the
# RESOLVED_* vars empty) and returns 1 — the caller writes its own rejected result/audit line with
# that message, since worker-apply and worker-upgrade audit under different action names.
resolve_worker_target() { # <worker-name> <verb-for-the-host-missing-message, e.g. "edit"/"upgrade">
    local worker="$1" verb="$2"
    RESOLVED_HOST="" RESOLVED_CPORT="" RESOLVED_TOKEN="" RESOLVE_WORKER_ERR=""
    # The worker name is a config.json lookup key AND (in name-auth) a bearer; pin its charset.
    # LC_ALL=C so [!-~] is the printable-ASCII BYTE range: under a UTF-8 locale GNU grep reads the
    # range by collation order and rejects ordinary names like "rig1" (caught by the release gate on a
    # UTF-8 box; CI runs under C and missed it). jq's test() above is codepoint-based and unaffected.
    if ! printf '%s' "$worker" | LC_ALL=C grep -qE '^[!-~]{1,128}$'; then
        RESOLVE_WORKER_ERR="malformed or missing 'worker' name in the request."
        return 1
    fi
    # Resolve the rig's ADDRESS + BEARER from the HOST's config.json — never the intent. A rig with no
    # host or no token cannot be a target (fail closed): the rig's control path is bearer-mandatory and
    # we only ever dial an operator-set host.
    local host cport token
    host=$(jq -r --arg n "$worker" "$WORKER_LIST_JQ"'worker_list[] | select(.name == $n) | .host // ""' "$CONFIG_FILE" 2>/dev/null | head -1)
    cport=$(jq -r --arg n "$worker" "$WORKER_LIST_JQ"'worker_list[] | select(.name == $n) | .control_port // 8082' "$CONFIG_FILE" 2>/dev/null | head -1)
    token=$(jq -r --arg n "$worker" "$WORKER_LIST_JQ"'worker_list[] | select(.name == $n) | .token // ""' "$CONFIG_FILE" 2>/dev/null | head -1)
    if [ -z "$host" ]; then
        RESOLVE_WORKER_ERR="worker '$worker' has no configured host in workers.list[] — set host + control_port + token to $verb it."
        return 1
    fi
    # host charset guard (#122): no port/path/userinfo can be smuggled into the URL below.
    if ! printf '%s' "$host" | grep -qE '^[A-Za-z0-9._-]{1,253}$'; then
        RESOLVE_WORKER_ERR="worker '$worker' has an invalid host."
        return 1
    fi
    if ! is_valid_port "$cport"; then
        RESOLVE_WORKER_ERR="worker '$worker' has an invalid control_port."
        return 1
    fi
    if [ -z "$token" ]; then
        RESOLVE_WORKER_ERR="worker '$worker' has no token in workers.list[] — the rig's control API is bearer-mandatory."
        return 1
    fi
    # Re-resolve at the point of use. A target that became local after its descriptor was approved
    # must not receive a root-runner request or the masked bearer.
    if _control_host_is_internal "$host"; then
        RESOLVE_WORKER_ERR="worker '$worker' resolves inside this host's own network — its control address must be a distinct rig."
        return 1
    fi
    RESOLVED_HOST="$host" RESOLVED_CPORT="$cport" RESOLVED_TOKEN="$token"
    return 0
}

duplicate_identity_refusal() {
    [ "$(jq -r '.duplicate_identity // false' "$1")" = "true" ] || return 1
    DUPLICATE_IDENTITY_ERR="worker '$2' shares its rig id with another machine (a cloned stick). Control and update are blocked for it until you re-key one copy: give that copy its own worker name, rig id and access token, then adopt it under the new name. Nothing was sent to the rig."
}

# Worker config apply (#185): POST an operator's writable-key change to a RigForge rig's control API
# and record the outcome for the dashboard's config history. The intent carries ONLY the worker NAME
# and the CHANGES — never a host, port, or token: the runner resolves the rig's real address + bearer
# from the HOST's own config.json (workers.list[], #506), so a
# tampered intent can at most target another ALREADY-configured rig, never an arbitrary host (#122
# SSRF), and the rig's access token —
# masked out of the container (#440) — never leaves the host. Changes are re-validated against the
# same writable allowlist the rig enforces (defence in depth). Every result/audit line the container
# reads back carries the change_id + status only, never the token.
control_worker_apply() { # <claimed-file> <id> <actor> <control-dir>
    local file="$1" id="$2" actor="$3" cdir="$4"
    local results="$cdir/results" auditf="$cdir/audit/control.log"
    control_audit "$auditf" "$id" "$actor" "worker-apply" "started"
    _wa_reject() { # <reason> — refused before dialing the rig; nothing changed
        control_write_result "$results" "$id" "$(jq -n --arg e "$1" '{status:"rejected",error:$e,ts:(now|floor)}')"
        control_audit "$auditf" "$id" "$actor" "worker-apply" "rejected"
    }
    _wa_fail() { # <reason> — the dial started and did not complete
        control_write_result "$results" "$id" "$(jq -n --arg e "$1" '{status:"failed",error:$e,ts:(now|floor)}')"
        control_audit "$auditf" "$id" "$actor" "worker-apply" "failed"
    }
    local worker changes
    worker=$(jq -r '.worker // ""' "$file")
    # Resolve the rig's dial target FIRST (worker-name charset + host/port/token) — the same
    # fail-closed gate worker-upgrade uses, so the two verbs can't drift out of sync on it.
    if ! resolve_worker_target "$worker" "edit"; then
        _wa_reject "$RESOLVE_WORKER_ERR"
        return 0
    fi
    if duplicate_identity_refusal "$file" "$worker"; then
        _wa_reject "$DUPLICATE_IDENTITY_ERR"
        return 0
    fi
    # Changes must be a non-empty object whose keys are ALL writable via the rig's control path (the
    # rig re-validates; this is the host-side gate — mirrors rigforge WRITABLE, #185/#236).
    changes=$(jq -c '.changes // {}' "$file")
    local badkeys
    badkeys=$(printf '%s' "$changes" | jq -r '
        (["pools","DONATION","autotune","watchdog","watchdog_interval_min","max_temp_c"]) as $ok
        | if (type) != "object" or (length) == 0 then "__empty__"
          else [keys[] | select(. as $k | $ok | index($k) | not)] | join(",") end' 2>/dev/null)
    if [ "$badkeys" = "__empty__" ]; then
        _wa_reject "'changes' must be a non-empty object of writable config keys."
        return 0
    fi
    if [ -n "$badkeys" ]; then
        _wa_reject "keys not writable via the control path: $badkeys"
        return 0
    fi
    local host="$RESOLVED_HOST" cport="$RESOLVED_CPORT" token="$RESOLVED_TOKEN"
    # Per-drain dial budget (hardening): worker-apply is the only control action that blocks the
    # single-threaded root runner on a network round-trip (a dial + a status poll, tens of seconds).
    # Cap how many actually dial per drain so a compromised container can't queue a flood of valid
    # worker-applies and starve legitimate commit/restart/upgrade intents. The counter lives in the
    # runner's shell (control_run_pending seeds it), so it persists across the drain loop. Over-budget
    # intents are rejected with a retry hint — the operator just re-applies; a real fleet edit is a
    # handful of rigs, never dozens at once.
    if [ "${CONTROL_WA_BUDGET:-0}" -le 0 ]; then
        _wa_reject "too many worker config changes in one cycle — retry in a moment."
        return 0
    fi
    CONTROL_WA_BUDGET=$((CONTROL_WA_BUDGET - 1))
    control_write_result "$results" "$id" "$(jq -n --arg w "$worker" '{status:"running",worker:$w,ts:(now|floor)}')"
    # POST the change to the rig's control API. Direct LAN dial (like the read path) — NOT Tor: the rig
    # is an operator-set host on the mining LAN, not clearnet. The token rides one header, never the
    # URL, process argv, the result, or the audit log.
    local url="http://$host:$cport/apply" bodyf="$cdir/staged/.$id.body" code curl_pin
    if ! curl_pin=$(_control_worker_curl_pin "$host" "$cport"); then
        _wa_reject "worker '$worker' no longer resolves to a distinct rig address — nothing was dialed."
        return 0
    fi
    if ! code=$(printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$token" | jq -Rs .)" |
        curl -sS -o "$bodyf" -w '%{http_code}' --max-time 15 --max-filesize "$CURL_CAP_SMALL" \
            --resolve "$curl_pin" --config - -H "Content-Type: application/json" --data "$changes" "$url" 2>/dev/null); then
        rm -f "$bodyf"
        _wa_fail "could not reach worker '$worker' control API at $host:$cport — nothing was applied."
        return 0
    fi
    if [ "$code" != "202" ]; then
        local rig_err
        # The rig's error string is attacker-influenceable (a compromised rig or a LAN MITM); cap it
        # before it lands in a result the container reads and the dashboard renders.
        rig_err=$(jq -r '.error // ""' "$bodyf" 2>/dev/null | head -c 500)
        rm -f "$bodyf"
        _wa_reject "worker '$worker' refused the change (HTTP $code): ${rig_err:-no detail}."
        return 0
    fi
    local change_id
    if ! change_id=$(jq -ser 'select(length == 1) | .[0].change_id | strings | select(length == 16 and test("^[0-9a-f]{16}$"))' "$bodyf" 2>/dev/null); then
        rm -f "$bodyf"
        _wa_fail "worker '$worker' returned a malformed change ID; outcome unknown."
        return 0
    fi
    rm -f "$bodyf"
    # Poll the rig's /status for THIS change_id's terminal outcome. The rig stages → validates →
    # applies → liveness-checks → rolls back if the miner doesn't return live, seconds later. The 20s
    # deadline (plus the 15s dial above) stays under the dashboard's CONTROL_WAIT_S POST wait, so the
    # dashboard always catches a terminal-ish result and records it in the config history. Terminals
    # are applied / rejected / rolled_back / failed — failed is the rig unable to restore its own
    # rollback backup (present since the v1.11.2 fleet floor), a real fault the result must carry
    # with its reason, never a deadline-burned "accepted".
    local sbody scode status reason ckeys deadline=$((SECONDS + 20))
    while [ "$SECONDS" -lt "$deadline" ]; do
        sleep 2
        sbody="$cdir/staged/.$id.status"
        if ! curl_pin=$(_control_worker_curl_pin "$host" "$cport"); then
            _wa_fail "worker '$worker' changed to a local address while its change was pending — status was not fetched."
            return 0
        fi
        if ! scode=$(printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$token" | jq -Rs .)" |
            curl -sS -o "$sbody" -w '%{http_code}' --max-time 10 --max-filesize "$CURL_CAP_SMALL" \
                --resolve "$curl_pin" --config - "http://$host:$cport/status" 2>/dev/null); then
            rm -f "$sbody"
            continue
        fi
        [ "$scode" = "200" ] || {
            rm -f "$sbody"
            continue
        }
        # Only trust a status whose change_id matches ours (a concurrent change could be newer).
        if [ "$(jq -r '.change_id // ""' "$sbody" 2>/dev/null)" != "$change_id" ]; then
            rm -f "$sbody"
            continue
        fi
        status=$(jq -r '.status // ""' "$sbody")
        case "$status" in
        applied | rejected | rolled_back | failed)
            # reason is rig-supplied (attacker-influenceable); cap it before it is stored/rendered.
            if ! reason=$(jq -r '(.reason // "") | tostring | .[:500]' "$sbody") ||
                ! ckeys=$(jq -c '.changed_keys // []' "$sbody"); then
                rm -f "$sbody"
                continue
            fi
            rm -f "$sbody"
            control_write_result "$results" "$id" "$(jq -n --arg s "$status" --arg c "$change_id" --arg w "$worker" --argjson k "$ckeys" --arg r "$reason" \
                '{status:$s,change_id:$c,worker:$w,changed_keys:$k,reason:(if $r=="" then null else $r end),ts:(now|floor)}')"
            control_audit "$auditf" "$id" "$actor" "worker-apply" "$status"
            return 0
            ;;
        esac
        rm -f "$sbody"
    done
    # Accepted but no terminal status in time — the change is staged on the rig and will apply; the
    # container can keep polling the rig via the next read. Record accepted-but-pending, not a failure.
    control_write_result "$results" "$id" "$(jq -n --arg c "$change_id" --arg w "$worker" \
        '{status:"accepted",change_id:$c,worker:$w,note:"queued on the rig; outcome not yet observed",ts:(now|floor)}')"
    control_audit "$auditf" "$id" "$actor" "worker-apply" "accepted"
}

control_worker_upgrade() {
    local file="$1" id="$2" actor="$3" cdir="$4"
    local results="$cdir/results" auditf="$cdir/audit/control.log"
    control_audit "$auditf" "$id" "$actor" "worker-upgrade" "started"
    _wu_reject() {
        control_write_result "$results" "$id" "$(jq -n --arg e "$1" '{status:"rejected",error:$e,ts:(now|floor)}')"
        control_audit "$auditf" "$id" "$actor" "worker-upgrade" "rejected"
    }
    _wu_fail() {
        control_write_result "$results" "$id" "$(jq -n --arg e "$1" '{status:"failed",error:$e,ts:(now|floor)}')"
        control_audit "$auditf" "$id" "$actor" "worker-upgrade" "failed"
    }
    _wu_absent() {
        control_write_result "$results" "$id" "$(jq -n --arg w "$worker" --arg v "$tag" --arg c "$1" '{status:"updater_absent",worker:$w,version:$v,error:("worker \($w) does not answer the update route (HTTP \($c)) — its updater is absent; re-flash the rig, or keep the current image with Keep-everything, and retry after the updater is back."),ts:(now|floor)}')"
        control_audit "$auditf" "$id" "$actor" "worker-upgrade" "updater_absent"
    }
    local worker proposed
    worker=$(jq -r '.worker // ""' "$file")
    if ! resolve_worker_target "$worker" "upgrade"; then
        _wu_reject "$RESOLVE_WORKER_ERR"
        return 0
    fi
    if duplicate_identity_refusal "$file" "$worker"; then
        _wu_reject "$DUPLICATE_IDENTITY_ERR"
        return 0
    fi
    local host="$RESOLVED_HOST" cport="$RESOLVED_CPORT" token="$RESOLVED_TOKEN"
    proposed=$(jq -r '.version // ""' "$file")
    if ! printf '%s' "$proposed" | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
        _wu_reject "malformed or missing 'version' in the upgrade request."
        return 0
    fi
    local ceiling="${PITHEAD_VERSION:-}"
    if [ -z "$ceiling" ]; then
        ceiling=$(tr -d ' \t\r\n' <VERSION 2>/dev/null || true)
    fi
    ceiling="${ceiling#v}"
    if ! printf '%s' "$ceiling" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
        _wu_reject "cannot determine the coordinator version (PITHEAD_VERSION/VERSION missing) — upgrade from the host."
        return 0
    fi
    if semver_newer "$proposed" "v$ceiling"; then
        _wu_reject "requested version $proposed is above the coordinator's own version v$ceiling — refused before dialing; the coordinator cannot support a target newer than itself."
        return 0
    fi
    if [ "${CONTROL_WU_BUDGET:-0}" -le 0 ]; then
        _wu_reject "another worker upgrade is already in this cycle — retry in a moment."
        return 0
    fi
    CONTROL_WU_BUDGET=$((CONTROL_WU_BUDGET - 1))
    local tagf="$cdir/staged/.rigforge-latest-tag" stampf="$cdir/staged/.rigforge-latest-stamp" tag=""
    if [ -n "$(find "$tagf" -mmin -10 2>/dev/null)" ]; then
        tag=$(cat "$tagf" 2>/dev/null)
    fi
    if ! printf '%s' "$tag" | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
        if [ -n "$(find "$stampf" -mmin -10 2>/dev/null)" ]; then
            _wu_reject "a RigForge release lookup was attempted less than 10 minutes ago and no usable tag is cached — retry in a few minutes."
            return 0
        fi
        touch "$stampf"
        if ! gh_release_fetch p2pool-starter-stack/rigforge; then
            _wu_reject "$GH_RELEASE_HINT"
            return 0
        fi
        tag=$(printf '%s' "$GH_RELEASE_JSON" | jq -r '.tag_name // ""' 2>/dev/null)
        if ! printf '%s' "$tag" | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
            _wu_reject "the GitHub release API returned no usable RigForge release tag — nothing was changed."
            return 0
        fi
        printf '%s' "$tag" >"$tagf"
    fi
    if [ "$proposed" != "$tag" ]; then
        _wu_reject "requested version $proposed is not the latest published RigForge release ($tag) — reload the dashboard and retry."
        return 0
    fi
    if semver_newer "$tag" "v$ceiling"; then
        _wu_reject "derived target $tag is above the coordinator's own version v$ceiling — refused before dialing; the coordinator cannot support a target newer than itself."
        return 0
    fi
    control_write_result "$results" "$id" "$(jq -n --arg w "$worker" --arg v "$tag" '{status:"running",worker:$w,version:$v,ts:(now|floor)}')"
    local url="http://$host:$cport/update" bodyf="$cdir/staged/.$id.body" code curl_pin
    if ! curl_pin=$(_control_worker_curl_pin "$host" "$cport"); then
        _wu_reject "worker '$worker' no longer resolves to a distinct rig address — nothing was dialed."
        return 0
    fi
    if ! code=$(printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$token" | jq -Rs .)" |
        curl -sS -o "$bodyf" -w '%{http_code}' --max-time 15 --max-filesize "$CURL_CAP_SMALL" \
            --resolve "$curl_pin" --config - -H "Content-Type: application/json" \
            --data "$(jq -n --arg v "$tag" --arg c "$ceiling" '{tag:$v,coordinator_version:$c}')" "$url" 2>/dev/null); then
        rm -f "$bodyf"
        _wu_fail "could not reach worker '$worker' control API at $host:$cport — nothing was changed."
        return 0
    fi
    case "$code" in
    404 | 403)
        rm -f "$bodyf"
        _wu_absent "$code"
        return 0
        ;;
    esac
    if [ "$code" != "202" ]; then
        local rig_err
        rig_err=$(jq -r '.error // ""' "$bodyf" 2>/dev/null | head -c 500)
        rm -f "$bodyf"
        _wu_reject "worker '$worker' refused the upgrade (HTTP $code): ${rig_err:-no detail}."
        return 0
    fi
    local change_id
    change_id=$(jq -r '.change_id // ""' "$bodyf" 2>/dev/null | head -c 64)
    rm -f "$bodyf"
    if [ -z "$change_id" ]; then
        _wu_fail "worker '$worker' accepted the update but returned no change ID; outcome unknown."
        return 0
    fi
    local sbody scode status reason deadline=$((SECONDS + ${CONTROL_WU_POLL_CAP:-90}))
    while [ "$SECONDS" -lt "$deadline" ]; do
        sleep 5
        sbody="$cdir/staged/.$id.status"
        if ! curl_pin=$(_control_worker_curl_pin "$host" "$cport"); then
            _wu_fail "worker '$worker' changed to a local address while its upgrade was pending — status was not fetched."
            return 0
        fi
        if ! scode=$(printf 'header = %s\n' "$(printf 'Authorization: Bearer %s' "$token" | jq -Rs .)" |
            curl -sS -o "$sbody" -w '%{http_code}' --max-time 10 --max-filesize "$CURL_CAP_SMALL" \
                --resolve "$curl_pin" --config - "http://$host:$cport/update/status" 2>/dev/null); then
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
        applied | noop | throttled | rolled_back | failed | rejected)
            if ! reason=$(jq -r '(.reason // "") | tostring | .[:500]' "$sbody"); then
                rm -f "$sbody"
                continue
            fi
            rm -f "$sbody"
            if [ "$status" = "failed" ] && printf '%s' "$reason" | grep -qiE '^throttled'; then
                status="throttled"
            fi
            control_write_result "$results" "$id" "$(jq -n --arg s "$status" --arg c "$change_id" --arg w "$worker" --arg v "$tag" --arg r "$reason" \
                '{status:$s,change_id:$c,worker:$w,version:$v,reason:(if $r=="" then null else $r end),ts:(now|floor)}')"
            control_audit "$auditf" "$id" "$actor" "worker-upgrade" "$status"
            return 0
            ;;
        esac
        rm -f "$sbody"
    done
    control_write_result "$results" "$id" "$(jq -n --arg c "$change_id" --arg w "$worker" --arg v "$tag" \
        '{status:"accepted",change_id:$c,worker:$w,version:$v,note:"upgrade still running on the rig — check the rig if the badge has not cleared in a while",ts:(now|floor)}')"
    control_audit "$auditf" "$id" "$actor" "worker-upgrade" "accepted"
}
