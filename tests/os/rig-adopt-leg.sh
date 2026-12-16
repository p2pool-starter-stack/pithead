# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034

_rig_adopt_state() {
    local wanted="$1" state deadline=$(($(date +%s) + 120))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if state=$(_rig_share_state) && printf '%s' "$state" | jq -e --argjson wanted "$wanted" '
            [.workers[] | select(.name == "kvm-rig-share")] |
            length == 1 and .[0].adopted == $wanted and
            (if $wanted then .[0].api_ok == true else true end)' >/dev/null 2>&1; then
            return 0
        fi
        sleep 3
    done
    return 1
}

rig_adopt_fingerprint() {
    local cfg="$1" interval key digest out=""
    interval=$(printf '%s' "$cfg" | jq -er 'if has("watchdog_interval_min") then .watchdog_interval_min | select(type == "number" and . >= 1 and . <= 1440) else "unset" end') || return 1
    [ "$(printf '%s\n' "$interval" | wc -l)" -eq 1 ] || return 1
    for key in all url user pass; do
        digest=$(printf '%s' "$cfg" | jq -ceS --arg key "$key" '.pools | select(type == "array" and length > 0) | if $key == "all" then . else map(.[$key]) end') || return 1
        digest=$(printf '%s\n' "$digest" | sha256sum) || return 1
        out="$out ${digest%% *}"
    done
    printf '%s%s\n' "$interval" "$out"
}

_rig_adopt_snapshot() {
    local cfg ip="${rig_address:-$ip}"
    cfg=$(_ssh 'cat /data/rigforge/config.json') || return 1
    rig_adopt_fingerprint "$cfg"
}

_rig_adopt_changed_fields() {
    local -a want got
    local names=(pools pool user password) i out=""
    read -r -a want <<<"$1"
    read -r -a got <<<"$2"
    for i in 0 1 2 3; do
        [ "${want[$i]:-}" = "${got[$i]:-}" ] || out="$out ${names[$i]}"
    done
    printf '%s' "${out# }"
}

_rig_adopt_apply() {
    local value="$1" pools="$2" result snapshot deadline change_id status detail
    result=$(dashboard_control_request worker-apply "$(jq -nc --argjson value "$value" \
        '{worker:"kvm-rig-share",changes:{watchdog_interval_min:$value}}')" 240) || return 1
    printf '%s' "$result" | jq -e '.status | IN("accepted", "applied")' >/dev/null || return 1
    change_id=$(printf '%s' "$result" | jq -er '.change_id | strings | select(test("^[0-9a-f]{16}$"))') || return 1
    deadline=$(($(date +%s) + 90))
    status=unavailable
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if detail=$(dashboard_curl -fsSk -m 10 "https://$ip/api/worker?name=kvm-rig-share" 2>/dev/null); then
            status=$(printf '%s' "$detail" | jq -r --arg id "$change_id" \
                'first(.history[]? | select(.change_id == $id)) | .status // "unavailable"') || status=unavailable
        else
            status=unavailable
        fi
        case "$status" in
        applied | rejected | rolled_back | failed | noop | throttled) break ;;
        unavailable | pending | accepted | running | started) ;;
        *)
            status=unknown
            break
            ;;
        esac
        sleep 3
    done
    printf '  M12 worker result: change_id=%s status=%s\n' "$change_id" "$status" >&2
    [ "$status" = applied ] || return 1
    deadline=$(($(date +%s) + 60))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        snapshot=$(_rig_adopt_snapshot) || snapshot=""
        [ "$snapshot" = "$value $pools" ] && return 0
        sleep 3
    done
    if [ -n "$snapshot" ]; then
        read -r snapshot detail <<<"$snapshot"
        printf '  M12 rig config check: interval=%s changed rig fields: %s\n' "$snapshot" \
            "$(_rig_adopt_changed_fields "$pools" "$detail")" >&2
    fi
    return 1
}

_rig_adopt_round_trip() (
    trap '_rig_adopt_apply "$original" "$pools" && printf "restored\n" || { printf "restore-failed\n"; exit 1; }' EXIT
    trap 'exit 1' INT TERM
    _rig_adopt_apply "$probe" "$pools" || exit 1
    printf 'changed\n'
)

rig_adopt_leg() {
    local started result proposed rid baseline original pools probe flags trip_rc=0 changed=0 restored=0
    started=$(date +%s)
    local DASH_USER="$coord_user" DASH_PASS="$coord_pass"
    local rig_address="$ip"
    _rig_adopt_state false || {
        bad "M12: the coordinator does not show exactly one unadopted rig (#3069)"
        return 1
    }
    ok "M12: the coordinator shows the rig as not adopted (#3069)"
    baseline=$(_rig_adopt_snapshot) || {
        bad "M12: original watchdog interval and pools could not be recorded (#3069)"
        return 1
    }
    read -r original pools <<<"$baseline"
    {
        local ip="$coord_ip"
        provisioning_settled 900 && ! provisioning_setup_failed && _control_requests_drained && _ssh 'set -eu
cd /data/pithead
umask 077
staging=$(mktemp config.json.os3069.XXXXXX)
jq ".dashboard.control.enabled = true" config.json > "$staging"
mv "$staging" config.json
./pithead apply -y >/dev/null 2>&1' || {
            bad "M12: coordinator control channel could not be enabled (#3069)"
            return 1
        }
        _rig_adopt_state false || return 1
        proposed=$(dashboard_curl -fsSk -m 10 "https://$ip/api/config" 2>/dev/null) || return 1
        proposed=$(printf '%s\n%s\n' "$proposed" "$rig_card" | jq -sce --arg host "$rig_address" '
            .[0] as $config | .[1] as $card |
            select($card.token | type == "string" and length > 0) |
            $config | .workers.list = ((.workers.list // []) +
                [{name:"kvm-rig-share",host:$host,port:8081,control_port:8082,token:$card.token}]) |
            {config:.}') || return 1
        result=$(dashboard_control_request preview "$proposed") || return 1
        [ "$(printf '%s' "$result" | jq -r '.status // empty')" = previewed ] || return 1
        rid=$(printf '%s' "$result" | jq -er '.id | select(type == "string" and length > 0)') || return 1
        result=$(dashboard_control_request commit "$(jq -nc --arg id "$rid" '{id:$id,confirm:"APPLY"}')" 420) || return 1
        [ "$(printf '%s' "$result" | jq -r '.status // empty')" = applied ] || return 1
    }
    _rig_adopt_state true || {
        bad "M12: adoption did not produce an adopted rig with a reachable API (#3069)"
        return 1
    }
    ok "M12: preview and typed APPLY adopt the rig with its API reachable (#3069)"
    local ip="$coord_ip"
    if [ "$original" = unset ]; then
        result=$(dashboard_curl -fsSk -m 10 "https://$ip/api/worker?name=kvm-rig-share" 2>/dev/null) &&
            original=$(printf '%s' "$result" | jq -er '.rig_config.watchdog_interval_min | select(type == "number" and . >= 1 and . <= 1440)') || {
            bad "M12: the rig did not report its effective watchdog_interval_min default (#3069)"
            return 1
        }
    fi
    probe=$(jq -nr --argjson value "$original" 'if $value >= 1440 then $value - 1 else $value + 1 end') || return 1
    flags=$(_rig_adopt_round_trip) || trip_rc=$?
    case "$flags" in *changed*) changed=1 ;; esac
    case "$flags" in *restored*) restored=1 ;; esac
    ip="$rig_address"
    [ "$changed" = 1 ] && ok "M12: coordinator watchdog_interval_min write applied on the rig with its pool, user and password unchanged (#3069/#4184/#4352)" ||
        bad "M12: coordinator watchdog_interval_min write failed or changed the rig pool, user or password (#3069/#4184/#4352)"
    [ "$restored" = 1 ] && ok "M12: original watchdog_interval_min restored with pool, user and password unchanged (#3069/#4352)" ||
        bad "M12: original watchdog_interval_min restoration failed (#3069)"
    local code
    code=$(curl -sS -m 5 -o /dev/null -w '%{http_code}' "http://$rig_address:8082/status" 2>/dev/null) || true
    if [ "$code" != 000 ]; then
        bad "M12: the rig control port answered the unpinned bench host (#3069)"
        return 1
    fi
    ok "M12: rig control port remains unreachable from the unpinned bench host (#3069)"
    info "M12: adoption and reversible config push added $(($(date +%s) - started)) seconds (#3069)"
    [ "$changed" = 1 ] && [ "$restored" = 1 ] && [ "$trip_rc" = 0 ]
}
