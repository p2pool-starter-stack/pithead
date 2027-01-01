# Quote one operator-supplied systemd Exec= argument; backslash, quote, dollar and percent are
# unit-file syntax, and the caller needs one argument after systemd expands the line.
quadlet_quote_exec_arg() {
    local v="${1//\\/\\\\}"
    v=${v//\"/\\\"}
    v=${v//%/%%}
    v=${v//\$/\$\$}
    printf '"%s"' "$v"
}

quadlet_wallet_deps() {
    case ",$1," in
    *,local_node,*) printf 'After=monerod.service\nRequires=monerod.service' ;;
    esac
}

quadlet_wallet_node() {
    case ",$1," in
    *,local_node,*) printf 'MONERO_NODE_HOST=%s.26 MONERO_RPC_PORT=18081' "$2" ;;
    *) printf '%s %s PAYOUT_NODE_REMOTE=true %s' "$(_qenvq MONERO_NODE_HOST)" "$(_qenvq MONERO_RPC_PORT)" "$(_qenvq PAYOUT_NODE_PROXY)" ;;
    esac
}

quadlet_refuse_control_chars() {
    local envf="$1" key val keys xtrace_was_on=0
    [ -f "$envf" ] || error "render-quadlet: env file not found: $envf"
    keys=$(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$envf" | sort -u) || error "render-quadlet: cannot list the keys of $envf."
    case $- in *x*)
        xtrace_was_on=1
        set +x
        ;;
    esac
    for key in $keys; do
        val=$(
            env_get_file "$envf" "$key"
            printf x
        ) || error "render-quadlet: $key in $envf holds a CR or LF. Refusing to render; no output was created."
        case "$val" in
        *$'\r'* | *$'\n'*) error "render-quadlet: $key in $envf holds a CR or LF, which would forge unit-file lines. Refusing to render; no output was created." ;;
        esac
    done
    [ "$xtrace_was_on" -eq 0 ] || set -x
    for key in PITHEAD_REGISTRY STACK_VERSION; do
        case "${!key:-}" in
        *$'\r'* | *$'\n'*) error "render-quadlet: the $key environment variable holds a CR or LF, which would forge unit-file lines. Refusing to render; no output was created." ;;
        esac
    done
}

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

quadlet_require_compose_images() {
    composef=$(_qenv QUADLET_COMPOSE_FILE)
    composef="${composef:-${QUADLET_COMPOSE_FILE:-$PWD/docker-compose.yml}}"
    [ -f "$composef" ] || error "render-quadlet: upstream image pins come from docker-compose.yml; not found: $composef. Run from the stack directory or set QUADLET_COMPOSE_FILE."
    _qcompose_require caddy
    _qcompose_require docker-proxy
    _qcompose_require docker-control
    case ",$1," in *,local_tari,*) _qcompose_require tari ;; esac
    case ",$1," in *,tari_payout_confirm,*) _qcompose_require tari-wallet ;; esac
}
