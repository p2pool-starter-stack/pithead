# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"
paste_refusal_verdict() {
    printf '%s' "$1" | jq -e --arg address "$2" --arg fragment "$3" '
        .stage == "setup" and (.error | type == "string" and contains($fragment)) and
        .config.monero.wallet_address == $address' >/dev/null
}
provision_paste_refusal() {
    local ip="$1" jar="$2" label="$3" address="$4" fragment="$5" cfg code state="" deadline handoff tries=0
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
        bad "paste leg: the wizard did not accept $label for the host to judge (HTTP ${code:-none}) (#4352)"
        return 1
    }
    deadline=$(($(date +%s) + 120))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        state=$(curl -sSk -b "$jar" -m 5 "https://$ip/api/wizard-state" 2>/dev/null)
        paste_refusal_verdict "$state" "$address" "$fragment" && break
        sleep 3
    done
    if ! paste_refusal_verdict "$state" "$address" "$fragment"; then
        bad "paste leg: $label was not refused with the expected explanation (stage=$(printf '%s' "$state" | jq -rc '.stage // "none"' 2>/dev/null) error=$(printf '%s' "$state" | jq -rc '.error // ""' 2>/dev/null | os_redact_addr | cut -c1-160)) (#4352)"
        return 1
    fi
    handoff=$(curl -sSk -b "$jar" -m 5 "https://$ip/api/handoff" 2>/dev/null) || handoff='{"password":"unreadable"}'
    if _ssh 'test ! -e /data/pithead/config.json' && ! printf '%s' "$handoff" | grep -q '"password"'; then
        ok "paste leg: $label is refused by the host with its explanation, the form keeps the answer and nothing is provisioned (#4352)"
    else
        bad "paste leg: $label was refused but a config or a credentials handoff exists (#4352)"
        return 1
    fi
}
provision_paste_address_refusals() {
    local ip="$1" jar="$2"
    provision_paste_refusal "$ip" "$jar" "a pasted subaddress" "$HARNESS_SUBADDRESS" "SUBADDRESS (starts with 8)" || return 1
    provision_paste_refusal "$ip" "$jar" "a primary address pasted with a trailing space" "$HARNESS_WALLET " "96 chars" || return 1
    provision_paste_refusal "$ip" "$jar" "a primary address pasted with a trailing newline" "$HARNESS_WALLET"$'\n' "control character or newline" || return 1
}
provision_wizard_refusals() {
    provision_node_preflight "$1" "$2" unreachable.invalid dns \
        "The node name did not resolve to an address." "the unreachable Tari consumer" || return 1
    provision_node_preflight "$1" "$2" 127.0.0.1 address container "a loopback Tari endpoint" || return 1
    provision_node_preflight_accepts_reserved_name "$1" "$2" || return 1
    provision_paste_address_refusals "$1" "$2"
}
