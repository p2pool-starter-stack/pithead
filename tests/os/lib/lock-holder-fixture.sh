# shellcheck shell=bash
LOCK_HOLDER=""
hold_lock() {
    local dir=$1 seconds=$2 change=${3:-}
    rm -f "$dir/held" "$dir/released"
    (
        flock -w 10 9 || exit 1
        [ -z "$change" ] || jq "$change" "$dir/config.json" >"$dir/concurrent.json" || exit 1
        : >"$dir/held"
        sleep "$seconds"
        cat "$dir/config.json" >"$dir/released"
        [ -z "$change" ] || cat "$dir/concurrent.json" >"$dir/config.json"
    ) 9>>"$dir/.pithead.lock" &
    LOCK_HOLDER=$!
    for _ in $(seq 120); do
        [ ! -f "$dir/held" ] || return 0
        kill -0 "$LOCK_HOLDER" 2>/dev/null || break
        sleep 0.1
    done
    [ -f "$dir/held" ]
}
