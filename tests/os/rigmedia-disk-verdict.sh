# shellcheck shell=bash
RIGMEDIA_DISK_STICK_LABELS="esp,system-a,system-b,data"
RIGMEDIA_DISK_INTERNAL_LABELS="EFI_System_Partition,existing-root"

rigmedia_disk_fixture_verdict() {
    local table=$1 count
    count=$(printf '%s\n' "$table" | grep -cE '^ +[0-9]+ ')
    [ "$count" = 2 ] || return 1
    printf '%s\n' "$table" | grep -qE '^ +1 .* EF00 +EFI System Partition$' || return 1
    printf '%s\n' "$table" | grep -qE '^ +2 .* 83[0-9A-F]{2} +existing-root$' || return 1
}

rigmedia_disk_stick() {
    printf '%s\n' "$1" | awk '$1 == "STICK" && NF == 2 { print $2; exit }'
}

rigmedia_disk_inventory_verdict() {
    local probe=$1 mode=$2 stick disks internal_count line tran labels dev stick_seen=0 internal_seen=0
    stick=$(rigmedia_disk_stick "$probe")
    case "$stick" in /dev/?*) ;; *) return 1 ;; esac
    disks=$(printf '%s\n' "$probe" | awk '$1 == "DISK"')
    [ -n "$disks" ] || return 1
    while IFS= read -r line; do
        read -r _ dev tran labels extra <<<"$line"
        [ -n "$labels" ] && [ -z "$extra" ] || return 1
        if [ "$dev" = "$stick" ]; then
            [ "$tran" = usb ] && [ "$labels" = "$RIGMEDIA_DISK_STICK_LABELS" ] || return 1
            stick_seen=$((stick_seen + 1))
        else
            [ "$tran" != usb ] && [ "$labels" = "$RIGMEDIA_DISK_INTERNAL_LABELS" ] || return 1
            internal_seen=$((internal_seen + 1))
        fi
    done <<<"$disks"
    [ "$stick_seen" = 1 ] || return 1
    case "$mode" in
    with-internal) internal_count=1 ;;
    stick-only) internal_count=0 ;;
    *) return 1 ;;
    esac
    [ "$internal_seen" = "$internal_count" ]
}

rigmedia_disk_data_verdict() {
    local probe=$1 stick mount unit
    stick=$(rigmedia_disk_stick "$probe")
    case "$stick" in /dev/?*) ;; *) return 1 ;; esac
    mount=$(printf '%s\n' "$probe" | awk '$1 == "DATAMOUNT" && NF == 2 { print $2; exit }')
    unit=$(printf '%s\n' "$probe" | awk '$1 == "DATAUNIT" && NF == 2 { print $2; exit }')
    [ "$mount" = "${stick}4" ] && [ "$unit" = "${stick}4" ]
}

rigmedia_disk_repart_verdict() {
    local journal=$1 stick=$2 named dev
    case "$stick" in /dev/?*) ;; *) return 1 ;; esac
    named=$(printf '%s\n' "$journal" | grep -oE '/dev/(sd[a-z]+|vd[a-z]+|xvd[a-z]+|hd[a-z]+|nvme[0-9]+n[0-9]+|mmcblk[0-9]+)' | sort -u)
    if [ -n "$named" ]; then
        while IFS= read -r dev; do
            [ "$dev" = "$stick" ] || return 1
        done <<<"$named"
        return 0
    fi
    printf '%s\n' "$journal" | grep -qiE 'adding new partition|writing new partition table' || return 1
    return 3
}

rigmedia_disk_hash_verdict() {
    case "$1" in
    *[!0-9a-f]* | "") return 1 ;;
    esac
    [ "${#1}" = 64 ] && [ "$1" = "$2" ]
}
