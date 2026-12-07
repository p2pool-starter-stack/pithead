# shellcheck shell=bash
redact_it_password() {
    local v args=()
    for v in "${IT_DASHBOARD_PASSWORD:-}" "${IT_REMOTE_MONERO_USERNAME:-}" "${IT_REMOTE_MONERO_PASSWORD:-}"; do
        [ -z "$v" ] || args+=(-e "s/$(printf '%s' "$v" | sed 's/[][\.*^$\/]/\\&/g')/<redacted>/g")
    done
    if [ "${#args[@]}" -gt 0 ]; then
        sed "${args[@]}"
    else
        cat
    fi
}

# Assertion details may contain already-scrubbed KEY=value diagnostics on one folded line.
# Share only the identity shape here: the full line filter would discard the useful tail.
redact_onions() { sed -E 's/[a-z2-7]{56}\.onion/<redacted>.onion/g'; }
