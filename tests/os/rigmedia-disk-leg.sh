# shellcheck shell=bash
# shellcheck source=tests/os/rigmedia-disk-verdict.sh
source "${BASH_SOURCE[0]%/*}/rigmedia-disk-verdict.sh"

rigmedia_disk_seed() {
    (
        local path=$1 loop="" mnt="" stage="" rc backing source mount_rc tries=0 step="partition table"
        trap '
            rc=$?
            trap - EXIT
            if [ -n "$loop" ] && { ! backing=$(timeout -k 5 10 losetup --list --noheadings --output BACK-FILE "$loop") || [ "$backing" != "$path" ]; }; then
                printf "rigmedia disk fixture failed: cleanup ownership unverified; resources retained\n" >&2
                exit 2
            fi
            if [ -n "$mnt" ]; then
                mount_rc=0
                source=$(timeout -k 5 10 findmnt --mountpoint "$mnt" --noheadings --output SOURCE) || mount_rc=$?
                case "$mount_rc:$source" in
                "0:${loop}p1")
                    timeout -k 5 10 umount "$mnt" || {
                        printf "rigmedia disk fixture failed: unmount; resources retained\n" >&2
                        exit 2
                    }
                    ;;
                1:) ;;
                *)
                    printf "rigmedia disk fixture failed: mount ownership unverified; resources retained\n" >&2
                    exit 2
                    ;;
                esac
                rmdir "$mnt" || rc=2
            fi
            [ -z "$stage" ] || rm -rf "$stage" || rc=2
            if [ -n "$loop" ]; then
                timeout -k 5 10 losetup -d "$loop" || rc=2
            fi
            [ "$rc" -eq 0 ] || printf "rigmedia disk fixture failed: %s\n" "$step" >&2
            exit "$rc"
        ' EXIT
        trap 'exit 2' HUP INT TERM
        path=$(readlink -f "$path") || exit 2
        timeout -k 5 10 sgdisk -n1:0:+256M -t1:EF00 -c1:"EFI System Partition" \
            -n2:0:+512M -t2:8304 -c2:existing-root "$path" >/dev/null || exit 2
        step="loop attachment"
        loop=$(timeout -k 5 10 losetup -Pf --show "$path") || exit 2
        [ -n "$loop" ] || exit 2
        step="partition readiness after 5 seconds"
        while { [ ! -e "${loop}p1" ] || [ ! -e "${loop}p2" ]; } && [ "$tries" -lt 50 ]; do
            sleep 0.1
            tries=$((tries + 1))
        done
        [ -e "${loop}p1" ] && [ -e "${loop}p2" ] || exit 2
        step="root content"
        stage=$(mktemp -d) || exit 2
        mkdir -p "$stage/etc" "$stage/boot" "$stage/sbin" || exit 2
        printf 'NAME="Existing OS"\nID=existing\n' >"$stage/etc/os-release" || exit 2
        printf 'existing kernel stub\n' >"$stage/boot/vmlinuz" || exit 2
        printf '#!/bin/sh\nexit 0\n' >"$stage/sbin/init" || exit 2
        step="root formatting"
        timeout -k 5 10 mkfs.ext4 -q -F -L existing-root -d "$stage" "${loop}p2" >/dev/null || exit 2
        step="ESP formatting"
        timeout -k 5 10 mkfs.vfat -F 32 -n EXISTOS "${loop}p1" >/dev/null || exit 2
        step="mount directory"
        mnt=$(mktemp -d) || exit 2
        step="mount"
        timeout -k 5 10 mount "${loop}p1" "$mnt" || exit 2
        step="ESP content"
        mkdir -p "$mnt/EFI/BOOT" "$mnt/loader" || exit 2
        printf 'existing bootloader stub\n' >"$mnt/EFI/BOOT/BOOTX64.EFI" || exit 2
        printf 'default existing\n' >"$mnt/loader/loader.conf" || exit 2
        step="cleanup"
    )
}

rigmedia_disk_prepare() {
    local path=$1 table
    rigmedia_disk_seed "$path" || return 1
    table=$(timeout -k 5 10 sgdisk -p "$path" 2>/dev/null) || return 1
    rigmedia_disk_fixture_verdict "$table"
}

rigmedia_disk_probe() {
    SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-60}" _ssh 'bash -s' <<'EOS' | tr -d '\r'
root=$(findmnt -no SOURCE / 2>/dev/null)
stick=$(lsblk -no PKNAME "$root" 2>/dev/null | head -1)
[ -z "$stick" ] || printf 'STICK /dev/%s\n' "$stick"
lsblk -dnpo NAME,TYPE,TRAN 2>/dev/null | awk '$2 == "disk" { print $1, ($3 == "" ? "-" : $3) }' |
    while read -r dev tran; do
        labels=$(lsblk -nlo TYPE,PARTLABEL "$dev" 2>/dev/null |
            awk '$1 == "part" { $1 = ""; sub(/^ /, ""); gsub(/ /, "_"); print }' | paste -sd, -)
        printf 'DISK %s %s %s\n' "$dev" "$tran" "${labels:--}"
    done
printf 'DATAMOUNT %s\n' "$(findmnt -no SOURCE /data 2>/dev/null)"
printf 'DATAUNIT %s\n' "$(sed -n 's/^What=//p' /run/systemd/generator/data.mount 2>/dev/null | head -1)"
EOS
}

rigmedia_disk_repart_journal() {
    SSH_TIMEOUT="${SSH_PROBE_TIMEOUT:-60}" _ssh 'journalctl -b -u systemd-repart.service -o cat --no-pager 2>&1' | tr -d '\r'
}

rigmedia_disk_rows() {
    local mode=$1 when=$2 probe
    probe=$(rigmedia_disk_probe)
    if rigmedia_disk_inventory_verdict "$probe" "$mode"; then
        ok "$when: the guest sees the stick ($RIGMEDIA_DISK_STICK_LABELS) and ${mode//-/ } disks as expected"
    else
        bad "$when: the guest's disk inventory is not the $mode layout (probe: $(printf '%s' "$probe" | tr '\n' ';' | cut -c1-400))"
    fi
    if rigmedia_disk_data_verdict "$probe"; then
        ok "$when: /data and the generated data.mount both name the stick's own fourth partition"
    else
        bad "$when: /data is not on the stick's fourth partition (probe: $(printf '%s' "$probe" | tr '\n' ';' | cut -c1-400))"
    fi
    RIGMEDIA_DISK_PROBE=$probe
}

rigmedia_disk_repart_rows() {
    local journal rc=0
    journal=$(rigmedia_disk_repart_journal)
    rigmedia_disk_repart_verdict "$journal" "$(rigmedia_disk_stick "$RIGMEDIA_DISK_PROBE")" || rc=$?
    case "$rc" in
    0) ok "first boot: systemd-repart's journal names only the stick disk" ;;
    3) ok "first boot: systemd-repart ran and added partitions, its journal names no device; the disk inventory (and in case A the after-hash) pin its target" ;;
    *) bad "first boot: systemd-repart's journal does not show a run confined to the stick (journal: $(printf '%s' "$journal" | tr '\n' ';' | cut -c1-600))" ;;
    esac
}
