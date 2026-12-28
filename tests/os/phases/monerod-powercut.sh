# shellcheck shell=bash
: "${OS_RUN_SUITE:?source via the suite runner}"
_powercut_informational_on() {
    POWERCUT_SAVED_OK=$(declare -f ok)
    POWERCUT_SAVED_BAD=$(declare -f bad)
    ok() { printf '     (informational) %s\n' "$*"; }
    bad() { printf '     (informational, not a failure) %s\n' "$*"; }
}
_powercut_informational_off() {
    eval "$POWERCUT_SAVED_OK"
    eval "$POWERCUT_SAVED_BAD"
}
_powercut_guest_started() {
    local p sa
    p=$(podman inspect "$1" --format '{{.State.StartedAt.Unix}}' 2>/dev/null)
    case "$p" in
    "" | *[!0-9]*)
        p=0
        sa=$(podman inspect "$1" --format '{{.State.StartedAt}}' 2>/dev/null | cut -d" " -f1-3)
        [ -z "$sa" ] || p=$(date -d "$sa" +%s 2>/dev/null || echo 0)
        ;;
    esac
    printf '%s' "$p"
}
_powercut_started() {
    # shellcheck disable=SC2034
    local SSH_TIMEOUT=20
    _ssh "$(declare -f _powercut_guest_started)"'
p=$(_powercut_guest_started monerod)
n=$(date +%s); u=$(cut -d. -f1 /proc/uptime)
printf "%s %s %s\n" "$p" "$n" "$((n - u))"' 2>/dev/null | tr -d '\r'
}
_powercut_died() {
    local count
    count=$(_ssh 'b=$(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))
ev=$(podman events --stream=false --since "$b" --filter container=monerod --filter event=died --format "{{.Time}}" 2>/dev/null) || exit 1
printf "%s\n" "$ev" | grep -c . || true' 2>/dev/null) || count=unreadable
    printf '%s' "$count" | tr -d '\r\n'
}
_powercut_exit_code() {
    # shellcheck disable=SC2034
    local SSH_TIMEOUT=20
    local code
    code=$(_ssh 'b=$(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))
ev=$(podman events --stream=false --since "$b" --filter container=monerod --filter event=died --format "{{.ContainerExitCode}}" 2>/dev/null) || exit 1
if [ -n "$ev" ]; then
    printf "%s\n" "$ev" | tail -n 1
    exit 0
fi
s=$(podman inspect monerod --format "{{.State.Running}} {{.State.ExitCode}} {{.State.StartedAt}}" 2>/dev/null) || exit 1
set -- $s
[ "$1" = false ] || exit 0
at=$(date -d "$3 $4 $5" +%s 2>/dev/null) || exit 1
[ "$at" -lt "$b" ] || printf "%s\n" "$2"' 2>/dev/null) || code=unreadable
    printf '%s' "$code" | tr -d '\r\n'
}
_powercut_evidence() {
    _monerod_evidence
    printf '     --- monerod power-cut evidence (#4765) ---\n'
    _ssh 'echo "inspect: $(podman inspect monerod --format "exit-code={{.State.ExitCode}} running={{.State.Running}}" 2>&1)"
echo "state-error: $(podman inspect monerod --format "{{.State.Error}}" 2>&1)"
echo "-- first died event of this boot --"
b=$(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))
podman events --stream=false --since "$b" --filter container=monerod --filter event=died --format "{{.Time}} {{.Name}} exit={{.ContainerExitCode}}" 2>&1 | head -n 1
d=$(podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/.bitmonero\"}}{{.Source}}{{end}}{{end}}" 2>/dev/null)
echo "-- findmnt of the data mount --"
findmnt -no TARGET,FSTYPE,OPTIONS --target "${d:-/data/pithead/data/monero}" 2>&1' 2>/dev/null |
        tr -d '\r' | os_redact_addr | sed 's/^/     | /'
    printf '     | %s\n' "$(powercut_exit_note "$(_powercut_exit_code)")"
}
_powercut_error_line() {
    # shellcheck disable=SC2034
    local SSH_TIMEOUT=20
    local log
    if ! log=$(_ssh 'podman logs --tail 80 monerod 2>&1' 2>/dev/null) || [ -z "$log" ]; then
        printf 'monerod log unreadable'
        return 0
    fi
    printf '%s\n' "$log" | tr -d '\r' | awk '
/New log categories/ { next }
{ hit = tolower($0) ~ /error|fail|refus|corrupt|mdb_/ }
/^[0-9-]+ [0-9:.]+[ \t]+[A-Z][ \t]/ { if ($3 ~ /^[EF]$/) last = $0; else if ($3 == "W" && hit) warn = $0; next }
hit || /: line [0-9]+: / { last = $0 }
END { if (last == "") last = warn; if (last != "") print last }' | os_redact_addr | head -c 400
}
_powercut_cut() {
    local offset="$1" label="$2" fresh="${3:-1}" deadline line s="" n="" b="" t0 wait_s floor
    floor=0
    if [ "$fresh" = 1 ]; then
        floor=$(_ssh 'date +%s' 2>/dev/null | tr -d '\r\n')
        [[ "$floor" =~ ^[0-9]+$ ]] || {
            bad "$label: could not read the guest clock before restarting monerod"
            return 1
        }
        _ssh 'podman restart -t 0 monerod' >/dev/null 2>&1 || {
            bad "$label: could not restart monerod to time the cut from a fresh start"
            _powercut_evidence
            return 1
        }
    fi
    deadline=$(($(date +%s) + 300))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        line=$(_powercut_started)
        read -r s n b <<<"$line"
        if [[ "$s" =~ ^[0-9]+$ ]] && [[ "$b" =~ ^[0-9]+$ ]] && [ "$s" -gt 0 ] && [ "$s" -ge "$b" ] && [ "$s" -ge "$floor" ]; then
            break
        fi
        s=""
        sleep 1
    done
    if [ -z "$s" ]; then
        bad "$label: monerod's container never started in this boot, so there was nothing to time the cut from"
        _powercut_evidence
        return 1
    fi
    t0=$(date +%s)
    wait_s=$(powercut_wait_seconds "$offset" "$((n - s))") || wait_s=0
    [ "$wait_s" -eq 0 ] || sleep "$wait_s"
    virsh destroy "$VM" >/dev/null 2>&1 || {
        bad "$label: could not cut power"
        return 1
    }
    info "$label: power cut $((n - s + $(date +%s) - t0)) s after monerod's container start (target offset $offset s)"
}
_powercut_restore() {
    sleep 3
    virsh start "$VM" >/dev/null 2>&1 || {
        bad "$1: could not restore power"
        return 1
    }
    _wait_new_boot "$2" 300 || {
        bad "$1: BRICKED — no boot after the power cut (disqualifying)"
        return 1
    }
}
_powercut_container_states() {
    # shellcheck disable=SC2034
    local SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}"
    {
        declare -f _powercut_guest_started
        cat <<'GUEST'
    n=$(date +%s)
    printf 'boot %s\n' "$((n - $(cut -d. -f1 /proc/uptime)))"
    for c in "$@"; do
        r=$(podman inspect "$c" --format '{{.State.Running}}' 2>/dev/null) || r=absent
        e=$(podman inspect "$c" --format '{{.State.ExitCode}}' 2>/dev/null) || e=none
        printf '%s %s %s %s\n' "$c" "${r:-absent}" "$(_powercut_guest_started "$c")" "${e:-none}"
    done
    echo end
GUEST
    } | _ssh "bash -s -- $1" 2>/dev/null | tr -d '\r'
}
_powercut_recovered() {
    # shellcheck disable=SC2034
    local SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-20}"
    local label="$1" names_before="$2" deadline height="" died verdict cstate="" cverdict="" crc=2 held missing
    deadline=$(($(date +%s) + POWERCUT_CONTAINERS_SEC))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        cstate=$(_powercut_container_states "$names_before")
        crc=0
        cverdict=$(powercut_container_verdict "$POWERCUT_GATE_CONTAINERS" <<<"$cstate") || crc=$?
        [ "$crc" -eq 0 ] && break
        sleep 10
    done
    if [ "$crc" -ne 0 ]; then
        missing=$(sed -n 's/^missing=//p' <<<"$cverdict")
        [ "$crc" -eq 2 ] && missing="container state unreadable"
        POWERCUT_FAIL_CHECK="containers did not return (missing: ${missing% })"
        case " $missing " in *" monerod "*) POWERCUT_FAIL_CHECK="monerod did not return (missing: ${missing% })" ;; esac
        bad "$label: not every container returned within $POWERCUT_CONTAINERS_SEC s (missing: ${missing:-none}; state: $(tr '\n' ';' <<<"${cstate:-none}"))"
        _powercut_evidence
        return 1
    fi
    held=$(sed -n 's/^held=//p' <<<"$cverdict")
    [ -z "$held" ] || held=" (${held% } started in this boot, then held stopped by the dashboard sync gate)"
    ok "$label: every container returned within $POWERCUT_CONTAINERS_SEC s$held"
    deadline=$(($(date +%s) + POWERCUT_RPC_SEC))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        height=$(_monerod_height)
        [ -n "$height" ] && break
        sleep 5
    done
    if [ -z "$height" ]; then
        POWERCUT_FAIL_CHECK='monerod did not answer get_info'
        bad "$label: monerod did not answer get_info within a further $POWERCUT_RPC_SEC s (#2773)"
        _powercut_evidence
        return 1
    fi
    ok "$label: monerod answers get_info (height $height)"
    died=$(_powercut_died)
    if verdict=$(powercut_died_verdict "$died"); then
        ok "$label: $verdict"
    else
        POWERCUT_FAIL_CHECK=$verdict
        bad "$label: $verdict"
        _powercut_evidence
        return 1
    fi
}
_powercut_cycle() {
    local before
    POWERCUT_FAIL_STAGE='boot-id'
    before=$(_boot_id) || {
        bad "$2: could not read the boot id before the power cut"
        return 1
    }
    POWERCUT_FAIL_STAGE='cut'
    _powercut_cut "$1" "$2" || return 1
    POWERCUT_FAIL_STAGE='restore'
    _powercut_restore "$2" "$before" || return 1
    POWERCUT_FAIL_STAGE='recovery'
    _powercut_recovered "$2" "$3"
}
_powercut_scenario_unflushed() {
    local off n=0
    info "scenario 1 — cuts without a flush, offsets: $(powercut_offsets unflushed)"
    for off in $(powercut_offsets unflushed); do
        n=$((n + 1))
        _powercut_cycle "$off" "S1.$n" "$1" || return 1
    done
}
_powercut_scenario_recovery() {
    local off before n=0 label
    info "scenario 2 — cuts during recovery, offsets into each following boot: $(powercut_offsets recovery)"
    before=$(_boot_id) || {
        bad "S2: could not read the boot id before the first power cut"
        return 1
    }
    _powercut_cut 8 "S2.0" || return 1
    for off in $(powercut_offsets recovery); do
        n=$((n + 1))
        label="S2.$n"
        _powercut_restore "$label" "$before" || return 1
        before=$(_boot_id) || {
            bad "$label: could not read the boot id of the boot to be cut"
            return 1
        }
        _powercut_cut "$off" "$label" 0 || return 1
    done
    _powercut_restore "S2.final" "$before" || return 1
    _powercut_recovered "S2.final" "$1"
}
_powercut_control_apply() {
    local src tries=0
    src=$(_ssh 'podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/.bitmonero\"}}{{.Source}}{{end}}{{end}}"' 2>/dev/null | tr -d '\r\n')
    [ -n "$src" ] || {
        printf 'the monerod data mount is unreadable'
        return 1
    }
    _ssh 'tpl=$(podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/bitmonero.conf.template\"}}{{.Source}}{{end}}{{end}}")
[ -f "$tpl" ] || exit 2
if ! grep -qx "db-sync-mode=fast" "$tpl"; then
    mkdir -p /run/powercut-control
    grep -v "^db-sync-mode=" "$tpl" >/run/powercut-control/template
    echo "db-sync-mode=fast" >>/run/powercut-control/template
    mount --bind /run/powercut-control/template "$tpl" || exit 3
fi
podman restart monerod >/dev/null' >/dev/null 2>&1 || {
        printf 'the guest would not bind a fast-mode copy over the monerod config template (exit %s)' "$?"
        return 1
    }
    while [ "$tries" -lt 36 ]; do
        _ssh "grep -qx 'db-sync-mode=fast' '$src/bitmonero.conf'" 2>/dev/null && return 0
        sleep 5
        tries=$((tries + 1))
    done
    printf 'monerod never rendered db-sync-mode=fast from the bound template'
    return 1
}
_powercut_control_teardown() {
    _ssh 'tpl=$(podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/bitmonero.conf.template\"}}{{.Source}}{{end}}{{end}}")
[ -z "$tpl" ] || while mountpoint -q "$tpl"; do umount "$tpl" || break; done
rm -rf /run/powercut-control
podman restart monerod >/dev/null' >/dev/null 2>&1 || true
}
_powercut_scenario_control() {
    local off n=0 failed=0 reason line="" check="" code=""
    _powercut_informational_on
    info "scenario 3 — db-sync-mode=fast control, offsets: $(powercut_offsets control)"
    for off in $(powercut_offsets control); do
        if ! reason=$(_powercut_control_apply); then
            [ "$n" -gt 0 ] || {
                info "S3 skipped: $reason"
                it_skip_leg "monerod-powercut scenario 3 (db-sync-mode=fast control)" "$reason" missing
            }
            [ "$n" -eq 0 ] || info "S3 stopped after $n cut(s): $reason"
            break
        fi
        if ! powercut_budget_allows "$(($(date +%s) - POWERCUT_STARTED))" "$POWERCUT_CONTROL_END_LIMIT"; then
            info "S3 stopped after $n cut(s): the phase budget is spent"
            break
        fi
        n=$((n + 1))
        if ! _powercut_cycle "$off" "S3.$n" "$1"; then
            if [ "$POWERCUT_FAIL_STAGE" = recovery ]; then
                failed=$((failed + 1))
                check=$POWERCUT_FAIL_CHECK
                code=$(_powercut_exit_code)
                line=$(_powercut_error_line)
            else
                info "S3 stopped at cut $n: the $POWERCUT_FAIL_STAGE step failed, so the series is incomplete"
                n=$((n - 1))
            fi
            break
        fi
    done
    [ "$n" -eq 0 ] || info "S3 (informational, never fails the phase): $(powercut_control_verdict "$failed" "$n" "$line" "$check" "$code")"
    if _wait_ssh 300; then
        _powercut_control_teardown
        _powercut_recovered "S3.restore" "$1" >/dev/null 2>&1 || info "S3: the guest did not settle after the control override was removed"
    fi
    _powercut_informational_off
}
_powercut_scenario_full_volume() {
    POWERCUT_FILL=''
    _powercut_informational_on
    _powercut_full_volume_body "$1"
    virsh domstate "$VM" 2>/dev/null | grep -q running || virsh start "$VM" >/dev/null 2>&1 || true
    if [ -z "$POWERCUT_FILL" ]; then
        :
    elif _wait_ssh 300; then
        _ssh "rm -f '$POWERCUT_FILL'; sync" >/dev/null 2>&1 || info "S4: the fill file could not be removed"
    else
        info "S4: the guest is unreachable, so the fill file $POWERCUT_FILL may remain on its data volume"
    fi
    _powercut_informational_off
}
_powercut_full_volume_body() {
    local src avail before
    src=$(_ssh 'podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/.bitmonero\"}}{{.Source}}{{end}}{{end}}"' 2>/dev/null | tr -d '\r\n')
    [ -n "$src" ] || {
        info "S4 skipped: the monerod data mount is unreadable"
        return 0
    }
    POWERCUT_FILL="${src%/*}/powercut-fill.bin"
    avail=$(_ssh "df -B1 --output=avail '$src' | tail -n 1" 2>/dev/null | tr -d ' \r\n')
    if ! [[ "$avail" =~ ^[0-9]+$ ]] || [ "$avail" -lt 268435456 ]; then
        info "S4 skipped: the data volume's free space is unreadable or under 256 MiB (read: ${avail:-unreadable})"
        return 0
    fi
    [ -n "$(_monerod_height)" ] || {
        info "S4 skipped: monerod does not answer get_info before the fill, so a cut would not test a full volume"
        return 0
    }
    info "scenario 4 — data volume filled to a 64 MiB margin ($avail bytes were free)"
    _ssh "fallocate -l $((avail - 67108864)) '$POWERCUT_FILL' && sync" >/dev/null 2>&1 || {
        info "S4 skipped: the guest could not fill the data volume"
        return 0
    }
    before=$(_boot_id) || return 0
    _powercut_cut 8 "S4" || return 0
    virsh start "$VM" >/dev/null 2>&1 || true
    _wait_new_boot "$before" 300 || return 0
    sleep 120
    info "S4 (informational): monerod after a cut on a nearly full data volume"
    _monerod_evidence
}
phase_monerod_powercut() {
    # shellcheck disable=SC2034
    local img token="" jar="" scode="" marker="" tries=0 code="" pv_user="" pv_pass="" PROVISION_DASHBOARD_HOST=fixture-box OS_RESERVED_NODE_CONSUMER=0
    local started names_before deadline height=""
    started=$(date +%s)
    POWERCUT_STARTED=$started
    _phase_provision_initial || {
        bad "monerod-powercut: local-node guest provisioning failed before the first cut"
        return 1
    }
    names_before=$(_ssh "podman ps --format '{{.Names}}'" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')
    case "$names_before" in *monerod*) ;; *)
        bad "monerod-powercut: the guest runs no monerod (running: '${names_before:-none}')"
        return 1
        ;;
    esac
    deadline=$(($(date +%s) + 600))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        height=$(_monerod_height)
        [ -n "$height" ] && break
        sleep 10
    done
    [ -n "$height" ] || {
        bad "monerod-powercut: monerod never answered get_info before the first cut"
        _powercut_evidence
        return 1
    }
    _powercut_scenario_unflushed "$names_before" || return 1
    ok "scenario 1: $(powercut_offsets unflushed | wc -w | tr -d ' ') cuts without a flush, all recovered within bounds"
    _powercut_scenario_recovery "$names_before" || return 1
    ok "scenario 2: three further cuts during recovery, monerod recovered within bounds"
    if powercut_budget_allows "$(($(date +%s) - started))" "$POWERCUT_SCENARIO3_START_LIMIT"; then
        _powercut_scenario_control "$names_before"
    else
        info "S3 skipped: the phase was already $(($(date +%s) - started)) s in, past the $POWERCUT_SCENARIO3_START_LIMIT s start limit"
        it_skip_leg "monerod-powercut scenario 3 (db-sync-mode=fast control)" "the phase budget was spent" missing
    fi
    if powercut_budget_allows "$(($(date +%s) - started))" "$POWERCUT_SCENARIO4_START_LIMIT"; then
        _powercut_scenario_full_volume "$names_before"
    else
        info "S4 skipped: the phase was already $(($(date +%s) - started)) s in, past the $POWERCUT_SCENARIO4_START_LIMIT s start limit"
    fi
}
