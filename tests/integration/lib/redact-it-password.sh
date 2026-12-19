# shellcheck shell=bash
redact_it_password() {
    local v part script="" i j t
    local -a parts=()
    for v in "${IT_DASHBOARD_PASSWORD:-}" "${IT_REMOTE_MONERO_PASSWORD:-}"; do
        while IFS= read -r part || [ -n "$part" ]; do
            [ -z "$part" ] || parts+=("$part")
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
