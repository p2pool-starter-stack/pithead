# shellcheck shell=bash
locked_apply() {
    (
        flock -w 300 9 || {
            echo 'the mutation lock stayed busy, so the configuration was not changed' >&2
            exit 75
        }
        cp "$1" config.json || exit 1
        PITHEAD_LOCK_HELD=$$ ./pithead apply -y >"$2" 2>&1
    ) 9>>.pithead.lock
}
