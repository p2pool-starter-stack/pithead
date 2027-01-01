# shellcheck shell=bash disable=SC2034,SC2154
: "${OS_RUN_SUITE:?source via the suite runner}"

_recovery_firstboot_session() { # sets the caller's jar
    local found="" tries=0
    while [ -z "$found" ] && [ "$tries" -lt 40 ]; do
        found=$(tail -c "+$(($1 + 1))" "$SERIAL" | tr -d '\r' | grep -oE 'pit-[A-Z0-9]{6}' | tail -1)
        [ -n "$found" ] || sleep 3
        tries=$((tries + 1))
    done
    [ -n "$found" ] && _wait_setup_page 180 && mkdir -p "$HOST_SCRATCH" && jar=$(mktemp "$HOST_SCRATCH/recovery-jar.XXXXXX") || return 1
    curl -fsSk -c "$jar" -d "token=$found" "https://$ip/auth" -o /dev/null && grep -q wizard_session "$jar" || {
        rm -f "$jar"
        return 1
    }
}

_recovery_wizard_restore() {
    local jar="$1" until=$((SECONDS + 900)) card="" code rc=1
    code=$(curl -sSk --max-time 120 -b "$jar" -F "archive=@$RECOVERY_ARCHIVE" -F "passphrase=$RECOVERY_PASS" \
        "https://$ip/submit-restore" -o /dev/null -w '%{http_code}')
    [ "$code" = 200 ] || printf 'recovery restore upload: HTTP %s\n' "$code" >&2
    while [ "$code" = 200 ] && [ "$SECONDS" -lt "$until" ]; do
        card=$(curl -sSk --max-time 5 -b "$jar" "https://$ip/api/handoff") || card=""
        [[ "$card" != *'"password"'* ]] || break
        sleep 5
    done
    if [[ "$card" == *'"password"'* ]] && curl -fsSk --max-time 5 -b "$jar" -X POST "https://$ip/handoff-ack" >/dev/null; then
        rc=0
    fi
    rm -f "$jar"
    return "$rc"
}

_recovery_dashboard_ready() {
    local until=$((SECONDS + 180)) stable_since=0 previous="" current code body
    while [ "$SECONDS" -lt "$until" ]; do
        if _ssh "test \"\$(podman inspect caddy --format '{{.State.Running}} {{.State.Health.Status}}')\" = 'true healthy' && ! podman container exists pithead-wizard"; then
            body=$(curl --noproxy '*' -ksS --max-time 5 -w '\n%{http_code}' "https://$ip/") || body=""
            code=${body##*$'\n'}
            current=$(_ssh "podman inspect caddy --format '{{.Id}} {{.RestartCount}} {{.State.StartedAt}}'") || current=""
            if [ "$code" = 401 ] && [ -n "$current" ] && ! grep -qi 'Pithead setup' <<<"$body"; then
                if [ "$current" != "$previous" ]; then stable_since=$SECONDS; fi
                previous=$current
                [ "$((SECONDS - stable_since))" -lt 60 ] || return 0
            else
                previous=""
            fi
        else
            previous=""
        fi
        sleep 5
    done
    return 1
}
