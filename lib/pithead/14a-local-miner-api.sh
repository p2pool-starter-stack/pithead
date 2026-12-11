PITHEAD_LOCAL_MINER_API_PORT=8081

local_miner_worker_name() {
    local name
    name=$(hostname 2>/dev/null | cut -d. -f1 | tr -cd 'A-Za-z0-9_-')
    printf '%s' "${name:-pithead}"
}

render_local_miner_endpoint() { # <masked-dir>
    local mdir="$1" dir final tmp tok name read
    final="$mdir/local-miner.json"
    dir=$(rigforge_dir)
    tok=$(jq -r '.ACCESS_TOKEN // ""' "$dir/config.json" 2>/dev/null || true)
    if [ "$(config_bool '.local_miner.enabled' false 2>/dev/null || echo false)" != "true" ] ||
        ! [[ "$tok" =~ ^[0-9a-f]{32}$ ]]; then
        rm -f "$final"
        return 0
    fi
    name=$(jq -r '.pools[0].user // ""' "$dir/config.json" 2>/dev/null || true)
    [ -n "$name" ] || {
        rm -f "$final"
        return 0
    }
    read=$(hmac_sha256_hex "$tok" 'rigforge:api-read:v1') || {
        rm -f "$final"
        return 1
    }
    tmp=$(umask 077 && mktemp "$mdir/.local-miner.XXXXXX") || return 1
    if jq -n --arg name "$name" --argjson port "$PITHEAD_LOCAL_MINER_API_PORT" --arg read "$read" \
        '{name: $name, host: "127.0.0.1", port: $port, read_token: $read}' >"$tmp" &&
        chmod 600 "$tmp" && mv -f "$tmp" "$final"; then
        chown "${APP_UID:-1000}:${APP_GID:-1000}" "$final" 2>/dev/null ||
            sudo chown "${APP_UID:-1000}:${APP_GID:-1000}" "$final" 2>/dev/null || true
        return 0
    fi
    rm -f "$tmp" "$final"
    return 1
}

refresh_local_miner_endpoint() {
    [ -d "${CONTROL_DIR:-}/masked" ] || return 0
    render_local_miner_endpoint "$CONTROL_DIR/masked" || warn "Could not render the built-in miner's probe endpoint — its Workers row will show no telemetry."
}

remove_local_miner_config() { # <rigforge-dir>
    rm -f "$1/config.json"
    refresh_local_miner_endpoint
}

write_local_miner_config() { # <rigforge-dir> <stratum-port> <stratum-password> <pool-ceiling-mb>
    local dir="$1" port="$2" secret="$3" ceiling="$4" tok name tmp
    name=$(local_miner_worker_name)
    tok=$(jq -r '.ACCESS_TOKEN // ""' "$dir/config.json" 2>/dev/null || true)
    if ! [[ "$tok" =~ ^[0-9a-f]{32}$ ]]; then
        tok=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
        [[ "$tok" =~ ^[0-9a-f]{32}$ ]] || return 1
    fi
    (umask 077 && tmp=$(mktemp "$dir/config.json.XXXXXX") && jq -n --arg url "127.0.0.1:$port" --arg pass "$secret" --argjson reserve "$(($(hugepages_decision_pages) * 2))" \
        --argjson ceiling "$ceiling" --arg tok "$tok" --arg name "$name" --argjson apiport "$PITHEAD_LOCAL_MINER_API_PORT" \
        '{pools: [({url: $url, user: $name} + (if $pass != "" then {pass: $pass} else {} end))], hugepages_reserve_extra_mb: $reserve,
          ACCESS_TOKEN: $tok, api: "enabled", api_port: $apiport, api_bind: "127.0.0.1"}
         + (if $ceiling > 0 then {hugepages_pool_ceiling_mb: $ceiling} else {} end)' \
        >"$tmp" && mv -f "$tmp" "$dir/config.json") || return 1
    refresh_local_miner_endpoint
}
