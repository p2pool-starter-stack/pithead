#!/usr/bin/env bash
set -uo pipefail
GRAPHROOT=${PITHEAD_OVERLAY_GRAPHROOT:-/data/containers/storage}

plant() {
    local merged layer
    merged=$(podman inspect --format '{{.GraphDriver.Data.MergedDir}}' caddy 2>/dev/null) || merged=""
    if [ -z "$merged" ] || ! mountpoint -q "$merged"; then
        printf 'stack-dirt: the caddy merged dir is not a live mount (%s)\n' "${merged:-unknown}" >&2
        return 1
    fi
    layer=$(dirname "$merged")
    unshare -m bash -c 'mkdir -p /run/stack-dirt && mount --bind "$1" /run/stack-dirt && mkdir /run/stack-dirt/merged/srv && test -d /run/stack-dirt/merged/srv' _ "$layer" || {
        printf 'stack-dirt: could not create the empty directory beneath the mounted merged dir\n' >&2
        return 1
    }
    printf 'stack-dirt: planted an empty srv beneath %s\n' "$merged"
}

residue() {
    local merged found=0
    for merged in "$GRAPHROOT"/overlay/*/merged; do
        [ -d "$merged" ] || continue
        ! mountpoint -q "$merged" || continue
        if [ -n "$(find "$merged" -mindepth 1 -print -quit 2>/dev/null)" ]; then
            printf 'stack-dirt: residue beneath unmounted %s\n' "$merged"
            found=1
        fi
    done
    [ "$found" = 0 ] || return 1
    printf 'stack-dirt: every unmounted merged dir is empty\n'
}

case "${1:-}" in
plant) plant ;;
residue) residue ;;
*)
    printf 'usage: stack-dirt-guest.sh plant|residue\n' >&2
    exit 2
    ;;
esac
