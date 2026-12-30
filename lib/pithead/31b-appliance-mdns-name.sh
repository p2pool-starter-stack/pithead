appliance_mdns_label() {
    local label
    label=$(printf '%s' "${1,,}" | tr -c 'a-z0-9' '-' | sed 's/--*/-/g; s/^-//; s/-$//' | cut -c1-55 | sed 's/-$//')
    printf '%s' "$label"
}

appliance_mdns_taken() {
    python3 - "$1" "$(hostname -I 2>/dev/null)" <<'PY'
import os, socket, struct, sys, time

label, own = sys.argv[1].lower(), set(sys.argv[2].split())
qname = b"".join(bytes([len(p)]) + p for p in (label + ".local").encode().split(b".")) + b"\0"
query = struct.pack(">6H", 0, 0, 1, 0, 0, 0) + qname + struct.pack(">2H", 1, 1)
dest = (os.environ.get("PITHEAD_MDNS_ADDR", "224.0.0.251"), int(os.environ.get("PITHEAD_MDNS_PORT", "5353")))
try:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255)
    sock.bind(("", 0))
except OSError:
    sys.exit(2)
deadline = time.monotonic() + 1.6
sent, next_send = 0, 0.0
while time.monotonic() < deadline:
    if sent < 3 and time.monotonic() >= next_send:
        try:
            sock.sendto(query, dest)
        except OSError:
            sys.exit(2)
        sent, next_send = sent + 1, time.monotonic() + 0.5
    sock.settimeout(0.2)
    try:
        data, src = sock.recvfrom(9000)
    except socket.timeout:
        continue
    except OSError:
        sys.exit(2)
    if src[0] in own:
        continue
    if len(data) > 12 and data[2] & 0x80 and struct.unpack(">H", data[6:8])[0] and qname in data.lower():
        sys.exit(0)
sys.exit(1)
PY
}

appliance_claim_mdns_label() {
    local base="$1" candidate n=0 rc
    while :; do
        if [ "$n" -eq 0 ]; then
            candidate=$base
        else
            candidate="$(printf '%s' "$base" | cut -c1-$((63 - ${#n} - 1)) | sed 's/-$//')-$n"
        fi
        if [ "${#candidate}" -gt 63 ]; then
            candidate="$(printf '%s' "$candidate" | cut -c1-63 | sed 's/-$//')"
        fi
        rc=0
        appliance_mdns_taken "$candidate" || rc=$?
        if [ "$rc" -eq 2 ]; then
            printf '%s' "$base"
            return 2
        fi
        if [ "$rc" -ne 0 ]; then
            printf '%s' "$candidate"
            return 0
        fi
        n=$((n + 1))
    done
}

appliance_avahi_name() {
    busctl --system call org.freedesktop.Avahi / org.freedesktop.Avahi.Server GetHostNameFqdn 2>/dev/null |
        sed -n 's/^s "\(.*\)"$/\1/p' || true
}

appliance_published_name() {
    local published
    published=$(appliance_avahi_name)
    [ -n "$published" ] || published="$(hostname).local"
    printf '%s' "$published"
}

appliance_machine_name() {
    is_appliance || return 0
    local role="${1:-}" worker
    [ -n "$role" ] || [ "$(machine_role)" != rig ] || role=rig
    case "$role" in
    wizard) printf 'pithead-wizard' ;;
    rig)
        worker=$(appliance_mdns_label "$(jq -r '.worker // ""' "$PWD/rig.json" 2>/dev/null)")
        case "$worker" in "" | pithead | pithead-wizard) worker="rig${worker:+-$worker}" ;; esac
        printf '%s' "$worker"
        ;;
    *)
        worker=$(appliance_hostname_label)
        printf '%s' "${worker:-pithead}"
        ;;
    esac
}

rig_default_worker() {
    local saved="" token=""
    saved=$(jq -r '.worker // ""' "$PWD/rig.json" 2>/dev/null) || saved=""
    token=$(jq -r '.access_token // ""' "$PWD/rig.json" 2>/dev/null) || token=""
    if [ -n "$saved" ] && { ! boot_is_removable || [ -n "$token" ]; }; then
        printf '%s' "$saved"
        return 0
    fi
    local candidate draw
    for _ in 1 2 3 4 5 6 7 8; do
        draw=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
        candidate="rig-$draw"
        if appliance_mdns_taken "$candidate"; then
            continue
        fi
        printf '%s' "$candidate"
        return 0
    done
    printf '%s' "$candidate"
}

appliance_mdns_settle() {
    sleep 3
}

appliance_settled_mdns_label() {
    local base="$1" role="${2:-}" file="${PITHEAD_MACHINE_NAME_FILE:-$PWD/machine-name}" saved_base saved_label saved_state label rc=0 persist=1 write=1
    [ "$role" != wizard ] && ! boot_is_removable || persist=0
    [ "$persist" -eq 1 ] && [ "${PITHEAD_DRY_RUN:-0}" != 1 ] || write=0
    if [ "$persist" -eq 1 ] && [ -r "$file" ] && read -r saved_base saved_label saved_state <"$file" && [ "$saved_base" = "$base" ] && [ -n "$saved_label" ] && [ "${saved_state:-}" != unprobed ]; then
        printf '%s' "$saved_label"
        return 0
    fi
    if [ "$persist" -eq 1 ] && [ "$role" != rig ] && [ "$(machine_role)" != rig ] && [ ! -e "$file" ] && is_deployed && [ "$(hostname)" = "$base" ]; then
        [ "$write" -eq 0 ] || printf '%s %s\n' "$base" "$base" >"$file" 2>/dev/null || true
        printf '%s' "$base"
        return 0
    fi
    local planned="${PITHEAD_PLANNED_CLAIM:-}"
    if [ "${planned%% *}" = "$base" ]; then
        read -r _ label rc <<<"$planned"
    else
        label=$(appliance_claim_mdns_label "$base") || rc=$?
    fi
    if [ "$write" -eq 1 ]; then
        case "$rc" in
        0) printf '%s %s\n' "$base" "$label" >"$file" 2>/dev/null || true ;;
        2) printf '%s %s unprobed\n' "$base" "$label" >"$file" 2>/dev/null || true ;;
        esac
    fi
    printf '%s' "$label"
    return "$rc"
}

plan_dashboard_host() {
    resolve_dashboard_host
    is_appliance || return 0
    [ -z "${DASHBOARD_HOST:-}" ] || [ -n "$(appliance_hostname_label)" ] || return 0
    local name label published rc=0
    name=$(appliance_machine_name)
    label=$(PITHEAD_DRY_RUN=1 appliance_settled_mdns_label "$name") || rc=$?
    PITHEAD_PLANNED_CLAIM="$name $label $rc"
    HOST_IP="${label}.local"
    [ "$label" = "$(hostname)" ] || return 0
    published=$(appliance_avahi_name)
    case "$published" in "$label"-[0-9]*.local) HOST_IP=$published ;; esac
}

appliance_wait_interfaces() {
    local want="$1" limit="${PITHEAD_BOOT_IPV4_WAIT:-60}" waited=0
    case "$limit" in '' | *[!0-9]*) limit=60 ;; esac
    while [ "$(appliance_mdns_interfaces)" != "$want" ]; do
        if [ "$waited" -ge "$limit" ]; then
            warn "The network address did not return within ${limit}s of the rename; the address watch adds it when it arrives."
            return 0
        fi
        sleep 2
        waited=$((waited + 2))
    done
}

appliance_record_render_addresses() {
    [ -n "${PITHEAD_RENDER_ADDRESSES_FILE:-}" ] || return 0
    hostname -I 2>/dev/null | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ' >"$PITHEAD_RENDER_ADDRESSES_FILE" || true
}

appliance_published_host_mismatch() {
    is_appliance || return 0
    local published="${HOST_IP:-}" label
    published=$(appliance_avahi_name)
    [ -n "$published" ] || return 0
    [ "$published" != "${HOST_IP:-}" ] || return 0
    case "$published" in *-[0-9]*.local) ;; *) return 0 ;; esac
    label=${HOST_IP%.local}
    case "$published" in "$label"-[0-9]*.local) printf '%s' "$published" ;; esac
}

appliance_published_host_refresh() {
    local published_host
    published_host=$(appliance_published_host_mismatch) || return 0
    [ -n "$published_host" ] || return 0
    HOST_IP=$published_host
    render_env "$ENV_FILE"
    inject_service_configs
    [ "${1:-}" = tls ] && apply_refresh_appliance_tls
}
