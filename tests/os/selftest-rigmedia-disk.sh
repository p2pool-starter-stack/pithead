#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE/../.." || exit 1
# shellcheck source=tests/os/rigmedia-disk-leg.sh
source "$HERE/rigmedia-disk-leg.sh"
export OS_RUN_SUITE=1
# shellcheck source=tests/os/phases/rigmedia.sh
source "$HERE/phases/rigmedia.sh"
scratch=$(mktemp -d) || exit 1
[ -d "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
failures=0
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    failures=$((failures + 1))
}
expect() {
    local label=$1 want=$2 rc=0
    shift 2
    "$@" || rc=$?
    [ "$rc" = "$want" ] || fail "$label: rc $rc, want $want"
}

stick_line='DISK /dev/sda usb esp,system-a,system-b,data'
other_line='DISK /dev/vda - EFI_System_Partition,existing-root'
tail_lines=$'DATAMOUNT /dev/sda4\nDATAUNIT /dev/sda4'
two_disks=$'STICK /dev/sda\n'"$stick_line"$'\n'"$other_line"$'\n'"$tail_lines"
one_disk=$'STICK /dev/sda\n'"$stick_line"$'\n'"$tail_lines"

expect inventory-two-disks 0 rigmedia_disk_inventory_verdict "$two_disks" with-internal
expect inventory-stick-only 0 rigmedia_disk_inventory_verdict "$one_disk" stick-only
expect inventory-extra-disk-in-stick-only 1 rigmedia_disk_inventory_verdict "$two_disks" stick-only
expect inventory-missing-disk-with-internal 1 rigmedia_disk_inventory_verdict "$one_disk" with-internal
expect inventory-unknown-mode 1 rigmedia_disk_inventory_verdict "$two_disks" both
expect inventory-no-stick-line 1 rigmedia_disk_inventory_verdict "${two_disks#*$'\n'}" with-internal
expect inventory-empty 1 rigmedia_disk_inventory_verdict "" stick-only
expect inventory-stick-lost-slot-b 1 rigmedia_disk_inventory_verdict "${two_disks/system-a,system-b,/system-a,}" with-internal
expect inventory-stick-lost-data 1 rigmedia_disk_inventory_verdict "${two_disks/,data/}" with-internal
expect inventory-stick-not-usb 1 rigmedia_disk_inventory_verdict "${two_disks/sda usb/sda -}" with-internal
expect inventory-internal-gained-data 1 rigmedia_disk_inventory_verdict "${two_disks/existing-root/existing-root,data}" with-internal
expect inventory-internal-repartitioned 1 rigmedia_disk_inventory_verdict "${two_disks/EFI_System_Partition,existing-root/esp,system-a,system-b,data}" with-internal
expect inventory-internal-wiped 1 rigmedia_disk_inventory_verdict "${two_disks/EFI_System_Partition,existing-root/-}" with-internal
expect inventory-internal-on-usb 1 rigmedia_disk_inventory_verdict "${two_disks/vda -/vda usb}" with-internal
expect inventory-stick-missing-from-disks 1 rigmedia_disk_inventory_verdict "${two_disks/DISK \/dev\/sda usb esp,system-a,system-b,data/}" with-internal
expect inventory-malformed-line 1 rigmedia_disk_inventory_verdict "${two_disks/ - EFI_System_Partition,existing-root/ - EFI_System_Partition existing-root}" with-internal
expect inventory-second-stick-line 1 rigmedia_disk_inventory_verdict "$two_disks"$'\n'"$stick_line" with-internal

expect data-on-stick 0 rigmedia_disk_data_verdict "$two_disks"
expect data-mounted-from-internal 1 rigmedia_disk_data_verdict "${two_disks/DATAMOUNT \/dev\/sda4/DATAMOUNT \/dev\/vda2}"
expect data-unit-names-internal 1 rigmedia_disk_data_verdict "${two_disks/DATAUNIT \/dev\/sda4/DATAUNIT \/dev\/vda2}"
expect data-wrong-partition 1 rigmedia_disk_data_verdict "${two_disks/DATAMOUNT \/dev\/sda4/DATAMOUNT \/dev\/sda3}"
expect data-unit-missing 1 rigmedia_disk_data_verdict "${two_disks/DATAUNIT \/dev\/sda4/DATAUNIT}"
expect data-no-stick 1 rigmedia_disk_data_verdict $'DATAMOUNT /dev/sda4\nDATAUNIT /dev/sda4'

expect stick-parsed 0 test "$(rigmedia_disk_stick "$two_disks")" = /dev/sda
expect stick-absent 0 test -z "$(rigmedia_disk_stick "$stick_line")"

repart_named=$'Adding new partition 3 to partition table.\nApplying changes to /dev/sda.\nWriting new partition table.\nformatting /dev/sda4'
repart_silent=$'Adding new partition 3 to partition table.\nWriting new partition table.'
expect repart-names-stick-only 0 rigmedia_disk_repart_verdict "$repart_named" /dev/sda
expect repart-names-internal 1 rigmedia_disk_repart_verdict "$repart_named"$'\nGrowing /dev/vda2' /dev/sda
expect repart-names-only-internal 1 rigmedia_disk_repart_verdict "Applying changes to /dev/vda." /dev/sda
expect repart-names-internal-partition 1 rigmedia_disk_repart_verdict "Formatting /dev/vda1" /dev/sda
expect repart-names-nvme-internal 1 rigmedia_disk_repart_verdict "Applying changes to /dev/nvme0n1p3." /dev/sda
expect repart-names-no-device 1 rigmedia_disk_repart_verdict "$repart_silent" /dev/sda
expect repart-no-record 1 rigmedia_disk_repart_verdict "-- No entries --" /dev/sda
expect repart-empty 1 rigmedia_disk_repart_verdict "" /dev/sda
expect repart-no-stick 1 rigmedia_disk_repart_verdict "$repart_named" ""

hash=$(printf x | sha256sum | cut -d' ' -f1)
other=$(printf y | sha256sum | cut -d' ' -f1)
expect hash-identical 0 rigmedia_disk_hash_verdict "$hash" "$hash"
expect hash-changed 1 rigmedia_disk_hash_verdict "$hash" "$other"
expect hash-both-empty 1 rigmedia_disk_hash_verdict "" ""
expect hash-after-missing 1 rigmedia_disk_hash_verdict "$hash" ""
expect hash-not-a-digest 1 rigmedia_disk_hash_verdict "hash" "hash"

table_ok=$'Number  Start (sector)    End (sector)  Size       Code  Name\n   1            2048          526335   256.0 MiB   EF00  EFI System Partition\n   2          526336         1574911   512.0 MiB   8304  existing-root'
expect fixture-ok 0 rigmedia_disk_fixture_verdict "$table_ok"
expect fixture-blank 1 rigmedia_disk_fixture_verdict $'Number  Start (sector)    End (sector)  Size       Code  Name'
expect fixture-no-esp 1 rigmedia_disk_fixture_verdict "${table_ok/EF00/8300}"
expect fixture-no-root 1 rigmedia_disk_fixture_verdict "${table_ok/existing-root/data}"
expect fixture-extra-partition 1 rigmedia_disk_fixture_verdict "$table_ok"$'\n   3         1574912         1580000   2.5 MiB   8300  extra'

for scenario in ready partition loop absent format-root format-esp mount write unmount detach ownership foreign-mount; do
    (
        CASE="$scratch/$scenario"
        mkdir "$CASE"
        TRACE="$CASE/trace"
        : >"$TRACE"
        timeout() {
            [ "$1" = -k ] && [ "$2" = 5 ] && [ "$3" = 10 ] || exit 93
            shift 3
            printf 'bounded %s\n' "$1" >>"$TRACE"
            "$@"
        }
        sgdisk() {
            [ "$scenario" != partition ] || return 1
            for want in -n1:0:+256M -t1:EF00 "-c1:EFI System Partition" -n2:0:+512M -t2:8304 -c2:existing-root; do
                case "$(printf '|%s' "$@")|" in *"|$want|"*) ;; *) exit 94 ;; esac
            done
        }
        losetup() {
            case "$1" in
            -Pf)
                [ "$scenario" != loop ] || return 1
                printf '%s' "$3" >"$CASE/backing"
                [ "$scenario" = absent ] || touch "$CASE/loopp1" "$CASE/loopp2"
                printf '%s\n' "$CASE/loop"
                ;;
            --list)
                if [ "$scenario" = ownership ]; then printf 'foreign\n'; else cat "$CASE/backing"; fi
                ;;
            -d)
                echo detach >>"$TRACE"
                [ "$scenario" != detach ]
                ;;
            *) exit 91 ;;
            esac
        }
        sleep() { echo sleep >>"$TRACE"; }
        mkfs.ext4() {
            local stage_arg=${*: -2:1}
            echo format-root >>"$TRACE"
            [ "$scenario" != format-root ] || return 1
            [ -s "${stage_arg}/etc/os-release" ] || exit 95
            [ -s "${stage_arg}/boot/vmlinuz" ] || exit 95
            printf '%s' "${stage_arg}" >"$CASE/stage"
        }
        mkfs.vfat() {
            echo format-esp >>"$TRACE"
            [ "$scenario" != format-esp ]
        }
        mktemp() { command mktemp -d "$CASE/tmp.XXXXXX"; }
        mount() {
            echo mount >>"$TRACE"
            [ "$scenario" != mount ] || return 1
            touch "$CASE/mounted"
            if [ "$scenario" = write ]; then touch "$2/EFI"; fi
        }
        findmnt() {
            [ -f "$CASE/mounted" ] || return 1
            if [ "$scenario" = foreign-mount ]; then echo foreign; else echo "$CASE/loopp1"; fi
        }
        umount() {
            echo unmount >>"$TRACE"
            [ "$scenario" != unmount ] || return 1
            [ -f "$1/EFI/BOOT/BOOTX64.EFI" ] && [ -f "$1/loader/loader.conf" ] && cp -R "$1" "$CASE/esp-content"
            rm -rf "${1:?}"/*
        }
        rc=0
        rigmedia_disk_seed "$CASE/disk.img" >"$CASE/output" 2>&1 || rc=$?
        if [ "$scenario" = ready ]; then
            [ "$rc" -eq 0 ] || {
                cat "$CASE/output"
                exit 1
            }
            [ -f "$CASE/esp-content/EFI/BOOT/BOOTX64.EFI" ] || exit 1
            [ -f "$CASE/esp-content/loader/loader.conf" ] || exit 1
            for op in sgdisk mkfs.ext4 mkfs.vfat mount findmnt umount; do
                [ "$(grep -c "^bounded $op$" "$TRACE")" -ge 1 ] || exit 1
            done
        else
            [ "$rc" -ne 0 ] || {
                echo "$scenario fixture incorrectly succeeded"
                exit 1
            }
            grep -q 'rigmedia disk fixture failed:' "$CASE/output" || exit 1
        fi
        case "$scenario" in
        unmount | ownership | foreign-mount) ! grep -qx detach "$TRACE" || exit 1 ;;
        partition | loop) ! grep -qx detach "$TRACE" || exit 1 ;;
        *) grep -qx detach "$TRACE" || exit 1 ;;
        esac
        if [ -f "$CASE/stage" ]; then [ ! -e "$(cat "$CASE/stage")" ] || [ "$scenario" = unmount ] || [ "$scenario" = ownership ] || [ "$scenario" = foreign-mount ] || exit 1; fi
        case "$scenario" in
        ready | format-esp | format-root | mount | write | detach)
            [ -z "$(find "$CASE" -maxdepth 1 -name 'tmp.*' -print -quit)" ] || exit 1
            ;;
        esac
    ) || fail "seed scenario $scenario"
done

(
    fake_probe=$two_disks
    ok() { printf 'ok: %s\n' "$1" >>"$scratch/rows"; }
    bad() { printf 'bad: %s\n' "$1" >>"$scratch/rows"; }
    rigmedia_disk_probe() { printf '%s\n' "$fake_probe"; }
    : >"$scratch/rows"
    rigmedia_disk_rows with-internal "first boot"
    [ "$(grep -c '^ok:' "$scratch/rows")" = 2 ] && ! grep -q '^bad:' "$scratch/rows" || exit 1
    : >"$scratch/rows"
    fake_probe=$one_disk
    rigmedia_disk_rows with-internal "after"
    [ "$(grep -c '^bad:' "$scratch/rows")" = 1 ] && grep -q 'not the with-internal layout' "$scratch/rows" || exit 1
    : >"$scratch/rows"
    fake_probe=$two_disks
    rigmedia_disk_rows with-internal "first boot"
    : >"$scratch/rows"
    rigmedia_disk_repart_journal() { printf '%s\n' "$repart_named"; }
    rigmedia_disk_repart_rows
    grep -q '^ok: first boot: systemd-repart.s journal names only the stick disk' "$scratch/rows" || exit 1
    : >"$scratch/rows"
    rigmedia_disk_repart_journal() { printf '%s\n' "$repart_silent"; }
    rigmedia_disk_repart_rows
    grep -q '^bad: first boot: systemd-repart' "$scratch/rows" || exit 1
    : >"$scratch/rows"
    rigmedia_disk_repart_journal() { printf 'Applying changes to /dev/vda.\n'; }
    rigmedia_disk_repart_rows
    grep -q '^bad: first boot: systemd-repart' "$scratch/rows" || exit 1
) || fail "row wiring"

(
    FAIL=0 KEEP=0 cycles=""
    info() { printf '%s\n' "$*" >>"$scratch/info.log"; }
    _rigmedia_cycle() {
        cycles+="$1 "
        if [ "$1" = with-internal ]; then
            printf 'first console\n' >"$SERIAL"
        else
            : >"$SERIAL"
            printf 'second console\n' >"$SERIAL"
        fi
        FAIL=$((FAIL + ${RIGMEDIA_SELFTEST_FAILS:-0}))
        return "${RIGMEDIA_SELFTEST_RC:-0}"
    }
    SERIAL="$scratch/serial"
    rm -f "$SERIAL.failed" "$scratch/info.log"
    phase_rigmedia
    [ "$cycles" = "with-internal stick-only " ] || exit 1
    [ ! -f "$SERIAL.failed" ] || exit 1
    cycles="" KEEP=1 RIGMEDIA_SELFTEST_FAILS=0
    phase_rigmedia
    [ "$cycles" = "with-internal stick-only " ] || exit 1
    cycles="" KEEP=0 RIGMEDIA_SELFTEST_FAILS=1
    : >"$scratch/info.log"
    phase_rigmedia
    [ "$cycles" = "with-internal stick-only " ] || exit 1
    [ "$(cat "$SERIAL.failed")" = "first console" ] || exit 1
    grep -q "console from the failed rigmedia cycle kept at $SERIAL.failed" "$scratch/info.log" || exit 1
    cycles="" KEEP=1 RIGMEDIA_SELFTEST_FAILS=1
    : >"$scratch/info.log"
    phase_rigmedia
    [ "$cycles" = "with-internal " ] || exit 1
    grep -q 'rigmedia cycle: stick-only skipped' "$scratch/info.log" || exit 1
    cycles="" KEEP=0 RIGMEDIA_SELFTEST_FAILS=1 RIGMEDIA_SELFTEST_RC=1
    phase_rigmedia
    [ "$cycles" = "with-internal stick-only " ]
) || fail "phase cycle order"

(
    FAIL=0 KEEP=0 ip="" calls=""
    info() { :; }
    ok() { :; }
    bad() {
        printf 'bad: %s\n' "$1" >&2
        return 1
    }
    SERIAL="$scratch/cycle-serial"
    DISK="$scratch/cycle-disk"
    VM="rigmedia-selftest"
    _build_image() { printf '%s\n' /fake.img; }
    vm_destroy_or_refuse() { :; }
    _rigmedia_stage_image() { :; }
    qemu-img() { :; }
    export TMPDIR="$scratch"
    rm() {
        local arg
        for arg in "$@"; do
            case "$arg" in "" | -* | "$scratch"/*) ;; *) return 0 ;; esac
        done
        command rm "$@"
    }
    rigmedia_disk_prepare() { calls+="prepare "; }
    _rigmedia_before_hash_or_cleanup() { RIGMEDIA_HASH=before; }
    _rigmedia_after_hash_or_cleanup() { RIGMEDIA_HASH=after; }
    _rigmedia_remove_target() { :; }
    kvm_preflight() { :; }
    virt-install() { :; }
    _wait_dhcp_ip() { ip=127.0.0.1; }
    _wait_ssh() { printf 'pit-ABC123\n' >"$SERIAL"; }
    rigmedia_disk_rows() { calls+="disk-rows:$1:$2 "; }
    rigmedia_disk_repart_rows() { calls+="repart-rows "; }
    _wait_setup_page() { :; }
    curl() {
        local arg prev="" url="" jar=""
        for arg in "$@"; do
            [ "$prev" = -c ] && jar=$arg
            case "$arg" in https://*) url=$arg ;; esac
            prev=$arg
        done
        case "$url" in
        */auth) printf 'wizard_session\n' >>"$jar" ;;
        */api/handoff) printf '{"worker":{}}' ;;
        */submit | */handoff-ack) printf '200' ;;
        esac
        return 0
    }
    _rig_mining_up() { :; }
    _ssh() { :; }
    _rigmedia_containers_or_cleanup() { RIGMEDIA_CONTAINERS=""; }
    _rigmedia_journal_or_cleanup() { RIGMEDIA_JOURNAL=1; }
    _reboot_wait() { :; }
    rigmedia_update_leg() { calls+="update-leg "; }
    rigmedia_refusal_leg() { calls+="refusal-leg "; }
    rigmedia_fallback_leg() { calls+="fallback-leg "; }
    rigmedia_revoke_leg() { calls+="revoke-leg "; }
    _rigmedia_quiesce_or_cleanup() { :; }
    rigmedia_disk_hash_verdict() { calls+="hash-verdict:$1:$2 "; }
    sentinel=$(mktemp "$scratch/rigmedia-selftest-sentinel.XXXXXX") || exit 1
    [ -f "$sentinel" ] || exit 1
    printf 'keep\n' >"$sentinel"
    rm -f "$sentinel"
    [ ! -f "$sentinel" ] || exit 1
    printf 'keep\n' >"$scratch/rigmedia-selftest-guard"
    rm -f "$scratch/rigmedia-selftest-guard" "/rigmedia-selftest-outside-$$"
    [ -f "$scratch/rigmedia-selftest-guard" ] || exit 1
    command rm -f "$scratch/rigmedia-selftest-guard"
    _rigmedia_cycle with-internal
    [ "$calls" = "prepare disk-rows:with-internal:first boot repart-rows update-leg refusal-leg fallback-leg revoke-leg disk-rows:with-internal:after the update and reboot cycle hash-verdict:before:after " ] || {
        printf 'unexpected cycle calls: %s\n' "$calls" >&2
        exit 1
    }
    calls=""
    _rigmedia_cycle stick-only
    [ "$calls" = "disk-rows:stick-only:first boot repart-rows update-leg disk-rows:stick-only:after the update and reboot cycle " ] || {
        printf 'unexpected stick-only cycle calls: %s\n' "$calls" >&2
        exit 1
    }
) || fail "cycle disk and hash calls"

[ "$failures" -eq 0 ] || exit 1
echo "rigmedia-disk: PASS"
