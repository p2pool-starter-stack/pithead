# shellcheck shell=bash
# shellcheck disable=SC2034

POWERCUT_DIED_MAX=3
POWERCUT_CONTAINERS_SEC=420
POWERCUT_RPC_SEC=180
POWERCUT_SYNC_OFFSETS="0 1 3 8 15 30 0 1 3 8 15 60"
POWERCUT_RECOVERY_OFFSETS="5 20 60"
POWERCUT_CONTROL_OFFSETS="0 1 3 8 15 30"
POWERCUT_SCENARIO3_START_LIMIT=5400
POWERCUT_SCENARIO4_START_LIMIT=7200
POWERCUT_CONTROL_END_LIMIT=8400
POWERCUT_GATE_CONTAINERS="p2pool xmrig-proxy"

powercut_offsets() {
    case "$1" in
    unflushed) printf '%s' "$POWERCUT_SYNC_OFFSETS" ;;
    control) printf '%s' "$POWERCUT_CONTROL_OFFSETS" ;;
    recovery) printf '%s' "$POWERCUT_RECOVERY_OFFSETS" ;;
    *) return 1 ;;
    esac
}

powercut_wait_seconds() {
    local offset="$1" elapsed="$2"
    [[ "$offset" =~ ^[0-9]+$ ]] && [[ "$elapsed" =~ ^[0-9]+$ ]] || return 1
    if [ "$elapsed" -ge "$offset" ]; then
        printf '0'
    else
        printf '%s' "$((offset - elapsed))"
    fi
}

powercut_died_verdict() {
    local died="$1"
    if ! [[ "$died" =~ ^[0-9]+$ ]]; then
        printf 'the monerod died-event count is unreadable (read: %s)' "${died:-unreadable}"
        return 1
    fi
    if [ "$died" -gt "$POWERCUT_DIED_MAX" ]; then
        printf 'monerod died %s times in this boot, more than the %s allowed' "$died" "$POWERCUT_DIED_MAX"
        return 1
    fi
    printf 'monerod died %s time(s) in this boot, within the %s allowed' "$died" "$POWERCUT_DIED_MAX"
}

powercut_exit_note() {
    case "$1" in
    78) printf 'exit 78 is the LAN-only guard (#2749), not the #2773 failure' ;;
    "" | *[!0-9]*) printf 'monerod exit code unreadable (read: %s)' "${1:-unreadable}" ;;
    *) printf 'monerod exit code %s' "$1" ;;
    esac
}

powercut_budget_allows() {
    local elapsed="$1" limit="$2"
    [[ "$elapsed" =~ ^[0-9]+$ ]] && [[ "$limit" =~ ^[0-9]+$ ]] && [ "$elapsed" -lt "$limit" ]
}

powercut_control_verdict() {
    local failed_cuts="$1" total="$2" error_line="$3" check="${4:-}" code="${5:-}"
    if ! [[ "$failed_cuts" =~ ^[0-9]+$ ]] || ! [[ "$total" =~ ^[0-9]+$ ]]; then
        printf 'not determined: cut counts unreadable (failed: %s, total: %s)' "${failed_cuts:-unreadable}" "${total:-unreadable}"
        return 0
    fi
    if [ "$failed_cuts" -eq 0 ]; then
        printf 'not reproduced with db-sync-mode=fast: %s of %s cuts recovered' "$total" "$total"
        return 0
    fi
    if [[ "$check" = "monerod died "* ]]; then
        printf 'not reproduced with db-sync-mode=fast: monerod answered get_info but exceeded the died-event bound after %s of %s cuts' "$failed_cuts" "$total"
    elif [[ "$check" = monerod* ]] && [[ "$code" =~ ^[0-9]+$ ]] && [ "$code" -ne 78 ]; then
        printf 'REPRODUCED #2773 with db-sync-mode=fast: monerod failed after %s of %s cuts' "$failed_cuts" "$total"
    else
        printf 'not determined with db-sync-mode=fast: %s of %s cuts failed a check, and no #2773 crash was shown' "$failed_cuts" "$total"
    fi
    printf '; failed check: %s; %s; error line: %s' "${check:-unknown}" "$(powercut_exit_note "$code")" "${error_line:-none captured}"
}

powercut_container_verdict() {
    local gate=" $1 " boot="" name running started code missing="" held="" seen=0 ended=0
    while read -r name running started code; do
        case "$name" in
        "") continue ;;
        boot)
            boot="$running"
            continue
            ;;
        end)
            ended=1
            continue
            ;;
        esac
        seen=$((seen + 1))
        [ "$running" = true ] && continue
        case "$gate" in
        *" $name "*)
            if [[ "$boot" =~ ^[0-9]+$ ]] && [[ "$started" =~ ^[0-9]+$ ]] && [ "$started" -ge "$boot" ]; then
                case "$code" in
                0 | 137 | 143)
                    held="$held$name "
                    continue
                    ;;
                esac
            fi
            ;;
        esac
        missing="$missing$name "
    done
    [ "$ended" = 1 ] && [ "$seen" -gt 0 ] && [[ "$boot" =~ ^[0-9]+$ ]] || return 2
    printf 'missing=%s\nheld=%s\n' "$missing" "$held"
    [ -z "$missing" ]
}
