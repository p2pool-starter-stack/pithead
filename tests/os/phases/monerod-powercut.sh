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
_powercut_started() {
    # shellcheck disable=SC2034
    local SSH_TIMEOUT=20
    _ssh 'p=$(podman inspect monerod --format "{{.State.StartedAt.Unix}}" 2>/dev/null)
case "$p" in "" | *[!0-9]*)
    p=0; sa=$(podman inspect monerod --format "{{.State.StartedAt}}" 2>/dev/null | cut -d" " -f1-3)
    [ -z "$sa" ] || p=$(date -d "$sa" +%s 2>/dev/null || echo 0) ;;
esac
n=$(date +%s); u=$(cut -d. -f1 /proc/uptime)
printf "%s %s %s\n" "$p" "$n" "$((n - u))"' 2>/dev/null | tr -d '\r'
}
_powercut_died() {
    _ssh 'b=$(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))
ev=$(podman events --stream=false --since "$b" --filter container=monerod --filter event=died --format "{{.Time}}" 2>/dev/null) || { echo unreadable; exit 0; }
printf "%s\n" "$ev" | grep -c . || true' 2>/dev/null | tr -d '\r\n'
}
_powercut_evidence() {
    local code
    _monerod_evidence
    printf '     --- monerod power-cut evidence (#4765) ---\n'
    _ssh 'echo "exit-code: $(podman inspect monerod --format "{{.State.ExitCode}}" 2>&1)"
echo "state-error: $(podman inspect monerod --format "{{.State.Error}}" 2>&1)"
echo "-- first died event of this boot --"
b=$(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))
podman events --stream=false --since "$b" --filter container=monerod --filter event=died --format "{{.Time}} {{.Name}} exit={{.ContainerExitCode}}" 2>&1 | head -n 1
d=$(podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/.bitmonero\"}}{{.Source}}{{end}}{{end}}" 2>/dev/null)
echo "-- findmnt of the data mount --"
findmnt -no TARGET,FSTYPE,OPTIONS --target "${d:-/data/pithead/data/monero}" 2>&1' 2>/dev/null |
        tr -d '\r' | sed 's/^/     | /'
    code=$(_ssh 'podman inspect monerod --format "{{.State.ExitCode}}"' 2>/dev/null | tr -d '\r\n')
    printf '     | %s\n' "$(powercut_exit_note "$code")"
}
_powercut_error_line() {
    _ssh 'podman logs --tail 80 monerod 2>&1 | grep -iE "error|fail|refus|corrupt|mdb_" | tail -n 1' 2>/dev/null | tr -d '\r' | head -c 400
}
_powercut_cut() { # <offset s from the monerod container start> <label>
    local offset="$1" label="$2" deadline line s="" n="" b="" t0 wait_s
    deadline=$(($(date +%s) + 300))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        line=$(_powercut_started)
        read -r s n b <<<"$line"
        if [[ "$s" =~ ^[0-9]+$ ]] && [[ "$b" =~ ^[0-9]+$ ]] && [ "$s" -gt 0 ] && [ "$s" -ge "$b" ]; then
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
_powercut_restore() { # <label> <boot id before the cut>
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
_powercut_recovered() { # <label> <container names before the first cut>
    local label="$1" names_before="$2" deadline names="" height="" died verdict
    deadline=$(($(date +%s) + POWERCUT_CONTAINERS_SEC))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        names=$(_ssh "podman ps --format '{{.Names}}'" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')
        [ "$names" = "$names_before" ] && break
        sleep 10
    done
    if [ "$names" != "$names_before" ]; then
        bad "$label: not every container returned within $POWERCUT_CONTAINERS_SEC s (wanted: '$names_before'; running: '${names:-none}')"
        _powercut_evidence
        return 1
    fi
    ok "$label: every container returned within $POWERCUT_CONTAINERS_SEC s"
    deadline=$(($(date +%s) + POWERCUT_RPC_SEC))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        height=$(_monerod_height)
        [ -n "$height" ] && break
        sleep 5
    done
    if [ -z "$height" ]; then
        bad "$label: monerod did not answer get_info within a further $POWERCUT_RPC_SEC s (#2773)"
        _powercut_evidence
        return 1
    fi
    ok "$label: monerod answers get_info (height $height)"
    died=$(_powercut_died)
    if verdict=$(powercut_died_verdict "$died"); then
        ok "$label: $verdict"
    else
        bad "$label: $verdict"
        _powercut_evidence
        return 1
    fi
}
_powercut_cycle() { # <offset> <label> <names before> — one cut, one boot, then the recovery bounds
    local before
    before=$(_boot_id) || {
        bad "$2: could not read the boot id before the power cut"
        return 1
    }
    _powercut_cut "$1" "$2" || return 1
    _powercut_restore "$2" "$before" || return 1
    _powercut_recovered "$2" "$3"
}
_powercut_scenario_unflushed() { # <names before>
    local off n=0
    info "scenario 1 — cuts without a flush, offsets: $(powercut_offsets unflushed)"
    for off in $(powercut_offsets unflushed); do
        n=$((n + 1))
        _powercut_cycle "$off" "S1.$n" "$1" || return 1
    done
}
_powercut_scenario_recovery() { # <names before>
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
        _powercut_cut "$off" "$label" || return 1
    done
    _powercut_restore "S2.final" "$before" || return 1
    _powercut_recovered "S2.final" "$1"
}
_powercut_control_setup() {
    local src dir
    src=$(_ssh 'podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/.bitmonero\"}}{{.Source}}{{end}}{{end}}"' 2>/dev/null | tr -d '\r\n')
    [ -n "$src" ] || {
        printf 'the monerod data mount is unreadable'
        return 1
    }
    dir="${src%/*}/powercut-control"
    _ssh "set -e
tpl=\$(podman inspect monerod --format '{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/bitmonero.conf.template\"}}{{.Source}}{{end}}{{end}}')
[ -f \"\$tpl\" ]
mkdir -p '$dir' /etc/containers/systemd/monerod.container.d
grep -v '^db-sync-mode=' \"\$tpl\" >'$dir/bitmonero.conf.template'
echo 'db-sync-mode=fast' >>'$dir/bitmonero.conf.template'
printf '[Container]\nVolume=%s:/powercut:ro\nEnvironment=TEMPLATE_PATH=/powercut/bitmonero.conf.template\n' '$dir' >/etc/containers/systemd/monerod.container.d/90-powercut.conf
systemctl daemon-reload
systemctl restart monerod.service" >/dev/null 2>&1 || {
        printf 'the guest would not take a config override for monerod'
        return 1
    }
    local tries=0
    while [ "$tries" -lt 36 ]; do
        _ssh "grep -qx 'db-sync-mode=fast' '$src/bitmonero.conf'" 2>/dev/null && return 0
        sleep 5
        tries=$((tries + 1))
    done
    printf 'the override was installed but monerod never rendered db-sync-mode=fast'
    return 1
}
_powercut_control_teardown() {
    _ssh 'rm -rf /etc/containers/systemd/monerod.container.d/90-powercut.conf
rmdir /etc/containers/systemd/monerod.container.d 2>/dev/null
for d in /opt/pithead/data/powercut-control /data/pithead/data/powercut-control; do rm -rf "$d"; done
systemctl daemon-reload
systemctl restart monerod.service' >/dev/null 2>&1 || true
}
_powercut_scenario_control() { # <names before>
    local off n=0 failed=0 reason line=""
    _powercut_informational_on
    if reason=$(_powercut_control_setup); then
        info "scenario 3 — db-sync-mode=fast control, offsets: $(powercut_offsets control)"
        for off in $(powercut_offsets control); do
            n=$((n + 1))
            if ! _powercut_cycle "$off" "S3.$n" "$1"; then
                failed=$((failed + 1))
                line=$(_powercut_error_line)
                break
            fi
        done
        info "S3 (informational, never fails the phase): $(powercut_control_verdict "$failed" "$n" "$line")"
    else
        info "S3 skipped: $reason"
        it_skip_leg "monerod-powercut scenario 3 (db-sync-mode=fast control)" "$reason" missing
    fi
    _powercut_control_teardown
    if _wait_ssh 300; then
        _powercut_recovered "S3.restore" "$1" >/dev/null 2>&1 || info "S3: the guest did not settle after the control override was removed"
    fi
    _powercut_informational_off
}
_powercut_scenario_full_volume() {
    _powercut_informational_on
    _powercut_full_volume_body "$1"
    _powercut_informational_off
}
_powercut_full_volume_body() { # <names before>
    local src avail before fill
    src=$(_ssh 'podman inspect monerod --format "{{range .Mounts}}{{if eq .Destination \"/home/ubuntu/.bitmonero\"}}{{.Source}}{{end}}{{end}}"' 2>/dev/null | tr -d '\r\n')
    [ -n "$src" ] || {
        info "S4 skipped: the monerod data mount is unreadable"
        return 0
    }
    fill="$src/../powercut-fill.bin"
    avail=$(_ssh "df -B1 --output=avail '$src' | tail -n 1" 2>/dev/null | tr -d ' \r\n')
    if ! [[ "$avail" =~ ^[0-9]+$ ]] || [ "$avail" -lt 268435456 ]; then
        info "S4 skipped: the data volume's free space is unreadable or under 256 MiB (read: ${avail:-unreadable})"
        return 0
    fi
    info "scenario 4 — data volume filled to a 64 MiB margin ($avail bytes were free)"
    _ssh "fallocate -l $((avail - 67108864)) '$fill' && sync" >/dev/null 2>&1 || {
        info "S4 skipped: the guest could not fill the data volume"
        _ssh "rm -f '$fill'" >/dev/null 2>&1 || true
        return 0
    }
    before=$(_boot_id) || return 0
    _powercut_cut 8 "S4" >/dev/null 2>&1
    virsh start "$VM" >/dev/null 2>&1 || true
    _wait_new_boot "$before" 300 || return 0
    sleep 120
    info "S4 (informational): monerod after a cut on a nearly full data volume"
    _monerod_evidence
    _ssh "rm -f '$fill'; sync" >/dev/null 2>&1 || info "S4: the fill file could not be removed"
    _powercut_recovered "S4.restore" "$1" >/dev/null 2>&1 || info "S4: the guest did not settle after the fill file was removed"
}
phase_monerod_powercut() {
    # shellcheck disable=SC2034
    local img token="" jar="" scode="" marker="" tries=0 code="" pv_user="" pv_pass="" PROVISION_DASHBOARD_HOST=fixture-box OS_RESERVED_NODE_CONSUMER=0
    local started names_before deadline height=""
    started=$(date +%s)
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
