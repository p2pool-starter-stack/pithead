# shellcheck shell=bash
HEALTHGATE_SERIAL_PROGRESS='Pithead is still starting ('
HEALTHGATE_SERIAL_FALLBACK='of about 16 minutes). Leave it powered on: if an update never becomes healthy, the machine goes back to the previous version by itself.'
healthgate_serial_progress_seen() {
    [ -r "$1" ] && [[ $2 =~ ^[0-9]+$ ]] || return 2
    tail -c "+$(($2 + 1))" "$1" | awk -v progress="$HEALTHGATE_SERIAL_PROGRESS" -v fallback="$HEALTHGATE_SERIAL_FALLBACK" \
        'index($0, progress) && index($0, fallback) { seen = 1 } END { exit !seen }' || return 1
}
