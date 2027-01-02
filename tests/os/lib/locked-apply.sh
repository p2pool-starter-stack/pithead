# shellcheck shell=bash
locked_apply() {
    local log=$1
    shift
    (
        flock -w 300 9 || {
            echo 'the mutation lock stayed busy, so the configuration was not changed' >&2
            exit 75
        }
        "$@" >"$log.next" || exit 1
        cp "$log.next" config.json || exit 1
        PITHEAD_LOCK_HELD=$$ ./pithead apply -y >"$log" 2>&1
    ) 9>>.pithead.lock
}
