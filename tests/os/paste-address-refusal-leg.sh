# shellcheck shell=bash
paste_refusal_verdict() {
    printf '%s' "$1" | jq -e --arg address "$2" --arg fragment "$3" '
        .stage == "setup" and (.error | type == "string" and contains($fragment)) and
        .config.monero.wallet_address == $address' >/dev/null
}
paste_handoff_not_ready() {
    [ "$1" = 404 ] && printf '%s' "$2" | jq -e 'type == "object" and keys == ["error"] and .error == "not ready"' >/dev/null 2>&1
}
paste_http_status() {
    if [[ $1 =~ ^[0-9]{3}$ ]]; then printf '%s' "$1"; else printf 'none'; fi
}
paste_refusal_diag() {
    local stage error
    stage=$(printf '%s' "$1" | jq -r '.stage | select(IN("setup", "failed", "handoff", "done", "installer", "installing"))' 2>/dev/null) || stage=""
    [[ $stage =~ ^[a-z]+$ ]] || stage=unknown
    error=$(printf '%s' "$1" | jq -r --arg fragment "$3" 'if (.error // "") == "" then "none" elif (.error | type == "string" and contains($fragment)) then "expected" else "other" end' 2>/dev/null) || error=unreadable
    [[ $error =~ ^(none|expected|other)$ ]] || error=unreadable
    printf 'HTTP %s, stage=%s, explanation=%s' "$(paste_http_status "$2")" "$stage" "$error"
}
provision_paste_refusal() {
    local ip="$1" jar="$2" label="$3" address="$4" fragment="$5" cfg code state="" shttp="" deadline reply hcode hbody tries=0
    wizard_state_poll "$ip" "$jar" '.config // empty' || {
        bad "paste leg: no served config to submit $label ($WIZ_STATE_WHY) (#4352)"
        return 1
    }
    cfg=$(provision_browser_config "$WIZ_STATE" | jq -c --arg address "$address" '.monero.wallet_address = $address') || {
        bad "paste leg: could not build the $label submission (#4352)"
        return 1
    }
    while [ "$tries" -lt 5 ]; do
        code=$(curl -sSk -b "$jar" -m 20 --data-urlencode "config=$cfg" --data-urlencode "auth_mode=auto" \
            "https://$ip/submit" -o /dev/null -w '%{http_code}' 2>/dev/null)
        [ "$code" != 409 ] && break
        tries=$((tries + 1))
        sleep 3
    done
    [ "$code" = 200 ] || {
        bad "paste leg: the wizard did not accept $label for the host to judge (HTTP $(paste_http_status "$code")) (#4352)"
        return 1
    }
    deadline=$(($(date +%s) + 120))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        reply=$(curl -sSk -b "$jar" -m 5 -w '\n%{http_code}' "https://$ip/api/wizard-state" 2>/dev/null) || reply=""
        shttp=${reply##*$'\n'}
        state=${reply%$'\n'*}
        [ "$shttp" = 200 ] && paste_refusal_verdict "$state" "$address" "$fragment" && break
        sleep 3
    done
    if [ "$shttp" != 200 ] || ! paste_refusal_verdict "$state" "$address" "$fragment"; then
        bad "paste leg: $label was not refused with the expected explanation ($(paste_refusal_diag "$state" "$shttp" "$fragment")) (#4352)"
        return 1
    fi
    reply=$(curl -sSk -b "$jar" -m 5 -w '\n%{http_code}' "https://$ip/api/handoff" 2>/dev/null) || reply=""
    hcode=${reply##*$'\n'}
    hbody=${reply%$'\n'*}
    paste_handoff_not_ready "$hcode" "$hbody" || {
        bad "paste leg: after refusing $label the authenticated handoff read did not answer 404 not ready (HTTP $(paste_http_status "$hcode")) (#4352)"
        return 1
    }
    if _ssh 'test ! -e /data/pithead/config.json'; then
        ok "paste leg: $label is refused by the host with its explanation, the form keeps the answer and nothing is provisioned (#4352)"
    else
        bad "paste leg: $label was refused but a config was installed (#4352)"
        return 1
    fi
}
PASTE_SUBADDRESS=888tNkZrPN6JsEgekjMnABU4TBzc2Dt29EPAvkRxbANsAnjyPbb3iQ1YBRk1UXcdRsiKc9dhwMVgN5S9cQUiyoogDavup3H
provision_paste_address_refusals() {
    local ip="$1" jar="$2"
    provision_paste_refusal "$ip" "$jar" "a pasted subaddress" "$PASTE_SUBADDRESS" "SUBADDRESS (starts with 8)" || return 1
    provision_paste_refusal "$ip" "$jar" "a primary address pasted with a trailing space" "$HARNESS_WALLET " "96 chars" || return 1
    provision_paste_refusal "$ip" "$jar" "a primary address pasted with a trailing newline" "$HARNESS_WALLET"$'\n' "control character or newline" || return 1
}
provision_wizard_refusals() {
    local ip="$1" jar="$2"
    provision_node_preflight "$ip" "$jar" "$ip" unusable \
        "did not complete Tari's GetTipInfo gRPC call" "a private address where no Tari node answers" || return 1
    provision_node_preflight "$ip" "$jar" 127.0.0.1 address \
        "Only a private address is accepted" "a loopback Tari endpoint" || return 1
    provision_node_preflight_refuses_hostname "$ip" "$jar" || return 1
    provision_paste_address_refusals "$ip" "$jar"
}
