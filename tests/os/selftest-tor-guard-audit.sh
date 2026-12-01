#!/usr/bin/env bash
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
control="$(mktemp -d)"
trap 'rm -rf "$control"' EXIT
mkdir "$control/results"
eval "$(sed -n '/^dropguards_audit() {/,/^}/p;/^other_actions_audit() {/,/^}/p' "$HERE/tor-guard-guest.sh")"
printf '%s\n' '{"status":"applied","action":"tor-history","saturated":false,"ts":200}' >"$control/results/a.json"
printf '%s\n' '{"status":"applied","action":"tor-dropguards","ts":200}' >"$control/results/b.json"
[ "$(dropguards_audit 100)" = 1 ] || {
    echo "dropguards audit must count one rotation" >&2
    exit 1
}
[ "$(other_actions_audit 100)" = 0 ] || {
    echo "a read-only tor-history result must not count as a heal action" >&2
    exit 1
}
printf '%s\n' '{"status":"applied","action":"tor-newnym","ts":200}' >"$control/results/c.json"
[ "$(other_actions_audit 100)" = 1 ] || {
    echo "a tor-newnym result must count as one other action" >&2
    exit 1
}
printf '%s\n' '{"status":"applied","chain":"monero","ts":250}' >"$control/results/d.json"
printf '%s\n' '{"status":"failed","action":"tor-newnym","ts":250}' >"$control/results/e.json"
printf '%s\n' '{"status":"applied","action":"tor-recover","ts":50}' >"$control/results/f.json"
printf '%s\n' '{"status":"failed","action":"tor-dropguards","ts":250}' >"$control/results/g.json"
printf '%s\n' '{"status":"applied","action":"tor-dropguards","ts":50}' >"$control/results/h.json"
[ "$(other_actions_audit 100)" = 1 ] || {
    echo "actionless, rejected and stale results must not count as heal actions" >&2
    exit 1
}
[ "$(dropguards_audit 100)" = 1 ] || {
    echo "rejected and stale rotations must not count" >&2
    exit 1
}
echo "tor-guard-audit self-test: PASS"
