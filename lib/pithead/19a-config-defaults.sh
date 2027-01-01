# shellcheck shell=bash
config_defaults_json() {
    cat <<'PITHEAD_DEFAULTS_JSON'
{"values":{"config_version":"2.1.0","p2pool":{"pool":"mini","stratum_bind":"0.0.0.0","stratum_port":3333,"stratum_password":"","stratum_tls":false,"clearnet":false,"data_dir":"auto"},"proxy":{"donate_level":0},"local_miner":{"enabled":false},"xvb":{"enabled":false,"url":"eu.xmrvsbeast.com:4247","donor_id":"auto","donation_level":"auto","tor":true,"standby":{"source":""}},"donation":{"enabled":false,"percent":0,"tor":true},"monero":{"wallet_address":"your_monero_wallet_address","view_key":"","payout_scan_height":"auto","mode":"local","node_username":"","node_password":"","prune":true,"clearnet_initial_sync":false,"rpc_lan_access":false,"zmq_lan_access":false,"remote":{"host":"node.remote-monero-host.com","rpc_port":18081,"zmq_port":18083},"prep_blocks_threads":"auto","out_peers":24,"data_dir":"auto","mem_limit":"auto","backup_nodes":[]},"tari":{"wallet_address":"your_tari_wallet_address","view_key":"","spend_public_key":"","payout_scan_birthday":"auto","mode":"off","grpc_lan_access":false,"clearnet_initial_sync":false,"remote":{"host":"tari-node.example","grpc_port":18142},"data_dir":"auto","mem_limit":"auto","explorer_url":"https://textexplore.tari.com/?json"},"workers":{"api_port":8080,"api_auth":"none","api_token":"","list":[]},"dashboard":{"secure":true,"host":"auto","expose_public_ip":false,"port":"auto","timezone":"auto","auth":{"username":"admin","password":""},"onion":{"enabled":false,"client_auth":true},"control":{"enabled":false},"mode":"dashboard","energy":{"cost_per_kwh":0,"currency":"USD","price_feed":false,"tari_price":0,"xmr_price":0},"hashrate_drop_threshold":50,"hashrate_drop_minutes":10,"tari_required":false,"fail_closed":false,"check_for_updates":true,"data_dir":"auto"},"healthchecks":{"ping_url":""},"telegram":{"bot_token":"","chat_id":"","level":"off","daily_summary_time":"08:00","commands":{"enabled":false}},"notifications":{"webhooks":[],"ntfy":{"url":"","token":""}},"tor":{"data_dir":"auto","auto_heal":true},"network":{"subnet":"172.28.0.0/24","tor_egress_firewall":true},"profile":"balance"},"appliance":{"dashboard":{"host":"pithead","control":{"enabled":true}},"local_miner":{"enabled":true},"tor":{"auto_heal":true}},"materialize":["tari.mode","xvb.enabled","dashboard.tari_required","dashboard.host","local_miner.enabled"],"profiles":{"performance":{"monero.clearnet_initial_sync":true,"tari.clearnet_initial_sync":true,"p2pool.clearnet":true,"network.tor_egress_firewall":false,"xvb.tor":false,"tor.auto_heal":false,"p2pool.stratum_password":"","p2pool.stratum_tls":false,"workers.api_auth":"none","workers.api_token":""},"balance":{"monero.clearnet_initial_sync":false,"tari.clearnet_initial_sync":false,"p2pool.clearnet":false,"network.tor_egress_firewall":true,"xvb.tor":true,"tor.auto_heal":true,"p2pool.stratum_password":"","p2pool.stratum_tls":false,"workers.api_auth":"none","workers.api_token":""},"privacy":{"monero.clearnet_initial_sync":false,"tari.clearnet_initial_sync":false,"p2pool.clearnet":false,"network.tor_egress_firewall":true,"xvb.tor":true,"tor.auto_heal":true,"p2pool.stratum_password":"auto","p2pool.stratum_tls":true,"workers.api_auth":"token","workers.api_token":"auto"}},"runtime":{"low_ram_gb":{"base":3,"monero":5,"tari":6,"miner":3},"pool_tier_hps":{"mini":10000,"main":100000}},"migrations":{"2.1.0":{"v2_absent":[{"path":"tari.mode","value":"local"},{"path":"xvb.enabled","value":true},{"path":"dashboard.tari_required","value":true},{"path":"tor.auto_heal","value":false},{"path":"local_miner.enabled","platform":"appliance","value":false},{"path":"dashboard.host","platform":"appliance","value":"auto"}]}}}
PITHEAD_DEFAULTS_JSON
}

config_platform() {
    if is_appliance; then printf appliance; else printf diy; fi
}

config_defaults() {
    local platform="${1:-$(config_platform)}"
    config_defaults_json | jq --arg platform "$platform" '
        .values * (if $platform == "appliance" then .appliance else {} end)'
}

default_of() {
    config_defaults | jq -r --arg path "${1#.}" 'getpath($path | split(".")) | if . == null then error("unknown default") else . end'
}

control_enabled_default() {
    local config="${1:-$CONFIG_FILE}" client_auth
    [ -n "$(jq -r '.dashboard.auth.password // ""' "$config" 2>/dev/null)" ] || {
        printf false
        return
    }
    if [ "$(normalize_bool "$(jq -r '(.dashboard.onion.enabled // false) | tostring' "$config" 2>/dev/null)")" == "true" ]; then
        client_auth=$(jq -r '(.dashboard.onion // {}) | if has("client_auth") and .client_auth != null then (.client_auth | tostring) else "true" end' "$config" 2>/dev/null)
        [ "$(normalize_bool "$client_auth")" == "true" ] || {
            printf false
            return
        }
    fi
    printf true
}

new_install_defaults() {
    local defaults
    defaults=$(config_defaults)
    config_defaults_json | jq --argjson defaults "$defaults" '
        reduce (.materialize + ["profile"])[] as $path
            ({}; setpath($path | split("."); $defaults | getpath($path | split("."))))'
}

config_get() {
    config_defaults_json | jq -r --arg platform "$(config_platform)" --arg path "${1#.}" --slurpfile cfg "${2:-$CONFIG_FILE}" '
        ($path | split(".")) as $keys
        | (.values * (if $platform == "appliance" then .appliance else {} end) | getpath($keys)) as $default
        | .profiles[$cfg[0].profile // "balance"] as $profile
        | (if $profile | has($path) then $profile[$path] else $default end) as $fallback
        | $cfg[0] | getpath($keys) | if . == null then $fallback else . end'
}

config_vars() {
    local pair jq_program="" jq_vars
    for pair in "$@"; do
        jq_program+="${jq_program:+,}@sh \"${pair%%=*}=\(${pair#*=} | tostring)\""
    done
    jq_vars=$(jq -r "$jq_program" "$CONFIG_FILE") || return 1
    eval "$jq_vars"
}
