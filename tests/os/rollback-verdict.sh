# shellcheck shell=bash
# shellcheck source=tests/os/lib/redact-addr.sh
source "${BASH_SOURCE[0]%/*}/lib/redact-addr.sh"

rollback_blocking_check() {
    local json="$1" path="$2" needle="$3"
    [ "$path" = . ] && path=
    if ! printf '%s' "$json" | jq -e "($path.blocking // []) | map(select(type == \"string\" and length > 0)) | length > 0" >/dev/null 2>&1; then
        printf 'blocking list is empty or absent'
        return 1
    fi
    if ! printf '%s' "$json" | jq -e --arg n "$needle" "$path.blocking | any(type == \"string\" and contains(\$n))" >/dev/null 2>&1; then
        printf 'blocking does not name "%s": %s' "$needle" "$(printf '%s' "$json" | jq -c "$path.blocking" | os_redact_addr | os_redact_net | LC_ALL=C tr -c '[:print:]' ' ' | cut -c1-200)"
        return 1
    fi
}

rollback_verdict_check() {
    if ! printf '%s' "$1" | jq -e '.verdict.outcome == "rolled_back"' >/dev/null 2>&1; then
        printf 'verdict outcome is %s, not rolled_back' "$(printf '%s' "$1" | jq -r '.verdict.outcome // "absent"' 2>/dev/null || echo unreadable)"
        return 1
    fi
    rollback_blocking_check "$1" .verdict "$2"
}

rollback_banner_served() {
    local deadline=$(($(date +%s) + ${2:-0}))
    while :; do
        dashboard_curl -sSk -m 20 "https://$1/static/system/osverdict.mjs" 2>/dev/null | grep -F 'Blocked by: ' >/dev/null && return 0
        [ "$(date +%s)" -lt "$deadline" ] || return 1
        sleep 10
    done
}

_rollback_evidence_read() {
    local left=$(($1 - SECONDS)) out rc=0
    printf '\n== %s\n' "$2"
    [ "$left" -gt 0 ] || {
        echo 'not collected: the evidence deadline has passed'
        return 0
    }
    [ "$left" -le 60 ] || left=60
    out=$(
        SSH_TIMEOUT="$left" _ssh "$3" 2>&1
        rc=$?
        printf '.'
        exit "$rc"
    ) || rc=$?
    out=${out%.}
    if [ "$rc" != 0 ]; then
        case "$out" in *$'\n'*) out=${out%$'\n'*} ;; *) out="" ;; esac
    fi
    printf '%s\n' "$out" | os_redact_addr | os_redact_net
    [ "$rc" != 124 ] || printf '\nread stopped after %ss\n' "$left"
}

rollback_evidence() {
    local dest="$1" deadline=$((SECONDS + ${ROLLBACK_EVIDENCE_TIMEOUT:-180}))
    {
        _rollback_evidence_read "$deadline" "verdict" "cat /data/pithead/data/control/results/os-update-state.json"
        _rollback_evidence_read "$deadline" "in-flight" "cat /data/pithead/data/os-update/in-flight.json"
        _rollback_evidence_read "$deadline" "grubenv" "grub-editenv /boot/efi/grub/grubenv list"
        _rollback_evidence_read "$deadline" "pithead-boot journal (previous boot)" "journalctl -u pithead-boot -b -1 -o short-unix --no-pager"
        _rollback_evidence_read "$deadline" "pithead-boot journal (this boot)" "journalctl -u pithead-boot -b 0 -o short-unix --no-pager"
        _rollback_evidence_read "$deadline" "doctor" "cd /data/pithead && PITHEAD_ENGINE=podman ./pithead doctor --json"
    } >"$dest" 2>&1 || true
}
