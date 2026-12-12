# shellcheck shell=bash

# $1 = monerod height read, then flushed to disk, before the cut; $2 = height read after it
# Prints the verdict on stdout; exit 0 = at or above the persisted height, 1 = otherwise.
m10_height_verdict() {
    local before="$1" after="$2"
    if ! [[ "$before" =~ ^[0-9]+$ ]]; then
        printf 'could not read a persisted monerod height before the cut (read: %s)' "${before:-unreadable}"
        return 1
    fi
    if ! [[ "$after" =~ ^[0-9]+$ ]]; then
        printf 'monerod RPC unreadable after the cut (persisted before: %s, after: %s)' "$before" "${after:-unreadable}"
        return 1
    fi
    if [ "$after" -lt "$before" ]; then
        printf 'monerod LOST %s persisted blocks across the cut (persisted before: %s, after: %s)' \
            "$((before - after))" "$before" "$after"
        return 1
    fi
    printf 'monerod reports height %s, at or past the persisted pre-cut height %s' "$after" "$before"
}
