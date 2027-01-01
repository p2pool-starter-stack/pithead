appliance_mdns_label() {
    local label="${1,,}"
    if [[ "$label" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
        printf '%s' "$label"
        return 0
    fi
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
    local base="$1" refused=" ${2:-} " candidate stem n=0 rc started="${3:-$SECONDS}"
    while [ "$n" -le 256 ] && [ $((SECONDS - started)) -lt 90 ]; do
        candidate=$base
        if [ "$n" -gt 0 ]; then
            stem=${base:0:$((62 - ${#n}))}
            while [ "${stem%-}" != "$stem" ]; do stem=${stem%-}; done
            candidate="$stem-$n"
        fi
        rc=0
        [[ "$refused" == *" $candidate "* ]] || appliance_mdns_taken "$candidate" || rc=$?
        [ "$rc" -ne 2 ] || break
        if [ "$rc" -ne 0 ]; then
            printf '%s' "$candidate"
            return 0
        fi
        n=$((n + 1))
    done
    printf '%s' "$base"
    return 2
}

appliance_release_label() {
    local pid="${PITHEAD_NAME_HOLD_PID:-}" waited=0
    PITHEAD_NAME_HOLD_PID=""
    [ -n "$pid" ] || return 0
    [ ! -r "/proc/$pid/cmdline" ] || grep -qa avahi-publish "/proc/$pid/cmdline" || return 0
    kill "$pid" 2>/dev/null || return 0
    while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 20 ]; do
        sleep 0.1
        waited=$((waited + 1))
    done
}

appliance_lan_ipv4() {
    hostname -I 2>/dev/null | tr ' ' '\n' | awk '/^[0-9.]+$/ { print; exit }'
}

appliance_hold_label() {
    local label="$1" addr answer waited=0 alive rc=2
    [ "$(appliance_avahi_name)" != "${label}.local" ] || return 0
    command -v avahi-publish >/dev/null 2>&1 || return 2
    addr=$(appliance_lan_ipv4)
    [ -n "$addr" ] || return 2
    answer=$(mktemp) || return 2
    LC_ALL=C avahi-publish -a -R "${label}.local" "$addr" </dev/null >"$answer" 2>&1 &
    PITHEAD_NAME_HOLD_PID=$!
    disown "$PITHEAD_NAME_HOLD_PID"
    while [ "$waited" -lt 50 ]; do
        alive=1
        kill -0 "$PITHEAD_NAME_HOLD_PID" 2>/dev/null || alive=0
        if grep -qE '^(Name collision|Failed to add address: Local name collision)' "$answer"; then
            rc=1
            break
        fi
        if grep -q '^Established' "$answer"; then
            rc=0
            break
        fi
        [ "$alive" -eq 1 ] || break
        sleep 0.1
        waited=$((waited + 1))
    done
    rm -f "$answer"
    [ "$rc" -eq 0 ] || appliance_release_label
    return "$rc"
}

appliance_reserve_label() {
    local base="$1" role="$2" label rc=0 held refused="" started=$SECONDS
    appliance_release_label
    PITHEAD_PLANNED_CLAIM=""
    label=$(PITHEAD_DRY_RUN=1 appliance_settled_mdns_label "$base" "$role") || rc=$?
    while :; do
        held=0
        appliance_hold_label "$label" || held=$?
        [ "$held" -eq 1 ] && [ "$rc" -eq 0 ] || break
        refused="$refused $label"
        label=$(appliance_claim_mdns_label "$base" "$refused" "$started") || rc=$?
    done
    PITHEAD_RESERVED_LABEL=$label
    PITHEAD_RESERVED_HOST="${label}.local"
    if [ "$held" -eq 1 ]; then
        rc=2
        PITHEAD_RESERVED_HOST=$(appliance_lan_ipv4)
    fi
    PITHEAD_PLANNED_CLAIM="$base $label $rc"
}

rig_record_worker() {
    local tmp
    tmp=$(mktemp "$PWD/.rig.json.XXXXXXXXXX") || return 1
    if ! { jq --arg w "$1" '.worker = $w' "$PWD/rig.json" >"$tmp" 2>/dev/null && chmod 600 "$tmp" && mv -f "$tmp" "$PWD/rig.json"; }; then
        rm -f "$tmp"
        return 1
    fi
}

appliance_reserve_rig_worker() {
    local asked
    PITHEAD_TAKEN_LABEL=""
    asked=$(rig_worker_label "$1")
    appliance_reserve_label "$asked" rig
    [ "$PITHEAD_RESERVED_LABEL" != "$asked" ] || return 0
    rig_record_worker "$PITHEAD_RESERVED_LABEL" || return 1
    PITHEAD_TAKEN_LABEL=$asked
    PITHEAD_PLANNED_CLAIM="$PITHEAD_RESERVED_LABEL ${PITHEAD_PLANNED_CLAIM#* }"
}

appliance_name_new_rig() {
    local label name published
    (reconcile_appliance_hostname rig) || {
        warn "The rig's local network name could not be set; it keeps its current name."
        return 0
    }
    label=$(rig_worker_label "$(jq -r '.worker // ""' "$PWD/rig.json" 2>/dev/null)")
    name=$(hostname)
    [ "$name" = "$label" ] || appliance_numbered_from "$label" "$name" || return 0
    published=$(appliance_avahi_name)
    ! appliance_renumbered "$name" "$published" || name=${published%.local}
    [ "$name" != "$label" ] || return 0
    rig_record_worker "$name" || warn "The rig is ${name}.local on the network, but its worker name could not be updated to match."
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

appliance_numbered_from() {
    local label="$1" name="$2" number
    [[ "$name" =~ ^(.+)-([1-9][0-9]*)$ ]] || return 1
    name=${BASH_REMATCH[1]} number=${BASH_REMATCH[2]}
    label=${label:0:$((62 - ${#number}))}
    while [ "${label%-}" != "$label" ]; do label=${label%-}; done
    while [ "${name%-}" != "$name" ]; do name=${name%-}; done
    [ "$name" = "$label" ]
}

appliance_renumbered() {
    local label="$1" name="${2%.local}" number
    [ "$name" != "$2" ] && [ "$name" != "$label" ] || return 1
    ! appliance_numbered_from "$label" "$name" || return 0
    [[ "$label" =~ ^(.+)-([1-9][0-9]*)$ ]] || return 1
    label=${BASH_REMATCH[1]} number=${BASH_REMATCH[2]}
    appliance_numbered_from "$label" "$name" && [ "$((10#${name##*-}))" -gt "$((10#$number))" ]
}

rig_worker_label() {
    local label
    label=$(appliance_mdns_label "$1")
    case "$label" in "" | pithead | pithead-wizard) label="rig${label:+-$label}" ;; esac
    printf '%s' "$label"
}

appliance_machine_name() {
    is_appliance || return 0
    local role="${1:-}" worker
    [ -n "$role" ] || [ "$(machine_role)" != rig ] || role=rig
    case "$role" in
    wizard) printf 'pithead-wizard' ;;
    rig)
        rig_worker_label "$(jq -r '.worker // ""' "$PWD/rig.json" 2>/dev/null)"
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

appliance_deployed_as() {
    local host
    is_deployed || return 1
    host=$(env_get HOST_IP)
    [ "${host%.local}" = "$1" ] || { [ "$1" = pithead ] && [ -n "$host" ] && [ "$host" = "${DASHBOARD_HOST:-}" ]; }
}

appliance_settled_mdns_label() {
    local base="$1" role="${2:-}" file="${PITHEAD_MACHINE_NAME_FILE:-$PWD/machine-name}" saved_base saved_label saved_state label rc=0 persist=1 write=1
    [ "$role" != wizard ] && ! boot_is_removable || persist=0
    [ "$persist" -eq 1 ] && [ "${PITHEAD_DRY_RUN:-0}" != 1 ] || write=0
    local planned="${PITHEAD_PLANNED_CLAIM:-}"
    if [ "${planned%% *}" = "$base" ]; then
        read -r _ label rc <<<"$planned"
    elif [ "$persist" -eq 1 ] && [ -r "$file" ] && read -r saved_base saved_label saved_state <"$file" && [ "$saved_base" = "$base" ] && [ -n "$saved_label" ] && [ "${saved_state:-}" != unprobed ]; then
        printf '%s' "$saved_label"
        return 0
    elif [ "$persist" -eq 1 ] && [ "$role" != rig ] && [ "$(machine_role)" != rig ] && [ ! -e "$file" ] && appliance_deployed_as "$base"; then
        label=$base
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
    ! appliance_renumbered "$label" "$published" || HOST_IP=$published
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

appliance_published_host_refresh() {
    is_appliance || return 0
    local own published marker="${ENV_FILE}.apply-incomplete" retrying=1
    own=$(hostname)
    published=$(appliance_avahi_name)
    [ "$published" != "$HOST_IP" ] || return 0
    [ "$HOST_IP" = "${own}.local" ] || appliance_renumbered "$own" "$HOST_IP" || return 0
    [ "$published" = "${own}.local" ] || appliance_renumbered "$own" "$published" || return 0
    if [ ! -e "$marker" ]; then
        retrying=0
        : >"$marker"
    fi
    HOST_IP=$published
    render_env "$ENV_FILE"
    inject_service_configs
    compose_up_checked -d --no-deps dashboard ||
        error "This machine is now $published, but the dashboard could not be restarted under that name. Fix the cause shown above, then re-run '$0 apply'."
    apply_refresh_appliance_tls
    [ "$retrying" -eq 1 ] || rm -f "$marker"
}
