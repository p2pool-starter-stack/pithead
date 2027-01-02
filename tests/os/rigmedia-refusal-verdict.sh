# shellcheck shell=bash
rigmedia_refusal_verdict() {
    jq -e -n --arg want "${1:-}" --argjson b "${2:-null}" --argjson a "${3:-null}" '
        def text: type == "string" and length > 0;
        ($want | length) > 0 and
        ($b | type) == "object" and ($a | type) == "object" and
        ($b.slot | text) and ($b.boot | text) and ($b.marker | text) and
        $a.slot == $b.slot and $a.boot == $b.boot and $a.marker == $b.marker and
        $a.state == "refused" and
        ($a.reason | text) and ($a.reason | contains($want)) and
        ($a.out | text) and ($a.out | contains($want)) and
        $a.staged == 0' >/dev/null 2>&1 || return 1
}

rigmedia_bump_version() {
    local major minor patch
    [[ "${1:-}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 1
    major=$((10#${BASH_REMATCH[1]}))
    minor=$((10#${BASH_REMATCH[2]}))
    patch=$((10#${BASH_REMATCH[3]}))
    printf '%s.%s.%s' "$major" "$minor" "$((patch + 1))"
}

rigmedia_slot_bad() {
    local env slot=$2
    env=$(printf '%s' "$1" | tr '\n' ' ')
    case "$slot" in A | B) ;; *) return 1 ;; esac
    case " $env " in *" ${slot}_OK=0 "*) ;; *) return 1 ;; esac
    case " $env " in *" ${slot}_TRY=0 "*) ;; *) return 1 ;; esac
}

rigmedia_fallback_verdict() {
    jq -e -n --arg slot "${1:-}" --arg marker "${2:-}" --arg from "${3:-}" --arg to "${4:-}" \
        --argjson a "${5:-null}" '
        def text: type == "string" and length > 0;
        ($slot == "A" or $slot == "B") and ($marker | length) > 0 and
        ($from | length) > 0 and ($to | length) > 0 and $from != $to and
        ($a | type) == "object" and
        $a.slot == $slot and $a.marker == $marker and
        $a.state == "rolled_back" and $a.from == $from and $a.to == $to and
        ($a.reason | text) and
        $a.staged == 0' >/dev/null 2>&1 || return 1
}

rigmedia_revoke_verdict() {
    jq -e -n --argjson a "${1:-null}" '
        ($a | type) == "object" and
        $a.old_read == "401" and $a.old_control == "401" and
        $a.new_read == "200" and ($a.new_control == "200" or $a.new_control == "404") and
        $a.rotated == true and
        $a.remove == {status: "removed", release: "released", revoked: true, records: 0}' >/dev/null 2>&1 || return 1
}
