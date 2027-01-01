_rig_mint_hex_key() {
    local key=$1 val tmp
    val=$(jq -r --arg k "$key" '.[$k] // ""' "$PWD/rig.json" 2>/dev/null)
    if ! [[ "$val" =~ ^[0-9a-f]{32}$ ]]; then
        val=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
        [[ "$val" =~ ^[0-9a-f]{32}$ ]] || return 1
        tmp=$(mktemp "$PWD/.rig.json.XXXXXXXXXX") || return 1
        if ! { (umask 077 && JQ_V="$val" jq --arg k "$key" '. + {($k): env.JQ_V}' "$PWD/rig.json" >"$tmp" 2>/dev/null) &&
            chmod 600 "$tmp" && mv -f "$tmp" "$PWD/rig.json"; }; then
            rm -f "$tmp"
            return 1
        fi
    fi
    printf '%s' "$val"
}

rig_access_token() { _rig_mint_hex_key access_token; }

rig_ensure_id() { _rig_mint_hex_key rig_id >/dev/null; }

rig_coordinator_ip() {
    local host
    host=$(jq -r '.pool // ""' "$PWD/rig.json" 2>/dev/null)
    host=${host%:*}
    host=${host#\[}
    host=${host%\]}
    [ -n "$host" ] || return 0
    getent ahostsv4 "$host" 2>/dev/null | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $1; exit }'
}

_rig_randomx_sizing() {
    local kb mode=auto ceiling_mb=0
    kb=$(awk '/^MemTotal:/{print $2}' "${PITHEAD_MEMINFO:-/proc/meminfo}" 2>/dev/null)
    case "$kb" in '' | *[!0-9]*) kb=3145728 ;; esac
    if [ "$kb" -lt 3145728 ]; then
        ceiling_mb=$(((138 + $(nproc)) * 2))
        [ "$kb" -lt 2392064 ] || mode=light
    fi
    printf '%s %s\n' "$mode" "$ceiling_mb"
}

render_rig_miner_config() {
    local dir tok allow keep tmp mode ceiling_mb
    dir=$(rigforge_dir)
    if [ ! -d "$dir" ]; then
        warn "This machine is a rig, but there is no RigForge tree at $dir — this image does not carry the miner."
        return 1
    fi
    tok=$(rig_access_token) || {
        warn "Could not mint or keep the rig's control token in rig.json — the miner was not configured."
        return 1
    }
    rig_ensure_id || {
        warn "Could not mint or keep the rig's identity id in rig.json — the miner was not configured."
        return 1
    }
    allow=$(rig_coordinator_ip)
    [ -n "$allow" ] || warn "The rig's control API stays off: the pool host does not resolve to an IPv4 address to pin it to. The read-only feed still serves, token required."
    keep=$(jq -sc 'if length == 1 and (.[0] | type == "object") then .[0] | with_entries(select(.key | IN("DONATION", "autotune", "watchdog", "watchdog_interval_min", "max_temp_c"))) else {} end' "$dir/config.json" 2>/dev/null) || keep='{}'
    read -r mode ceiling_mb < <(_rig_randomx_sizing)
    tmp=$(mktemp "$dir/config.json.XXXXXX") || return 1
    JQ_TOK="$tok" jq --argjson keep "$keep" --arg allow "$allow" --arg mode "$mode" --argjson ceiling "$ceiling_mb" '$keep + {pools: [({url: .pool, user: (.worker // "")}
        + (if (.stratum_password // "") == "" then {} else {pass: .stratum_password} end))],
        ACCESS_TOKEN: env.JQ_TOK, api: "enabled", rig_id: .rig_id}
        + (if $allow == "" then {} else {control: "enabled", api_allow_from: $allow} end) + {xmrig: {randomx: {mode: $mode}}}
        + (if $ceiling > 0 then {hugepages_pool_ceiling_mb: $ceiling} else {} end)' \
        "$PWD/rig.json" >"$tmp" 2>/dev/null && mv -fT -- "$tmp" "$dir/config.json" || {
        rm -f "$tmp"
        return 1
    }
    chmod 600 "$dir/config.json" 2>/dev/null || true
}

rig_minimize_writes() {
    is_appliance || return 0
    local dropin="${PITHEAD_JOURNALD_DROPIN_DIR:-/run/systemd/journald.conf.d}"
    local journal="${PITHEAD_JOURNAL_DIR:-/var/log/journal}"
    mkdir -p "$dropin" 2>/dev/null || return 0
    printf '[Journal]\nStorage=volatile\nRuntimeMaxUse=32M\n' >"$dropin/zz-rig-volatile.conf" 2>/dev/null || return 0
    [ -d "$journal" ] || return 0
    systemctl restart systemd-journald >/dev/null 2>&1 || true
    if mountpoint -q "$journal" 2>/dev/null; then
        umount "$journal" 2>/dev/null || true
        if mountpoint -q "$journal" 2>/dev/null; then
            warn "The journal bind is still up, so nothing is reclaimed; journald is volatile for this boot anyway."
            return 0
        fi
    fi
    rm -rf "${journal:?}" || warn "The journal directory could not be reclaimed; journald is volatile for this boot anyway."
    log "Rig write minimization: the journal is in memory for this boot — the root may be the stick the miner runs from."
}

provision_rig_miner() {
    if [ ! -f "$PWD/rig.json" ]; then
        warn "This machine is marked as a rig, but its settings are missing — install it again from the stick to choose a role."
        return 1
    fi
    rig_minimize_writes || true
    render_rig_miner_config || return 1
    if rigforge_setup_run; then
        log "The rig is mining: $(jq -r '.worker // "this machine"' "$PWD/rig.json" 2>/dev/null) -> $(jq -r '.pool // "no pool recorded"' "$PWD/rig.json" 2>/dev/null)."
        return 0
    fi
    warn "The rig's miner did not start. Details are in the log above."
    return 1
}
