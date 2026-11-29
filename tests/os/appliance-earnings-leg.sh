# shellcheck shell=bash
# Verify the provisioned dashboard serves this checkout's calculator and parser through Caddy.
earnings_front_diagnostic() {
    declare -F _ssh >/dev/null || return 0
    # shellcheck disable=SC2154 # Set by the guest DHCP probe in lib/core.sh.
    info "front diagnostic: $(_ssh "c=\$(podman exec caddy printenv DASHBOARD_PROXY_SECRET 2>&1 | wc -c); d=\$(podman exec dashboard printenv DASHBOARD_PROXY_SECRET 2>&1 | wc -c); [ \"\$(podman exec caddy printenv DASHBOARD_PROXY_SECRET 2>&1)\" = \"\$(podman exec dashboard printenv DASHBOARD_PROXY_SECRET 2>&1)\" ] && e=equal || e=different; echo caddy_len=\$c dashboard_len=\$d secrets=\$e body=\$(curl -sk -m 8 https://$ip/ | head -c 100)" 2>&1 | tr '\n' ' ')"
}

phase_provision_earnings_assets() { # <captured-dashboard-user> <captured-dashboard-password>
    # dashboard_curl uses these through Bash's dynamic scope without putting them in argv.
    # shellcheck disable=SC2034
    local DASH_USER="$1" DASH_PASS="$2"
    local asset expected served rc=0
    [ -n "$DASH_USER" ] && [ -n "$DASH_PASS" ] || {
        bad "earnings assets NOT exercised: captured dashboard login is missing (#3261)"
        return 1
    }
    for asset in app/logic.mjs app/earnings.mjs; do
        if ! expected=$(cat "$SCRIPT_DIR/../../dashboard/mining_dashboard/web/static/$asset") || [ -z "$expected" ]; then
            bad "earnings asset source is unreadable or empty: $asset (#3261)"
            return 1
        fi
        if ! served=$(address_watch_dashboard_asset "$asset") || [ -z "$served" ]; then
            bad "served earnings asset is unreadable, empty or not HTTP 200: $asset (#3261)"
            earnings_front_diagnostic
            rc=1
        elif [ "$served" = "$expected" ]; then
            ok "served earnings asset matches the tested checkout: $asset (#3261)"
        else
            bad "served earnings asset differs from the tested checkout: $asset (#3261)"
            rc=1
        fi
    done
    return "$rc"
}
