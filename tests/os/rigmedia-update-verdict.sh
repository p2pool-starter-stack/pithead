# shellcheck shell=bash
rigmedia_update_identity_verdict() {
    jq -e -n --argjson b "${1:-null}" --argjson a "${2:-null}" '
        def present: type == "string" and length > 0;
        ($b | type) == "object" and ($a | type) == "object" and
        $b.role == "rig" and $a.role == "rig" and
        ($b.rig_json | present) and $a.rig_json == $b.rig_json and
        ($b.access_token | present) and $a.access_token == $b.access_token and
        ($b.miner_token | present) and $a.miner_token == $b.miner_token' >/dev/null 2>&1 || return 1
}

rigmedia_update_rig_id_verdict() {
    jq -e -n --argjson b "${1:-null}" --argjson a "${2:-null}" '
        ($b | type) == "object" and ($a | type) == "object" and
        (($a.rig_id // "") | type) == "string" and (($a.rig_id // "") | length) > 0 and
        ((($b.rig_id // "") | type) == "string") and
        ((($b.rig_id // "") == "") or $a.rig_id == $b.rig_id)' >/dev/null 2>&1 || return 1
}

rigmedia_update_rig_id_absent() {
    [ -n "$1" ] && printf '%s' "$1" | jq -e '.rig_id == ""' >/dev/null 2>&1 || return 1
}

rigmedia_update_rig_id_not_yet() {
    local rc=0
    grep -rqE 'rig[_-]id' "${1:-lib/pithead}" --exclude=27-defaults-and-config-validation.sh || rc=$?
    [ "$rc" = 1 ]
}

rigmedia_update_slot() {
    local slot
    slot=$(printf '%s' "$1" | tr ' ' '\n' | sed -n 's/^rauc\.slot=\([AB]\)$/\1/p' | head -1)
    [ -n "$slot" ] || return 1
    printf '%s' "$slot"
}

rigmedia_update_slot_verdict() {
    local before after
    before=$(rigmedia_update_slot "$1") || return 1
    after=$(rigmedia_update_slot "$2") || return 1
    [ "$before" != "$after" ]
}

rigmedia_update_tor_idle() {
    [ "$(printf '%s' "$1" | tr -d '[:space:]')" = "pgrep-rc=1" ]
}

rigmedia_update_committed() {
    local env slot=$2
    env=$(printf '%s' "$1" | tr '\n' ' ')
    case "$slot" in A | B) ;; *) return 1 ;; esac
    case " $env " in *" ${slot}_OK=1 "*) ;; *) return 1 ;; esac
    case " $env " in *" ${slot}_TRY=0 "*) ;; *) return 1 ;; esac
}
