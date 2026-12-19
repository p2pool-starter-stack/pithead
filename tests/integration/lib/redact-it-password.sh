# shellcheck shell=bash
REDACT_LABEL_WORDS="PASSWORD PASSWD SECRET TOKEN LOGIN USERNAME USER KEY WALLET_ADDRESS PING_URL EXPLORER_URL NTFY_URL WEBHOOK_URLS HASH_B64 PW_FP DONOR_ID SOURCE --WALLET --MERGE-MINE .ONION"
redact_overlaps_label() {
    local p="${1^^}" w i
    for w in $REDACT_LABEL_WORDS; do
        for ((i = 0; i + 3 <= ${#w}; i++)); do
            [[ "$p" != *"${w:i:3}"* ]] || return 0
        done
    done
    return 1
}
redact_it_password() {
    local v part script="" i j t
    local -a parts=()
    for v in "${IT_DASHBOARD_PASSWORD:-}" "${IT_REMOTE_MONERO_PASSWORD:-}"; do
        while IFS= read -r part || [ -n "$part" ]; do
            [ -n "$part" ] || continue
            [ "${1:-}" != first ] || { [ "${#part}" -ge 8 ] && ! redact_overlaps_label "$part"; } || continue
            parts+=("$part")
        done <<<"$v"
    done
    for ((i = 0; i < ${#parts[@]}; i++)); do
        for ((j = i + 1; j < ${#parts[@]}; j++)); do
            [ "${#parts[j]}" -le "${#parts[i]}" ] || { t="${parts[i]}" && parts[i]="${parts[j]}" && parts[j]="$t"; }
        done
        script+="s/$(printf '%s' "${parts[i]}" | sed 's/[][\.*^$\/]/\\&/g')/<redacted>/g"$'\n'
    done
    if [ -n "$script" ]; then
        sed -f <(printf '%s' "$script")
    else
        cat
    fi
}

redact_onions() { sed -E 's/[a-z2-7]{56}\.onion/<redacted>.onion/g'; }
