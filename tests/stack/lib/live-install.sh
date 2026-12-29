#!/usr/bin/env bash
set -euo pipefail

state="${2:?usage: live-install.sh plant|verify STATE_DIR}"
unit_dir=/etc/systemd/system
containers=(monerod tari p2pool dashboard)
image=alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
units=(pithead-control.service pithead-control.path pithead-egress.service pithead-egress.timer
    pithead-egress-check.service pithead-egress-sync.service pithead-egress-sync.path
    pithead-lan-guard.service pithead-lan-hold.service pithead-lan-check.service pithead-lan.timer
    pithead-address-watch.service)

unit_sums() {
    find "$unit_dir" -maxdepth 1 -type f -name 'pithead*' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
}

container_state() {
    docker inspect -f '{{.Name}} {{.Id}} {{.State.Running}} {{.State.StartedAt}}' "${containers[@]}"
}

case "${1:-}" in
plant)
    mkdir -p "$state"
    for u in "${units[@]}"; do
        [ ! -e "$unit_dir/$u" ] || {
            echo "live-install: $unit_dir/$u already exists; this is for a disposable host" >&2
            exit 1
        }
        printf '[Unit]\nDescription=planted live unit %s\n' "$u" | sudo tee "$unit_dir/$u" >/dev/null
    done
    for c in "${containers[@]}"; do
        docker run -d --name "$c" "$image" sh -c 'seq 2000000; echo log-done; sleep 7200' >/dev/null
    done
    for c in "${containers[@]}"; do
        for ((i = 0; ; i++)); do
            [ "$(docker logs --tail 1 "$c" 2>&1)" != log-done ] || break
            [ "$i" -lt 120 ] || { echo "live-install: $c never filled its log" >&2 && exit 1; }
            sleep 1
        done
        printf '%s: %s log bytes\n' "$c" "$(docker logs "$c" 2>&1 | wc -c)"
    done
    unit_sums >"$state/units.before"
    container_state >"$state/containers.before"
    echo "== unit checksums before =="
    cat "$state/units.before"
    ;;
verify)
    echo "== unit checksums after =="
    unit_sums | tee "$state/units.after"
    diff "$state/units.before" "$state/units.after"
    container_state | diff "$state/containers.before" -
    echo "live-install: ${#units[@]} units unchanged, ${#containers[@]} containers still running since the start"
    ;;
*)
    echo "usage: live-install.sh plant|verify STATE_DIR" >&2
    exit 2
    ;;
esac
