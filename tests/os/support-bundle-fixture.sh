# shellcheck shell=bash
fixture() {
    local d="$1" rel
    mkdir -p "$d"
    for rel in $SB_PROOF_REQUIRED; do
        mkdir -p "$d/$(dirname "$rel")"
        printf 'content of %s\n' "$rel" >"$d/$rel"
    done
    printf 'line one\nsbproof-in-T x --rpc-login [redacted] y\nline three\n' >"$d/journal/all.log"
    printf '{"service":"monerod","reachable":true}\n' >"$d/status/monerod.json"
    printf 'Guard in=other\n' >"$d/tor/state-guards.txt"
    printf '{"request": {"headers": {"User-Agent": ["sbproof"]}}}\n' >"$d/caddy/access.log"
    mkdir -p "$d/logs"
    for rel in $SB_PROOF_UNITS pithead-extra.timer; do : >"$d/logs/$rel.log"; done
    printf 'tor unit line\n' >"$d/logs/tor.service.log"
    printf 'sbproof-ctr-T --rpc-login [redacted]\n' >"$d/containers/tor.log"
    {
        printf '%s\n' "$SB_PROOF_REQUIRED" containers/tor.log | tr ' ' '\n' | jq -R '{path: ., state: "ok"}'
        for rel in $SB_PROOF_UNITS pithead-extra.timer; do jq -n --arg p "logs/$rel.log" '{path: $p, state: "empty"}'; done
    } | jq -s '{manifest_version: 1, files: (map(if .path == "logs/tor.service.log" then .state = "ok" else . end)), failures: []}' >"$d/manifest.json"
    case "${2:-baseline}" in
    tor-wedged)
        printf 'Guard in=sbproof bridge_addr=[redacted]\n' >"$d/tor/state-guards.txt"
        addfail "$d" tor/control.txt timeout
        ;;
    monerod-stopped)
        printf '{"service":"monerod","reachable":false}\n' >"$d/status/monerod.json"
        addfail "$d" status/monerod.json failed
        ;;
    esac
}

addfail() {
    jq --arg s "$2" --arg t "$3" '.failures += [{step: $s, status: $t}]' "$1/manifest.json" >"$1/manifest.new" && mv "$1/manifest.new" "$1/manifest.json"
}

setstate() {
    jq --arg p "$2" --arg s "$3" '.files |= map(if .path == $p then .state = $s else . end)' "$1/manifest.json" >"$1/manifest.new" && mv "$1/manifest.new" "$1/manifest.json"
}
