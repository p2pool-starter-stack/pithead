#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export OS_RUN_SUITE=1
# shellcheck source=tests/os/rig-share-leg.sh
source "$HERE/rig-share-leg.sh"
# shellcheck source=tests/os/phases/rig.sh
source "$HERE/phases/rig.sh"
# shellcheck source=tests/os/phases/rigkeep.sh
source "$HERE/phases/rigkeep.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
cases=0
FAIL=0
must() {
    local desc="$1"
    shift
    cases=$((cases + 1))
    "$@" || fail "$desc"
}
mustnot() {
    local desc="$1"
    shift
    cases=$((cases + 1))
    if "$@"; then
        fail "$desc"
    fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
rows_file="$work/rows"
: >"$rows_file"
has_row() { grep -Fq -- "$1" "$rows_file"; }
ok() { printf 'ok %s\n' "$*" >>"$rows_file"; }
bad() {
    printf 'bad %s\n' "$*" >>"$rows_file"
    FAIL=$((FAIL + 1))
}
info() { :; }
it_skip_leg() { printf 'skip %s\n' "$1" >>"$rows_file"; }
sleep() { :; }
bump() {
    local f="$work/count-$1" n=0
    [ -f "$f" ] && n=$(cat "$f")
    printf '%s' $((n + 1)) >"$f"
    printf '%s' "$n"
}
count() { cat "$work/count-$1" 2>/dev/null || printf 0; }

fx_token=0123456789abcdef0123456789abcdef
fx_rig_id=00112233445566778899aabbccddeeff
fixture="$work/fixture"
mkdir -p "$fixture/data/pithead" "$fixture/data/rigforge" "$fixture/etc" "$work/bin"
printf 'rig' >"$fixture/data/pithead/machine-role"
printf '{"worker":"kvm-rig-share","pool":"192.0.2.5:3333","access_token":"%s","rig_id":"%s"}' "$fx_token" "$fx_rig_id" >"$fixture/data/pithead/rig.json"
printf '{"ACCESS_TOKEN":"%s","rig_id":"%s"}' "$fx_token" "$fx_rig_id" >"$fixture/data/rigforge/config.json"
printf 'ok' >"$work/podman-mode"
cat >"$work/bin/podman" <<PODMAN
#!/bin/sh
case "\$(cat "$work/podman-mode")" in
fail) exit 125 ;;
ids) printf '%s\n' 1a2b 3c4d ;;
*) exit 0 ;;
esac
PODMAN
chmod +x "$work/bin/podman"

snap_modes=()
HASH_RESULTS=()
ADOPT_RC=0
ADOPT_STATE_RC=0
SUMMARY_JSON='{"hashrate":{"total":[0,0,0]}}'
_ssh() {
    case "$1" in
    *'cat /data/pithead/rig.json'*)
        local script="$1" idx mode
        idx=$(bump snap)
        mode="${snap_modes[$idx]:-ok}"
        printf '%s' "$mode" >"$work/podman-mode"
        script=${script//'/data/'/"$fixture/data/"}
        script=${script//'/etc/pithead-test-marker'/"$fixture/etc/pithead-test-marker"}
        PATH="$work/bin:$PATH" bash -c "$script"
        ;;
    *summary*) printf '%s' "$SUMMARY_JSON" ;;
    *ACCESS_TOKEN*) printf '%s\n' "$fx_token" ;;
    *grub-editenv*) printf 'rauc_slot=A A_OK=1 A_TRY=0\n' ;;
    *pithead-install*) printf 'pithead-with-data\n' ;;
    *BUILD_LABEL*) printf 'v2\n' ;;
    *is-active*) return "${XMRIG_RC:-0}" ;;
    *) return 0 ;;
    esac
}
_phase_install_rig() { return 0; }
vm_destroy_or_refuse() { return 0; }
kvm_preflight() { return 0; }
qemu-img() { return 0; }
_build_image() {
    : >"$work/v2.img"
    printf '%s\n' "$work/v2.img"
}
_wait_dhcp_ip() { return 0; }
_wait_ssh() { return 0; }
_wait_setup_page() { return 0; }
_reboot_wait() { return 0; }
_marker() {
    if [ "$(bump marker)" -eq 0 ]; then
        printf 'v2'
    fi
}
virt-install() {
    bump virt >/dev/null
    printf '%s\n' 'pit-ABC123' >>"$SERIAL"
}
virsh() {
    case "$1" in
    domstate) printf 'shut off\n' ;;
    list)
        [ "${VIRSH_LIST_RC:-0}" = 0 ] || return 1
        printf '%s\n' "${VIRSH_LIST:-}"
        ;;
    destroy | undefine) return "${VIRSH_RC:-0}" ;;
    esac
    return 0
}
curl() {
    local arg
    for arg in "$@"; do
        [ "$arg" = token@- ] && cat >/dev/null
    done
    while [ "$#" -gt 0 ]; do
        case "$1" in
        -c) printf 'wizard_session\n' >>"$2" ;;
        https://*/submit) printf '200' ;;
        https://*/api/handoff) printf '404' ;;
        esac
        shift
    done
    return 0
}

VM=rig
DISK="$work/rig.img"
SERIAL="$work/rig.log"
ip=127.0.0.1

rig_share_hashrate_wait_direct() { rig_share_hashrate_wait 3; }
SUMMARY_JSON='{"hashrate":{"total":[0,0,0]}}'
mustnot "an idle miner with zero hashrate read as mining" rig_share_hashrate_wait_direct
must "the active-but-idle fixture passes the old process-only check" _rig_mining_up 1
SUMMARY_JSON='{"hashrate":{"total":[812.5,800.1,790.0]}}'
must "a miner hashing at 812.5 H/s reads as mining" rig_share_hashrate_wait_direct
SUMMARY_JSON='{"hashrate":{"total":[0,0,0]}}'

rm -f "$work"/count-*
snap_modes=(ids)
snap=$(_rigkeep_snapshot)
must "a readable inventory counts its containers" test "$(printf '%s' "$snap" | jq -r '.containers')" = 2
rm -f "$work"/count-*
snap_modes=(fail)
snap=$(_rigkeep_snapshot)
must "an unreadable inventory is not counted as zero containers" test "$(printf '%s' "$snap" | jq -r '.containers')" = unreadable

drive() {
    (
        rig_share_hashrate_wait() {
            local idx
            idx=$(bump hash)
            [ "${HASH_RESULTS[$idx]:-1}" = 1 ]
        }
        _rigkeep_adopt() {
            adopted=1
            return "${ADOPT_RC:-0}"
        }
        _rig_adopt_state() { return "${ADOPT_STATE_RC:-0}"; }
        _rigkeep_run
    )
}
scenario() {
    rm -f "$work"/count-*
    : >"$rows_file"
    drive
}
node_on() {
    export PITHEAD_OS_MONERO_NODE_HOST=fixture-node PITHEAD_OS_MONERO_RPC_PORT=18081 PITHEAD_OS_MONERO_ZMQ_PORT=18083
}
node_off() {
    unset PITHEAD_OS_MONERO_NODE_HOST PITHEAD_OS_MONERO_RPC_PORT PITHEAD_OS_MONERO_ZMQ_PORT
}

node_off
snap_modes=(ok ok)
HASH_RESULTS=()
scenario
rc=$?
must "a run without a coordinator completes the reinstall" test "$(count virt)" -eq 2
must "a run without a coordinator records live hashrate as a missing skip" has_row "skip M13 live hashrate before and after"
must "a run without a coordinator still runs the XMRig unit on the new image" has_row "ok M13: the reinstalled rig runs its XMRig unit on the new image"
must "a run without a coordinator still finds the XMRig unit after the commit reboot" has_row "ok M13: the reinstalled rig's XMRig unit is running again after the commit reboot"
mustnot "a run without a coordinator never claims the reinstalled rig mines" has_row "ok M13: the reinstalled rig mines"
must "a run without a coordinator keeps the identity verdict" has_row "ok M13: role, worker, pool, rig id and access token survived"
must "a run without a coordinator returns 0" test "$rc" -eq 0

snap_modes=(ok fail)
HASH_RESULTS=()
scenario
rc=$?
must "an unreadable inventory after Keep everything fails its row" has_row "bad M13: the rig's container inventory is unreadable after Keep everything"
must "an unreadable inventory after Keep everything fails the run" test "$rc" -ne 0
mustnot "an unreadable inventory after Keep everything is never reported as surviving" has_row "ok M13: role, worker, pool, rig id and access token survived"

snap_modes=(fail ok)
HASH_RESULTS=()
scenario
rc=$?
must "an unreadable inventory before the reinstall stops the run" test "$rc" -eq 1
must "nothing is reinstalled over an unreadable inventory" test "$(count virt)" -eq 0

XMRIG_RC=1
node_off
snap_modes=(ok ok)
HASH_RESULTS=()
scenario
rc=$?
XMRIG_RC=0
must "an XMRig unit that is not running on the new image is reported" has_row "bad M13: the reinstalled rig's XMRig unit is not running on the new image"
must "an XMRig unit that is not running after the commit reboot is reported" has_row "bad M13: the reinstalled rig's XMRig unit did not return after the commit reboot"
must "an XMRig unit that is not running fails the run" test "$rc" -ne 0

node_on
snap_modes=(ok ok)
HASH_RESULTS=(0)
scenario
rc=$?
must "an idle miner before the reinstall stops the run" test "$rc" -eq 1
must "an idle miner before the reinstall is reported as not mining" has_row "bad M13: the installed rig is not mining at a nonzero hashrate before the reinstall"
must "nothing is reinstalled over an idle miner" test "$(count virt)" -eq 0

snap_modes=(ok ok)
HASH_RESULTS=(1 0 0)
scenario
rc=$?
must "an idle miner after the reinstall fails the run" test "$rc" -ne 0
must "a live miner before the reinstall is recorded as mining" has_row "ok M13: the installed rig mines at a nonzero hashrate before the reinstall"
must "an idle miner after the reinstall is reported as not mining on the new image" has_row "bad M13: the reinstalled rig is not mining at a nonzero hashrate on the new image"
must "an idle miner after the commit reboot is reported as stopped" has_row "bad M13: the reinstalled rig stopped mining across the commit reboot"
mustnot "an idle miner after the reinstall is never reported as mining" has_row "ok M13: the reinstalled rig mines"

snap_modes=(ok ok)
HASH_RESULTS=(1 1 1)
ADOPT_STATE_RC=0
scenario
rc=$?
must "a live miner before the reinstall is recorded" has_row "ok M13: the installed rig mines at a nonzero hashrate before the reinstall"
must "a live miner mines on the new image" has_row "ok M13: the reinstalled rig mines at a nonzero hashrate on the new image"
must "a live miner returns mining after the commit reboot" has_row "ok M13: the reinstalled rig returns mining unaided after the commit reboot, at a nonzero hashrate"
must "the same adopted worker is read after the commit reboot" has_row "ok M13: the coordinator still reads the rig as the same adopted worker"
must "a live run with a coordinator returns 0" test "$rc" -eq 0

snap_modes=(ok ok)
HASH_RESULTS=(1 1 1)
ADOPT_STATE_RC=1
scenario
rc=$?
must "a lost adopted worker after the commit reboot is reported" has_row "bad M13: the coordinator no longer reads the rig as the same adopted worker"
must "a lost adopted worker fails the run" test "$rc" -ne 0
node_off

make_clean_fixtures() {
    rm -f "$work"/clean/*
    mkdir -p "$work/clean"
    : >"$work/clean/rig-coord.img"
    : >"$work/clean/rig-coord.log"
    : >"$work/clean/target.img"
}

make_clean_fixtures
: >"$rows_file"
(
    VM=rig DISK="$work/clean/rig.img" SERIAL="$work/clean/rig.log"
    _rigkeep_teardown "$work/clean/target.img"
)
rc=$?
must "a clean teardown returns 0" test "$rc" -eq 0
mustnot "a clean teardown reports no cleanup failure" has_row "bad M13 cleanup"
must "the coordinator disk is removed" test ! -e "$work/clean/rig-coord.img"
must "the coordinator console capture is removed" test ! -e "$work/clean/rig-coord.log"
must "the target disk is removed" test ! -e "$work/clean/target.img"

make_clean_fixtures
: >"$rows_file"
(
    VM=rig DISK="$work/clean/rig.img" SERIAL="$work/clean/rig.log"
    VIRSH_LIST=rig-coord VIRSH_RC=1
    rm() { return 1; }
    _rigkeep_teardown "$work/clean/target.img"
)
rc=$?
must "a teardown that leaves its fixtures returns nonzero" test "$rc" -ne 0
must "each surviving fixture is recorded as a cleanup failure" test "$(grep -c '^bad M13 cleanup' "$rows_file")" -eq 4

make_clean_fixtures
: >"$rows_file"
(
    VM=rig DISK="$work/clean/rig.img" SERIAL="$work/clean/rig.log"
    VIRSH_LIST=rig-coord VIRSH_RC=1
    rm() { return 1; }
    _rigkeep_run() { return 0; }
    phase_rigkeep
)
rc=$?
must "a phase whose run succeeded still fails when its fixtures survive" test "$rc" -ne 0
must "the phase records the surviving coordinator disk" has_row "bad M13 cleanup: the coordinator disk survived"

make_clean_fixtures
: >"$rows_file"
(
    VM=rig DISK="$work/clean/rig.img" SERIAL="$work/clean/rig.log"
    VIRSH_LIST_RC=1
    _rigkeep_teardown "$work/clean/target.img"
)
rc=$?
must "a teardown that cannot query libvirt returns nonzero" test "$rc" -ne 0
must "a teardown that cannot query libvirt says so" has_row "bad M13 cleanup: libvirt could not list the guests"

printf 'rigkeep rows self-test: PASS (%d cases)\n' "$cases"
