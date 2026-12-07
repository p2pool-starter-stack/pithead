# shellcheck shell=bash
# IT_DASHBOARD_PASSWORD (#2058) and the external node RPC login never render onto the box, so none of lib.sh's redact()
# KEY=value/JSON vocabulary ever meets it — it is a harness-local credential the box side
# can't echo back. But the harness holds the exact VALUE, so scrub it by literal match
# wherever text passes through redact() or it_fail, independent of shape or key name.
# A no-op sed when the var is unset. Split out of lib.sh to fit the file-budget ratchet
# (docs/dev/file-budget.tsv) — ceilings only move down, so a new file, not a grown one.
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
