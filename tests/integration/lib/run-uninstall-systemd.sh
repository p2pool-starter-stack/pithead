# shellcheck shell=bash
# shellcheck source=tests/integration/lib/run-channel.sh
source "${BASH_SOURCE[0]%/*}/run-channel.sh" || exit $?
IT_UNINSTALL_OWNED_UNITS="pithead-control.path pithead-control.service pithead-egress.service pithead-egress.timer pithead-egress-check.service pithead-egress-sync.path pithead-egress-sync.service pithead-lan-guard.service pithead-lan-hold.service pithead-lan.timer pithead-lan-check.service"
IT_UNINSTALL_FOREIGN=""
IT_UNINSTALL_LAN_MODE=""
IT_UNINSTALL_UNIT_DIR=""

uninstall_systemd_arm_snippet() {
    cat <<'EOF'
set -eu
self=$(pwd -P)
runtime=${IT_SYSTEMD_RUNTIME_DIR:-/run/systemd/system}
fragment=$(systemctl show -p FragmentPath --value pithead-egress.service)
dir=${fragment%/*}
[ -n "$fragment" ] && [ -e "$fragment" ]
owner_of() {
    local o
    o=$(sed -n "s|^ExecStart=\(/.*\)/pithead $2\$|\1|p" "$dir/$1" 2>/dev/null | head -n 1)
    if [ -z "$o" ]; then echo unknown; elif cd "$o" 2>/dev/null; then pwd -P; else echo "$o"; fi
}
for pair in "pithead-control.service pithead-control.path control-run-pending" "pithead-egress-check.service pithead-egress.timer egress-status" "pithead-lan-check.service pithead-lan.timer lan-guard-check" "pithead-egress-sync.service pithead-egress-sync.path egress-run-pending"; do
    read -r service trigger verb <<<"$pair"
    [ -e "$dir/$service" ] || continue
    [ "$(owner_of "$service" "$verb")" = "$self" ] || echo "foreign $service $trigger $dir"
done
for unit in pithead-egress.service pithead-lan-guard.service pithead-lan-hold.service; do
    [ -e "$dir/$unit" ] || continue
    owner=$(sed -n "s|^# pithead-owner=||p" "$dir/$unit" | head -n 1)
    [ ! -d "$owner" ] || [ "$(cd "$owner" && pwd -P)" = "$self" ] || echo "foreign $unit $unit $dir"
done
override=$runtime/pithead-lan-check.service.d/pithead-itest-failure.conf
test ! -e "$override"
guard=$(systemctl show -p LoadState --value pithead-lan-guard.service)
lan=owned
if [ ! -e "$dir/pithead-lan-check.service" ]; then
    lan=fixture
elif [ "$(owner_of pithead-lan-check.service lan-guard-check)" != "$self" ]; then
    lan=foreign
fi
restore() {
    sudo rm -f "$override"
    [ "$lan" != fixture ] || sudo rm -f "$dir/pithead-lan-check.service"
    sudo systemctl daemon-reload
    [ "$lan" != fixture ] || sudo systemctl reset-failed pithead-lan-check.service >/dev/null 2>&1 || true
    [ "$lan" != owned ] || sudo systemctl start pithead-lan.timer >/dev/null 2>&1 || true
}
trap restore EXIT
sudo systemctl start pithead-egress.service
[ "$(systemctl show -p ActiveState --value pithead-egress.service)" = active ]
[ "$(systemctl show -p SubState --value pithead-egress.service)" = exited ]
if [ "$lan" != foreign ]; then
    if [ "$lan" = fixture ]; then
        printf "[Unit]\nDescription=Pithead uninstall fixture\n\n[Service]\nType=oneshot\nExecStart=%s/pithead lan-guard-check\n" "$self" |
            sudo tee "$dir/pithead-lan-check.service" >/dev/null
    else
        [ ! -e "$dir/pithead-lan.timer" ] || sudo systemctl stop pithead-lan.timer
        tries=0
        while case "$(systemctl show -p ActiveState --value pithead-lan-check.service)" in activating | active | deactivating) true ;; *) false ;; esac do
            [ "$tries" -lt 180 ]
            tries=$((tries + 1))
            sleep 1
        done
    fi
    sudo mkdir -p "${override%/*}"
    printf "[Service]\nExecStart=\nExecStart=/usr/bin/false\n" | sudo tee "$override" >/dev/null
    sudo systemctl daemon-reload
    if sudo systemctl start pithead-lan-check.service; then exit 1; fi
    [ "$(systemctl show -p ActiveState --value pithead-lan-check.service)" = failed ]
    sudo rm -f "$override"
    sudo systemctl daemon-reload
fi
trap - EXIT
echo "lan $lan ${guard:-unknown} $dir"
EOF
}

arm_uninstall_systemd_state() {
    local out line guard=""
    IT_UNINSTALL_FOREIGN="" IT_UNINSTALL_LAN_MODE=""
    if skip_appliance_checkout_probe "Pithead installs no firewall boot unit there" \
        "uninstall starts with active-exited egress and failed LAN-check services"; then
        IT_UNINSTALL_LAN_MODE=appliance
        return 0
    fi
    if out=$(rx "$(uninstall_systemd_arm_snippet)" 2>/dev/null) && [[ $out == *"lan "* ]]; then
        while IFS= read -r line; do
            case "$line" in
            "foreign "*) IT_UNINSTALL_FOREIGN+="${line#foreign }"$'\n' ;;
            "lan "*) read -r _ IT_UNINSTALL_LAN_MODE guard IT_UNINSTALL_UNIT_DIR <<<"$line" ;;
            esac
        done <<<"$out"
        it_pass "uninstall starts with active-exited egress and failed LAN-check services (LAN pair: $IT_UNINSTALL_LAN_MODE, LAN guard: $guard)"
    else
        it_fail "uninstall starts with active-exited egress and failed LAN-check services" "could not arm the systemd regression fixture"
        return 1
    fi
}

uninstall_systemd_expected_units() {
    local unit service trigger dir skip
    for unit in $IT_UNINSTALL_OWNED_UNITS; do
        skip=0
        while read -r service trigger dir; do
            [ "$unit" != "$service" ] && [ "$unit" != "$trigger" ] || skip=1
        done <<<"$IT_UNINSTALL_FOREIGN"
        [ "$skip" = 1 ] || printf '%s ' "$unit"
    done
}

verify_uninstall_systemd_state() {
    local inventory attempt units service trigger dir foreign_ok=1
    units=$(uninstall_systemd_expected_units)
    while read -r service trigger dir; do
        [ -n "$service" ] || continue
        rx "test -e $(quote_arg "$dir/$service")" || foreign_ok=0
    done <<<"$IT_UNINSTALL_FOREIGN"
    if [ -n "$IT_UNINSTALL_FOREIGN" ]; then
        if [ "$foreign_ok" = 1 ]; then
            it_pass "uninstall preserves another checkout's systemd units"
        else
            it_fail "uninstall preserves another checkout's systemd units" "a foreign unit file is gone"
        fi
    fi
    for ((attempt = 0; attempt < 5; attempt++)); do
        if ! inventory="$(rx "systemctl list-units --all --plain --no-legend $units")"; then
            it_fail "uninstall removes every Pithead systemd manager record" "systemctl inventory could not be read"
            remove_uninstall_systemd_fixture
            return 1
        fi
        [ -z "$IT_UNINSTALL_FOREIGN" ] && [ "$IT_UNINSTALL_LAN_MODE" != appliance ] || inventory=$(awk '!($2 == "not-found" && $3 == "inactive" && $4 == "dead")' <<<"$inventory")
        if [ -z "$inventory" ]; then
            [ "$foreign_ok" = 1 ] || return 1
            it_pass "uninstall removes every Pithead systemd manager record"
            return 0
        fi
        sleep 1
    done
    it_fail "uninstall removes every Pithead systemd manager record" "active, failed or loaded records remain after removal"
    remove_uninstall_systemd_fixture
    return 1
}

remove_uninstall_systemd_fixture() {
    [ -n "$IT_UNINSTALL_UNIT_DIR" ] || return 0
    case "$IT_UNINSTALL_LAN_MODE" in
    fixture) rx "sudo rm -f $(quote_arg "$IT_UNINSTALL_UNIT_DIR/pithead-lan-check.service") && sudo systemctl daemon-reload && { sudo systemctl reset-failed pithead-lan-check.service 2>/dev/null || true; }" >/dev/null 2>&1 ;;
    owned) rx "[ ! -e $(quote_arg "$IT_UNINSTALL_UNIT_DIR/pithead-lan.timer") ] || sudo systemctl start pithead-lan.timer" >/dev/null 2>&1 ;;
    esac
}

assert_uninstall_rc_and_systemd_state() {
    assert_rc "pithead uninstall -y succeeded" "$1" "0"
    verify_uninstall_systemd_state
}

arm_unrelated_volume_and_systemd_state() {
    arm_unrelated_volume
    arm_uninstall_systemd_state
}
