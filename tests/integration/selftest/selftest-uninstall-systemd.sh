#!/usr/bin/env bash
set -uo pipefail
echo "== uninstall systemd state =="
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/integration/lib.sh
source "$HERE/../lib.sh"
# shellcheck source=tests/integration/lib/run-uninstall-systemd.sh
source "$HERE/../lib/run-uninstall-systemd.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
bad=0
expect() {
    if [ "$2" = "$3" ]; then printf '    ✓ %s\n' "$1"; else
        printf '    ✗ %s: expected [%s], got [%s]\n' "$1" "$2" "$3"
        bad=1
    fi
}
passes=0 failures=0 row=""
it_pass() { passes=$((passes + 1)) row=$1; }
it_fail() { failures=$((failures + 1)); }
sleep() { :; }

IT_MODE=remote IT_REMOTE_DIR=/srv/pithead IT_SSH_DEST=fake IT_SSH_OPTS=()
ssh() { bash -n -c "${*: -1}"; }
rx "$(uninstall_systemd_arm_snippet)"
expect "the arm snippet parses inside the real remote wrapper" 0 $?
rx "$(uninstall_systemd_arm_snippet)"$'\n' 2>/dev/null
expect "the fake transport rejects a snippet ending in a newline" 2 $?
rx "systemctl list-units --all --plain --no-legend $(uninstall_systemd_expected_units)"
expect "the inventory command parses inside the real remote wrapper" 0 $?
unset -f ssh

mkdir -p "$T/bin"
cat >"$T/bin/sudo" <<'EOF'
#!/usr/bin/env bash
exec "$@"
EOF
cat >"$T/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$BOX/calls"
state() { cat "$BOX/$1.state" 2>/dev/null || echo inactive; }
case "$1" in
show)
    case "$3" in
    FragmentPath) [ ! -e "$BOX/units/$5" ] || echo "$BOX/units/$5" ;;
    LoadState)
        [ "${FAIL_START:-}" != guard-query ] || exit 1
        if [ -e "$BOX/units/$5" ]; then echo loaded; else echo not-found; fi ;;
    ActiveState)
        s=$(state "$5")
        [ "$s" != activating ] || echo inactive >"$BOX/$5.state"
        echo "${s%% *}" ;;
    SubState) s=$(state "$5"); echo "${s##* }" ;;
    esac ;;
start)
    [ "${FAIL_START:-}" != "$2" ] || exit 1
    case "$2" in
    pithead-egress.service) echo "active exited" >"$BOX/$2.state" ;;
    pithead-lan-check.service)
        [ -e "$BOX/units/$2" ] || exit 5
        if [ -e "$IT_SYSTEMD_RUNTIME_DIR/pithead-lan-check.service.d/pithead-itest-failure.conf" ]; then
            echo "failed failed" >"$BOX/$2.state"
            exit 1
        fi ;;
    esac ;;
list-units)
    shift 4
    for u in "$@"; do [ ! -e "$BOX/$u.state" ] || echo "$u loaded $(state "$u")"; done ;;
esac
exit 0
EOF
chmod +x "$T/bin/sudo" "$T/bin/systemctl"

setup_box() {
    BOX="$T/$1"
    mkdir -p "$BOX/units" "$BOX/run" "$BOX/checkout" "$BOX/sibling"
    : >"$BOX/units/pithead-egress.service"
    case "$2" in
    owned) printf 'ExecStart=%s/pithead lan-guard-check\n' "$BOX/checkout" >"$BOX/units/pithead-lan-check.service" ;;
    foreign) printf 'ExecStart=%s/pithead lan-guard-check\n' "$BOX/sibling" >"$BOX/units/pithead-lan-check.service" ;;
    esac
    export BOX
    export IT_SYSTEMD_RUNTIME_DIR="$BOX/run" PATH="$T/bin:$PATH"
    IT_MODE=local IT_REMOTE_DIR="$BOX/checkout" passes=0 failures=0
}

for mode in owned fixture foreign; do
    setup_box "$mode" "${mode/fixture/absent}"
    printf '# pithead-owner=%s\n' "$BOX/checkout" >"$BOX/units/pithead-lan-guard.service"
    printf '# pithead-owner=%s\n' "$BOX/sibling" >"$BOX/units/pithead-lan-hold.service"
    arm_uninstall_systemd_state
    expect "$mode LAN pair: arming passes" "1|0|$mode" "$passes|$failures|$IT_UNINSTALL_LAN_MODE"
    expect "$mode LAN pair: the failure override is gone after arming" no "$([ -e "$BOX/run/pithead-lan-check.service.d/pithead-itest-failure.conf" ] && echo yes || echo no)"
    case "$mode" in
    foreign)
        expect "a foreign LAN pair is recorded and never started" "1|0" "$(grep -c '^pithead-lan-check.service ' <<<"$IT_UNINSTALL_FOREIGN")|$(grep -c 'lan-check' "$BOX/calls")"
        expect "a foreign LAN pair is left out of the owned inventory" "" "$(uninstall_systemd_expected_units | grep -oE 'pithead-lan(\.timer|-check\.service)')"
        expect "only the boot unit a sibling owns is recorded as foreign" "pithead-lan-hold.service" "$(grep -oE '^pithead-(egress|lan-guard|lan-hold)\.service' <<<"$IT_UNINSTALL_FOREIGN")"
        expect "...and left out of the owned inventory" "pithead-lan-guard.service" "$(uninstall_systemd_expected_units | grep -oE 'pithead-lan-(guard|hold)\.service')"
        ;;
    *)
        expect "$mode LAN pair: the LAN-check service starts failed" "failed failed" "$(cat "$BOX/pithead-lan-check.service.state")"
        expect "$mode LAN pair: the LAN-check unit names this checkout" "ExecStart=$BOX/checkout/pithead lan-guard-check" "$(grep '^ExecStart=' "$BOX/units/pithead-lan-check.service")"
        ;;
    esac
done

setup_box appliance absent
rm "$BOX/units/pithead-egress.service"
echo 'is_appliance() { true; }' >"$BOX/checkout/pithead"
arm_uninstall_systemd_state
expect "an appliance skips the arming row and touches no unit" "0|0|0|no" "$?|$passes|$failures|$([ -e "$BOX/calls" ] && echo yes || echo no)"
real_state=$(cat "$T/bin/systemctl")
printf '#!/usr/bin/env bash\necho "pithead-control.path not-found inactive dead pithead-control.path"\n' >"$T/bin/systemctl"
verify_uninstall_systemd_state >/dev/null
expect "a bare stub of a runtime unit is not a leftover on the appliance" "0|1|0" "$?|$passes|$failures"
passes=0 failures=0
printf '#!/usr/bin/env bash\necho "pithead-control.path loaded inactive dead pithead-control.path"\n' >"$T/bin/systemctl"
verify_uninstall_systemd_state >/dev/null
expect "a loaded unit still fails on the appliance" "1|0|1" "$?|$passes|$failures"
printf '%s\n' "$real_state" >"$T/bin/systemctl"
passes=0 failures=0

setup_box no-boot-unit absent
rm "$BOX/units/pithead-egress.service"
echo 'is_appliance() { false; }' >"$BOX/checkout/pithead"
arm_uninstall_systemd_state
expect "a missing egress boot unit still fails the row outside the appliance" "0|1" "$passes|$failures"

setup_box restore absent
FAIL_START=pithead-egress.service arm_uninstall_systemd_state
expect "a failed arming fails the row" "0|1" "$passes|$failures"
expect "a failed arming removes the fixture LAN-check unit it created" no "$([ -e "$BOX/units/pithead-lan-check.service" ] && echo yes || echo no)"

setup_box guard-unreadable absent
FAIL_START=guard-query arm_uninstall_systemd_state
expect "an unreadable LAN guard state fails the row before anything is changed" "0|1|no" "$passes|$failures|$([ -e "$BOX/units/pithead-lan-check.service" ] && echo yes || echo no)"

setup_box restore-owned owned
FAIL_START=pithead-lan-check.service arm_uninstall_systemd_state
expect "an owned pair whose failure cannot be armed restarts its timer" "0|1|1" "$passes|$failures|$(grep -c '^start pithead-lan.timer' "$BOX/calls")"

setup_box guarded owned
: >"$BOX/units/pithead-lan-guard.service"
arm_uninstall_systemd_state
expect "the arming row names an installed LAN guard" "(LAN pair: owned, LAN guard: loaded)|$BOX/units" "${row#*services }|$IT_UNINSTALL_UNIT_DIR"

setup_box owned-no-timer owned
arm_uninstall_systemd_state
expect "an owned check service without its timer still arms" "1|0|0" "$passes|$failures|$(grep -c 'stop pithead-lan.timer' "$BOX/calls")"
expect "the arming row names a missing LAN guard" "(LAN pair: owned, LAN guard: not-found)" "${row#*services }"

setup_box fixture-left absent
arm_uninstall_systemd_state
passes=0 failures=0
verify_uninstall_systemd_state
expect "a failed inventory removes the fixture LAN-check unit it created" "1|1|no" "$?|$failures|$([ -e "$BOX/units/pithead-lan-check.service" ] && echo yes || echo no)"

setup_box owned-left owned
: >"$BOX/units/pithead-lan.timer"
echo activating >"$BOX/pithead-lan-check.service.state"
arm_uninstall_systemd_state
expect "an owned in-flight LAN check is never stopped by the fixture" "0" "$(grep -c '^stop pithead-lan-check.service' "$BOX/calls")"
passes=0 failures=0
echo "failed failed" >"$BOX/pithead-lan-check.service.state"
verify_uninstall_systemd_state
expect "a failed inventory restarts the owned LAN timer uninstall left" "1|1|1" "$?|$failures|$(grep -c '^start pithead-lan.timer' "$BOX/calls")"

setup_box verify foreign
arm_uninstall_systemd_state
passes=0 failures=0
rm "$BOX"/*.state
verify_uninstall_systemd_state
expect "an empty owned inventory with the foreign pair kept passes" "0|2|0" "$?|$passes|$failures"
passes=0 failures=0
sleep() { :; }
real_state=$(cat "$T/bin/systemctl")
printf '#!/usr/bin/env bash\necho "pithead-egress.service not-found inactive dead pithead-egress.service"\n' >"$T/bin/systemctl"
verify_uninstall_systemd_state >/dev/null
expect "a bare stub a kept foreign unit refers to is not a leftover" "0|2|0" "$?|$passes|$failures"
passes=0 failures=0
printf '#!/usr/bin/env bash\necho "pithead-egress.service not-found active exited pithead-egress.service"\n' >"$T/bin/systemctl"
verify_uninstall_systemd_state >/dev/null
expect "an active record beside a kept foreign unit still fails" "1|1" "$?|$failures"
printf '%s\n' "$real_state" >"$T/bin/systemctl"
unset -f sleep
passes=0 failures=0
rm "$BOX/units/pithead-lan-check.service"
passes=0 failures=0
verify_uninstall_systemd_state
expect "a removed foreign unit fails the preservation row" "1|1" "$?|$failures"
: >"$BOX/units/pithead-lan-check.service"
echo "failed failed" >"$BOX/pithead-egress-sync.service.state"
passes=0 failures=0
verify_uninstall_systemd_state
expect "a retained egress-sync record fails the inventory row" "1|1|1" "$?|$passes|$failures"

[ "$bad" = 0 ] || exit 1
printf 'PASS: uninstall systemd inventory and fixture failure paths\n'
