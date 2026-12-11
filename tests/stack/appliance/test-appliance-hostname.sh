# shellcheck shell=bash
: "${STACK_SUITE:?Run through tests/stack/run.sh}"

echo "== unit: coordinator hostname follows saved config only at mutation boundaries =="
HN="$SANDBOX/hostname"
mkdir -p "$HN"

hn_run() {
    (
        cd "$HN" || exit 1
        printf '{}\n' >config.json
        # shellcheck source=/dev/null  # CLI is its own lint root (#2632)
        source "$STACK"
        set -e
        printf 'old-name' >kernel-name
        printf 'old-name' >static-name
        : >calls
        rm -f .env.apply-incomplete Caddyfile
        printf 'HOST_IP=old-name.local\n' >.env
        local kind="$1" mode="${4:-changed}" f
        DASHBOARD_HOST="$2" PITHEAD_DRY_RUN=0
        PITHEAD_AVAHI_CONF="$PWD/absent-avahi.conf"
        is_appliance() { [ "$kind" = appliance ]; }
        hostname() {
            case "${1:-}" in
            -I) printf '192.168.1.10\n' ;;
            '') cat kernel-name ;;
            *)
                printf '%s' "$1" >kernel-name
                printf 'hostname %s\n' "$1" >>calls
                ;;
            esac
        }
        # hostnamectl is the one call left to fix #2350: it must land BOTH names from the single
        # `hostnamectl hostname NAME` verb, so a reader of either — `hostname` (transient) or
        # `hostnamectl --static` — sees the same applied name. ensure_etc_overlay is the real
        # /etc-overlay mount; a no-op here, unit-proven on its own in the mDNS suite below.
        ensure_etc_overlay() { return 0; }
        appliance_mdns_interfaces() { printf 'enp1s0'; }
        appliance_mdns_taken() { [ -f "taken-$1" ]; }
        hostnamectl() {
            case "$1" in
            --static) cat static-name 2>/dev/null || printf 'old-name' ;;
            hostname)
                printf '%s' "$2" >kernel-name
                printf '%s' "$2" >static-name
                printf 'hostname %s\n' "$2" >>calls
                ;;
            esac
        }
        sudo() {
            case "$1" in
            hostname)
                shift
                hostname "$@"
                ;;
            hostnamectl)
                shift
                hostnamectl "$@"
                ;;
            systemctl) printf '%s\n' "$*" >>calls ;;
            networkctl) ;;
            *)
                echo "UNEXPECTED sudo" >&2
                exit 91
                ;;
            esac
        }
        error() {
            echo "$*" >&2
            exit 1
        }
        log() { :; }
        warn() { :; }
        case "$3" in
        resolve)
            resolve_dashboard_host
            printf 'host=%s kernel=%s static=%s calls=%s\n' "$HOST_IP" "$(hostname)" "$(hostnamectl --static)" "$(wc -l <calls)"
            ;;
        names)
            resolve_dashboard_host
            printf '%s\n' "$(appliance_cert_alt_string)"
            ;;
        cert)
            resolve_dashboard_host
            PITHEAD_TLS_DIR="$PWD/tls"
            appliance_mint_cert >/dev/null
            cert_san_string "$PITHEAD_TLS_DIR/wizard.crt"
            ;;
        reconcile)
            reconcile_appliance_hostname
            printf 'kernel=%s static=%s calls=%s\n' "$(hostname)" "$(hostnamectl --static)" "$(wc -l <calls)"
            ;;
        apply | dry | render | setup)
            # Drive the real verb's ordering; replace only unrelated services and I/O.
            for f in require_env ensure_onion_password parse_and_validate_config load_preserved_state \
                ensure_directories mutation_lock_acquire mutation_lock_release provision_node_onions \
                inject_service_configs provision_control_runner provision_onion_client_auth \
                provision_ssh_access provision_console_login render_local_miner_config \
                migrate_compose_project apply_tor_egress_firewall migrate_dashboard_data \
                provision_local_miner announce_dashboard_url check_prerequisites ensure_config_exists \
                preflight_resources check_stratum_exposure prepare_directories; do
                eval "$f() { :; }"
            done
            onion_missing() { return 1; }
            is_deployed() { return 0; }
            render_env() { printf 'HOST_IP=%s\n' "$HOST_IP" >"${1:-.env}"; }
            env_changed_keys() { [ "$mode" = unchanged ] || echo HOST_IP; }
            env_get_file() { sed -n "s/^$2=//p" "$1"; }
            describe_change() { printf 'INFO\tname changes\n'; }
            generate_caddyfile() { echo "$HOST_IP" >Caddyfile; }
            docker() { :; }
            compose_up_checked() { [ "$mode" != failed ]; }
            # shellcheck disable=SC2034  # read by sourced apply/setup helpers
            DEPLOYMENT_COMPLETED=true P2POOL_ONION=fixture.onion DASHBOARD_ONION_ENABLED=false
            [ "$mode" != retry ] || : >.env.apply-incomplete
            case "$3" in
            apply) (apply --yes) >/dev/null 2>&1 || echo 'apply failed' ;;
            dry) apply --dry-run >/dev/null ;;
            render) render_derived ;;
            setup)
                # Stop just after setup's first render, before any Tor/disk work. The real
                # setup entry path (including validation and hostname hook) still executes.
                is_deployed() { return 1; }
                render_env() {
                    printf '%s' "$HOST_IP" >setup-host
                    exit 0
                }
                (setup) >/dev/null
                ;;
            esac
            printf 'kernel=%s static=%s calls=%s\n' "$(hostname)" "$(hostnamectl --static)" "$(wc -l <calls)"
            ;;
        esac
    )
}

assert_eq "label resolves for mDNS without mutating either hostname" "$(hn_run appliance Garden-Box resolve)" 'host=garden-box.local kernel=old-name static=old-name calls=0'
assert_eq "Docker label is only a dashboard address" "$(hn_run docker garden-box reconcile)" 'kernel=old-name static=old-name calls=0'
for pin in example.test 192.168.1.10 auto '' 'bad name' '-bad' "$(printf 'a%.0s' {1..64})"; do
    assert_eq "a pin that is not a label leaves the coordinator on the default name" "$(hn_run appliance "$pin" reconcile)" 'kernel=pithead static=pithead calls=2'
done
assert_eq "reconcile sets the kernel AND static name and refreshes Avahi (#2350)" "$(hn_run appliance Garden-Box reconcile)" 'kernel=garden-box static=garden-box calls=2'
assert_eq "existing name still retries mDNS announcement" "$(hn_run appliance old-name reconcile)" 'kernel=old-name static=old-name calls=1'
assert_eq "named cert includes mDNS and permitted IP" "$(hn_run appliance garden-box names)" 'DNS:garden-box.local,IP:192.168.1.10,DNS:localhost'
assert_contains "minted certificate follows resolved name" "$(hn_run appliance garden-box cert)" 'DNS:garden-box.local'
HN_LONG=$(printf 'a%.0s' {1..63})
assert_contains "longest valid machine label mints its full SAN" "$(hn_run appliance "$HN_LONG" cert)" "DNS:$HN_LONG.local"
unset HN_LONG
assert_not_contains "name change removes old cert name" "$(hn_run appliance next-box cert)" 'DNS:garden-box.local'
for op in setup render apply; do
    assert_eq "$op reconciles appliance name" "$(hn_run appliance garden-box "$op")" 'kernel=garden-box static=garden-box calls=2'
done
for mode in unchanged retry; do
    assert_eq "$mode apply reconciles identity" "$(hn_run appliance garden-box apply "$mode")" 'kernel=garden-box static=garden-box calls=2'
done
assert_contains "failed apply keeps old hostname" "$(hn_run appliance garden-box apply failed)" 'kernel=old-name static=old-name calls=0'
assert_eq "dry-run does not touch either hostname or Avahi" "$(hn_run appliance garden-box dry)" 'kernel=old-name static=old-name calls=0'
assert_eq "Docker apply with external DNS preserves host" "$(hn_run docker example.test apply)" 'kernel=old-name static=old-name calls=0'
unset HN

echo "== unit: mDNS is published on this machine's NICs, never on a container bridge (#2060) =="
MD="$SANDBOX/mdns"
mkdir -p "$MD"

# Real `ip` output from the guest the issue was measured on: one LAN NIC and the engine's two
# bridges, the second of which owns 172.28.0.1 — one of the two addresses <name>.local wrongly
# resolved to. `ip link ... type bridge` is what tells them apart, so the stub answers both forms.
md_run() { # <operation> [conf-body-mode]
    (
        cd "$MD" || exit 1
        # shellcheck source=/dev/null  # CLI is its own lint root (#2632)
        source "$STACK"
        set -e
        : >calls
        local op="$1" conf_mode="${2:-shipped}"
        is_appliance() { return 0; }
        log() { :; }
        warn() { printf 'warn\n' >>calls; }
        ip() {
            case "$*" in
            *'type bridge'*)
                printf '3: podman1: <BROADCAST,MULTICAST,UP> mtu 1500 state UP\n'
                printf '4: podman2: <BROADCAST,MULTICAST,UP> mtu 1500 state UP\n'
                ;;
            *'-4 -o addr'*)
                printf '2: enp1s0    inet 192.168.1.50/24 brd 192.168.1.255 scope global dynamic enp1s0\\       valid_lft 84559sec\n'
                printf '3: podman1    inet 10.89.0.1/24 brd 10.89.0.255 scope global podman1\\       valid_lft forever\n'
                printf '4: podman2    inet 172.28.0.1/24 brd 172.28.0.255 scope global podman2\\       valid_lft forever\n'
                ;;
            esac
        }
        case "$conf_mode" in
        shipped) printf '[server]\n#allow-interfaces=eth0\nuse-ipv6=no\n' >avahi.conf ;;
        noline) printf '[server]\nuse-ipv6=no\n' >avahi.conf ;;
        missing) rm -f avahi.conf ;;
        esac
        # shellcheck disable=SC2034  # read by the sourced Avahi helper
        PITHEAD_AVAHI_CONF="$PWD/avahi.conf"
        ensure_etc_overlay() { printf 'overlay\n' >>calls; }
        appliance_mdns_taken() { return 1; }
        sudo_sed() { sed -i.bak "$1" "$2" && rm -f "$2.bak"; }
        case "$op" in
        list) appliance_mdns_interfaces ;;
        noip)
            ip() { :; }
            printf '[%s]\n' "$(appliance_mdns_interfaces)"
            ;;
        write)
            appliance_reconcile_mdns_interfaces && printf 'changed\n' || printf 'unchanged\n'
            grep '^allow-interfaces=' avahi.conf 2>/dev/null || echo 'no allow-interfaces line'
            ;;
        twice)
            appliance_reconcile_mdns_interfaces >/dev/null 2>&1 || true
            appliance_reconcile_mdns_interfaces && printf 'changed\n' || printf 'unchanged\n'
            ;;
        reconcile)
            # shellcheck disable=SC2034  # read by sourced hostname helpers
            DASHBOARD_HOST=auto PITHEAD_DRY_RUN=0
            hostname() { printf 'pithead'; }
            sudo() { printf '%s\n' "$*" >>calls; }
            reconcile_appliance_hostname
            printf 'calls=%s\n' "$(tr '\n' ' ' <calls)"
            ;;
        esac
    )
}

assert_eq "only the LAN NIC is published, both bridges dropped" "$(md_run list)" 'enp1s0'
assert_eq "no addressed NIC yet means no interface policy at all" "$(md_run noip)" '[]'
assert_eq "the shipped commented line is rewritten in place" "$(md_run write)" 'changed
allow-interfaces=enp1s0'
assert_eq "an unchanged policy does not refresh the daemon" "$(md_run twice)" 'unchanged'
# The read-back control: strip the line the sed matches and the rewrite becomes a no-op. Without
# it the function returned "changed" on a file it had not touched, and the caller restarted Avahi
# onto an unrestricted config believing the opposite.
assert_eq "a config with no allow-interfaces line reports no change" "$(md_run write noline)" 'unchanged
no allow-interfaces line'
assert_eq "no avahi config at all is left alone" "$(md_run write missing)" 'unchanged
no allow-interfaces line'
# The wiring the defect needed: an appliance on the default "auto" name has no label to reconcile
# and was returning before Avahi was ever touched, so it kept announcing itself on the bridges.
assert_eq "an auto-named appliance still refreshes Avahi" "$(md_run reconcile)" \
    'calls=overlay overlay hostnamectl hostname pithead networkctl reconfigure enp1s0 systemctl try-restart avahi-daemon.service '
unset MD

echo "== unit: the appliance claims a free .local name and never pithead.local as a rig (#4648) =="
CL="$SANDBOX/claim"
mkdir -p "$CL"

cl_run() { # <op> [args...]: a throwaway appliance whose LAN already answers for every taken-<label> file
    (
        cd "$CL" || exit 1
        # shellcheck source=/dev/null  # CLI is its own lint root (#2632)
        source "$STACK"
        set -e
        local op="$1"
        shift
        is_appliance() { return 0; }
        log() { :; }
        warn() { :; }
        error() {
            echo "$*" >&2
            exit 1
        }
        appliance_mdns_taken() { [ -f "taken-$1" ]; }
        appliance_mdns_interfaces() { :; }
        appliance_reconcile_mdns_interfaces() { return 1; }
        ensure_etc_overlay() { return 0; }
        hostname() { cat kernel-name 2>/dev/null || printf 'pithead-wizard'; }
        hostnamectl() {
            case "$1" in
            --static) hostname ;;
            hostname) printf '%s' "$2" >kernel-name ;;
            esac
        }
        sudo() {
            case "$1" in
            hostnamectl)
                shift
                hostnamectl "$@"
                ;;
            systemctl | networkctl) ;;
            *) exit 91 ;;
            esac
        }
        # shellcheck disable=SC2034  # read by the sourced hostname helpers
        PITHEAD_DRY_RUN=0 DASHBOARD_HOST=auto
        PITHEAD_MACHINE_ROLE_FILE="$PWD/machine-role"
        case "$op" in
        claim)
            appliance_claim_mdns_label "$1"
            ;;
        reconcile)
            reconcile_appliance_hostname "$@"
            hostname
            ;;
        fleet)
            local i name
            for i in $(seq 1 "$1"); do
                name=$(appliance_claim_mdns_label pithead-wizard)
                : >"taken-$name"
                printf '%s\n' "$name"
            done | sort -u | wc -l
            ;;
        published)
            busctl() { printf 's "%s"\n' "$BUSCTL_NAME"; }
            appliance_published_name
            ;;
        call) "$@" ;;
        published-down)
            busctl() { return 1; }
            hostname() { printf 'box'; }
            appliance_published_name
            ;;
        esac
    )
}

cl_reset() {
    rm -f "$CL"/taken-* "$CL"/kernel-name "$CL"/machine-role "$CL"/rig.json
}

cl_reset
assert_eq "a free name is kept" "$(cl_run claim pithead-wizard)" 'pithead-wizard'
: >"$CL/taken-pithead-wizard"
assert_eq "a taken name gets the first free number" "$(cl_run claim pithead-wizard)" 'pithead-wizard-1'
: >"$CL/taken-pithead-wizard-1"
: >"$CL/taken-pithead-wizard-2"
assert_eq "the number keeps climbing to the first free value" "$(cl_run claim pithead-wizard)" 'pithead-wizard-3'
cl_reset
assert_eq "thirty appliances booted one after another each end up with a distinct name" "$(cl_run fleet 30)" '30'
cl_reset
assert_eq "the setup page uses pithead-wizard when nothing conflicts" "$(cl_run reconcile wizard)" 'pithead-wizard'
: >"$CL/taken-pithead-wizard"
assert_eq "the setup page takes the next free name on a conflict" "$(cl_run reconcile wizard)" 'pithead-wizard-1'
cl_reset
assert_eq "a coordinator keeps pithead.local when it is free" "$(cl_run reconcile coordinator)" 'pithead'
: >"$CL/taken-pithead"
assert_eq "a coordinator whose name is taken picks a free one" "$(cl_run reconcile coordinator)" 'pithead-1'
cl_reset
printf '{"worker":"Rig One!","pool":"x:3333"}\n' >"$CL/rig.json"
printf 'rig\n' >"$CL/machine-role"
assert_eq "a rig adopts its worker name as its hostname" "$(cl_run reconcile rig)" 'rig-one'
assert_eq "a rig is recognised from its role marker too" "$(cl_run reconcile)" 'rig-one'
: >"$CL/taken-rig-one"
assert_eq "a rig whose name is taken on the LAN takes the next free one" "$(cl_run reconcile rig)" 'rig-one-1'
cl_reset
printf 'rig\n' >"$CL/machine-role"
: >"$CL/taken-pithead"
assert_eq "a rig never falls back to pithead" "$(cl_run reconcile rig)" 'rig'
cl_reset
printf '{"worker":"rig-7"}\n' >"$CL/rig.json"
printf 'both\n' >"$CL/machine-role"
assert_eq "a coordinator with its own miner is not renamed after the worker" "$(cl_run reconcile)" 'pithead'
cl_reset
assert_eq "the console shows the name avahi publishes, including a conflict rename" "$(BUSCTL_NAME=pithead-wizard-2.local cl_run published)" 'pithead-wizard-2.local'
assert_eq "without avahi the kernel hostname is the fallback" "$(cl_run published-down)" 'box.local'
assert_eq "a worker name becomes a DNS label" "$(cl_run call appliance_mdns_label 'Rig_One.Two!')" 'rig-one-two'
assert_eq "an empty worker name gives no label" "$(cl_run call appliance_mdns_label '!!')" ''
assert_eq "a long worker name stays a valid label with room for a suffix" "$(cl_run call appliance_mdns_label "$(printf 'a%.0s' {1..80})" | wc -c | tr -d ' ')" '55'
assert_contains "a fresh rig's default worker is derived from its own machine id" "$(cl_run call rig_default_worker)" 'rig-'
assert_not_contains "a fresh rig's default worker is never the shared image hostname" "$(cl_run call rig_default_worker)" 'pithead'

echo "== unit: the mDNS probe sees a real responder and ignores this machine's own answers (#4648) =="
PR="$SANDBOX/probe"
mkdir -p "$PR"
cat >"$PR/responder.py" <<'PYEOF'
import socket, struct, sys

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("127.0.0.1", 0))
open(sys.argv[1], "w").write(str(sock.getsockname()[1]))
sock.settimeout(8)
try:
    while True:
        data, src = sock.recvfrom(9000)
        if b"\x0ataken-name\x05local" in data.lower():
            reply = struct.pack(">6H", 0, 0x8400, 1, 1, 0, 0) + data[12:] + data[12:-4] + struct.pack(">2HIH4s", 1, 1, 120, 4, bytes([192, 0, 2, 9]))
            sock.sendto(reply, src)
except socket.timeout:
    pass
PYEOF
python3 "$PR/responder.py" "$PR/port" &
PR_PID=$!
for _ in $(seq 50); do [ -s "$PR/port" ] && break; sleep 0.1; done
probe() { (
    source "$STACK"
    hostname() { printf '%s' "$PROBE_OWN"; }
    PITHEAD_MDNS_ADDR=127.0.0.1 PITHEAD_MDNS_PORT=$(cat "$PR/port") appliance_mdns_taken "$1" && echo taken || echo free
); }
assert_eq "a name another host answers for is taken" "$(PROBE_OWN='' probe taken-name)" 'taken'
assert_eq "a name nobody answers for is free" "$(PROBE_OWN='' probe nobody-here)" 'free'
assert_eq "this machine's own answer never makes its name look taken" "$(PROBE_OWN=127.0.0.1 probe taken-name)" 'free'
kill "$PR_PID" 2>/dev/null || true
wait "$PR_PID" 2>/dev/null || true
unset CL PR PR_PID
