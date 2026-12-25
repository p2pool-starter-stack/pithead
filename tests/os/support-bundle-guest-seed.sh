#!/usr/bin/env bash
set -euo pipefail
trap 'echo "seed script error at line $LINENO" >&2' ERR
tag="$1" action="$2"
envf="${SBPROOF_ENV:-/data/pithead/.env}"
unit_file="${SBPROOF_RUN:-/run}/sbproof-monerod-unit"
env_value() { grep -E "^$1=" "$envf" | tail -n1 | cut -d= -f2- | tr -d "\"'"; }
tordir=$(env_value TOR_DATA_DIR)
cdir=$(env_value CADDY_LOG_DIR)
caddy_file="$cdir/access-sbproof-$tag.log"
case "$action" in
window)
    wallet="4$(printf 'B%.0s' $(seq 1 94))"
    onion="$(printf 'a%.0s' $(seq 1 56)).onion"
    torkey="sbproofkey-$tag" token="sbproof-token-$tag" login="sbproof-login-$tag" cookie="sbproof-cookie-$tag"
    ctrmark="sbproof-ctr-$tag" ctrlogin="sbproof-ctrlogin-$tag"
    printf 'CANARY %s\n' "$wallet" "$onion" "$torkey" "$token" "$login" "$cookie" "$ctrlogin"
    torunit=$(podman inspect tor --format '{{index .Config.Labels "PODMAN_SYSTEMD_UNIT"}}' 2>/dev/null || true)
    case "$torunit" in "" | "<no value>") torunit=tor.service ;; esac
    printf 'sbproof-before-%s\n' "$tag" | systemd-cat -t sbproof
    sleep 2
    since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    sleep 1
    printf 'sbproof-in-%s wallet %s --http-access-token %s --rpc-login %s onion %s\n' "$tag" "$wallet" "$token" "$login" "$onion" | systemd-cat -t sbproof
    podman exec tor sh -c "echo '$ctrmark --rpc-login $ctrlogin' >/proc/1/fd/1"
    printf 'TorKey %s\nGuard in=sbproof bridge_addr=%s\n' "$torkey" "$torkey" >>"$tordir/state"
    printf '{"ts":%s,"request":{"uri":"/api/%s","headers":{"Cookie":["%s"],"User-Agent":["sbproof"]}},"resp_headers":{"Set-Cookie":["%s"]}}\n' \
        "$(date -u +%s)" "$token" "$cookie" "$cookie" >"$caddy_file"
    journalctl --sync
    seen=$(journalctl -t sbproof --no-pager -o cat)
    [[ "$seen" == *"sbproof-before-$tag"* && "$seen" == *"$token"* ]] || {
        echo "seed check failed: journal line before or inside the window" >&2
        exit 11
    }
    in_unit=no in_podman=no jsince="$(date -u -d "$since" '+%Y-%m-%d %H:%M:%S') UTC"
    for _ in $(seq 1 10); do
        journalctl --sync
        grep -qF -- "$ctrmark" < <(journalctl -u "$torunit" --since "$jsince" --no-pager -o cat 2>/dev/null) && in_unit=yes
        grep -qF -- "$ctrmark" < <(podman logs --since "$since" tor 2>&1) && in_podman=yes
        if [ "$in_unit" = yes ] || [ "$in_podman" = yes ]; then break; fi
        sleep 1
    done
    printf 'CTRDIAG unit=%s driver=%s unit_journal=%s podman_logs=%s\n' "$torunit" \
        "$(podman inspect tor --format '{{.HostConfig.LogConfig.Type}}' 2>/dev/null || echo unknown)" "$in_unit" "$in_podman"
    [ "$in_unit" = yes ] || [ "$in_podman" = yes ] || {
        echo "seed check failed: container log line (unit $torunit)" >&2
        exit 12
    }
    for _ in 1 2 3 4 5; do
        grep -qF -- "$torkey" "$tordir/state" && break
        printf 'TorKey %s\nGuard in=sbproof bridge_addr=%s\n' "$torkey" "$torkey" >>"$tordir/state"
    done
    grep -qF -- "$torkey" "$tordir/state" || {
        echo "seed check failed: Tor state line (dir=$tordir, $(ls -ld "$tordir/state" 2>&1))" >&2
        exit 13
    }
    grep -qF -- "$cookie" "$caddy_file" || {
        echo "seed check failed: Caddy line" >&2
        exit 14
    }
    sleep 1
    until=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    sleep 2
    printf 'sbproof-after-%s\n' "$tag" | systemd-cat -t sbproof
    journalctl --sync
    seen=$(journalctl -t sbproof --no-pager -o cat)
    [[ "$seen" == *"sbproof-after-$tag"* ]] || {
        echo "seed check failed: journal line after the window" >&2
        exit 15
    }
    printf 'WINDOW %s %s\n' "$since" "$until"
    ;;
cleanup)
    podman kill -s CONT tor >/dev/null 2>&1 || true
    rm -f "$caddy_file"
    if [ -f "$tordir/state" ]; then
        tmp=$(mktemp "$tordir/state.sbproof.XXXXXX")
        frc=0
        grep -vF -- "sbproofkey-$tag" "$tordir/state" >"$tmp" || frc=$?
        if [ "$frc" -gt 1 ]; then
            rm -f "$tmp"
            echo "cleanup failed: the Tor state filter exited $frc; the state file is unchanged" >&2
            exit 21
        fi
        if ! { chown --reference="$tordir/state" "$tmp" && chmod --reference="$tordir/state" "$tmp" && mv -f "$tmp" "$tordir/state"; }; then
            rm -f "$tmp"
            echo "cleanup failed: the filtered Tor state could not replace the original" >&2
            exit 22
        fi
    fi
    ;;
reseed-tor-state)
    grep -qF -- "sbproofkey-$tag" "$tordir/state" || printf 'TorKey sbproofkey-%s\nGuard in=sbproof bridge_addr=sbproofkey-%s\n' "$tag" "$tag" >>"$tordir/state"
    ;;
tor-state-probe)
    printf 'state modified %s, now %s, seeded lines %s, size %s, tor %s\n' "$(stat -c %y "$tordir/state")" "$(date '+%F %T.%N %z')" "$(grep -c "sbproofkey-$tag" "$tordir/state" || true)" "$(stat -c %s "$tordir/state")" "$(podman inspect tor --format '{{.State.Status}}')"
    ;;
wedge-tor) podman kill -s STOP tor ;;
release-tor)
    podman kill -s CONT tor
    for _ in $(seq 1 60); do
        podman exec tor /usr/local/bin/tor-healthcheck.sh >/dev/null 2>&1 && exit 0
        sleep 5
    done
    exit 1
    ;;
has-monerod) [ -n "$(podman ps -q --filter name=^monerod$)" ] ;;
stop-monerod)
    unit=$(podman inspect monerod --format '{{index .Config.Labels "PODMAN_SYSTEMD_UNIT"}}')
    echo "$unit" >"$unit_file"
    if [ -n "$unit" ] && [ "$unit" != "<no value>" ]; then systemctl stop "$unit"; else podman stop -t 10 monerod; fi
    ;;
start-monerod)
    unit=$(cat "$unit_file" 2>/dev/null || true)
    if [ -n "$unit" ] && [ "$unit" != "<no value>" ]; then systemctl start "$unit"; else podman start monerod >/dev/null; fi
    for _ in $(seq 1 30); do
        [ -n "$(podman ps -q --filter name=^monerod$)" ] && exit 0
        sleep 2
    done
    exit 1
    ;;
*) exit 2 ;;
esac
