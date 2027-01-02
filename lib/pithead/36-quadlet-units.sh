render_quadlet_units() {
    local envf="$1" outdir="$2"
    quadlet_refuse_control_chars "$envf"
    local -
    { set +x; } 2>/dev/null
    _qenv() { env_get_file "$envf" "$1"; }
    _qenvq() {
        local v
        v=$(env_get_file "$envf" "${2:-$1}")
        v=${v//\\/\\\\}
        v=${v//\"/\\\"}
        v=${v//%/%%}
        printf '"%s=%s"' "$1" "$v"
    }
    # Every emitted unit has run on the bench (render-then-prove): the remote set in the #78
    # spike, the local-node units 2026-07-24, and the payout-wallet units the same day (real
    # throwaway monero wallet; tari view-only wallet on a canonical scalar). A new profile or
    # service starts life refused here until it has a bench run behind it.
    local profiles tor_profiles reg ver prefix subnet composef
    profiles=$(_qenv COMPOSE_PROFILES)
    tor_profiles=$(_qenv TOR_COMPOSE_PROFILES)
    reg=$(_qenv PITHEAD_REGISTRY)
    ver=$(_qenv STACK_VERSION)
    reg="${reg:-${PITHEAD_REGISTRY:-}}"
    ver="${ver:-${STACK_VERSION:-}}"
    [ -n "$reg" ] && [ -n "$ver" ] || error "render-quadlet: PITHEAD_REGISTRY and STACK_VERSION need build provenance or nonempty env-file values."
    prefix=$(_qenv NETWORK_PREFIX)
    subnet=$(_qenv NETWORK_SUBNET)
    composef=$(_qenv QUADLET_COMPOSE_FILE)
    composef="${composef:-${QUADLET_COMPOSE_FILE:-$PWD/docker-compose.yml}}"
    [ -f "$composef" ] || error "render-quadlet: upstream image pins come from docker-compose.yml; not found: $composef. Run from the stack directory or set QUADLET_COMPOSE_FILE."
    _qcompose_image() {
        local img repo
        img=$(awk -v s="  $1:" '$0==s{f=1;next} f&&/^  [a-z]/{f=0} f&&/^    image:/{print $2;exit}' "$composef")
        [ -n "$img" ] || return 1
        repo="${img%%/*}"
        if [ "$repo" = "$img" ]; then
            printf 'docker.io/library/%s' "$img"
        elif [ "$repo" = localhost ] || [[ "$repo" == *.* || "$repo" == *:* ]]; then
            printf '%s' "$img"
        else printf 'docker.io/%s' "$img"; fi
    }
    _qcompose_require() {
        _qcompose_image "$1" >/dev/null || error "render-quadlet: $composef has no image for service $1. Refusing to render; no output was created."
    }
    _qcompose_require caddy
    _qcompose_require docker-proxy
    _qcompose_require docker-control
    case ",$profiles," in *,local_tari,*) _qcompose_require tari ;; esac
    case ",$profiles," in *,tari_payout_confirm,*) _qcompose_require tari-wallet ;; esac
    mkdir -p "$outdir"
    cat >"$outdir/mining.network" <<EOF
[Network]
NetworkName=mining_net
Subnet=$subnet
EOF
    cat >"$outdir/proxy.network" <<EOF
[Network]
NetworkName=proxy_net
EOF

    cat >"$outdir/tor.container" <<EOF
[Unit]
Description=pithead tor
[Container]
ContainerName=tor
Image=$reg/pithead-tor:$ver
Network=mining.network
IP=$prefix.25
Environment=NETWORK_PREFIX=$prefix COMPOSE_PROFILES=$tor_profiles $(_qenvq P2POOL_PORT) $(_qenvq DASHBOARD_ONION_ENABLED) $(_qenvq DASHBOARD_ONION_CLIENT_AUTH)
Volume=$(_qenv TOR_DATA_DIR):/var/lib/tor
Tmpfs=/tmp:size=64m,mode=1777
ReadOnly=true
HealthCmd=/usr/local/bin/tor-healthcheck.sh
HealthInterval=30s
HealthTimeout=10s
HealthRetries=5
HealthStartPeriod=90s
Notify=healthy
[Service]
Restart=always
TimeoutStartSec=infinity
[Install]
WantedBy=multi-user.target
EOF

    # Local-node units, emitted only when their profile is active (bench-proven 2026-07-24).
    # monerod: tor-gated via the same Requires+Notify=healthy edge compose expresses with
    # depends_on service_healthy; healthy = RPC responding, NOT synced (the stack could never
    # cold-start otherwise). tari: the upstream digest-pinned image with pithead's wrapper
    # entrypoint; its config.toml is rendered by inject_service_configs before units start.
    case ",$profiles," in
    *,local_node,*)
        cat >"$outdir/monerod.container" <<EOF
[Unit]
Description=pithead monerod
After=tor.service
Requires=tor.service
[Container]
ContainerName=monerod
Image=$reg/pithead-monero:$ver
Network=mining.network
IP=$prefix.26
Environment=$(_qenvq MONERO_NODE_USERNAME) $(_qenvq MONERO_NODE_PASSWORD) $(_qenvq MONERO_ONION_ADDRESS) $(_qenvq MONERO_PRUNE) $(_qenvq MONERO_CLEARNET_SYNC) $(_qenvq MONERO_PREP_THREADS) $(_qenvq MONERO_OUT_PEERS) NETWORK_PREFIX=$prefix
Volume=$(_qenv MONERO_DATA_DIR):/home/ubuntu/.bitmonero
Volume=/dev/hugepages:/dev/hugepages
Volume=$(_qenv QUADLET_HOST_CONFIG_DIR)/build/monero/bitmonero.conf.template:/home/ubuntu/bitmonero.conf.template:ro
Volume=$(_qenv CLEARNET_STATE_DIR):/clearnet-state:ro
Tmpfs=/tmp:size=64m,mode=1777
PublishPort=$(_qenv MONERO_RPC_BIND):18081:18081
PublishPort=$(_qenv MONERO_ZMQ_BIND):18083:18083
ReadOnly=true
NoNewPrivileges=true
StopTimeout=60
PodmanArgs=--memory $(_qenv MONERO_MEM_LIMIT) --memory-swap $(_qenv MONERO_MEM_LIMIT)
HealthCmd=/usr/local/bin/monerod-healthcheck.sh
HealthInterval=30s
HealthTimeout=5s
HealthRetries=3
HealthStartPeriod=60s
Notify=healthy
[Service]
Restart=always
TimeoutStartSec=infinity
[Install]
WantedBy=multi-user.target
EOF
        ;;
    esac
    case ",$profiles," in
    *,local_tari,*)
        cat >"$outdir/tari.container" <<EOF
[Unit]
Description=pithead tari
After=tor.service
Requires=tor.service
[Container]
ContainerName=tari
Image=$(_qcompose_image tari)
Network=mining.network
IP=$prefix.27
User=1000:1000
DNS=127.0.0.1
Environment=WAIT_FOR_TOR=1 $(_qenvq TARI_CLEARNET_SYNC)
Entrypoint=/var/tari/config/entrypoint.sh
Exec=--disable-splash-screen --non-interactive
Volume=$(_qenv TARI_DATA_DIR):/var/tari/node
Volume=$(_qenv QUADLET_HOST_CONFIG_DIR)/build/tari:/var/tari/config:ro
Volume=$(_qenv CLEARNET_STATE_DIR):/clearnet-state:ro
Tmpfs=/tmp:size=64m,mode=1777
PublishPort=$(_qenv TARI_GRPC_BIND):18142:18142
ReadOnly=true
NoNewPrivileges=true
RunInit=true
StopTimeout=60
PodmanArgs=--memory $(_qenv TARI_MEM_LIMIT) --memory-swap $(_qenv TARI_MEM_LIMIT)
HealthCmd=ps | grep '[m]inotari_node' || exit 1
HealthInterval=30s
HealthTimeout=5s
HealthRetries=3
HealthStartPeriod=120s
Notify=healthy
[Service]
Restart=always
TimeoutStartSec=infinity
[Install]
WantedBy=multi-user.target
EOF
        ;;
    esac
    case ",$profiles," in
    *,payout_confirm,*)
        cat >"$outdir/wallet-rpc.container" <<EOF
[Unit]
Description=pithead wallet-rpc
After=monerod.service
Requires=monerod.service
[Container]
ContainerName=wallet-rpc
Image=$reg/pithead-monero:$ver
Network=mining.network
IP=$prefix.30
Entrypoint=/usr/local/bin/wallet-entrypoint.sh
Environment=$(_qenvq MONERO_NODE_USERNAME) $(_qenvq MONERO_NODE_PASSWORD) MONERO_NODE_HOST=$prefix.26 MONERO_RPC_PORT=18081 WALLET_RPC_USERNAME=wallet $(_qenvq WALLET_RPC_PASSWORD) $(_qenvq MONERO_WALLET_ADDRESS) $(_qenvq PAYOUT_SCAN_HEIGHT)
Volume=pithead-wallet-data:/home/ubuntu/wallets
Volume=$(_qenv MONERO_VIEW_KEY_FILE):/run/secrets/monero_view_key:ro
Tmpfs=/tmp:size=16m,mode=1777
PublishPort=127.0.0.1:18082:18082
ReadOnly=true
DropCapability=all
NoNewPrivileges=true
PodmanArgs=--memory 2g --memory-swap 2g
HealthCmd=/usr/local/bin/wallet-healthcheck.sh
HealthInterval=30s
HealthTimeout=5s
HealthRetries=3
HealthStartPeriod=120s
Notify=healthy
[Service]
Restart=always
TimeoutStartSec=infinity
[Install]
WantedBy=multi-user.target
EOF
        ;;
    esac
    case ",$profiles," in
    *,tari_payout_confirm,*)
        cat >"$outdir/tari-wallet.container" <<EOF
[Unit]
Description=pithead tari-wallet
After=tari.service
Requires=tari.service
[Container]
ContainerName=tari-wallet
Image=$(_qcompose_image tari-wallet)
Network=mining.network
IP=$prefix.31
User=0:0
Entrypoint=/wallet-config/entrypoint.sh
Environment=$(_qenvq TARI_WALLET_ADDRESS) $(_qenvq TARI_BASE_NODE_GRPC_ADDRESS TARI_GRPC_ADDRESS) $(_qenvq TARI_WALLET_BIRTHDAY) $(_qenvq PAYOUT_SCAN_GRACE_SEC) TARI_WALLET_GRPC_BIND=/ip4/0.0.0.0/tcp/18143 WALLET_DIR=/var/tari/wallet
Volume=pithead-tari-wallet-db:/var/tari/wallet
Volume=$(_qenv QUADLET_HOST_CONFIG_DIR)/build/tari-wallet:/wallet-config:ro
Volume=$(_qenv TARI_WALLET_SECRET_FILE):/run/secrets/tari_wallet_secret:ro
Tmpfs=/tmp:size=32m,mode=1777
PublishPort=127.0.0.1:18143:18143
ReadOnly=true
DropCapability=all
AddCapability=CHOWN DAC_OVERRIDE SETUID SETGID KILL
NoNewPrivileges=true
RunInit=true
StopTimeout=60
PodmanArgs=--memory 512m --memory-swap 512m
HealthCmd=/wallet-config/wallet-healthcheck.sh
HealthInterval=30s
HealthTimeout=5s
HealthRetries=3
HealthStartPeriod=120s
Notify=healthy
[Service]
Restart=always
TimeoutStartSec=infinity
[Install]
WantedBy=multi-user.target
EOF
        ;;
    esac
    cat >"$outdir/p2pool.container" <<EOF
[Unit]
Description=pithead p2pool
After=tor.service
Requires=tor.service
[Container]
ContainerName=p2pool
Image=$reg/pithead-p2pool:$ver
Network=mining.network
IP=$prefix.28
Environment=$(_qenvq P2POOL_FLAGS)
Exec=--no-log-file --host $(_qenv MONERO_NODE_HOST) --rpc-port $(_qenv MONERO_RPC_PORT)$([ -z "$(_qenv MONERO_NODE_USERNAME)" ] || printf ' --rpc-login %s' "$(quadlet_quote_exec_arg "$(_qenv MONERO_NODE_USERNAME):$(_qenv MONERO_NODE_PASSWORD)")") --zmq-port $(_qenv MONERO_ZMQ_PORT) --wallet $(_qenv MONERO_WALLET_ADDRESS) --merge-mine tari://$(_qenv TARI_GRPC_ADDRESS) $(_qenv TARI_WALLET_ADDRESS) --onion-address $(_qenv P2POOL_ONION_ADDRESS) --local-api --stratum 0.0.0.0:3333 --p2p 0.0.0.0:$(_qenv P2POOL_PORT) --data-api /stats
Volume=$(_qenv P2POOL_DATA_DIR):/home/ubuntu
Volume=$(_qenv P2POOL_DATA_DIR)/stats:/stats
Volume=/dev/hugepages:/dev/hugepages
Tmpfs=/tmp:size=64m,mode=1777
ReadOnly=true
DropCapability=all
AddCapability=IPC_LOCK SYS_NICE
NoNewPrivileges=true
Ulimit=memlock=-1:-1
PodmanArgs=--memory 4g --memory-swap 4g
HealthCmd=/usr/local/bin/p2pool-healthcheck.sh
HealthInterval=30s
HealthTimeout=5s
HealthRetries=3
HealthStartPeriod=60s
Notify=healthy
[Service]
Restart=always
TimeoutStartSec=infinity
[Install]
WantedBy=multi-user.target
EOF
    cat >"$outdir/xmrig-proxy.container" <<EOF
[Unit]
Description=pithead xmrig-proxy
After=p2pool.service
Wants=p2pool.service
[Container]
ContainerName=xmrig-proxy
Image=$reg/pithead-xmrig-proxy:$ver
Network=mining.network
IP=$prefix.29
Environment=$(_qenvq PROXY_API_PORT) $(_qenvq PROXY_AUTH_TOKEN) $(_qenvq PROXY_STRATUM_PASSWORD) $(_qenvq PROXY_STRATUM_TLS) $(_qenvq PROXY_DONATE_LEVEL)
Exec=-o $(_qenv P2POOL_URL) -u $(_qenv MONERO_WALLET_ADDRESS) -b 0.0.0.0:$(_qenv STRATUM_PORT) -m simple --coin monero --verbose --http-host 0.0.0.0 --http-port $(_qenv PROXY_API_PORT) --http-access-token $(_qenv PROXY_AUTH_TOKEN) --http-no-restricted --donate-level $(_qenv PROXY_DONATE_LEVEL)
Volume=$(_qenv PROXY_TLS_DIR):/tls:ro
Tmpfs=/tmp:size=64m,mode=1777
Tmpfs=/home/ubuntu:size=64m,mode=1777
PublishPort=$(_qenv STRATUM_BIND):$(_qenv STRATUM_PORT):$(_qenv STRATUM_PORT)
ReadOnly=true
DropCapability=all
NoNewPrivileges=true
PodmanArgs=--memory 512m --memory-swap 512m
[Service]
Restart=always
[Install]
WantedBy=multi-user.target
EOF
    cat >"$outdir/caddy.container" <<EOF
[Unit]
Description=pithead caddy
[Container]
ContainerName=caddy
Image=$(_qcompose_image caddy)
Network=host
Environment=$(_qenvq DASHBOARD_PROXY_SECRET)
Volume=$(_qenv QUADLET_CADDYFILE):/etc/caddy/Caddyfile:ro
Volume=pithead-caddy-data:/data
Volume=$(_qenv CADDY_LOG_DIR):/var/log/caddy
Tmpfs=/tmp
Tmpfs=/config
ReadOnly=true
DropCapability=all
AddCapability=NET_BIND_SERVICE
NoNewPrivileges=true
PodmanArgs=--memory 128m --memory-swap 128m
[Service]
Restart=always
[Install]
WantedBy=multi-user.target
EOF

    local proxy_sock
    proxy_sock=$(_qenv QUADLET_ENGINE_SOCK)
    cat >"$outdir/docker-proxy.container" <<EOF
[Unit]
Description=pithead read socket proxy
[Container]
ContainerName=docker-proxy
Image=$(_qcompose_image docker-proxy)
Network=proxy.network
Environment=CONTAINERS=1 LOGS=1
Volume=$proxy_sock:/var/run/docker.sock:ro
Volume=$(_qenv QUADLET_HOST_CONFIG_DIR)/build/socket-proxy/haproxy.cfg.template:/usr/local/etc/haproxy/haproxy.cfg.template:ro
Tmpfs=/run
Tmpfs=/tmp
PublishPort=127.0.0.1:12375:2375
ReadOnly=true
DropCapability=all
NoNewPrivileges=true
PodmanArgs=--memory 128m --memory-swap 128m
[Service]
Restart=always
[Install]
WantedBy=multi-user.target
EOF
    cat >"$outdir/docker-control.container" <<EOF
[Unit]
Description=pithead control socket proxy
[Container]
ContainerName=docker-control
Image=$(_qcompose_image docker-control)
Network=proxy.network
Environment=POST=1 ALLOW_START=1 ALLOW_STOP=1
Volume=$proxy_sock:/var/run/docker.sock:ro
Volume=$(_qenv QUADLET_HOST_CONFIG_DIR)/build/socket-proxy/haproxy.cfg.template:/usr/local/etc/haproxy/haproxy.cfg.template:ro
Tmpfs=/run
Tmpfs=/tmp
PublishPort=127.0.0.1:12376:2375
ReadOnly=true
DropCapability=all
NoNewPrivileges=true
PodmanArgs=--memory 128m --memory-swap 128m
[Service]
Restart=always
[Install]
WantedBy=multi-user.target
EOF

    # Payout env reaches the dashboard only under a payout profile, so the payout-off unit matches its fixture.
    local payout_env=""
    case ",$profiles," in
    *,payout_confirm,*) payout_env=" PAYOUT_CONFIRM_ENABLED=true MONERO_WALLET_RPC_URL=http://127.0.0.1:18082/json_rpc WALLET_RPC_USERNAME=wallet $(_qenvq WALLET_RPC_PASSWORD)" ;;
    esac
    case ",$profiles," in
    *,tari_payout_confirm,*) payout_env="$payout_env TARI_PAYOUT_CONFIRM_ENABLED=true TARI_WALLET_GRPC_ADDRESS=127.0.0.1:18143" ;;
    esac
    # Dashboard-onion values ride on this unit as on compose (#1880/#1853). Display-only; the
    # client keys are never passed in, so the container cannot hand out what opens the onion (#1896).
    cat >"$outdir/dashboard.container" <<EOF
[Unit]
Description=pithead dashboard
[Container]
ContainerName=dashboard
Environment=$(_qenvq PROXY_STRATUM_PASSWORD) $(_qenvq PROXY_STRATUM_TLS) $(_qenvq STRATUM_TLS_FINGERPRINT)
Image=$reg/pithead-dashboard:$ver
Network=host
Environment=$(_qenvq HOST_IP) $(_qenvq TZ DASHBOARD_TZ) $(_qenvq TARI_EXPLORER_URL) $(_qenvq MONERO_NODE_HOST) $(_qenvq MONERO_RPC_URL) $(_qenvq MONERO_NODE_USERNAME) $(_qenvq MONERO_NODE_PASSWORD) $(_qenvq MONERO_PRUNE) $(_qenvq MONERO_CLEARNET_SYNC) $(_qenvq TARI_CLEARNET_SYNC) CLEARNET_STATE_DIR=/clearnet-state $(_qenvq TOR_EGRESS_FIREWALL) $(_qenvq TOR_AUTO_HEAL) $(_qenvq P2POOL_CLEARNET) $(_qenvq P2POOL_URL) $(_qenvq MONERO_WALLET_ADDRESS) $(_qenvq TARI_WALLET_ADDRESS) $(_qenvq STRATUM_PORT) $(_qenvq STRATUM_BIND) $(_qenvq TARI_REQUIRED) $(_qenvq TARI_GRPC_ADDRESS) $(_qenvq XVB_ENABLED) $(_qenvq XVB_TOR_ENABLED) $(_qenvq XVB_DONATION_LEVEL) $(_qenvq DONATION_ENABLED) $(_qenvq DONATION_PERCENT) $(_qenvq DONATION_TOR_ENABLED) PROXY_HOST=$prefix.29 $(_qenvq PROXY_API_PORT) $(_qenvq PROXY_AUTH_TOKEN) DOCKER_PROXY_URL=tcp://127.0.0.1:12375 DOCKER_CONTROL_URL=tcp://127.0.0.1:12376 LOCAL_MONERO_HOST=$prefix.26 MINING_NET_CIDR=$subnet TOR_SOCKS_PROXY=socks5h://$prefix.25:9050${payout_env} $(_qenvq DASHBOARD_CHECK_UPDATES) $(_qenvq DASHBOARD_CONTROL_ENABLED) $(_qenvq DASHBOARD_FAIL_CLOSED) $(_qenvq DASHBOARD_ONION_ENABLED) $(_qenvq DASHBOARD_ONION_ADDRESS) $(_qenvq DASHBOARD_ONION_CLIENT_AUTH) $(_qenvq TELEGRAM_ENABLED)
Environment=$(_qenvq TARI_MODE) $(_qenvq DASHBOARD_PROXY_SECRET)
Volume=$(_qenv P2POOL_DATA_DIR)/stats:/app/stats:ro
Volume=$(_qenv DASHBOARD_DATA_DIR):/data
Volume=$(_qenv CLEARNET_STATE_DIR):/clearnet-state
Volume=$(_qenv CONTROL_DIR)/requests:/control/requests
Volume=$(_qenv CONTROL_DIR)/results:/control/results:ro
Volume=$(_qenv CONTROL_DIR)/audit:/control/audit:ro
Volume=$(_qenv CONTROL_DIR)/masked:/control/masked:ro
Volume=$(_qenv CADDY_LOG_DIR):/access-log:ro
Volume=$(_qenv QUADLET_HOST_CONFIG_DIR)/config.reference.json:/host-config/config.reference.json:ro
Volume=$(_qenv QUADLET_HOST_CONFIG_DIR)/config.core-keys.json:/host-config/config.core-keys.json:ro
Tmpfs=/tmp:size=64m,mode=1777
ReadOnly=true
DropCapability=all
NoNewPrivileges=true
PodmanArgs=--memory 512m --memory-swap 512m
[Service]
Restart=always
[Install]
WantedBy=multi-user.target
EOF

    log "Rendered Quadlet units to $outdir ($(find "$outdir" -maxdepth 1 \( -name '*.container' -o -name '*.network' \) | wc -l | tr -d ' ') files)."
}
