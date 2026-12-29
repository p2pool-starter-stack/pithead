# shellcheck shell=bash
uplink_v6_row() {
    local out="" file_ok=0 read_ok=0
    _ssh 'grep -qx "DHCP=ipv4" /etc/systemd/network/10-wired.network && grep -qx "IPv6AcceptRA=no" /etc/systemd/network/10-wired.network' && file_ok=1
    if out=$(_ssh 'ip -6 -o addr show scope global && ip -6 route show proto ra && ip -6 route show proto dhcp && echo v6-read-end') &&
        [ "$(printf '%s' "$out" | tr -d '\r\n ')" = v6-read-end ]; then
        read_ok=1
    fi
    if [ "$file_ok" = 1 ] && [ "$read_ok" = 1 ]; then
        ok "uplink takes no global IPv6 address, RA route or DHCPv6 lease"
    else
        bad "uplink IPv6 row failed (network file has DHCP=ipv4 and IPv6AcceptRA=no: $file_ok; guest read clean: $read_ok; IPv6 address or route lines read: $(printf '%s\n' "$out" | grep -cv -e '^[[:space:]]*$' -e '^v6-read-end'))"
    fi
}
