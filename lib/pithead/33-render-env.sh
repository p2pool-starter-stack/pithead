write_secret_sidecar() {
    local file="$1" target="$2" enabled="$3" label="$4" tmp foreign ok=false
    tmp=$(umask 077 && mktemp "$(dirname "$file")/.$(basename "${file%.*}").XXXXXX") || error "Could not create a temp file in $(dirname "$file")."
    printf '%s\n' "$5" >"$tmp" &&
        foreign=$(find "$tmp" -maxdepth 0 ! -uid "$APP_UID" -print) &&
        { [ -z "$foreign" ] || chown "$APP_UID:$APP_GID" "$tmp" 2>/dev/null || sudo chown "$APP_UID:$APP_GID" "$tmp"; } &&
        mv -fT -- "$tmp" "$target" && ok=true
    [ "$ok" = true ] || { rm -f "$tmp" && [ "$target" = "$file" ] && [ "$enabled" != true ]; } ||
        error "Could not write $file owned by uid $APP_UID for the $label; the previous file is kept."
}

render_env() {
    local target="${1:-$ENV_FILE}" project profile
    profile=$(profile_name)
    project=$(compose_project_name) || return 1
    log "Rendering environment configuration ($target)..."

    local mono_host rpc_port zmq_port mono_rpc_url profiles
    if [ "$MONERO_MODE" == "local" ]; then
        mono_host="${NETWORK_PREFIX}.26" rpc_port="18081" zmq_port="18083" profiles="local_node"
        mono_rpc_url="http://127.0.0.1:18081" # host loopback, not the bridge IP above
    else
        # Reuse the parse-time validated globals — the validated value IS the rendered value.
        mono_host="$MONERO_REMOTE_HOST" rpc_port="$MONERO_REMOTE_RPC_PORT" zmq_port="$MONERO_REMOTE_ZMQ_PORT"
        profiles="" # Empty profile disables local monerod
        # Bracket a literal IPv6 host for URL use (RFC 3986).
        case "$mono_host" in *:*) mono_rpc_url="http://[$mono_host]:$rpc_port" ;; *) mono_rpc_url="http://$mono_host:$rpc_port" ;; esac
    fi

    local tari_grpc_lan prep_threads out_peers rpc_lan zmq_lan pool_type xvb_url xvb_donor xvb_donation_level hc_ping_url xvb_standby_source check_for_updates worker_api_port worker_api_tokens_json tg_level tg_token tg_chat tg_commands hr_drop_threshold hr_drop_minutes tg_summary_time notify_webhooks ntfy_url ntfy_token tari_mem_limit monero_mem_limit backup_nodes
    # shellcheck disable=SC2016
    config_vars \
        tari_grpc_lan='.tari.grpc_lan_access // false' \
        prep_threads='.monero.prep_blocks_threads // "auto"' \
        out_peers='.monero.out_peers // 24' \
        rpc_lan='.monero.rpc_lan_access // false' \
        zmq_lan='.monero.zmq_lan_access // false' \
        pool_type='.p2pool.pool // "mini"' \
        xvb_url='.xvb.url // ""' \
        xvb_donor='.xvb.donor_id // ""' \
        xvb_donation_level='.xvb.donation_level // ""' \
        hc_ping_url='.healthchecks.ping_url // ""' \
        xvb_standby_source='.xvb.standby.source // ""' \
        check_for_updates='if .dashboard.check_for_updates == false then "false" else "true" end' \
        worker_api_port='.workers.api_port // 8080' \
        worker_api_tokens_json='(.workers.api_port // 8080) as $port | reduce ((.workers.list // [])[] | select((.name // "") != "" and (.host // "") != "" and (.api_token // "") != "")) as $worker ({}; .[$worker.name] //= {host: $worker.host, port: ($worker.port // $port), token: $worker.api_token})' \
        tg_level='.telegram.level // "off"' \
        tg_token='.telegram.bot_token // ""' \
        tg_chat='.telegram.chat_id // ""' \
        tg_commands='if .telegram.commands.enabled != null then .telegram.commands.enabled | tostring else "false" end' \
        hr_drop_threshold='.dashboard.hashrate_drop_threshold // 50' \
        hr_drop_minutes='.dashboard.hashrate_drop_minutes // 10' \
        tg_summary_time='.telegram.daily_summary_time // "08:00"' \
        notify_webhooks='(.notifications.webhooks // []) | join(" ")' \
        ntfy_url='.notifications.ntfy.url // ""' \
        ntfy_token='.notifications.ntfy.token // ""' \
        tari_mem_limit='.tari.mem_limit // "auto"' \
        monero_mem_limit='.monero.mem_limit // "auto"' \
        backup_nodes='.monero.backup_nodes // []' || return 1

    local tari_grpc_addr="${NETWORK_PREFIX}.27:18142"
    if [ "$TARI_MODE" == "local" ]; then
        profiles="${profiles:+$profiles,}local_tari"
    elif [ "$TARI_MODE" == "remote" ]; then
        # Reuse the parse-time validated globals (see Monero above) — single source of truth.
        tari_grpc_addr="${TARI_REMOTE_HOST}:${TARI_REMOTE_GRPC_PORT}"
    fi
    local tor_profiles="$profiles"

    # The Tari gRPC is plaintext and unauthenticated, so it leaves localhost only on request.
    local tari_grpc_bind
    if [ "$tari_grpc_lan" == "true" ]; then tari_grpc_bind="0.0.0.0"; else tari_grpc_bind="127.0.0.1"; fi

    if [ "${PAYOUT_CONFIRM_ENABLED:-false}" == "true" ]; then
        profiles="${profiles:+$profiles,}payout_confirm"
    fi

    # Tari on-chain payout confirmation (#462) uses its own profile when a view key is set on a
    # local Tari node, independently of Monero's payout_confirm.
    # TARI_PAYOUT_CONFIRM_ENABLED is set by parse_and_validate_config (which also refuses a view key
    # on a remote Tari node and validates the key/spend key/birthday).
    if [ "${TARI_PAYOUT_CONFIRM_ENABLED:-false}" == "true" ]; then
        profiles="${profiles:+$profiles,}tari_payout_confirm"
    fi

    # Pruning is on unless config explicitly sets monero.prune:false (config_bool honours that
    # explicit false rather than coercing it back to the default — see #294).
    local prune
    prune=$(monero_prune_flag)

    # Optional clearnet initial sync (#183), default off: a daemon's IBD runs over clearnet, exposing
    # this host's IP (Monero keeps tx-proxy=tor). The host firewall admits only the chosen
    # chain's container until its sync marker appears (#2678).
    local monero_clearnet tari_clearnet
    monero_clearnet=$(normalize_bool "$(config_bool '.monero.clearnet_initial_sync' false)")
    tari_clearnet=$(normalize_bool "$(config_bool '.tari.clearnet_initial_sync' false)")

    [ "$MONERO_MODE" = local ] || monero_clearnet=false
    [ "$TARI_MODE" = local ] || tari_clearnet=false

    local cores
    if ! [[ "$prep_threads" =~ ^[0-9]+$ ]]; then
        cores=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)
        prep_threads=$((cores - 2))
        [ "$prep_threads" -lt 4 ] && prep_threads=4
        [ "$prep_threads" -gt 8 ] && prep_threads=8
    fi

    if ! [[ "$out_peers" =~ ^[0-9]+$ ]] || [ "$out_peers" -lt 8 ] || [ "$out_peers" -gt 1024 ]; then
        error "monero.out_peers must be an integer between 8 and 1024 (got \"$out_peers\")."
    fi

    local rpc_bind
    if [ "$rpc_lan" == "true" ]; then rpc_bind="0.0.0.0"; else rpc_bind="127.0.0.1"; fi

    local zmq_bind
    if [ "$zmq_lan" == "true" ]; then zmq_bind="0.0.0.0"; else zmq_bind="127.0.0.1"; fi

    local p2pool_flags p2pool_port
    p2pool_flags=""
    p2pool_port="37889"
    if [ "$pool_type" == "mini" ]; then
        p2pool_flags="--mini"
        p2pool_port="37888"
    elif [ "$pool_type" == "nano" ]; then
        p2pool_flags="--nano"
        p2pool_port="37890"
    fi

    if p2pool_needs_light_mode; then
        p2pool_flags="${p2pool_flags:+$p2pool_flags }--light-mode"
    fi

    local p2pool_socks
    p2pool_socks=$(p2pool_outbound_flags "$(config_bool '.p2pool.clearnet' false)" "$NETWORK_PREFIX")
    [ -n "$p2pool_socks" ] && p2pool_flags="${p2pool_flags:+$p2pool_flags }$p2pool_socks"

    p2pool_flags="${p2pool_flags:+$p2pool_flags }--no-upnp"
    if [ "$profile" = privacy ] && [ "$P2POOL_CLEARNET" != true ]; then
        p2pool_flags+=" --no-clearnet-p2p"
    fi

    local xvb_enabled xvb_tor
    xvb_enabled=$(config_get .xvb.enabled)
    xvb_tor=$(normalize_bool "$(config_bool '.xvb.tor' true)")
    [ -z "$xvb_url" ] && xvb_url="eu.xmrvsbeast.com:4247"
    case "$xvb_donor" in
    "" | auto | DYNAMIC_ID) xvb_donor="${MONERO_WALLET:0:8}" ;;
    esac
    [ -z "$xvb_donation_level" ] && xvb_donation_level="auto"

    local donation_enabled donation_percent donation_tor
    donation_enabled=$(config_get .donation.enabled)
    donation_percent=$(config_get .donation.percent)
    donation_tor=$(config_get .donation.tor)

    local tari_required
    tari_required=$(config_get .dashboard.tari_required)
    [ "$TARI_MODE" != "off" ] || tari_required=false

    local fail_closed
    fail_closed=$(normalize_bool "$(config_bool '.dashboard.fail_closed' false)")

    local worker_api_auth worker_api_token
    worker_api_auth=$(config_get .workers.api_auth)
    worker_api_token=$(config_get .workers.api_token)
    if [ "$worker_api_token" = auto ]; then
        worker_api_token=$(env_get XMRIG_API_TOKEN)
        [ -n "$worker_api_token" ] || worker_api_token=$(openssl rand -hex 24)
    fi

    # Tari gets what HugePages and a reserve for the other services leave, so its limit fires before the host OOMs.
    local ram_mb huge_mb avail_mb reserve_mb
    if [ "$TARI_MODE" != "local" ]; then
        tari_mem_limit="0m"
    else
        case "$tari_mem_limit" in
        "" | auto) # untested on Darwin (#2041)
            huge_mb=0
            if [ "$OS_TYPE" == "Darwin" ]; then
                ram_mb=$(($(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1048576))
            else
                ram_mb=$(awk '/MemTotal/ {print int($2/1024)}' "${PITHEAD_MEMINFO:-/proc/meminfo}" 2>/dev/null || echo 0)
                huge_mb=$(hugepages_carveout_mb)
            fi
            [ "${ram_mb:-0}" -gt 0 ] 2>/dev/null || ram_mb=16384 # unknown host => assume 16 GB
            [ "${huge_mb:-0}" -ge 0 ] 2>/dev/null || huge_mb=0
            avail_mb=$((ram_mb - huge_mb)) # RAM left after HugePages
            [ "$avail_mb" -lt 2048 ] && avail_mb=2048
            reserve_mb=$((avail_mb / 4)) # rest of the stack + OS + cache
            [ "$reserve_mb" -lt 2048 ] && reserve_mb=2048
            tari_mem_limit=$((avail_mb - reserve_mb))
            [ "$tari_mem_limit" -lt 2048 ] && tari_mem_limit=2048 # never starve Tari below 2 GB
            tari_mem_limit="${tari_mem_limit}m"
            ;;
        esac
    fi

    case "$monero_mem_limit" in "" | auto) monero_mem_limit="6g" ;; esac

    log "Monero block-prep threads: $prep_threads | pool: $pool_type | mode: $MONERO_MODE"

    local _render_xtrace_was_on=0
    [[ $- == *x* ]] && _render_xtrace_was_on=1 && set +x
    local tari_secret_file="$PWD/data/tari-wallet-secret.env" monero_secret_file="$PWD/data/monero-view-key.secret"
    if [ "$target" != "$PITHEAD_ENV_DRYRUN" ]; then
        mkdir -p "$PWD/data"
        write_secret_sidecar "$tari_secret_file" "${2:-$tari_secret_file}" "${TARI_PAYOUT_CONFIRM_ENABLED:-false}" "Tari payout wallet" \
            "$(printf 'MINOTARI_WALLET_VIEW_PRIVATE_KEY=%s\nMINOTARI_WALLET_SPEND_KEY=%s\nMINOTARI_WALLET_PASSWORD=%s' \
                "$TARI_VIEW_KEY" "$TARI_SPEND_PUBLIC_KEY" "$TARI_WALLET_PASSWORD")"
        write_secret_sidecar "$monero_secret_file" "${3:-$monero_secret_file}" "${PAYOUT_CONFIRM_ENABLED:-false}" "Monero payout wallet" "$MONERO_VIEW_KEY"
    fi

    (
        umask 077
        cat <<EOF >"$target"
MONERO_DATA_DIR=$(dotenv_render_value "$MONERO_DIR")
TARI_DATA_DIR=$(dotenv_render_value "$TARI_DIR")
P2POOL_DATA_DIR=$(dotenv_render_value "$P2POOL_DIR")
DASHBOARD_DATA_DIR=$(dotenv_render_value "$DASHBOARD_DIR")
TOR_DATA_DIR=$(dotenv_render_value "$TOR_DATA_DIR")
MONERO_NODE_USERNAME=$(dotenv_render_value "$MONERO_USER")
MONERO_NODE_PASSWORD=$(dotenv_render_value "$MONERO_PASS")
P2POOL_BACKUP_ARGS_B64=$(dotenv_render_value "$(monero_backup_args)")
MONERO_BACKUP_NODES=$(dotenv_render_value "$backup_nodes")
MONERO_WALLET_ADDRESS=$(dotenv_render_value "$MONERO_WALLET")
MONERO_VIEW_KEY=$(dotenv_render_value "$MONERO_VIEW_KEY")
MONERO_VIEW_KEY_FILE=$(dotenv_render_value "$monero_secret_file")
PAYOUT_SCAN_HEIGHT=$(dotenv_render_value "$PAYOUT_SCAN_HEIGHT")
PAYOUT_CONFIRM_ENABLED=$(dotenv_render_value "$PAYOUT_CONFIRM_ENABLED")
WALLET_RPC_USERNAME=wallet
WALLET_RPC_PASSWORD=$(dotenv_render_value "$WALLET_RPC_PASSWORD")
MONERO_WALLET_RPC_URL=http://127.0.0.1:18082/json_rpc
TARI_WALLET_ADDRESS=$(dotenv_render_value "${TARI_WALLET:-your_tari_wallet_address}")
TARI_VIEW_KEY=$(dotenv_render_value "$TARI_VIEW_KEY")
TARI_SPEND_PUBLIC_KEY=$(dotenv_render_value "$TARI_SPEND_PUBLIC_KEY")
TARI_WALLET_PASSWORD=$(dotenv_render_value "$TARI_WALLET_PASSWORD")
TARI_WALLET_BIRTHDAY=$(dotenv_render_value "$TARI_WALLET_BIRTHDAY")
TARI_PAYOUT_CONFIRM_ENABLED=$(dotenv_render_value "$TARI_PAYOUT_CONFIRM_ENABLED")
TARI_WALLET_GRPC_ADDRESS=127.0.0.1:18143
TARI_WALLET_SECRET_FILE=$(dotenv_render_value "$tari_secret_file")
MONERO_ONION_ADDRESS=$(dotenv_render_value "$MONERO_ONION")
TARI_ONION_ADDRESS=$(dotenv_render_value "$TARI_ONION")
P2POOL_ONION_ADDRESS=$(dotenv_render_value "$P2POOL_ONION")
DASHBOARD_ONION_ADDRESS=$(dotenv_render_value "$DASHBOARD_ONION")
DASHBOARD_ONION_CLIENT_PUBKEY=$(dotenv_render_value "$DASHBOARD_ONION_CLIENT_PUBKEY")
DASHBOARD_ONION_CLIENT_PRIVKEY=$(dotenv_render_value "$DASHBOARD_ONION_CLIENT_PRIVKEY")
PITHEAD_PROFILE=$(dotenv_render_value "$profile")
P2POOL_FLAGS=$(dotenv_render_value "$p2pool_flags")
P2POOL_PORT=$(dotenv_render_value "$p2pool_port")
STRATUM_BIND=$(dotenv_render_value "$STRATUM_BIND")
STRATUM_PORT=$(dotenv_render_value "$STRATUM_PORT")
PROXY_STRATUM_PASSWORD=$(dotenv_render_value "$STRATUM_PASSWORD")
PROXY_STRATUM_TLS=$(dotenv_render_value "$STRATUM_TLS")
STRATUM_TLS_FINGERPRINT=$(dotenv_render_value "$(stratum_tls_fingerprint)")
PROXY_TLS_DIR=$(dotenv_render_value "$PROXY_TLS_DIR")
XVB_POOL_URL=$(dotenv_render_value "$xvb_url")
XVB_DONOR_ID=$(dotenv_render_value "$xvb_donor")
XVB_ENABLED=$(dotenv_render_value "$xvb_enabled")
XVB_TOR_ENABLED=$(dotenv_render_value "$xvb_tor")
DONATION_ENABLED=$(dotenv_render_value "$donation_enabled")
DONATION_PERCENT=$(dotenv_render_value "$donation_percent")
DONATION_TOR_ENABLED=$(dotenv_render_value "$donation_tor")
XVB_DONATION_LEVEL=$(dotenv_render_value "$xvb_donation_level")
TARI_REQUIRED=$(dotenv_render_value "$tari_required")
DASHBOARD_FAIL_CLOSED=$(dotenv_render_value "$fail_closed")
DASHBOARD_CHECK_UPDATES=$(dotenv_render_value "$check_for_updates")
TARI_MEM_LIMIT=$(dotenv_render_value "$tari_mem_limit")
HEALTHCHECKS_PING_URL=$(dotenv_render_value "$hc_ping_url")
XVB_STANDBY_SOURCE=$(dotenv_render_value "$xvb_standby_source")
TELEGRAM_LEVEL=$(dotenv_render_value "$tg_level")
TELEGRAM_BOT_TOKEN=$(dotenv_render_value "$tg_token")
TELEGRAM_CHAT_ID=$(dotenv_render_value "$tg_chat")
TELEGRAM_COMMANDS_ENABLED=$(dotenv_render_value "$tg_commands")
HASHRATE_DROP_THRESHOLD_PCT=$(dotenv_render_value "$hr_drop_threshold")
HASHRATE_DROP_MINUTES=$(dotenv_render_value "$hr_drop_minutes")
TELEGRAM_DAILY_SUMMARY_TIME=$(dotenv_render_value "$tg_summary_time")
NOTIFY_WEBHOOK_URLS=$(dotenv_render_value "$notify_webhooks")
NTFY_URL=$(dotenv_render_value "$ntfy_url")
NTFY_TOKEN=$(dotenv_render_value "$ntfy_token")
MONERO_MEM_LIMIT=$(dotenv_render_value "$monero_mem_limit")
P2POOL_URL=$(dotenv_render_value "${NETWORK_PREFIX}.28:3333")
NETWORK_SUBNET=$(dotenv_render_value "$NETWORK_SUBNET")
NETWORK_PREFIX=$(dotenv_render_value "$NETWORK_PREFIX")
TOR_EGRESS_FIREWALL=$(dotenv_render_value "$TOR_EGRESS_FIREWALL")
TOR_AUTO_HEAL=$(dotenv_render_value "$TOR_AUTO_HEAL")
TARI_EXPLORER_URL=$(dotenv_render_value "$TARI_EXPLORER_URL")
P2POOL_CLEARNET=$(dotenv_render_value "$P2POOL_CLEARNET")
PROXY_API_PORT=3344
PROXY_AUTH_TOKEN=$(dotenv_render_value "$PROXY_AUTH_TOKEN")
DASHBOARD_PROXY_SECRET=$(dotenv_render_value "$DASHBOARD_PROXY_SECRET")
XMRIG_API_PORT=$(dotenv_render_value "$worker_api_port")
XMRIG_API_AUTH=$(dotenv_render_value "$worker_api_auth")
XMRIG_API_TOKEN=$(dotenv_render_value "$worker_api_token")
WORKER_API_TOKENS=$(dotenv_render_value "$worker_api_tokens_json")
PROXY_DONATE_LEVEL=$(dotenv_render_value "$DONATE_LEVEL")
MONERO_PRUNE=$(dotenv_render_value "$prune")
MONERO_CLEARNET_SYNC=$(dotenv_render_value "$monero_clearnet")
TARI_CLEARNET_SYNC=$(dotenv_render_value "$tari_clearnet")
CLEARNET_STATE_DIR=$(dotenv_render_value "$CLEARNET_STATE_DIR")
MONERO_PREP_THREADS=$(dotenv_render_value "$prep_threads")
MONERO_OUT_PEERS=$(dotenv_render_value "$out_peers")
MONERO_RPC_BIND=$(dotenv_render_value "$rpc_bind")
MONERO_ZMQ_BIND=$(dotenv_render_value "$zmq_bind")
MONERO_NODE_HOST=$(dotenv_render_value "$mono_host")
MONERO_RPC_URL=$(dotenv_render_value "$mono_rpc_url")
MONERO_RPC_PORT=$(dotenv_render_value "$rpc_port")
MONERO_ZMQ_PORT=$(dotenv_render_value "$zmq_port")
TARI_MODE=$(dotenv_render_value "$TARI_MODE")
TARI_GRPC_ADDRESS=$(dotenv_render_value "$tari_grpc_addr")
TARI_GRPC_BIND=$(dotenv_render_value "$tari_grpc_bind")
COMPOSE_PROJECT_NAME=$(dotenv_render_value "$project")
COMPOSE_PROFILES=$(dotenv_render_value "$profiles")
TOR_COMPOSE_PROFILES=$(dotenv_render_value "$tor_profiles")
DASHBOARD_SECURE=$(dotenv_render_value "$DASHBOARD_SECURE")
DASHBOARD_EXPOSE_PUBLIC_IP=$(dotenv_render_value "$DASHBOARD_EXPOSE_PUBLIC_IP")
DASHBOARD_ONION_ENABLED=$(dotenv_render_value "$DASHBOARD_ONION_ENABLED")
DASHBOARD_ONION_CLIENT_AUTH=$(dotenv_render_value "$DASHBOARD_ONION_CLIENT_AUTH")
DASHBOARD_TZ=$(dotenv_render_value "$DASHBOARD_TZ")
DASHBOARD_AUTH_USER=$(dotenv_render_value "$DASHBOARD_AUTH_USER")
DASHBOARD_AUTH_HASH_B64=$(dotenv_render_value "$DASHBOARD_AUTH_HASH_B64")
DASHBOARD_AUTH_PW_FP=$(dotenv_render_value "$DASHBOARD_AUTH_PW_FP")
DASHBOARD_CONTROL_ENABLED=$(dotenv_render_value "$DASHBOARD_CONTROL_ENABLED")
DASHBOARD_MODE=$(dotenv_render_value "$DASHBOARD_MODE")
PITHEAD_DIAG_CONTAINERS=$(dotenv_render_value "${PITHEAD_DIAG_CONTAINERS// /,}")
CONTROL_DIR=$(dotenv_render_value "$CONTROL_DIR")
CADDY_LOG_DIR=$(dotenv_render_value "$CADDY_LOG_DIR")
HOST_IP=$(dotenv_render_value "$HOST_IP")
PITHEAD_TLS_DIR=$(dotenv_render_value "$(appliance_tls_dir)")
HOST_PORT=$(dotenv_render_value "$HOST_PORT")
DEPLOYMENT_COMPLETED=$(dotenv_render_value "${DEPLOYMENT_COMPLETED:-false}")
EOF
        [ "${PAYOUT_NODE_REMOTE:-false}" != true ] ||
            printf 'PAYOUT_NODE_REMOTE=true\nPAYOUT_NODE_PROXY=%s\n' "$(dotenv_render_value "${PAYOUT_NODE_PROXY:-}")" >>"$target"
    )
    [ "$_render_xtrace_was_on" -eq 0 ] || set -x
    chmod 600 "$target"
}
