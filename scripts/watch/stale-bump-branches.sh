#!/usr/bin/env bash
set -Eeuo pipefail

[ "$#" -ge 1 ] && [ "$#" -le 2 ] && [[ "$1" =~ ^bot/[a-z0-9]+(-[a-z0-9]+)*-$ ]] || {
    echo "usage: stale-bump-branches.sh bot/<component>- [branch to keep] < git-ls-remote-heads-output" >&2
    exit 2
}

awk -v prefix="$1" -v keep="${2:-}" '
    $2 ~ /^refs\/heads\// {
        b = substr($2, 12)
        if (index(b, prefix) != 1 || b == keep) next
        v = substr(b, length(prefix) + 1)
        if (v ~ /^v?[0-9][0-9A-Za-z.+-]*$/) print b
    }'
