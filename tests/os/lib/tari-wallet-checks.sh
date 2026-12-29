# shellcheck shell=bash
tari_wallet_pid1_is_init() { case "$1" in podman-init | catatonit | docker-init) return 0 ;; *) return 1 ;; esac }
tari_wallet_stop_ok() {
    [ "$1" -eq 0 ] && [ "$2" -lt 75 ] && [ "$3" = false ]
}
tari_wallet_stop_graceful() {
    [ "$1" = 0 ]
}

tari_wallet_image_is_pinned() {
    [ "$2" = "${3##*@}" ] || { [ -z "$2" ] && [ "$1" = "$3" ]; }
}

tari_wallet_use_image() {
    local shipped_image pin_log
    shipped_image=$(_ssh "grep -o 'ghcr.io/tari-project/minotari_console_wallet:[^ ]*' /data/pithead/docker-compose.yml" 2>/dev/null | tr -d '\r\n')
    if [ "$shipped_image" != "$1" ]; then
        info "Tari wallet: the guest's compose ships '${shipped_image:-unknown}'; recreating the wallet with the pinned image (#2919)"
        pin_log=$(_ssh "cd /data/pithead && printf 'services:\n  tari-wallet:\n    image: %s\n    stop_grace_period: 1m\n    cap_add: [KILL]\n' '$1' >/tmp/tari-wallet-pin.yml && up() { docker compose -f docker-compose.yml -f /tmp/tari-wallet-pin.yml up -d --no-deps tari-wallet; } && { up || { sleep 10; up; }; } 2>&1") || {
            bad "Tari wallet: could not recreate the wallet with the pinned image (#2919)"
            printf '%s\n' "$pin_log" | tail -n 15 | os_redact_addr | sed 's/^/     | /'
        }
    fi
}
